import Foundation

struct CommandUsageError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// Turns the words after `cue-tip` into a request for the app.
enum CommandArguments {
    enum Output: Equatable { case text, json }
    /// What to do when cue-tip is not running.
    enum Launch: Equatable { case never, ifNeeded }

    enum Parsed: Equatable {
        case help
        /// `cue-tip open` on its own.
        case open
        /// `notify` and `say` without `text` take it from standard input.
        case request(CommandRequest, Output, Launch)
    }

    static let usage = """
        usage: cue-tip [open] <command> [options]

        With open before it, a command opens cue-tip first if it is not running.

        Notifications and reading. Text can also be piped in.
          notify [text]           put up a card
              --title <title>       heading on the card
              --project <folder>    show the card under this project
              --speak               also read it aloud, unless something is being read
              --rewrite             make it speakable with Claude first
          say [text]              read text aloud now (same options, except --speak)
          read clipboard          read the clipboard aloud
          read selection          read the selected text aloud

        Playback
          play [id]               play an item, or resume, or play the newest waiting one
          pause | toggle | skip | stop
          speed [0.75-3]          show or set the speed

        Status and history
          status                  what is playing, and the speed, voice, pane and cards
          list [--unread] [--limit <1-200>]
          dismiss <id> | --all    clear cards; the items stay in History

        App
          open                    open cue-tip, without a window
          open history | settings open one of its windows
          cards pause [minutes]   put up no cards for a while (5 minutes)
          cards resume
          pane show | hide        the reading pane; hiding it also stops reading
          check-updates
          config read             use the settings and API keys in ~/.config/cue-tip
          config write            save the app's settings to ~/.config/cue-tip/config.toml
          quit

        --json prints the app's answer as JSON. Put -- before text that starts with a dash.
        Exit status: 0 done, 1 failed, 64 wrong usage, 69 cue-tip is not running.

        """

    /// `directory` is what a relative `--project` starts from.
    static func parse(_ arguments: [String], directory: URL) throws -> Parsed {
        if asksForHelp(arguments) { return .help }
        guard arguments.first == "open" else {
            let (request, output) = try command(arguments, directory: directory)
            return .request(request, output, .never)
        }
        let rest = Array(arguments.dropFirst())
        guard let name = rest.first else { return .open }
        if asksForHelp(rest) { return .help }
        if name == "open" { throw CommandUsageError(message: "open takes another command") }
        let (request, output) = try windows[name].map { try plain($0, Array(rest.dropFirst()), name: "open \(name)") }
            ?? command(rest, directory: directory)
        return .request(request, output, .ifNeeded)
    }

    private static func asksForHelp(_ arguments: [String]) -> Bool {
        guard let name = arguments.first else { return false }
        let options = arguments.dropFirst().prefix { $0 != "--" }
        return ["help", "--help", "-h"].contains(name) || options.contains("--help") || options.contains("-h")
    }

    private typealias Command = (request: CommandRequest, output: Output)

    private static let windows: [String: CommandName] = ["history": .openHistory, "settings": .openSettings]

    /// Commands that take nothing but `--json`.
    private static let plainCommands: [String: CommandName] = [
        "pause": .pause, "toggle": .toggle, "skip": .skip, "stop": .stop, "status": .status, "quit": .quit,
        "check-updates": .checkUpdates,
    ]

    private static func command(_ arguments: [String], directory: URL) throws -> Command {
        guard let name = arguments.first else { throw CommandUsageError(message: "no command given") }
        let rest = Array(arguments.dropFirst())
        switch name {
        case "notify":
            return try message(.notify, rest, directory: directory)
        case "say":
            return try message(.say, rest, directory: directory)
        case "read":
            return try choice(rest, of: name, ["clipboard": .readClipboard, "selection": .readSelection])
        case "pane":
            return try choice(rest, of: name, ["show": .paneShow, "hide": .paneHide])
        case "config":
            return try choice(rest, of: name, ["read": .configRead, "write": .configWrite])
        case "play":
            let words = try Words(rest)
            var request = CommandRequest(.play)
            request.item = try words.atMostOne(name)
            return (request, words.output)
        case "speed":
            let words = try Words(rest)
            var request = CommandRequest(.speed)
            if let word = try words.atMostOne(name) {
                let digits = word.hasSuffix("x") || word.hasSuffix("×") ? String(word.dropLast()) : word
                guard let speed = Double(digits), speed.isFinite else {
                    throw CommandUsageError(message: "\"\(word)\" is not a speed")
                }
                request.speed = speed
            }
            return (request, words.output)
        case "list":
            let words = try Words(rest, values: ["--limit"], flags: ["--unread"])
            try words.none(name)
            var request = CommandRequest(.list)
            request.filter = words.flags.contains("--unread") ? .unread : .all
            request.limit = try words.values["--limit"].map { try number($0, in: CommandRequest.limits, "--limit") }
            return (request, words.output)
        case "dismiss":
            let words = try Words(rest, flags: ["--all"])
            let item = try words.atMostOne(name)
            switch (item, words.flags.contains("--all")) {
            case (let item?, false):
                var request = CommandRequest(.dismiss)
                request.item = item
                return (request, words.output)
            case (nil, true): return (CommandRequest(.dismissAll), words.output)
            default: throw CommandUsageError(message: "dismiss needs either an ID or --all")
            }
        case "cards":
            let words = try Words(rest)
            switch (words.words.first, words.words.count) {
            case ("pause", 1...2):
                var request = CommandRequest(.cardsPause)
                request.minutes = try words.words.dropFirst().first.map { try number($0, in: CommandRequest.minuteRange, "minutes") }
                return (request, words.output)
            case ("resume", 1): return (CommandRequest(.cardsResume), words.output)
            default: throw CommandUsageError(message: "cards needs pause [minutes] or resume")
            }
        default:
            guard let command = plainCommands[name] else { throw CommandUsageError(message: "unknown command \"\(name)\"") }
            return try plain(command, rest, name: name)
        }
    }

