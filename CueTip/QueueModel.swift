import Foundation

/// `.script` is text sent with `cue-tip notify` or `cue-tip say`.
enum ItemSource: String, Sendable, Codable { case claudeCode, codex, selection, clipboard, paste, script }
/// Where an item came from: a coding agent's hooks (over the socket), or the user's own text or scripts.
enum SourceOrigin: Sendable { case agent, user }

extension ItemSource {
    var origin: SourceOrigin {
        switch self {
        case .claudeCode, .codex: return .agent
        case .selection, .clipboard, .paste, .script: return .user
        }
    }

    /// The name in `cue-tip list`.
    var commandName: String {
        switch self {
        case .claudeCode: return "claude-code"
        case .codex, .selection, .clipboard, .paste, .script: return rawValue
        }
    }

    /// The `source` values the socket accepts from hooks.
    init?(socketName: String) {
        switch socketName {
        case "claude-code": self = .claudeCode
        case "codex": self = .codex
        default: return nil
        }
    }
}

/// Which kind of hook sent an agent's item (the socket message's `hook`).
enum AgentHook: String, Sendable, Codable { case stop, permission, question }
enum RewriteMode: String, CaseIterable, Sendable, Codable, CodingKeyRepresentable { case full, summary }
enum RewriteState: String, Sendable, Equatable, Codable { case pending, ready, failed }
enum PlayState: String, Sendable, Equatable, Codable { case unplayed, playing, paused, played }
enum TextVersion: String, Sendable, Equatable, Codable { case speakable, original }
enum FallbackMarker: String, Sendable, Equatable, Codable { case none, usedFallback }
/// Whether a new item goes through the Haiku rewrite. `.skip` leaves it with no rewrite, so it plays its stripped original.
enum RewriteChoice: String, Sendable, Codable { case rewrite, skip }

struct RewriteResult: Sendable, Equatable, Codable {
    var state: RewriteState
    var text: String?            // non-nil only when state == .ready; free of steering tags
    var cues: [SpeechCue] = []   // how to deliver `text`
    var failureReason: String?   // set only when state == .failed

    static let pending = RewriteResult(state: .pending, text: nil, failureReason: nil)

    /// `marked` is the rewrite as the model wrote it, with any inline steering tags.
    static func ready(_ marked: String) -> RewriteResult {
        let (text, cues) = SpeechMarkup.parse(marked)
        return RewriteResult(state: .ready, text: text, cues: cues, failureReason: nil)
    }

    static func failed(_ reason: String) -> RewriteResult {
        RewriteResult(state: .failed, text: nil, failureReason: reason)
    }
}

extension ItemSource {
    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .selection: return "Selection"
        case .clipboard: return "Clipboard"
        case .paste: return "Pasted text"
        case .script: return "Script"
        }
    }
}

struct QueueItem: Identifiable, Sendable, Equatable, Codable {
    let id: UUID
    let source: ItemSource
    /// Set only for items from an agent (`source.origin == .agent`).
    let hook: AgentHook?
    let sessionID: String?
    /// The heading a script gave its text.
    var title: String?
    let projectName: String?
    /// The full working directory the hook reported (`cwd`), or the folder a script named. Nil for
    /// selection, clipboard and paste.
    var projectDir: String?
    let createdAt: Date
    let original: String
    var rewrites: [RewriteMode: RewriteResult]
    var selectedMode: RewriteMode
    var selectedVersion: TextVersion
    var playState: PlayState
    var fallbackMarker: FallbackMarker
    /// Set only while `playState == .paused` on an item that is not the current one: the UTF-16 offset (in
    /// `resumeSpokenText`) of the word it was switched away at. Nil otherwise.
    var resumeOffset: Int?
    /// The spoken text `resumeOffset` points into, captured with it. When `resolveSpokenText().text` no longer
    /// matches (a rewrite landed, the mode or version changed) the offset is invalid and a resume starts from the top.
    var resumeSpokenText: String?

    /// `resumeOffset` if it still points into the text that would be spoken now, else nil.
    var validResumeOffset: Int? {
        guard playState == .paused, let offset = resumeOffset, let text = resumeSpokenText,
              text == resolveSpokenText().text else { return nil }
        return offset
    }

    /// Whether the history window dims the item: anything started (paused partway or finished) but not the one playing.
    var readState: ReadState {
        switch playState {
        case .unplayed, .playing: return .unread
        case .paused, .played: return .read
        }
    }

    /// What the item is about, if that is known.
    var heading: String? { title ?? projectName }
    var displayName: String { heading ?? source.displayName }

    /// First ~120 characters of the stripped original, on a single line.
    var preview: String {
        let stripped = MarkdownStrip.strip(original)
        let singleLine = stripped
            .split(whereSeparator: { $0.isNewline || $0.isWhitespace })
            .joined(separator: " ")
        let limit = 120
        if singleLine.count <= limit { return singleLine }
        return String(singleLine.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

enum ReadState: Sendable, Equatable { case unread, read }

/// `.plain` and `.fallbackStrip` are both the original without its markdown: `.plain` when no rewrite was asked for,
/// `.fallbackStrip` when there should have been one.
enum SpokenOrigin: Sendable, Equatable { case rewrite(RewriteMode), fallbackStrip, plain, original }
struct SpokenText: Sendable, Equatable {
    let text: String
    let origin: SpokenOrigin
    var cues: [SpeechCue] = []
}

extension QueueItem {
    /// .original -> (original, .original); .speakable with a ready rewrite for the selected mode -> that rewrite;
    /// otherwise the deterministic markdown strip of the original.
    func resolveSpokenText() -> SpokenText {
        switch selectedVersion {
        case .original:
            return SpokenText(text: original, origin: .original)
        case .speakable:
            if let result = rewrites[selectedMode], result.state == .ready, let text = result.text {
                return SpokenText(text: text, origin: .rewrite(selectedMode), cues: result.cues)
            }
            return SpokenText(text: MarkdownStrip.strip(original), origin: rewrites[selectedMode] == nil ? .plain : .fallbackStrip)
        }
    }
}

enum QueueGroupKey: Hashable, Sendable { case session(String), other }

struct QueueGroup: Identifiable, Equatable {
    let key: QueueGroupKey
    var id: QueueGroupKey { key }
    let title: String
    let items: [QueueItem]       // newest first
    var newestAt: Date { items.first?.createdAt ?? .distantPast }
}
