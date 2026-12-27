import Foundation

/// Works out when each word of a streamed Gemini request is spoken. Gemini reports no word times, and it is asked for
/// a whole chunk at once, so all there is to go on is the text and the sound.
///
/// Sound is held until the pause that ends a sentence is found, then that sentence's words and sound are given out
/// together. Pauses are matched with punctuation by how much speech lies between them and how long they last. Each
/// matched pause is a fresh start, so an error in one sentence does not carry on into the next.
struct GeminiSegmenter {
    /// Words and the sound they are in. Joined, the sound of every piece is exactly the sound that came in.
    struct Piece {
        let words: [WordOut]
        let audio: Data
    }

    static let sampleRate = 24_000
    /// Loudness is measured per 10 ms; times below called "frames" count these.
    private static let frameBytes = sampleRate / 100 * 2
    private static let framesPerSecond = 100.0
    /// The most sound to hold back, in frames. Gemini sends about four seconds of speech per second, so this is three
    /// seconds of waiting at worst.
    static let longestHold = 1_200

    private struct Word {
        let text: String
        /// How much of the text comes before and up to the end of this word, in `SiriSentence.weight` units.
        let before: Double
        let after: Double
    }

    fileprivate enum BreakKind { case clause, sentence, paragraph }

    /// A place in the text where a pause is likely. In Chinese or Japanese it can be inside a "word", as a whole line
    /// without spaces counts as one.
    fileprivate struct Break {
        let kind: BreakKind
        /// The number of words that end before it.
        let word: Int
        /// How much of the text comes before it.
        let weight: Double
    }

    /// A pause in the held sound.
    fileprivate struct Gap {
        let start: Int
        let end: Int
        /// Frames of speech between the start of the held sound and this pause.
        let spokenBefore: Double
        var length: Double { Double(end - start) / framesPerSecond }
    }

    fileprivate struct Sound {
        /// Where speech starts in the held sound.
        var first = 0
        var gaps: [Gap] = []
        var speech = 0.0
    }

    /// A place in the text that was matched with a place in the sound.
    fileprivate struct Anchor {
        /// The number of words that end before it.
        let word: Int
        let weight: Double
        let speech: Double
    }

    private let words: [Word]
    private let breaks: [Break]
    private let textWeight: Double

    private var held = Data()
    private var levels: [Double] = []
    private var peak = 0.0
    private var releasedFrames = 0
    private var releasedWords = 0
    /// How much of the text has been spoken in the sound given out. More than `releasedWords` when that ends inside a word.
    private var releasedWeight = 0.0
    /// How much of the text comes before the last pause that was matched.
    private var matchedWeight = 0.0
    /// When the word that the sound given out ends in started, in seconds. It is given out when its end is known.
    private var unfinishedStart: Double?
    /// How far off, in frames squared, the place of `releasedWeight` in the sound can be. Zero after a pause that was
    /// matched with confidence.
    private var startVariance = 0.0
    private var pace = Pace()
    /// The number of pauses at the last look, as only a new one can change the answer.
    private var gapsSeen = 0

    init(text: String) {
        var words: [Word] = []
        var breaks: [Break] = []
        var weight = 0.0
        for sentence in SiriSentence.split(text) {
            let spoken = sentence.spoken as NSString
            for (index, token) in sentence.tokens.enumerated() {
                let part = spoken.substring(with: token.range)
                let before = weight
                for (piece, end) in Self.pieces(of: part) {
                    weight += SiriSentence.weight(piece)
                    if let end { breaks.append(Break(kind: end, word: words.count, weight: weight)) }
                }
                words.append(Word(text: token.word, before: before, after: weight))
                if index == sentence.tokens.count - 1 {
                    breaks.append(Break(kind: sentence.pause == .paragraph ? .paragraph : .sentence,
                                        word: words.count, weight: weight))
                } else if part.last?.isPunctuation == true
                            || spoken.substring(with: sentence.tokens[index + 1].range).hasPrefix("(") {
                    breaks.append(Break(kind: .clause, word: words.count, weight: weight))
                }
            }
        }
        self.words = words
        self.breaks = breaks
        textWeight = weight
    }

