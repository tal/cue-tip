// From the repository root, run
// swiftc CueTip/{MediaSettings,NowPlayingSnapshot,MediaSessionMachine}.swift Tests/MediaSessionTests.swift -o /tmp/cue-tip-media-tests && /tmp/cue-tip-media-tests
import Foundation

@main
enum MediaSessionTests {
    static let ownPID: Int32 = 100
    static let ownBundle = "by.tal.cue-tip"
    static let spotify = NowPlayingSnapshot(bundleIdentifier: "com.spotify.client", parentApplicationBundleIdentifier: nil,
                                            processIdentifier: 200, playing: true, title: "Song",
                                            elapsedTime: 40, elapsedTimeNow: 41, timestamp: "t1")
    /// What cue-tip remembers: the snapshot read after the pause (paused, position frozen).
    static let memory = PausedMedia(NowPlayingSnapshot(bundleIdentifier: "com.spotify.client",
        parentApplicationBundleIdentifier: nil, processIdentifier: 200, playing: false, title: "Song",
        elapsedTime: 40, elapsedTimeNow: 40, timestamp: "t1"))
    static let defaults = MediaSessionSettings(mediaKeys: .on, pauseOther: .on, resumeDelay: .seconds1)

    static func main() {
        parsing()
        pauseDecision()
        resumeDecision()
        pauseConfirmation()
        fullSession()
        autoAdvance()
        pauseMidItem()
        newSpeechDuringDelay()
        loadingDuringDelay()
        endedBeforePauseFinished()
        staleToken()
        mediaKeysOff()
        pauseOtherOff()
        cancelBeforePause()
        pauseLandingAfterEnd()
        claimFallback()
        cancelledResume()
        terminate()
        settingsEnums()
        print("Media session tests passed")
    }

    // MARK: Parsing

    static func parsing() {
        precondition(NowPlayingSnapshot.read(Data("null\n".utf8)) == .nothingPlaying)
        let full = """
        {"bundleIdentifier":"com.spotify.client","processIdentifier":200,"playing":true,"title":"Song",
         "artist":"Band","elapsedTime":40.5,"elapsedTimeNow":41.25,"duration":200,"timestamp":"2026-12-20T10:00:00Z",
         "supportedCommands":[0,1,2],"playbackRate":1,"contentItemIdentifier":"item-9"}
        """
        guard case .media(let snapshot) = NowPlayingSnapshot.read(Data(full.utf8)) else { preconditionFailure("full") }
        precondition(snapshot.bundleIdentifier == "com.spotify.client")
        precondition(snapshot.processIdentifier == 200 && snapshot.playing && snapshot.title == "Song")
        precondition(snapshot.contentItemIdentifier == "item-9" && snapshot.timestamp == "2026-12-20T10:00:00Z")
        precondition(snapshot.elapsed == 41.25 && snapshot.parentApplicationBundleIdentifier == nil)

        let noTitle = #"{"bundleIdentifier":"org.videolan.vlc","processIdentifier":3,"playing":false}"#
        guard case .media(let untitled) = NowPlayingSnapshot.read(Data(noTitle.utf8)) else { preconditionFailure("title") }
        precondition(untitled.title == nil && untitled.elapsed == nil)

        // An identifier of an unexpected type reads as absent; the rest still decodes.
        let odd = #"{"processIdentifier":3,"playing":false,"contentItemIdentifier":["x"],"timestamp":12.5}"#
        guard case .media(let oddSnapshot) = NowPlayingSnapshot.read(Data(odd.utf8)) else { preconditionFailure("odd") }
        precondition(oddSnapshot.contentItemIdentifier == nil && oddSnapshot.timestamp == "12.5")

        for bad in [#"{"processIdentifier":3}"#, #"{"playing":true}"#, "", "  \n", "not json", "[1,2]"] {
            precondition(NowPlayingSnapshot.read(Data(bad.utf8)) == .unreadable, "expected unreadable: \(bad)")
        }
    }

    // MARK: Decisions

