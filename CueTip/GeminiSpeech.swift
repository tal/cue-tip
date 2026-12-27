import Foundation

/// Google's Gemini cloud voices, through the speech helper. Audio is 16-bit PCM.
@MainActor
final class GeminiSpeech: SpeechEngine {
    static let shared = GeminiSpeech(model: .gemini, op: "speak.gemini")
    static let flashLite = GeminiSpeech(model: .geminiFlashLite, op: "speak.geminiflashlite")

    static let sampleRate: Double = 24_000

    /// IDs are the ones Google uses. Any other well-formed ID can be typed in Settings (`customVoice(id:)`), such as
    /// another voice from Google's voice library.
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
        // A hand-picked list, not all that Google has. The first seven are from its larger voice library, where the ID
        // is not the name. The variant is one word for the voice's style, from Google's description of it.
        let voices = [
            ("en-us-fola", "Fola", "Friendly"), ("en-us-jori", "Jori", "Approachable"),
            ("en-us-kira", "Kira", "Confident"), ("en-us-nyla", "Nyla", "Professional"),
            ("en-us-sami", "Sami", "Cool"), ("en-us-tova", "Tova", "Soothing"), ("en-us-zali", "Zali", "Engaging"),
            ("Aoede", "Aoede", "Breezy"), ("Callirrhoe", "Callirrhoe", "Easy-going"), ("Kore", "Kore", "Firm"),
            ("Laomedeia", "Laomedeia", "Upbeat"), ("Leda", "Leda", "Youthful"), ("Sulafat", "Sulafat", "Warm"),
            ("Zephyr", "Zephyr", "Bright"),
        ].map { SpeechVoice(model: model, id: $0.0, displayName: $0.1, variant: $0.2, gender: .female) }
        self.voices = voices
        defaultVoice = voices.first { $0.id == "Kore" } ?? voices[0]
    }

    func stream(_ text: String, voice: SpeechVoice, speed: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        let request = HelperRequest(op: op, voice: voice.id, speed: speed, text: text, apiKey: APIKey.gemini.savedValue)
        try await SpeechHelper.speak(request, audio: { .pcm16($0, sampleRate: Self.sampleRate) }, onEvent: onEvent)
    }
}
