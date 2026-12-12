import AppKit
import SwiftUI

enum APIKey: String, CaseIterable {
    case inworld = "INWORLD_API_KEY"
    case cartesia = "CARTESIA_API_KEY"
    case elevenLabs = "ELEVENLABS_API_KEY"
    case anthropic = "ANTHROPIC_API_KEY"

    var provider: String {
        switch self {
        case .inworld: return "Inworld"
        case .cartesia: return "Cartesia"
        case .elevenLabs: return "ElevenLabs"
        case .anthropic: return "Anthropic"
        }
    }

    var purpose: String {
        switch self {
        case .inworld, .cartesia, .elevenLabs: return "Text-to-speech"
        case .anthropic: return "Speakable rewrites"
        }
    }

    var label: String { "\(provider) API key" }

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
    private static let apiKeysHeight: CGFloat = 350
    private static let playbackHeight: CGFloat = 536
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
        addPane(apiKeys, title: "API Keys", icon: "key.horizontal", height: Self.apiKeysHeight)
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
        window?.bringToFront()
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

private struct APIKeysSettingsView: View {
    private enum SaveState { case idle, saved }

    @State private var keys = Self.savedKeys()
    @State private var saveState: SaveState = .idle

    var body: some View {
        Form {
            Section {
                ForEach(APIKey.allCases, id: \.self) { key in
                    LabeledContent {
                        SecureField("Enter API key", text: Binding(get: { keys[key] ?? "" }, set: { keys[key] = $0 }))
                            .labelsHidden()
                            .frame(width: 240)
                            .accessibilityLabel(key.label)
                    } label: {
                        Text(key.provider)
                        Text(key.purpose)
                    }
                }
            } footer: {
                Text("Saved keys apply to new requests. Clear a field and save to remove its key.")
            }

            HStack {
                Spacer()
                if saveState == .saved {
                    Text("Saved").foregroundStyle(.secondary)
                }
                Button("Save API Keys") {
                    for key in APIKey.allCases { key.save(keys[key] ?? "") }
                    keys = Self.savedKeys()
                    saveState = .saved
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!hasChanges)
            }
        }
        .formStyle(.grouped)
        .textFieldStyle(.roundedBorder)
        .onChange(of: hasChanges) { _, changed in
            if changed { saveState = .idle }
        }
    }

    private var hasChanges: Bool { keys != Self.savedKeys() }

    private static func savedKeys() -> [APIKey: String] {
        Dictionary(uniqueKeysWithValues: APIKey.allCases.map { ($0, $0.savedValue ?? "") })
    }
}

/// The selected voice and the voices of its model, kept current for SwiftUI.
@MainActor
private final class SpeechSelection: ObservableObject {
    @Published private(set) var voice: SpeechVoice
    @Published private(set) var voices: [SpeechVoice]
    private var token: ObservationToken?

    init(_ playback: PlaybackController) {
        voice = playback.voice
        voices = playback.voice.model.engine.voices
        token = playback.addObserver { [weak self] event in
            guard case .voiceChanged(let voice) = event else { return }
            self?.voice = voice
            self?.voices = voice.model.engine.voices
        }
    }
}

private struct PlaybackSettingsView: View {
    let playback: PlaybackController
    let showGlassTuning: () -> Void

    @StateObject private var selection: SpeechSelection
    @AppStorage(PlaybackController.rateDefaultsKey) private var rate = 1.0
    @AppStorage(AutoAdvance.defaultsKey) private var autoAdvance = AutoAdvance.defaultValue
    @AppStorage(CardLinger.defaultsKey) private var linger = CardLinger.defaultValue

    init(playback: PlaybackController, showGlassTuning: @escaping () -> Void) {
        self.playback = playback
        self.showGlassTuning = showGlassTuning
        _selection = StateObject(wrappedValue: SpeechSelection(playback))
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { selection.voice.model }, set: { playback.selectModel($0, .silent) })) {
                    ForEach(SpeechModel.allCases, id: \.self) { model in
                        Text(model.menuTitle).tag(model)
                    }
                } label: {
                    Text("Speech Model")
                    Text(selection.voice.model.summary)
                    if selection.voice.model != .fallback {
                        Text("The \(SpeechModel.fallback.displayName) takes over if this one can’t speak.")
                    }
                }
                voicePicker
                KokoroSettingsRow(store: .shared)
                SiriSettingsRow(siri: .shared)
            }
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

    /// A `Picker` cannot hold a submenu, so a model that needs one gets a menu of checkmarked items.
    @ViewBuilder private var voicePicker: some View {
        let others = selection.voices.filter { $0.placement == .submenu }
        if others.isEmpty {
            Picker("Voice", selection: Binding(get: { selection.voice }, set: { playback.selectVoice($0, .silent) })) {
                ForEach(selection.voices, id: \.self) { voice in
                    Text(voice.displayName).tag(voice)
                }
            }
        } else {
            LabeledContent("Voice") {
                Menu(selection.voice.displayName) {
                    ForEach(selection.voices.filter { $0.placement == .top }, id: \.self, content: voiceItem)
                    Divider()
                    Menu("Other Voices") { ForEach(others, id: \.self, content: voiceItem) }
                }
                .fixedSize()
            }
        }
    }

    private func voiceItem(_ voice: SpeechVoice) -> some View {
        Toggle(voice.displayName, isOn: Binding(get: { selection.voice == voice },
                                                set: { _ in playback.selectVoice(voice, .silent) }))
    }
}
