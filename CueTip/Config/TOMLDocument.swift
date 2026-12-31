import Foundation

enum TOMLValue: Equatable, Sendable {
    case string(String)
    case integer(Int)
    case float(Double)
    /// A boolean, as written. cue-tip's settings are never booleans, so this only serves error messages.
    case boolean(String)

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var number: Double? {
        switch self {
        case .integer(let value): return Double(value)
        case .float(let value): return value
        case .string, .boolean: return nil
        }
    }

    /// The value as TOML source.
    var source: String {
        switch self {
        case .string(let value): return Self.quoted(value)
        case .integer(let value): return String(value)
        case .float(let value): return "\(value)"
        case .boolean(let value): return value
        }
    }

    static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7f {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

struct TOMLError: LocalizedError, Equatable {
    /// From 1.
    let line: Int
    let message: String
    var errorDescription: String? { "line \(line): \(message)" }
}

/// A TOML file that can be edited in place: changing a value leaves every comment, blank line and other key as it was.
///
/// Reads the part of TOML that settings need: tables, dotted and quoted keys, one-line strings, numbers and booleans.
/// Arrays, inline tables, dates and multi-line strings are errors, so a file is never half understood. Errors never quote
/// a value, because it can be an API key.
struct TOMLDocument {
    struct Entry {
        let path: [String]
        let value: TOMLValue
        /// How many leading parts of `path` come from the `[table]` header above it.
        let tableDepth: Int
        /// Index into `lines`.
        let index: Int
        /// Where the value sits in its line, in characters.
        let columns: Range<Int>

        /// From 1.
        var line: Int { index + 1 }
        var name: String { path.joined(separator: ".") }
    }

    private var lines: [String]
    private(set) var entries: [[String]: Entry] = [:]
    private var headers: [[String]: Int] = [:]

    /// In the order of the file.
    var orderedEntries: [Entry] { entries.values.sorted { $0.index < $1.index } }

    init() { lines = [] }

    init(_ text: String) throws {
        // "\r\n" is a single Character, so it has to go before splitting on "\n".
        lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.first?.hasPrefix("\u{feff}") == true { lines[0].removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        try index()
    }

    var text: String { lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n" }

    subscript(path: [String]) -> TOMLValue? { entries[path]?.value }

    // MARK: Editing

    mutating func append(comment: String) {
        lines += comment.components(separatedBy: "\n").map { $0.isEmpty ? "#" : "# \($0)" }
    }

    /// Changes the value where it stands, or adds the key beside the others in its table. `note` becomes a comment
    /// after a value that is added.
    mutating func set(_ path: [String], to value: TOMLValue, note: String? = nil) throws {
        let comment = note.map { "  # \($0)" } ?? ""
        if let entry = entries[path] {
            var characters = Array(lines[entry.index])
            characters.replaceSubrange(entry.columns, with: Array(value.source))
            lines[entry.index] = String(characters)
        } else if let sibling = entries.values.filter({ $0.path.dropLast() == path.dropLast() }).max(by: { $0.index < $1.index }) {
            let key = path.dropFirst(sibling.tableDepth).map(Self.key).joined(separator: ".")
            lines.insert("\(key) = \(value.source)\(comment)", at: sibling.index + 1)
        } else {
            let table = Array(path.dropLast()), line = "\(Self.key(path[path.count - 1])) = \(value.source)\(comment)"
            if table.isEmpty {
                // Keys outside any table have to come before the first one.
                lines.insert(line, at: headers.values.min() ?? lines.count)
            } else if let header = headers[table] {
                lines.insert(line, at: header + 1)
            } else {
                if !lines.isEmpty { lines.append("") }
                lines += ["[\(table.map(Self.key).joined(separator: "."))]", line]
            }
        }
        try index()
    }

    /// Removes the key's whole line.
    mutating func remove(_ path: [String]) throws {
        guard let entry = entries[path] else { return }
        lines.remove(at: entry.index)
        try index()
    }

    private static func key(_ part: String) -> String {
        !part.isEmpty && part.unicodeScalars.allSatisfy(isBareKey) ? part : TOMLValue.quoted(part)
    }

    private static func isBareKey(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "_", "-": return true
        default: return false
        }
    }

    // MARK: Parsing

    private mutating func index() throws {
        entries = [:]
        headers = [:]
        var table: [String] = []
        for (index, line) in lines.enumerated() {
            var scanner = LineScanner(line, number: index + 1)
            scanner.skipSpace()
            if scanner.isAtEnd { continue }
            if scanner.take("[") {
                if scanner.take("[") { throw scanner.error("arrays of tables are not supported") }
                table = try scanner.keyPath()
                guard scanner.take("]") else { throw scanner.error("expected ] after the table name") }
                try scanner.finish()
                guard headers[table] == nil else { throw scanner.error("[\(table.joined(separator: "."))] appears twice") }
                guard entries[table] == nil else {
                    throw scanner.error("\(table.joined(separator: ".")) is already a value")
                }
                headers[table] = index
            } else {
                let path = table + (try scanner.keyPath())
                guard scanner.take("=") else { throw scanner.error("expected = after the key") }
                scanner.skipSpace()
                let start = scanner.position
                let value = try scanner.value()
                let columns = start..<scanner.position
                try scanner.finish()
                let name = path.joined(separator: ".")
                if let first = entries[path] { throw scanner.error("\(name) is already set on line \(first.line)") }
                entries[path] = Entry(path: path, value: value, tableDepth: table.count, index: index, columns: columns)
            }
        }
        for entry in orderedEntries {
            for depth in 1..<max(entry.path.count, 1) where entries[Array(entry.path.prefix(depth))] != nil {
                throw TOMLError(line: entry.line, message: "\(entry.path.prefix(depth).joined(separator: ".")) is already a value")
            }
        }
    }

    private struct LineScanner {
        private let characters: [Character]
        private let number: Int
        private(set) var position = 0

        init(_ line: String, number: Int) {
            characters = Array(line)
            self.number = number
        }

        /// Nothing but a comment is left.
        var isAtEnd: Bool { position >= characters.count || characters[position] == "#" }

        func error(_ message: String) -> TOMLError { TOMLError(line: number, message: message) }

        mutating func skipSpace() {
            while position < characters.count, characters[position] == " " || characters[position] == "\t" { position += 1 }
        }

        mutating func take(_ character: Character) -> Bool {
            guard position < characters.count, characters[position] == character else { return false }
            position += 1
            return true
        }

        mutating func finish() throws {
            skipSpace()
            guard isAtEnd else { throw error("unexpected text at the end of the line") }
        }

        mutating func keyPath() throws -> [String] {
            var path: [String] = []
            repeat {
                skipSpace()
                path.append(try keyPart())
                skipSpace()
            } while take(".")
            return path
        }

        private mutating func keyPart() throws -> String {
            guard position < characters.count else { throw error("expected a key") }
            if characters[position] == "\"" || characters[position] == "'" { return try string() }
            let start = position
            while position < characters.count, characters[position].unicodeScalars.allSatisfy(TOMLDocument.isBareKey) { position += 1 }
            guard position > start else { throw error("expected a key") }
            return String(characters[start..<position])
        }

        mutating func value() throws -> TOMLValue {
            guard !isAtEnd else { throw error("expected a value after =") }
            switch characters[position] {
            case "\"", "'": return .string(try string())
            case "[": throw error("arrays are not supported")
            case "{": throw error("inline tables are not supported")
            default: break
            }
            let start = position
            while position < characters.count, !" \t#".contains(characters[position]) { position += 1 }
            let word = String(characters[start..<position])
            if word == "true" || word == "false" { return .boolean(word) }
            // Swift's own parsers are looser than TOML ("1_", ".5", "0x1p3", "nan"), so the shape is checked first.
            if word.range(of: #"^[+-]?(0|[1-9](_?[0-9])*)(\.[0-9](_?[0-9])*)?([eE][+-]?[0-9](_?[0-9])*)?$"#,
                          options: .regularExpression) != nil {
                let digits = word.replacingOccurrences(of: "_", with: "")
                if let integer = Int(digits) { return .integer(integer) }
                if let float = Double(digits), float.isFinite { return .float(float) }
            }
            throw error("the value is not a number, and text needs quotes")
        }

        private mutating func string() throws -> String {
            let quote = characters[position]
            position += 1
            if position + 1 < characters.count, characters[position] == quote, characters[position + 1] == quote {
                throw error("multi-line strings are not supported")
            }
            var out = ""
            while position < characters.count {
                let character = characters[position]
                position += 1
                if character == quote { return out }
                guard character == "\\", quote == "\"" else {
                    out.append(character)
                    continue
                }
                guard position < characters.count else { break }
                let escape = characters[position]
                position += 1
                switch escape {
                case "\"", "\\": out.append(escape)
                case "n": out += "\n"
                case "r": out += "\r"
                case "t": out += "\t"
                case "b": out += "\u{8}"
                case "f": out += "\u{c}"
                case "u", "U":
                    let length = escape == "u" ? 4 : 8
                    guard position + length <= characters.count,
                          let code = UInt32(String(characters[position..<position + length]), radix: 16),
                          let scalar = Unicode.Scalar(code) else { throw error("bad \\\(escape) escape") }
                    out.unicodeScalars.append(scalar)
                    position += length
                default: throw error("unknown escape \\\(escape)")
                }
            }
            throw error("missing closing \(quote)")
        }
    }
}
