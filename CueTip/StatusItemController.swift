import AppKit

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private unowned let coordinator: AppCoordinator
    private let hotkeyResults: [HotkeyAction: HotkeyRegistrationResult]
    private let statusItem: NSStatusItem
    private var playbackToken: ObservationToken?

    init(coordinator: AppCoordinator, hotkeyResults: [HotkeyAction: HotkeyRegistrationResult]) {
        self.coordinator = coordinator
        self.hotkeyResults = hotkeyResults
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
    }

    deinit {
        MainActor.assumeIsolated { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    private func updateIcon() {
        var symbol = "text.bubble"
        if case .playing = coordinator.playback.status { symbol = "waveform" }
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

        add(to: menu, "Open cue-tip…", #selector(openWindow))
        add(to: menu, "Settings…", #selector(openSettings))
        menu.addItem(.separator())

        var playTitle = "Play"
        switch playback.status {
        case .playing: playTitle = "Pause"
        case .paused: playTitle = "Resume"
        case .idle, .loading, .failed: playTitle = "Play"
        }
        add(to: menu, title(playTitle, for: .playPause), #selector(playPause), enabled: hasPlayable, action: .playPause)
        add(to: menu, title("Skip", for: .skip), #selector(skip), enabled: hasCurrent, action: .skip)
        add(to: menu, title("Stop", for: .stop), #selector(stop), enabled: hasCurrent, action: .stop)
        menu.addItem(.separator())
        add(to: menu, title("Read Clipboard", for: .readClipboard), #selector(readClipboard), action: .readClipboard)
        add(to: menu, title("Read Selection", for: .readSelection), #selector(readSelection), action: .readSelection)
        add(to: menu, title("Show voices-in-my-head", for: .toggleFloatingBar), #selector(toggleBar), action: .toggleFloatingBar)

        let speedItem = NSMenuItem(title: "Speed", action: nil, keyEquivalent: "")
        let speedMenu = NSMenu(title: "Speed")
        speedMenu.autoenablesItems = false
        var value = PlaybackController.minRate
        while value <= PlaybackController.maxRate + 0.001 {
            let item = NSMenuItem(title: String(format: "%g×", value), action: #selector(setSpeed(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = abs(playback.rate - value) < 0.001 ? .on : .off
            speedMenu.addItem(item)
            value += PlaybackController.rateStep
        }
        speedItem.submenu = speedMenu
        menu.addItem(speedItem)

        let voiceItem = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        let voiceMenu = NSMenu(title: "Voice")
        voiceMenu.autoenablesItems = false
        for voice in Voice.allCases {
            let item = NSMenuItem(title: voice.displayName, action: #selector(setVoice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = voice.rawValue
            item.state = playback.voice == voice ? .on : .off
            voiceMenu.addItem(item)
        }
        voiceItem.submenu = voiceMenu
        menu.addItem(voiceItem)

        let advanceItem = add(to: menu, "Auto-Advance to Next Response", #selector(toggleAutoAdvance))
        advanceItem.state = coordinator.autoAdvance == .on ? .on : .off
        advanceItem.toolTip = "When a response finishes on its own, open the oldest waiting one."

        menu.addItem(.separator())
        add(to: menu, "Quit cue-tip", #selector(quit))
    }

    private func title(_ base: String, for action: HotkeyAction) -> String {
        switch hotkeyResults[action] {
        case .registered:
            return "\(base)  \(HotkeyManager.defaults[action]?.display ?? "")"
        case .unavailable, .none:
            return "\(base)  (unavailable)"
        }
    }

    @discardableResult
    private func add(to menu: NSMenu, _ title: String, _ selector: Selector, enabled: Bool = true, action: HotkeyAction? = nil) -> NSMenuItem {
        // No keyEquivalent: global hotkeys are shown in the title only.
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    @objc private func openWindow() { coordinator.openMainWindow() }
    @objc private func openSettings() { coordinator.openSettings() }
    @objc private func playPause() { coordinator.playPauseFromHotkey() }
    @objc private func skip() { coordinator.playback.skip() }
    @objc private func stop() { coordinator.playback.stop() }
    @objc private func readClipboard() { coordinator.readClipboard() }
    @objc private func readSelection() { coordinator.readSelection() }
    @objc private func toggleBar() { coordinator.bar.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleAutoAdvance() {
        switch coordinator.autoAdvance {
        case .on: coordinator.autoAdvance = .off
        case .off: coordinator.autoAdvance = .on
        }
    }

    @objc private func setVoice(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let voice = Voice(rawValue: raw) else { return }
        coordinator.playback.selectVoice(voice)
    }

    @objc private func setSpeed(_ sender: NSMenuItem) {
        if let value = sender.representedObject as? Float { coordinator.playback.rate = value }
    }
}