    /// Cuts a word after the punctuation that Chinese and Japanese write without a space. The last piece has no break,
    /// as the word's own end follows it.
    private static func pieces(of word: String) -> [(String, BreakKind?)] {
        var pieces: [(String, BreakKind?)] = []
        var piece = ""
        var end: BreakKind?
        for character in word {
            if let kind = end, character.isLetter || character.isNumber {
                pieces.append((piece, kind))
                piece = ""
                end = nil
            }
            piece.append(character)
            if "。！？".contains(character) { end = .sentence }
            if "，、；：".contains(character), end == nil { end = .clause }
        }
        return pieces + [(piece, nil)]
    }

    // MARK: Streaming

    /// Takes the next part of the sound, in whole samples, and gives out the sentences whose end is now clear.
    mutating func append(_ pcm: Data) -> [Piece] {
        hear(pcm)
        var pieces: [Piece] = []
        while let piece = nextPiece() { pieces.append(piece) }
        return pieces
    }

    /// Whether the speech got to the end of the text.
    enum Ending { case complete, early }

    /// Whether so much text is missing at the end that it was not spoken. A little, or a small part of the text since the
    /// last pause, can also be a voice that is faster than expected.
    private func isMissing(after weight: Double, lastPause: Double) -> Bool {
        let missing = textWeight - weight
        return missing * pace.framesPerWeight > 300 && missing > 0.6 * (weight - lastPause)
    }

    /// Call when all the sound has arrived: gives out the rest of the sound, with the remaining words that are in it.
    mutating func finish() -> (pieces: [Piece], ending: Ending) {
        // The last sound can be shorter than a frame.
        if held.count > levels.count * Self.frameBytes { levels.append(Self.level(of: held[(held.startIndex + levels.count * Self.frameBytes)...])) }
        guard !held.isEmpty else { return ([], .complete) }
        let sound = listen()
        let end = Anchor(word: words.count, weight: textWeight, speech: sound.speech)
        var anchors: [Anchor]
        var ending = Ending.complete
        switch matcher(for: sound).matchToEnd() {
        case .complete(let matched):
            anchors = matched + [end]
        case .early(let matched, let weight):
            let heard = (words.lastIndex { $0.after <= weight } ?? -1) + 1
            anchors = matched + [Anchor(word: heard, weight: weight, speech: sound.speech)]
            if isMissing(after: weight, lastPause: matched.last?.weight ?? matchedWeight) {
                ending = .early
            } else {
                // The last few words are given out at the end of the sound.
                anchors.append(end)
            }
        }
        return ([release(through: anchors, frames: levels.count, sound: sound)], ending)
    }

    private mutating func hear(_ pcm: Data) {
        held.append(pcm)
        while held.count >= (levels.count + 1) * Self.frameBytes {
            let start = held.startIndex + levels.count * Self.frameBytes
            let level = Self.level(of: held[start..<start + Self.frameBytes])
            levels.append(level)
            peak = max(peak, level)
        }
    }

