// From the repository root, run
// swiftc CueTip/Command/{CommandRequest,CommandArguments,CommandOutput,MainThreadCall}.swift CueTip/{QueueModel,MarkdownStrip,SpeechMarkup}.swift Tests/CommandTests.swift -o /tmp/cue-tip-command-tests && /tmp/cue-tip-command-tests
import Foundation

@main
enum CommandTests {
    static func main() throws {
        try messages()
        try options()
        try simpleCommands()
        try opening()
        usageErrors()
        try coding()
        itemMatching()
        output()
        spokenOrigin()
        try oldHistory()
        mainThreadCalls()
        print("Command tests passed")
    }

    static let temporary = FileManager.default.temporaryDirectory

    static func expect(_ condition: @autoclosure () throws -> Bool, _ name: String, line: UInt = #line) {
        guard (try? condition()) == true else { fatalError("\(name) (line \(line))") }
    }

    static func parse(_ arguments: String...) throws -> CommandArguments.Parsed {
        try CommandArguments.parse(arguments, directory: temporary)
    }

    static func request(_ arguments: String...) throws -> CommandRequest {
        guard case .request(let request, _, _) = try CommandArguments.parse(arguments, directory: temporary) else {
            fatalError("not a request: \(arguments)")
        }
        return request
    }

    static func problem(_ arguments: String...) -> String {
        do { _ = try CommandArguments.parse(arguments, directory: temporary) } catch { return error.localizedDescription }
        return ""
    }

    // MARK: Arguments

    static func messages() throws {
        let plain = try request("notify", "Build", "done")
        expect(plain.text == "Build done", "words are joined")
        expect(plain.delivery == .card && plain.rewrite == .skip, "a card, as written, by default")

        let full = try request("notify", "--title", "Deploy", "Done", "--speak", "--rewrite")
        expect(full.title == "Deploy" && full.text == "Done", "options around text")
        expect(full.delivery == .speak && full.rewrite == .rewrite, "speak and rewrite")
        expect(try request("notify", "--title=A=B", "x").title == "A=B", "value after an equals sign")

        expect(try request("say").text == nil, "no text means standard input")
        expect(try request("say", "-").text == nil, "a dash means standard input")
        expect(try request("say", "--", "--json", "-5").text == "--json -5", "nothing is an option after --")
        expect(try request("say", "--", "--help").text == "--help", "help after -- is text")
    }

