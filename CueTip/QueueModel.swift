import Foundation

enum ItemSource: String, Sendable { case claudeCode, selection, clipboard, paste }
enum RewriteMode: String, CaseIterable, Sendable { case full, summary }
enum RewriteState: Sendable, Equatable { case pending, ready, failed }
enum PlayState: Sendable, Equatable { case unplayed, playing, paused, played }
enum TextVersion: Sendable, Equatable { case speakable, original }
enum FallbackMarker: Sendable, Equatable { case none, usedFallback }

struct RewriteResult: Sendable, Equatable {
    var state: RewriteState
    var text: String?            // non-nil only when state == .ready
    var failureReason: String?   // set only when state == .failed

    static let pending = RewriteResult(state: .pending, text: nil, failureReason: nil)

    static func ready(_ text: String) -> RewriteResult {
        RewriteResult(state: .ready, text: text, failureReason: nil)
    }

    static func failed(_ reason: String) -> RewriteResult {
        RewriteResult(state: .failed, text: nil, failureReason: reason)
    }
}

struct QueueItem: Identifiable, Sendable, Equatable {
    let id: UUID
    let source: ItemSource
    let sessionID: String?
    let projectName: String?
    let createdAt: Date
    let original: String
    var rewrites: [RewriteMode: RewriteResult]
    var selectedMode: RewriteMode
    var selectedVersion: TextVersion
    var playState: PlayState
    var fallbackMarker: FallbackMarker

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

enum SpokenOrigin: Sendable, Equatable { case rewrite(RewriteMode), fallbackStrip, original }
struct SpokenText: Sendable, Equatable {
    let text: String
    let origin: SpokenOrigin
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
                return SpokenText(text: text, origin: .rewrite(selectedMode))
            }
            return SpokenText(text: MarkdownStrip.strip(original), origin: .fallbackStrip)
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
