import Foundation

/// Whether cue-tip's Now Playing entry shows it playing or paused.
enum ClaimPhase: Equatable { case playing, paused }

/// What playback did while the pause query was still running.
enum StartPhase: Equatable { case playing, paused, ended }

enum MediaTimer: Hashable { case settle, resume, claimFallback }

struct MediaSessionSettings: Equatable {
    var mediaKeys: MediaKeyControl
    var pauseOther: PauseOtherMedia
    var resumeDelay: ResumeOtherMediaDelay
}

/// Whether cue-tip's Now Playing claim was already made while the pause query was still running (only the bounded
/// fallback does that).
enum EarlyClaim: Equatable { case notClaimed, claimed }

/// One speaking session: from the moment an item starts loading until playback has been idle for `settleDelay`, so a
/// chain of auto-advanced items is one session.
enum MediaSessionState: Equatable {
    /// No session and nothing remembered.
    case inactive
    /// Speech is loading or started; asking whether another app is playing and pausing it. Not claimed yet, or the
    /// pause would go to cue-tip itself, unless the fallback timer ran out first.
    case starting(phase: StartPhase, carried: PausedMedia?, token: Int, claim: EarlyClaim)
    /// The session ended while its pause was still in flight and the pause was cancelled. What it paused (if it got
    /// that far) is resumed right away; `next` records new speech that arrived meanwhile.
    case abandoning(carried: PausedMedia?, token: Int, next: StartPhase)
    /// Speaking or paused mid-item. Claimed when media keys are on.
    case active(phase: ClaimPhase, paused: PausedMedia?)
    /// Playback went idle. Still claimed while the settle timer runs, so an auto-advance doesn't let go.
    case settling(paused: PausedMedia?)
    /// Released; the resume-delay timer is running.
    case waitingToResume(PausedMedia)
    /// Released; checking the other app and playing it.
    case resuming(PausedMedia, token: Int)
    /// Speech started while the resume was still running. The resume is cancelled, so it sends no play under the
    /// speech, and the new session waits for it to finish before running its pause.
    case resumingThenStart(PausedMedia, token: Int, phase: StartPhase)
}

enum MediaSessionEvent: Equatable {
    case loading, playing, paused, ended
    case pauseFinished(token: Int, PausedMedia?)
    case resumeFinished(token: Int)
    case timerFired(MediaTimer)
    case settingsChanged(old: MediaSessionSettings)
    case terminate
}

enum MediaSessionEffect: Equatable {
    case pauseOther(token: Int)
    /// Stops the pause with this token from sending (a pause already sent still reports what it paused).
    case cancelPause(token: Int)
    case resumeOther(PausedMedia, token: Int)
    /// Stops the resume with this token from sending play.
    case cancelResume(token: Int)
    /// On quit with nothing in flight: resume right away.
    case resumeOtherNow(PausedMedia)
    /// On quit while a pause is in flight: cancel it, wait for it, then resume whatever it paused (or `carried` when
    /// it paused nothing).
    case resumeAfterPendingPause(carried: PausedMedia?)
    /// On quit while a resume is in flight: let that one finish (never a second one alongside it); only if it had
    /// been cancelled before sending is one more run, after it.
    case awaitRunningResume(PausedMedia)
    case claim(ClaimPhase)
    case updateClaim(ClaimPhase)
    case release
    case schedule(MediaTimer, after: TimeInterval)
    case cancel(MediaTimer)
}

/// The media-key and other-audio session rules, without timers, I/O or actors: events in, effects out.
struct MediaSessionMachine {
    static let settleDelay: TimeInterval = 0.5
    /// How long a session waits for the pause before claiming the media keys anyway.
    static let claimFallbackDelay: TimeInterval = 1.5

    private(set) var state: MediaSessionState = .inactive
    private var nextToken = 0

