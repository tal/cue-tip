import AppKit

/// The app's executable doubles as a command, such as `cue-tip notify "Done"`. It asks the running app over its socket.
/// Only `cue-tip open` opens the app.
@MainActor
enum CommandTool {
    private enum Exit {
        static let done: Int32 = 0
        static let failed: Int32 = 1
        static let usage: Int32 = 64
        static let notRunning: Int32 = 69
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The exit status, or nil when the arguments don't ask for a command and the app should open as usual.
    static func run(_ arguments: [String]) -> Int32? {
        // Launch Services and Xcode start the app with no arguments, or with ones like `-NSDocumentRevisionsDebugMode YES`.
        let isCommand = arguments.first.map { !$0.hasPrefix("-") || ["-h", "--help"].contains($0) } ?? false
        // Run through a symlink, the executable can't find its bundle, and the app would open with the wrong settings.
        if !isCommand, Bundle.main.bundleIdentifier != nil { return nil }

        do {
            let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            switch try CommandArguments.parse(arguments, directory: directory) {
            case .help:
                print(CommandArguments.usage, terminator: "")
            case .open:
                try openApp()
                print("cue-tip is running")
            case .request(var request, let output, let launch):
                switch request.command {
                case .notify, .say: request.text = try request.text ?? standardInput()
                default: break
                }
                switch launch {
                case .never: break
                case .ifNeeded: try openApp()
                }
                return send(request, output)
            }
            return Exit.done
        } catch let error as CommandUsageError {
            return fail("cue-tip: \(error.message)\nSee cue-tip help", Exit.usage)
        } catch {
            return fail(error.localizedDescription)
        }
    }

    private static func standardInput() throws -> String {
        guard isatty(STDIN_FILENO) == 0 else { throw CommandUsageError(message: "no text given") }
        let data = try FileHandle.standardInput.readToEnd() ?? Data()
        guard let text = String(data: data, encoding: .utf8) else { throw Failure(message: "the text is not UTF-8") }
        return text
    }

    private static func send(_ request: CommandRequest, _ output: CommandArguments.Output) -> Int32 {
        guard let line = try? CommandCoding.encoder.encode(request) else { return fail("could not make the request") }
        guard line.count <= SocketServer.maxMessageBytes else { return fail("the text is too long, 1 MB is the most") }
        switch SocketClient.send(line, to: SocketServer.defaultSocketURL()) {
        case .notRunning:
            switch request.command {
            case .configRead, .configWrite: return configWithoutApp(request.command, output)
            default: return fail("cue-tip is not running", Exit.notRunning)
            }
        case .noAnswer:
            return fail("cue-tip did not answer")
        case .answer(let data):
            guard let reply = try? CommandCoding.decoder.decode(CommandReply.self, from: data) else {
                return fail("cue-tip gave an answer this command does not understand")
            }
            guard reply.status == .done else { return fail(reply.reason ?? reply.status.rawValue) }
            if request.command == .quit, let pid = reply.state?.pid, wait(quitLimit, until: { !isAlive(pid) }) == .timedOut {
                return fail("cue-tip is taking long to quit")
            }
            return succeed(reply, output)
        }
    }

    // MARK: Opening the app

    private static let launchLimit: TimeInterval = 15
    private static let quitLimit: TimeInterval = 10

    private enum Waiting { case met, timedOut }

    private static func wait(_ limit: TimeInterval, until condition: () -> Bool) -> Waiting {
        let deadline = Date().addingTimeInterval(limit)
        while !condition() {
            guard Date() < deadline else { return .timedOut }
            usleep(100_000)
        }
        return .met
    }

    private static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// Opens cue-tip in the background unless it is running, and waits until it takes requests.
    private static func openApp() throws {
        guard SocketServer.ownership() == .free else { return }
        guard let app = appBundle() else { throw Failure(message: "can't find the app this command belongs to") }

        // One command at a time: opening an app that is already starting makes it show its History window.
        let lock = Darwin.open(FileManager.default.temporaryDirectory.appendingPathComponent("cue-tip-open.lock").path,
                               O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if lock >= 0 { flock(lock, LOCK_EX) }
        defer { if lock >= 0 { close(lock) } }

        // A copy without a socket is starting, so it only needs time, or quitting, and has to be gone first.
        let pids = Bundle(url: app)?.bundleIdentifier.map {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier).filter { $0 != getpid() }
        } ?? []
        guard wait(launchLimit, until: { SocketServer.ownership() == .taken || !pids.contains(where: isAlive) }) == .met else {
            throw Failure(message: "cue-tip is open but does not answer")
        }
        guard SocketServer.ownership() == .free else { return }

        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        launch.arguments = ["-g", app.path]
        launch.standardInput = FileHandle.nullDevice
        try launch.run()
        launch.waitUntilExit()
        guard launch.terminationStatus == 0 else { throw Failure(message: "could not open \(app.path)") }
        guard wait(launchLimit, until: { SocketServer.ownership() == .taken }) == .met else {
            throw Failure(message: "cue-tip did not start in time")
        }
    }

    /// `Bundle.main` is not the app when the command runs through a symlink.
    private static func appBundle() -> URL? {
        guard var url = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        while url.path != "/" {
            if url.pathExtension == "app" { return url }
            url.deleteLastPathComponent()
        }
        return nil
    }

    // MARK: Config without the app

    /// The app reads the files when it opens and saves changes as they are made, so all that is left is to check them.
    private static func configWithoutApp(_ command: CommandName, _ output: CommandArguments.Output) -> Int32 {
        do {
            let path = ConfigFile.settings.displayPath
            var lines: [String] = []
            if command == .configRead {
                let files = try ConfigFiles(checking: AppConfig.sync())
                guard case .decoded = files.settings else { return missingFile() }
                lines = files.warnings + ["cue-tip is not running. It will read \(path) when it opens"]
            } else {
                guard case .document = try ConfigFile.settings.read() else { return missingFile() }
                lines = ["cue-tip is not running. \(path) already has its settings"]
            }
            return succeed(.done(lines.joined(separator: "\n")), output)
        } catch {
            return fail(error.localizedDescription)
        }
    }

    private static func missingFile() -> Int32 {
        fail("\(ConfigFile.settings.displayPath): no such file. Open cue-tip once to create it")
    }

    private static func succeed(_ reply: CommandReply, _ output: CommandArguments.Output) -> Int32 {
        switch output {
        case .text: print(CommandOutput.text(for: reply))
        case .json:
            guard let line = try? CommandCoding.encoder.encode(reply) else { return fail("could not write the answer") }
            print(String(decoding: line, as: UTF8.self))
        }
        return Exit.done
    }

    private static func fail(_ message: String, _ status: Int32 = Exit.failed) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return status
    }
}
