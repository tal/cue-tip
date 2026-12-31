import Foundation

/// What is wrong with one value in a config file.
struct ConfigValueError: Error { let message: String }

/// One setting: where it is in config.toml, and how it is kept in `UserDefaults`, which the app reads it from.
struct ConfigSetting {
    let path: [String]
    /// Written after the value when the key is added, such as the choices.
    var note: String? = nil
    /// Checks a value from the file and puts it in the form `load` returns, so the two can be compared.
    let decode: (TOMLValue) throws -> TOMLValue
    /// The current value, or nil to leave the key out of the file.
    let load: (UserDefaults) -> TOMLValue?
    /// Saves a decoded value; nil goes back to the default.
    let store: (TOMLValue?, UserDefaults) -> Void

    var name: String { path.joined(separator: ".") }

    /// A setting saved as one of an enum's raw values.
    static func choice<Choice: RawRepresentable>(_ path: [String], key: String, _ choices: [Choice], default fallback: Choice)
        -> ConfigSetting where Choice.RawValue == String {
        let names = choices.map { snakeCase($0.rawValue) }
        return ConfigSetting(
            path: path, note: names.joined(separator: ", "),
            decode: { value in
                guard case .string(let name) = value, names.contains(name) else {
                    throw ConfigValueError(message: "must be one of \(names.map { "\"\($0)\"" }.joined(separator: ", "))")
                }
                return value
            },
            load: { defaults in
                let saved = defaults.string(forKey: key).flatMap(Choice.init(rawValue:)) ?? fallback
                return .string(snakeCase(saved.rawValue))
            },
            store: { value, defaults in
                let choice = choices.first { value == .string(snakeCase($0.rawValue)) }
                set(choice?.rawValue, key, defaults)
            })
    }

    /// `snap` moves a value in range to the nearest one the app can use.
    static func number(_ path: [String], key: String, in range: ClosedRange<Float>, default fallback: Float,
                       snap: @escaping (Float) -> Float = { $0 }) -> ConfigSetting {
        // A Float widened to Double gains digits (0.35 becomes 0.3499999940395355), so go through its shortest form.
        func canonical(_ value: Float) -> Double { Double(String(value)) ?? Double(value) }
        return ConfigSetting(
            path: path, note: String(format: "%g to %g", range.lowerBound, range.upperBound),
            decode: { value in
                guard let number = value.number, range.contains(Float(number)) else {
                    throw ConfigValueError(message: String(format: "must be a number from %g to %g", range.lowerBound, range.upperBound))
                }
                return .float(canonical(snap(Float(number))))
            },
            load: { defaults in
                let saved = (defaults.object(forKey: key) as? NSNumber)?.floatValue ?? fallback
                return .float(canonical(snap(min(max(saved, range.lowerBound), range.upperBound))))
            },
            store: { value, defaults in set(value?.number, key, defaults) })
    }

    static func set(_ value: Any?, _ key: String, _ defaults: UserDefaults) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// `geminiFlashLite` as config.toml spells it: `gemini_flash_lite`.
    static func snakeCase(_ name: String) -> String {
        name.reduce(into: "") { out, character in
            if character.isUppercase { out += "_" + character.lowercased() } else { out.append(character) }
        }
    }
}

/// Moves settings between config.toml and `UserDefaults`. The file is what counts: `UserDefaults` is the app's working
/// copy, replaced by the file at launch and on every read.
struct ConfigSync {
    typealias Values = [[String]: TOMLValue]

    let settings: [ConfigSetting]
    let file: ConfigFile
    let defaults: UserDefaults
    /// Checks settings against each other. Gets the values in the file, without the settings it leaves out.
    var crossCheck: (Values) -> Findings = { _ in Findings() }

    struct Findings {
        /// Mistakes that keep the file from being used.
        var problems: [String] = []
        var warnings: [String] = []
    }

    private static let header = """
        cue-tip settings. Changes made in the app are saved here.
        After editing this file, run `cue-tip config read`. A key that is left out has its default value.
        API keys are in secrets.toml.
        """

    struct Decoded {
        /// Only the settings that are in the file.
        let values: Values
        /// What the person should know although the file can be used, such as keys cue-tip does not know. Those are
        /// ignored and stay in the file.
        let warnings: [String]
    }

    enum ReadResult {
        case missing
        case decoded(Decoded)
    }

    /// The app's current values.
    func current() -> Values {
        settings.reduce(into: [:]) { $0[$1.path] = $1.load(defaults) }
    }

    /// Reads and checks the whole file without changing anything. Throws with every problem found.
    func check() throws -> ReadResult {
        guard case .document(let document) = try file.read() else { return .missing }
        var values: Values = [:], problems: [(line: Int, text: String)] = []
        for setting in settings {
            guard let entry = document.entries[setting.path] else { continue }
            do {
                values[setting.path] = try setting.decode(entry.value)
            } catch let error as ConfigValueError {
                problems.append((entry.line, "line \(entry.line): \(setting.name) \(error.message)"))
            }
        }
        guard problems.isEmpty else {
            throw ConfigError(file: file, problems: problems.sorted { $0.line < $1.line }.map(\.text))
        }
        let findings = crossCheck(values)
        guard findings.problems.isEmpty else { throw ConfigError(file: file, problems: findings.problems) }

        let known = Set(settings.map(\.path))
        let unknown = document.orderedEntries.filter { !known.contains($0.path) }.map(file.unknownSetting)
        return .decoded(Decoded(values: values, warnings: unknown + findings.warnings.map { "\(file.displayPath): \($0)" }))
    }

    /// Makes the app's values the file's. Settings the file leaves out go back to their defaults.
    func apply(_ decoded: Decoded) {
        for setting in settings { setting.store(decoded.values[setting.path], defaults) }
    }

    /// Writes the values that differ from `known`, or all of them when it is nil or there is no file yet.
    /// Edits made to other keys in the file since it was read stay.
    func save(_ values: Values, changedFrom known: Values?) throws {
        var document: TOMLDocument
        let baseline: Values?, before: String?
        switch try file.read() {
        case .document(let existing):
            document = existing
            baseline = known
            before = existing.text
        case .missing:
            document = TOMLDocument()
            document.append(comment: Self.header)
            baseline = nil
            before = nil
        }
        do {
            for setting in settings {
                let value = values[setting.path]
                if let baseline, baseline[setting.path] == value { continue }
                guard let value else {
                    try document.remove(setting.path)
                    continue
                }
                // The same value in another spelling, such as 1 for 1.0, is left as it is.
                if let existing = document[setting.path], (try? setting.decode(existing)) == value { continue }
                try document.set(setting.path, to: value, note: setting.note)
            }
        } catch {
            throw ConfigError(file: file, problems: [error.localizedDescription])
        }
        if document.text != before { try file.write(document) }
    }
}