    private static func message(_ command: CommandName, _ arguments: [String], directory: URL) throws -> Command {
        let flags: Set = command == .notify ? ["--rewrite", "--speak"] : ["--rewrite"]
        let words = try Words(arguments, values: ["--title", "--project"], flags: flags)
        var request = CommandRequest(command)
        // A lone dash is the usual name for standard input.
        if !words.words.isEmpty, words.words != ["-"] { request.text = words.words.joined(separator: " ") }
        request.title = words.values["--title"]
        request.projectDir = try words.values["--project"].map { try folder($0, from: directory) }
        request.rewrite = words.flags.contains("--rewrite") ? .rewrite : .skip
        if command == .notify { request.delivery = words.flags.contains("--speak") ? .speak : .card }
        return (request, words.output)
    }

    /// The app has another working directory, so it needs the whole path.
    private static func folder(_ path: String, from directory: URL) throws -> String {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: directory).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard !path.isEmpty, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CommandUsageError(message: "--project: \"\(path)\" is not a folder")
        }
        return url.path
    }

    private static func number(_ text: String, in range: ClosedRange<Int>, _ name: String) throws -> Int {
        guard let number = Int(text), range.contains(number) else {
            throw CommandUsageError(message: "\(name) must be a number from \(range.lowerBound) to \(range.upperBound)")
        }
        return number
    }

    private static func plain(_ command: CommandName, _ arguments: [String], name: String) throws -> Command {
        let words = try Words(arguments)
        try words.none(name)
        return (CommandRequest(command), words.output)
    }

    private static func choice(_ arguments: [String], of name: String, _ commands: [String: CommandName]) throws -> Command {
        let words = try Words(arguments)
        guard words.words.count == 1, let command = commands[words.words[0]] else {
            throw CommandUsageError(message: "\(name) needs \(commands.keys.sorted().joined(separator: " or "))")
        }
        return (CommandRequest(command), words.output)
    }

    /// A command's arguments, with the options taken out.
    private struct Words {
        private(set) var words: [String] = []
        private(set) var values: [String: String] = [:]
        private(set) var flags: Set<String> = []
        private(set) var output = Output.text

        init(_ arguments: [String], values valueOptions: Set<String> = [], flags flagOptions: Set<String> = []) throws {
            var waiting = arguments[...]
            while let argument = waiting.popFirst() {
                if argument == "--" {
                    words += waiting
                    return
                }
                guard argument.hasPrefix("-"), argument != "-" else {
                    words.append(argument)
                    continue
                }
                let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                if valueOptions.contains(parts[0]) {
                    guard let value = parts.count == 2 ? parts[1] : waiting.popFirst() else {
                        throw CommandUsageError(message: "\(argument) needs a value")
                    }
                    values[parts[0]] = value
                } else if flagOptions.contains(argument) {
                    flags.insert(argument)
                } else if argument == "--json" {
                    output = .json
                } else {
                    throw CommandUsageError(message: "unknown option \(argument)")
                }
            }
        }

        func none(_ name: String) throws {
            guard words.isEmpty else { throw CommandUsageError(message: "\(name) does not take \"\(words[0])\"") }
        }

        func atMostOne(_ name: String) throws -> String? {
            guard words.count <= 1 else { throw CommandUsageError(message: "\(name) does not take \"\(words[1])\"") }
            return words.first
        }
    }
}