    mutating func handle(_ event: MediaSessionEvent, settings: MediaSessionSettings) -> [MediaSessionEffect] {
        if event == .terminate { return terminate() }
        let keys = settings.mediaKeys == .on

        switch state {
        case .inactive:
            switch event {
            case .loading, .playing: return beginSession(carried: nil, settings)
            default: return []
            }

        case .starting(let phase, let carried, let token, let claim):
            switch event {
            case .loading, .playing, .paused:
                let next: StartPhase = event == .paused ? .paused : .playing
                state = .starting(phase: next, carried: carried, token: token, claim: claim)
                var effects: [MediaSessionEffect] = phase == .ended ? [.cancel(.settle)] : []
                if claim == .claimed, keys { effects.append(.updateClaim(next == .paused ? .paused : .playing)) }
                return effects
            case .ended:
                state = .starting(phase: .ended, carried: carried, token: token, claim: claim)
                return [.schedule(.settle, after: Self.settleDelay)]
            case .timerFired(.settle) where phase == .ended:
                // The speech really ended before the pause came back: stop the pause if it has not been sent.
                state = .abandoning(carried: carried, token: token, next: .ended)
                return [.cancelPause(token: token), .cancel(.claimFallback)] + (claim == .claimed ? [.release] : [])
            case .timerFired(.claimFallback) where claim == .notClaimed && phase != .ended:
                state = .starting(phase: phase, carried: carried, token: token, claim: .claimed)
                return keys ? [.claim(phase == .paused ? .paused : .playing)] : []
            case .pauseFinished(let finished, let result) where finished == token:
                let memory = result ?? carried
                switch phase {
                case .ended:
                    // The settle timer is still running; it releases and ends the session.
                    state = .settling(paused: memory)
                    return [.cancel(.claimFallback)]
                case .playing, .paused:
                    let claimPhase: ClaimPhase = phase == .paused ? .paused : .playing
                    state = .active(phase: claimPhase, paused: memory)
                    guard keys, claim == .notClaimed else { return [.cancel(.claimFallback)] }
                    return [.cancel(.claimFallback), .claim(claimPhase)]
                }
            default:
                return []
            }

        case .abandoning(let carried, let token, let next):
            switch event {
            case .loading, .playing:
                state = .abandoning(carried: carried, token: token, next: .playing)
            case .paused:
                state = .abandoning(carried: carried, token: token, next: .paused)
            case .ended:
                state = .abandoning(carried: carried, token: token, next: .ended)
            case .pauseFinished(let finished, let result) where finished == token:
                switch next {
                case .ended:
                    // Paused after the session ended: give it straight back, still through the ownership check.
                    if let media = result {
                        let resumeToken = takeToken()
                        state = .resuming(media, token: resumeToken)
                        return [.resumeOther(media, token: resumeToken)]
                    }
                    return endSession(carried, settings)
                case .playing, .paused:
                    let phase: ClaimPhase = next == .paused ? .paused : .playing
                    if let media = result {
                        // Already paused by the dropped pause, and the new speech wants that.
                        state = .active(phase: phase, paused: media)
                        return keys ? [.claim(phase)] : []
                    }
                    return beginSession(carried: carried, settings, phase: phase)
                }
            default:
                break
            }
            return []

        case .active(let phase, let memory):
            switch event {
            case .loading, .playing:
                state = .active(phase: .playing, paused: memory)
                return keys ? [.updateClaim(.playing)] : []
            case .paused:
                state = .active(phase: .paused, paused: memory)
                return keys ? [.updateClaim(.paused)] : []
            case .ended:
                state = .settling(paused: memory)
                return [.schedule(.settle, after: Self.settleDelay)]
            case .settingsChanged(let old):
                return claimChange(old: old, new: settings, phase: phase)
            default:
                return []
            }

        case .settling(let memory):
            switch event {
            case .loading, .playing:
                state = .active(phase: .playing, paused: memory)
                return [.cancel(.settle)] + (keys ? [.updateClaim(.playing)] : [])
            case .paused:
                state = .active(phase: .paused, paused: memory)
                return [.cancel(.settle)] + (keys ? [.updateClaim(.paused)] : [])
            case .timerFired(.settle):
                return [.release] + endSession(memory, settings)
            case .settingsChanged(let old):
                return claimChange(old: old, new: settings, phase: .playing)
            default:
                return []
            }

        case .waitingToResume(let memory):
            switch event {
            case .loading, .playing:
                return [.cancel(.resume)] + beginSession(carried: memory, settings)
            case .timerFired(.resume):
                let token = takeToken()
                state = .resuming(memory, token: token)
                return [.resumeOther(memory, token: token)]
            default:
                return []
            }

        case .resuming(let memory, let token):
            switch event {
            case .resumeFinished(let finished) where finished == token:
                state = .inactive
                return []
            case .loading, .playing:
                state = .resumingThenStart(memory, token: token, phase: .playing)
                return [.cancelResume(token: token)]
            default:
                return []
            }

        case .resumingThenStart(let memory, let token, _):
            switch event {
            case .loading, .playing:
                state = .resumingThenStart(memory, token: token, phase: .playing)
            case .paused:
                state = .resumingThenStart(memory, token: token, phase: .paused)
            case .ended:
                state = .resumingThenStart(memory, token: token, phase: .ended)
            case .resumeFinished(let finished) where finished == token:
                guard case .resumingThenStart(_, _, let phase) = state else { return [] }
                switch phase {
                case .ended:
                    // The speech came and went, and the resume may have been cancelled before it sent play: the
                    // media is still owed a resume (the ownership check skips it if it is playing already).
                    return endSession(memory, settings)
                case .playing:
                    return beginSession(carried: memory, settings)
                case .paused:
                    return beginSession(carried: memory, settings, phase: .paused)
                }
            default:
                break
            }
            return []
        }
    }

