import Foundation

/// MediaRemote command IDs the adapter's `send` takes.
enum MediaCommand: Int {
    case play = 0
    case pause = 1
}

enum AdapterRun: Sendable {
    case finished(status: Int32, stdout: Data, stderr: Data)
    case launchFailed(String)
    case timedOut
}

/// What a guarded `send` did.
enum SendOutcome: Equatable, Sendable {
    /// The adapter exited 0: the command was dispatched to the expected app.
    case sent
    /// The adapter found a different app (or state) at the front and sent nothing.
    case refused
    /// Nothing was sent: the adapter or perl failed before dispatching, or never started.
    case failed
    /// Killed at the timeout: the command may or may not have been dispatched.
    case unknown
}

/// The playback state the guarded `send` expects the target app to be in.
enum ExpectedPlayState: String, Sendable { case playing = "yes", paused = "no" }

enum OperationCancellation: Equatable, Sendable { case running, cancelled }

/// Lets the session cancel an adapter operation that is already running off the main thread. The operation checks
/// it immediately before it sends.
final class CancellationToken: @unchecked Sendable {
    private let box = LockedBox(OperationCancellation.running)

    var state: OperationCancellation { box.value }
    func cancel() { box.value = .cancelled }
    func reinstate() { box.value = .running }
}

/// Reads and controls other apps' media through the bundled mediaremote-adapter (BSD-3-Clause, see
/// Vendor/mediaremote-adapter). Since macOS 15.4 only entitled Apple binaries may use MediaRemote, so the adapter's
/// framework is loaded into `/usr/bin/perl`, which is. Every call runs off the main thread with a timeout, and any
/// failure degrades quietly: other media is simply left alone.
struct MediaRemoteAdapter: Sendable {
    let scriptPath: String
    let frameworkPath: String

    /// `get` waits at most 2 s inside the adapter.
    static let readTimeout: TimeInterval = 3
    /// A guarded `send` can wait 2 s for command validation, 2 s to read the now playing app and 2 s for the
    /// command to complete, so the outer timeout must outlast all three or a pause that did land gets forgotten.
    static let sendTimeout: TimeInterval = 7
    private static let perlPath = "/usr/bin/perl"
    private static let ownClaimRetries = 3
    private static let ownClaimRetryDelay: UInt64 = 300_000_000
    private static let pauseConfirmAttempts = 4
    private static let pauseConfirmDelay: UInt64 = 250_000_000
    /// The adapter's exit code when the now playing app was not the expected one (see UPSTREAM.txt).
    private static let targetMismatchStatus: Int32 = 3

    /// nil when the bundled framework or script, or `/usr/bin/perl`, is missing.
    static let bundled: MediaRemoteAdapter? = {
        guard let framework = Bundle.main.privateFrameworksURL?.appendingPathComponent("MediaRemoteAdapter.framework"),
              let script = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl"),
              FileManager.default.fileExists(atPath: framework.appendingPathComponent("MediaRemoteAdapter").path),
              FileManager.default.isExecutableFile(atPath: perlPath)
        else {
            NSLog("cue-tip: media adapter is not bundled; other audio will not be paused")
            return nil
        }
        return MediaRemoteAdapter(scriptPath: script.path, frameworkPath: framework.path)
    }()

    // MARK: Commands

    /// What another app is playing. Any failure reads as `.unreadable`.
    func nowPlaying() async -> SnapshotRead {
        switch await run(["get", "--no-artwork", "--now", "--allow-missing-title"], timeout: Self.readTimeout) {
        case .finished(0, let stdout, _):
            let read = NowPlayingSnapshot.read(stdout)
            if read == .unreadable { Self.log("get printed unreadable output", stdout) }
            return read
        case let other:
            Self.log("get", other)
            return .unreadable
        }
    }

    /// Sends `command` to the Now Playing app, but only if that app is still `target` and in `state`: the adapter
    /// checks inside its own process, right before dispatching, and refuses otherwise. Without `--force` it also
    /// refuses a command the app doesn't support or has disabled.
    func send(_ command: MediaCommand, to target: PausedTarget, expecting state: ExpectedPlayState) async -> SendOutcome {
        var arguments = ["send", String(command.rawValue), "--expect-pid=\(target.processIdentifier)",
                         "--expect-playing=\(state.rawValue)"]
        if let bundle = target.bundleIdentifier { arguments.append("--expect-bundle-id=\(bundle)") }
        let result = await run(arguments, timeout: Self.sendTimeout)
        switch result {
        case .finished(0, _, _):
            return .sent
        case .finished(Self.targetMismatchStatus, _, _):
            Self.log("send \(command) refused: the now playing app changed", result)
            return .refused
        case .timedOut:
            Self.log("send \(command)", result)
            return .unknown
        case let other:
            Self.log("send \(command)", other)
            return .failed
        }
    }

