import Foundation

/// Whether cue-tip takes over Now Playing while it reads, so the play/pause media key pauses and resumes it.
/// Raw values are persisted.
enum MediaKeyControl: String, CaseIterable {
    case on, off

    static let defaultsKey = "media.keys"
    static let defaultValue = MediaKeyControl.on

    static var saved: MediaKeyControl { saved(in: .standard) }

    static func saved(in defaults: UserDefaults) -> MediaKeyControl {
        defaults.string(forKey: defaultsKey).flatMap(MediaKeyControl.init(rawValue:)) ?? defaultValue
    }

    var displayName: String {
        switch self {
        case .on: return "On"
        case .off: return "Off"
        }
    }
}

/// Whether music or video playing in another app is paused while cue-tip reads. Raw values are persisted.
enum PauseOtherMedia: String, CaseIterable {
    case on, off

    static let defaultsKey = "media.pauseOther"
    static let defaultValue = PauseOtherMedia.on

    static var saved: PauseOtherMedia { saved(in: .standard) }

    static func saved(in defaults: UserDefaults) -> PauseOtherMedia {
        defaults.string(forKey: defaultsKey).flatMap(PauseOtherMedia.init(rawValue:)) ?? defaultValue
    }

    var displayName: String {
        switch self {
        case .on: return "On"
        case .off: return "Off"
        }
    }
}

/// How long after cue-tip stops reading the media it paused is played again. Raw values are persisted.
enum ResumeOtherMediaDelay: String, CaseIterable {
    case immediately = "0s"
    case seconds1 = "1s"
    case seconds2 = "2s"
    case seconds3 = "3s"
    case seconds5 = "5s"
    case seconds10 = "10s"

    static let defaultsKey = "media.resumeDelay"
    static let defaultValue = ResumeOtherMediaDelay.seconds1

    static var saved: ResumeOtherMediaDelay { saved(in: .standard) }

    static func saved(in defaults: UserDefaults) -> ResumeOtherMediaDelay {
        defaults.string(forKey: defaultsKey).flatMap(ResumeOtherMediaDelay.init(rawValue:)) ?? defaultValue
    }

    var interval: TimeInterval {
        switch self {
        case .immediately: return 0
        case .seconds1: return 1
        case .seconds2: return 2
        case .seconds3: return 3
        case .seconds5: return 5
        case .seconds10: return 10
        }
    }

    var displayName: String {
        switch self {
        case .immediately: return "Right away"
        case .seconds1: return "After 1 second"
        case .seconds2: return "After 2 seconds"
        case .seconds3: return "After 3 seconds"
        case .seconds5: return "After 5 seconds"
        case .seconds10: return "After 10 seconds"
        }
    }
}
