import Foundation

/// Speaks a short sample in a voice. Independent of the queue's playback; a new preview replaces the last.
///
/// A preview that fails reports why instead of falling back: the Apple voice introducing itself as another one would mislead.
@MainActor
final class VoicePreview {
    private var player: SpeechPlayer?
    private var task: Task<Void, Never>?
    private var generation = 0
    var onFailure: ((Error) -> Void)?

    func play(_ voice: SpeechVoice, rate: Float) {
        stop()
        let token = generation
        let newPlayer: SpeechPlayer
        do {
            newPlayer = try SpeechPlayer()
        } catch {
            onFailure?(error)
            return
        }
        newPlayer.rate = rate
        newPlayer.onDrained = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, token == self.generation else { return }
                self.stop()
            }
        }
        newPlayer.onFailure = { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, token == self.generation else { return }
                self.stop()
                self.onFailure?(error)
            }
        }
        player = newPlayer
        task = Task { @MainActor [weak self] in
            do {
                try await voice.model.engine.stream(voice.previewText, voice: voice) { [weak self] event in
                    guard let self, token == self.generation else { throw CancellationError() }
                    if case .audio(let audio) = event { try newPlayer.append(audio) }
                }
                guard let self, token == self.generation else { return }
                try newPlayer.endRequest()
                try newPlayer.finish()
            } catch {
                guard let self, token == self.generation else { return }
                self.stop()
                self.onFailure?(error)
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
