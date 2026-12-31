import Foundation

/// What a script can ask of the running app, as named on the socket.
enum CommandName: String, Codable, Sendable {
    case notify, say
    case readClipboard = "read.clipboard"
    case readSelection = "read.selection"
    case play, pause, toggle, skip, stop, speed
    case status, list
    case dismiss
    case dismissAll = "dismiss.all"
    case cardsPause = "cards.pause"
    case cardsResume = "cards.resume"
    case paneShow = "pane.show"
    case paneHide = "pane.hide"
    case openHistory = "open.history"
    case openSettings = "open.settings"
    case checkUpdates = "check.updates"
    case configRead = "config.read"
    case configWrite = "config.write"
    case quit
}

/// What happens to a notification besides its card. `.speak` reads it when nothing else is being read.
enum NoticeDelivery: String, Codable, Sendable { case card, speak }

enum ListFilter: String, Codable, Sendable { case all, unread }

/// One line on the socket. Which of the optional fields count depends on the command.
struct CommandRequest: Codable, Equatable, Sendable {
    var version = 1
    let command: CommandName
    /// `notify` and `say`.
    var text: String?
    var title: String?
    var projectDir: String?
    var rewrite: RewriteChoice?
    var delivery: NoticeDelivery?
    /// `play` and `dismiss`: an item's ID, or the start of it.
    var item: String?
    var speed: Double?
    /// `cards.pause`.
    var minutes: Int?
    /// `list`.
    var limit: Int?
    var filter: ListFilter?

    init(_ command: CommandName) { self.command = command }

    static let defaultLimit = 20
    static let limits = 1...200
    static let defaultMinutes = 5
    static let minuteRange = 1...1_440
}

/// The app's answer on the socket, one line.
struct CommandReply: Codable, Sendable {
    /// `queued` answers a hook, the others a command.
    enum Status: String, Codable, Sendable { case queued, done, rejected }

    let status: Status
    var message: String?
    var reason: String?
    var state: AppState?
    var items: [ItemSummary]?

    static let queued = CommandReply(status: .queued)

    static func rejected(reason: String) -> CommandReply { CommandReply(status: .rejected, reason: reason) }

    static func done(_ message: String? = nil, state: AppState? = nil, items: [ItemSummary]? = nil) -> CommandReply {
        CommandReply(status: .done, message: message, state: state, items: items)
    }
}

struct AppState: Codable, Equatable, Sendable {
    enum Playback: String, Codable, Sendable { case idle, loading, playing, paused, failed }
    enum Pane: String, Codable, Sendable { case shown, hidden }
    enum Cards: String, Codable, Sendable { case on, paused }

    let playback: Playback
    /// The item being loaded, read or paused, or the one that failed.
    let item: ItemSummary?
    let error: String?
    let pid: Int32
    let speed: Double
    let model: String
    let voice: String
    let unread: Int
    let pane: Pane
    let cards: Cards
    let cardsPausedUntil: Date?
    let version: String?
}

struct ItemSummary: Codable, Equatable, Sendable {
    let id: UUID
    let source: String
    let state: PlayState
    let title: String?
    let project: String?
    let projectDir: String?
    let createdAt: Date
    let preview: String
}

enum CommandCoding {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Finds an item by the start of its ID, as `cue-tip list` prints it.
enum ItemMatch: Equatable {
    case found(UUID), none, ambiguous

    static let shownLength = 8

    init(_ reference: String, in ids: [UUID]) {
        let wanted = reference.uppercased()
        guard !wanted.isEmpty else { self = .none; return }
        let matches = ids.filter { $0.uuidString.hasPrefix(wanted) }
        switch matches.count {
        case 0: self = .none
        case 1: self = .found(matches[0])
        default: self = .ambiguous
        }
    }
}
