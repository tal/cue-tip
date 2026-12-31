import Foundation

/// What the command prints for people. Scripts use `--json`.
enum CommandOutput {
    static func text(for reply: CommandReply, now: Date = Date()) -> String {
        if let message = reply.message { return message }
        if let state = reply.state { return status(state) }
        return list(reply.items ?? [], now: now)
    }

    static func speed(_ speed: Double) -> String { String(format: "%g×", speed) }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    private static func status(_ state: AppState) -> String {
        var lines: [String] = []
        let playback: String
        switch state.playback {
        case .idle: playback = "Nothing is playing"
        case .loading: playback = "Loading"
        case .playing: playback = "Playing"
        case .paused: playback = "Paused"
        case .failed: playback = "Failed"
        }
        lines.append(([playback, state.error].compactMap { $0 }).joined(separator: ": "))
        if let item = state.item { lines.append("  \(shortID(item))  \(name(item)): \(oneLine(item.preview, limit: 70))") }
        lines.append("Speed \(speed(state.speed)), \(state.model), \(state.voice)")
        lines.append("\(state.unread) unread")
        lines.append("Reading pane \(state.pane.rawValue)")
        lines.append(state.cardsPausedUntil.map { "Cards paused until \(time($0))" } ?? "Cards on")
        return lines.joined(separator: "\n")
    }

    private static func list(_ items: [ItemSummary], now: Date) -> String {
        guard !items.isEmpty else { return "Nothing to list" }
        let rows = items.map { item in
            [shortID(item), item.state.rawValue, age(of: item.createdAt, now: now), name(item)]
        }
        let widths = (0..<4).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return zip(rows, items).map { row, item in
            let cells = zip(row, widths).map { $0 + String(repeating: " ", count: $1 - $0.count) }
            return (cells + [oneLine(item.preview, limit: 60)]).joined(separator: "  ")
        }.joined(separator: "\n")
    }

    private static func shortID(_ item: ItemSummary) -> String {
        item.id.uuidString.prefix(ItemMatch.shownLength).lowercased()
    }

    private static func name(_ item: ItemSummary) -> String { oneLine(item.title ?? item.project ?? item.source, limit: 24) }

    private static func age(of date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "\(seconds)s"
        case ..<3_600: return "\(seconds / 60)m"
        case ..<86_400: return "\(seconds / 3_600)h"
        default: return "\(seconds / 86_400)d"
        }
    }

    /// Without control characters, which a terminal would act on: the text can come from anywhere.
    static func oneLine(_ text: String, limit: Int) -> String {
        var visible = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: visible.append(" ")
            default: visible.append(scalar)
            }
        }
        let line = String(visible)
        return line.count <= limit ? line : line.prefix(limit - 1) + "…"
    }
}
