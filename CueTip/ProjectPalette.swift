import AppKit

struct ProjectIdentity {
    let key: String
    let name: String
    let abbreviation: String
    let color: NSColor
}

/// Project colours are derived deterministically from the project name; thread labels are
/// assigned on first sight and persisted.
@MainActor
final class ProjectPalette {
    static let shared = ProjectPalette()
    static let defaultsKey = "responseCards.palette"

    private struct ProjectRecord: Codable {
        var name: String
        var abbreviation: String
        var sessions: [String]
    }
    private struct Stored: Codable {
        var projects: [String: ProjectRecord] = [:]
        var order: [String] = []
    }

    private static let clipboardKey = "clipboard"
    private static let turnHexes = ["#ff6fa3", "#4f9dff", "#9be15d"]
    private static let greyHex = "#9aa6b2"

    private let defaults: UserDefaults
    private var stored: Stored

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = decoded
        } else {
            stored = Stored()
        }
    }

    func project(forDirectory directory: String?) -> ProjectIdentity {
        guard let directory, !directory.isEmpty else {
            return ProjectIdentity(key: Self.clipboardKey, name: "Clipboard", abbreviation: "CLP",
                                   color: Self.color(hex: Self.greyHex))
        }
        let root = Self.projectRoot(of: directory)
        let key = root
        if let rec = stored.projects[key] {
            return ProjectIdentity(key: key, name: rec.name, abbreviation: rec.abbreviation, color: Self.projectColor(for: rec.name))
        }
        let name = (root as NSString).lastPathComponent
        let rec = ProjectRecord(name: name, abbreviation: Self.abbreviation(for: name), sessions: [])
        stored.projects[key] = rec
        stored.order.append(key)
        save()
        return ProjectIdentity(key: key, name: rec.name, abbreviation: rec.abbreviation, color: Self.projectColor(for: name))
    }

    func threadLabel(forSession session: String?, in project: ProjectIdentity) -> String {
        guard let session, !session.isEmpty else { return "—" }
        guard var rec = stored.projects[project.key] else {
            return "thread 1"
        }
        if let index = rec.sessions.firstIndex(of: session) {
            return "thread \(index + 1)"
        }
        rec.sessions.append(session)
        stored.projects[project.key] = rec
        save()
        return "thread \(rec.sessions.count)"
    }

    // MARK: - Colours

    static func turnColor(index: Int) -> NSColor {
        color(hex: turnHexes[index % turnHexes.count])
    }

    /// Same name → same colour, across launches and machines. Uses FNV-1a because Swift's
    /// `hashValue` is randomly seeded per process.
    static func projectColor(for name: String) -> NSColor {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in name.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let hue = Double(hash % 3600) / 10
        return NSColor(hue: hue / 360, saturation: 0.6, brightness: 1.0, alpha: 1)
    }

    static func color(hex: String) -> NSColor {
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let v = UInt32(s, radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                       blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    // MARK: - Names

    /// Nearest ancestor (including itself) containing `.git` as a directory or file; else the directory itself.
    static func projectRoot(of directory: String) -> String {
        let fm = FileManager.default
        var url = URL(fileURLWithPath: directory).standardizedFileURL
        while true {
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return URL(fileURLWithPath: directory).standardizedFileURL.path
    }

    static func abbreviation(for name: String) -> String {
        var words: [String] = []
        for chunk in name.split(whereSeparator: { "-_. ".contains($0) }) {
            var current = ""
            var prev: Character?
            for ch in chunk {
                if let p = prev, ch.isUppercase, p.isLowercase || p.isNumber, !current.isEmpty {
                    words.append(current); current = ""
                }
                current.append(ch)
                prev = ch
            }
            if !current.isEmpty { words.append(current) }
        }
        guard !words.isEmpty else { return String(name.prefix(3)).uppercased() }
        if words.count == 1 { return String(words[0].prefix(3)).uppercased() }
        return String(words.prefix(3).compactMap(\.first)).uppercased()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
