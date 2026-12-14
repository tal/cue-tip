import Foundation

/// Siri's voices, through the speech helper, which holds all use of macOS's private speech service
/// (SpeechService/SiriService.swift). Audio is 16-bit PCM.
///
/// The voices are macOS's, shared with Siri and other apps. cue-tip lists the ones that are here and asks for another
/// only from `download(_:)`; it never removes one. Several can download at once. The list is kept in `UserDefaults` for
/// the next launch.
@MainActor
final class SiriSpeech: SpeechEngine, ObservableObject {
    static let shared = SiriSpeech()

    static let sampleRate: Double = 48_000

    /// A Siri voice that Apple offers and this Mac does not have.
    struct Offer: Identifiable, Equatable {
        let id: String
        let name: String
        let language: String
        /// The accent or language, as the Settings voice table shows it.
        let variant: String
        let gender: VoiceGender?
        let size: Int
        var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
    }

    enum Availability: Equatable { case checking, available, unavailable(String) }
    enum Download: Equatable {
        /// The progress is nil while macOS has not started, or when it cannot be told.
        case downloading(TransferProgress?)
        case failed(String)
    }

    @Published private(set) var availability = Availability.checking
    /// Downloads running or failed, by voice ID. A voice leaves once it arrives or its download is cancelled.
    @Published private(set) var downloads: [String: Download] = [:]
    @Published private(set) var offers: [Offer] = []
    @Published private(set) var voices: [SpeechVoice]
    /// The names of the voices on this Mac, for Settings.
    @Published private(set) var installedNames: (natural: [String], other: [String]) = ([], [])

    /// Voices whose word times come from the service, rather than worked out from the sound.
    private var timedVoices: Set<String> = []
    private var listTask: Task<Void, Never>?

    /// What a refresh does about a list that is already being read.
    enum RunningList { case accept, readAgain }
    private var runningList = RunningList.accept
    private var downloadTasks: [String: Task<Void, Never>] = [:]

    var isDownloading: Bool {
        downloads.values.contains { if case .downloading = $0 { return true } else { return false } }
    }

    private static let cacheKey = "siriVoices"
    /// Stand in before the first list and when it is empty, as every model has to offer a voice.
    private static let unknownVoice = SpeechVoice(model: .siri, id: "", displayName: "Siri")
    private static let noVoice = SpeechVoice(model: .siri, id: "", displayName: "No Voice Downloaded")

    private init() {
        let cached = Self.cachedVoices()
        voices = cached.isEmpty ? [Self.unknownVoice] : cached
        refresh()
    }

    /// The first voice for the user's language, if possible a natural one, then one with exact highlighting.
    var defaultVoice: SpeechVoice {
        func rank(_ voice: SpeechVoice) -> Int {
            let language = String(voice.id.prefix { $0 != "/" })
            let preferred = Locale.preferredLanguages.first ?? "en-US"
            var rank = language == preferred ? 0 : language.prefix(2) == preferred.prefix(2) ? 4 : 8
            if voice.placement == .submenu { rank += 2 }
            if !timedVoices.contains(voice.id) { rank += 1 }
            return rank
        }
        return voices.min { rank($0) < rank($1) } ?? Self.noVoice
    }

    func stream(_ text: String, voice: SpeechVoice, speed _: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        var voice = voice
        if voice.id.isEmpty {
            // Selected before any voice was known. The last list may have failed, or be older than a voice that was
            // added in System Settings.
            if defaultVoice.id.isEmpty {
                refresh()
                await listTask?.value
                try Task.checkCancellation()
            }
            voice = defaultVoice
            if voice.id.isEmpty {
                if case .unavailable(let reason) = availability { throw SiriSpeechError.unavailable(reason) }
                throw SiriSpeechError.noVoice
            }
        }
        let request = HelperRequest(op: "speak.siri", voice: voice.id, text: text, apiKey: nil)
        do {
            try await SpeechHelper.speak(request, audio: { .pcm16($0, sampleRate: Self.sampleRate) }, onEvent: onEvent)
        } catch let error as HelperError {
            if case .status(HelperError.siriVoiceMissing, _) = error { refresh() }
            throw error
        }
    }

    // MARK: Voice list

    /// Reads the installed and offered voices again. They can change in System Settings at any time.
    /// With `.readAgain`, the result of a list that is being read is dropped, because it may predate a change.
    func refresh(_ running: RunningList = .accept) {
        guard listTask == nil else {
            if running == .readAgain { runningList = .readAgain }
            return
        }
        listTask = Task { [weak self] in
            var listed: [HelperLine.Voice] = []
            var problem: Error?
            repeat {
                self?.runningList = .accept
                listed = []
                problem = nil
                do {
                    try await SpeechHelper.run(HelperRequest(op: "voices.siri", text: "", apiKey: nil)) { line in
                        if let voices = line.voices { listed = voices }
                    }
                } catch {
                    problem = error
                }
            } while self?.runningList == .readAgain
            guard let self else { return }
            self.listTask = nil
            if let problem {
                self.availability = .unavailable(problem.localizedDescription)
            } else {
                self.apply(listed)
            }
        }
    }

