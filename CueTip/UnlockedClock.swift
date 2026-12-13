import AppKit

/// The periods when the user could not see the screen. Kept apart from `UnlockedClock` so it has no system state.
struct AwayPeriods {
    enum Presence: Equatable {
        case here
        case away(since: Date)
    }

    private(set) var presence = Presence.here
    private var finished: [DateInterval] = []

    mutating func leave(at date: Date) {
        guard presence == .here else { return }
        presence = .away(since: date)
    }

    mutating func comeBack(at date: Date) {
        guard case .away(let start) = presence else { return }
        presence = .here
        if date > start { finished.append(DateInterval(start: start, end: date)) }
    }

    /// Time from `start` to `now`, less any time away.
    func timeHere(since start: Date, now: Date) -> TimeInterval {
        var away = finished.reduce(0) { $0 + Self.overlap($1.start, $1.end, with: start, now) }
        if case .away(let since) = presence { away += Self.overlap(since, now, with: start, now) }
        return now.timeIntervalSince(start) - away
    }

    private static func overlap(_ a: Date, _ b: Date, with start: Date, _ end: Date) -> TimeInterval {
        max(0, min(b, end).timeIntervalSince(max(a, start)))
    }
}

/// Measures time that passes only while the Mac is awake and its screen is unlocked.
@MainActor
final class UnlockedClock {
    private enum ScreenLock { case locked, unlocked }
    private enum Power { case awake, asleep }

    var onPresenceChange: (() -> Void)?

    private var periods = AwayPeriods()
    private var screenLock: ScreenLock
    /// Closing the lid can deliver the lock notification only after waking, so sleep has to pause the clock itself.
    private var power = Power.awake
    private var lockObservers: [NSObjectProtocol] = []
    private var powerObservers: [NSObjectProtocol] = []

    var presence: AwayPeriods.Presence { periods.presence }

    init() {
        screenLock = Self.currentScreenLock()
        updatePresence()

        let distributed = DistributedNotificationCenter.default()
        lockObservers = [
            distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.change { $0.screenLock = .locked } }
            },
            distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.change { $0.screenLock = .unlocked } }
            }
        ]
        let workspace = NSWorkspace.shared.notificationCenter
        powerObservers = [
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.change { $0.power = .asleep } }
            },
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.change {
                        $0.screenLock = Self.currentScreenLock()
                        $0.power = .awake
                    }
                }
            }
        ]
    }

    func shutdown() {
        for observer in lockObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        for observer in powerObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        lockObservers = []
        powerObservers = []
        onPresenceChange = nil
    }

    func elapsed(since start: Date, now: Date = Date()) -> TimeInterval {
        periods.timeHere(since: start, now: now)
    }

    private func change(_ apply: (UnlockedClock) -> Void) {
        let before = periods.presence
        apply(self)
        updatePresence()
        if periods.presence != before { onPresenceChange?() }
    }

    private func updatePresence() {
        switch (screenLock, power) {
        case (.unlocked, .awake): periods.comeBack(at: Date())
        case (.locked, _), (_, .asleep): periods.leave(at: Date())
        }
    }

    private static func currentScreenLock() -> ScreenLock {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Int == 1 ? .locked : .unlocked
    }
}
