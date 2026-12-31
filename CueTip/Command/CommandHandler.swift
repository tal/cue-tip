import AppKit
import ApplicationServices

/// Carries out what `cue-tip` on the command line asks of the running app.
@MainActor
final class CommandHandler {
    /// When text that a script wants read gets its turn.
    private enum Turn {
        case now
        /// Only while nothing is being read or paused and cards aren't paused. Otherwise its card waits.
        case whenQuiet
    }

    private enum Spoken { case started, waiting, failed(String) }

    private unowned let coordinator: AppCoordinator
    private var store: QueueStore { coordinator.store }
    private var playback: PlaybackController { coordinator.playback }
    /// Items to read once Claude has rewritten them, or failed to.
    private var awaitingRewrite: [UUID: Turn] = [:]
    private var storeToken: ObservationToken?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        storeToken = coordinator.store.addObserver { [weak self] change in self?.storeChanged(change) }
    }

    func handle(_ request: CommandRequest) -> CommandReply {
        switch request.command {
        case .notify: return notify(request)
        case .say: return say(request)
        case .readClipboard:
            if case .empty = TextCapture.clipboard() { return .rejected(reason: "the clipboard has no text") }
            coordinator.readClipboard()
            return playing()
        case .readSelection:
            // Asks for access when there is none. The text arrives later, so the answer can't say what it is.
            let hasAccess = AXIsProcessTrusted()
            coordinator.readSelection()
            guard hasAccess else { return .rejected(reason: "cue-tip needs Accessibility access to read selections") }
            return done("Reading the selection")
        case .play: return play(request.item)
        case .pause: return pause()
        case .toggle:
            if case .loading = playback.status { return pause() }
            guard coordinator.playPause() == .handled else { return nothingToPlay }
            return playing()
        case .skip:
            guard playback.currentItemID != nil else { return .rejected(reason: "nothing is playing") }
            playback.skip()
            return done("Skipped")
        case .stop:
            guard playback.currentItemID != nil || !awaitingRewrite.isEmpty else { return done("Nothing is playing") }
            coordinator.stop()
            return done("Stopped")
        case .speed: return speed(request.speed)
        case .status: return .done(state: state())
        case .list: return list(request)
        case .dismiss:
            return withItem(request.item) { item in
                coordinator.clearResponseCard(item.id)
                return done("Cleared")
            }
        case .dismissAll:
            coordinator.clearAllResponseCards()
            return done("Cleared all cards")
        case .cardsPause:
            let minutes = request.minutes ?? CommandRequest.defaultMinutes
            guard CommandRequest.minuteRange.contains(minutes) else { return .rejected(reason: "minutes out of range") }
            coordinator.pauseResponseCards(for: TimeInterval(minutes * 60))
            return done(cardsPausedMessage ?? "Cards are paused")
        case .cardsResume:
            coordinator.resumeResponseCards()
            return done("Cards are on")
        case .paneShow:
            coordinator.bar.show(reason: .hotkey)
            return done("Reading pane shown")
        case .paneHide:
            cancelReading()
            if coordinator.bar.visibility != .hidden { coordinator.bar.dismiss() }
            return done("Reading pane hidden")
        case .openHistory:
            coordinator.openHistory()
            return done("Opened History")
        case .openSettings:
            coordinator.openSettings()
            return done("Opened Settings")
        case .checkUpdates:
            coordinator.checkForUpdates()
            return done("Checking for updates")
        case .configRead: return coordinator.readConfig()
        case .configWrite: return coordinator.writeConfig()
        case .quit:
            // Late enough that the answer is on its way.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminateFromRunLoop() }
            return .done("Quitting", state: state())
        }
    }

    // MARK: Text from scripts

    private func notify(_ request: CommandRequest) -> CommandReply {
        guard let item = enqueue(request) else { return noText }
        let paused = cardsPausedMessage
        var message = paused.map { "Saved to History. \($0)" } ?? "Card shown"
        switch (request.delivery ?? .card, request.rewrite ?? .skip) {
        case (.card, _): break
        case (.speak, .rewrite):
            awaitingRewrite[item.id] = .whenQuiet
            if paused == nil { message += ". Reading it after the rewrite" }
        case (.speak, .skip):
            switch speak(item.id, .whenQuiet) {
            case .started: return done("Reading", item.id)  // No sound over the voice.
            case .waiting: if paused == nil { message += ". Something else is being read" }
            case .failed(let reason): message += ". Could not read it: \(reason)"
            }
        }
        coordinator.playArrivalSound()
        return done(message, item.id)
    }

    private func say(_ request: CommandRequest) -> CommandReply {
        guard let item = enqueue(request) else { return noText }
        switch request.rewrite ?? .skip {
        case .rewrite:
            awaitingRewrite[item.id] = .now
            return done("Reading it after the rewrite", item.id)
        case .skip:
            if case .failed(let reason) = speak(item.id, .now) { return .rejected(reason: reason) }
            return done("Reading", item.id)
        }
    }

    private func enqueue(_ request: CommandRequest) -> QueueItem? {
        let text = (request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !MarkdownStrip.strip(text).allSatisfy(\.isWhitespace) else { return nil }
        let title = CommandOutput.oneLine(request.title ?? "", limit: 60).trimmingCharacters(in: .whitespaces)
        return store.enqueue(source: .script, title: title.isEmpty ? nil : title, text: text,
                             projectDir: request.projectDir, rewrite: request.rewrite ?? .skip)
    }

    private func speak(_ id: UUID, _ turn: Turn) -> Spoken {
        switch turn {
        case .now: break
        case .whenQuiet:
            guard playback.currentItemID == nil, coordinator.responseCardsPausedUntil == nil else { return .waiting }
        }
        playback.play(id)
        if case .failed(id, let message) = playback.status { return .failed(message) }
        return .started
    }

    private func storeChanged(_ change: QueueStore.Change) {
        switch change {
        case .inserted: break
        case .removed(let id): awaitingRewrite[id] = nil
        case .updated(let id):
            guard awaitingRewrite[id] != nil, let item = store.item(id) else { return }
            guard item.playState == .unplayed else {
                awaitingRewrite[id] = nil  // Played by hand, so it had its turn.
                return
            }
            guard item.rewrites[.full]?.state != .pending else { return }
            // Deferred a turn so every observer has seen the rewrite before the item is played.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let turn = self.awaitingRewrite.removeValue(forKey: id) else { return }
                    _ = self.speak(id, turn)
                }
            }
        }
    }

    /// Forgets text that was going to be read after its rewrite: everything, or the items whose cards were cleared.
    func cancelReading(of ids: Set<UUID>? = nil) {
        guard let ids else { awaitingRewrite.removeAll(); return }
        for id in ids { awaitingRewrite[id] = nil }
    }

    // MARK: Playback

    private func play(_ reference: String?) -> CommandReply {
        guard reference == nil else {
            return withItem(reference) { item in
                playback.resume(item.id)
                return playing()
            }
        }
        switch playback.status {
        case .playing, .loading: return playing()
        case .paused, .idle, .failed:
            guard coordinator.playPause() == .handled else { return nothingToPlay }
            return playing()
        }
    }

    /// Nothing starts to speak after this, so it also covers an item that is still loading or waiting for its rewrite.
    private func pause() -> CommandReply {
        cancelReading()
        switch playback.status {
        case .playing: playback.togglePlayPause()
        case .loading(let id):
            playback.stop(.keepAsPaused)
            return done("Stopped before it was read", id)
        case .paused: break
        case .idle, .failed: return done("Nothing is playing")
        }
        return playing()
    }

    private func speed(_ speed: Double?) -> CommandReply {
        if let speed {
            let range = Double(PlaybackController.minRate)...Double(PlaybackController.maxRate)
            guard range.contains(speed) else {
                return .rejected(reason: "the speed goes from \(CommandOutput.speed(range.lowerBound)) to \(CommandOutput.speed(range.upperBound))")
            }
            playback.rate = Float(speed)
        }
        return done("Speed \(CommandOutput.speed(Double(playback.rate)))")
    }

    /// What became of a request to play or pause.
    private func playing() -> CommandReply {
        switch playback.status {
        case .idle: return done("Nothing is playing")
        case .loading(let id), .playing(let id): return done("Playing", id)
        case .paused(let id): return done("Paused", id)
        case .failed(_, let message): return .rejected(reason: message)
        }
    }

    // MARK: Status and list

    private func state() -> AppState {
        let status: AppState.Playback, id: UUID?, error: String?
        switch playback.status {
        case .idle: (status, id, error) = (.idle, nil, nil)
        case .loading(let item): (status, id, error) = (.loading, item, nil)
        case .playing(let item): (status, id, error) = (.playing, item, nil)
        case .paused(let item): (status, id, error) = (.paused, item, nil)
        case .failed(let item, let message): (status, id, error) = (.failed, item, message)
        }
        let until = coordinator.responseCardsPausedUntil
        return AppState(
            playback: status, item: id.flatMap(store.item).map(ItemSummary.init), error: error,
            pid: ProcessInfo.processInfo.processIdentifier, speed: Double(playback.rate), model: playback.voice.model.displayName, voice: playback.voice.displayName,
            unread: store.items.filter { $0.readState == .unread }.count,
            pane: coordinator.bar.visibility == .hidden ? .hidden : .shown,
            cards: until == nil ? .on : .paused, cardsPausedUntil: until,
            version: ReleaseVersion.current(Bundle.main.infoDictionary ?? [:])?.display
        )
    }

    private func list(_ request: CommandRequest) -> CommandReply {
        let limit = request.limit ?? CommandRequest.defaultLimit
        guard CommandRequest.limits.contains(limit) else { return .rejected(reason: "limit out of range") }
        let items: [QueueItem]
        switch request.filter ?? .all {
        case .all: items = store.newestFirst
        case .unread: items = store.newestFirst.filter { $0.readState == .unread }
        }
        return .done(items: items.prefix(limit).map(ItemSummary.init))
    }

    // MARK: Answers

    private var noText: CommandReply { .rejected(reason: "there is no text") }
    private var nothingToPlay: CommandReply { .rejected(reason: "there is nothing to play") }
    private var cardsPausedMessage: String? {
        coordinator.responseCardsPausedUntil.map { "Cards are paused until \(CommandOutput.time($0))" }
    }

    /// With `id`, the answer includes that item.
    private func done(_ message: String, _ id: UUID? = nil) -> CommandReply {
        .done(message, items: id.flatMap(store.item).map { [ItemSummary($0)] })
    }

    private func withItem(_ reference: String?, _ work: (QueueItem) -> CommandReply) -> CommandReply {
        guard let reference else { return .rejected(reason: "no item given") }
        switch ItemMatch(reference, in: store.items.map(\.id)) {
        case .found(let id): return store.item(id).map(work) ?? .rejected(reason: "no item \(reference)")
        case .none: return .rejected(reason: "no item \(reference)")
        case .ambiguous: return .rejected(reason: "more than one item starts with \(reference)")
        }
    }
}

extension ItemSummary {
    init(_ item: QueueItem) {
        self.init(id: item.id, source: item.source.commandName, state: item.playState, title: item.title,
                  project: item.projectName, projectDir: item.projectDir, createdAt: item.createdAt, preview: item.preview)
    }
}
