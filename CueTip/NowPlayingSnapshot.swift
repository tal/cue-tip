import Foundation

/// What another app reports as Now Playing, as printed by the media adapter's `get` command.
struct NowPlayingSnapshot: Decodable, Equatable, Sendable {
    let bundleIdentifier: String?
    let parentApplicationBundleIdentifier: String?
    let processIdentifier: Int32
    let playing: Bool
    let title: String?
    /// The app's own identifier for the item, when it reports one. Stable where a title can change (a livestream).
    var contentItemIdentifier: String? = nil
    /// The position as the app reported it, at `timestamp`. Frozen while paused.
    let elapsedTime: Double?
    /// Present when `get` runs with `--now`: `elapsedTime` projected to the moment of the read.
    let elapsedTimeNow: Double?
    /// When the app last updated its position, as printed (compared only for equality).
    var timestamp: String? = nil

    var elapsed: Double? { elapsedTimeNow ?? elapsedTime }

    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier, parentApplicationBundleIdentifier, processIdentifier, playing, title
        case contentItemIdentifier, elapsedTime, elapsedTimeNow, timestamp
    }
}

extension NowPlayingSnapshot {
    /// Tolerates an identifier or timestamp of an unexpected type: that field reads as absent, the rest still decodes.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        parentApplicationBundleIdentifier = try container.decodeIfPresent(String.self, forKey: .parentApplicationBundleIdentifier)
        processIdentifier = try container.decode(Int32.self, forKey: .processIdentifier)
        playing = try container.decode(Bool.self, forKey: .playing)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        elapsedTime = try container.decodeIfPresent(Double.self, forKey: .elapsedTime)
        elapsedTimeNow = try container.decodeIfPresent(Double.self, forKey: .elapsedTimeNow)
        contentItemIdentifier = Self.lenientString(container, .contentItemIdentifier)
        timestamp = Self.lenientString(container, .timestamp)
    }

    private static func lenientString(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        if let text = try? container.decodeIfPresent(String.self, forKey: key) { return text }
        if let number = try? container.decodeIfPresent(Double.self, forKey: key) { return String(number) }
        return nil
    }
}

/// The outcome of one `get`.
enum SnapshotRead: Equatable, Sendable {
    case nothingPlaying
    case media(NowPlayingSnapshot)
    case unreadable
}

extension NowPlayingSnapshot {
    /// Parses the stdout of `get`: `null` means nothing is playing, a valid object is media, anything else is unreadable.
    static func read(_ data: Data) -> SnapshotRead {
        guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return .unreadable }
        do {
            let decoded = try JSONDecoder().decode(NowPlayingSnapshot?.self, from: Data(text.utf8))
            return decoded.map(SnapshotRead.media) ?? .nothingPlaying
        } catch {
            return .unreadable
        }
    }
}

/// Media that cue-tip paused, remembered so it can be played again (and only it). Built from the snapshot read
/// AFTER the pause, so its position is the frozen paused position and its identity is what the app reports while
/// paused.
struct PausedMedia: Equatable, Sendable {
    let bundleIdentifier: String?
    let parentApplicationBundleIdentifier: String?
    let processIdentifier: Int32
    let title: String?
    let contentItemIdentifier: String?
    /// The raw reported position (not extrapolated with the clock).
    let position: Double?
    let timestamp: String?

    init(_ snapshot: NowPlayingSnapshot) {
        bundleIdentifier = snapshot.bundleIdentifier
        parentApplicationBundleIdentifier = snapshot.parentApplicationBundleIdentifier
        processIdentifier = snapshot.processIdentifier
        title = snapshot.title
        contentItemIdentifier = snapshot.contentItemIdentifier
        position = snapshot.elapsedTime
        timestamp = snapshot.timestamp
    }
}

enum MediaIdentity {
    /// Whether the Now Playing entry is cue-tip's own claim.
    static func isOwn(_ snapshot: NowPlayingSnapshot, ownPID: Int32, ownBundleID: String?) -> Bool {
        if snapshot.processIdentifier == ownPID { return true }
        guard let ownBundleID else { return false }
        return snapshot.bundleIdentifier == ownBundleID || snapshot.parentApplicationBundleIdentifier == ownBundleID
    }

