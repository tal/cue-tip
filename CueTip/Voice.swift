import Foundation

/// The Inworld voices offered in the picker. Raw values are Inworld voice IDs; the speech helper keeps
/// its own copy of this list as an allowlist (SpeechService/main.swift).
enum Voice: String, CaseIterable, Sendable {
    case aoife = "Aoife"
    case evelyn = "Evelyn"
    case heather = "Heather"
    case indi = "Indi"
    case joanne = "Joanne"
    case seraphine = "Seraphine"
    case tahlia = "Tahlia"
    case sarah = "Sarah"

    static let fallback: Voice = .aoife
    static let defaultsKey = "voice"

    var displayName: String { rawValue }
    var previewText: String { "Hi, I'm \(rawValue). This is how I sound." }

    static func saved() -> Voice {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Voice.init(rawValue:)) ?? fallback
    }
}

/// Speaks a short sample in a voice. Independent of the queue's playback; a new preview replaces the last.
@MainActor
final class VoicePreview {
    private var player: MP3StreamPlayer?
    private var task: Task<Void, Never>?
    private var generation = 0

    func play(_ voice: Voice, rate: Float) {
        stop()
        generation += 1
        let token = generation
        guard let newPlayer = try? MP3StreamPlayer() else { return }
        newPlayer.rate = rate
        newPlayer.onDrained = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, token == self.generation else { return }
                self.stop()
            }
        }
        player = newPlayer
        task = Task { @MainActor [weak self] in
            do {
                try await InworldSpeech.stream(voice.previewText, voice: voice) { [weak self] event in
                    guard let self, token == self.generation else { throw CancellationError() }
                    if case .audio(let data) = event { try newPlayer.append(data) }
                }
                guard let self, token == self.generation else { return }
                try newPlayer.finish()
            } catch {
                guard let self, token == self.generation else { return }
                NSLog("cue-tip: voice preview failed: %@", error.localizedDescription)
                self.stop()
            }
        }
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
    }
}
