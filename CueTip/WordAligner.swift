import Foundation

/// A word as reported by a speech engine, in seconds from the start of its request.
struct WordTiming: Sendable, Equatable {
    let word: String
    let start: TimeInterval
    let end: TimeInterval
}

/// A spoken word matched onto the text.
///
/// `index` is the token index in the full item text (the same indexing as `WordAligner.wordRanges(in:)`), `range` is in
/// full-text UTF-16. `start` and `end` are media seconds on the current player's timeline: the same clock as
/// `SpeechPlayer.currentTime`, so after a restart they are relative to the restarted stream.
struct AlignedWord: Equatable {
    let index: Int
    let range: NSRange
    let start: TimeInterval
    let end: TimeInterval
}

/// Matches timed words from the speech backend onto word ranges of the spoken text.
///
/// Engines report whitespace-delimited words, so the text is tokenised the same way: a path such as
/// `/Users/tal/docs/spec.md` or a compound such as `state-of-the-art` is one token on both sides. Both sides
/// are normalised to lowercase alphanumerics before comparison.
struct WordAligner {
    /// Tokens searched past the cursor for a timed word.
    private static let lookahead = 6
    /// Extra tokens searched per consecutive miss, so one unmatched word cannot stall the rest of the chunk.
    private static let missWidening = 6
    private static let maxWindow = 64
    /// Reported word ends and the audio's length can disagree by a rounding step.
    private static let deliveredTolerance: TimeInterval = 0.05

    private struct Token {
        let range: NSRange
        let normalized: String
    }

    private struct Entry {
        let index: Int
        let start: TimeInterval
        let end: TimeInterval
        let range: NSRange
    }

    private let tokens: [Token]
    private var entries: [Entry] = []
    private var cursor = 0
    private var consecutiveMisses = 0
    /// Words that may begin a token spoken as several words, on the player's timeline, kept until a later batch of the
    /// same request brings the rest.
    private var unfinished: (words: [WordTiming], textRange: NSRange)?

    init(text: String) {
        tokens = WordAligner.tokenize(text)
    }

    /// Greedy normalized match within the request's UTF-16 range. A spoken expansion near the end must
    /// never match a word in the next request. The search window widens by 6 for each consecutive miss
    /// (capped at 64), so expansions the TTS adds ("twenty twenty six" for "2026") or text it skips do not
    /// freeze the highlight.
    ///
    /// A token the engine splits ("pass.One" spoken as "pass." and "One") is matched by its parts together. Missing it
    /// would leave the parts to match the same words further on, and the highlight would run ahead of the voice.
    mutating func align(_ words: [WordTiming], in textRange: NSRange, timeOffset: TimeInterval) {
        while cursor < tokens.count, tokens[cursor].range.location < textRange.location {
            cursor += 1
            consecutiveMisses = 0
        }
        var words = words.map {
            WordTiming(word: $0.word, start: $0.start + timeOffset, end: max($0.start, $0.end) + timeOffset)
        }
        if let unfinished, unfinished.textRange == textRange { words = unfinished.words + words }
        unfinished = nil
        match(words, in: textRange, delivery: .partial)
    }

    /// Matches words still held for the rest of a token, once their request has delivered all its words.
    mutating func finishRequest() {
        guard let held = unfinished else { return }
        unfinished = nil
        match(held.words, in: held.textRange, delivery: .complete)
    }

    /// Whether more words of the same request can follow.
    private enum Delivery { case partial, complete }

    /// `words` are on the player's timeline.
    private mutating func match(_ words: [WordTiming], in textRange: NSRange, delivery: Delivery) {
        let end = NSMaxRange(textRange)
        var next = 0
        while next < words.count {
            guard cursor < tokens.count, NSMaxRange(tokens[cursor].range) <= end else { break }
            let word = words[next]
            let key = WordAligner.normalize(word.word)
            guard !key.isEmpty else {
                next += 1
                continue
            }
            switch Self.join(words[next...], into: tokens[cursor].normalized) {
            case .whole(let last):
                consecutiveMisses = 0
                insert(Entry(index: cursor, start: word.start, end: words[last].end, range: tokens[cursor].range))
                cursor += 1
                next = last + 1
                continue
            case .unfinished where delivery == .partial:
                unfinished = (Array(words[next...]), textRange)
                return
            case .unfinished, .different:
                next += 1
            }
            let window = min(Self.maxWindow, Self.lookahead + consecutiveMisses * Self.missWidening)
            let limit = min(tokens.count, cursor + window)
            guard let hit = (cursor..<limit).first(where: {
                NSMaxRange(tokens[$0].range) <= end && tokens[$0].normalized == key
            }) else {
                consecutiveMisses += 1
                continue
            }
            consecutiveMisses = 0
            insert(Entry(
                index: hit,
                start: word.start,
                end: word.end,
                range: tokens[hit].range
            ))
            cursor = hit + 1
        }
    }

