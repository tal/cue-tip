import Foundation
import NaturalLanguage

/// One sentence as the Siri speech service will be sent it, with the words of the original text it stands for.
///
/// The service is sent a sentence at a time. It speaks sentence by sentence anyway, and this way the start of every
/// sentence is known exactly, and a sentence whose word times it loses does not take the rest of the text with it.
struct SiriSentence {
    struct Token: Equatable {
        /// The word as the original text has it.
        let word: String
        /// Where it is in `spoken`, in UTF-16.
        let range: NSRange
    }

    let spoken: String
    let tokens: [Token]
    /// Whether a new paragraph follows, which gets a longer pause.
    let pause: Pause

    enum Pause { case sentence, paragraph }

    // MARK: Splitting

    static func split(_ text: String) -> [SiriSentence] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        return lines.flatMap { line -> [SiriSentence] in
            let groups = sentences(in: line)
            let built = groups.compactMap(clean)
            return built.enumerated().map { index, sentence in
                SiriSentence(spoken: sentence.spoken, tokens: sentence.tokens,
                             pause: index == built.count - 1 ? .paragraph : .sentence)
            }
        }
    }

    /// Whitespace-delimited words, grouped by sentence. A word is never cut, as the app matches whole words.
    private static func sentences(in line: String) -> [[String]] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = line
        var starts: [String.Index] = []
        tokenizer.enumerateTokens(in: line.startIndex..<line.endIndex) { range, _ in
            starts.append(range.lowerBound)
            return true
        }
        var groups: [[String]] = []
        var next = 0
        for word in line.split(whereSeparator: \.isWhitespace) {
            var startsSentence = groups.isEmpty
            while next < starts.count, starts[next] <= word.startIndex {
                startsSentence = true
                next += 1
            }
            if startsSentence { groups.append([]) }
            groups[groups.count - 1].append(String(word))
        }
        return groups
    }

    // MARK: Cleaning

    /// The service gives no word times at all for a sentence with a symbol it does not speak, such as a lone dash or
    /// arrow, misplaces every word after an emoji, and obeys anything that looks like a markup tag. So symbols that
    /// are not spoken are taken out, dashes become the commas they sound like, and tags lose their opening bracket.
    private static func clean(_ words: [String]) -> (spoken: String, tokens: [Token])? {
        var pieces: [(word: String, spoken: String)] = []
        for word in words {
            let spoken = cleanWord(word)
            if spoken.isEmpty {
                if word.unicodeScalars.contains(where: dashes.contains), let last = pieces.last,
                   last.spoken.last?.isPunctuation == false {
                    pieces[pieces.count - 1].spoken += ","
                }
            } else {
                pieces.append((word, spoken))
            }
        }
        guard pieces.contains(where: { $0.spoken.contains { $0.isLetter || $0.isNumber } }) else { return nil }

        var spoken = ""
        var tokens: [Token] = []
        var clauseWords = 0
        for piece in pieces {
            if !spoken.isEmpty { spoken += " " }
            clauseWords += 1
            var text = piece.spoken
            if let last = text.last, last.isPunctuation, !")]}'’%&#@/".contains(last) {
                if clauseWords <= stockPhraseWords { text = guardedAgainstStockAudio(text) }
                clauseWords = 0
            }
            let start = spoken.utf16.count
            spoken += text
            tokens.append(Token(word: piece.word, range: NSRange(location: start, length: text.utf16.count)))
        }
        return (spoken, tokens)
    }

    /// Short stock phrases ("Done.", "Good morning.") are played from recordings whose length the service leaves out
    /// of the word times that follow. An invisible word joiner before the punctuation makes it synthesise them.
    private static let stockPhraseWords = 4
    private static func guardedAgainstStockAudio(_ text: String) -> String {
        let end = text.lastIndex { !$0.isPunctuation }.map(text.index(after:)) ?? text.startIndex
        return text[..<end] + "\u{2060}" + text[end...]
    }

    /// And the slash, which breaks the times like a dash when it stands alone.
    private static let dashes: Set<Unicode.Scalar> = ["—", "–", "―", "-", "/"]
    private static let decoration: Set<Character> = ["*", "_", "`", "~", "\\"]
    /// Symbols that are read out, so they stay even when they stand alone.
    private static let spokenSymbols: Set<Character> = ["%", "&", "#", "@", "+", "=", "$", "€", "£", "¥", "<", ">", "≥", "≤", "≠", "±", "×", "÷", "°", "½", "©", "®", "™"]

    private static func cleanWord(_ word: String) -> String {
        var characters = word.filter { !isPictogram($0) }
        while let first = characters.first, decoration.contains(first) || isDash(first) && !isMeaningful(characters) {
            characters.removeFirst()
        }
        var endsInDash = false
        while let last = characters.last, decoration.contains(last) || isDash(last) {
            if isDash(last) { endsInDash = true }
            characters.removeLast()
        }
        if endsInDash, characters.last?.isPunctuation == false { characters += "," }
        characters = characters
            .replacingOccurrences(of: "[\"“”„«»]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "</?(?=[A-Za-z!?])([^<>]*)>?", with: " $1 ", options: .regularExpression)
            .replacingOccurrences(of: "(?<=\\d)[–—](?=\\d)", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "[—–―]", with: ", ", options: .regularExpression)
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        // "run(x)" and "reset()", where the brackets are not around a phrase.
        if characters.dropFirst().contains("(") {
            characters = characters.filter { $0 != ")" }.replacingOccurrences(of: "(", with: " ").trimmingCharacters(in: .whitespaces)
        }
        let isHeard = characters.contains { $0.isLetter || $0.isNumber || spokenSymbols.contains($0) }
        return isHeard ? characters : ""
    }

    private static func isDash(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy(dashes.contains)
    }

    /// A minus sign, or the start of a path.
    private static func isMeaningful(_ word: String) -> Bool {
        let second = word.dropFirst().first
        return word.first == "-" && second?.isNumber == true || word.first == "/" && second?.isLetter == true
    }

    /// Emoji, arrows, box drawing, ticks and bullets.
    private static func isPictogram(_ character: Character) -> Bool {
        guard !spokenSymbols.contains(character), let scalar = character.unicodeScalars.first else { return false }
        if character == "•" || (0x2190...0x21FF).contains(scalar.value) { return true }
        return scalar.value > 0x2000 && (scalar.properties.isEmojiPresentation || scalar.properties.generalCategory == .otherSymbol)
    }

    // MARK: Word times

    /// The start of each token from the service's own word times, or nil when they cannot be trusted.
    func starts(from markers: [(start: Double, range: NSRange)]) -> [Double?]? {
        var starts = [Double?](repeating: nil, count: tokens.count)
        var latest = 0.0
        for marker in markers {
            guard marker.range.location != NSNotFound, NSMaxRange(marker.range) <= spoken.utf16.count,
                  let index = tokens.lastIndex(where: { $0.range.location <= marker.range.location }) else { return nil }
            // One time for the first several words marks a recording, which leaves later times wrong.
            if marker.range.location == 0, marker.start == 0, tokens.count > 1,
               NSMaxRange(marker.range) >= NSMaxRange(tokens[1].range) { return nil }
            guard marker.start >= latest else { return nil }
            latest = marker.start
            // Only a word's first time counts: the later pieces of one such as "2.4.1" come with misplaced ranges.
            if starts[index] == nil { starts[index] = marker.start }
        }
        let found = starts.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
        return found * 10 >= tokens.count * 7 ? starts : nil
    }

    /// Token starts worked out from the sound, for a voice whose times the service does not give: the time spent
    /// speaking is shared out by the length of the words, and punctuation is lined up with the pauses.
    /// An estimate; changelog/2026-12-11_siri-speech.md has how far off it is.
    func estimatedStarts(samples: [Int16], sampleRate: Double) -> [Double] {
        let frame = max(1, Int(sampleRate / 100))
        let levels = stride(from: 0, to: samples.count, by: frame).map { start -> Double in
            let slice = samples[start..<min(start + frame, samples.count)]
            return (slice.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(slice.count)).squareRoot()
        }
        let threshold = (levels.max() ?? 0) * 0.03
        guard let first = levels.firstIndex(where: { $0 > threshold }),
              let last = levels.lastIndex(where: { $0 > threshold }), last > first else {
            return tokens.map { _ in 0 }
        }

        // Pauses of 160 ms or more, and how much speech comes before each.
        struct Gap { let start: Int; let end: Int; let spokenBefore: Double }
        var gaps: [Gap] = []
        var silent = 0
        var quietStart: Int?
        for index in first...(last + 1) {
            if index <= last, levels[index] <= threshold {
                if quietStart == nil { quietStart = index }
            } else if let start = quietStart {
                if index - start >= 16 {
                    gaps.append(Gap(start: start, end: index, spokenBefore: Double(start - first - silent)))
                    silent += index - start
                }
                quietStart = nil
            }
        }
        let speech = Double(last + 1 - first - silent)

        let weights = tokens.map { Self.weight((spoken as NSString).substring(with: $0.range)) }
        let total = max(weights.reduce(0, +), 0.001)
        var before = [0.0]
        for weight in weights { before.append(before[before.count - 1] + weight / total * speech) }

        // Line up the longest pauses first, each with the nearest punctuation that keeps the order.
        var anchors: [(token: Int, gap: Gap)] = []
        let breaks = tokens.indices.dropLast().filter {
            (spoken as NSString).substring(with: tokens[$0].range).last?.isPunctuation == true
        }
        for gap in gaps.sorted(by: { $0.end - $0.start > $1.end - $1.start }).prefix(breaks.count) {
            let candidates = breaks.filter { token in
                anchors.allSatisfy { ($0.token < token) == ($0.gap.start < gap.start) && $0.token != token }
            }
            guard let nearest = candidates.min(by: {
                abs(before[$0 + 1] - gap.spokenBefore) < abs(before[$1 + 1] - gap.spokenBefore)
            }), abs(before[nearest + 1] - gap.spokenBefore) < max(60, speech * 0.2) else { continue }
            anchors.append((nearest, gap))
        }
        anchors.sort { $0.token < $1.token }

        /// The frame at which `amount` frames of speech have been heard.
        func frameIndex(after amount: Double) -> Double {
            var position = Double(first) + amount
            for gap in gaps where gap.spokenBefore <= amount { position += Double(gap.end - gap.start) }
            return position
        }
        var starts: [Double] = []
        var segmentToken = 0
        var segmentSpeech = 0.0
        for stop in anchors.map({ (token: $0.token + 1, speech: $0.gap.spokenBefore) }) + [(token: tokens.count, speech: speech)] {
            let share = max(before[stop.token] - before[segmentToken], 0.001)
            for token in segmentToken..<stop.token {
                let amount = segmentSpeech + (before[token] - before[segmentToken]) / share * (stop.speech - segmentSpeech)
                starts.append(frameIndex(after: amount) * Double(frame) / sampleRate)
            }
            segmentToken = stop.token
            segmentSpeech = stop.speech
        }
        return starts
    }

    /// How long a word takes to say, in arbitrary units: its letters, with digits and capitals spelled out.
    private static func weight(_ word: String) -> Double {
        var weight = 1.0
        let letters = word.filter(\.isLetter)
        let spelled = letters.count > 1 && letters.count <= 5 && letters.allSatisfy(\.isUppercase)
        for character in word {
            if character.isNumber { weight += 3.5 }
            else if character.isLetter { weight += spelled ? 3 : (character.isASCII || character.utf8.count == 2 ? 1 : 3) }
            else if spokenSymbols.contains(character) { weight += 5 }
        }
        // "two point four point one"
        let characters = Array(word)
        for index in characters.indices.dropFirst().dropLast()
        where characters[index] == "." && characters[index - 1].isNumber && characters[index + 1].isNumber { weight += 4 }
        return weight
    }
}
