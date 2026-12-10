import Foundation

enum PlaybackStatus: Equatable {
    case idle
    case loading(UUID)
    case playing(UUID)
    case paused(UUID)
    case failed(UUID, message: String)
}

enum PlaybackEvent: Equatable {
    case statusChanged(PlaybackStatus)
    case textChanged(SpokenText?)
    case wordChanged(NSRange?)
    case rateChanged(Float)
}

private enum PlaybackFailure: LocalizedError {
    case nothingToRead
    case noAudio

    var errorDescription: String? {
        switch self {
        case .nothingToRead: return "There is no text to read aloud."
        case .noAudio: return "The speech service returned no audio for part of this text."
        }
    }
}

/// Owns the single active playback: resolves text, streams chunks into one player, tracks the spoken word.
@MainActor
final class PlaybackController {
    static let minRate: Float = 0.75
    static let maxRate: Float = 2.0
    static let rateStep: Float = 0.25
    private static let rateDefaultsKey = "playbackRate"
    private static let chunkLimit = 3_500
    private static let highlightInterval: TimeInterval = 1.0 / 30.0

    private let store: QueueStore
    private(set) var status: PlaybackStatus = .idle
    private(set) var spokenText: SpokenText?
    private(set) var currentWordRange: NSRange?

    var currentItemID: UUID? {
        switch status {
        case .loading(let id), .playing(let id), .paused(let id): return id
        case .idle, .failed: return nil
        }
    }

    private var storedRate: Float
    var rate: Float {
        get { storedRate }
        set {
            let normalized = Self.normalize(rate: newValue)
            guard normalized != storedRate else { return }
            storedRate = normalized
            UserDefaults.standard.set(normalized, forKey: Self.rateDefaultsKey)
            player?.rate = normalized
            emit(.rateChanged(normalized))
        }
    }

    private var player: MP3StreamPlayer?
    private var streamTask: Task<Void, Never>?
    private var aligner: WordAligner?
    private var highlightTimer: Timer?
    private var generation = 0

    private var prePlayState: PlayState = .unplayed
    private var prePlayMarker: FallbackMarker = .none
    private var capturedMode: RewriteMode = .full
    private var capturedVersion: TextVersion = .speakable

    private var observers: [UUID: @MainActor (PlaybackEvent) -> Void] = [:]
    private var storeToken: ObservationToken?

    init(store: QueueStore) {
        self.store = store
        let saved = UserDefaults.standard.object(forKey: Self.rateDefaultsKey) as? Double
        storedRate = Self.normalize(rate: saved.map { Float($0) } ?? 1.0)
        storeToken = store.addObserver { [weak self] change in
            self?.storeChanged(change)
        }
    }

    // MARK: Public API

