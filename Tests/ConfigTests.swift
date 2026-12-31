// From the repository root, run
// swiftc CueTip/Config/{TOMLDocument,ConfigFile,ConfigSetting,HotkeyText}.swift CueTip/HotkeyManager.swift Tests/ConfigTests.swift -o /tmp/cue-tip-config-tests && /tmp/cue-tip-config-tests
import Carbon.HIToolbox
import Foundation

@main
@MainActor
enum ConfigTests {
    enum Switch: String { case on, off, untilOpened }

    static func main() throws {
        try parsing()
        parseErrors()
        try editing()
        try strings()
        hotkeyText()
        hotkeyStorage()
        try hotkeyClashes()
        try syncing()
        try files()
        print("Config tests passed")
    }

    static func expect(_ condition: @autoclosure () throws -> Bool, _ name: String, line: UInt = #line) {
        guard (try? condition()) == true else { fatalError("\(name) (line \(line))") }
    }

    static func problem(_ work: () throws -> Void) -> String {
        do { try work() } catch { return error.localizedDescription }
        return ""
    }

    // MARK: TOML

    static func parsing() throws {
        let document = try TOMLDocument("""
            top = 'literal \\n' # note
            [a]
            one = 1
            half = -0.5   # trailing
            big = 1_000
            exp = 1e3
            b.c = "x # not a comment"
            [ a . "d e" ]
            flag = true
            """)
        expect(document[["top"]] == .string("literal \\n"), "literal string")
        expect(document[["a", "one"]] == .integer(1), "integer")
        expect(document[["a", "half"]] == .float(-0.5), "float")
        expect(document[["a", "big"]] == .integer(1000), "underscores")
        expect(document[["a", "exp"]] == .float(1000), "exponent")
        expect(document[["a", "b", "c"]] == .string("x # not a comment"), "dotted key, # in string")
        expect(document[["a", "d e", "flag"]] == .boolean("true"), "quoted table")
        expect(try TOMLDocument("a = 1\r\nb = 2\r\n")[["b"]] == .integer(2), "CRLF")
        expect(try TOMLDocument("").text == "", "empty")
    }

    static func parseErrors() {
        let cases = [
            ("a = 1\na = 2", "line 2: a is already set on line 1"), ("[a]\n[a]", "line 2: [a] appears twice"),
            ("a = [1]", "line 1: arrays are not supported"), ("a = {}", "line 1: inline tables are not supported"),
            ("[[a]]", "line 1: arrays of tables are not supported"), ("a", "line 1: expected = after the key"),
            ("a =", "line 1: expected a value after ="), ("a = \"x", "line 1: missing closing \""),
            ("a = \"\"\"x\"\"\"", "line 1: multi-line strings are not supported"), ("[a", "line 1: expected ] after the table name"),
            ("a = 1\na.b = 2", "line 2: a is already a value"),
        ]
        for (text, expected) in cases { expect(problem { _ = try TOMLDocument(text) } == expected, "error for \(text)") }
        for text in ["a = sk-secret", "a = \"x\" sk-secret", "a = nan", "a = 0x1p3", "a = .5", "a = 1_", "a = 01"] {
            let message = problem { _ = try TOMLDocument(text) }
            expect(!message.isEmpty && !message.contains("secret"), "rejects \(text) without quoting it")
        }
    }

    static func editing() throws {
        let original = "# mine\n[a]\none   =   1   # keep me\n\n# about b\n[b]\nx.y = \"z\"\n"
        var document = try TOMLDocument(original)
        try document.set(["a", "one"], to: .integer(22), note: "ignored")
        expect(document.text == original.replacingOccurrences(of: "=   1 ", with: "=   22 "), "changes only the value")
        try document.set(["a", "two"], to: .string("t"), note: "t, u")
        expect(document.text.contains("# keep me\ntwo = \"t\"  # t, u\n\n# about b"), "adds beside its table's keys")
        try document.set(["b", "x", "w"], to: .integer(3))
        expect(document.text.hasSuffix("x.y = \"z\"\nx.w = 3\n"), "adds beside a dotted key")
        try document.set(["c", "d", "e"], to: .float(0.5))
        expect(document.text.hasSuffix("x.w = 3\n\n[c.d]\ne = 0.5\n"), "adds a table")
        try document.set(["root"], to: .integer(1))
        expect(document[["root"]] == .integer(1), "a key outside tables stays outside")
        try document.remove(["a", "one"])
        expect(document[["a", "one"]] == nil && document[["a", "two"]] == .string("t"), "removes one key")
        var blocked = try TOMLDocument("a = 1")
        expect(!problem { try blocked.set(["a", "b"], to: .integer(1)) }.isEmpty, "a value can't become a table")
    }

    static func strings() throws {
        for text in ["", "a\"b\\c", "tab\tline\nbreak", "é 👩‍👩‍👧 #", "\u{1}\u{7f}"] {
            var document = TOMLDocument()
            try document.set(["k"], to: .string(text), note: "n")
            try document.set(["k"], to: .string(text + "!"))
            expect(try TOMLDocument(document.text)[["k"]] == .string(text + "!"), "round trip")
        }
    }