    private enum Join {
        /// The words up to and including the one at `last` make up the token.
        case whole(last: Int)
        /// Every word fits so far, but the token goes on.
        case unfinished
        case different
    }

    /// Whether the first words, one or several, spell out `token`.
    private static func join(_ words: ArraySlice<WordTiming>, into token: String) -> Join {
        var joined = ""
        for index in words.indices {
            joined += normalize(words[index].word)
            if joined == token { return .whole(last: index) }
            guard token.hasPrefix(joined) else { return .different }
        }
        return .unfinished
    }

    /// Forgets the words of a request that failed partway and were not fully delivered, so another request can speak them.
    ///
    /// `textOffset` is where the failed request's text starts and `time` is where its audio ended. Returns the UTF-16
    /// offset just after the last word that was delivered whole, or `textOffset` if none was.
    mutating func discardWords(after time: TimeInterval, textOffset: Int) -> Int {
        entries.removeAll { $0.range.location >= textOffset && $0.end > time + Self.deliveredTolerance }
        consecutiveMisses = 0
        unfinished = nil
        guard let last = entries.filter({ $0.range.location >= textOffset }).max(by: { $0.index < $1.index }) else {
            cursor = tokens.firstIndex { $0.range.location >= textOffset } ?? tokens.count
            return textOffset
        }
        cursor = last.index + 1
        return NSMaxRange(last.range)
    }

    /// The last aligned word whose start time is at or before `time`.
    func range(at time: TimeInterval) -> NSRange? {
        entry(at: time)?.range
    }

    /// The last aligned word whose start time is at or before `time`, with its token index and timing.
    func word(at time: TimeInterval) -> AlignedWord? {
        guard let entry = entry(at: time) else { return nil }
        return AlignedWord(index: entry.index, range: entry.range, start: entry.start, end: entry.end)
    }

    /// Word ranges of `text` in UTF-16, using the aligner's own tokenizer, so array indices equal `AlignedWord.index`.
    static func wordRanges(in text: String) -> [NSRange] {
        tokenize(text).map(\.range)
    }

    private func entry(at time: TimeInterval) -> Entry? {
        var low = 0, high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : entries[low - 1]
    }

    private mutating func insert(_ entry: Entry) {
        if let last = entries.last, last.start > entry.start {
            let index = entries.firstIndex(where: { $0.start > entry.start }) ?? entries.count
            entries.insert(entry, at: index)
        } else {
            entries.append(entry)
        }
    }

    /// Whitespace-delimited tokens with UTF-16 ranges. Leading and trailing non-alphanumerics are trimmed from
    /// the highlighted range; tokens with no alphanumerics at all (a lone "-" or "—") are dropped.
    private static func tokenize(_ text: String) -> [Token] {
        let ns = text as NSString
        let length = ns.length
        var result: [Token] = []
        var index = 0
        while index < length {
            while index < length, isWhitespace(ns.character(at: index)) { index += 1 }
            guard index < length else { break }
            let start = index
            while index < length, !isWhitespace(ns.character(at: index)) { index += 1 }
            let raw = NSRange(location: start, length: index - start)
            let substring = ns.substring(with: raw)
            let normalized = normalize(substring)
            guard !normalized.isEmpty else { continue }
            result.append(Token(range: trimmedRange(raw, in: ns), normalized: normalized))
        }
        return result
    }

    private static func trimmedRange(_ range: NSRange, in ns: NSString) -> NSRange {
        let core = ns.substring(with: range)
        let alnum = CharacterSet.alphanumerics
        guard let first = core.unicodeScalars.firstIndex(where: { alnum.contains($0) }),
              let last = core.unicodeScalars.lastIndex(where: { alnum.contains($0) }) else { return range }
        let lead = core.unicodeScalars[core.unicodeScalars.startIndex..<first].reduce(0) { $0 + $1.utf16.count }
        let body = core.unicodeScalars[first...last].reduce(0) { $0 + $1.utf16.count }
        return NSRange(location: range.location + lead, length: body)
    }

    private static func isWhitespace(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    private static func normalize(_ string: String) -> String {
        String(string.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
