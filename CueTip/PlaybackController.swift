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
    /// The selected model, its selected voice, or the list of voices it offers changed.
    case voiceChanged(SpeechVoice)
    /// Apple took over from the selected model, or (nil) that no longer applies.
    case fallbackChanged(SpeechFallback?)
    case previewFailed(message: String)
}

/// Why the fallback model is speaking the current item.
struct SpeechFallback: Equatable {
    /// The model that could not speak.
    let model: SpeechModel
    let reason: String

    var title: String { "\(SpeechModel.fallback.displayName) instead of \(model.displayName)" }
    var message: String { "\(title): \(reason)" }
}

private enum PlaybackFailure: LocalizedError {
    case nothingToRead
    case noAudio
    case interrupted

    var errorDescription: String? {
        switch self {
        case .nothingToRead: return "There is no text to read aloud."
        case .noAudio: return "The speech service returned no audio for part of this text."
        case .interrupted: return "The speech model stopped early."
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

    nonisolated static let minRate: Float = 0.75
    nonisolated static let maxRate: Float = 3.0
    nonisolated static let rateStep: Float = 0.25
    static let rateDefaultsKey = "playbackRate"
    static let chunkLimit = 3_500
    /// Decoded audio takes about 6 MB a minute, so later chunks are requested only when this much is left to play.
    private static let prefetchDuration: TimeInterval = 90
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

    private var storedVoice = SpeechModel.saved().savedVoice
    let voicePreview = VoicePreview()
    /// The voice, and with it the model, for the next item played. An item already playing keeps the voice it started with.
    var voice: SpeechVoice { storedVoice }

    /// Set while the fallback model speaks the current item, and kept after it ends until something else is started or
    /// selected. The user's selection is not changed.
    private(set) var fallback: SpeechFallback? {
        didSet {
            if fallback != oldValue { emit(.fallbackChanged(fallback)) }
        }
    }

    enum VoicePreviewChoice { case preview, silent }

    /// Saves the model and selects the voice last used with it.
    func selectModel(_ model: SpeechModel, _ choice: VoicePreviewChoice = .preview) {
        guard model != storedVoice.model else { return }
        selectVoice(model.savedVoice, choice)
    }

    /// Saves the voice and its model. With `.preview`, speaks a short sample unless an item is loading, playing or paused.
    func selectVoice(_ newVoice: SpeechVoice, _ choice: VoicePreviewChoice = .preview) {
        if newVoice != storedVoice {
            storedVoice = newVoice
            newVoice.model.save()
            newVoice.save()
            if currentItemID == nil { fallback = nil }
            emit(.voiceChanged(newVoice))
        }
        guard choice == .preview else {
            voicePreview.stop()  // It would go on in the voice that was just replaced.
            return
        }
        switch status {
        case .idle, .failed: voicePreview.play(newVoice, rate: storedRate)
        case .loading, .playing, .paused: break
        }
    }

    /// Speaks a sample of a voice, the selected one by default. Does nothing while an item is being read; starting one
    /// ends the sample.
    func playVoiceSample(_ voice: SpeechVoice? = nil) {
        switch status {
        case .idle, .failed, .paused: voicePreview.play(voice ?? storedVoice, rate: storedRate)
        case .loading, .playing: break
        }
    }

    /// Takes up the speed, auto-advance, model and voice after config.toml was read into `UserDefaults`.
    func reloadSettings() {
        rate = Self.savedRate()
        autoAdvance = .saved()
        let saved = SpeechModel.saved().savedVoice
        guard saved != storedVoice else { return }
        storedVoice = saved
        voicePreview.stop()
        if currentItemID == nil { fallback = nil }
        emit(.voiceChanged(saved))
    }

    private static func savedRate() -> Float {
        let saved = UserDefaults.standard.object(forKey: rateDefaultsKey) as? Double
        return normalize(rate: saved.map { Float($0) } ?? 1.0)
    }

    /// A model's voice list changed: the saved voice may have appeared, changed its name or gone.
    private func voicesChanged() {
        storedVoice = storedVoice.model.savedVoice
        emit(.voiceChanged(storedVoice))
    }

    private var player: SpeechPlayer?
    private var streamTask: Task<Void, Never>?
    private var aligner: WordAligner?
    private var highlightTimer: Timer?
    private var generation = 0
    /// The word a restart begins at. Reported as the current word until the aligner has matched one in the new stream.
    private var restartAnchor: AlignedWord?
    /// The item most recently started, kept after it finishes, stops or fails so a restart can replay it.
    private var lastItemID: UUID?
    /// The voice the active item started with, or the fallback's once that took over. Seeks within the item keep it even
    /// if the picker changed since.
    private var lastItemVoice: SpeechVoice?

    private var prePlayState: PlayState = .unplayed
    private var prePlayMarker: FallbackMarker = .none
    private var capturedMode: RewriteMode = .full
    private var capturedVersion: TextVersion = .speakable

    private var observers: [UUID: @MainActor (PlaybackEvent) -> Void] = [:]
    private var storeToken: ObservationToken?
    private var voicesToken: NSObjectProtocol?

    init(store: QueueStore) {
        self.store = store
        storedRate = Self.savedRate()
        storeToken = store.addObserver { [weak self] change in
            self?.storeChanged(change)
        }
        voicesToken = NotificationCenter.default.addObserver(
            forName: .speechVoicesChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.voicesChanged() }
        }
        voicePreview.onFailure = { [weak self] error in
            self?.emit(.previewFailed(message: error.localizedDescription))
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

    private func start(_ id: UUID, fromUTF16Offset offset: Int, voice: SpeechVoice) {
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
        fallback = nil
        spokenText = spoken
        emit(.textChanged(spoken))
        beginStream(id, spoken: spoken, from: start, voice: voice)
    }

    /// Starts a fresh player and aligner over the full text and streams it from `start`.
    private func beginStream(_ id: UUID, spoken: SpokenText, from start: StreamStart, voice: SpeechVoice) {
        aligner = WordAligner(text: spoken.text)
        lastEnding = .none
        restartAnchor = start.anchor
        currentWordRange = start.anchor?.range
        emit(.wordChanged(currentWordRange))
        setStatus(.loading(id))

        let newPlayer: SpeechPlayer
        do {
            newPlayer = try SpeechPlayer()
        } catch {
            fail(id, error)
            return
        }
        newPlayer.rate = storedRate
        let token = generation
        newPlayer.onDrained = { [weak self] in
            MainActor.assumeIsolated { self?.playerDrained(generation: token) }
        }
        newPlayer.onFailure = { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, token == self.generation else { return }
                self.fail(id, error)
            }
        }
        player = newPlayer

        let ns = spoken.text as NSString
        let tail = start.offset == 0 ? spoken.text : ns.substring(from: start.offset)
        let chunks = Self.chunks(of: tail, limit: Self.chunkLimit).flatMap { chunk in
            let range = NSRange(location: chunk.offset + start.offset, length: (chunk.text as NSString).length)
            switch voice.model.outputControl {
            case .steeringTags: return Self.steered(range, of: spoken)
            case .soundTags, .emotionPresets, .none: return [Chunk(text: chunk.text, offset: range.location)]
            }
        }
        streamTask = Task { @MainActor [weak self] in
            await self?.run(id: id, chunks: chunks, voice: voice, player: newPlayer, generation: token)
        }
    }

    /// Text for one request, and its UTF-16 offset in the full text.
    private struct Chunk {
        let text: String
        let offset: Int
        /// `text` with steering tags, for models with `.steeringTags`. Every other model gets `text`, also when it takes over.
        var steered: String?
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

    /// Speaks the chunks in order. `voice` is fixed per item, even if the picker changes mid-play, unless its model fails:
    /// then the fallback model speaks whatever was not delivered yet, and the rest of the item.
    ///
    /// Everything that stops playback on purpose bumps `generation`, so an error under the current generation is always
    /// a real failure and one under an older generation never is.
    private func run(id: UUID, chunks: [Chunk], voice: SpeechVoice, player: SpeechPlayer, generation token: Int) async {
        var voice = voice
        var waiting = chunks.filter { $0.text.contains { !$0.isWhitespace } }
        do {
            while !waiting.isEmpty {
                while player.enqueuedDuration - player.currentTime > Self.prefetchDuration {
                    try await Task.sleep(for: .milliseconds(500))
                }
                guard token == generation else { return }
                let chunk = waiting.removeFirst()
                do {
                    try await speak(chunk, voice: voice, player: player, generation: token)
                } catch {
                    guard token == generation else { return }
                    if voice.model == .fallback { throw error }
                    if case SpeechPlaybackError.audioSystem = error { throw error }
                    // Keep what was delivered. A failure in this flush is part of the one being handled.
                    try? player.endRequest()
                    if let rest = undelivered(of: chunk, audioEnd: player.enqueuedDuration) { waiting.insert(rest, at: 0) }
                    guard !waiting.isEmpty else { break }
                    let reason = error is CancellationError ? PlaybackFailure.interrupted : error
                    NSLog("cue-tip: %@ could not speak, using %@: %@", voice.model.displayName,
                          SpeechModel.fallback.displayName, reason.localizedDescription)
                    fallback = SpeechFallback(model: voice.model, reason: reason.localizedDescription)
                    voice = SpeechModel.fallback.savedVoice
                    lastItemVoice = voice
                }
                guard token == generation else { return }
            }
            guard player.enqueuedDuration > 0 else { throw PlaybackFailure.nothingToRead }
            try player.finish()
            showPlayingIfStarted(player)
        } catch {
            guard token == generation else { return }
            fail(id, error)
        }
    }

    private func speak(_ chunk: Chunk, voice: SpeechVoice, player: SpeechPlayer, generation token: Int) async throws {
        let base = player.enqueuedDuration
        let request: String
        switch voice.model.outputControl {
        case .steeringTags: request = chunk.steered ?? chunk.text
        case .soundTags, .emotionPresets, .none: request = chunk.text
        }
        // The engine does as much of the rate as it can; the player does the rest. A later change of rate applies to
        // this request's audio through the player, and to the requests after it through the engine as well.
        let engine = voice.model.engine
        let speed = engine.speed(for: storedRate)
        // Align against the clean text. Steering tags only exist in the provider's request.
        let textRange = NSRange(location: chunk.offset, length: chunk.text.utf16.count)
        player.beginRequest(speed: speed)
        try await engine.stream(request, voice: voice, speed: speed) { [weak self] event in
            guard let self, token == self.generation else { throw CancellationError() }
            switch event {
            case .audio(let audio):
                try player.append(audio)
                self.showPlayingIfStarted(player)
            case .words(let words):
                self.aligner?.align(words, in: textRange, timeOffset: base)
            }
        }
        guard token == generation else { throw CancellationError() }
        aligner?.finishRequest()
        try player.endRequest()
        showPlayingIfStarted(player)
        // Text without a single letter or digit may have nothing to say.
        if player.enqueuedDuration <= base, !WordAligner.wordRanges(in: chunk.text).isEmpty { throw PlaybackFailure.noAudio }
    }

    /// The part of a failed chunk after the last word whose audio arrived whole, or nil if nothing is left to say.
    private func undelivered(of chunk: Chunk, audioEnd: TimeInterval) -> Chunk? {
        guard let heard = aligner?.discardWords(after: audioEnd, textOffset: chunk.offset) else { return chunk }
        let ns = chunk.text as NSString
        var begin = heard - chunk.offset
        guard (0...ns.length).contains(begin) else { return chunk }
        // Skip the punctuation that closes the last word.
        if begin > 0 {
            while begin < ns.length, !Self.isWhitespace(ns.character(at: begin)) { begin += 1 }
        }
        let rest = ns.substring(from: begin)
        guard begin == 0 || !WordAligner.wordRanges(in: rest).isEmpty else { return nil }
        return Chunk(text: rest, offset: chunk.offset + begin)
    }

    private func showPlayingIfStarted(_ player: SpeechPlayer) {
        guard player.startState == .started, case .loading(let id) = status else { return }
        setStatus(.playing(id))
        startHighlightTimer()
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

    nonisolated static func normalize(rate: Float) -> Float {
        let snapped = (rate / rateStep).rounded() * rateStep
        return min(maxRate, max(minRate, snapped))
    }

    /// The Inworld requests that speak `range` of `spoken`. Usually one; a range whose steering tags push it over the
    /// request limit is split in half until each part fits.
    private static func steered(_ range: NSRange, of spoken: SpokenText) -> [Chunk] {
        let text = (spoken.text as NSString).substring(with: range)
        let request = SpeechMarkup.render(spoken.text, cues: spoken.cues, in: range)
        if request.utf16.count <= InworldSpeech.maxUTF16PerRequest { return [Chunk(text: text, offset: range.location, steered: request)] }
        guard range.length > 200 else {
            return [Chunk(text: text, offset: range.location, steered: SpeechMarkup.render(spoken.text, cues: [], in: range))]
        }
        return chunks(of: text, limit: range.length / 2 + 1).flatMap { part in
            steered(NSRange(location: range.location + part.offset, length: (part.text as NSString).length), of: spoken)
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
