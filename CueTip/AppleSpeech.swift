import AVFoundation
import Foundation

enum AppleSpeechError: LocalizedError {
    case noVoice
    case stalled
    case unsupportedAudio

    var errorDescription: String? {
        switch self {
        case .noVoice: return "macOS has no voice installed."
        case .stalled: return "The macOS voice stopped responding."
        case .unsupportedAudio: return "The macOS voice returned unusable audio."
        }
    }
}

/// The voices built into macOS. It is also the fallback for every other model.
@MainActor
final class AppleSpeech: SpeechEngine {
    static let shared = AppleSpeech()

    private(set) var voices: [SpeechVoice]
    private(set) var defaultVoice: SpeechVoice
    private var voicesObserver: NSObjectProtocol?

    private init() {
        (voices, defaultVoice) = Self.installedVoices()
        voicesObserver = NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVoices() }
        }
    }

    private func refreshVoices() {
        let (newVoices, newDefault) = Self.installedVoices()
        guard newVoices != voices || newDefault != defaultVoice else { return }
        voices = newVoices
        defaultVoice = newDefault
        NotificationCenter.default.post(name: .speechVoicesChanged, object: self)
    }

    /// The voices that speak the user's language, best quality first. Novelty voices and the robotic Eloquence family
    /// are left out, unless the system default is one of them.
    private static func installedVoices() -> (voices: [SpeechVoice], defaultVoice: SpeechVoice) {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let prefix = language.prefix { $0 != "-" }
        let preferred = AVSpeechSynthesisVoice(language: language)
        let installed = AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                voice.identifier == preferred?.identifier
                    || (voice.language.prefix { $0 != "-" } == prefix
                        && !voice.voiceTraits.contains(.isNoveltyVoice)
                        && !voice.identifier.hasPrefix("com.apple.eloquence."))
            }
            .sorted { ($1.quality.rawValue, $0.name, $0.language) < ($0.quality.rawValue, $1.name, $1.language) }
            .map {
                SpeechVoice(model: .apple, id: $0.identifier, displayName: displayName($0, home: language),
                            name: $0.name, variant: VoiceVariant.describe(language: $0.language), gender: gender(of: $0))
            }
        // An empty ID asks macOS for its own default.
        let fallback = installed.first { $0.id == preferred?.identifier } ?? installed.first
            ?? SpeechVoice(model: .apple, id: "", displayName: "System Default")
        return (installed.isEmpty ? [fallback] : installed, fallback)
    }

    /// macOS says "unspecified" for voices it hasn't labelled, which is not the same as neutral.
    private static func gender(of voice: AVSpeechSynthesisVoice) -> VoiceGender? {
        switch voice.gender {
        case .female: return .female
        case .male: return .male
        case .unspecified: return nil
        @unknown default: return nil
        }
    }

    /// The voice's name, with its region when that is not the user's.
    private static func displayName(_ voice: AVSpeechSynthesisVoice, home language: String) -> String {
        guard voice.language != language, let region = Locale(identifier: voice.language).region?.identifier,
              let name = Locale.current.localizedString(forRegionCode: region) else { return voice.name }
        return "\(voice.name), \(name)"
    }

    func stream(_ text: String, voice: SpeechVoice, speed _: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        try Task.checkCancellation()
        guard let systemVoice = AVSpeechSynthesisVoice(identifier: voice.id)
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
            ?? AVSpeechSynthesisVoice.speechVoices().first else { throw AppleSpeechError.noVoice }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = systemVoice
        let synthesis = AppleSynthesis(text: text)
        // Ending the loop for any reason, including cancellation, ends the stream, which stops the synthesizer.
        for try await event in synthesis.events(for: utterance) {
            try onEvent(event)
        }
        try Task.checkCancellation()
    }
}

/// One utterance rendered to audio instead of the speakers. Faster than real time. Callbacks arrive on the main thread
/// because `write` is called there.
@MainActor
private final class AppleSynthesis: NSObject, AVSpeechSynthesizerDelegate {
    private static let sliceDuration: TimeInterval = 0.25
    /// Generous: the first use of a voice can take seconds to load.
    private static let stallLimit: TimeInterval = 15
    /// An empty buffer marks the end of the audio, or of one part of a longer text. `didFinish` normally follows the last
    /// one at once.
    private static let finishGrace: TimeInterval = 1

    private let synthesizer = AVSpeechSynthesizer()
    private let nsText: NSString
    /// Token ranges of the text, the same ones the aligner matches against.
    private let tokens: [NSRange]
    private var continuation: AsyncThrowingStream<SpeechEvent, Error>.Continuation?
    private var samples: [Float] = []
    private var sampleRate: Double = 0
    private var bytesPerFrame = 0
    private var frames = 0
    /// Longer text is spoken in parts of a few sentences, each ended by an empty buffer. Marker offsets start again from
    /// zero in each part (seen on macOS 27), so they are added to the frame at which the part began.
    private var partStart = 0
    /// Where the part after the last empty buffer begins, until its first marker shows whether offsets did start again.
    private var nextPartStart: Int?
    private var lastOffset = -1
    /// The token being spoken. It is reported when the next one starts, which is when its end is known.
    private var openWord: (token: Int, start: TimeInterval)?
    /// Markers that came before the first buffer, whose format is needed to turn their byte offsets into times.
    private var earlyMarkers: [AVSpeechSynthesisMarker] = []
    private var deadline: Timer?

