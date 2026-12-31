import AppKit

@MainActor
final class AppCoordinator {
    let store: QueueStore
    let rewrites: RewriteService
    let playback: PlaybackController
    let bar: FloatingBarController
    let config = ConfigStore()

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
    private var configObserver: NSObjectProtocol?
    private lazy var commands = CommandHandler(coordinator: self)
    private var responseStack: ResponseStackController?
    /// Made in `start()`, so a duplicate launch that hands off never checks for updates.
    private(set) var updates: UpdateController?
    private let enqueueSound: NSSound? = {
        let sound = NSSound(named: "Tink")
        sound?.volume = 0.25
        return sound
    }()

    init() {
        // Before anything reads a setting. A second copy is about to hand off, and leaves the settings to the first.
        if SocketServer.ownership() == .free { config.launch() }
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
        socketServer.onCommand = { [weak self] request in self?.commands.handle(request) ?? .rejected(reason: "busy") }
        configObserver = NotificationCenter.default.addObserver(forName: .configRead, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configWasRead() }
        }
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

        if config.phase == .waiting {
            // The other copy was there in `init` but quit since, so this one is the app after all.
            config.launch()
            configWasRead()
        }

        hotkeys.registerBindings()
        // After the hand-off check, so an instance that quits early never claims Now Playing.
        media.start(onTogglePlayPause: { [weak self] in self?.playPauseFromHotkey() })

        let updates = UpdateController(playback: playback)
        self.updates = updates
        statusItem = StatusItemController(coordinator: self, hotkeys: hotkeys, updates: updates)
        let responseStack = ResponseStackController(store: store, playback: playback, bar: bar)
        responseStack.onClear = { [weak self] ids in self?.commands.cancelReading(of: ids) }
        self.responseStack = responseStack
        bar.onDismiss = { [weak self] in self?.commands.cancelReading() }
        updates.start()

        storeToken = store.addObserver { [weak self] change in
            guard let self, case .inserted(let id) = change, let item = self.store.item(id) else { return }
            switch item.source {
            case .claudeCode, .codex, .paste: self.playArrivalSound()
            // A script's text can be read at once, so `CommandHandler` decides.
            case .selection, .clipboard, .script: break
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

    // MARK: Config file

    func readConfig() -> CommandReply {
        do {
            let lines = try config.read() + ["Read \(ConfigFile.settings.displayPath)"]
            return .done(lines.joined(separator: "\n"))
        } catch {
            return .rejected(reason: error.localizedDescription)
        }
    }

    func writeConfig() -> CommandReply {
        do {
            try config.write()
            return .done("Wrote \(ConfigFile.settings.displayPath)")
        } catch {
            return .rejected(reason: error.localizedDescription)
        }
    }

    /// Everything that keeps its own copy of a setting takes the new one. The rest reads `UserDefaults` when it needs to.
    private func configWasRead() {
        playback.reloadSettings()
        bar.glassSettingsStore.reload()
        hotkeys.reload()
        if let updates, updates.schedule != .saved { updates.schedule = .saved }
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
        // From here on a script gets "not running" instead of an answer from an app that is about to go.
        socketServer.stop()
        // Stops playback itself before resuming other media, so that media never plays over cue-tip's speech.
        return media.shutdown()
    }

    func shutdown() {
        updates?.stop()
        socketServer.stop()
        rewrites.cancelAll()
        playback.stop()
        hotkeys.unregisterAll()
        responseStack?.shutdown()
        store.flush()
        config.shutdown()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        if let finishObserver { NotificationCenter.default.removeObserver(finishObserver) }
        finishObserver = nil
    }

    // MARK: Window

    /// Opens the history window on whatever it showed last.
    func openMainWindow() {
        historyWindow.show(nil)
    }

    func openHistory() {
        historyWindow.show(.history)
    }

    func makeSettingsViewController() -> SettingsViewController {
        SettingsViewController(playback: playback, hotkeys: hotkeys, glass: bar.glassSettingsStore, updates: updates, config: config,
                               showGlassTuning: { [weak bar] in bar?.showGlassTuning() })
    }

    /// Checks GitHub now and shows the Software Update window with the answer.
    func checkForUpdates() {
        guard let updates else { return }
        updates.check(kind: .manual)
        updates.presentPrompt()
    }

    /// When a pause of the response cards ends, or nil if cards aren't paused.
    var responseCardsPausedUntil: Date? { responseStack?.pausedUntil }

    func resumeResponseCards() { responseStack?.resumeCards() }
    func pauseResponseCards(for duration: TimeInterval) { responseStack?.pause(for: duration) }
    func clearResponseCard(_ id: UUID) { responseStack?.clear(id) }
    func clearAllResponseCards() { responseStack?.clearAll() }

    func playArrivalSound() {
        enqueueSound?.stop()
        enqueueSound?.play()
    }

    /// Settings live in the history window, behind the button at the bottom of its sidebar.
    func openSettings() {
        historyWindow.show(.settings)
    }

    // MARK: Actions

    func handle(_ action: HotkeyAction) {
        switch action {
        case .playPause: playPauseFromHotkey()
        case .skip: playback.skip()
        case .stop: stop()
        case .readSelection: readSelection()
        case .readClipboard: readClipboard()
        case .toggleFloatingBar: bar.toggle()
        case .glassTuning: bar.toggleGlassTuning()
        case .focusResponseCards:
            if responseStack?.focusNewest() != .focused { NSSound.beep() }
        }
    }

    /// Stops reading, and text from a script that was about to be read.
    func stop() {
        commands.cancelReading()
        playback.stop()
    }

    func playPauseFromHotkey() {
        if playPause() == .nothingToPlay { NSSound.beep() }
    }

    enum PlayPauseResult { case handled, nothingToPlay }

    /// Pauses or resumes the current item. With none, plays the one selected in History, else the newest waiting one.
    func playPause() -> PlayPauseResult {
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
            return .nothingToPlay
        }
        return .handled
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
