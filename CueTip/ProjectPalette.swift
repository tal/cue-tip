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

    /// For a script's text that belongs to no project: its title stands in for one. Nothing is saved.
    func project(forScriptTitled title: String?) -> ProjectIdentity {
        ProjectIdentity(key: "script:\(title ?? "")", name: title ?? "Script", abbreviation: Self.abbreviation(for: title ?? "Script"),
                        color: title.map(Self.projectColor) ?? Self.color(hex: Self.greyHex))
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

    /// The main checkout a directory belongs to, so a linked worktree (e.g. Claude's
    /// `claude-worktrees/eager-spence-1dede3`) is named after its repo, not its random folder.
    /// Falls back to the nearest `.git` ancestor, then the directory itself.
    nonisolated static func projectRoot(of directory: String) -> String {
        let local = localRoot(of: directory)
        return GitCommonDir.mainCheckout(of: local) ?? local
    }

    /// Nearest ancestor (including itself) containing `.git` as a directory or file; else the directory itself.
    nonisolated static func localRoot(of directory: String) -> String {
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

/// Resolves a checkout to its main repo by reading git's own files, the way `git rev-parse --git-common-dir`
/// does, without starting git: callers run on the main actor, and a subprocess there could stall the UI.
/// A linked worktree's `.git` is a file (`gitdir: <main>/.git/worktrees/<name>`) whose gitdir holds a
/// `commondir` file pointing at the main repo's `.git`; that `.git`'s parent is the real project folder.
/// Only definite answers are cached, so a failed read is tried again next time.
enum GitCommonDir {
    private enum Outcome { case mainCheckout(String), notLinkedWorktree, unreadable }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Outcome] = [:]

    static func mainCheckout(of directory: String) -> String? {
        lock.lock()
        let cached = cache[directory]
        lock.unlock()
        let outcome = cached ?? resolve(directory)
        switch (cached, outcome) {
        case (.some, _), (nil, .unreadable): break
        case (nil, _):
            lock.lock()
            cache[directory] = outcome
            lock.unlock()
        }
        if case .mainCheckout(let path) = outcome { return path }
        return nil
    }

    private static func url(_ path: String, relativeTo base: URL) -> URL {
        (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
    }

    private static func resolve(_ directory: String) -> Outcome {
        let fm = FileManager.default
        let dotGit = URL(fileURLWithPath: directory).appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) else { return .notLinkedWorktree }
        // A `.git` folder is a main checkout already.
        if isDirectory.boolValue { return .notLinkedWorktree }

        guard let gitFile = try? String(contentsOf: dotGit, encoding: .utf8) else { return .unreadable }
        guard let line = gitFile.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:") else {
            return .notLinkedWorktree
        }
        let gitDirPath = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        let gitDir = url(gitDirPath, relativeTo: URL(fileURLWithPath: directory))

        // No `commondir` (e.g. a submodule's `.git/modules/<name>`): the checkout is its own project.
        let commonDirFile = gitDir.appendingPathComponent("commondir")
        guard fm.fileExists(atPath: commonDirFile.path) else {
            return fm.fileExists(atPath: gitDir.path) ? .notLinkedWorktree : .unreadable
        }
        guard let rawCommon = try? String(contentsOf: commonDirFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !rawCommon.isEmpty else { return .unreadable }
        let commonDir = url(rawCommon, relativeTo: gitDir)
        // Normal repo: `<root>/.git` → `<root>`. A bare repo has no `.git` child, so it is the root itself.
        let root = commonDir.lastPathComponent == ".git" ? commonDir.deletingLastPathComponent() : commonDir
        return .mainCheckout(root.path)
    }
}