    init(text: String) {
        nsText = text as NSString
        tokens = WordAligner.wordRanges(in: text)
        super.init()
        synthesizer.delegate = self
    }

    func events(for utterance: AVSpeechUtterance) -> AsyncThrowingStream<SpeechEvent, Error> {
        AsyncThrowingStream { continuation in
            self.continuation = continuation
            // Holds self until the stream ends.
            continuation.onTermination = { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.close() } }
            }
            expect(within: Self.stallLimit) { $0.end(throwing: AppleSpeechError.stalled) }
            synthesizer.write(utterance, toBufferCallback: { [weak self] buffer in
                MainActor.assumeIsolated { self?.receive(buffer) }
            }, toMarkerCallback: { [weak self] markers in
                MainActor.assumeIsolated { self?.receive(markers) }
            })
        }
    }

    private func receive(_ buffer: AVAudioBuffer) {
        guard continuation != nil else { return }
        guard let pcm = buffer as? AVAudioPCMBuffer else { return end(throwing: AppleSpeechError.unsupportedAudio) }
        let count = Int(pcm.frameLength)
        guard count > 0 else {
            nextPartStart = frames
            // Before the last word, more is on its way, and ending here would cut the text short.
            let atLastWord = (openWord?.token ?? -1) >= tokens.count - 1
            expect(within: atLastWord ? Self.finishGrace : Self.stallLimit) { $0.end(throwing: nil) }
            return
        }
        sampleRate = pcm.format.sampleRate
        bytesPerFrame = Int(pcm.format.streamDescription.pointee.mBytesPerFrame)
        if !earlyMarkers.isEmpty {
            let markers = earlyMarkers
            earlyMarkers = []
            receive(markers)
        }
        if let channel = pcm.floatChannelData?[0] {
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
        } else if let channel = pcm.int16ChannelData?[0] {
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count).lazy.map { Float($0) / 32_768 })
        } else if let channel = pcm.int32ChannelData?[0] {
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count).lazy.map { Float($0) / 2_147_483_648 })
        } else {
            return end(throwing: AppleSpeechError.unsupportedAudio)
        }
        frames += count
        if Double(samples.count) >= sampleRate * Self.sliceDuration { flushSamples() }
        expect(within: Self.stallLimit) { $0.end(throwing: AppleSpeechError.stalled) }
    }

    /// Voices split words differently ("state-of-the-art" may be one marker or four, and some mark punctuation), so
    /// markers are folded into the aligner's whitespace-delimited tokens.
    private func receive(_ markers: [AVSpeechSynthesisMarker]) {
        guard continuation != nil else { return }
        guard sampleRate > 0, bytesPerFrame > 0 else {
            earlyMarkers += markers
            return
        }
        for marker in markers where marker.mark == .word {
            let offset = Int(marker.byteSampleOffset)
            if let next = nextPartStart {
                if offset <= lastOffset { partStart = next }
                nextPartStart = nil
            }
            lastOffset = offset
            guard let token = token(containing: marker.textRange) else { continue }
            let start = Double(partStart + offset / bytesPerFrame) / sampleRate
            if let openWord {
                guard token > openWord.token else { continue }
                report(openWord, end: start)
            }
            openWord = (token, start)
        }
    }

    private func token(containing range: NSRange) -> Int? {
        var low = 0, high = tokens.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(tokens[mid]) > range.location { high = mid } else { low = mid + 1 }
        }
        guard low < tokens.count, NSIntersectionRange(tokens[low], range).length > 0 else { return nil }
        return low
    }

    private func report(_ word: (token: Int, start: TimeInterval), end: TimeInterval) {
        continuation?.yield(.words([
            WordTiming(word: nsText.substring(with: tokens[word.token]), start: word.start, end: max(word.start, end))
        ]))
    }

    private func flushSamples() {
        guard !samples.isEmpty else { return }
        continuation?.yield(.audio(.pcmFloat(samples, sampleRate: sampleRate)))
        samples = []
    }

    private func expect(within limit: TimeInterval, otherwise action: @escaping @MainActor (AppleSynthesis) -> Void) {
        deadline?.invalidate()
        let timer = Timer(timeInterval: limit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        deadline = timer
    }

    private func end(throwing error: Error?) {
        guard let continuation else { return }
        if error == nil {
            flushSamples()
            if let openWord { report(openWord, end: sampleRate > 0 ? Double(frames) / sampleRate : openWord.start) }
        }
        continuation.finish(throwing: error)
        close()
    }

    private func close() {
        deadline?.invalidate()
        deadline = nil
        continuation = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.end(throwing: nil) } }
    }
}