    /// A paused app's snapshot: the raw position is frozen, so `elapsedTimeNow` equals it.
    static func snapshot(pid: Int32 = 200, bundle: String? = "com.spotify.client", parent: String? = nil,
                         playing: Bool, title: String? = "Song", id: String? = nil, position: Double? = 40,
                         timestamp: String? = "t1") -> NowPlayingSnapshot {
        NowPlayingSnapshot(bundleIdentifier: bundle, parentApplicationBundleIdentifier: parent, processIdentifier: pid,
                           playing: playing, title: title, contentItemIdentifier: id, elapsedTime: position,
                           elapsedTimeNow: position, timestamp: timestamp)
    }

    static func pause(_ read: SnapshotRead) -> PauseDecision {
        PauseDecision.decide(read, ownPID: ownPID, ownBundleID: ownBundle)
    }

    static func pauseDecision() {
        precondition(pause(.media(spotify)) == .pause(spotify))
        precondition(pause(.media(snapshot(playing: false))) == .leaveAlone)
        precondition(pause(.media(snapshot(pid: ownPID, playing: true))) == .leaveAlone)
        precondition(pause(.media(snapshot(pid: 9, bundle: ownBundle, playing: true))) == .leaveAlone)
        precondition(pause(.nothingPlaying) == .leaveAlone)
        precondition(pause(.unreadable) == .leaveAlone)
    }

    /// The post-pause snapshot is what resume compares against.
    static let afterPause = memory

    static func resume(_ read: SnapshotRead) -> ResumeDecision {
        resume(afterPause, read)
    }

    static func resume(_ paused: PausedMedia, _ read: SnapshotRead) -> ResumeDecision {
        ResumeDecision.decide(paused, read, ownPID: ownPID, ownBundleID: ownBundle)
    }

    static func resumeDecision() {
        // Same app, paused, same title, frozen position (within the 1 s tolerance).
        precondition(resume(.media(snapshot(playing: false))) == .resume)
        precondition(resume(.media(snapshot(playing: false, position: 40.9))) == .resume)
        precondition(resume(.media(snapshot(playing: true))) == .notPaused)
        precondition(resume(.media(snapshot(pid: 201, playing: false))) == .notTheSameApp)
        precondition(resume(.media(snapshot(bundle: "com.apple.Music", playing: false))) == .notTheSameApp)
        precondition(resume(.media(snapshot(parent: "com.apple.Safari", playing: false))) == .notTheSameApp)
        precondition(resume(.media(snapshot(pid: ownPID, bundle: ownBundle, playing: false))) == .ownClaimStillShowing)
        precondition(resume(.nothingPlaying) == .nothingPlaying)
        precondition(resume(.unreadable) == .unreadable)

        // The user played it for a moment and paused again: the position moved by more than rounding (the old 3 s
        // tolerance accepted 2 s).
        precondition(resume(.media(snapshot(playing: false, position: 42))) == .userMovedIt)
        precondition(resume(.media(snapshot(playing: false, position: 38))) == .userMovedIt)
        // A different title with no item identifiers.
        precondition(resume(.media(snapshot(playing: false, title: "Other Song"))) == .userMovedIt)

        // Identity prefers the item identifier: a livestream's title changing while paused is not the user.
        let live = PausedMedia(snapshot(playing: false, title: "Live: part 1", id: "stream-1"))
        precondition(resume(live, .media(snapshot(playing: false, title: "Live: part 2", id: "stream-1"))) == .resume)
        precondition(resume(live, .media(snapshot(playing: false, title: "Live: part 1", id: "stream-2"))) == .userMovedIt)
        // One side without an identifier falls back to the title.
        precondition(resume(live, .media(snapshot(playing: false, title: "Live: part 1"))) == .resume)
        precondition(resume(live, .media(snapshot(playing: false, title: "Live: part 2"))) == .userMovedIt)
        // A title that appears or vanishes is ambiguous.
        precondition(resume(.media(snapshot(playing: false, title: nil))) == .ambiguous)

        // A missing position no longer bypasses the check: the timestamp stands in for it.
        let noPosition = PausedMedia(snapshot(playing: false, position: nil))
        precondition(resume(noPosition, .media(snapshot(playing: false, position: nil))) == .resume)
        precondition(resume(noPosition, .media(snapshot(playing: false, position: nil, timestamp: "t2"))) == .userMovedIt)
        precondition(resume(.media(snapshot(playing: false, position: nil))) == .resume)
        precondition(resume(.media(snapshot(playing: false, position: nil, timestamp: "t2"))) == .userMovedIt)
        // Neither a position nor a timestamp on either side: nothing proves it, so no resume.
        let blank = PausedMedia(snapshot(playing: false, title: nil, position: nil, timestamp: nil))
        precondition(resume(blank, .media(snapshot(playing: false, title: nil, position: nil, timestamp: nil))) == .ambiguous)
        precondition(resume(.media(snapshot(playing: false, position: nil, timestamp: nil))) == .ambiguous)
        // The raw position decides, not the clock-extrapolated one.
        let extrapolated = NowPlayingSnapshot(bundleIdentifier: "com.spotify.client", parentApplicationBundleIdentifier: nil,
                                              processIdentifier: 200, playing: false, title: "Song",
                                              elapsedTime: 40, elapsedTimeNow: 400, timestamp: "t1")
        precondition(resume(.media(extrapolated)) == .resume)
    }

