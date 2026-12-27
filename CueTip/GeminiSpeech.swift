import Foundation

/// Google's Gemini cloud voices, through the speech helper. Audio is 16-bit PCM.
@MainActor
final class GeminiSpeech: SpeechEngine {
    static let shared = GeminiSpeech(model: .gemini, op: "speak.gemini")
    static let flashLite = GeminiSpeech(model: .geminiFlashLite, op: "speak.geminiflashlite")

    static let sampleRate: Double = 24_000

    /// IDs are Google's voice names. Any other well-formed ID can be typed in Settings (`customVoice(id:)`), such as a
    /// voice from Google's larger voice library.
    let voices: [SpeechVoice]
    let defaultVoice: SpeechVoice
    let customVoices = CustomVoiceSupport.accepted(prompt: "Gemini voice ID")
    // No `speedRange`: Gemini takes no numeric speed, so the player does all of the rate.

    func customVoice(id: String) -> SpeechVoice? {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        // Google's voice library writes the names in lower case.
        if let listed = voices.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) { return listed }
        guard InworldSpeech.isValidVoiceID(id) else { return nil }
        return SpeechVoice(model: model, id: id, displayName: id)
    }

    private let model: SpeechModel
    private let op: String

    private init(model: SpeechModel, op: String) {
        self.model = model
        self.op = op
        // Google's 30 main voices. The variant is the one word Google describes each voice's style with.
        let voices = [
            ("Achernar", "Soft", VoiceGender.female), ("Achird", "Friendly", .male), ("Algenib", "Gravelly", .male),
            ("Algieba", "Smooth", .male), ("Alnilam", "Firm", .male), ("Aoede", "Breezy", .female),
            ("Autonoe", "Bright", .female), ("Callirrhoe", "Easy-going", .female), ("Charon", "Informative", .male),
            ("Despina", "Smooth", .female), ("Enceladus", "Breathy", .male), ("Erinome", "Clear", .female),
            ("Fenrir", "Excitable", .male), ("Gacrux", "Mature", .female), ("Iapetus", "Clear", .male),
            ("Kore", "Firm", .female), ("Laomedeia", "Upbeat", .female), ("Leda", "Youthful", .female),
            ("Orus", "Firm", .male), ("Puck", "Upbeat", .male), ("Pulcherrima", "Forward", .female),
            ("Rasalgethi", "Informative", .male), ("Sadachbia", "Lively", .male),
            ("Sadaltager", "Knowledgeable", .male), ("Schedar", "Even", .male), ("Sulafat", "Warm", .female),
            ("Umbriel", "Easy-going", .male), ("Vindemiatrix", "Gentle", .female), ("Zephyr", "Bright", .female),
            ("Zubenelgenubi", "Casual", .male),
        ].map { SpeechVoice(model: model, id: $0.0, displayName: $0.0, variant: $0.1, gender: $0.2) }
        self.voices = voices
        defaultVoice = voices.first { $0.id == "Kore" } ?? voices[0]
    }

    func stream(_ text: String, voice: SpeechVoice, speed: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        let request = HelperRequest(op: op, voice: voice.id, speed: speed, text: text, apiKey: APIKey.gemini.savedValue)
        try await SpeechHelper.speak(request, audio: { .pcm16($0, sampleRate: Self.sampleRate) }, onEvent: onEvent)
    }
}
