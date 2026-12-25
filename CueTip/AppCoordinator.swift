import AppKit

@MainActor
final class AppCoordinator {
    let store: QueueStore
    let rewrites: RewriteService
    let playback: PlaybackController
    let bar: FloatingBarController

    private let socketServer: SocketServer
    /// Media keys while reading, and pausing and resuming other apps' audio.
    private let media: MediaSessionController
    private(set) lazy var hotkeys = HotkeyManager { [weak self] action in self?.handle(action) }
    private var statusItem: StatusItemController?
    /// Made the first time it is opened.
    private var openedHistoryWindow: HistoryWindowController?
    private var historyWindow: HistoryWindowController {
        if let openedHistoryWindow { return openedHistoryWindow }
        let made = HistoryWindowController(coordinator: self)
        openedHistoryWindow = made
        return made
    }
    private var storeToken: ObservationToken?
    private var finishObserver: NSObjectProtocol?
    private var responseStack: ResponseStackController?
    /// Made in `start()`, so a duplicate launch that hands off never checks for updates.
    private(set) var updates: UpdateController?
    private let enqueueSound: NSSound? = {
        let sound = NSSound(named: "Tink")
        sound?.volume = 0.25
        return sound
    }()

    init() {
        let store = QueueStore(history: .standard)
        self.store = store
        self.rewrites = RewriteService(store: store)
        self.playback = PlaybackController(store: store)
        self.media = MediaSessionController(playback: playback, store: store)
        self.bar = FloatingBarController(playback: playback, store: store)
        self.socketServer = SocketServer()
    }

