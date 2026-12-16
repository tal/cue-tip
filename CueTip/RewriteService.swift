import Foundation

@MainActor
final class RewriteService {
    private struct Job: Hashable {
        let id: UUID
        let mode: RewriteMode
    }

    private static let maxInFlight = 2

    private let store: QueueStore
    private var token: ObservationToken?
    private var waiting: [Job] = []
    private var running: [Job: Task<Void, Never>] = [:]

    init(store: QueueStore) {
        self.store = store
    }

    func start() {
        guard token == nil else { return }
        token = store.addObserver { [weak self] change in
            guard let self else { return }
            switch change {
            case .inserted(let id):
                // Items added with `RewriteChoice.skip` have no pending rewrite.
                if self.store.item(id)?.rewrites[.full]?.state == .pending { self.schedule(Job(id: id, mode: .full)) }
            case .removed(let id):
                self.drop(id)
            case .updated:
                break
            }
        }
    }

    func ensure(_ mode: RewriteMode, for id: UUID) {
        guard let item = store.item(id) else { return }
        switch item.rewrites[mode]?.state {
        case .pending, .ready:
            // A pending state with no job (e.g. seeded by the store) still needs scheduling.
            if item.rewrites[mode]?.state == .pending { schedule(Job(id: id, mode: mode)) }
        case .failed, nil:
            store.update(id) { $0.rewrites[mode] = .pending }
            schedule(Job(id: id, mode: mode))
        }
    }

    func cancelAll() {
        token?.cancel()
        token = nil
        waiting.removeAll()
        for task in running.values { task.cancel() }
        running.removeAll()
    }

    // MARK: - Scheduling

    private func schedule(_ job: Job) {
        guard running[job] == nil, !waiting.contains(job) else { return }
        waiting.append(job)
        pump()
    }

    private func pump() {
        while running.count < Self.maxInFlight, !waiting.isEmpty {
            let job = waiting.removeFirst()
            guard let item = store.item(job.id) else { continue }
            let original = item.original
            let control = SpeechModel.saved().outputControl
            running[job] = Task { [weak self] in
                let outcome: RewriteResult
                do {
                    outcome = .ready(try await HaikuRewrite.rewrite(original, mode: job.mode, control: control))
                } catch is CancellationError {
                    return
                } catch {
                    outcome = .failed(error.localizedDescription)
                }
                self?.finish(job, outcome)
            }
        }
    }

    private func finish(_ job: Job, _ outcome: RewriteResult) {
        running[job] = nil
        if store.item(job.id) != nil {
            store.update(job.id) { $0.rewrites[job.mode] = outcome }
        }
        pump()
    }

    private func drop(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        for (job, task) in running where job.id == id {
            task.cancel()
            running[job] = nil
        }
        pump()
    }
}
