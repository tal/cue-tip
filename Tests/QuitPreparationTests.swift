// From the repository root, run
// swiftc CueTip/QuitPreparation.swift Tests/QuitPreparationTests.swift -o /tmp/cue-tip-quit-tests && /tmp/cue-tip-quit-tests
import Foundation

/// Each case runs the way the quit that hung did: inside a main-queue block that then waits in a nested run loop,
/// as AppKit does after `.terminateLater`. That nested loop does not drain the main queue, so an end delivered
/// through the main queue or the main actor would never arrive.
@main
@MainActor
enum QuitPreparationTests {
    static func main() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                mainQueueIsNotDrainedHere()
                finishedWorkEndsTheWait()
                slowWorkEndsAtTheLimitOnce()
                print("Quit preparation tests passed")
                exit(0)
            }
        }
        CFRunLoopRun()
    }

    /// Spins the main run loop, as AppKit's wait does, until `done` or `seconds` have passed.
    static func wait(upTo seconds: TimeInterval, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.02, true)
        }
    }

    /// The condition the other cases depend on. Reported instead of enforced: it is the system's behaviour, not ours.
    static func mainQueueIsNotDrainedHere() {
        var ran = false
        DispatchQueue.main.async { MainActor.assumeIsolated { ran = true } }
        wait(upTo: 0.3) { ran }
        if ran { print("note: a nested run loop drained the main queue here, so these cases no longer cover the hang") }
    }

    static func finishedWorkEndsTheWait() {
        var ends: [QuitPreparation.End] = []
        QuitPreparation.run({ try? await Task.sleep(nanoseconds: 50_000_000) }, limit: 3) { ends.append($0) }
        precondition(ends.isEmpty, "the end must not arrive before the caller returns .terminateLater")
        wait(upTo: 2) { !ends.isEmpty }
        precondition(ends == [.finished], "finished work must end the wait, got \(ends)")
        // The limit timer was cancelled: nothing more arrives.
        wait(upTo: 0.2) { false }
        precondition(ends == [.finished])
    }

    static func slowWorkEndsAtTheLimitOnce() {
        var ends: [QuitPreparation.End] = []
        let started = Date()
        QuitPreparation.run({ try? await Task.sleep(nanoseconds: 3_000_000_000) }, limit: 0.2) { ends.append($0) }
        wait(upTo: 2) { !ends.isEmpty }
        let waited = Date().timeIntervalSince(started)
        precondition(ends == [.timedOut], "slow work must end at the limit, got \(ends)")
        // No upper bound, so a busy machine doesn't fail it: the work takes 3 s, so `.timedOut` already shows the
        // limit ended it.
        precondition(waited >= 0.2, "ended after \(waited) s, before the 0.2 s limit")
        // The work finishing later must not end it a second time.
        wait(upTo: 3.3) { false }
        precondition(ends == [.timedOut], "ended twice: \(ends)")
    }
}