    // MARK: Hotkeys

    static func hotkeyText() {
        for action in HotkeyAction.allCases {
            let text = action.defaultBinding.configText
            expect(HotkeyBinding(configText: text)?.matches(action.defaultBinding) == true, "round trip \(text)")
        }
        expect(HotkeyAction.stop.defaultBinding.configText == "ctrl+opt+cmd+.", "spelling")
        let spelled = HotkeyBinding(configText: "Command + Alt + Space")
        expect(spelled?.configText == "opt+cmd+space" && spelled?.keyLabel == "Space", "other spellings")
        expect(HotkeyBinding(configText: "cmd+key10")?.configText == "cmd+key10", "unnamed key")
        for bad in ["", "p", "shift+p", "cmd+", "cmd", "hyper+p", "cmd+key999", "cmd+pp"] {
            expect(HotkeyBinding(configText: bad) == nil, "rejects \(bad)")
        }
    }

    static func hotkeyStorage() {
        withDefaults { defaults in
            let recorded = HotkeyBinding(kVK_ANSI_K, UInt32(cmdKey), "T")
            HotkeyManager.saveBinding(recorded, for: .skip, in: defaults)
            HotkeyManager.saveBinding(HotkeyBinding(configText: "cmd+k"), for: .skip, in: defaults)
            expect(HotkeyManager.savedBinding(for: .skip, in: defaults)?.keyLabel == "T", "keeps the recorded label")
            HotkeyManager.saveBinding(nil, for: .stop, in: defaults)
            expect(HotkeyManager.savedBinding(for: .stop, in: defaults) == nil, "turned off")
            HotkeyManager.saveBinding(HotkeyAction.stop.defaultBinding, for: .stop, in: defaults)
            HotkeyManager.saveBinding(HotkeyAction.skip.defaultBinding, for: .skip, in: defaults)
            expect(defaults.data(forKey: "hotkeys.bindings") == nil, "defaults are not saved")
        }
    }

    static func hotkeyClashes() throws {
        let taken = HotkeyAction.glassTuning.defaultBinding, text = taken.configText
        // A shortcut in the file wins over a default the file leaves out.
        let yielded = HotkeyConfig.crossCheck([HotkeyConfig.path(.skip): .string(text)])
        expect(yielded.problems.isEmpty, "the default yields")
        expect(yielded.warnings == ["hotkeys.glass_tuning has no shortcut, because hotkeys.skip uses its default \"\(text)\""], "says so")
        let both = HotkeyConfig.crossCheck([HotkeyConfig.path(.skip): .string(text), HotkeyConfig.path(.glassTuning): .string(text)])
        expect(both.problems.count == 1, "the same shortcut twice in the file is a mistake")
        expect(HotkeyConfig.crossCheck([:]).warnings.isEmpty, "the defaults don't clash")

        try withFolder { folder in
            try withDefaults { defaults in
                let sync = ConfigSync(settings: HotkeyAction.allCases.map(HotkeyConfig.setting),
                                      file: ConfigFile(url: folder.appendingPathComponent("config.toml"), privacy: .shared),
                                      defaults: defaults, crossCheck: HotkeyConfig.crossCheck)
                func read(_ file: String) throws {
                    try Data(file.utf8).write(to: sync.file.url)
                    guard case .decoded(let decoded) = try sync.check() else { fatalError("no file") }
                    sync.apply(decoded)
                }
                // Saved before the default existed: the first file must be one that can be read again.
                HotkeyManager.saveBinding(taken, for: .skip, in: defaults)
                try sync.save(sync.current(), changedFrom: nil)
                expect(try String(contentsOf: sync.file.url, encoding: .utf8).contains("glass_tuning = \"none\""), "first file")
                guard case .decoded(let first) = try sync.check() else { fatalError("no file") }
                expect(first.warnings.isEmpty, "nothing left to say")

                try read("[hotkeys]\nskip = \"\(text)\"\n")
                expect(HotkeyManager.savedBinding(for: .glassTuning, in: defaults) == nil, "no shortcut")
                try read("[hotkeys]\n")
                expect(HotkeyManager.savedBinding(for: .glassTuning, in: defaults)?.matches(taken) == true, "back when it is free")

                // "none" stays "none" when the shortcut its default had yielded to goes away in the same read.
                let play = HotkeyAction.playPause.defaultBinding
                HotkeyManager.saveBinding(play, for: .skip, in: defaults)
                try read("[hotkeys]\nplay_pause = \"none\"\n")
                expect(HotkeyManager.savedBinding(for: .playPause, in: defaults) == nil, "turned off")
            }
        }
    }

    // MARK: Sync

