import AppKit

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private unowned let coordinator: AppCoordinator
    private let hotkeys: HotkeyManager
    private let statusItem: NSStatusItem
    private var playbackToken: ObservationToken?
    private let updates: UpdateController
    private var updatesToken: ObservationToken?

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
        updateIcon()

        playbackToken = coordinator.playback.addObserver { [weak self] event in
            if case .statusChanged = event { self?.updateIcon() }
        }
        updatesToken = updates.addObserver { [weak self] _ in self?.updateIcon() }
    }

    deinit {
        MainActor.assumeIsolated { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    private func updateIcon() {
        var symbol = "text.bubble"
        if case .playing = coordinator.playback.status {
            symbol = "waveform"
        } else if updates.waitingUpdate != nil {
            // An update is waiting. Not while reading, when the waveform says more.
            symbol = "arrow.down.circle"
        }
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

        switch updates.state {
        case .available(_, let version):
            add(to: menu, "Update Available: \(version.display)…", #selector(showUpdate))
            menu.addItem(.separator())
        case .downloading(let progress):
            let percent = progress.fraction.formatted(.percent.precision(.fractionLength(0)))
            add(to: menu, "Downloading Update… \(percent)", #selector(showUpdate), enabled: false)
            menu.addItem(.separator())
        case .verifying, .installing:
            add(to: menu, "Installing Update…", #selector(showUpdate), enabled: false)
            menu.addItem(.separator())
        case .idle, .checking, .upToDate, .failed:
            break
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
        add(to: menu, "Check for Updates…", #selector(checkForUpdates), enabled: updates.isBusy == .quiet)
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
    @objc private func quit() { NSApp.terminate(nil) }
}
