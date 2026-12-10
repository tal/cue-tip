import AppKit

@MainActor
final class AppCoordinator {
    let store: QueueStore
    let rewrites: RewriteService
    let playback: PlaybackController
    let bar: FloatingBarController

    var selectedItemIDProvider: (() -> UUID?)?

    private let socketServer: SocketServer
    private var hotkeys: HotkeyManager?
    private var statusItem: StatusItemController?
    private var window: NSWindow?
    private var storeToken: ObservationToken?
    private let enqueueSound: NSSound? = {
        let sound = NSSound(named: "Tink")
        sound?.volume = 0.25
        return sound
    }()

    init() {
        let store = QueueStore()
        self.store = store
        self.rewrites = RewriteService(store: store)
        self.playback = PlaybackController(store: store)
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

        let hotkeys = HotkeyManager { [weak self] action in self?.handle(action) }
        self.hotkeys = hotkeys
        let results = hotkeys.registerDefaults()

        statusItem = StatusItemController(coordinator: self, hotkeyResults: results)

        storeToken = store.addObserver { [weak self] change in
            guard let self, case .inserted(let id) = change, let item = self.store.item(id) else { return }
            switch item.source {
            case .claudeCode, .paste: self.enqueueSound?.stop(); self.enqueueSound?.play()
            case .selection, .clipboard: break
            }
        }
    }

    /// A second process (e.g. the binary run directly, bypassing LaunchServices) would add a
    /// duplicate status item and fail to register hotkeys. Ask the running instance to reopen
    /// (which shows its floating bar, as a relaunch should) and quit this one.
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
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func shutdown() {
        socketServer.stop()
        rewrites.cancelAll()
        playback.stop()
        hotkeys?.unregisterAll()
    }

    // MARK: Window

    /// The only place the app is activated.
    func openMainWindow() {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "cue-tip"
            window.minSize = NSSize(width: 760, height: 520)
            window.isReleasedWhenClosed = false
            let controller = QueueViewController(coordinator: self)
            window.contentViewController = controller
            selectedItemIDProvider = { [weak controller] in controller?.selectedItemID }
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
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
        }
    }

    func playPauseFromHotkey() {
        if playback.currentItemID != nil {
            playback.togglePlayPause()
        } else if let id = selectedItemIDProvider?(), store.item(id) != nil {
            playback.play(id)
        } else if let newest = store.items.last(where: { $0.playState == .unplayed }) {
            playback.play(newest.id)
        } else {
            NSSound.beep()
        }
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
        }
    }
}