    static func options() throws {
        let folder = temporary.appendingPathComponent("cue-tip-command-tests-\(getpid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let here = try request("notify", "--project", folder.lastPathComponent, "x").projectDir
        expect(here == folder.standardizedFileURL.path, "a relative project becomes a whole path")
        expect(try request("list", "--unread", "--limit", "5").limit == 5, "limit")
        expect(try request("list", "--unread").filter == .unread, "unread")
        expect(try request("list").filter == .all, "everything by default")
        expect(try parse("status", "--json") == .request(CommandRequest(.status), .json, .never), "json")
    }

    static func simpleCommands() throws {
        expect(try request("read", "clipboard").command == .readClipboard, "read clipboard")
        expect(try request("pane", "hide").command == .paneHide, "pane hide")
        expect(try request("config", "write").command == .configWrite, "config write")
        expect(try request("check-updates").command == .checkUpdates, "check-updates")
        expect(try request("play").item == nil, "play")
        expect(try request("play", "ab12").item == "ab12", "play an item")
        expect(try request("speed", "1.5x").speed == 1.5 && request("speed", "2×").speed == 2, "speed with a sign")
        expect(try request("cards", "pause").minutes == nil && request("cards", "pause", "30").minutes == 30, "cards pause")
        expect(try request("dismiss", "--all").command == .dismissAll, "dismiss all")
        for arguments in [["help"], ["--help"], ["notify", "--help"], ["open", "say", "-h"]] {
            expect(try CommandArguments.parse(arguments, directory: temporary) == .help, "help: \(arguments)")
        }
    }

    static func opening() throws {
        expect(try parse("open") == .open, "open alone")
        expect(try parse("open", "history") == .request(CommandRequest(.openHistory), .text, .ifNeeded), "open history")
        expect(try parse("open", "status", "--json") == .request(CommandRequest(.status), .json, .ifNeeded), "open and a command")
        guard case .request(let notice, _, .ifNeeded) = try parse("open", "notify", "--title", "A", "history") else {
            fatalError("open notify")
        }
        expect(notice.command == .notify && notice.title == "A" && notice.text == "history", "open keeps the command's arguments")
        expect(try parse("notify", "open") != parse("open", "notify", "open"), "open as text does not open")
    }

    static func usageErrors() {
        expect(problem() == "no command given", "nothing")
        expect(problem("frobnicate") == "unknown command \"frobnicate\"", "unknown command")
        expect(problem("open", "frobnicate") == "unknown command \"frobnicate\"", "unknown command after open")
        expect(problem("open", "open") == "open takes another command", "open open")
        expect(problem("say", "--speak", "x") == "unknown option --speak", "say always speaks")
        expect(problem("notify", "x", "--title") == "--title needs a value", "missing value")
        expect(problem("notify", "x", "--project", "no-such-folder").contains("is not a folder"), "missing folder")
        expect(problem("notify", "x", "--project", "").contains("is not a folder"), "empty folder")
        expect(problem("pause", "now") == "pause does not take \"now\"", "extra word")
        expect(problem("speed", "fast") == "\"fast\" is not a speed" && !problem("speed", "inf").isEmpty, "bad speed")
        expect(!problem("list", "--limit", "0").isEmpty && !problem("cards", "pause", "-1").isEmpty, "out of range")
        expect(!problem("dismiss").isEmpty && !problem("dismiss", "ab", "--all").isEmpty, "dismiss needs one of the two")
        expect(problem("read") == "read needs clipboard or selection", "read what")
    }

    // MARK: Wire

    static func coding() throws {
        var notice = CommandRequest(.notify)
        notice.text = "a/b"
        notice.projectDir = "/x"
        let line = String(decoding: try CommandCoding.encoder.encode(notice), as: UTF8.self)
        expect(line == #"{"command":"notify","project_dir":"/x","text":"a/b","version":1}"#, "request on the wire: \(line)")
        let typed = Data(#"{"version":1,"command":"read.clipboard"}"#.utf8)
        expect(try CommandCoding.decoder.decode(CommandRequest.self, from: typed) == CommandRequest(.readClipboard), "a request typed by hand")

        let item = summary(title: "T")
        let reply = CommandReply(status: .done, message: "Reading", items: [item])
        let back = try CommandCoding.decoder.decode(CommandReply.self, from: CommandCoding.encoder.encode(reply))
        expect(back.items == [item] && back.message == "Reading", "a reply survives the socket")
    }

    static func itemMatching() {
        let a = UUID(uuidString: "AB120000-0000-0000-0000-000000000000")!, b = UUID(uuidString: "AB340000-0000-0000-0000-000000000000")!
        expect(ItemMatch("ab12", in: [a, b]) == .found(a), "start of an ID, any case")
        expect(ItemMatch(b.uuidString, in: [a, b]) == .found(b), "whole ID")
        expect(ItemMatch("ab", in: [a, b]) == .ambiguous, "two items")
        expect(ItemMatch("cd", in: [a, b]) == .none && ItemMatch("", in: [a]) == .none, "no item")
    }

    // MARK: Output

    static func summary(title: String?, preview: String = "Hello") -> ItemSummary {
        ItemSummary(id: UUID(uuidString: "AB120000-0000-0000-0000-000000000000")!, source: "script", state: .unplayed, title: title,
                    project: nil, projectDir: nil, createdAt: Date(timeIntervalSince1970: 1_000), preview: preview)
    }

    static func output() {
        let now = Date(timeIntervalSince1970: 1_000 + 7_200)
        let rows = CommandReply(status: .done, items: [summary(title: "Deploy"), summary(title: nil, preview: "a\u{1B}[31mb\nc")])
        expect(CommandOutput.text(for: rows, now: now) == """
            ab120000  unplayed  2h  Deploy  Hello
            ab120000  unplayed  2h  script  a [31mb c
            """, "aligned rows without control characters")
        expect(CommandOutput.text(for: CommandReply(status: .done, items: [])) == "Nothing to list", "empty list")
        expect(CommandOutput.text(for: CommandReply(status: .done, message: "Reading", items: [summary(title: nil)])) == "Reading", "message first")
        expect(CommandOutput.oneLine("abcdef", limit: 4) == "abc…", "clipped")
    }

    // MARK: Items

    static func item(rewrites: [RewriteMode: RewriteResult]) -> QueueItem {
        QueueItem(id: UUID(), source: .script, hook: nil, sessionID: nil, title: "T", projectName: nil, projectDir: nil, createdAt: Date(),
                  original: "**Hi**", rewrites: rewrites, selectedMode: .full, selectedVersion: .speakable, playState: .unplayed,
                  fallbackMarker: .none, resumeOffset: nil, resumeSpokenText: nil)
    }

    static func spokenOrigin() {
        expect(item(rewrites: [:]).resolveSpokenText() == SpokenText(text: "Hi", origin: .plain), "as written is not a fallback")
        expect(item(rewrites: [.full: .failed("x")]).resolveSpokenText().origin == .fallbackStrip, "a failed rewrite is")
    }

    // MARK: Main thread

    /// Calls from another thread while the main one is held up for `delay`, then does work that takes `duration`.
    static func call(delay: TimeInterval, duration: TimeInterval) -> (outcome: MainThreadCall.Outcome<Int>, runs: Int) {
        nonisolated(unsafe) var outcome: MainThreadCall.Outcome<Int>?
        nonisolated(unsafe) var runs = 0
        DispatchQueue.main.async { usleep(UInt32(delay * 1_000_000)) }
        Thread.detachNewThread {
            let result = MainThreadCall.run(startLimit: 0.3, finishLimit: 0.6) {
                runs += 1
                usleep(UInt32(duration * 1_000_000))
                return 7
            }
            DispatchQueue.main.async { outcome = result }
        }
        while outcome == nil { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        return (outcome!, runs)
    }

    static func mainThreadCalls() {
        if case (.answered(7), 1) = call(delay: 0, duration: 0) {} else { fatalError("answers") }
        if case (.answered(7), 1) = call(delay: 0, duration: 0.5) {} else { fatalError("work that has started is waited for") }
        if case (.notStarted, 0) = call(delay: 0.8, duration: 0) {} else { fatalError("work that was given up on is not done") }
        if case (.unfinished, 1) = call(delay: 0, duration: 1.3) {} else { fatalError("work that takes too long is not called busy") }
    }

    /// History saved before items had titles.
    static func oldHistory() throws {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item(rewrites: [:]))) as! [String: Any]
        object["title"] = nil
        let old = try JSONDecoder().decode(QueueItem.self, from: JSONSerialization.data(withJSONObject: object))
        expect(old.title == nil && old.original == "**Hi**", "an item without a title still loads")
    }
}