    static func syncing() throws {
        try withFolder { folder in
            try withDefaults { defaults in
                let file = ConfigFile(url: folder.appendingPathComponent("sub/config.toml"), privacy: .shared)
                let sync = ConfigSync(settings: [
                    .choice(["a", "mode"], key: "mode", [Switch.on, .off, .untilOpened], default: .on),
                    .number(["a", "level"], key: "level", in: 0...1, default: 0.35),
                    .number(["b", "speed"], key: "speed", in: 0.75...3, default: 1, snap: { ($0 * 4).rounded() / 4 }),
                ], file: file, defaults: defaults)
                func text() throws -> String { try String(contentsOf: file.url, encoding: .utf8) }
                func put(_ text: String) throws { try Data(text.utf8).write(to: file.url) }
                func read() throws -> ConfigSync.Decoded {
                    guard case .decoded(let decoded) = try sync.check() else { fatalError("no file") }
                    return decoded
                }

                if case .decoded = try sync.check() { fatalError("there is no file yet") }
                defaults.set("untilOpened", forKey: "mode")
                try sync.save(sync.current(), changedFrom: nil)
                expect(try text().contains("mode = \"until_opened\"  # on, off, until_opened\nlevel = 0.35  # 0 to 1\n"), "new file")

                // A read replaces everything, and what the file leaves out goes back to its default.
                try put("# hi\n[a]\nlevel = 1\nextra = 5\n")
                let decoded = try read()
                expect(decoded.warnings.count == 1 && decoded.warnings[0].contains("line 4: unknown setting a.extra"), "warning")
                expect(defaults.string(forKey: "mode") == "untilOpened", "checking changes nothing")
                sync.apply(decoded)
                expect(defaults.string(forKey: "mode") == nil && defaults.double(forKey: "level") == 1, "applied")

                // Saving with nothing changed leaves the file alone, "1" for 1.0 included.
                let synced = sync.current()
                try sync.save(synced, changedFrom: synced)
                expect(try text() == "# hi\n[a]\nlevel = 1\nextra = 5\n", "no change")

                // Saving one change keeps an edit to another key that was not read yet.
                try put("# hi\n[a]\nlevel = 0.5\nextra = 5\n")
                defaults.set("off", forKey: "mode")
                try sync.save(sync.current(), changedFrom: synced)
                expect(try text() == "# hi\n[a]\nlevel = 0.5\nextra = 5\nmode = \"off\"  # on, off, until_opened\n", "merged")
                // A full save does not.
                try sync.save(sync.current(), changedFrom: nil)
                expect(try text().contains("level = 1.0\n"), "app wins a full save")

                try put("[a]\nmode = true\nlevel = 7\n[b]\nspeed = 1.3\n")
                let message = problem { _ = try sync.check() }
                expect(message.contains("line 2: a.mode must be one of \"on\", \"off\", \"until_opened\"")
                       && message.contains("line 3: a.level must be a number from 0 to 1"), "every problem at once")
                try put("[b]\nspeed = 1.3\n")
                expect(try read().values[["b", "speed"]] == .float(1.25), "snapped")

                try put("not toml")
                expect(!problem { try sync.save(sync.current(), changedFrom: nil) }.isEmpty, "won't write over a broken file")
                expect(try text() == "not toml", "broken file kept")
            }
        }
    }

    static func files() throws {
        try withFolder { folder in
            let fm = FileManager.default
            func mode(_ url: URL) throws -> Int? { try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
            let real = folder.appendingPathComponent("real.toml"), link = folder.appendingPathComponent("link.toml")
            try Data("a = 1\n".utf8).write(to: real)
            try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
            try fm.createSymbolicLink(at: link, withDestinationURL: real)
            try ConfigFile(url: link, privacy: .shared).write(TOMLDocument("a = 2"))
            expect(try fm.destinationOfSymbolicLink(atPath: link.path) == real.path, "symlink kept")
            expect(try String(contentsOf: real, encoding: .utf8) == "a = 2\n" && mode(real) == 0o640, "target and mode")
            try ConfigFile(url: real, privacy: .ownerOnly).write(TOMLDocument("a = 3"))
            expect(try mode(real) == 0o600, "secrets are for the owner only")
            expect(ConfigFile(url: link, privacy: .ownerOnly).exposure == .ownerOnly, "private")
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: real.path)
            expect(ConfigFile(url: link, privacy: .ownerOnly).exposure == .others, "readable by others")
            try fm.removeItem(at: link)
            try fm.removeItem(at: real)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "real.toml")
            try ConfigFile(url: link, privacy: .shared).write(TOMLDocument("a = 4"))
            expect(try fm.destinationOfSymbolicLink(atPath: link.path) == "real.toml" && mode(real) == 0o644, "target made")
            expect(try fm.contentsOfDirectory(atPath: folder.path).count == 2, "no temporary files left")
        }
    }

    static func withDefaults(_ work: (UserDefaults) throws -> Void) rethrows {
        let suite = "cue-tip.config-tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("suite") }
        defer { defaults.removePersistentDomain(forName: suite) }
        try work(defaults)
    }

    static func withFolder(_ work: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("cue-tip-config-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try work(folder)
    }
}
