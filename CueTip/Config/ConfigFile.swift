import Foundation

/// A TOML file under `~/.config/cue-tip`.
struct ConfigFile: Sendable {
    /// Who may read the file when cue-tip writes it.
    enum Privacy: Sendable {
        /// Keeps the file's mode; 644 for a new file.
        case shared
        /// Always 600.
        case ownerOnly
    }

    enum Contents {
        case missing
        case document(TOMLDocument)
    }

    let url: URL
    let privacy: Privacy

    /// `CUETIP_CONFIG_DIR` points a test run somewhere else.
    static var directory: URL {
        if let path = ProcessInfo.processInfo.environment["CUETIP_CONFIG_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/cue-tip", isDirectory: true)
    }

    static var settings: ConfigFile { ConfigFile(url: directory.appendingPathComponent("config.toml"), privacy: .shared) }
    static var secrets: ConfigFile { ConfigFile(url: directory.appendingPathComponent("secrets.toml"), privacy: .ownerOnly) }

    var displayPath: String { (url.path as NSString).abbreviatingWithTildeInPath }

    /// Follows symlinks one at a time, because `resolvingSymlinksInPath` gives up on one whose target is not there yet.
    private var resolvedURL: URL {
        var current = url
        for _ in 0..<32 {
            guard let next = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else { break }
            current = URL(fileURLWithPath: next, relativeTo: current.deletingLastPathComponent()).absoluteURL
        }
        return current
    }

    enum Exposure { case ownerOnly, others }

    /// Whether other users of this Mac can read the file.
    var exposure: Exposure {
        let mode = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path)[.posixPermissions] as? Int
        return (mode ?? 0) & 0o077 == 0 ? .ownerOnly : .others
    }

    func read() throws -> Contents {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            throw ConfigError(file: self, problems: [error.localizedDescription])
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ConfigError(file: self, problems: ["the file is not UTF-8 text"])
        }
        do {
            return .document(try TOMLDocument(text))
        } catch {
            throw ConfigError(file: self, problems: [error.localizedDescription])
        }
    }

    /// The warning about a key cue-tip does not know.
    func unknownSetting(_ entry: TOMLDocument.Entry) -> String {
        "\(displayPath): line \(entry.line): unknown setting \(entry.name) ignored"
    }

    private static func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// Replaces the file in one step, so nothing ever reads half of it. A symlink stays, and its target is replaced.
    func write(_ document: TOMLDocument) throws {
        let fm = FileManager.default
        let target = resolvedURL
        let folder = target.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let mode: Int
            switch privacy {
            case .ownerOnly: mode = 0o600
            case .shared: mode = (try? fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int) ?? 0o644
            }
            // Private from the start: `FileManager.createFile` sets the mode only after the file is there.
            let descriptor = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            guard descriptor >= 0 else { throw Self.systemError() }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: Data(document.text.utf8))
            guard fchmod(descriptor, mode_t(mode)) == 0 else { throw Self.systemError() }
            try handle.close()
            guard rename(temporary.path, target.path) == 0 else {
                throw Self.systemError()
            }
        } catch {
            try? fm.removeItem(at: temporary)
            throw ConfigError(file: self, problems: ["could not write: \(error.localizedDescription)"])
        }
    }
}

struct ConfigError: LocalizedError {
    let path: String
    let problems: [String]

    init(file: ConfigFile, problems: [String]) {
        path = file.displayPath
        self.problems = problems
    }

    var errorDescription: String? { problems.map { "\(path): \($0)" }.joined(separator: "\n") }
}
