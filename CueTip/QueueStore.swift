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

/// The history on disk: every item, as JSON, in Application Support.
struct HistoryFile: Sendable {
    let url: URL

    static var standard: HistoryFile {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let folder = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "by.tal.cue-tip", isDirectory: true)
        return HistoryFile(url: folder.appendingPathComponent("history.json"))
    }

    private struct Envelope: Codable {
        var version: Int
        var items: [QueueItem]
    }

    /// The saved items, or none if there is no file yet. A file that cannot be read or decoded is moved aside, not
    /// overwritten. Throws when it can be neither read nor moved aside: the caller must then not save over it.
    func load() throws -> [QueueItem] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(Envelope.self, from: data).items
        } catch {
            NSLog("cue-tip: history at %@ could not be read (%@); moving it aside", url.path, error.localizedDescription)
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: url, to: aside)
            return []
        }
    }

    func save(_ items: [QueueItem]) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Envelope(version: 1, items: items))
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("cue-tip: saving history to %@ failed: %@", url.path, error.localizedDescription)
        }
    }
}

@MainActor
final class QueueStore {
    enum Change: Equatable { case inserted(UUID), updated(UUID), removed(UUID) }

    private(set) var items: [QueueItem] = []
    /// Items loaded from disk at launch. Auto-advance never opens them and they get no response card.
    private(set) var restoredIDs: Set<UUID> = []
    private let observers = ObserverTable<Change>()
    private var history: HistoryFile?
    private var saveScheduled: DispatchWorkItem?
    private static let saveDelay: TimeInterval = 0.5

    /// `history` nil keeps everything in memory only.
    init(history: HistoryFile? = nil) {
        self.history = history
        guard let history else { return }
        do {
            items = try history.load().map(Self.restored)
        } catch {
            // The file is still there and could be fine: keep this session in memory rather than save over it.
            NSLog("cue-tip: history at %@ left untouched, not saving this session: %@", history.url.path, error.localizedDescription)
            self.history = nil
            return
        }
        restoredIDs = Set(items.map(\.id))
    }

    /// Nothing is playing at launch, and no rewrite job survived the quit.
    private static func restored(_ item: QueueItem) -> QueueItem {
        var item = item
        if item.playState == .playing { item.playState = .paused }
        for (mode, result) in item.rewrites where result.state == .pending {
            item.rewrites[mode] = .failed("Stopped when cue-tip quit")
        }
        return item
    }

    /// Writes any pending change now. Call at quit.
    func flush() {
        guard let pending = saveScheduled else { return }
        pending.cancel()
        saveScheduled = nil
        history?.save(items)
    }

    private func scheduleSave() {
        guard history != nil, saveScheduled == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveScheduled = nil
                self.history?.save(self.items)
            }
        }
        saveScheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    /// Every item, newest first; insertion order breaks ties.
    var newestFirst: [QueueItem] {
        items.enumerated()
            .sorted { a, b in
                if a.element.createdAt != b.element.createdAt { return a.element.createdAt > b.element.createdAt }
                return a.offset > b.offset
            }
            .map(\.element)
    }

    var groups: [QueueGroup] {
        var order: [QueueGroupKey] = []
        var buckets: [QueueGroupKey: [QueueItem]] = [:]
        for item in items {
            let key: QueueGroupKey
            if item.source.origin == .agent, let sid = item.sessionID {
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
            case .session: title = sorted.first?.projectName ?? (sorted.first?.source == .codex ? "Codex" : "Claude Code")
            }
            return QueueGroup(key: key, title: title, items: sorted)
        }
        return groups.sorted { $0.newestAt > $1.newestAt }
    }

    func item(_ id: UUID) -> QueueItem? {
        items.first { $0.id == id }
    }

    /// What auto-advance opens next: the oldest `.unplayed` item, else the oldest `.paused` one, from this launch.
    /// Skips `excluding`.
    func nextToAdvance(excluding excluded: UUID?) -> QueueItem? {
        // Oldest first; insertion order breaks ties.
        let candidates = items.enumerated()
            .filter { $0.element.id != excluded && !restoredIDs.contains($0.element.id) }
            .sorted { a, b in
                if a.element.createdAt != b.element.createdAt { return a.element.createdAt < b.element.createdAt }
                return a.offset < b.offset
            }
            .map(\.element)
        return candidates.first { $0.playState == .unplayed } ?? candidates.first { $0.playState == .paused }
    }

    @discardableResult
    func enqueue(source: ItemSource,
                 hook: AgentHook? = nil,
                 title: String? = nil,
                 text: String,
                 sessionID: String? = nil,
                 projectDir: String? = nil,
                 createdAt: Date = Date(),
                 rewrite: RewriteChoice = .rewrite) -> QueueItem {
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
            hook: source.origin == .agent ? (hook ?? .stop) : nil,
            sessionID: sessionID,
            title: title,
            projectName: projectName,
            projectDir: (projectDir?.isEmpty ?? true) ? nil : projectDir,
            createdAt: createdAt,
            original: text,
            rewrites: rewrite == .rewrite ? [.full: .pending] : [:],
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
        restoredIDs.remove(id)
        notify(.removed(id))
    }

    func addObserver(_ handler: @escaping @MainActor (Change) -> Void) -> ObservationToken {
        let table = observers
        let id = table.add(handler)
        return ObservationToken { table.remove(id) }
    }

    private func notify(_ change: Change) {
        scheduleSave()
        for entry in observers.snapshot() where observers.contains(entry.id) {
            entry.handler(change)
        }
    }
}
