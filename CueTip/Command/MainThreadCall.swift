import Foundation
import os

/// Runs work on the main thread for a caller on another thread, which waits a limited time for the answer.
enum MainThreadCall {
    enum Outcome<Answer: Sendable>: Sendable {
        case answered(Answer)
        /// The main thread was busy, and the work will not be done.
        case notStarted
        /// The work was started, and will be done after all.
        case unfinished
    }

    private enum Progress<Answer: Sendable>: Sendable { case waiting, started, answered(Answer), abandoned }

    /// `startLimit` is how long the work may wait for its turn. Once started, it gets `finishLimit` more.
    static func run<Answer: Sendable>(startLimit: TimeInterval, finishLimit: TimeInterval,
                                      _ work: @escaping @MainActor @Sendable () -> Answer) -> Outcome<Answer> {
        let progress = OSAllocatedUnfairLock(initialState: Progress<Answer>.waiting)
        /// Either the work starts or the caller gives up on it, whichever is first.
        @Sendable func leaveWaiting(for next: Progress<Answer>) -> Bool {
            progress.withLock {
                guard case .waiting = $0 else { return false }
                $0 = next
                return true
            }
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            guard leaveWaiting(for: .started) else { return }
            let answer = MainActor.assumeIsolated { work() }
            progress.withLock { $0 = .answered(answer) }
            done.signal()
        }
        if done.wait(timeout: .now() + startLimit) == .timedOut {
            if leaveWaiting(for: .abandoned) { return .notStarted }
            _ = done.wait(timeout: .now() + finishLimit)
        }
        if case .answered(let answer) = progress.withLock({ $0 }) { return .answered(answer) }
        return .unfinished
    }
}
