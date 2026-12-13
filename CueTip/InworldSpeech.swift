import Foundation

/// Inworld's cloud voices, through the speech helper. Audio is MP3.
@MainActor
final class InworldSpeech: SpeechEngine {
    static let shared = InworldSpeech(model: .inworld, op: "speak")
    static let flash = InworldSpeech(model: .inworldFlash, op: "speak.inworldflash")

    /// The helper's limit (SpeechService/HelperProtocol.swift). Above `chunkLimit`, which leaves room for steering tags.
    static let maxUTF16PerRequest = 4_000

    /// IDs are Inworld voice IDs; the speech helper keeps its own copy of this list as an allowlist
    /// (SpeechService/main.swift).
    let voices: [SpeechVoice]
    var defaultVoice: SpeechVoice { voices[0] }

    private let model: SpeechModel
    private let op: String

    private init(model: SpeechModel, op: String) {
        self.model = model
        self.op = op
        voices = ["Aoife", "Evelyn", "Heather", "Indi", "Joanne", "Seraphine", "Tahlia", "Sarah"].map {
            SpeechVoice(model: model, id: $0, displayName: $0)
        }
    }

    func stream(_ text: String, voice: SpeechVoice, onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        let spoken: String
        switch model.outputControl {
        case .steeringTags: spoken = text
        // Brackets here are part of the text, and the model would skip the words in them as a tag.
        case .soundTags: spoken = SpeechMarkup.render(text, cues: [], in: NSRange(location: 0, length: text.utf16.count))
        case .emotionPresets, .none: spoken = text
        }
        let request = HelperRequest(op: op, voice: voice.id, text: spoken, apiKey: APIKey.inworld.savedValue)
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
