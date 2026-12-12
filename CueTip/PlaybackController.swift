import Foundation

/// How the most recent stream ended: `finished` only when it played through to its last word.
enum PlaybackEnding { case none, finished }

enum PlaybackStatus: Equatable {
    case idle
    case loading(UUID)
    case playing(UUID)
    case paused(UUID)
    case failed(UUID, message: String)
}

/// Whether a response that plays through to its last word opens the next waiting one. Persisted; default off.
enum AutoAdvance: String, CaseIterable {
    case on, off

    static let defaultsKey = "autoAdvance"
    static let defaultValue: AutoAdvance = .off

    static func saved() -> AutoAdvance {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(AutoAdvance.init(rawValue:)) ?? defaultValue
    }
}

/// What `stop` does with the stopped item's place. `.discard` (an explicit stop) restores its pre-play state with
/// no resume offset. `.keepAsPaused` (the user moved to another item) marks it `.paused` at the current word when
/// that word is past the start, exactly like switching to another item with `play`/`resume`.
enum StopPosition { case discard, keepAsPaused }

enum PlaybackEvent: Equatable {
    case statusChanged(PlaybackStatus)
    case textChanged(SpokenText?)
    case wordChanged(NSRange?)
    case rateChanged(Float)
    case voiceChanged(Voice)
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
    /// Posted on the main thread when the current item plays through to its last word (the player drained).
    /// Never posted for skip, stop, fail or a switch to another item. `object` is the controller; the finished
    /// item's id is in `userInfo[PlaybackController.itemIDKey]` as a `UUID`. Status is already `.idle` when posted.
    static let finishedNaturallyNotification = Notification.Name("PlaybackController.finishedNaturally")
    static let itemIDKey = "itemID"

    static let minRate: Float = 0.75
    static let maxRate: Float = 2.0
    static let rateStep: Float = 0.25
    static let rateDefaultsKey = "playbackRate"
    private static let chunkLimit = 3_500
    private static let highlightInterval: TimeInterval = 1.0 / 30.0

    private let store: QueueStore
    private(set) var status: PlaybackStatus = .idle
    private(set) var spokenText: SpokenText?
    private(set) var lastEnding: PlaybackEnding = .none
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

    /// Whether a natural finish opens the next waiting item (see `QueueStore.nextToAdvance`). Persisted in
    /// UserDefaults "autoAdvance". The advance itself is done by `AppCoordinator` on `finishedNaturallyNotification`.
    var autoAdvance: AutoAdvance = AutoAdvance.saved() {
        didSet {
            guard autoAdvance != oldValue else { return }
            UserDefaults.standard.set(autoAdvance.rawValue, forKey: AutoAdvance.defaultsKey)
        }
    }

    private var storedVoice: Voice = Voice.saved()
    private let voicePreview = VoicePreview()
    /// The voice for the next item played. An item already playing keeps the voice it started with.
    var voice: Voice { storedVoice }

    enum VoicePreviewChoice { case preview, silent }

    /// Saves the voice. With `.preview`, speaks a short sample unless an item is loading, playing or paused.
    func selectVoice(_ newVoice: Voice, _ choice: VoicePreviewChoice = .preview) {
        if newVoice != storedVoice {
            storedVoice = newVoice
            UserDefaults.standard.set(newVoice.rawValue, forKey: Voice.defaultsKey)
            emit(.voiceChanged(newVoice))
        }
        guard choice == .preview else { return }
        switch status {
        case .idle, .failed: voicePreview.play(newVoice, rate: storedRate)
        case .loading, .playing, .paused: break
        }
    }

    private var player: MP3StreamPlayer?
    private var streamTask: Task<Void, Never>?
    private var aligner: WordAligner?
    private var highlightTimer: Timer?
    private var generation = 0
    /// The word a restart begins at. Reported as the current word until the aligner has matched one in the new stream.
    private var restartAnchor: AlignedWord?
    /// The item most recently started, kept after it finishes, stops or fails so a restart can replay it.
    private var lastItemID: UUID?
    /// The voice the active item started with. Seeks within it keep it even if the picker changed since.
    private var lastItemVoice: Voice?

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