    /// Whether `snapshot` is the same process and bundle as `media`.
    static func isSameApp(_ snapshot: NowPlayingSnapshot, as media: PausedMedia) -> Bool {
        snapshot.processIdentifier == media.processIdentifier
            && snapshot.bundleIdentifier == media.bundleIdentifier
            && snapshot.parentApplicationBundleIdentifier == media.parentApplicationBundleIdentifier
    }
}

enum PauseDecision: Equatable {
    case pause(NowPlayingSnapshot)
    case leaveAlone

    /// Pause only another app's media that is playing right now.
    static func decide(_ read: SnapshotRead, ownPID: Int32, ownBundleID: String?) -> PauseDecision {
        guard case .media(let snapshot) = read, snapshot.playing,
              !MediaIdentity.isOwn(snapshot, ownPID: ownPID, ownBundleID: ownBundleID) else { return .leaveAlone }
        return .pause(snapshot)
    }
}

/// Whether the app really is paused after cue-tip's pause was sent.
enum PauseConfirmation: Equatable {
    case confirmed(PausedMedia)
    /// The same app, but still playing: the pause has not landed (yet).
    case stillPlaying
    case notConfirmed

    static func decide(before: NowPlayingSnapshot, _ read: SnapshotRead) -> PauseConfirmation {
        guard case .media(let after) = read,
              after.processIdentifier == before.processIdentifier,
              after.bundleIdentifier == before.bundleIdentifier,
              after.parentApplicationBundleIdentifier == before.parentApplicationBundleIdentifier
        else { return .notConfirmed }
        return after.playing ? .stillPlaying : .confirmed(PausedMedia(after))
    }
}

enum ResumeDecision: Equatable {
    case resume
    /// cue-tip's own claim is still the Now Playing entry; the caller retries.
    case ownClaimStillShowing
    case notTheSameApp
    case notPaused
    /// Same app and paused, but its media or position changed: the user played or changed it themselves.
    case userMovedIt
    /// Same app and paused, but nothing proves the user left it alone (no identity or position to compare).
    case ambiguous
    case nothingPlaying
    case unreadable
    /// The session that wanted the resume was replaced by new speech before play was sent.
    case cancelled
    /// The adapter found another app at the front when it was about to send play.
    case targetChanged
    /// Everything matched, but the adapter could not send play.
    case playFailed

    /// A paused position should not move at all; this absorbs rounding in what apps report.
    static let positionTolerance: Double = 1

    /// Resume only the very media cue-tip paused: same process, paused, same media identity, and the paused position
    /// where cue-tip's pause left it. Anything ambiguous is not resumed.
    static func decide(_ paused: PausedMedia, _ read: SnapshotRead, ownPID: Int32, ownBundleID: String?) -> ResumeDecision {
        let snapshot: NowPlayingSnapshot
        switch read {
        case .nothingPlaying: return .nothingPlaying
        case .unreadable: return .unreadable
        case .media(let media): snapshot = media
        }
        if MediaIdentity.isOwn(snapshot, ownPID: ownPID, ownBundleID: ownBundleID) { return .ownClaimStillShowing }
        guard MediaIdentity.isSameApp(snapshot, as: paused) else { return .notTheSameApp }
        guard !snapshot.playing else { return .notPaused }

        // Identity: the app's own item identifier when both sides have one, the title only as a fallback.
        if let was = paused.contentItemIdentifier, let now = snapshot.contentItemIdentifier {
            if was != now { return .userMovedIt }
        } else if let was = paused.title, let now = snapshot.title {
            if was != now { return .userMovedIt }
        } else if paused.title != nil || snapshot.title != nil {
            return .ambiguous
        }

        // Position: unchanged since the pause. A paused position is not extrapolated with the clock. Without a
        // position on both sides, an unchanged timestamp is the evidence; without that, there is none.
        if let was = paused.position, let now = snapshot.elapsedTime {
            return abs(now - was) > positionTolerance ? .userMovedIt : .resume
        }
        if let was = paused.timestamp, let now = snapshot.timestamp {
            return was == now ? .resume : .userMovedIt
        }
        return .ambiguous
    }
}
