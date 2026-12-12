import Foundation

/// Inworld's cloud voices, through the speech helper. Audio is MP3.
@MainActor
final class InworldSpeech: SpeechEngine {
    static let shared = InworldSpeech()

    /// The helper's limit (SpeechService/HelperProtocol.swift). Above `chunkLimit`, which leaves room for steering tags.
    static let maxUTF16PerRequest = 4_000

    /// IDs are Inworld voice IDs; the speech helper keeps its own copy of this list as an allowlist
    /// (SpeechService/main.swift).
    let voices = ["Aoife", "Evelyn", "Heather", "Indi", "Joanne", "Seraphine", "Tahlia", "Sarah"].map {
        SpeechVoice(model: .inworld, id: $0, displayName: $0)
    }
    var defaultVoice: SpeechVoice { voices[0] }

    func stream(_ text: String, voice: SpeechVoice, onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        let request = HelperRequest(op: "speak", voice: voice.id, text: text, apiKey: APIKey.inworld.savedValue)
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

    /// Spawns the helper with {"op":"rewrite","mode":...,"text":text} and returns the rewritten text.
    @MainActor
    static func rewrite(_ text: String, mode: RewriteMode) async throws -> String {
        var result: String?
        let request = HelperRequest(op: "rewrite", mode: mode.rawValue, text: text, apiKey: APIKey.anthropic.savedValue)
        try await SpeechHelper.run(request) { line in
            if let text = line.text { result = text }
        }
        guard let result, !result.isEmpty else { throw HelperError.invalidOutput }
        return result
    }
}
