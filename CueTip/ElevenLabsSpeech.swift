import Foundation

/// ElevenLabs' cloud voices, through the speech helper. Audio is 16-bit PCM.
///
/// The voice list depends on the account (ElevenLabs retires its default voices at the end of 2026), so it is read from
/// the API at launch and whenever the saved key changes, and kept in `UserDefaults` for the next launch. A list that
/// failed is read again after the next speech that works. Until a list has been read, only the voice in ElevenLabs' API
/// reference is offered.
@MainActor
final class ElevenLabsSpeech: SpeechEngine {
    static let shared = ElevenLabsSpeech()

    static let sampleRate: Double = 24_000

    private static let cacheKey = "elevenLabsVoices"
    private static let fallbackVoice = SpeechVoice(model: .elevenLabs, id: "JBFqnCBsd6RMkjVDRZzb", displayName: "Default")

    private(set) var voices: [SpeechVoice]
    /// `voice_settings.speed`. The API reference gives no bounds. VERIFIED with live calls on 2026-12-14: 0.7 and 1.2
    /// work, 0.6 and 1.3 are rejected with HTTP 400.
    let speedRange: ClosedRange<Float>? = 0.7...1.2
    var defaultVoice: SpeechVoice { voices[0] }

    /// The saved key the last list request used, so a change to anything else in `UserDefaults` does not start another.
    /// With no saved key the helper looks in its environment and `.env` files.
    private enum ListRequest: Equatable { case none, sent(savedKey: String?), failed(savedKey: String?) }
    private var listRequest = ListRequest.none
    private var listTask: Task<Void, Never>?
    private var defaultsObserver: NSObjectProtocol?

    private init() {
        voices = Self.cachedVoices() ?? [Self.fallbackVoice]
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVoicesIfKeyChanged() }
        }
        refreshVoicesIfKeyChanged()
    }

    func stream(_ text: String, voice: SpeechVoice, speed: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        let request = HelperRequest(op: "speak.elevenlabs", voice: voice.id, speed: speed, text: text, apiKey: APIKey.elevenLabs.savedValue)
        try await SpeechHelper.speak(request, audio: { .pcm16($0, sampleRate: Self.sampleRate) }, onEvent: onEvent)
        // The service can be reached and takes the key, so a list that failed before may work now.
        if case .failed = listRequest {
            listRequest = .none
            refreshVoicesIfKeyChanged()
        }
    }

    // MARK: Voice list

    private func refreshVoicesIfKeyChanged() {
        let key = APIKey.elevenLabs.savedValue
        guard listRequest != .sent(savedKey: key), listRequest != .failed(savedKey: key) else { return }
        listRequest = .sent(savedKey: key)
        listTask?.cancel()
        listTask = Task { [weak self] in
            let request = HelperRequest(op: "voices.elevenlabs", text: "", apiKey: key)
            var listed: [HelperLine.Voice] = []
            do {
                try await SpeechHelper.run(request) { line in
                    if let voices = line.voices { listed = voices }
                }
            } catch {
                // Keep the cached list; the key may be missing or not valid yet.
                guard !Task.isCancelled else { return }
                switch error {
                case HelperError.status(401, _), HelperError.status(403, _):
                    break  // A key can be allowed to speak but not to list voices. Asking again would not help.
                default:
                    self?.listRequest = .failed(savedKey: key)
                }
                return
            }
            self?.apply(listed)
        }
    }

    private func apply(_ listed: [HelperLine.Voice]) {
        let list = listed.map { Self.voice(id: $0.id, name: $0.name, accent: $0.accent ?? "", gender: $0.gender) }
        guard !list.isEmpty, list != voices else { return }
        voices = list
        if let data = try? JSONEncoder().encode(listed.map { [$0.id, $0.name, $0.accent ?? "", $0.gender?.rawValue ?? ""] }) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
        NotificationCenter.default.post(name: .speechVoicesChanged, object: self)
    }

    private static func cachedVoices() -> [SpeechVoice]? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let pairs = try? JSONDecoder().decode([[String]].self, from: data) else { return nil }
        // Lists cached by earlier versions have fewer fields: two before accents, three before genders.
        let list = pairs.compactMap { fields in
            (2...4).contains(fields.count)
                ? voice(id: fields[0], name: fields[1], accent: fields.count >= 3 ? fields[2] : "",
                        gender: fields.count == 4 ? VoiceGender(rawValue: fields[3]) : nil)
                : nil
        }
        return list.isEmpty ? nil : list
    }

    private static func voice(id: String, name: String, accent: String, gender: VoiceGender?) -> SpeechVoice {
        SpeechVoice(model: .elevenLabs, id: id, displayName: name, variant: VoiceVariant.describe(label: accent),
                    gender: gender)
    }
}
