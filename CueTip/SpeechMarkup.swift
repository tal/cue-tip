import Foundation

enum SpeechCueKind: String, Sendable, Equatable, Codable {
    /// Changes the delivery until the next instruction or `[reset]`.
    case instruction
    /// Returns to the voice's normal delivery.
    case reset
    /// One non-verbal sound at this point. Leaves the active instruction alone.
    case sound
}

/// An Inworld steering tag lifted out of a rewrite, so the text shown on screen stays free of `[tags]`.
struct SpeechCue: Sendable, Equatable, Codable {
    /// UTF-16 offset in the clean text of the character the tag goes in front of.
    let offset: Int
    /// The tag without its brackets, e.g. `say warmly`.
    let tag: String
    let kind: SpeechCueKind
}

/// Converts between a rewrite with inline `[tags]` and clean text plus cues.
enum SpeechMarkup {
    /// The sounds the rewrite prompt offers. Inworld treats bracketed text it does not know as an instruction.
    private static let sounds: Set<String> = ["laugh", "chuckle", "sigh"]

    /// A tag stands alone (not `items[index]` or `[label](url)`) and holds only words.
    private static let tagPattern = try! NSRegularExpression(
        pattern: #"(?<![^\s\]"“(])\[([A-Za-z][A-Za-z ,'’-]{0,199})\](?!\()"#)

    /// Splits a rewrite into the text to show and align against, and the cues to speak it with.
    static func parse(_ marked: String) -> (text: String, cues: [SpeechCue]) {
        let source = marked as NSString
        var clean = ""
        var cues: [SpeechCue] = []
        var pending: [(tag: String, kind: SpeechCueKind)] = []

        func append(_ segment: String) {
            var segment = Substring(segment)
            if !pending.isEmpty {
                // Removing a tag leaves the whitespace from both sides of it; keep one side.
                if clean.last?.isNewline ?? true {
                    segment = segment.drop(while: \.isWhitespace)
                } else if let last = clean.last, " \"“(".contains(last) {
                    segment = segment.drop(while: { $0 == " " })
                }
                if let first = segment.first, first.isNewline || ".,;:!?".contains(first) {
                    while clean.last == " " { clean.removeLast() }
                }
            }
            guard !segment.isEmpty else { return }
            place()
            clean += segment
        }
        func place() {
            let offset = clean.utf16.count
            cues += pending.map { SpeechCue(offset: offset, tag: $0.tag, kind: $0.kind) }
            pending.removeAll()
        }

        var position = 0
        for match in tagPattern.matches(in: marked, range: NSRange(location: 0, length: source.length)) {
            append(source.substring(with: NSRange(location: position, length: match.range.location - position)))
            let tag = source.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces).lowercased()
            pending.append((tag, kind(of: tag)))
            position = NSMaxRange(match.range)
        }
        append(source.substring(from: position))
        while clean.last == " " { clean.removeLast() }
        place()
        return (clean, cues)
    }

    /// The text to send to Inworld for `range` of the clean text, with its cues put back in place.
    ///
    /// Each request starts with normal delivery, so one that begins partway through (a later chunk, or a restart from a
    /// clicked word) opens with the instruction already in force there. Brackets in the text itself become
    /// parentheses, because Inworld would take them as steering and not say them.
    static func render(_ text: String, cues: [SpeechCue], in range: NSRange) -> String {
        let ns = text as NSString
        // History can contain invalid or out-of-order offsets. Keep tags at the same position
        // in their original order, and never insert a tag inside a UTF-16 surrogate pair.
        let cues = cues.filter { cue in
            guard (0...ns.length).contains(cue.offset) else { return false }
            return cue.offset == ns.length || !UTF16.isTrailSurrogate(ns.character(at: cue.offset))
        }.sorted { $0.offset < $1.offset }
        let end = NSMaxRange(range)
        var output = ""
        var position = range.location

        func insert(_ cue: SpeechCue) {
            if let last = output.last, !last.isWhitespace { output += " " }
            output += "[\(cue.tag)] "
        }
        func copy(to next: Int) {
            output += ns.substring(with: NSRange(location: position, length: next - position))
                .replacingOccurrences(of: "[", with: "(")
                .replacingOccurrences(of: "]", with: ")")
            position = next
        }

        if let active = cues.last(where: { $0.offset < range.location && $0.kind != .sound }), active.kind == .instruction {
            insert(active)
        }
        // A cue at the very end belongs to the next chunk, unless this is the end of the text.
        for cue in cues where cue.offset >= range.location && (cue.offset < end || (end == ns.length && cue.offset == end)) {
            copy(to: cue.offset)
            insert(cue)
        }
        copy(to: end)
        return output
    }

    /// Whether a timed "word" from Inworld is a steering tag. It reports each tag as a single bracketed token.
    static func isTag(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("[") && trimmed.hasSuffix("]")
    }

    private static func kind(of tag: String) -> SpeechCueKind {
        if tag == "reset" { return .reset }
        return sounds.contains(tag) ? .sound : .instruction
    }
}
