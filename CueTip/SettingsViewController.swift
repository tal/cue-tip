import AppKit
import SwiftUI

/// Speech, Playback, Notifications, Key Bindings and Updates, as tabs the history window shows when its Settings button is on.
@MainActor
final class SettingsViewController: NSTabViewController {
    private static let paneDefaultsKey = "settings.selectedPane"
    private let keys = APIKeySettings()
    private let hotkeys: HotkeyManager
    private var keysObserver: NSObjectProtocol?

    init(playback: PlaybackController, hotkeys: HotkeyManager, glass: GlassSettingsStore, updates: UpdateController?,
         config: ConfigStore, showGlassTuning: @escaping () -> Void) {
        self.hotkeys = hotkeys
        super.init(nibName: nil, bundle: nil)
        tabStyle = .segmentedControlOnTop
        canPropagateSelectedChildViewControllerTitle = false
        addPane(NSHostingController(rootView: SpeechSettingsView(playback: playback, keys: keys)), title: "Speech", icon: "waveform")
        addPane(NSHostingController(rootView: ConfigReloading(config: config) { [keys] in
            PlaybackSettingsView(playback: playback, keys: keys, glass: glass, config: config, showGlassTuning: showGlassTuning)
        }), title: "Playback", icon: "play.circle")
        addPane(NSHostingController(rootView: ConfigReloading(config: config) { NotificationSettingsView(glass: glass) }), title: "Notifications", icon: "drop")
        addPane(NSHostingController(rootView: KeyBindingsSettingsView(hotkeys: hotkeys)), title: "Key Bindings", icon: "keyboard")
        if let updates {
            addPane(NSHostingController(rootView: UpdateSettingsView(updates: updates)), title: "Updates", icon: "arrow.down.circle")
        }
        keysObserver = NotificationCenter.default.addObserver(forName: .configRead, object: nil, queue: .main) { [weak keys] _ in
            MainActor.assumeIsolated { keys?.reload() }
        }
        let lastPane = UserDefaults.standard.integer(forKey: Self.paneDefaultsKey)
        if tabViewItems.indices.contains(lastPane) { selectedTabViewItemIndex = lastPane }
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillAppear() {
        super.viewWillAppear()
        pageWillShow()
    }

    /// Called by the history window each time it switches to Settings: its view is hidden and shown, not removed,
    /// so `viewWillAppear` alone misses those switches.
    func pageWillShow() {
        keys.reload()
        clearFocus()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        hotkeys.cancelRecording()
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        hotkeys.cancelRecording()
        UserDefaults.standard.set(selectedTabViewItemIndex, forKey: Self.paneDefaultsKey)
        clearFocus()
    }

    /// macOS focuses the first control when a pane appears. In the list of models, that ring would look like a selection.
    private func clearFocus() {
        DispatchQueue.main.async { [weak self] in self?.view.window?.makeFirstResponder(nil) }
    }

    private func addPane(_ controller: NSViewController, title: String, icon: String) {
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        addTabViewItem(item)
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

/// A window that lets the hotkey recorder see key presses before any control does.
final class KeyRecordingWindow: NSWindow {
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
    let config: ConfigStore
    let showGlassTuning: () -> Void

    @AppStorage(PlaybackController.rateDefaultsKey) private var rate = 1.0
    @AppStorage(AutoAdvance.defaultsKey) private var autoAdvance = AutoAdvance.defaultValue
    @AppStorage(PaneCollapse.defaultsKey) private var collapse = PaneCollapse.defaultValue
    @AppStorage(MediaKeyControl.defaultsKey) private var mediaKeys = MediaKeyControl.defaultValue
    @AppStorage(PauseOtherMedia.defaultsKey) private var pauseOther = PauseOtherMedia.defaultValue
    @AppStorage(ResumeOtherMediaDelay.defaultsKey) private var resumeDelay = ResumeOtherMediaDelay.defaultValue

    private enum AdapterAvailability { case bundled, missing }
    private let adapter: AdapterAvailability = MediaRemoteAdapter.bundled == nil ? .missing : .bundled

    var body: some View {
        Form {
            Section {
                Picker("Speed", selection: Binding(get: { rate }, set: { playback.rate = Float($0) })) {
                    ForEach(Array(stride(from: PlaybackController.minRate,
                                         through: PlaybackController.maxRate,
                                         by: PlaybackController.rateStep)), id: \.self) { rate in
                        Text(CommandOutput.speed(Double(rate))).tag(Double(rate))
                    }
                }
                Toggle(isOn: Binding(get: { autoAdvance == .on }, set: { playback.autoAdvance = $0 ? .on : .off })) {
                    Text("Auto-Advance to Next Response")
                    Text("Open the next waiting response when playback finishes.")
                }
            }
            Section {
                Toggle(isOn: Binding(get: { mediaKeys == .on }, set: { mediaKeys = $0 ? .on : .off })) {
                    Text("Control with Media Keys")
                    Text("The play/pause key pauses and resumes cue-tip while it reads.")
                }
                Toggle(isOn: Binding(get: { pauseOther == .on && adapter == .bundled },
                                     set: { pauseOther = $0 ? .on : .off })) {
                    Text("Pause Other Audio")
                    Text("Music or video playing in another app pauses while cue-tip reads.")
                }
                .disabled(adapter == .missing)
                Picker(selection: $resumeDelay) {
                    ForEach(ResumeOtherMediaDelay.allCases, id: \.self) { delay in
                        Text(delay.displayName).tag(delay)
                    }
                } label: {
                    Text("Resume Other Audio")
                    Text("Only audio that cue-tip paused, and only if it is still paused.")
                }
                .disabled(pauseOther == .off || adapter == .missing)
            } header: {
                Text("Media Keys and Other Audio")
            } footer: {
                if adapter == .missing {
                    Text("Other audio can't be paused: this build is missing its media adapter.")
                        .settingsFooter()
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
            ConfigFileSection(config: config)
        }
        .formStyle(.grouped)
    }
}

/// The response cards: how long they stay and which colour each kind of notification's raindrop is.
private struct NotificationSettingsView: View {
    @ObservedObject var glass: GlassSettingsStore
    @AppStorage(CardLinger.defaultsKey) private var linger = CardLinger.defaultValue

    var body: some View {
        Form {
            Section {
                Picker(selection: $linger) {
                    ForEach(CardLinger.allCases, id: \.self) { linger in
                        Text(linger.displayName).tag(linger)
                    }
                } label: {
                    Text("Keep Response Cards On Screen")
                    Text("Dismissed responses stay in History.")
                }
            }
            Section {
                ForEach(CardKind.allCases, id: \.self) { kind in
                    ColorChoiceRow(title: kind.title, symbol: "drop.fill", subtitle: kind.origin, current: glass.settings.dropColors[kind]) {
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