    static func pauseConfirmation() {
        let before = spotify
        precondition(PauseConfirmation.decide(before: before, .media(snapshot(playing: false, position: 41.2)))
            == .confirmed(PausedMedia(snapshot(playing: false, position: 41.2))))
        precondition(PauseConfirmation.decide(before: before, .media(spotify)) == .stillPlaying)
        precondition(PauseConfirmation.decide(before: before, .media(snapshot(pid: 7, playing: false))) == .notConfirmed)
        precondition(PauseConfirmation.decide(before: before, .nothingPlaying) == .notConfirmed)
        precondition(PauseConfirmation.decide(before: before, .unreadable) == .notConfirmed)
    }

    // MARK: Machine

    static let fallback: MediaSessionEffect = .schedule(.claimFallback, after: 1.5)

    static func expect(_ machine: inout MediaSessionMachine, _ event: MediaSessionEvent,
                       _ effects: [MediaSessionEffect], settings: MediaSessionSettings = defaults,
                       line: Int = #line) {
        let got = machine.handle(event, settings: settings)
        precondition(got == effects, "line \(line): \(event) gave \(got), expected \(effects)")
    }

    static func fullSession() {
        for ending in ["stop", "skip", "failure", "natural finish"] {
            var m = MediaSessionMachine()
            // The pause starts as soon as the item is loading, before any audio.
            expect(&m, .loading, [.pauseOther(token: 1), fallback])
            expect(&m, .pauseFinished(token: 1, memory), [.cancel(.claimFallback), .claim(.playing)])
            precondition(m.state == .active(phase: .playing, paused: memory), ending)
            expect(&m, .playing, [.updateClaim(.playing)])
            expect(&m, .ended, [.schedule(.settle, after: 0.5)])
            expect(&m, .timerFired(.settle), [.release, .schedule(.resume, after: 1)])
            expect(&m, .timerFired(.resume), [.resumeOther(memory, token: 2)])
            expect(&m, .resumeFinished(token: 2), [])
            precondition(m.state == .inactive)
        }
        // Nothing was paused: the session ends without a resume.
        var m = MediaSessionMachine()
        _ = m.handle(.loading, settings: defaults)
        expect(&m, .pauseFinished(token: 1, nil), [.cancel(.claimFallback), .claim(.playing)])
        expect(&m, .ended, [.schedule(.settle, after: 0.5)])
        expect(&m, .timerFired(.settle), [.release])
        precondition(m.state == .inactive)
    }

    static func active() -> MediaSessionMachine {
        var m = MediaSessionMachine()
        _ = m.handle(.loading, settings: defaults)
        _ = m.handle(.pauseFinished(token: 1, memory), settings: defaults)
        _ = m.handle(.playing, settings: defaults)
        return m
    }