    /// Pauses another app's media if it is playing, and returns what was paused, as read back AFTER the pause.
    /// Nothing is sent once `cancellation` is cancelled (the session already ended, or cue-tip is quitting). When
    /// the pause times out its result is unknown, so one more read decides: that same app paused means it landed.
    func pauseIfPlaying(ownPID: Int32, ownBundleID: String?, cancellation: CancellationToken) async -> PausedMedia? {
        let read = await nowPlaying()
        guard case .pause(let before) = PauseDecision.decide(read, ownPID: ownPID, ownBundleID: ownBundleID) else {
            return nil
        }
        // Immediately before launching the pause.
        guard cancellation.state == .running else {
            NSLog("cue-tip: pause of other media cancelled before it was sent")
            return nil
        }
        let target = PausedTarget(before)
        switch await send(.pause, to: target, expecting: .playing) {
        case .sent:
            return await confirmedPause(of: before, attempts: Self.pauseConfirmAttempts)
        case .unknown:
            return await confirmedPause(of: before, attempts: 1)
        case .refused, .failed:
            return nil
        }
    }

    /// The paused snapshot of `before`'s app, read back after the pause. nil when it never shows as paused.
    private func confirmedPause(of before: NowPlayingSnapshot, attempts: Int) async -> PausedMedia? {
        for attempt in 1...attempts {
            switch PauseConfirmation.decide(before: before, await nowPlaying()) {
            case .confirmed(let media):
                return media
            case .stillPlaying where attempt < attempts:
                try? await Task.sleep(nanoseconds: Self.pauseConfirmDelay)
            case .stillPlaying, .notConfirmed:
                NSLog("cue-tip: could not confirm that other media paused; it will not be resumed")
                return nil
            }
        }
        return nil
    }

    /// Plays `media` again only if it is still the Now Playing app, still paused where cue-tip left it. Retries
    /// briefly while cue-tip's own just-released claim still shows. Checks `cancellation` immediately before sending,
    /// so a resume overtaken by new speech plays nothing and leaves ownership with the new session.
    func resumeIfStillPaused(_ media: PausedMedia, ownPID: Int32, ownBundleID: String?,
                             cancellation: CancellationToken) async -> ResumeDecision {
        var decision = ResumeDecision.decide(media, await nowPlaying(), ownPID: ownPID, ownBundleID: ownBundleID)
        var retries = 0
        while decision == .ownClaimStillShowing, retries < Self.ownClaimRetries, cancellation.state == .running {
            retries += 1
            try? await Task.sleep(nanoseconds: Self.ownClaimRetryDelay)
            decision = ResumeDecision.decide(media, await nowPlaying(), ownPID: ownPID, ownBundleID: ownBundleID)
        }
        guard decision == .resume else { return decision }
        guard cancellation.state == .running else { return .cancelled }
        switch await send(.play, to: PausedTarget(media), expecting: .paused) {
        case .sent: return .resume
        case .refused: return .targetChanged
        case .failed, .unknown: return .playFailed
        }
    }

    // MARK: Running perl

    private func run(_ arguments: [String], timeout: TimeInterval) async -> AdapterRun {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.runBlocking(arguments, timeout: timeout))
            }
        }
    }

    private func runBlocking(_ arguments: [String], timeout: TimeInterval) -> AdapterRun {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.perlPath)
        process.arguments = [scriptPath, frameworkPath] + arguments
        // Keep the user's shell setup from changing which perl runs or how it loads.
        process.environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !["PERL", "VERSIONER_PERL", "DYLD_", "MEDIAREMOTEADAPTER_"].contains { key.hasPrefix($0) }
        }
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .launchFailed(error.localizedDescription)
        }

        let timedOut = LockedBox(false)
        let killer = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.value = true
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

        // Both pipes are drained at once so neither can fill up and stall perl.
        let errorOutput = LockedBox(Data())
        let errorRead = DispatchGroup()
        errorRead.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errorOutput.value = stderr.fileHandleForReading.readDataToEndOfFile()
            errorRead.leave()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        errorRead.wait()
        process.waitUntilExit()
        killer.cancel()

        if timedOut.value { return .timedOut }
        return .finished(status: process.terminationStatus, stdout: output, stderr: errorOutput.value)
    }

    // MARK: Logging

    private static func log(_ what: String, _ run: AdapterRun) {
        switch run {
        case .finished(let status, _, let stderr):
            log("\(what) exited \(status)", stderr)
        case .launchFailed(let reason):
            NSLog("cue-tip: media adapter %@ could not start perl: %@", what, reason)
        case .timedOut:
            NSLog("cue-tip: media adapter %@ timed out", what)
        }
    }

    private static func log(_ what: String, _ output: Data) {
        let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        NSLog("cue-tip: media adapter %@: %@", what, String(text.prefix(300)))
    }
}

/// Who a guarded command is for.
struct PausedTarget: Sendable {
    let processIdentifier: Int32
    let bundleIdentifier: String?

    init(_ snapshot: NowPlayingSnapshot) {
        processIdentifier = snapshot.processIdentifier
        bundleIdentifier = snapshot.bundleIdentifier
    }

    init(_ media: PausedMedia) {
        processIdentifier = media.processIdentifier
        bundleIdentifier = media.bundleIdentifier
    }
}

/// A value shared between threads.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&stored)
    }
}