    private mutating func nextPiece() -> Piece? {
        let sound = listen()
        let isLong = levels.count > Self.longestHold
        guard sound.gaps.count != gapsSeen || isLong else { return nil }
        gapsSeen = sound.gaps.count
        let matcher = matcher(for: sound)
        if let anchors = matcher.sentenceEnd(clearBy: clearMargin) {
            return release(throughPause: anchors, sound: sound)
        }
        guard isLong else { return nil }
        if let anchors = matcher.likeliestPause() {
            let variance = startVariance + Matcher.variance(anchors[anchors.count - 1].speech)
            let piece = release(throughPause: anchors, sound: sound)
            startVariance = variance
            return piece
        }
        // No pause to go by. Give out all but the last second by the pace alone.
        let amount = sound.speech - Self.framesPerSecond
        startVariance += Matcher.variance(max(0, amount))
        guard amount > 0, releasedWords < words.count else {
            // Speech that is not in the text, or silence.
            return release(through: [], frames: levels.count - Int(Self.framesPerSecond), sound: sound)
        }
        // Up to the end of a word, or into one that is longer than that.
        let reach = releasedWeight + amount / pace.framesPerWeight
        let end = words[releasedWords...].lastIndex { $0.after <= reach }
        let weight = end.map { words[$0].after } ?? reach
        let anchor = Anchor(word: end.map { $0 + 1 } ?? releasedWords, weight: weight,
                            speech: (weight - releasedWeight) * pace.framesPerWeight)
        return release(through: [anchor], frames: max(1, Int(sound.time(of: anchor.speech, at: .wordEnd))), sound: sound)
    }

    /// How sure of a sentence's end to be. Playback waits for the first few seconds, so they are given out sooner. After
    /// that there is time to be careful, until so much is held back that waiting longer would itself be a problem.
    private var clearMargin: Double {
        let usual = releasedFrames < 400 ? 1.5 : 3.5
        return usual * min(1, 2 - 2 * Double(levels.count) / Double(Self.longestHold))
    }

    // MARK: Listening

    private static func level(of pcm: Data) -> Double {
        let sum = pcm.withUnsafeBytes { raw in
            (0..<raw.count / 2).reduce(0.0) { sum, index in
                let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
                return sum + sample * sample
            }
        }
        return (sum / Double(max(1, pcm.count / 2))).squareRoot()
    }

    /// Finds the pauses in the held sound. One that has not ended yet is not counted.
    private func listen() -> Sound {
        let threshold = max(peak * 0.03, 1)
        guard let first = levels.firstIndex(where: { $0 > threshold }),
              let last = levels.lastIndex(where: { $0 > threshold }) else { return Sound() }
        // Runs of sound. A shorter one than this between two silences is a breath or a click, not speech.
        let shortestSpeech = 6
        let shortestPause = 12
        var runs: [Range<Int>] = []
        var start: Int?
        for index in first...(last + 1) {
            let isHeard = index <= last && levels[index] > threshold
            if isHeard, start == nil { start = index }
            if !isHeard, let from = start {
                if let previous = runs.last, from - previous.upperBound < shortestPause {
                    runs[runs.count - 1] = previous.lowerBound..<index
                } else {
                    runs.append(from..<index)
                }
                start = nil
            }
        }
        // The last run may only have begun, so it counts however short it is.
        runs = runs.enumerated().filter { $0.offset == runs.count - 1 || $0.element.count >= shortestSpeech }.map(\.element)
        var sound = Sound(first: runs[0].lowerBound)
        for (index, run) in runs.enumerated() {
            if index > 0 {
                sound.gaps.append(Gap(start: runs[index - 1].upperBound, end: run.lowerBound, spokenBefore: sound.speech))
            }
            sound.speech += Double(run.count)
        }
        return sound
    }

    // MARK: Releasing

    /// Gives out everything up to the end of the pause at the last anchor.
    private mutating func release(throughPause anchors: [Anchor], sound: Sound) -> Piece {
        let last = anchors[anchors.count - 1]
        pace.learn(speech: last.speech, weight: last.weight - releasedWeight)
        startVariance = 0
        matchedWeight = last.weight
        return release(through: anchors, frames: Int(sound.time(of: last.speech, at: .wordStart)), sound: sound)
    }