    /// Plays `id` from its first word (discarding any resume offset it had). A different item that was loading,
    /// playing or paused past its first word is left `.paused` with a `resumeOffset`.
    func play(_ id: UUID) {
        start(id, fromUTF16Offset: 0, voice: storedVoice)
    }

    /// Opens `id` the way a response card does:
    /// - the current item: resumes it if paused, otherwise does nothing;
    /// - a `.paused` item whose `validResumeOffset` is set: plays from that word;
    /// - anything else (including a paused item whose spoken text changed since): plays from the top.
    /// Like `play`, a different current item is left `.paused` at its word.
    func resume(_ id: UUID) {
        if id == currentItemID {
            if case .paused = status { togglePlayPause() }
            return
        }
        guard let item = store.item(id) else { return }
        var offset = 0
        if let saved = item.validResumeOffset, Self.snap(saved, in: item.resolveSpokenText().text) != nil {
            offset = saved
        }
        start(id, fromUTF16Offset: offset, voice: storedVoice)
    }

    /// The aligned word at the player's current media time, and that time.
    ///
    /// Both are on the current player's timeline (media seconds, rate-independent, frozen while paused). After
    /// `restart(fromUTF16Offset:)` the timeline starts again at 0 with the restarted stream, and the word's `start`
    /// and `end` are on that new timeline. `word.index` and `word.range` stay in full-item-text coordinates. Right
    /// after a restart, before the new stream's first word is matched, the restart word is reported with
    /// `start == end == 0`. Nil when nothing is loaded or no word has been matched yet.
    func currentWordTiming() -> (word: AlignedWord, mediaTime: TimeInterval)? {
        guard let player, let aligner else { return nil }
        let time = player.currentTime
        if let word = aligner.word(at: time) { return (word, time) }
        if let anchor = restartAnchor { return (anchor, time) }
        return nil
    }

    /// Re-synthesizes the current item from the word at or after `offset` (UTF-16 in the full spoken text) and plays.
    ///
    /// Works from loading, playing and paused (same item, same voice, same text), and from idle or failed by replaying
    /// the last item started (no-op if there is none or it was removed). Word ranges stay in full-text coordinates.
    /// An offset past the last word is a no-op.
    func restart(fromUTF16Offset offset: Int) {
        switch status {
        case .loading(let id), .playing(let id), .paused(let id):
            guard let spoken = spokenText, let snapped = Self.snap(offset, in: spoken.text) else { return }
            // Always anchor a restart of the active item, even at word 0, so the pane moves to the clicked word
            // while the new stream loads instead of holding the old one.
            let start = snapped.anchoringFirstWord(in: spoken.text)
            voicePreview.stop()
            haltStream()
            store.update(id) { $0.playState = .playing }
            beginStream(id, spoken: spoken, from: start, voice: lastItemVoice ?? storedVoice)
        case .idle, .failed:
            guard let id = lastItemID, store.item(id) != nil else { return }
            // A new play of a finished item: use the voice picked now, like the queue's play button.
            start(id, fromUTF16Offset: offset, voice: storedVoice)
        }
    }

    private func start(_ id: UUID, fromUTF16Offset offset: Int, voice: Voice) {
        guard let before = store.item(id) else { return }
        // An offset past the last word is a no-op, decided before anything is torn down.
        guard Self.snap(offset, in: before.resolveSpokenText().text) != nil else { return }
        voicePreview.stop()
        // Switching to another item keeps the old one's place; replaying the same item does not.
        teardown(restoring: .restore, position: id == currentItemID ? .discard : .keepAsPaused)
        // Re-read: teardown may have restored this item's state (a restart of the same item).
        guard let item = store.item(id) else { return }

        let spoken = item.resolveSpokenText()
        guard !spoken.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setStatus(.failed(id, message: PlaybackFailure.nothingToRead.localizedDescription))
            return
        }
        guard let start = Self.snap(offset, in: spoken.text) else { return }

