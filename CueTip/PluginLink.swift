import Foundation
import os

/// Keeps `~/Library/Application Support/CueTip/plugins` a symlink to the plugin marketplace bundled in the running app
/// (`Contents/Resources/plugins`), and registers that fixed path with Claude Code once, through the `claude` CLI, so
/// nobody has to add it by hand. A marketplace added by local path loads in place, so Claude Code runs yapsody from
/// whichever app was launched last and the hooks always match the app. The plugin has no version.
enum PluginLink {
    enum Outcome: Equatable { case linked, alreadyLinked, noBundledPlugin, blocked(String) }

    private static let log = Logger(subsystem: "by.tal.cue-tip", category: "PluginLink")

    /// The fixed path to give `/plugin marketplace add`.
    static var linkURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CueTip", isDirectory: true)
            .appendingPathComponent("plugins", isDirectory: false)
    }

    @discardableResult
    static func install(bundle: Bundle = .main) -> Outcome {
        let fm = FileManager.default
        guard let target = bundle.resourceURL?.appendingPathComponent("plugins", isDirectory: true),
              fm.fileExists(atPath: target.appendingPathComponent(".claude-plugin/marketplace.json").path) else {
            return .noBundledPlugin
        }
        guard let link = linkURL else { return .blocked("no Application Support directory") }

        let outcome: Outcome
        if let existing = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            if existing == target.path {
                registerInBackground(link: link, target: target)
                return .alreadyLinked
            }
            outcome = replace(link: link, target: target)
        } else if fm.fileExists(atPath: link.path) {
            // A real file or folder there is not ours to delete.
            outcome = .blocked("\(link.path) exists and is not a symlink")
        } else {
            outcome = replace(link: link, target: target)
        }
        switch outcome {
        case .blocked(let reason): log.error("Plugin link not updated: \(reason, privacy: .public)")
        default: log.info("Plugin link -> \(target.path, privacy: .public)")
        }
        if outcome == .linked { registerInBackground(link: link, target: target) }
        return outcome
    }

    /// Swaps the link atomically: a temporary symlink renamed over the old one, so Claude Code never sees it missing.
    private static func replace(link: URL, target: URL) -> Outcome {
        let fm = FileManager.default
        let temp = link.deletingLastPathComponent().appendingPathComponent(".plugins-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: temp.path, withDestinationPath: target.path)
            guard rename(temp.path, link.path) == 0 else {
                let code = errno
                try? fm.removeItem(at: temp)
                return .blocked("rename failed (errno \(code))")
            }
            return .linked
        } catch {
            try? fm.removeItem(at: temp)
            return .blocked(error.localizedDescription)
        }
    }

    // MARK: - Registering with Claude Code

    static let marketplaceName = "tal-local"
    static let pluginID = "yapsody@tal-local"

    /// Done once per user: after that, removing the plugin in Claude Code sticks.
    private enum Registration: String { case pending, registered }
    private static let registrationKey = "yapsodyRegistration"

    private static func registerInBackground(link: URL, target: URL) {
        let state = UserDefaults.standard.string(forKey: registrationKey).flatMap(Registration.init(rawValue:)) ?? .pending
        guard state == .pending else { return }
        Task.detached(priority: .utility) {
            switch register(link: link, target: target) {
            case .registered:
                UserDefaults.standard.set(Registration.registered.rawValue, forKey: registrationKey)
                log.info("yapsody registered with Claude Code")
            case .pending:
                break   // logged; tried again next launch
            }
        }
    }

    private static func register(link: URL, target: URL) -> Registration {
        guard let claude = claudeExecutable() else {
            log.error("yapsody not registered: claude CLI not found")
            return .pending
        }
        // The marketplace: add it from the link, replacing a same-named one that points anywhere else.
        guard let marketplaces = json(run(claude, ["plugin", "marketplace", "list", "--json"])) as? [[String: Any]] else {
            log.error("yapsody not registered: could not list marketplaces")
            return .pending
        }
        let ours: Set<String> = [link.path, target.path, target.resolvingSymlinksInPath().path]
        let existing = marketplaces.first { $0["name"] as? String == marketplaceName }
        let existingPath = (existing?["path"] as? String) ?? (existing?["installLocation"] as? String)
        if existing != nil, !ours.contains(existingPath ?? "") {
            _ = run(claude, ["plugin", "marketplace", "remove", marketplaceName])
        }
        if existing == nil || !ours.contains(existingPath ?? "") {
            guard run(claude, ["plugin", "marketplace", "add", link.path]) != nil else {
                log.error("yapsody not registered: marketplace add failed")
                return .pending
            }
        }
        // The plugin, for this user.
        let plugins = json(run(claude, ["plugin", "list", "--json"])) as? [[String: Any]] ?? []
        let installed = plugins.contains { $0["id"] as? String == pluginID && $0["scope"] as? String == "user" }
        if !installed {
            guard run(claude, ["plugin", "install", pluginID]) != nil else {
                log.error("yapsody not registered: install failed")
                return .pending
            }
        }
        return .registered
    }

    /// A GUI app's PATH has no user bin directories, so look where the installers put `claude`, then ask a login shell.
    private static func claudeExecutable() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: path)
        }
        let shell = URL(fileURLWithPath: "/bin/zsh")
        guard let out = run(shell, ["-lc", "command -v claude"]),
              let path = String(data: out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Runs a command with a 60 s limit; stdout on exit status 0, else nil.
    private static func run(_ executable: URL, _ arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let timer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timer)
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return process.terminationStatus == 0 ? data : nil
    }

    private static func json(_ data: Data?) -> Any? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }
}