    /// Gives out the words up to the last anchor, and `frames` of sound.
    private mutating func release(through anchors: [Anchor], frames: Int, sound: Sound) -> Piece {
        let bytes = min(held.count, frames == levels.count ? held.count : frames * Self.frameBytes)
        let base = Double(releasedFrames) / Self.framesPerSecond
        let length = Double(bytes / 2) / Double(Self.sampleRate)
        var out: [WordOut] = []
        if let end = anchors.last {
            let stops = withPausesBetweenWords(anchors, sound: sound)
            func time(at weight: Double, _ edge: Sound.Edge) -> Double {
                let next = stops.firstIndex { $0.weight >= weight } ?? stops.count - 1
                let from = next == 0 ? releasedAnchor : stops[next - 1]
                let part = (weight - from.weight) / max(stops[next].weight - from.weight, 0.001)
                let speech = from.speech + part * (stops[next].speech - from.speech)
                return base + min(sound.time(of: speech, at: edge) / Self.framesPerSecond, length)
            }
            var latest = 0.0
            for word in words[releasedWords..<end.word] {
                let start = max(unfinishedStart ?? time(at: word.before, .wordStart), latest)
                out.append(WordOut(w: word.text, s: start, e: max(time(at: word.after, .wordEnd), start)))
                latest = start
                unfinishedStart = nil
            }
            if end.word < words.count, words[end.word].before < end.weight, unfinishedStart == nil {
                unfinishedStart = max(time(at: words[end.word].before, .wordStart), latest)
            }
            releasedWords = end.word
            releasedWeight = end.weight
        }

        let piece = Piece(words: out, audio: Data(held.prefix(bytes)))
        held = Data(held.dropFirst(bytes))
        levels.removeFirst(min(frames, levels.count))
        releasedFrames += frames
        gapsSeen = 0
        return piece
    }

    /// The start of the held sound.
    private var releasedAnchor: Anchor { Anchor(word: releasedWords, weight: releasedWeight, speech: 0) }

    /// A pause with no punctuation still falls between two words, so the nearest word start is moved to it.
    private func withPausesBetweenWords(_ stops: [Anchor], sound: Sound) -> [Anchor] {
        var result: [Anchor] = []
        var from = releasedAnchor
        for stop in stops {
            let segment = from
            let perWeight = (stop.speech - segment.speech) / max(stop.weight - segment.weight, 0.001)
            for gap in sound.gaps where gap.length >= 0.16 && gap.spokenBefore > segment.speech && gap.spokenBefore < stop.speech {
                func distance(_ word: Int) -> Double {
                    abs(segment.speech + (words[word].before - segment.weight) * perWeight - gap.spokenBefore)
                }
                let starts = words.indices.dropFirst(from.word + 1).prefix { words[$0].before < stop.weight }
                guard let nearest = starts.min(by: { distance($0) < distance($1) }) else { continue }
                from = Anchor(word: nearest, weight: words[nearest].before, speech: gap.spokenBefore)
                result.append(from)
            }
            result.append(stop)
            from = stop
        }
        return result
    }

    private func matcher(for sound: Sound) -> Matcher {
        // The last break is the end of the text, which only `finish` can place.
        let ahead = breaks.dropLast().filter { $0.weight > releasedWeight }.prefix(60)
        return Matcher(places: Array(ahead), sound: sound, start: releasedWeight, end: textWeight,
                       startVariance: startVariance, pace: pace)
    }
}

private extension GeminiSegmenter.Sound {
    enum Edge { case wordStart, wordEnd }

    /// The frame at which `amount` frames of speech have been heard. A word that starts at a pause starts after it,
    /// and one that ends at a pause ends before it.
    func time(of amount: Double, at edge: Edge) -> Double {
        var position = Double(first) + amount
        for gap in gaps {
            let isPassed = edge == .wordStart ? gap.spokenBefore <= amount + 0.001 : gap.spokenBefore < amount - 0.001
            guard isPassed else { break }
            position += Double(gap.end - gap.start)
        }
        return position
    }
}

/// How fast the voice speaks: what is usual at first, then what was heard.
private struct Pace {
    /// Frames per unit of `SiriSentence.weight`, measured on Gemini's Kore voice.
    private static let usual = 4.8
    /// How much text it takes for what was heard to count as much as what is usual.
    private static let usualWeight = 25.0
    private var speech = 0.0
    private var weight = 0.0

