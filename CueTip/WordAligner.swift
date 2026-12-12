import Foundation

/// A spoken word matched onto the text.
///
/// `index` is the token index in the full item text (the same indexing as `WordAligner.wordRanges(in:)`), `range` is in
/// full-text UTF-16. `start` and `end` are media seconds on the current player's timeline: the same clock as
/// `MP3StreamPlayer.currentTime`, so after a restart they are relative to the restarted stream.
struct AlignedWord: Equatable {
    let index: Int
    let range: NSRange
    let start: TimeInterval
    let end: TimeInterval
}

/// Matches timed words from the speech backend onto word ranges of the spoken text.
///
/// Inworld reports whitespace-delimited words, so the text is tokenised the same way: a path such as
/// `/Users/tal/docs/spec.md` or a compound such as `state-of-the-art` is one token on both sides. Both sides
/// are normalised to lowercase alphanumerics before comparison.
struct WordAligner {
    /// Tokens searched past the cursor for a timed word.
    private static let lookahead = 6
    /// Extra tokens searched per consecutive miss, so one unmatched word cannot stall the rest of the chunk.
    private static let missWidening = 6
    private static let maxWindow = 64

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

    init(text: String) {
        tokens = WordAligner.tokenize(text)
    }

    /// Greedy normalized match starting at the first token at or after `textOffset` (or the running cursor,
    /// whichever is later). The search window is 6 tokens and widens by 6 for each consecutive unmatched word
    /// (capped at 64), so expansions the TTS adds ("twenty twenty six" for "2026") or text it skips do not
    /// freeze the highlight.
    mutating func align(_ words: [WordTiming], textOffset: Int, timeOffset: TimeInterval) {
        if cursor < tokens.count, tokens[cursor].range.location < textOffset {
            if let first = tokens.firstIndex(where: { $0.range.location >= textOffset }) {
                cursor = first
            } else {
                cursor = tokens.count
            }
            consecutiveMisses = 0
        }
        for word in words where !SpeechMarkup.isTag(word.word) {
            let key = WordAligner.normalize(word.word)
            guard !key.isEmpty, cursor < tokens.count else { continue }
            let window = min(Self.maxWindow, Self.lookahead + consecutiveMisses * Self.missWidening)
            let limit = min(tokens.count, cursor + window)
            guard let hit = (cursor..<limit).first(where: { tokens[$0].normalized == key }) else {
                consecutiveMisses += 1
                continue
            }
            consecutiveMisses = 0
            insert(Entry(
                index: hit,
                start: word.start + timeOffset,
                end: max(word.start, word.end) + timeOffset,
                range: tokens[hit].range
            ))
            cursor = hit + 1
        }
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
