import SwiftUI

/// The Speech pane of Settings: the model first, then only what applies to the selected one.
struct SpeechSettingsView: View {
    let playback: PlaybackController
    @ObservedObject var keys: APIKeySettings

    @StateObject private var selection: SpeechSelection
    @ObservedObject private var kokoro = KokoroModelStore.shared
    @ObservedObject private var siri = SiriSpeech.shared
    /// The model whose picker is on Custom before an ID has been typed. A typed voice shows Custom by itself.
    @State private var customPending: SpeechModel?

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
                voiceTable
                if case .accepted(let prompt) = model.engine.customVoices, voiceChoice == .custom {
                    CustomVoiceRow(current: selection.voice, listed: selection.voices, prompt: prompt,
                                   hint: customVoiceHint.field) { id in
                        guard let voice = model.engine.customVoice(id: id) else { return .rejected }
                        playback.selectVoice(voice, .silent)
                        return .accepted
                    }
                    .id(model)  // A fresh field per model, so one model's ID doesn't carry over to the other.
                    .disabled(status(of: model) != .ready)
                }
                VoiceSampleStatus(preview: playback.voicePreview, reading: selection.reading)
            } header: {
                Text("\(model.displayName) Settings")
            } footer: {
                Text(footer).settingsFooter()
            }
        }
        .formStyle(.grouped)
        .onAppear { siri.refresh() }
        // Picking a listed voice anywhere, such as on the floating bar, takes the picker off Custom.
        .onChange(of: selection.voice) { customPending = nil }
    }

    /// What the Settings voice picker shows: a listed voice, or Custom for a typed ID or one about to be typed.
    private enum VoiceChoice: Hashable { case listed(SpeechVoice), custom }

    private var takesCustomVoices: Bool {
        if case .accepted = model.engine.customVoices { return true }
        return false
    }

    private var voiceChoice: VoiceChoice {
        guard takesCustomVoices else { return .listed(selection.voice) }
        if customPending == model || !selection.voices.contains(selection.voice) { return .custom }
        return .listed(selection.voice)
    }

    private func choose(_ choice: VoiceChoice) {
        switch choice {
        case .listed(let voice):
            customPending = nil
            playback.selectVoice(voice, .silent)
        case .custom:
            customPending = model
        }
    }

    /// Where a typed voice ID can come from, for the Custom row and the field below the table.
    private var customVoiceHint: (row: String, field: String) {
        switch model {
        case .gemini, .geminiFlashLite:
            return ("A voice ID from Google’s voice library.", "Any voice from Google’s voice library.")
        case .inworld, .inworldFlash, .cartesia, .elevenLabs, .kokoro, .siri, .apple:
            return ("A voice ID from your account, such as a cloned voice.",
                    "Any voice from your account, such as a cloned one.")
        }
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
        case .gemini, .geminiFlashLite:
            Text("With a free Gemini key, Google can use the text to improve its products, and people may review it. "
                 + "Free keys also have low daily limits.")
                .settingsFooter()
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
        case .inworld, .inworldFlash, .cartesia, .elevenLabs, .gemini, .geminiFlashLite, .apple: return .ready
        }
    }

    // MARK: Voice table

    /// Every voice of the model, with the ones that can't be used yet greyed out. Clicking a row selects its voice.
    private var voiceTable: some View {
        let rows = voiceRows
        return Table(rows, selection: Binding(get: { selectedRow }, set: { select($0, in: rows) })) {
            TableColumn("Name") { row in
                Text(row.name).foregroundStyle(row.usability == .usable ? .primary : .secondary).help(row.help)
            }
            .width(min: 100)  // Takes whatever the fixed columns leave.
            TableColumn("Variant") { row in
                Text(row.variant).foregroundStyle(.secondary).help(row.help)
            }
            .width(108)
            TableColumn("Gender") { row in
                Text(row.gender?.title ?? "").foregroundStyle(.secondary).help(row.help)
            }
            .width(64)
            TableColumn("") { row in
                HStack {
                    Spacer(minLength: 0)
                    if let download = row.download {
                        VoiceDownloadCell(download: download, name: row.name)
                    } else {
                        VoicePlayButton(preview: playback.voicePreview, row: row, reading: selection.reading) { voice in
                            playback.playVoiceSample(voice)
                        }
                    }
                }
            }
            .width(110)  // Room for a spinner, a speed such as "12.4 MB/s" and a cancel button.
        }
        // A table's rows are 24 points and its header 28. Long lists scroll.
        .frame(height: CGFloat(min(rows.count, 10)) * 24 + 30)
        .accessibilityLabel("Voices")
    }

    private var voiceRows: [VoiceRow] {
        let usability = VoiceRow.Usability(status(of: model), model: model)
        // Kokoro is one download for all of its voices, so every row shows the same one.
        let modelDownload = model == .kokoro ? kokoroDownload : nil
        // Siri stands in a placeholder before any voice is known; it isn't a voice to list.
        var rows = selection.voices.filter { !($0.model == .siri && $0.id.isEmpty) }.map { voice in
            VoiceRow(id: .voice(voice.id), name: voice.name, variant: voice.variant, gender: voice.gender, voice: voice,
                     usability: usability, detail: voice.displayName, download: modelDownload)
        }
        if model == .siri {
            // The voices Apple offers in the user's language, and any other that is downloading or failed to. The rest
            // are in the Other Languages menu.
            let own = Locale.preferredLanguages.first?.prefix(2) ?? "en"
            rows += siri.offers.filter { $0.id.hasPrefix(own) || siri.downloads[$0.id] != nil }.map { offer in
                VoiceRow(id: .offer(offer.id), name: "\(offer.name) (Natural)", variant: offer.variant, gender: offer.gender,
                         voice: nil,
                         usability: .notDownloaded, detail: "\(offer.name), \(offer.language), \(offer.sizeText)",
                         download: siriDownload(offer))
            }
        }
        if takesCustomVoices {
            let typed = selection.voices.contains(selection.voice) ? nil : selection.voice
            rows.append(VoiceRow(id: .custom, name: "Custom", variant: typed?.id ?? "", gender: nil, voice: typed,
                                 usability: usability, detail: customVoiceHint.row))
        }
        return rows
    }

    private var kokoroDownload: VoiceRow.Download? {
        switch kokoro.state {
        case .notDownloaded: return .available(size: KokoroModelStore.downloadSize, start: kokoro.download)
        case .downloading(let progress): return .downloading(progress, cancel: kokoro.cancelDownload)
        case .failed(let reason): return .failed(reason, retry: kokoro.download)
        case .ready, .unsupported: return nil
        }
    }

    private func siriDownload(_ offer: SiriSpeech.Offer) -> VoiceRow.Download {
        switch siri.downloads[offer.id] {
        case nil: return .available(size: offer.sizeText) { siri.download(offer) }
        case .downloading(let progress): return .downloading(progress) { siri.cancelDownload(offer.id) }
        case .failed(let reason): return .failed(reason) { siri.download(offer) }
        }
    }

    private var selectedRow: VoiceRow.ID? {
        voiceChoice == .custom ? .custom : .voice(selection.voice.id)
    }

    /// Rows that can't be used don't take the selection.
    private func select(_ id: VoiceRow.ID?, in rows: [VoiceRow]) {
        guard let id, let row = rows.first(where: { $0.id == id }), row.usability == .usable else { return }
        switch row.id {
        case .custom: choose(.custom)
        case .voice: if let voice = row.voice { choose(.listed(voice)) }
        case .offer: break
        }
    }
}

