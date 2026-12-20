import Foundation

enum MarkdownStrip {
    /// Deterministic, pure. Removes heading #'s, emphasis/strike markers, link syntax ([t](u) -> t), images, HTML tags, blockquote '>', list bullets/numbers (keeps items as sentences, ends each with '.' if no terminal punctuation), table pipes/separator rows (rows -> 'a, b, c.'), inline code backticks (keeps content), fenced code blocks -> "(code block, N lines, LANG)" ; collapses whitespace; keeps paragraph breaks as "\n\n".
    static func strip(_ markdown: String) -> String {
        var parser = BlockParser()
        parser.parse(markdown)
        var text = parser.output()
        text = replace(Patterns.excessNewlines, in: text, with: "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Regex helpers

private func makeRegex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    // Patterns are compile-time constants; a failure is a programmer error.
    try! NSRegularExpression(pattern: pattern, options: options)
}

private func replace(_ regex: NSRegularExpression, in string: String, with template: String) -> String {
    regex.stringByReplacingMatches(
        in: string, options: [], range: NSRange(string.startIndex..., in: string), withTemplate: template)
}

private func firstMatch(_ regex: NSRegularExpression, in string: String) -> NSTextCheckingResult? {
    regex.firstMatch(in: string, options: [], range: NSRange(string.startIndex..., in: string))
}

private func group(_ match: NSTextCheckingResult, _ index: Int, in string: String) -> String? {
    guard index < match.numberOfRanges, let range = Range(match.range(at: index), in: string) else { return nil }
    return String(string[range])
}

private enum Patterns {
    static let excessNewlines = makeRegex("\\n{3,}")
    static let fence = makeRegex("^\\s*(```+|~~~+)\\s*([^\\s`]*)")
    static let heading = makeRegex("^\\s{0,3}#{1,6}(?:\\s+(.*?))?(?:\\s+#+)?\\s*$")
    static let rule = makeRegex("^\\s{0,3}([-*_])(?:\\s*\\1){2,}\\s*$")
    static let setextUnderline = makeRegex("^\\s{0,3}=+\\s*$")
    static let blockquote = makeRegex("^\\s*(?:>\\s?)+")
    static let listItem = makeRegex("^\\s*(?:[-*+]|\\d{1,9}[.)])\\s+(.*)$")
    static let taskBox = makeRegex("^\\[[ xX]\\]\\s+")
    static let tableSeparator = makeRegex("^\\s*\\|?\\s*:?-+:?\\s*(?:\\|\\s*:?-+:?\\s*)*\\|?\\s*$")
    static let indentedCode = makeRegex("^(?: {4}|\\t)")

    static let image = makeRegex("!\\[([^\\]]*)\\]\\([^)]*\\)")
    static let link = makeRegex("\\[([^\\]]*)\\](?:\\([^)]*\\)|\\[[^\\]]*\\])")
    static let autolink = makeRegex("<((?:https?|ftp|mailto):[^>\\s]+)>")
    static let bareURL = makeRegex("\\bhttps?://[^\\s<>()\\[\\]\"']+")
    static let htmlTag = makeRegex("</?[A-Za-z][^>]*>|<!--.*?-->|<![A-Za-z][^>]*>")
    static let boldStar = makeRegex("\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*")
    static let boldUnderscore = makeRegex("(?<![\\p{L}\\p{N}_])__(?=\\S)(.+?)(?<=\\S)__(?![\\p{L}\\p{N}_])")
    static let strike = makeRegex("~~(?=\\S)(.+?)(?<=\\S)~~")
    static let emStar = makeRegex("(?<![\\p{L}\\p{N}*])\\*(?=[^\\s*])(.+?)(?<=[^\\s*])\\*(?![\\p{L}\\p{N}*])")
    static let emUnderscore = makeRegex("(?<![\\p{L}\\p{N}_])_(?=[^\\s_])(.+?)(?<=[^\\s_])_(?![\\p{L}\\p{N}_])")
    static let escape = makeRegex("\\\\([\\\\`*_~\\[\\]#|>])")
    static let horizontalSpace = makeRegex("[ \\t]+")
}

// MARK: - Inline

private enum Inline {
    private static let codeOrMarker = #/(`+)(.+?)\1|\u{E000}/#.dotMatchesNewlines().matchingSemantics(.unicodeScalar)
    private static let placeholder = #/\u{E000}([0-9]+)\u{E001}/#.matchingSemantics(.unicodeScalar)

    static func strip(_ input: String) -> String {
        // Protect code spans and literal marker characters in the same pass.
        var spans: [String] = []
        var text = input
        if input.utf8.contains(UInt8(ascii: "`")) {
            text = input.replacing(codeOrMarker) { match in
                let content = match.2 ?? match.0
                spans.append(content.trimmingCharacters(in: .whitespaces))
                return "\u{E000}\(spans.count - 1)\u{E001}"
            }
        }

        text = replace(Patterns.image, in: text, with: "$1")
        text = replace(Patterns.link, in: text, with: "$1")
        text = replaceURLs(Patterns.autolink, in: text, group: 1)
        text = replace(Patterns.htmlTag, in: text, with: "")
        text = replaceURLs(Patterns.bareURL, in: text, group: 0)
        text = replace(Patterns.boldStar, in: text, with: "$1")
        text = replace(Patterns.boldUnderscore, in: text, with: "$1")
        text = replace(Patterns.strike, in: text, with: "$1")
        text = replace(Patterns.emStar, in: text, with: "$1")
        text = replace(Patterns.emUnderscore, in: text, with: "$1")
        text = replace(Patterns.escape, in: text, with: "$1")
        text = replace(Patterns.horizontalSpace, in: text, with: " ")

        // Restore once. Code can itself contain text that looks like another placeholder.
        if !spans.isEmpty {
            text = text.replacing(placeholder) { match in
                guard let index = Int(match.1), spans.indices.contains(index) else { return String(match.0) }
                return spans[index]
            }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Replaces URL matches with their host name (or the URL itself when it has none).
    private static func replaceURLs(_ regex: NSRegularExpression, in string: String, group index: Int) -> String {
        var result = ""
        var cursor = string.startIndex
        let matches = regex.matches(in: string, options: [], range: NSRange(string.startIndex..., in: string))
        for match in matches {
            guard let whole = Range(match.range, in: string), let urlRange = Range(match.range(at: index), in: string)
            else { continue }
            result += string[cursor..<whole.lowerBound]
            var raw = String(string[urlRange])
            var trailing = ""
            while let last = raw.last, ".,;:!?".contains(last) {
                trailing = String(last) + trailing
                raw.removeLast()
            }
            if raw.hasPrefix("mailto:") {
                result += String(raw.dropFirst("mailto:".count))
            } else {
                result += URL(string: raw)?.host ?? raw
            }
            result += trailing
            cursor = whole.upperBound
        }
        result += string[cursor...]
        return result
    }
}

// MARK: - Blocks

private struct BlockParser {
    private enum Block {
        case paragraph(String)
        case lines([String])   // list items or table rows, one per line
        case single(String)    // heading or code description
    }

    private var blocks: [Block] = []
    private var paragraph: [String] = []
    private var listItems: [String] = []

    func output() -> String {
        blocks.map { block -> String in
            switch block {
            case .paragraph(let text), .single(let text): return text
            case .lines(let lines): return lines.joined(separator: "\n")
            }
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    mutating func parse(_ markdown: String) {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var i = 0
        var previousBlank = true

        while i < lines.count {
            let raw = lines[i]
            let isBlank = raw.trimmingCharacters(in: .whitespaces).isEmpty
            if isBlank {
                flushParagraph()
                previousBlank = true
                i += 1
                continue
            }

            // Fenced code.
            if let match = firstMatch(Patterns.fence, in: raw), let marker = group(match, 1, in: raw) {
                flushAll()
                let language = group(match, 2, in: raw) ?? ""
                let fenceChar = marker.first!
                var count = 0
                i += 1
                while i < lines.count {
                    let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(marker) && candidate.allSatisfy({ $0 == fenceChar }) { i += 1; break }
                    count += 1
                    i += 1
                }
                blocks.append(.single(Self.describeCode(lines: count, language: language)))
                previousBlank = false
                continue
            }

            // Indented code (only outside lists and paragraphs).
            if previousBlank, paragraph.isEmpty, listItems.isEmpty, firstMatch(Patterns.indentedCode, in: raw) != nil {
                var count = 0
                var pendingBlank = 0
                while i < lines.count {
                    let candidate = lines[i]
                    if candidate.trimmingCharacters(in: .whitespaces).isEmpty {
                        pendingBlank += 1
                    } else if firstMatch(Patterns.indentedCode, in: candidate) != nil {
                        count += pendingBlank + 1
                        pendingBlank = 0
                    } else {
                        break
                    }
                    i += 1
                }
                blocks.append(.single(Self.describeCode(lines: count, language: "")))
                previousBlank = true
                continue
            }

            // Blockquote prefix is dropped; the remainder is classified normally.
            var line = raw
            if let match = firstMatch(Patterns.blockquote, in: line), let range = Range(match.range, in: line) {
                line.removeSubrange(range)
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    flushParagraph()
                    i += 1
                    continue
                }
            }

            if firstMatch(Patterns.rule, in: line) != nil || firstMatch(Patterns.setextUnderline, in: line) != nil {
                flushAll()
                previousBlank = true
                i += 1
                continue
            }

            if let match = firstMatch(Patterns.heading, in: line) {
                flushAll()
                let text = Inline.strip(group(match, 1, in: line) ?? "")
                if !text.isEmpty { blocks.append(.single(text)) }
                previousBlank = false
                i += 1
                continue
            }

            // Tables: a row followed by a separator row.
            if line.contains("|"), i + 1 < lines.count, firstMatch(Patterns.tableSeparator, in: lines[i + 1]) != nil,
               lines[i + 1].contains("-") {
                flushAll()
                var rows: [String] = []
                var j = i
                while j < lines.count {
                    var rowLine = lines[j]
                    if let match = firstMatch(Patterns.blockquote, in: rowLine), let range = Range(match.range, in: rowLine) {
                        rowLine.removeSubrange(range)
                    }
                    if rowLine.trimmingCharacters(in: .whitespaces).isEmpty || !rowLine.contains("|") { break }
                    if j != i, firstMatch(Patterns.tableSeparator, in: rowLine) != nil, j == i + 1 {
                        j += 1
                        continue
                    }
                    if let row = Self.tableRow(rowLine) { rows.append(row) }
                    j += 1
                }
                if !rows.isEmpty { blocks.append(.lines(rows)) }
                i = j
                previousBlank = false
                continue
            }

            if let match = firstMatch(Patterns.listItem, in: line) {
                flushParagraph()
                var body = group(match, 1, in: line) ?? ""
                body = replace(Patterns.taskBox, in: body, with: "")
                listItems.append(body)
                previousBlank = false
                i += 1
                continue
            }

            // Continuation of the open list item (indented text).
            if !listItems.isEmpty, line.hasPrefix("  ") || line.hasPrefix("\t") {
                listItems[listItems.count - 1] += " " + line
                previousBlank = false
                i += 1
                continue
            }

            flushList()
            paragraph.append(line)
            previousBlank = false
            i += 1
        }
        flushAll()
    }

    private mutating func flushParagraph() {
        guard !paragraph.isEmpty else { return }
        let text = Inline.strip(paragraph.joined(separator: " "))
        paragraph.removeAll()
        if !text.isEmpty { blocks.append(.paragraph(text)) }
    }

    private mutating func flushList() {
        guard !listItems.isEmpty else { return }
        let items = listItems.map { Self.sentence(Inline.strip($0)) }.filter { !$0.isEmpty }
        listItems.removeAll()
        if !items.isEmpty { blocks.append(.lines(items)) }
    }

    private mutating func flushAll() {
        flushParagraph()
        flushList()
    }

    private static func describeCode(lines: Int, language: String) -> String {
        let noun = lines == 1 ? "line" : "lines"
        return language.isEmpty ? "(code block, \(lines) \(noun))" : "(code block, \(lines) \(noun), \(language))"
    }

    /// Ends the text with a period unless it already ends with terminal punctuation.
    private static func sentence(_ text: String) -> String {
        guard let last = text.last else { return "" }
        return ".!?:;\u{2026}".contains(last) ? text : text + "."
    }

    private static func tableRow(_ line: String) -> String? {
        var body = line.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") && !body.hasSuffix("\\|") { body.removeLast() }
        let cells = body.components(separatedBy: "|")
            .map { Inline.strip($0) }
            .filter { !$0.isEmpty }
        guard !cells.isEmpty else { return nil }
        let joined = cells.joined(separator: ", ")
        return ".!?".contains(joined.last!) ? joined : joined + "."
    }
}
