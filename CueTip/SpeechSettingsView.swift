import SwiftUI

/// The Speech pane of Settings: the model first, then only what applies to the selected one.
struct SpeechSettingsView: View {
    let playback: PlaybackController
    @ObservedObject var keys: APIKeySettings

    @StateObject private var selection: SpeechSelection
    @ObservedObject private var kokoro = KokoroModelStore.shared
    @ObservedObject private var siri = SiriSpeech.shared

    init(playback: PlaybackController, keys: APIKeySettings) {
        self.playback = playback
        self.keys = keys
        _selection = StateObject(wrappedValue: SpeechSelection(playback))
    }

    private var model: SpeechModel { selection.voice.model }

    var body: some View {
        Form {
            ForEach(SpeechModel.Location.allCases, id: \.self) { location in
                Section(location.title) {
                    ForEach(SpeechModel.allCases.filter { $0.location == location }, id: \.self) { model in
                        SpeechModelRow(model: model, status: status(of: model),
                                       selection: model == self.model ? .selected : .unselected) {
                            playback.selectModel(model, .silent)
                        }
                    }
                }
            }
            Section {
                setupRow
                voicePicker.disabled(status(of: model) != .ready)
                if case .accepted(let prompt) = model.engine.customVoices {
                    CustomVoiceRow(current: selection.voice, listed: selection.voices, prompt: prompt) { id in
                        guard let voice = model.engine.customVoice(id: id) else { return .rejected }
                        playback.selectVoice(voice, .silent)
                        return .accepted
                    }
                    .id(model)  // A fresh field per model, so one model's ID doesn't carry over to the other.
                    .disabled(status(of: model) != .ready)
                }
                VoiceSampleRow(preview: playback.voicePreview, reading: selection.reading, play: playback.playVoiceSample)
                    .disabled(status(of: model) != .ready)
            } header: {
                Text("\(model.displayName) Settings")
            } footer: {
                Text(footer).settingsFooter()
            }
        }
        .formStyle(.grouped)
        .onAppear { siri.refresh() }
    }

    /// What the model needs before it can speak.
    @ViewBuilder private var setupRow: some View {
        if let key = model.apiKey {
            APIKeyRow(key: key, missingText: "Needed to use these voices.", keys: keys)
                .id(key)  // A new field per key, so that undo cannot bring one service's key into another's field.
        }
        switch model {
        case .kokoro: KokoroSettingsRow(store: kokoro)
        case .siri: SiriSettingsRow(siri: siri)
        case .inworld, .inworldFlash, .cartesia, .elevenLabs, .apple: EmptyView()
        }
    }

    private var footer: String {
        let privacy: String
        switch model.location {
        case .thisMac: privacy = "Speech is made on this Mac, so it works offline."
        case .cloud: privacy = "The text of each response is sent to \(model.apiKey?.provider ?? model.displayName) to be spoken."
        }
        guard model != .fallback else { return "\(privacy) It also takes over when another model can’t speak." }
        return "\(privacy) If \(model.displayName) can’t speak, the \(SpeechModel.fallback.displayName) takes over."
    }

    private func status(of model: SpeechModel) -> SpeechModelStatus {
        if let key = model.apiKey { return keys.source(of: key) == .missing ? .needsKey : .ready }
        switch model {
        case .kokoro: return SpeechModelStatus(kokoro.state)
        case .siri: return SpeechModelStatus(siri)
        case .inworld, .inworldFlash, .cartesia, .elevenLabs, .apple: return .ready
        }
    }

