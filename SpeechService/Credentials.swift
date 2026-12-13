import Foundation

/// Finds API keys outside the app's saved ones. Compiled into the helper, which uses the keys, and into the app, which
/// shows in Settings whether there is one.
enum Credentials {
    /// The key called `name` in the environment, or else in the first of the `.env` files that has it.
    static func external(named name: String, files: [String]) -> String? {
        if let key = ProcessInfo.processInfo.environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            return key
        }
        for path in files {
            guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for line in contents.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1)
                guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == name else { continue }
                let key = unquoted(String(parts[1]))
                if !key.isEmpty { return key }
            }
        }
        return nil
    }

    private static func unquoted(_ value: String) -> String {
        var v = value.trimmingCharacters(in: .whitespaces)
        if v.count >= 2, let f = v.first, let l = v.last, f == l, f == "\"" || f == "'" {
            v = String(v.dropFirst().dropLast())
        }
        return v.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