    static func autoAdvance() {
        var m = active()
        expect(&m, .ended, [.schedule(.settle, after: 0.5)])
        expect(&m, .loading, [.cancel(.settle), .updateClaim(.playing)])
        expect(&m, .playing, [.updateClaim(.playing)])
        precondition(m.state == .active(phase: .playing, paused: memory))
        // A stale settle timer after the chain continued does nothing.
        expect(&m, .timerFired(.settle), [])
    }

    static func pauseMidItem() {
        var m = active()
        expect(&m, .paused, [.updateClaim(.paused)])
        precondition(m.state == .active(phase: .paused, paused: memory))
        expect(&m, .playing, [.updateClaim(.playing)])
    }

    static func waiting() -> MediaSessionMachine {
        var m = active()
        _ = m.handle(.ended, settings: defaults)
        _ = m.handle(.timerFired(.settle), settings: defaults)
        precondition(m.state == .waitingToResume(memory))
        return m
    }

    static func newSpeechDuringDelay() {
        // Loading during the delay cancels the resume and starts the next session's pause at once.
        var m = waiting()
        expect(&m, .loading, [.cancel(.resume), .pauseOther(token: 2), fallback])
        expect(&m, .pauseFinished(token: 2, nil), [.cancel(.claimFallback), .claim(.playing)])
        precondition(m.state == .active(phase: .playing, paused: memory))

        // While the resume is already running, new speech cancels it (no play under the speech) and the new session
        // waits for it to finish, so its pause can't run before the resume has had its say.
        var r = waiting()
        expect(&r, .timerFired(.resume), [.resumeOther(memory, token: 2)])
        expect(&r, .loading, [.cancelResume(token: 2)])
        expect(&r, .playing, [])
        precondition(r.state == .resumingThenStart(memory, token: 2, phase: .playing))
        expect(&r, .resumeFinished(token: 7), [])
        expect(&r, .resumeFinished(token: 2), [.pauseOther(token: 3), fallback])
        expect(&r, .pauseFinished(token: 3, memory), [.cancel(.claimFallback), .claim(.playing)])
        precondition(r.state == .active(phase: .playing, paused: memory))

        // Paused by the user while waiting: claimed as paused once the pause is done.
        var p = waiting()
        _ = p.handle(.timerFired(.resume), settings: defaults)
        _ = p.handle(.playing, settings: defaults)
        expect(&p, .paused, [])
        expect(&p, .resumeFinished(token: 2), [.pauseOther(token: 3), fallback])
        expect(&p, .pauseFinished(token: 3, nil), [.cancel(.claimFallback), .claim(.paused)])
        precondition(p.state == .active(phase: .paused, paused: memory))

        // Pause-other off: claims as soon as the resume is done.
        let noPause = MediaSessionSettings(mediaKeys: .on, pauseOther: .off, resumeDelay: .seconds1)
        var n = waiting()
        _ = n.handle(.timerFired(.resume), settings: noPause)
        expect(&n, .playing, [.cancelResume(token: 2)], settings: noPause)
        expect(&n, .resumeFinished(token: 2), [.claim(.playing)], settings: noPause)

        // The new speech ended before the resume finished. The resume may have been cancelled before it sent play,
        // so the media is still owed one: the delay starts again (the ownership check skips it if it is playing).
        var e = waiting()
        _ = e.handle(.timerFired(.resume), settings: defaults)
        _ = e.handle(.loading, settings: defaults)
        expect(&e, .ended, [])
        expect(&e, .resumeFinished(token: 2), [.schedule(.resume, after: 1)])
        precondition(e.state == .waitingToResume(memory))
    }

    static func loadingDuringDelay() {
        // No separate holding state any more: loading starts the next session, and its end starts the delay again.
        var m = waiting()
        expect(&m, .loading, [.cancel(.resume), .pauseOther(token: 2), fallback])
        expect(&m, .ended, [.schedule(.settle, after: 0.5)])
        expect(&m, .pauseFinished(token: 2, nil), [.cancel(.claimFallback)])
        precondition(m.state == .settling(paused: memory))
        expect(&m, .timerFired(.settle), [.release, .schedule(.resume, after: 1)])
    }

