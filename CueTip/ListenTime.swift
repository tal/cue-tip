import Foundation

/// Listening-time estimates and short clock/age labels for response cards.
enum ListenTime {
    static let secondsPerWord: TimeInterval = 0.36

    static func estimate(text: String, rate: Double) -> TimeInterval {
        Double(WordAligner.wordRanges(in: text).count) * secondsPerWord / max(rate, 0.1)
    }

    /// Time left when speech resumes at `fromUTF16Offset` (words starting at or after it).
    static func remaining(text: String, fromUTF16Offset offset: Int, rate: Double) -> TimeInterval {
        let words = WordAligner.wordRanges(in: text).filter { $0.location >= offset }.count
        return Double(words) * secondsPerWord / max(rate, 0.1)
    }

    /// "0:35", "12:03". Rounds to the nearest second.
    static func clock(_ t: TimeInterval) -> String {
        let total = max(0, Int(t.rounded()))
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    /// "now", "3m ago", "2h ago", "4d ago".
    static func age(since: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(since))
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m ago" }
        if s < 86_400 { return "\(Int(s / 3600))h ago" }
        return "\(Int(s / 86_400))d ago"
    }
}

/// Card title/preview derived from the stable stripped original.
enum CardText {
    /// First sentence of the stripped text, on one line.
    static func title(from text: String) -> String {
        split(text).title
    }

    /// Text after the first sentence, on one line; the whole text if there is only one sentence.
    static func preview(from text: String) -> String {
        let parts = split(text)
        return parts.rest.isEmpty ? parts.title : parts.rest
    }

    private static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func split(_ text: String) -> (title: String, rest: String) {
        let stripped = MarkdownStrip.strip(text)
        let ns = stripped as NSString
        var firstEnd = ns.length
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.bySentences]) { _, range, _, stop in
            firstEnd = range.location + range.length
            stop.pointee = true
        }
        let title = oneLine(ns.substring(to: firstEnd))
        let rest = oneLine(ns.substring(from: firstEnd))
        return (title, rest)
    }
}