    private func apply(_ listed: [HelperLine.Voice]) {
        availability = .available
        let installed = listed.filter { $0.state == .installed }
        timedVoices = Set(installed.filter { $0.timing == .reported }.map(\.id))
        installedNames = (installed.filter { $0.quality == .natural }.map(Self.name).sorted(),
                          installed.filter { $0.quality != .natural }.map(Self.name).sorted())
        offers = listed.filter { $0.state != .installed }.map(Self.offer)
            .sorted { ($0.language, $0.name) < ($1.language, $1.name) }

        // With no natural voice here, the others are the whole list and need no submenu.
        let hasNatural = installed.contains { $0.quality == .natural }
        let list = installed.map { voice in
            var name = "\(Self.name(of: voice)), \(Self.languageName(voice.language))"
            if voice.quality == .natural { name += " – Natural" }
            // Without times from the service, the highlight follows an estimate, and the user should know.
            return SpeechVoice(model: .siri, id: voice.id,
                               displayName: voice.timing == .estimated ? "\(name), approximate highlighting" : name,
                               placement: hasNatural && voice.quality != .natural ? .submenu : .top,
                               name: voice.quality == .natural ? "\(Self.name(of: voice)) (Natural)" : Self.name(of: voice),
                               variant: VoiceVariant.describe(language: voice.language), gender: voice.gender)
        }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let offered = list.isEmpty ? [Self.noVoice] : list
        if offered != voices {
            voices = offered
            if let data = try? JSONEncoder().encode(list.map { [$0.id, $0.displayName, $0.placement.rawValue, $0.name, $0.variant, $0.gender?.rawValue ?? ""] }) {
                UserDefaults.standard.set(data, forKey: Self.cacheKey)
            }
            NotificationCenter.default.post(name: .speechVoicesChanged, object: self)
        }

        // Asked for before cue-tip was last quit, and still on their way. After a failure, the user decides.
        for waiting in listed where waiting.state == .requested && downloads[waiting.id] == nil {
            download(Self.offer(waiting))
        }
    }

    private static func offer(_ voice: HelperLine.Voice) -> Offer {
        Offer(id: voice.id, name: name(of: voice), language: languageName(voice.language),
              variant: VoiceVariant.describe(language: voice.language), gender: voice.gender, size: voice.size ?? 0)
    }

    /// Siri's own name for a voice, or Apple's "Voice 6" for one that has only a code such as "en-US-G".
    private static func name(of voice: HelperLine.Voice) -> String {
        let name = voice.id.split(separator: "/", maxSplits: 1).last.map(String.init) ?? voice.name
        return name.hasPrefix(voice.language ?? "-") ? voice.name : name
    }

    private static func languageName(_ identifier: String?) -> String {
        guard let identifier else { return "" }
        return Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    private static func cachedVoices() -> [SpeechVoice] {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let pairs = try? JSONDecoder().decode([[String]].self, from: data) else { return [] }
        return pairs.compactMap { fields in
            // Lists cached by earlier versions have three fields (before the voice table) or five (before genders). The
            // table then shows less until a refresh.
            guard [3, 5, 6].contains(fields.count),
                  let placement = SpeechVoice.Placement(rawValue: fields[2]) else { return nil }
            return SpeechVoice(model: .siri, id: fields[0], displayName: fields[1], placement: placement,
                               name: fields.count >= 5 ? fields[3] : nil, variant: fields.count >= 5 ? fields[4] : "",
                               gender: fields.count == 6 ? VoiceGender(rawValue: fields[5]) : nil)
        }
    }

    // MARK: Download

    /// Asks macOS for a voice, on cue-tip's behalf, and waits for it to arrive. Other voices can download meanwhile.
    func download(_ offer: Offer) {
        guard downloadTasks[offer.id] == nil else { return }
        downloads[offer.id] = .downloading(nil)
        downloadTasks[offer.id] = Task { [weak self] in
            var failure: String?
            var speed = TransferSpeed()
            do {
                try await SpeechHelper.run(HelperRequest(op: "download.siri", voice: offer.id, text: "", apiKey: nil)) { line in
                    self?.noteProgress(of: offer, received: line.received, speed: &speed)
                }
            } catch {
                if Task.isCancelled {
                    // In its own task, as this one is cancelled and would end the helper at once.
                    let withdrawal = Task {
                        try await SpeechHelper.run(HelperRequest(op: "withdraw.siri", voice: offer.id, text: "", apiKey: nil)) { _ in }
                    }
                    if case .failure = await withdrawal.result {
                        failure = "The download could not be cancelled. macOS may still finish it."
                    }
                } else {
                    failure = error.localizedDescription
                }
            }
            guard let self else { return }
            self.downloadTasks[offer.id] = nil
            self.downloads[offer.id] = failure.map(Download.failed)
            self.refresh(.readAgain)
        }
    }

    private func noteProgress(of offer: Offer, received: Int64?, speed: inout TransferSpeed) {
        guard case .downloading(let shown) = downloads[offer.id], offer.size > 0 else { return }
        let total = Int64(offer.size)
        if let received {
            let rate = speed.record(received, at: Date())
            downloads[offer.id] = .downloading(TransferProgress(received: min(received, total), total: total, bytesPerSecond: rate))
        } else if shown != nil {
            // It has left the download folder, so macOS is putting it in place.
            downloads[offer.id] = .downloading(TransferProgress(received: total, total: total))
        }
    }

    func cancelDownload(_ id: String) { downloadTasks[id]?.cancel() }
}

private enum SiriSpeechError: LocalizedError {
    case noVoice
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .noVoice: return "Download a Siri voice in cue-tip Settings."
        case .unavailable(let reason): return reason
        }
    }
}