/// One row of the Settings voice table.
private struct VoiceRow: Identifiable {
    enum ID: Hashable { case voice(String), offer(String), custom }

    /// Whether the voice can be selected and sampled, and if not, why.
    enum Usability: Equatable {
        case usable, needsKey, needsModel, notDownloaded, waiting

        init(_ status: SpeechModelStatus, model: SpeechModel) {
            switch status {
            case .ready: self = .usable
            case .needsKey: self = .needsKey
            case .needsDownload: self = model == .siri ? .notDownloaded : .needsModel
            case .checking, .downloading, .unavailable: self = .waiting
            }
        }

        var reason: String? {
            switch self {
            case .usable: return nil
            case .needsKey: return "Add the API key above to use this voice."
            case .needsModel: return "Download Kokoro to use this voice. One download brings every Kokoro voice."
            case .notDownloaded: return "Not on this Mac yet. Download it to use it."
            case .waiting: return "Not available yet."
            }
        }
    }

    let id: ID
    let name: String
    let variant: String
    let gender: VoiceGender?
    /// The voice to select and sample. Nil for a voice that isn't here, and for Custom before an ID is typed.
    let voice: SpeechVoice?
    let usability: Usability
    /// The voice's full description, for its tooltip.
    let detail: String
    /// Set when the voice can be, or is being, downloaded. The row then shows the download instead of a play button.
    var download: Download? = nil

