import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private static let paneDefaultsKey = "settings.selectedPane"
    private static let contentWidth: CGFloat = 520
    private static let standardHeight: CGFloat = 244
    private static let speechHeight: CGFloat = 770
    private static let playbackHeight: CGFloat = 540
    private static let bindingsHeight: CGFloat = 454
    private static let notificationsHeight: CGFloat = 470
    private let panes = SettingsTabViewController()
    private let keys = APIKeySettings()
    private let hotkeys: HotkeyManager
    private var paneHeights: [ObjectIdentifier: CGFloat] = [:]

    init(playback: PlaybackController, hotkeys: HotkeyManager, glass: GlassSettingsStore, showGlassTuning: @escaping () -> Void) {
        self.hotkeys = hotkeys
        let contentSize = NSSize(width: Self.contentWidth, height: Self.standardHeight)
        let window = SettingsWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        window.titleVisibility = .visible
        super.init(window: window)

        panes.tabStyle = .toolbar
        panes.canPropagateSelectedChildViewControllerTitle = false
        addPane(NSHostingController(rootView: SpeechSettingsView(playback: playback, keys: keys)),
                title: "Speech", icon: "waveform", height: Self.speechHeight)
        addPane(NSHostingController(rootView: PlaybackSettingsView(playback: playback, keys: keys, glass: glass, showGlassTuning: showGlassTuning)),
                title: "Playback", icon: "play.circle", height: Self.playbackHeight)
        addPane(NSHostingController(rootView: NotificationSettingsView(glass: glass)),
                title: "Notifications", icon: "drop", height: Self.notificationsHeight)
        let keyBindings = NSHostingController(rootView: KeyBindingsSettingsView(hotkeys: hotkeys))
        addPane(keyBindings, title: "Key Bindings", icon: "keyboard", height: Self.bindingsHeight)
        window.recordKey = { [weak hotkeys] event in hotkeys?.record(event) ?? false }
        panes.onSelection = { [weak self] item in
            guard let self else { return }
            hotkeys.cancelRecording()
            updateWindow(for: item)
            clearFocus()
        }

        let toolbar = NSToolbar(identifier: "CueTip.Settings")
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconAndLabel
        if #available(macOS 15.0, *) { toolbar.allowsDisplayModeCustomization = false }
        window.toolbar = toolbar
        window.contentViewController = panes
        window.delegate = self

        let lastPane = UserDefaults.standard.integer(forKey: Self.paneDefaultsKey)
        if panes.tabViewItems.indices.contains(lastPane) {
            panes.selectedTabViewItemIndex = lastPane
        }
        updateWindow(for: panes.tabView.selectedTabViewItem)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible == false { keys.reload() }
        super.showWindow(sender)
        window?.bringToFront()
        clearFocus()
    }

    func windowWillClose(_ notification: Notification) {
        hotkeys.cancelRecording()
        UserDefaults.standard.set(panes.selectedTabViewItemIndex, forKey: Self.paneDefaultsKey)
    }

    func windowDidResignKey(_ notification: Notification) {
        hotkeys.cancelRecording()
    }

    /// macOS focuses the first control when a pane appears. In the list of models, that ring would look like a selection.
    private func clearFocus() {
        DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(nil) }
    }

    private func updateWindow(for item: NSTabViewItem?) {
        guard let window else { return }
        window.title = item?.label ?? "cue-tip Settings"
        let height = item?.viewController.flatMap { paneHeights[ObjectIdentifier($0)] } ?? Self.standardHeight
        let size = NSSize(width: Self.contentWidth, height: height)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        var bottom = window.frame.maxY - frame.height
        if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
            // A pane taller than the screen scrolls. Move the window up rather than let its end fall off the bottom.
            frame.size.height = min(frame.height, screen.height)
            bottom = min(max(window.frame.maxY - frame.height, screen.minY), screen.maxY - frame.height)
        }
        let origin = NSPoint(x: window.frame.minX, y: bottom)
        window.setFrame(NSRect(origin: origin, size: frame.size), display: window.isVisible)
    }

    private func addPane(_ controller: NSViewController, title: String, icon: String, height: CGFloat? = nil) {
        paneHeights[ObjectIdentifier(controller)] = height ?? Self.standardHeight
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        panes.addTabViewItem(item)
    }
}

extension NSWindow {
    /// Shows the window in front of other apps. `NSApp.activate()` is only a request, which macOS can turn down for an
    /// app without a Dock icon; the window then opens behind the active app.
    func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }
}

private final class SettingsTabViewController: NSTabViewController {
    var onSelection: ((NSTabViewItem?) -> Void)?

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        onSelection?(tabViewItem)
    }
}

private final class SettingsWindow: NSWindow {
    var recordKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, recordKey?(event) == true { return }
        super.sendEvent(event)
    }
}

private struct KeyBindingsSettingsView: View {
    @ObservedObject var hotkeys: HotkeyManager