    static func endedBeforePauseFinished() {
        // Loading failed before the pause came back: the settle window passes, and the pause is cancelled.
        var m = MediaSessionMachine()
        expect(&m, .loading, [.pauseOther(token: 1), fallback])
        expect(&m, .ended, [.schedule(.settle, after: 0.5)])
        expect(&m, .pauseFinished(token: 1, memory), [.cancel(.claimFallback)])
        precondition(m.state == .settling(paused: memory))
        expect(&m, .timerFired(.settle), [.release, .schedule(.resume, after: 1)])
        precondition(m.state == .waitingToResume(memory))

        // Paused before the query finished: claimed as paused.
        var p = MediaSessionMachine()
        _ = p.handle(.loading, settings: defaults)
        expect(&p, .paused, [])
        expect(&p, .pauseFinished(token: 1, nil), [.cancel(.claimFallback), .claim(.paused)])

        // An auto-advance gap (ended, then loading) inside the settle window keeps the pause alive.
        var g = MediaSessionMachine()
        _ = g.handle(.loading, settings: defaults)
        _ = g.handle(.ended, settings: defaults)
        expect(&g, .loading, [.cancel(.settle)])
        expect(&g, .timerFired(.settle), [])
        expect(&g, .pauseFinished(token: 1, memory), [.cancel(.claimFallback), .claim(.playing)])
    }

    /// The session ends before the pause is sent: the pause is cancelled, and nothing is paused or resumed.
    static func cancelBeforePause() {
        var m = MediaSessionMachine()
        _ = m.handle(.loading, settings: defaults)
        expect(&m, .ended, [.schedule(.settle, after: 0.5)])
        expect(&m, .timerFired(.settle), [.cancelPause(token: 1), .cancel(.claimFallback)])
        precondition(m.state == .abandoning(carried: nil, token: 1, next: .ended))
        // The pause was cancelled before it sent anything.
        expect(&m, .pauseFinished(token: 1, nil), [])
        precondition(m.state == .inactive)

        // Carried memory from an earlier session still gets its delayed resume.
        var c = waiting()
        _ = c.handle(.loading, settings: defaults)
        _ = c.handle(.ended, settings: defaults)
        _ = c.handle(.timerFired(.settle), settings: defaults)
        expect(&c, .pauseFinished(token: 2, nil), [.schedule(.resume, after: 1)])

        // New speech arrives while the cancelled pause is still winding down: a fresh pause, after the old one.
        var n = MediaSessionMachine()
        _ = n.handle(.loading, settings: defaults)
        _ = n.handle(.ended, settings: defaults)
        _ = n.handle(.timerFired(.settle), settings: defaults)
        expect(&n, .loading, [])
        expect(&n, .pauseFinished(token: 1, nil), [.pauseOther(token: 2), fallback])
        expect(&n, .pauseFinished(token: 2, memory), [.cancel(.claimFallback), .claim(.playing)])
    }

    /// The pause was already sent when the session ended: the other app is handed back right away.
    static func pauseLandingAfterEnd() {
        var m = MediaSessionMachine()
        _ = m.handle(.loading, settings: defaults)
        _ = m.handle(.ended, settings: defaults)
        _ = m.handle(.timerFired(.settle), settings: defaults)
        expect(&m, .pauseFinished(token: 1, memory), [.resumeOther(memory, token: 2)])
        precondition(m.state == .resuming(memory, token: 2))
        expect(&m, .resumeFinished(token: 2), [])
        precondition(m.state == .inactive)

        // New speech meanwhile wants the other app paused anyway: adopt the pause, no resume, no second pause.
        var n = MediaSessionMachine()
        _ = n.handle(.loading, settings: defaults)
        _ = n.handle(.ended, settings: defaults)
        _ = n.handle(.timerFired(.settle), settings: defaults)
        _ = n.handle(.loading, settings: defaults)
        expect(&n, .pauseFinished(token: 1, memory), [.claim(.playing)])
        precondition(n.state == .active(phase: .playing, paused: memory))

        // A pause that lands after the settle timer but before it fired: the settle path resumes after the delay.
        var s = MediaSessionMachine()
        _ = s.handle(.loading, settings: defaults)
        _ = s.handle(.ended, settings: defaults)
        _ = s.handle(.pauseFinished(token: 1, memory), settings: defaults)
        expect(&s, .timerFired(.settle), [.release, .schedule(.resume, after: 1)])
    }