    enum Download {
        case available(size: String, start: () -> Void)
        /// The progress is nil while it can't be told.
        case downloading(TransferProgress?, cancel: () -> Void)
        case failed(String, retry: () -> Void)
    }

    var help: String { usability.reason.map { "\(detail)\n\($0)" } ?? detail }
}

/// A voice's download: a button to start it, then a spinner with the speed and a button to cancel it.
private struct VoiceDownloadCell: View {
    let download: VoiceRow.Download
    let name: String

    var body: some View {
        switch download {
        case .available(let size, let start):
            Button(action: start) { Image(systemName: "arrow.down.circle") }
                .buttonStyle(.borderless)
                .help("Download, \(size)")
                .accessibilityLabel("Download \(name), \(size)")
        case .downloading(let progress, let cancel):
            HStack(spacing: 6) {
                if let progress, progress.received > 0 {
                    ProgressView(value: progress.fraction).progressViewStyle(.circular).controlSize(.small)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(progress?.speedText ?? "Downloading…")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button(action: cancel) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Cancel download")
                    .accessibilityLabel("Cancel download of \(name)")
            }
            .help(progress?.text ?? "Downloading. macOS doesn’t say how far it is.")
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Downloading \(name)")
            .accessibilityValue(progress?.text ?? "")
        case .failed(let reason, let retry):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(reason)
                Button(action: retry) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Try again. \(reason)")
                    .accessibilityLabel("Try downloading \(name) again")
            }
        }
    }
}

/// Plays a sample of a row's voice, or stops the one playing.
private struct VoicePlayButton: View {
    @ObservedObject var preview: VoicePreview
    let row: VoiceRow
    let reading: SpeechSelection.Reading
    let play: (SpeechVoice) -> Void

    private var isThisOne: Bool { row.voice != nil && preview.voice == row.voice }

    var body: some View {
        if isThisOne, preview.state == .loading || preview.state == .playing {
            Button(action: preview.stop) {
                if preview.state == .loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "stop.fill")
                }
            }
            .buttonStyle(.borderless)
            .help("Stop")
            .accessibilityLabel("Stop sample of \(row.name)")
        } else {
            Button {
                if let voice = row.voice { play(voice) }
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.borderless)
            .disabled(row.usability != .usable || row.voice == nil || reading == .active)
            .help(playHelp)
            .accessibilityLabel("Play sample of \(row.name)")
        }
    }

    private var playHelp: String {
        if let reason = row.usability.reason { return reason }
        if row.voice == nil { return "Type a voice ID below first." }
        if reading == .active { return "Available when nothing is being read." }
        return "Play a sample"
    }
}

/// A field for a voice ID the model's list doesn't have, such as a cloned voice. Pressing Return selects it.
private struct CustomVoiceRow: View {
    enum Outcome { case accepted, rejected }

    let prompt: String
    let hint: String
    let submit: (String) -> Outcome
    @State private var text: String
    @State private var outcome = Outcome.accepted
    @FocusState private var focused: Bool

    init(current: SpeechVoice, listed: [SpeechVoice], prompt: String, hint: String,
         submit: @escaping (String) -> Outcome) {
        self.prompt = prompt
        self.hint = hint
        self.submit = submit
        _text = State(initialValue: listed.contains(current) ? "" : current.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Custom voice", text: $text, prompt: Text(prompt))
                .autocorrectionDisabled()
                .focused($focused)
                // Empty only when Custom was just picked, so the ID can be typed straight away.
                .onAppear { if text.isEmpty { focused = true } }
                .onSubmit {
                    let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty else { return }
                    outcome = submit(id)
                }
                .onChange(of: text) { outcome = .accepted }
            switch outcome {
            case .accepted:
                Text("\(hint) Press Return to use it.").settingsFooter()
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
        switch siri.availability {
        case .unavailable: self = .unavailable
        case _ where hasVoice: self = .ready
        case .checking: self = .checking
        case .available: self = siri.isDownloading ? .downloading : .needsDownload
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

/// Why a sample didn't play, under the voice table. Empty otherwise.
private struct VoiceSampleStatus: View {
    @ObservedObject var preview: VoicePreview
    let reading: SpeechSelection.Reading

    var body: some View {
        if case .failed(let message) = preview.state {
            Text("\(preview.voice?.name ?? "The sample") couldn’t play: \(message)").settingsFooter().foregroundStyle(.red)
        } else if reading == .active {
            Text("Samples play when nothing is being read.").settingsFooter()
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
