import Foundation

/// Cancels an observation. Not main-actor isolated so it can be released from anywhere.
final class ObservationToken {
    private let lock = NSLock()
    private var onCancel: (() -> Void)?

    init(_ onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    func cancel() {
        lock.lock()
        let action = onCancel
        onCancel = nil
        lock.unlock()
        action?()
    }

    deinit { cancel() }
}

/// Thread-safe handler table so tokens can unregister without touching the main actor.
private final class ObserverTable<Event>: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [(id: UInt64, handler: @MainActor (Event) -> Void)] = []
    private var nextID: UInt64 = 0

    func add(_ handler: @escaping @MainActor (Event) -> Void) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        nextID += 1
        handlers.append((nextID, handler))
        return nextID
    }

    func remove(_ id: UInt64) {
        lock.lock(); defer { lock.unlock() }
        handlers.removeAll { $0.id == id }
    }

    func snapshot() -> [(id: UInt64, handler: @MainActor (Event) -> Void)] {
        lock.lock(); defer { lock.unlock() }
        return handlers
    }

    func contains(_ id: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return handlers.contains { $0.id == id }
    }
}

@MainActor
final class QueueStore {
    enum Change: Equatable { case inserted(UUID), updated(UUID), removed(UUID) }

    private(set) var items: [QueueItem] = []
    private let observers = ObserverTable<Change>()

    init() {}

    var groups: [QueueGroup] {
        var order: [QueueGroupKey] = []
        var buckets: [QueueGroupKey: [QueueItem]] = [:]
        for item in items {
            let key: QueueGroupKey
            if item.source == .claudeCode, let sid = item.sessionID {
                key = .session(sid)
            } else {
                key = .other
            }
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }
        let groups: [QueueGroup] = order.map { key in
            // Newest first; stable for equal timestamps by preferring later insertions.
            let sorted = buckets[key, default: []].enumerated()
                .sorted { a, b in
                    if a.element.createdAt != b.element.createdAt { return a.element.createdAt > b.element.createdAt }
                    return a.offset > b.offset
                }
                .map(\.element)
            let title: String
            switch key {
            case .other: title = "Other"
            case .session: title = sorted.first?.projectName ?? "Claude Code"
            }
            return QueueGroup(key: key, title: title, items: sorted)
        }
        return groups.sorted { $0.newestAt > $1.newestAt }
    }

    func item(_ id: UUID) -> QueueItem? {
        items.first { $0.id == id }
    }

    /// What auto-advance opens next: the oldest `.unplayed` item, else the oldest `.paused` one. Skips `excluding`.
    func nextToAdvance(excluding excluded: UUID?) -> QueueItem? {
        // Oldest first; insertion order breaks ties.
        let candidates = items.enumerated()
            .filter { $0.element.id != excluded }
            .sorted { a, b in
                if a.element.createdAt != b.element.createdAt { return a.element.createdAt < b.element.createdAt }
                return a.offset < b.offset
            }
            .map(\.element)
        return candidates.first { $0.playState == .unplayed } ?? candidates.first { $0.playState == .paused }
    }

    @discardableResult
    func enqueue(source: ItemSource,
                 hook: ClaudeHook? = nil,
                 text: String,
                 sessionID: String? = nil,
                 projectDir: String? = nil,
                 createdAt: Date = Date()) -> QueueItem {
        let projectName: String?
        if let dir = projectDir, !dir.isEmpty {
            let last = URL(fileURLWithPath: ProjectPalette.projectRoot(of: dir)).lastPathComponent
            projectName = last.isEmpty ? nil : last
        } else {
            projectName = nil
        }
        let item = QueueItem(
            id: UUID(),
            source: source,
            hook: source == .claudeCode ? (hook ?? .stop) : nil,
            sessionID: sessionID,
            projectName: projectName,
            projectDir: (projectDir?.isEmpty ?? true) ? nil : projectDir,
            createdAt: createdAt,
            original: text,
            rewrites: [.full: .pending],
            selectedMode: .full,
            selectedVersion: .speakable,
            playState: .unplayed,
            fallbackMarker: .none,
            resumeOffset: nil,
            resumeSpokenText: nil
        )
        items.append(item)
        notify(.inserted(item.id))
        return item
    }

    func update(_ id: UUID, _ body: (inout QueueItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var copy = items[index]
        body(&copy)
        guard copy != items[index] else { return }
        items[index] = copy
        notify(.updated(id))
    }

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        notify(.removed(id))
    }

    func addObserver(_ handler: @escaping @MainActor (Change) -> Void) -> ObservationToken {
        let table = observers
        let id = table.add(handler)
        return ObservationToken { table.remove(id) }
    }

    private func notify(_ change: Change) {
        for entry in observers.snapshot() where observers.contains(entry.id) {
            entry.handler(change)
        }
    }
}
