import AppKit
import SwiftUI

enum APIKey: String {
    case inworld = "INWORLD_API_KEY"
    case anthropic = "ANTHROPIC_API_KEY"

    var label: String {
        switch self {
        case .inworld: return "Inworld API key"
        case .anthropic: return "Anthropic API key"
        }
    }

    private var defaultsKey: String { "apiKeys.\(rawValue)" }

    var savedValue: String? { UserDefaults.standard.string(forKey: defaultsKey) }

    func save(_ value: String) {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else {
            UserDefaults.standard.set(key, forKey: defaultsKey)
        }
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private static let paneDefaultsKey = "settings.selectedPane"
    private static let contentWidth: CGFloat = 520
    private static let standardHeight: CGFloat = 244
    private static let playbackHeight: CGFloat = 330
    private static let bindingsHeight: CGFloat = 454
    private let panes = SettingsTabViewController()
    private let apiKeys = NSHostingController(rootView: AnyView(APIKeysSettingsView().id(UUID())))
    private let hotkeys: HotkeyManager
    private var paneHeights: [ObjectIdentifier: CGFloat] = [:]

    init(playback: PlaybackController, hotkeys: HotkeyManager, showGlassTuning: @escaping () -> Void) {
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
        addPane(apiKeys, title: "API Keys", icon: "key.horizontal")
        addPane(NSHostingController(rootView: PlaybackSettingsView(playback: playback, showGlassTuning: showGlassTuning)),
                title: "Playback", icon: "waveform", height: Self.playbackHeight)
        let keyBindings = NSHostingController(rootView: KeyBindingsSettingsView(hotkeys: hotkeys))
        addPane(keyBindings, title: "Key Bindings", icon: "keyboard", height: Self.bindingsHeight)
        window.recordKey = { [weak hotkeys] event in hotkeys?.record(event) ?? false }
        panes.onSelection = { [weak self] item in
            guard let self else { return }
            hotkeys.cancelRecording()
            updateWindow(for: item)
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
        if window?.isVisible == false {
            apiKeys.rootView = AnyView(APIKeysSettingsView().id(UUID()))
        }
        super.showWindow(sender)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        hotkeys.cancelRecording()
        UserDefaults.standard.set(panes.selectedTabViewItemIndex, forKey: Self.paneDefaultsKey)
    }

    func windowDidResignKey(_ notification: Notification) {
        hotkeys.cancelRecording()
    }

    private func updateWindow(for item: NSTabViewItem?) {
        guard let window else { return }
        window.title = item?.label ?? "cue-tip Settings"
        let height = item?.viewController.flatMap { paneHeights[ObjectIdentifier($0)] } ?? Self.standardHeight
        let size = NSSize(width: Self.contentWidth, height: height)
        let frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        let origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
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

private struct APIKeysSettingsView: View {
    @State private var inworldKey = APIKey.inworld.savedValue ?? ""
    @State private var anthropicKey = APIKey.anthropic.savedValue ?? ""
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    SecureField("Enter API key", text: $inworldKey)
                        .labelsHidden()
                        .frame(width: 240)
                        .accessibilityLabel(APIKey.inworld.label)
                } label: {
                    Text("Inworld")
                    Text("Text-to-speech")
                }
                LabeledContent {
                    SecureField("Enter API key", text: $anthropicKey)
                        .labelsHidden()
                        .frame(width: 240)
                        .accessibilityLabel(APIKey.anthropic.label)
                } label: {
                    Text("Anthropic")
                    Text("Speakable rewrites")
                }
            } footer: {
                Text("Saved keys apply to new requests. Clear a field and save to remove its key.")
            }

            HStack {
                Spacer()
                if saved {
                    Text("Saved").foregroundStyle(.secondary)
                }
                Button("Save API Keys") {
                    APIKey.inworld.save(inworldKey)
                    APIKey.anthropic.save(anthropicKey)
                    inworldKey = APIKey.inworld.savedValue ?? ""
                    anthropicKey = APIKey.anthropic.savedValue ?? ""
                    saved = true
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!hasChanges)
            }
        }
        .formStyle(.grouped)
        .textFieldStyle(.roundedBorder)
        .onChange(of: hasChanges) { _, changed in
            if changed { saved = false }
        }
    }

    private var hasChanges: Bool {
        inworldKey != (APIKey.inworld.savedValue ?? "") || anthropicKey != (APIKey.anthropic.savedValue ?? "")
    }
}

private struct PlaybackSettingsView: View {
    let playback: PlaybackController
    let showGlassTuning: () -> Void

    @AppStorage(Voice.defaultsKey) private var voice = Voice.fallback
    @AppStorage(PlaybackController.rateDefaultsKey) private var rate = 1.0
    @AppStorage(AutoAdvance.defaultsKey) private var autoAdvance = AutoAdvance.defaultValue
    @AppStorage(CardLinger.defaultsKey) private var linger = CardLinger.defaultValue

    var body: some View {
        Form {
            Section {
                Picker("Voice", selection: Binding(get: { voice }, set: { playback.selectVoice($0, .silent) })) {
                    ForEach(Voice.allCases, id: \.self) { voice in
                        Text(voice.displayName).tag(voice)
                    }
                }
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
                Picker(selection: $linger) {
                    ForEach(CardLinger.allCases, id: \.self) { linger in
                        Text(linger.displayName).tag(linger)
                    }
                } label: {
                    Text("Keep Response Cards On Screen")
                    Text("Dismissed responses stay in the queue.")
                }
            }
            Section {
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
