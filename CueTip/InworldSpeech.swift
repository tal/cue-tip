import Foundation

/// Inworld's cloud voices, through the speech helper. Audio is MP3.
@MainActor
final class InworldSpeech: SpeechEngine {
    static let shared = InworldSpeech(model: .inworld, op: "speak")
    static let flash = InworldSpeech(model: .inworldFlash, op: "speak.inworldflash")

    /// The helper's limit (SpeechService/HelperProtocol.swift). Above `chunkLimit`, which leaves room for steering tags.
    static let maxUTF16PerRequest = 4_000

    /// IDs are Inworld voice IDs. Any other well-formed ID can be typed in Settings (`customVoice(id:)`), such as a
    /// cloned voice; the speech helper checks the same shape (SpeechService/main.swift).
    let voices: [SpeechVoice]
    var defaultVoice: SpeechVoice { voices[0] }
    let customVoices = CustomVoiceSupport.accepted(prompt: "Inworld voice ID")
    /// `audioConfig.speakingRate` takes 0.5 to 1.5; Inworld recommends staying above 0.8 for quality
    /// (https://docs.inworld.ai/api-reference/ttsAPI/texttospeech/synthesize-speech).
    let speedRange: ClosedRange<Float>? = 0.8...1.5

    func customVoice(id: String) -> SpeechVoice? {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let listed = voices.first(where: { $0.id == id }) { return listed }
        guard Self.isValidVoiceID(id) else { return nil }
        return SpeechVoice(model: model, id: id, displayName: id)
    }

    /// Letters, digits, `_` and `-`, up to 128 bytes: the shape of Inworld's voice IDs, cloned ones included, and of
    /// Gemini's (`GeminiSpeech` uses this too).
    nonisolated static func isValidVoiceID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
    }

    private let model: SpeechModel
    private let op: String

    private init(model: SpeechModel, op: String) {
        self.model = model
        self.op = op
        // Accents from each voice's page at inworld.ai/voices. All eight are female voices.
        voices = [
            ("Aoife", "Irish"), ("Evelyn", "American"), ("Heather", "American"), ("Indi", "Australian"),
            ("Joanne", "American"), ("Seraphine", "Australian"), ("Tahlia", "Australian"), ("Sarah", "American"),
        ].map { SpeechVoice(model: model, id: $0.0, displayName: $0.0, variant: $0.1, gender: .female) }
    }

    func stream(_ text: String, voice: SpeechVoice, speed: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        let spoken: String
        switch model.outputControl {
        case .steeringTags: spoken = text
        // Brackets here are part of the text, and the model would skip the words in them as a tag.
        case .soundTags: spoken = SpeechMarkup.render(text, cues: [], in: NSRange(location: 0, length: text.utf16.count))
        case .emotionPresets, .none: spoken = text
        }
        let request = HelperRequest(op: op, voice: voice.id, speed: speed, text: spoken, apiKey: APIKey.inworld.savedValue)
        try await SpeechHelper.speak(request, audio: { .mp3($0) }) { event in
            // Inworld times each steering tag as a word. The text on screen has none, and the only brackets sent are tags.
            if case .words(let words) = event {
                try onEvent(.words(words.filter { !SpeechMarkup.isTag($0.word) }))
            } else {
                try onEvent(event)
            }
        }
    }
}

enum HaikuRewrite {
    static let model = "claude-haiku-5-5"

    /// Spawns the helper with {"op":"rewrite","mode":...,"control":...,"text":text} and returns the rewritten text.
    @MainActor
    static func rewrite(_ text: String, mode: RewriteMode, control: OutputControl) async throws -> String {
        var result: String?
        let request = HelperRequest(op: "rewrite", mode: mode.rawValue, control: control, text: text, apiKey: APIKey.anthropic.savedValue)
        try await SpeechHelper.run(request) { line in
            if let text = line.text { result = text }
        }
        guard let result, !result.isEmpty else { throw HelperError.invalidOutput }
        return result
    }
}
