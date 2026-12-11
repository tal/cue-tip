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
    private let panes = SettingsTabViewController()
    private let apiKeys = NSHostingController(rootView: AnyView(APIKeysSettingsView().id(UUID())))

    init(playback: PlaybackController) {
        let contentSize = NSSize(width: 520, height: 244)
        let window = NSWindow(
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
        addPane(NSHostingController(rootView: PlaybackSettingsView(playback: playback)),
                title: "Playback", icon: "waveform")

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
        window.title = panes.tabView.selectedTabViewItem?.label ?? "cue-tip Settings"
        window.setContentSize(contentSize)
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
        UserDefaults.standard.set(panes.selectedTabViewItemIndex, forKey: Self.paneDefaultsKey)
    }

    private func addPane(_ controller: NSViewController, title: String, icon: String) {
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        panes.addTabViewItem(item)
    }
}

private final class SettingsTabViewController: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let tabViewItem { view.window?.title = tabViewItem.label }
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

    @AppStorage(Voice.defaultsKey) private var voice = Voice.fallback
    @AppStorage(PlaybackController.rateDefaultsKey) private var rate = 1.0
    @AppStorage(AutoAdvance.defaultsKey) private var autoAdvance = AutoAdvance.defaultValue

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
        }
        .formStyle(.grouped)
    }
}