    func addObserver(_ handler: @escaping @MainActor (PlaybackEvent) -> Void) -> ObservationToken {
        let key = UUID()
        observers[key] = handler
        return ObservationToken { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.observers[key] = nil }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.observers[key] = nil } }
            }
        }
    }

    func play(_ id: UUID) {
        guard let item = store.item(id) else { return }
        teardown(restoring: .restore)

        let spoken = item.resolveSpokenText()
        guard !spoken.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setStatus(.failed(id, message: PlaybackFailure.nothingToRead.localizedDescription))
            return
        }

        capturedMode = item.selectedMode
        capturedVersion = item.selectedVersion
        prePlayState = item.playState
        prePlayMarker = item.fallbackMarker
        let marker: FallbackMarker = spoken.origin == .fallbackStrip ? .usedFallback : .none
        store.update(id) { item in
            item.playState = .playing
            item.fallbackMarker = marker
        }

        spokenText = spoken
        aligner = WordAligner(text: spoken.text)
        currentWordRange = nil
        emit(.wordChanged(nil))
        emit(.textChanged(spoken))
        setStatus(.loading(id))

        let newPlayer: MP3StreamPlayer
        do {
            newPlayer = try MP3StreamPlayer()
        } catch {
            fail(id, error)
            return
        }
        newPlayer.rate = storedRate
        let token = generation
        newPlayer.onDrained = { [weak self] in
            MainActor.assumeIsolated { self?.playerDrained(generation: token) }
        }
        player = newPlayer

        let chunks = Self.chunks(of: spoken.text, limit: Self.chunkLimit)
        streamTask = Task { @MainActor [weak self] in
            await self?.run(id: id, chunks: chunks, player: newPlayer, generation: token)
        }
    }

    func togglePlayPause() {
        guard let player else { return }
        switch status {
        case .playing(let id):
            do { try player.setTransport(.paused) } catch { fail(id, error); return }
            store.update(id) { $0.playState = .paused }
            stopHighlightTimer()
            setStatus(.paused(id))
        case .paused(let id):
            do { try player.setTransport(.running) } catch { fail(id, error); return }
            store.update(id) { $0.playState = .playing }
            setStatus(.playing(id))
            startHighlightTimer()
        case .idle, .loading, .failed:
            break
        }
    }

    func stop() {
        guard status != .idle else { return }
        teardown(restoring: .restore)
        setStatus(.idle)
    }

    func skip() {
        guard let id = currentItemID else { return }
        teardown(restoring: .keep)
        store.update(id) { $0.playState = .played }
        setStatus(.idle)
    }

    // MARK: Streaming

    private func run(id: UUID, chunks: [(text: String, offset: Int)], player: MP3StreamPlayer, generation token: Int) async {
        do {
            for chunk in chunks {
                guard chunk.text.contains(where: { !$0.isWhitespace }) else { continue }
                let base = player.enqueuedDuration
                var latestChunkStart = base
                try await InworldSpeech.stream(chunk.text) { [weak self] event in
                    guard let self, token == self.generation else { throw CancellationError() }
                    switch event {
                    case .audio(let data):
                        latestChunkStart = player.enqueuedDuration
                        try player.append(data)
                        if player.startState == .started, case .loading(let loadingID) = self.status {
                            self.setStatus(.playing(loadingID))
                            self.startHighlightTimer()
                        }
                    case .words(let words, let timebase):
                        let timeOffset = timebase == .stream ? base : latestChunkStart
                        self.aligner?.align(words, textOffset: chunk.offset, timeOffset: timeOffset)
                    }
                }
                guard token == generation else { return }
                if player.enqueuedDuration <= base { throw PlaybackFailure.noAudio }
            }
            guard token == generation else { return }
            try player.finish()
        } catch is CancellationError {
            return
        } catch {
            guard token == generation else { return }
            fail(id, error)
        }
    }

    private func playerDrained(generation token: Int) {
        guard token == generation, let id = currentItemID else { return }
        teardown(restoring: .keep)
        store.update(id) { $0.playState = .played }
        setStatus(.idle)
    }

    private func fail(_ id: UUID, _ error: Error) {
        teardown(restoring: .restore)
        setStatus(.failed(id, message: error.localizedDescription))
    }

    // MARK: Teardown and state

    private enum StateRestoration { case restore, keep }

    /// Cancels streaming and the player, clears per-play state, and optionally restores the pre-play state.
    private func teardown(restoring: StateRestoration) {
        generation += 1
        streamTask?.cancel()
        streamTask = nil
        stopHighlightTimer()
        player?.stop()
        player = nil
        aligner = nil
        if restoring == .restore, let id = currentItemID {
            let state = prePlayState
            let marker = prePlayMarker
            store.update(id) { item in
                item.playState = state
                item.fallbackMarker = marker
            }
        }
        if spokenText != nil {
            spokenText = nil
            emit(.textChanged(nil))
        }
        if currentWordRange != nil {
            currentWordRange = nil
            emit(.wordChanged(nil))
        }
    }

    private func setStatus(_ newStatus: PlaybackStatus) {
        guard status != newStatus else { return }
        status = newStatus
        emit(.statusChanged(newStatus))
    }

    private func storeChanged(_ change: QueueStore.Change) {
        guard let id = currentItemID else { return }
        switch change {
        case .removed(let removed):
            if removed == id { stop() }
        case .updated(let updated):
            guard updated == id else { return }
            guard let item = store.item(id) else { stop(); return }
            if item.selectedMode != capturedMode || item.selectedVersion != capturedVersion { stop() }
        case .inserted:
            break
        }
    }

    // MARK: Highlight

    private func startHighlightTimer() {
        guard highlightTimer == nil else { return }
        let timer = Timer(timeInterval: Self.highlightInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.highlightTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        highlightTimer = timer
    }

    private func stopHighlightTimer() {
        highlightTimer?.invalidate()
        highlightTimer = nil
    }

    private func highlightTick() {
        guard let player, let aligner else { return }
        let range = aligner.range(at: player.currentTime)
        guard range != currentWordRange else { return }
        currentWordRange = range
        emit(.wordChanged(range))
    }

    // MARK: Helpers

    private func emit(_ event: PlaybackEvent) {
        for handler in Array(observers.values) { handler(event) }
    }

    private static func normalize(rate: Float) -> Float {
        let snapped = (rate / rateStep).rounded() * rateStep
        return min(maxRate, max(minRate, snapped))
    }

    /// Splits at paragraph, then sentence, then whitespace boundaries; offsets are UTF-16 offsets in `text`.
    static func chunks(of text: String, limit: Int) -> [(text: String, offset: Int)] {
        let ns = text as NSString
        var result: [(String, Int)] = []
        var position = 0
        while position < ns.length {
            let remaining = ns.length - position
            if remaining <= limit {
                result.append((ns.substring(from: position), position))
                break
            }
            let windowEnd = position + limit
            let cut = splitPoint(in: ns, from: position, to: windowEnd)
            result.append((ns.substring(with: NSRange(location: position, length: cut - position)), position))
            position = cut
        }
        return result
    }

    private static func splitPoint(in ns: NSString, from start: Int, to end: Int) -> Int {
        func isSpace(_ unit: unichar) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        // Paragraph: last blank line in the window.
        var index = end - 1
        while index > start + 1 {
            if ns.character(at: index) == 10 {
                var back = index - 1
                while back > start, ns.character(at: back) == 13 || ns.character(at: back) == 32 { back -= 1 }
                if ns.character(at: back) == 10 { return index + 1 }
            }
            index -= 1
        }
        // Sentence: terminal punctuation followed by whitespace.
        index = end - 1
        while index > start {
            if isSpace(ns.character(at: index)) {
                let previous = ns.character(at: index - 1)
                if previous == 46 || previous == 33 || previous == 63 || previous == 0x2026 { return index + 1 }
            }
            index -= 1
        }
        // Whitespace.
        index = end - 1
        while index > start {
            if isSpace(ns.character(at: index)) { return index + 1 }
            index -= 1
        }
        // Hard cut; avoid splitting a surrogate pair.
        let last = ns.character(at: end - 1)
        return (0xD800...0xDBFF).contains(last) ? end - 1 : end
    }
}
