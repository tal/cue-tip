import Foundation

/// Cartesia's cloud voices, through the speech helper. Audio is 16-bit PCM.
@MainActor
final class CartesiaSpeech: SpeechEngine {
    static let shared = CartesiaSpeech()

    static let sampleRate: Double = 24_000

    /// From https://docs.cartesia.ai/build-with-cartesia/tts-models/latest.
    let voices = [
        ("db6b0ed5-d5d3-463d-ae85-518a07d3c2b4", "Skylar"),
        ("47c38ca4-5f35-497b-b1a3-415245fb35e1", "Daniel"),
        ("9626c31c-bec5-4cca-baa8-f8ba9e84c8bc", "Jacqueline"),
        ("62ae83ad-4f6a-430b-af41-a9bede9286ca", "Gemma"),
        ("ef191366-f52f-447a-a398-ed8c0f2943a1", "Archie"),
    ].map { SpeechVoice(model: .cartesia, id: $0.0, displayName: $0.1) }
    var defaultVoice: SpeechVoice { voices[0] }
    /// `generation_config.speed` on Sonic-3 and later (https://docs.cartesia.ai/build-with-cartesia/sonic-3/volume-speed-emotion).
    /// Cartesia treats it as guidance rather than an exact multiple, and Professional Voice Clones ignore it.
    let speedRange: ClosedRange<Float>? = 0.6...1.5

    func stream(_ text: String, voice: SpeechVoice, speed: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        let request = HelperRequest(op: "speak.cartesia", voice: voice.id, speed: speed, text: text, apiKey: APIKey.cartesia.savedValue)
        try await SpeechHelper.speak(request, audio: { .pcm16($0, sampleRate: Self.sampleRate) }, onEvent: onEvent)
    }
}