        capturedMode = item.selectedMode
        capturedVersion = item.selectedVersion
        prePlayState = item.playState
        prePlayMarker = item.fallbackMarker
        let marker: FallbackMarker = spoken.origin == .fallbackStrip ? .usedFallback : .none
        store.update(id) { item in
            item.playState = .playing
            item.fallbackMarker = marker
            // The offset is consumed by this start; a later stop or switch captures a fresh one.
            item.resumeOffset = nil
            item.resumeSpokenText = nil
        }

        lastItemID = id
        lastItemVoice = voice
        spokenText = spoken
        emit(.textChanged(spoken))
        beginStream(id, spoken: spoken, from: start, voice: voice)
    }

    /// Starts a fresh player and aligner over the full text and streams it from `start`.
    private func beginStream(_ id: UUID, spoken: SpokenText, from start: StreamStart, voice: Voice) {
        aligner = WordAligner(text: spoken.text)
        lastEnding = .none
        restartAnchor = start.anchor
        currentWordRange = start.anchor?.range
        emit(.wordChanged(currentWordRange))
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

        let ns = spoken.text as NSString
        let tail = start.offset == 0 ? spoken.text : ns.substring(from: start.offset)
        let chunks = Self.chunks(of: tail, limit: Self.chunkLimit).flatMap { chunk in
            Self.rendered(NSRange(location: chunk.offset + start.offset, length: (chunk.text as NSString).length), of: spoken)
        }
        streamTask = Task { @MainActor [weak self] in
            await self?.run(id: id, chunks: chunks, voice: voice, player: newPlayer, generation: token)
        }
    }

    /// Where a stream begins: a UTF-16 offset in the full text, and the word shown there until alignment catches up.
    private struct StreamStart {
        let offset: Int
        let anchor: AlignedWord?

        /// The same start, anchored on the first word when it has no anchor (a start from the top).
        func anchoringFirstWord(in text: String) -> StreamStart {
            guard anchor == nil, offset == 0, let first = WordAligner.wordRanges(in: text).first else { return self }
            return StreamStart(offset: 0, anchor: AlignedWord(index: 0, range: first, start: 0, end: 0))
        }
    }

    /// Snaps to the start of the word containing `offset`, or the next word. Offsets at or before the first word start
    /// from 0 with no anchor (a plain play). Nil if no word starts at or after `offset`.
    private static func snap(_ offset: Int, in text: String) -> StreamStart? {
        let ranges = WordAligner.wordRanges(in: text)
        guard offset > 0 else { return StreamStart(offset: 0, anchor: nil) }
        guard let index = ranges.firstIndex(where: { NSMaxRange($0) > offset }) else {
            return ranges.isEmpty ? StreamStart(offset: 0, anchor: nil) : nil
        }
        guard index > 0 else { return StreamStart(offset: 0, anchor: nil) }
        let range = ranges[index]
        // Begin at the whitespace boundary before the word so leading punctuation (a quote, a bracket) is kept.
        let ns = text as NSString
        var begin = range.location
        while begin > NSMaxRange(ranges[index - 1]), !isWhitespace(ns.character(at: begin - 1)) { begin -= 1 }
        return StreamStart(offset: begin, anchor: AlignedWord(index: index, range: range, start: 0, end: 0))
    }

    private static func isWhitespace(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// Playing pauses and paused resumes. Idle or failed reopens the last item via `resume`: from its saved word if
    /// it was left paused partway, otherwise from its first word.
    func togglePlayPause() {
        switch status {
        case .idle, .failed:
            guard let id = lastItemID, store.item(id) != nil else { return }
            resume(id)
        case .loading:
            break
        case .playing(let id):
            guard let player else { return }
            do { try player.setTransport(.paused) } catch { fail(id, error); return }
            store.update(id) { $0.playState = .paused }
            stopHighlightTimer()
            setStatus(.paused(id))
        case .paused(let id):
            guard let player else { return }
            do { try player.setTransport(.running) } catch { fail(id, error); return }
            store.update(id) { $0.playState = .playing }
            setStatus(.playing(id))
            startHighlightTimer()
        }
    }

    /// Stops the current item. With `.discard` (the default, an explicit stop) the item goes back to its pre-play
    /// state with no resume offset; an item that had been paused partway goes back to `.unplayed`. With
    /// `.keepAsPaused` (the user moved to another item, e.g. a queue-window row change) it is left `.paused` with a
    /// fresh `resumeOffset` when the current word is past the first one.
    func stop(_ position: StopPosition = .discard) {
        guard status != .idle else { return }
        teardown(restoring: .restore, position: position)
        setStatus(.idle)
    }

    func skip() {
        guard let id = currentItemID else { return }
        teardown(restoring: .keep)
        lastEnding = .finished
        store.update(id) { $0.playState = .played }
        setStatus(.idle)
    }

    // MARK: Streaming

    /// `voice` is fixed per item, even if the picker changes mid-play.
    private func run(id: UUID, chunks: [(text: String, offset: Int)], voice: Voice, player: MP3StreamPlayer, generation token: Int) async {
        do {
            for chunk in chunks {
                guard SpeechMarkup.parse(chunk.text).text.contains(where: { !$0.isWhitespace }) else { continue }
                let base = player.enqueuedDuration
                var latestChunkStart = base
                try await InworldSpeech.stream(chunk.text, voice: voice) { [weak self] event in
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
        lastEnding = .finished
        store.update(id) { $0.playState = .played }
        setStatus(.idle)
        NotificationCenter.default.post(name: Self.finishedNaturallyNotification, object: self,
                                        userInfo: [Self.itemIDKey: id])
    }

    private func fail(_ id: UUID, _ error: Error) {
        teardown(restoring: .restore)
        setStatus(.failed(id, message: error.localizedDescription))
    }

    // MARK: Teardown and state

    private enum StateRestoration { case restore, keep }

    /// Cancels streaming and the player, clears per-play state, and optionally restores the pre-play state.
    ///
    /// With `.restore`, `position` decides the item's place: `.keepAsPaused` leaves it `.paused` with a
    /// `resumeOffset` at the current word (captured here, before the player and aligner are released) when that word
    /// is past the first; otherwise the pre-play state comes back with no offset, and a pre-play `.paused` becomes
    /// `.unplayed` because its old offset is stale once the item has been played again.
    private func teardown(restoring: StateRestoration, position: StopPosition = .discard) {
        var keptPlace: (offset: Int, text: String)?
        if restoring == .restore, position == .keepAsPaused, let spoken = spokenText,
           let word = currentWordTiming()?.word, word.index > 0 {
            keptPlace = (word.range.location, spoken.text)
        }
        haltStream()
        if restoring == .restore, let id = currentItemID {
            let state: PlayState = keptPlace != nil ? .paused : (prePlayState == .paused ? .unplayed : prePlayState)
            let marker = prePlayMarker
            store.update(id) { item in
                item.playState = state
                item.fallbackMarker = marker
                item.resumeOffset = keptPlace?.offset
                item.resumeSpokenText = keptPlace?.text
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

    /// Cancels streaming, the player and the aligner. Leaves the item, text and status alone.
    private func haltStream() {
        generation += 1
        streamTask?.cancel()
        streamTask = nil
        stopHighlightTimer()
        player?.stop()
        player = nil
        aligner = nil
        restartAnchor = nil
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
        let range = aligner.range(at: player.currentTime) ?? restartAnchor?.range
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

    /// The requests that speak `range` of `spoken`, steering tags included. Usually one; a range whose tags push it over
    /// the request limit is split in half until each part fits. Offsets are UTF-16 offsets in `spoken.text`.
    private static func rendered(_ range: NSRange, of spoken: SpokenText) -> [(text: String, offset: Int)] {
        let request = SpeechMarkup.render(spoken.text, cues: spoken.cues, in: range)
        if request.utf16.count <= InworldSpeech.maxUTF16PerRequest { return [(request, range.location)] }
        guard range.length > 200 else {
            return [(SpeechMarkup.render(spoken.text, cues: [], in: range), range.location)]
        }
        let part = (spoken.text as NSString).substring(with: range)
        return chunks(of: part, limit: range.length / 2 + 1).flatMap { chunk in
            rendered(NSRange(location: range.location + chunk.offset, length: (chunk.text as NSString).length), of: spoken)
        }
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
