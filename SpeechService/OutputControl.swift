import Foundation

/// What a speech model lets cue-tip change about how the text is spoken, beyond the voice. Compiled into both the app
/// and the helper; raw values travel between them. Each `SpeechModel` names its one case (CueTip/SpeechModel.swift).
enum OutputControl: String, Codable, Sendable {
    /// Free-form `[say warmly]` instructions in the text, and sounds such as `[laugh]`.
    case steeringTags
    /// Sounds such as `[laugh]` only; other bracketed text is skipped. cue-tip sends these models no tags.
    case soundTags
    /// A fixed set of emotions, sent as a request setting. cue-tip does not send one yet.
    case emotionPresets
    /// Nothing but the text.
    case none
}