    /// If the pause is slow the media keys are claimed anyway, after a bound.
    static func claimFallback() {
        var m = MediaSessionMachine()
        expect(&m, .loading, [.pauseOther(token: 1), fallback])
        expect(&m, .timerFired(.claimFallback), [.claim(.playing)])
        expect(&m, .paused, [.updateClaim(.paused)])
        // The claim is already there when the pause comes back.
        expect(&m, .pauseFinished(token: 1, memory), [.cancel(.claimFallback)])
        precondition(m.state == .active(phase: .paused, paused: memory))

        // Ended with the early claim: abandoning releases it.
        var e = MediaSessionMachine()
        _ = e.handle(.loading, settings: defaults)
        _ = e.handle(.timerFired(.claimFallback), settings: defaults)
        _ = e.handle(.ended, settings: defaults)
        expect(&e, .timerFired(.settle), [.cancelPause(token: 1), .cancel(.claimFallback), .release])

        // Media keys off: no fallback timer, no claim.
        let off = MediaSessionSettings(mediaKeys: .off, pauseOther: .on, resumeDelay: .seconds1)
        var k = MediaSessionMachine()
        expect(&k, .loading, [.pauseOther(token: 1)], settings: off)
        expect(&k, .timerFired(.claimFallback), [], settings: off)
    }

    /// A resume cancelled by new speech keeps its memory for the new session.
    static func cancelledResume() {
        var m = waiting()
        _ = m.handle(.timerFired(.resume), settings: defaults)
        expect(&m, .loading, [.cancelResume(token: 2)])
        // It finished (cancelled or not): the new session starts with the memory carried.
        expect(&m, .resumeFinished(token: 2), [.pauseOther(token: 3), fallback])
        precondition(m.state == .starting(phase: .playing, carried: memory, token: 3, claim: .notClaimed))
        // Nothing playing to pause: the carried memory stays for the end of the session.
        expect(&m, .pauseFinished(token: 3, nil), [.cancel(.claimFallback), .claim(.playing)])
        precondition(m.state == .active(phase: .playing, paused: memory))
    }

    static func staleToken() {
        var m = MediaSessionMachine()
        _ = m.handle(.loading, settings: defaults)
        expect(&m, .pauseFinished(token: 7, memory), [])
        precondition(m.state == .starting(phase: .playing, carried: nil, token: 1, claim: .notClaimed))

        var r = waiting()
        _ = r.handle(.timerFired(.resume), settings: defaults)
        expect(&r, .resumeFinished(token: 1), [])
        precondition(r.state == .resuming(memory, token: 2))
    }

    static func mediaKeysOff() {
        let off = MediaSessionSettings(mediaKeys: .off, pauseOther: .on, resumeDelay: .seconds2)
        var m = MediaSessionMachine()
        expect(&m, .loading, [.pauseOther(token: 1)], settings: off)
        expect(&m, .pauseFinished(token: 1, memory), [.cancel(.claimFallback)], settings: off)
        expect(&m, .paused, [], settings: off)
        expect(&m, .settingsChanged(old: off), [.claim(.paused)], settings: defaults)
        expect(&m, .settingsChanged(old: defaults), [.release], settings: off)
        expect(&m, .ended, [.schedule(.settle, after: 0.5)], settings: off)
        expect(&m, .timerFired(.settle), [.release, .schedule(.resume, after: 2)], settings: off)
        expect(&m, .timerFired(.resume), [.resumeOther(memory, token: 2)], settings: off)
    }

