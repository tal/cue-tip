import Foundation

/// Speaks a short sample in a voice. Independent of the queue's playback; a new preview replaces the last.
///
/// A preview that fails reports why instead of falling back: the Apple voice introducing itself as another one would mislead.
@MainActor
final class VoicePreview: ObservableObject {
    enum State: Equatable { case idle, loading, playing, failed(message: String) }

    @Published private(set) var state = State.idle
    /// The voice being sampled, or whose sample failed. Nil when idle.
    @Published private(set) var voice: SpeechVoice?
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
            fail(error)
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
                self.fail(error)
            }
        }
        player = newPlayer
        self.voice = voice
        state = .loading
        task = Task { @MainActor [weak self] in
            do {
                let engine = voice.model.engine
                let speed = engine.speed(for: rate)
                newPlayer.beginRequest(speed: speed)
                try await engine.stream(voice.previewText, voice: voice, speed: speed) { [weak self] event in
                    guard let self, token == self.generation else { throw CancellationError() }
                    if case .audio(let audio) = event {
                        try newPlayer.append(audio)
                        if self.state != .playing { self.state = .playing }
                    }
                }
                guard let self, token == self.generation else { return }
                try newPlayer.endRequest()
                try newPlayer.finish()
            } catch {
                guard let self, token == self.generation else { return }
                self.fail(error)
            }
        }
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        if state != .idle { state = .idle }
        if voice != nil { voice = nil }
    }

    private func fail(_ error: Error) {
        let failed = voice
        stop()
        voice = failed
        state = .failed(message: error.localizedDescription)
        onFailure?(error)
    }
}
