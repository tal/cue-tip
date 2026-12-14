import Foundation

struct WordTiming: Sendable, Equatable {
    let word: String
    let start: TimeInterval
    let end: TimeInterval
}

enum SpeechEvent: Sendable {
    /// The next slice of this request's audio. All slices of one request have the same format.
    case audio(SpeechAudio)
    /// Words in spoken order, timed in seconds from the start of this request's audio. They may arrive before or after
    /// the audio they describe, and in several batches. Each word is a whitespace-delimited token of the request's text
    /// where the engine can manage it; `WordAligner` matches them to the text and tolerates expansions.
    case words([WordTiming])
}

/// A speech model behind one interface. `PlaybackController` and `VoicePreview` use nothing else.
///
/// The contract for `stream`:
/// - It speaks `text` (at most `PlaybackController.chunkLimit` UTF-16 units) at `speed`, a multiple of its normal
///   speed that callers take from `speed(for:)`; the player makes up the rest of the rate. An engine without a
///   `speedRange` is always asked for 1. It may run faster than real time.
/// - It calls `onEvent` on the main actor, in order, and returns once the whole text has been delivered.
/// - It throws when it cannot speak all of `text`, whatever the reason: no key, no network, no model, bad output. Apple
///   then speaks from the first word that was not delivered. The error's `localizedDescription` is shown to the user, so
///   it must say what is wrong in one short sentence and never contain a key.
/// - It throws `CancellationError` only when its task was cancelled, and stops all work promptly then. Cancellation is
///   the user stopping, skipping or seeking: it never causes the fallback.
/// - An error thrown by `onEvent` is passed on unchanged.
@MainActor
protocol SpeechEngine: AnyObject {
    /// The voices to offer, in menu order. Post `.speechVoicesChanged` when the list changes.
    var voices: [SpeechVoice] { get }
    /// Used until the user picks one.
    var defaultVoice: SpeechVoice { get }
    /// Whether the user may type a voice ID that `voices` doesn't list.
    var customVoices: CustomVoiceSupport { get }
    /// The speeds the engine can speak at itself, as multiples of its normal speed. Nil when it speaks only at normal
    /// speed and the player does all of the rate.
    var speedRange: ClosedRange<Float>? { get }

    /// A voice for an ID the user typed, or nil if this engine can't use it. Listed IDs are fine too.
    func customVoice(id: String) -> SpeechVoice?

    func stream(_ text: String, voice: SpeechVoice, speed: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws
}

enum CustomVoiceSupport: Equatable {
    /// `prompt` is the placeholder of the field the ID is typed into.
    case accepted(prompt: String)
    case unsupported
}

extension SpeechEngine {
    var customVoices: CustomVoiceSupport { .unsupported }
    var speedRange: ClosedRange<Float>? { nil }
    func customVoice(id: String) -> SpeechVoice? { nil }

    /// The speed to ask for when the listener wants `rate`: as close to it as the engine goes. The player plays the
    /// audio at `rate / speed`.
    func speed(for rate: Float) -> Float {
        guard let speedRange else { return 1 }
        return min(max(rate, speedRange.lowerBound), speedRange.upperBound)
    }
}

extension Notification.Name {
    /// Posted on the main thread when an engine's `voices` changed.
    static let speechVoicesChanged = Notification.Name("SpeechEngine.voicesChanged")
}
