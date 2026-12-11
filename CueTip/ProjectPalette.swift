import AppKit

struct ProjectIdentity {
    let key: String
    let name: String
    let abbreviation: String
    let color: NSColor
}

struct ThreadIdentity {
    let label: String
    let color: NSColor
}

/// Stable per-project and per-thread colours/labels, assigned on first sight and persisted forever.
@MainActor
final class ProjectPalette {
    static let shared = ProjectPalette()
    static let defaultsKey = "responseCards.palette"

    private struct ProjectRecord: Codable {
        var name: String
        var abbreviation: String
        var colorHex: String
        var sessions: [String]
    }
    private struct Stored: Codable {
        var projects: [String: ProjectRecord] = [:]
        var order: [String] = []
    }

    private static let clipboardKey = "clipboard"
    private static let projectHexes = ["#ffb547", "#4fd1c5", "#b49cff"]
    private static let threadHexes = ["#ffffff", "#ff6fa3", "#4f9dff", "#9be15d"]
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
            return ProjectIdentity(key: key, name: rec.name, abbreviation: rec.abbreviation, color: Self.color(hex: rec.colorHex))
        }
        let name = (root as NSString).lastPathComponent
        let hex = nextProjectHex()
        stored.projects[key] = ProjectRecord(name: name, abbreviation: Self.abbreviation(for: name), colorHex: hex, sessions: [])
        stored.order.append(key)
        save()
        let rec = stored.projects[key]!
        return ProjectIdentity(key: key, name: rec.name, abbreviation: rec.abbreviation, color: Self.color(hex: hex))
    }

    func thread(forSession session: String?, in project: ProjectIdentity) -> ThreadIdentity {
        guard let session, !session.isEmpty else {
            return ThreadIdentity(label: "—", color: Self.color(hex: Self.threadHexes[0]))
        }
        guard var rec = stored.projects[project.key] else {
            // Clipboard or unknown project: no persisted record, treat as the first thread.
            return ThreadIdentity(label: "thread 1", color: Self.color(hex: Self.threadHexes[0]))
        }
        var index = rec.sessions.firstIndex(of: session)
        if index == nil {
            rec.sessions.append(session)
            stored.projects[project.key] = rec
            save()
            index = rec.sessions.count - 1
        }
        let i = index!
        return ThreadIdentity(label: "thread \(i + 1)", color: Self.threadColor(index: i))
    }

    // MARK: - Colours

    private static func threadColor(index: Int) -> NSColor {
        if index < threadHexes.count { return color(hex: threadHexes[index]) }
        let hue = (Double(index) * 137.508).truncatingRemainder(dividingBy: 360) / 360
        return NSColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1)
    }

    private func nextProjectHex() -> String {
        let used = Set(stored.projects.values.map(\.colorHex))
        if let fixed = Self.projectHexes.first(where: { !used.contains($0) }) { return fixed }
        let usedHues = used.map { Self.hue(ofHex: $0) }
        var n = stored.order.count
        for _ in 0..<720 {
            let hue = (Double(n) * 137.508).truncatingRemainder(dividingBy: 360)
            n += 1
            let clear = usedHues.allSatisfy { Self.hueDistance($0, hue) >= 25 }
            if clear { return Self.hex(hue: hue) }
        }
        return Self.hex(hue: (Double(n) * 137.508).truncatingRemainder(dividingBy: 360))
    }

    private static func hueDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    private static func hex(hue: Double) -> String {
        let c = NSColor(hue: hue / 360, saturation: 0.6, brightness: 1.0, alpha: 1).usingColorSpace(.sRGB)!
        return String(format: "#%02x%02x%02x", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }

    private static func hue(ofHex hex: String) -> Double {
        Double(color(hex: hex).usingColorSpace(.sRGB)!.hueComponent) * 360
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
