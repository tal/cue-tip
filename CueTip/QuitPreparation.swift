import Foundation

/// Work that must finish before the app quits, run off the main thread under a time limit.
///
/// The end is delivered through the main run loop (a run-loop block and a run-loop timer), never through the main
/// dispatch queue or the main actor. AppKit waits for a `.terminateLater` reply in a nested run loop, and when
/// `terminate(_:)` was called from a main-queue block (a signal source, `DispatchQueue.main.async`, a main-actor
/// task) that nested loop does not drain the main queue. Anything sent there never arrives, and the app can no
/// longer quit.
@MainActor
final class QuitPreparation {
    enum End: Equatable { case finished, timedOut }

    private var onEnd: (@MainActor (End) -> Void)?
    private var limitTimer: Timer?

    private init(onEnd: @escaping @MainActor (End) -> Void) {
        self.onEnd = onEnd
    }

    /// Runs `work` and calls `onEnd` once, on the main thread: when the work finishes, or after `limit` seconds if it
    /// has not (the work is then left running).
    static func run(_ work: @escaping @Sendable () async -> Void, limit: TimeInterval,
                    onEnd: @escaping @MainActor (End) -> Void) {
        let preparation = QuitPreparation(onEnd: onEnd)
        let timer = Timer(timeInterval: limit, repeats: false) { _ in
            MainActor.assumeIsolated { preparation.end(.timedOut) }
        }
        RunLoop.main.add(timer, forMode: .common)
        preparation.limitTimer = timer
        Task.detached {
            await work()
            let mainLoop = CFRunLoopGetMain()
            CFRunLoopPerformBlock(mainLoop, CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { preparation.end(.finished) }
            }
            CFRunLoopWakeUp(mainLoop)
        }
    }

    private func end(_ end: End) {
        guard let onEnd else { return }
        self.onEnd = nil
        limitTimer?.invalidate()
        limitTimer = nil
        onEnd(end)
    }
}