    var framesPerWeight: Double {
        (Self.usual * Self.usualWeight + speech) / (Self.usualWeight + weight)
    }

    /// The paces worth trying, each with what it costs to believe in it.
    var candidates: [(framesPerWeight: Double, cost: Double)] {
        let spread = max(0.05, 0.2 * (Self.usualWeight / (Self.usualWeight + weight)).squareRoot())
        return (-5...5).map { step in
            let deviation = Double(step) / 2
            return (framesPerWeight * exp(deviation * spread), deviation * deviation / 2)
        }
    }

    /// Older speech counts for a little less, as a voice can change pace.
    mutating func learn(speech new: Double, weight newWeight: Double) {
        speech = speech * 0.99 + new
        weight = weight * 0.99 + newWeight
    }
}

/// Finds the likeliest way to match the pauses in the held sound with the punctuation ahead.
///
/// Every way has a cost, roughly a negative log likelihood: speech that is longer or shorter than its text should take,
/// punctuation without a pause, and pauses without punctuation. Costs are added up from both ends, so it can be told how
/// much worse the next best place for a sentence's end is.
private struct Matcher {
    typealias Anchor = GeminiSegmenter.Anchor
    enum Match {
        /// The text and the speech end together.
        case complete([Anchor])
        /// The speech stopped before the end of the text, after about this much of it.
        case early([Anchor], weight: Double)
    }

    private let places: [GeminiSegmenter.Break]
    private let gaps: [GeminiSegmenter.Gap]
    private let sound: GeminiSegmenter.Sound
    /// How much text comes before the held sound, and before the end of the text.
    private let start: Double
    private let end: Double
    private let startVariance: Double
    private let pace: Pace
    /// Costs of leaving out the first n places or pauses.
    private let skipped: [Double]
    private let stray: [Double]

    init(places: [GeminiSegmenter.Break], sound: GeminiSegmenter.Sound, start: Double, end: Double,
         startVariance: Double, pace: Pace) {
        // Text that cannot have been reached yet only costs time.
        let reach = sound.speech * 1.8 + 300
        self.places = places.filter { ($0.weight - start) * pace.framesPerWeight < reach }
        self.sound = sound
        gaps = sound.gaps
        self.start = start
        self.end = end
        self.startVariance = startVariance
        self.pace = pace
        skipped = self.places.reduce(into: [0]) { $0.append($0[$0.count - 1] + Self.skipCost($1.kind)) }
        stray = gaps.reduce(into: [0]) { $0.append($0[$0.count - 1] + Self.strayCost($1.length)) }
    }

    // MARK: Costs
    // Tuned on made-up speech with stray pauses, and checked on neural voices whose word times are known.

    private static func skipCost(_ kind: GeminiSegmenter.BreakKind) -> Double {
        switch kind {
        case .clause: return 0.6
        case .sentence: return 3.5
        case .paragraph: return 4.5
        }
    }

    private static func strayCost(_ length: Double) -> Double {
        min(4.5, 0.5 + 8 * (length - 0.12))
    }

    private static func lengthCost(_ kind: GeminiSegmenter.BreakKind, _ length: Double) -> Double {
        switch kind {
        case .clause: return max(0, length - 0.45) / 0.15
        case .sentence: return max(0, 0.3 - length) / 0.08
        case .paragraph: return max(0, 0.4 - length) / 0.1
        }
    }

    /// Longer text strays further from its expected length, but its errors partly cancel out.
    static func variance(_ expected: Double) -> Double { 225 + 4 * expected }

    private func deviation(_ expected: Double, from place: Int) -> Double {
        (Self.variance(expected) + (place == 0 ? startVariance : 0)).squareRoot()
    }

    private func speechCost(_ speech: Double, expected: Double, from place: Int) -> Double {
        let off = (speech - expected) / deviation(expected, from: place)
        return off * off / 2
    }

