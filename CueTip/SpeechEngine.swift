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
/// - It speaks `text` (at most `PlaybackController.chunkLimit` UTF-16 units) at normal speed; the player applies the
///   rate. It may run faster than real time.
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

    /// A voice for an ID the user typed, or nil if this engine can't use it. Listed IDs are fine too.
    func customVoice(id: String) -> SpeechVoice?

    func stream(_ text: String, voice: SpeechVoice, onEvent: @MainActor (SpeechEvent) throws -> Void) async throws
}

enum CustomVoiceSupport: Equatable {
    /// `prompt` is the placeholder of the field the ID is typed into.
    case accepted(prompt: String)
    case unsupported
}

extension SpeechEngine {
    var customVoices: CustomVoiceSupport { .unsupported }
    func customVoice(id: String) -> SpeechVoice? { nil }
}

extension Notification.Name {
    /// Posted on the main thread when an engine's `voices` changed.
    static let speechVoicesChanged = Notification.Name("SpeechEngine.voicesChanged")
}