    static func pauseOtherOff() {
        let off = MediaSessionSettings(mediaKeys: .on, pauseOther: .off, resumeDelay: .immediately)
        var m = MediaSessionMachine()
        expect(&m, .loading, [.claim(.playing)], settings: off)
        expect(&m, .ended, [.schedule(.settle, after: 0.5)], settings: off)
        expect(&m, .timerFired(.settle), [.release], settings: off)

        // Memory from an earlier session is still resumed.
        var w = waiting()
        expect(&w, .loading, [.cancel(.resume), .claim(.playing)], settings: off)
        precondition(w.state == .active(phase: .playing, paused: memory))
        _ = w.handle(.ended, settings: off)
        expect(&w, .timerFired(.settle), [.release, .schedule(.resume, after: 0)], settings: off)
    }

    static func terminate() {
        let base: [MediaSessionEffect] = [.cancel(.settle), .cancel(.resume), .cancel(.claimFallback), .release]
        var m = active()
        expect(&m, .terminate, base + [.resumeOtherNow(memory)])
        precondition(m.state == .inactive)

        var i = MediaSessionMachine()
        expect(&i, .terminate, base)

        var w = waiting()
        expect(&w, .terminate, base + [.resumeOtherNow(memory)])

        // A pause still in flight is cancelled and waited for, then resumed.
        var s = MediaSessionMachine()
        _ = s.handle(.loading, settings: defaults)
        expect(&s, .terminate, base + [.resumeAfterPendingPause(carried: nil)])
        precondition(s.state == .inactive)
        expect(&s, .pauseFinished(token: 1, memory), [])

        // Carried memory from an earlier session goes along.
        var c = waiting()
        _ = c.handle(.loading, settings: defaults)
        expect(&c, .terminate, base + [.resumeAfterPendingPause(carried: memory)])

        // An abandoned pause is the same.
        var a = MediaSessionMachine()
        _ = a.handle(.loading, settings: defaults)
        _ = a.handle(.ended, settings: defaults)
        _ = a.handle(.timerFired(.settle), settings: defaults)
        expect(&a, .terminate, base + [.resumeAfterPendingPause(carried: nil)])

        // A resume in flight is awaited, never joined by a second one, with or without new speech on top.
        var t = waiting()
        _ = t.handle(.timerFired(.resume), settings: defaults)
        expect(&t, .terminate, base + [.awaitRunningResume(memory)])
        var u = waiting()
        _ = u.handle(.timerFired(.resume), settings: defaults)
        _ = u.handle(.loading, settings: defaults)
        expect(&u, .terminate, base + [.awaitRunningResume(memory)])
        precondition(u.state == .inactive)
        expect(&u, .resumeFinished(token: 2), [])
    }

    // MARK: Settings

    static func settingsEnums() {
        for value in MediaKeyControl.allCases { precondition(MediaKeyControl(rawValue: value.rawValue) == value) }
        for value in PauseOtherMedia.allCases { precondition(PauseOtherMedia(rawValue: value.rawValue) == value) }
        for value in ResumeOtherMediaDelay.allCases {
            precondition(ResumeOtherMediaDelay(rawValue: value.rawValue) == value)
        }
        precondition(ResumeOtherMediaDelay.defaultValue.interval == 1)

        let suite = "cue-tip.media-tests.\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: suite) else { preconditionFailure("suite") }
        defer { store.removePersistentDomain(forName: suite) }
        store.set("garbage", forKey: MediaKeyControl.defaultsKey)
        store.set("garbage", forKey: PauseOtherMedia.defaultsKey)
        store.set("7s", forKey: ResumeOtherMediaDelay.defaultsKey)
        precondition(MediaKeyControl.saved(in: store) == .on)
        precondition(PauseOtherMedia.saved(in: store) == .on)
        precondition(ResumeOtherMediaDelay.saved(in: store) == .seconds1)
        store.set("off", forKey: MediaKeyControl.defaultsKey)
        store.set("5s", forKey: ResumeOtherMediaDelay.defaultsKey)
        precondition(MediaKeyControl.saved(in: store) == .off)
        precondition(ResumeOtherMediaDelay.saved(in: store) == .seconds5)
    }
}