    // Place 0 and pause 0 are the start of the held sound; place n is `places[n - 1]`.
    private func weight(_ place: Int) -> Double { place == 0 ? start : places[place - 1].weight }
    private func speech(_ gap: Int) -> Double { gap == 0 ? 0 : gaps[gap - 1].spokenBefore }

    private func step(_ a: (place: Int, gap: Int), _ b: (place: Int, gap: Int), _ pace: Double) -> Double {
        speechCost(speech(b.gap) - speech(a.gap), expected: (weight(b.place) - weight(a.place)) * pace, from: a.place)
            + skipped[b.place - 1] - skipped[a.place] + stray[b.gap - 1] - stray[a.gap]
            + Self.lengthCost(places[b.place - 1].kind, gaps[b.gap - 1].length)
    }

    /// The cost of what follows the last matched pause while more sound is still to come.
    private func openEnd(_ a: (place: Int, gap: Int), _ pace: Double) -> Double {
        let rest = sound.speech - speech(a.gap)
        var cost = stray[gaps.count] - stray[a.gap]
        for place in places.indices.dropFirst(a.place) {
            let expected = (places[place].weight - weight(a.place)) * pace
            let past = (rest - expected) / deviation(expected, from: a.place)
            guard past > 0 else { break }
            cost += Self.skipCost(places[place].kind) * min(1, past)
        }
        return cost
    }

    // MARK: Search

    private struct Costs {
        /// From the start to each place and pause, with where the way there came from.
        var reach: [[Double]]
        var origin: [[(place: Int, gap: Int)]]
        /// From each place and pause to the end of the sound.
        var rest: [[Double]]
    }

    private func costs(_ pace: Double, end: ((place: Int, gap: Int)) -> Double) -> Costs {
        let width = gaps.count + 1
        var costs = Costs(
            reach: Array(repeating: Array(repeating: .infinity, count: width), count: places.count + 1),
            origin: Array(repeating: Array(repeating: (0, 0), count: width), count: places.count + 1),
            rest: Array(repeating: Array(repeating: .infinity, count: width), count: places.count + 1))
        costs.reach[0][0] = 0
        for place in 0..<places.count + 1 {
            for gap in 0..<width where place > 0 && gap > 0 {
                for a in 0..<place {
                    for b in 0..<gap where costs.reach[a][b] < .infinity {
                        let cost = costs.reach[a][b] + step((a, b), (place, gap), pace)
                        if cost < costs.reach[place][gap] {
                            costs.reach[place][gap] = cost
                            costs.origin[place][gap] = (a, b)
                        }
                    }
                }
            }
        }
        for place in (0..<places.count + 1).reversed() {
            for gap in (0..<width).reversed() where costs.reach[place][gap] < .infinity {
                var best = end((place, gap))
                for a in (place + 1)..<max(place + 1, places.count + 1) {
                    for b in (gap + 1)..<max(gap + 1, width) {
                        best = min(best, step((place, gap), (a, b), pace) + costs.rest[a][b])
                    }
                }
                costs.rest[place][gap] = best
            }
        }
        return costs
    }

    private func anchors(to place: Int, _ gap: Int, _ costs: Costs) -> [Anchor] {
        var anchors: [Anchor] = []
        var at = (place: place, gap: gap)
        while at.place > 0 {
            let place = places[at.place - 1]
            anchors.append(Anchor(word: place.word, weight: place.weight, speech: speech(at.gap)))
            at = costs.origin[at.place][at.gap]
        }
        return anchors.reversed()
    }

