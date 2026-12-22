import AppKit
import Combine

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private unowned let coordinator: AppCoordinator
    private let hotkeys: HotkeyManager
    private let statusItem: NSStatusItem
    private var playbackToken: ObservationToken?
    private let updates: UpdateController
    private var updatesSubscription: AnyCancellable?
    /// The SF Symbol on the button, so the image is only rebuilt when it changes (progress updates arrive ten times a second).
    private var iconSymbol: String?

    init(coordinator: AppCoordinator, hotkeys: HotkeyManager, updates: UpdateController) {
        self.coordinator = coordinator
        self.hotkeys = hotkeys
        self.updates = updates
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        playbackToken = coordinator.playback.addObserver { [weak self] event in
            guard let self, case .statusChanged = event else { return }
            self.updateIcon(for: self.updates.state)
        }
        // `$state` publishes before the property changes, so the icon is worked out from the value it sends.
        // It also sends the current value now, which sets the first icon.
        updatesSubscription = updates.$state.sink { [weak self] state in self?.updateIcon(for: state) }
    }

    deinit {
        MainActor.assumeIsolated { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    private func updateIcon(for updateState: UpdateState) {
        var symbol = "text.bubble"
        if case .playing = coordinator.playback.status {
            symbol = "waveform"
        } else if case .available = updateState {
            // An update is waiting. Not while reading, when the waveform says more.
            symbol = "arrow.down.circle"
        }
        guard symbol != iconSymbol else { return }
        iconSymbol = symbol
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "cue-tip")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let playback = coordinator.playback
        let hasCurrent = playback.currentItemID != nil
        let hasPlayable = hasCurrent || !coordinator.store.items.isEmpty

        let updateItem: (title: String, enabled: Bool)?
        switch updates.state {
        case .available(let offer):
            updateItem = ("Update Available: \(offer.version.display)…", true)
        case .downloading(_, let progress):
            let percent = progress.fraction.formatted(.percent.precision(.fractionLength(0)))
            updateItem = ("Downloading Update… \(percent)", false)
        case .verifying, .installing:
            updateItem = ("Installing Update…", false)
        case .idle, .checking, .upToDate, .failed:
            updateItem = nil
        }
        if let updateItem {
            add(to: menu, updateItem.title, #selector(showUpdate), enabled: updateItem.enabled)
            menu.addItem(.separator())
        }

        add(to: menu, "Open cue-tip…", #selector(openWindow))
        add(to: menu, "Settings…", #selector(openSettings))
        menu.addItem(.separator())

        var playTitle = "Play"
        switch playback.status {
        case .playing: playTitle = "Pause"
        case .paused: playTitle = "Resume"
        case .idle, .loading, .failed: playTitle = "Play"
        }
        add(to: menu, title(playTitle, for: .playPause), #selector(playPause), enabled: hasPlayable)
        add(to: menu, title("Skip", for: .skip), #selector(skip), enabled: hasCurrent)
        add(to: menu, title("Stop", for: .stop), #selector(stop), enabled: hasCurrent)
        menu.addItem(.separator())
        add(to: menu, title("Read Clipboard", for: .readClipboard), #selector(readClipboard))
        add(to: menu, title("Read Selection", for: .readSelection), #selector(readSelection))
        let barTitle: String
        switch coordinator.bar.visibility {
        case .hidden: barTitle = "Show voices-in-my-head"
        case .visible: barTitle = "Hide voices-in-my-head"
        }
        add(to: menu, title(barTitle, for: .toggleFloatingBar), #selector(toggleBar))
        if let until = coordinator.responseCardsPausedUntil {
            let time = until.formatted(date: .omitted, time: .shortened)
            add(to: menu, "Resume Response Cards (Paused Until \(time))", #selector(resumeCards))
        }

        menu.addItem(.separator())
        add(to: menu, "Check for Updates…", #selector(checkForUpdates), enabled: updates.activity == .quiet)
        add(to: menu, "Quit cue-tip", #selector(quit))
    }

    private func title(_ base: String, for action: HotkeyAction) -> String {
        guard let binding = hotkeys.binding(for: action) else { return base }
        let suffix = hotkeys.isRegistered(action) ? binding.display : "(unavailable)"
        return "\(base)  \(suffix)"
    }

    private func add(to menu: NSMenu, _ title: String, _ selector: Selector, enabled: Bool = true) {
        // No keyEquivalent: global hotkeys are shown in the title only.
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
    }

    @objc private func openWindow() { coordinator.openMainWindow() }
    @objc private func openSettings() { coordinator.openSettings() }
    @objc private func playPause() { coordinator.playPauseFromHotkey() }
    @objc private func skip() { coordinator.playback.skip() }
    @objc private func stop() { coordinator.playback.stop() }
    @objc private func readClipboard() { coordinator.readClipboard() }
    @objc private func readSelection() { coordinator.readSelection() }
    @objc private func toggleBar() { coordinator.bar.toggle() }
    @objc private func resumeCards() { coordinator.resumeResponseCards() }
    @objc private func showUpdate() { updates.presentPrompt() }
    @objc private func checkForUpdates() { coordinator.checkForUpdates() }
    @objc private func quit() { NSApp.terminateFromRunLoop() }
}