    var body: some View {
        Form {
            Section {
                ForEach(HotkeyAction.allCases, id: \.self) { action in
                    LabeledContent(action.title) {
                        let binding = hotkeys.binding(for: action)
                        let isRecording = hotkeys.recording == action
                        HStack(spacing: 8) {
                            if binding != nil && !hotkeys.isRegistered(action) {
                                Image(systemName: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                                    .help("Shortcut unavailable")
                                    .accessibilityLabel("Shortcut unavailable")
                            }
                            Button {
                                if isRecording {
                                    hotkeys.cancelRecording()
                                } else {
                                    hotkeys.beginRecording(action)
                                }
                            } label: {
                                Text(isRecording ? "Press keys…" : binding?.display ?? "Record Shortcut")
                                    .frame(width: 114)
                            }
                            .accessibilityLabel("Shortcut for \(action.title)")
                            .accessibilityValue(isRecording ? "Recording" : binding?.display ?? "None")

                            Button("Clear") { hotkeys.clear(action) }
                                .disabled(binding == nil)
                                .accessibilityLabel("Clear shortcut for \(action.title)")
                        }
                    }
                }
            } footer: {
                Text(hotkeys.message ?? (hotkeys.recording == nil
                     ? "Shortcuts work even when cue-tip is in the background."
                     : "Press Escape to cancel recording."))
                    .foregroundStyle(hotkeys.message == nil ? Color.secondary : Color.orange)
            }

            HStack {
                Spacer()
                Button("Restore Defaults") { hotkeys.restoreDefaults() }
                    .disabled(!hotkeys.hasOverrides)
            }
        }
        .formStyle(.grouped)
    }
}

extension Text {
    /// The style of the text under a section.
    func settingsFooter() -> some View {
        font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PlaybackSettingsView: View {
    let playback: PlaybackController
    @ObservedObject var keys: APIKeySettings
    let glass: GlassSettingsStore
    let showGlassTuning: () -> Void

    @AppStorage(PlaybackController.rateDefaultsKey) private var rate = 1.0
    @AppStorage(AutoAdvance.defaultsKey) private var autoAdvance = AutoAdvance.defaultValue
    @AppStorage(CardLinger.defaultsKey) private var linger = CardLinger.defaultValue
    @AppStorage(PaneCollapse.defaultsKey) private var collapse = PaneCollapse.defaultValue

    var body: some View {
        Form {
            Section {
                Picker("Speed", selection: Binding(get: { rate }, set: { playback.rate = Float($0) })) {
                    ForEach(Array(stride(from: PlaybackController.minRate,
                                         through: PlaybackController.maxRate,
                                         by: PlaybackController.rateStep)), id: \.self) { rate in
                        Text(String(format: "%g×", rate)).tag(Double(rate))
                    }
                }
                Toggle(isOn: Binding(get: { autoAdvance == .on }, set: { playback.autoAdvance = $0 ? .on : .off })) {
                    Text("Auto-Advance to Next Response")
                    Text("Open the next waiting response when playback finishes.")
                }
            }
            Section {
                APIKeyRow(key: .anthropic, missingText: "Needed for rewrites.", keys: keys)
            } header: {
                Text("Speakable Rewrites")
            } footer: {
                Text("Claude rewrites responses to sound natural aloud. Without a key, the original is read with its formatting removed.")
                    .settingsFooter()
            }
            Section {
                Picker(selection: $linger) {
                    ForEach(CardLinger.allCases, id: \.self) { linger in
                        Text(linger.displayName).tag(linger)
                    }
                } label: {
                    Text("Keep Response Cards On Screen")
                    Text("Dismissed responses stay in the queue.")
                }
                Picker(selection: $collapse) {
                    ForEach(PaneCollapse.allCases, id: \.self) { collapse in
                        Text(collapse.displayName).tag(collapse)
                    }
                } label: {
                    Text("Collapse Reading Pane")
                    Text("Folds the pane to its top bar after it finishes reading. Double-click the top bar to fold or open it.")
                }
            }
            Section {
                HighlightColorRow(store: glass)
                LabeledContent {
                    Button("Glass Tuning…", action: showGlassTuning)
                } label: {
                    Text("Glass Appearance")
                    Text("Adjust the rain, glass and response cards.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The response cards: which colour each kind of notification's raindrop is.
private struct NotificationSettingsView: View {
    @ObservedObject var glass: GlassSettingsStore

    var body: some View {
        Form {
            Section {
                ForEach(CardKind.allCases, id: \.self) { kind in
                    ColorChoiceRow(title: kind.title, subtitle: kind.origin, current: glass.settings.dropColors[kind]) {
                        glass.update(dropColor: $0, for: kind)
                    }
                }
            } header: {
                Text("Raindrop Colors")
            } footer: {
                HStack {
                    Text("The drop on a response card shows what sent it. A paused card's drop is grey.")
                        .settingsFooter()
                    Spacer()
                    Button("Restore Defaults") {
                        for kind in CardKind.allCases { glass.update(dropColor: kind.defaultColor, for: kind) }
                    }
                    .disabled(CardKind.allCases.allSatisfy { glass.settings.dropColors[$0] == $0.defaultColor })
                }
            }
        }
        .formStyle(.grouped)
    }
}