    /// A `Picker` cannot hold a submenu, so a model that needs one gets a menu of checkmarked items.
    @ViewBuilder private var voicePicker: some View {
        let others = selection.voices.filter { $0.placement == .submenu }
        // A typed voice isn't in the model's list, but the picker must have an item for the selection.
        let shown = selection.voices.contains(selection.voice) ? selection.voices : selection.voices + [selection.voice]
        if others.isEmpty {
            Picker("Voice", selection: Binding(get: { selection.voice }, set: { playback.selectVoice($0, .silent) })) {
                ForEach(shown, id: \.self) { voice in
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

/// A field for a voice ID the model's list doesn't have, such as a cloned voice. Pressing Return selects it.
private struct CustomVoiceRow: View {
    enum Outcome { case accepted, rejected }

    let prompt: String
    let submit: (String) -> Outcome
    @State private var text: String
    @State private var outcome = Outcome.accepted

    init(current: SpeechVoice, listed: [SpeechVoice], prompt: String, submit: @escaping (String) -> Outcome) {
        self.prompt = prompt
        self.submit = submit
        _text = State(initialValue: listed.contains(current) ? "" : current.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Custom voice", text: $text, prompt: Text(prompt))
                .autocorrectionDisabled()
                .onSubmit {
                    let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty else { return }
                    outcome = submit(id)
                }
                .onChange(of: text) { outcome = .accepted }
            switch outcome {
            case .accepted:
                Text("Any voice from your account, such as a cloned one. Press Return to use it.").settingsFooter()
            case .rejected:
                Text("Voice IDs use only letters, digits, “_” and “-”.").settingsFooter().foregroundStyle(.red)
            }
        }
    }
}

/// Whether a model can speak now, and if not, what is missing.
enum SpeechModelStatus: Equatable {
    case ready, checking, needsKey, needsDownload, downloading, unavailable

    init(_ state: KokoroModelState) {
        switch state {
        case .unsupported: self = .unavailable
        case .notDownloaded, .failed: self = .needsDownload
        case .downloading: self = .downloading
        case .ready: self = .ready
        }
    }

    /// Voices that are already here can be used while another one downloads or the list is read again.
    @MainActor
    init(_ siri: SiriSpeech) {
        let hasVoice = siri.voices.contains { !$0.id.isEmpty }
        switch (siri.availability, siri.download) {
        case (.unavailable, _): self = .unavailable
        case _ where hasVoice: self = .ready
        case (.checking, _): self = .checking
        case (.available, .downloading): self = .downloading
        case (.available, _): self = .needsDownload
        }
    }

    var title: String {
        switch self {
        case .ready: return "Ready"
        case .checking: return "Checking…"
        case .needsKey: return "Needs API Key"
        case .needsDownload: return "Needs Download"
        case .downloading: return "Downloading…"
        case .unavailable: return "Unavailable"
        }
    }

    var color: Color {
        switch self {
        case .ready: return .green
        case .needsKey, .needsDownload: return .orange
        case .checking, .downloading, .unavailable: return .secondary
        }
    }
}

private struct SpeechModelRow: View {
    enum Selection { case selected, unselected }

    let model: SpeechModel
    let status: SpeechModelStatus
    let selection: Selection
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                Image(systemName: selection == .selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selection == .selected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.displayName)
                    Text(model.summary).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(status.color).frame(width: 7, height: 7)
                    Text(status.title).font(.callout).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.displayName)
        .accessibilityValue(status.title)
        .accessibilityHint(model.summary)
        .accessibilityAddTraits(selection == .selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
    }
}

/// Plays a short sample of the selected voice.
private struct VoiceSampleRow: View {
    @ObservedObject var preview: VoicePreview
    let reading: SpeechSelection.Reading
    let play: () -> Void

    var body: some View {
        LabeledContent {
            switch preview.state {
            case .idle, .failed:
                Button(action: play) { Label("Play", systemImage: "play.fill") }
                    .disabled(reading == .active)
                    .accessibilityLabel("Play voice sample")
            case .loading, .playing:
                HStack(spacing: 8) {
                    if preview.state == .loading { ProgressView().controlSize(.small) }
                    Button(action: preview.stop) { Label("Stop", systemImage: "stop.fill") }
                        .accessibilityLabel("Stop voice sample")
                }
            }
        } label: {
            Text("Sample")
            if case .failed(let message) = preview.state {
                Text(message)
            } else if reading == .active {
                Text("Available when nothing is being read.")
            }
        }
    }
}

/// The selected voice and the voices of its model, kept current for SwiftUI.
@MainActor
private final class SpeechSelection: ObservableObject {
    /// Whether an item is being read aloud, which a sample would talk over.
    enum Reading { case active, inactive }

    @Published private(set) var reading: Reading
    @Published private(set) var voice: SpeechVoice
    @Published private(set) var voices: [SpeechVoice]
    private var token: ObservationToken?

    init(_ playback: PlaybackController) {
        reading = Self.reading(playback.status)
        voice = playback.voice
        voices = playback.voice.model.engine.voices
        token = playback.addObserver { [weak self] event in
            switch event {
            case .voiceChanged(let voice):
                self?.voice = voice
                self?.voices = voice.model.engine.voices
            case .statusChanged(let status):
                self?.reading = Self.reading(status)
            case .textChanged, .wordChanged, .rateChanged, .fallbackChanged, .previewFailed:
                break
            }
        }
    }

    private static func reading(_ status: PlaybackStatus) -> Reading {
        switch status {
        case .loading, .playing: return .active
        case .idle, .paused, .failed: return .inactive
        }
    }
}
