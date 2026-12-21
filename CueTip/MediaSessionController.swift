import Foundation

/// Connects playback to the media keys and to other apps' media: feeds playback status into `MediaSessionMachine`
/// and carries out its effects (timers, adapter calls, the Now Playing claim). Voice previews never change
/// `PlaybackController.status`, so they never start a session.
@MainActor
final class MediaSessionController {
    private let playback: PlaybackController
    private let store: QueueStore
    private let adapter: MediaRemoteAdapter?
    private let claim = NowPlayingClaim()
    private var machine = MediaSessionMachine()
    private var timers: [MediaTimer: DispatchWorkItem] = [:]
    private var settings: MediaSessionSettings
    private var statusToken: ObservationToken?
    private var defaultsObserver: NSObjectProtocol?
    private var onTogglePlayPause: (@MainActor () -> Void)?
    private var claimedItemID: UUID?
    private var pauseRun: Run<PausedMedia?>?
    private var resumeRun: Run<ResumeDecision>?

    init(playback: PlaybackController, store: QueueStore, adapter: MediaRemoteAdapter? = .bundled) {
        self.playback = playback
        self.store = store
        self.adapter = adapter
        self.settings = Self.currentSettings(adapter: adapter)
    }

    func start(onTogglePlayPause: @escaping @MainActor () -> Void) {
        self.onTogglePlayPause = onTogglePlayPause
        claim.onCommand = { [weak self] command in self?.mediaKey(command) }
        statusToken = playback.addObserver { [weak self] event in
            guard let self, case .statusChanged(let status) = event else { return }
            self.statusChanged(status)
        }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.defaultsChanged() }
        }
    }

    /// On quit: stops cue-tip's speech, lets go of Now Playing and plays again, right away, anything cue-tip paused,
    /// all within one overall `deadline`, after which it returns regardless. The speech stops first so the other app
    /// never plays over it, and the status observer goes first so the stop's idle can't start a settle timer that
    /// would never fire. At most one resume runs: a pending pause is cancelled and awaited, a running resume is awaited.
    func shutdown(deadline: TimeInterval) async {
        statusToken?.cancel()
        statusToken = nil
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        claim.onCommand = nil
        playback.stop()

        var cleanup: (@Sendable () async -> Void)?
        for effect in machine.handle(.terminate, settings: settings) {
            switch effect {
            case .resumeOtherNow(let media):
                cleanup = { [adapter] in
                    await Self.resumeOnQuit(media, adapter: adapter)
                }
            case .resumeAfterPendingPause(let carried):
                let run = pauseRun
                pauseRun = nil
                run?.cancellation.cancel()
                let pauseTask = run?.task
                cleanup = { [adapter] in
                    let paused = await pauseTask?.value
                    if let media = paused ?? carried {
                        await Self.resumeOnQuit(media, adapter: adapter)
                    }
                }
            case .awaitRunningResume(let media):
                let run = resumeRun
                resumeRun = nil
                run?.cancellation.reinstate()
                let resumeTask = run?.task
                cleanup = { [adapter] in
                    if let resumeTask, await resumeTask.value != .cancelled { return }
                    await Self.resumeOnQuit(media, adapter: adapter)
                }
            default:
                perform(effect)
            }
        }
        guard let cleanup else { return }
        await Self.run(cleanup, within: deadline)
    }

    nonisolated private static func resumeOnQuit(_ media: PausedMedia, adapter: MediaRemoteAdapter?) async {
        guard let adapter else { return }
        let decision = await adapter.resumeIfStillPaused(media, own: .current, cancellation: CancellationToken())
        log(resume: decision, context: .quit)
    }

    /// Runs `work`, but returns after `seconds` even if it has not finished (an adapter call can't be interrupted).
    nonisolated private static func run(_ work: @escaping @Sendable () async -> Void, within seconds: TimeInterval) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let pending = LockedBox(true)
            let finish: @Sendable () -> Void = {
                var first = false
                pending.mutate { if $0 { $0 = false; first = true } }
                if first { continuation.resume() }
            }
            Task.detached { await work(); finish() }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { finish() }
        }
    }

    private enum ResumeLogContext: String {
        case session = ""
        case quit = " on quit"
    }

    nonisolated private static func log(resume decision: ResumeDecision, context: ResumeLogContext) {
        let when = context.rawValue
        switch decision {
        case .resume:
            NSLog("cue-tip: resumed other media%@", when)
        default:
            NSLog("cue-tip: skipped resuming other media%@: %@", when, String(describing: decision))
        }
    }

    // MARK: Events

    private func statusChanged(_ status: PlaybackStatus) {
        let item: (id: UUID, event: MediaSessionEvent)
        switch status {
        case .loading(let id): item = (id, .loading)
        case .playing(let id): item = (id, .playing)
        case .paused(let id): item = (id, .paused)
        case .idle, .failed:
            send(.ended)
            return
        }
        itemChanged(to: item.id)
        send(item.event)
    }

    private func itemChanged(to id: UUID) {
        guard id != claimedItemID else { return }
        claimedItemID = id
        guard claim.presence == .claimed else { return }
        let info = nowPlayingInfo()
        claim.update(title: info.title, artist: info.artist)
    }

    private func defaultsChanged() {
        let new = Self.currentSettings(adapter: adapter)
        guard new != settings else { return }
        let old = settings
        settings = new
        send(.settingsChanged(old: old))
    }

    /// Only acts on an item that is loading, playing or paused. The claim outlives the item by the settle delay, and
    /// a toggle then would start new playback through `playPauseFromHotkey`.
    private func mediaKey(_ command: MediaKeyCommand) {
        switch (command, playback.status) {
        case (.togglePlayPause, .loading), (.togglePlayPause, .playing), (.togglePlayPause, .paused),
             (.play, .paused), (.pause, .playing):
            onTogglePlayPause?()
        default:
            break
        }
    }

    // MARK: Machine

    private func send(_ event: MediaSessionEvent) {
        for effect in machine.handle(event, settings: settings) {
            perform(effect)
        }
    }

    private func perform(_ effect: MediaSessionEffect) {
        switch effect {
        case .claim(let phase):
            let info = nowPlayingInfo()
            claim.claim(title: info.title, artist: info.artist, phase: phase)
        case .updateClaim(let phase):
            claim.update(phase: phase)
        case .release:
            claim.release()
        case .schedule(let timer, let delay):
            timers[timer]?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.timers[timer] = nil
                    self.send(.timerFired(timer))
                }
            }
            timers[timer] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        case .cancel(let timer):
            timers.removeValue(forKey: timer)?.cancel()
        case .pauseOther(let token):
            guard let adapter else {
                send(.pauseFinished(token: token, nil))
                return
            }
            let cancellation = CancellationToken()
            let task = Task.detached {
                await adapter.pauseIfPlaying(own: .current, cancellation: cancellation)
            }
            let run = Run(token: token, cancellation: cancellation, task: task)
            pauseRun = run
            Task { [weak self] in
                let paused = await task.value
                if let paused {
                    NSLog("cue-tip: paused other media from %@", paused.bundleIdentifier ?? "pid \(paused.processIdentifier)")
                }
                guard let self else { return }
                if self.pauseRun === run { self.pauseRun = nil }
                self.send(.pauseFinished(token: token, paused))
            }
        case .cancelPause(let token):
            cancel(pauseRun, token: token)
        case .resumeOther(let media, let token):
            guard let adapter else {
                send(.resumeFinished(token: token))
                return
            }
            let cancellation = CancellationToken()
            let task = Task.detached {
                await adapter.resumeIfStillPaused(media, own: .current, cancellation: cancellation)
            }
            let run = Run(token: token, cancellation: cancellation, task: task)
            resumeRun = run
            Task { [weak self] in
                let decision = await task.value
                Self.log(resume: decision, context: .session)
                guard let self else { return }
                if self.resumeRun === run { self.resumeRun = nil }
                self.send(.resumeFinished(token: token))
            }
        case .cancelResume(let token):
            cancel(resumeRun, token: token)
        case .resumeOtherNow, .resumeAfterPendingPause, .awaitRunningResume:
            // Only produced by `.terminate`, which `shutdown` handles itself.
            break
        }
    }

    // MARK: Helpers

    private func cancel<Result>(_ run: Run<Result>?, token: Int) {
        if let run, run.token == token { run.cancellation.cancel() }
    }

    private func nowPlayingInfo() -> (title: String, artist: String?) {
        guard let id = playback.currentItemID ?? claimedItemID, let item = store.item(id) else {
            return (NowPlayingClaim.defaultName, nil)
        }
        let preview = item.preview
        return (preview.isEmpty ? NowPlayingClaim.defaultName : preview, item.projectName)
    }

    /// Without the adapter other media can't be paused, so that setting reads as off; media keys still work.
    private static func currentSettings(adapter: MediaRemoteAdapter?) -> MediaSessionSettings {
        MediaSessionSettings(mediaKeys: .saved,
                             pauseOther: adapter == nil ? .off : .saved,
                             resumeDelay: .saved)
    }
}

/// An adapter operation running off the main thread: a pause, or the one resume.
@MainActor
private final class Run<Result: Sendable> {
    let token: Int
    let cancellation: CancellationToken
    let task: Task<Result, Never>
    init(token: Int, cancellation: CancellationToken, task: Task<Result, Never>) {
        self.token = token
        self.cancellation = cancellation
        self.task = task
    }
}