    func start() {
        rewrites.start()

        socketServer.delegate = store
        do {
            switch try socketServer.start() {
            case .listening(let url):
                NSLog("cue-tip: socket listening at %@", url.path)
            case .alreadyOwned(let url):
                NSLog("cue-tip: socket at %@ is owned by another instance; handing off and quitting", url.path)
                handOffToRunningInstance()
                return
            }
        } catch {
            NSLog("cue-tip: socket server failed to start: %@", error.localizedDescription)
        }

        hotkeys.registerBindings()
        // After the hand-off check, so an instance that quits early never claims Now Playing.
        media.start(onTogglePlayPause: { [weak self] in self?.playPauseFromHotkey() })

        let updates = UpdateController(playback: playback)
        self.updates = updates
        statusItem = StatusItemController(coordinator: self, hotkeys: hotkeys, updates: updates)
        responseStack = ResponseStackController(store: store, playback: playback, bar: bar)
        updates.start()

        storeToken = store.addObserver { [weak self] change in
            guard let self, case .inserted(let id) = change, let item = self.store.item(id) else { return }
            switch item.source {
            case .claudeCode, .codex, .paste: self.enqueueSound?.stop(); self.enqueueSound?.play()
            case .selection, .clipboard: break
            }
        }

        finishObserver = NotificationCenter.default.addObserver(
            forName: PlaybackController.finishedNaturallyNotification, object: playback, queue: .main
        ) { [weak self] note in
            let finished = note.userInfo?[PlaybackController.itemIDKey] as? UUID
            // Deferred a turn so every observer has seen the finish and `.idle` before the next item loads.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.advanceAfterNaturalFinish(of: finished) }
            }
        }
    }

    // MARK: Auto-advance

    /// With auto-advance on, opens the oldest unplayed response, else the oldest paused one (from its place).
    /// Does nothing if something else started in the meantime.
    private func advanceAfterNaturalFinish(of finished: UUID?) {
        guard playback.autoAdvance == .on, playback.currentItemID == nil else { return }
        guard let next = store.nextToAdvance(excluding: finished) else { return }
        playback.resume(next.id)
    }

    /// A second process (e.g. the binary run directly, bypassing LaunchServices) would add a
    /// duplicate status item and fail to register hotkeys. Ask the running instance to reopen
    /// (which opens its history and settings window, as a relaunch should) and quit this one.
    private func handOffToRunningInstance() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let others = Bundle.main.bundleIdentifier.map {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).filter { $0.processIdentifier != ownPID }
        } ?? []
        guard let url = others.first?.bundleURL else {
            NSApp.terminate(nil)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { NSApp.terminateFromRunLoop() } }
        }
    }

    /// Quit step one, before AppKit terminates: stops speech, then returns what still has to happen off the main
    /// thread before the app goes (playing other media again), or nil when nothing does.
    func prepareForQuit() -> (@Sendable () async -> Void)? {
        // Stops playback itself before resuming other media, so that media never plays over cue-tip's speech.
        media.shutdown()
    }

    func shutdown() {
        updates?.stop()
        socketServer.stop()
        rewrites.cancelAll()
        playback.stop()
        hotkeys.unregisterAll()
        responseStack?.shutdown()
        store.flush()
        if let finishObserver { NotificationCenter.default.removeObserver(finishObserver) }
        finishObserver = nil
    }

    // MARK: Window

    /// Opens the history window on whatever it showed last.
    func openMainWindow() {
        historyWindow.show(nil)
    }

    func makeSettingsViewController() -> SettingsViewController {
        SettingsViewController(playback: playback, hotkeys: hotkeys, glass: bar.glassSettingsStore, updates: updates,
                               showGlassTuning: { [weak bar] in bar?.showGlassTuning() })
    }

    /// Checks GitHub now and shows the Software Update window with the answer.
    func checkForUpdates() {
        guard let updates else { return }
        updates.check(kind: .manual)
        updates.presentPrompt()
    }

    /// When "Clear All and Pause" on a response card ends, or nil if cards aren't paused.
    var responseCardsPausedUntil: Date? { responseStack?.pausedUntil }

    func resumeResponseCards() { responseStack?.resumeCards() }

    /// Settings live in the history window, behind the button at the bottom of its sidebar.
    func openSettings() {
        historyWindow.show(.settings)
    }

    // MARK: Actions

    func handle(_ action: HotkeyAction) {
        switch action {
        case .playPause: playPauseFromHotkey()
        case .skip: playback.skip()
        case .stop: playback.stop()
        case .readSelection: readSelection()
        case .readClipboard: readClipboard()
        case .toggleFloatingBar: bar.toggle()
        case .glassTuning: bar.toggleGlassTuning()
        case .focusResponseCards:
            if responseStack?.focusNewest() != .focused { NSSound.beep() }
        }
    }

    func playPauseFromHotkey() {
        if playback.currentItemID != nil {
            playback.togglePlayPause()
        } else if let id = historyWindowSelection, store.item(id) != nil {
            // A paused-partway item picks up at its word; anything else plays from the top.
            playback.resume(id)
        } else if let newest = store.items.last(where: { $0.playState == .unplayed && !store.restoredIDs.contains($0.id) }) {
            playback.play(newest.id)
        } else if let paused = store.items.last(where: { $0.playState == .paused && !store.restoredIDs.contains($0.id) }) {
            playback.resume(paused.id)
        } else {
            NSSound.beep()
        }
    }

    /// The item selected in the history window, if it has been opened and shows an item.
    private var historyWindowSelection: UUID? {
        openedHistoryWindow?.selectedItemID
    }

    func readSelection() {
        Task { [weak self] in
            let result = await TextCapture.selection()
            self?.handle(result, source: .selection)
        }
    }

    func readClipboard() {
        handle(TextCapture.clipboard(), source: .clipboard)
    }

    private func handle(_ result: CaptureResult, source: ItemSource) {
        switch result {
        case .text(let text):
            let item = store.enqueue(source: source, text: text)
            playback.play(item.id)
        case .needsAccessibility:
            NSSound.beep()
            bar.show(reason: .hotkey)
            bar.setStatusMessage("Grant Accessibility access to cue-tip to read selections")
        case .empty:
            NSSound.beep()
        case .busy:
            break
        }
    }
}