    // MARK: Helpers

    private mutating func takeToken() -> Int {
        nextToken += 1
        return nextToken
    }

    /// Pauses other media first when that is on; claims straight away otherwise.
    private mutating func beginSession(carried: PausedMedia?, _ settings: MediaSessionSettings,
                                       phase: ClaimPhase = .playing) -> [MediaSessionEffect] {
        if settings.pauseOther == .on {
            let token = takeToken()
            state = .starting(phase: phase == .playing ? .playing : .paused, carried: carried, token: token,
                              claim: .notClaimed)
            let fallback: [MediaSessionEffect] = settings.mediaKeys == .on
                ? [.schedule(.claimFallback, after: Self.claimFallbackDelay)] : []
            return [.pauseOther(token: token)] + fallback
        }
        state = .active(phase: phase, paused: carried)
        return settings.mediaKeys == .on ? [.claim(phase)] : []
    }

    /// Starts the resume delay when cue-tip paused something, else forgets the session.
    private mutating func endSession(_ memory: PausedMedia?, _ settings: MediaSessionSettings) -> [MediaSessionEffect] {
        guard let memory else {
            state = .inactive
            return []
        }
        state = .waitingToResume(memory)
        return [.schedule(.resume, after: settings.resumeDelay.interval)]
    }

    private func claimChange(old: MediaSessionSettings, new: MediaSessionSettings,
                             phase: ClaimPhase) -> [MediaSessionEffect] {
        switch (old.mediaKeys, new.mediaKeys) {
        case (.off, .on): return [.claim(phase)]
        case (.on, .off): return [.release]
        default: return []
        }
    }

    private mutating func terminate() -> [MediaSessionEffect] {
        var effects: [MediaSessionEffect] = [.cancel(.settle), .cancel(.resume), .cancel(.claimFallback), .release]
        switch state {
        case .inactive:
            break
        case .starting(_, let carried, _, _), .abandoning(let carried, _, _):
            effects.append(.resumeAfterPendingPause(carried: carried))
        case .active(_, let paused), .settling(let paused):
            if let paused { effects.append(.resumeOtherNow(paused)) }
        case .waitingToResume(let paused):
            effects.append(.resumeOtherNow(paused))
        case .resuming(let paused, _), .resumingThenStart(let paused, _, _):
            effects.append(.awaitRunningResume(paused))
        }
        state = .inactive
        return effects
    }
}
