import Foundation
import os

extension Notification.Name {
    /// Saved API keys changed, in Settings or by reading secrets.toml. Posted on the thread that made the change.
    static let apiKeysChanged = Notification.Name("CueTip.apiKeysChanged")
}

/// The API keys in `~/.config/cue-tip/secrets.toml`, which only its owner can read.
enum APIKeyStore {
    private static let file = ConfigFile.secrets
    private static let table = "api_keys"

    private enum Cache {
        case unread
        case read([APIKey: String])
    }
    private static let cache = OSAllocatedUnfairLock(initialState: Cache.unread)

    struct Decoded {
        let keys: [APIKey: String]
        var warnings: [String]
    }

    static func value(of key: APIKey) -> String? {
        cache.withLock { cache in
            if case .read(let keys) = cache { return keys[key] }
            // A file that can't be read is reported by `ConfigStore`, which reads it at launch.
            let keys = withUnmovedKeys((try? check())?.keys ?? [:])
            cache = .read(keys)
            return keys[key]
        }
    }

    /// Reads and checks the file without using it. No file means no keys.
    static func check() throws -> Decoded {
        guard case .document(let document) = try file.read() else { return Decoded(keys: [:], warnings: []) }
        var decoded = try decode(document)
        if file.exposure == .others {
            decoded.warnings.append("\(file.displayPath): other users of this Mac can read this file. Run chmod 600 on it")
        }
        return decoded
    }

    private static func decode(_ document: TOMLDocument) throws -> Decoded {
        var keys: [APIKey: String] = [:], problems: [String] = [], warnings: [String] = []
        for entry in document.orderedEntries {
            guard let key = APIKey.allCases.first(where: { path(of: $0) == entry.path }) else {
                warnings.append(file.unknownSetting(entry))
                continue
            }
            guard case .string(let value) = entry.value else {
                problems.append("line \(entry.line): \(entry.name) must be in quotes")
                continue
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { keys[key] = trimmed }
        }
        guard problems.isEmpty else { throw ConfigError(file: file, problems: problems) }
        return Decoded(keys: keys, warnings: warnings)
    }

    static func use(_ decoded: Decoded) { replace(with: withUnmovedKeys(decoded.keys)) }

    /// Saves a key to the file; nil removes it.
    static func save(_ value: String?, for key: APIKey) throws {
        var document: TOMLDocument
        switch try file.read() {
        case .document(let existing): document = existing
        case .missing:
            document = TOMLDocument()
            document.append(comment: "cue-tip API keys. Encrypt or template this file before it goes into a dotfiles repo.")
        }
        do {
            if let value {
                try document.set(path(of: key), to: .string(value))
            } else {
                try document.remove(path(of: key))
            }
        } catch {
            throw ConfigError(file: file, problems: [error.localizedDescription])
        }
        let keys = try decode(document).keys
        try file.write(document)
        // Otherwise a key that is removed here could come back from its old place.
        UserDefaults.standard.removeObject(forKey: oldDefaultsKey(key))
        replace(with: withUnmovedKeys(keys))
    }

    // MARK: Moving the keys

    /// Versions before config files kept the keys in `UserDefaults`.
    private enum Migration: String {
        case pending, done
        private static let defaultsKey = "config.apiKeyMigration"

        static var saved: Migration { UserDefaults.standard.string(forKey: defaultsKey).flatMap(Migration.init(rawValue:)) ?? .pending }
        func save() { UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey) }
    }

    /// Moves the old keys to the file, once: a key deleted from the file later must not come back. A different key in
    /// the file wins, and the old copy is then left where it is.
    static func migrate() throws {
        guard Migration.saved == .pending else { return }
        let existing = try check().keys
        for (key, value) in oldKeys() {
            if existing[key] == nil {
                try save(value, for: key)
            } else if existing[key] == value {
                UserDefaults.standard.removeObject(forKey: oldDefaultsKey(key))
            }
        }
        Migration.done.save()
    }

    /// Adds the old keys while they could not be moved, such as when secrets.toml has a mistake.
    private static func withUnmovedKeys(_ keys: [APIKey: String]) -> [APIKey: String] {
        Migration.saved == .pending ? keys.merging(oldKeys()) { saved, _ in saved } : keys
    }

    private static func oldKeys() -> [APIKey: String] {
        APIKey.allCases.reduce(into: [:]) { $0[$1] = UserDefaults.standard.string(forKey: oldDefaultsKey($1)) }
    }

    private static func oldDefaultsKey(_ key: APIKey) -> String { "apiKeys.\(key.rawValue)" }

    private static func path(of key: APIKey) -> [String] { [table, key.configName] }

    private static func replace(with keys: [APIKey: String]) {
        cache.withLock { $0 = .read(keys) }
        NotificationCenter.default.post(name: .apiKeysChanged, object: nil)
    }
}