    /// The first sentence whose end can be placed with confidence: every other reading of the sound costs at least
    /// `margin` more. Sentences before it that ran on without a pause, or whose end is unclear, come with it.
    func sentenceEnd(clearBy margin: Double) -> [Anchor]? {
        guard !places.isEmpty, !gaps.isEmpty else { return nil }
        let tries = pace.candidates.map { candidate in
            (candidate, costs(candidate.framesPerWeight) { openEnd($0, candidate.framesPerWeight) })
        }
        for place in 1...places.count where places[place - 1].kind != .clause {
            // The best cost with this sentence's end at each pause, and with it at none.
            var at = [(cost: Double, pace: Int)](repeating: (.infinity, 0), count: gaps.count + 1)
            for (index, (candidate, costs)) in tries.enumerated() {
                for gap in 1...gaps.count {
                    let cost = candidate.cost + costs.reach[place][gap] + costs.rest[place][gap]
                    if cost < at[gap].cost { at[gap] = (cost, index) }
                }
                at[0].cost = min(at[0].cost, candidate.cost + costWithoutPause(at: place, costs, candidate.framesPerWeight))
            }
            guard let best = at.indices.dropFirst().min(by: { at[$0].cost < at[$1].cost }), at[best].cost < .infinity else { continue }
            let next = at.indices.filter { $0 != best }.map { at[$0].cost }.min() ?? .infinity
            if next - at[best].cost >= margin {
                return anchors(to: place, best, tries[at[best].pace].1)
            }
        }
        return nil
    }

    private func costWithoutPause(at place: Int, _ costs: Costs, _ pace: Double) -> Double {
        var best = Double.infinity
        for a in 0..<place {
            for b in 0...gaps.count where costs.reach[a][b] < .infinity {
                best = min(best, costs.reach[a][b] + openEnd((a, b), pace))
                guard place < places.count else { continue }
                for c in (place + 1)...places.count {
                    for d in (b + 1)..<max(b + 1, gaps.count + 1) {
                        best = min(best, costs.reach[a][b] + step((a, b), (c, d), pace) + costs.rest[c][d])
                    }
                }
            }
        }
        return best
    }

    /// The last pause that the likeliest reading matches, a sentence's end if there is one, however sure that is.
    func likeliestPause() -> [Anchor]? {
        guard !places.isEmpty, !gaps.isEmpty else { return nil }
        var best: (cost: Double, anchors: [Anchor]) = (.infinity, [])
        for candidate in pace.candidates {
            let pace = candidate.framesPerWeight
            let costs = costs(pace) { openEnd($0, pace) }
            for place in 0...places.count {
                for gap in 0...gaps.count where costs.reach[place][gap] < .infinity {
                    let cost = candidate.cost + costs.reach[place][gap] + openEnd((place, gap), pace)
                    if cost < best.cost { best = (cost, anchors(to: place, gap, costs)) }
                }
            }
        }
        let sentenceEnds = Set(places.filter { $0.kind != .clause }.map(\.weight))
        if let last = best.anchors.lastIndex(where: { sentenceEnds.contains($0.weight) }) {
            return Array(best.anchors[...last])
        }
        return best.anchors.isEmpty ? nil : best.anchors
    }

    /// Matches all the remaining text with all the remaining sound.
    func matchToEnd() -> Match {
        var best = (cost: Double.infinity, match: Match.complete([]))
        for candidate in pace.candidates {
            let pace = candidate.framesPerWeight
            let costs = costs(pace) { _ in 0 }
            for place in 0...places.count {
                for gap in 0...gaps.count where costs.reach[place][gap] < .infinity {
                    let soFar = candidate.cost + costs.reach[place][gap] + stray[gaps.count] - stray[gap]
                    let rest = sound.speech - speech(gap)
                    let expected = (end - weight(place)) * pace
                    let whole = soFar + skipped[places.count] - skipped[place] + speechCost(rest, expected: expected, from: place)
                    if whole < best.cost {
                        best = (whole, .complete(anchors(to: place, gap, costs)))
                    }
                    // Gemini can stop before the end of the text without saying so.
                    let early = soFar + 8 + openEnd((place, gap), pace) - stray[gaps.count] + stray[gap]
                    if early < best.cost, rest < expected {
                        best = (early, .early(anchors(to: place, gap, costs), weight: weight(place) + rest / pace))
                    }
                }
            }
        }
        return best.match
    }
}
