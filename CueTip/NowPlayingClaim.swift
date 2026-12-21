import Foundation
import MediaPlayer

enum MediaKeyCommand { case togglePlayPause, play, pause }

/// cue-tip's Now Playing entry. While it is claimed the system sends the play/pause media key here; releasing it
/// hands Now Playing straight back to the app that had it before.
@MainActor
final class NowPlayingClaim {
    enum Presence { case released, claimed }

    private(set) var presence: Presence = .released
    var onCommand: ((MediaKeyCommand) -> Void)?

    private var targets: [(command: MPRemoteCommand, token: Any)] = []
    /// Shown when an item has no title or artist of its own.
    static let defaultName = "cue-tip"

    private var title = NowPlayingClaim.defaultName
    private var artist = NowPlayingClaim.defaultName
    private var phase = ClaimPhase.playing

    func claim(title: String, artist: String?, phase: ClaimPhase) {
        setText(title: title, artist: artist)
        self.phase = phase
        if presence == .released {
            let center = MPRemoteCommandCenter.shared()
            for (command, kind) in [(center.togglePlayPauseCommand, MediaKeyCommand.togglePlayPause),
                                    (center.playCommand, .play), (center.pauseCommand, .pause)] {
                command.isEnabled = true
                let token = command.addTarget { [weak self] _ in
                    Self.onMain { self?.onCommand?(kind) }
                    return .success
                }
                targets.append((command, token))
            }
            presence = .claimed
        }
        publish()
    }

    func update(phase: ClaimPhase) {
        guard self.phase != phase else { return }
        self.phase = phase
        guard presence == .claimed else { return }
        publish()
    }

    /// The item changed during an auto-advance chain.
    func update(title: String, artist: String?) {
        setText(title: title, artist: artist)
        guard presence == .claimed else { return }
        publish()
    }

    private func setText(title: String, artist: String?) {
        self.title = title
        self.artist = artist ?? Self.defaultName
    }

    func release() {
        guard presence == .claimed else { return }
        for target in targets {
            target.command.removeTarget(target.token)
            target.command.isEnabled = false
        }
        targets = []
        let info = MPNowPlayingInfoCenter.default()
        info.nowPlayingInfo = nil
        info.playbackState = .stopped
        presence = .released
    }

    private func publish() {
        let info = MPNowPlayingInfoCenter.default()
        info.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: phase == .playing ? 1.0 : 0.0,
        ]
        info.playbackState = phase == .playing ? .playing : .paused
    }

    /// Remote command handlers may not arrive on the main thread.
    nonisolated private static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
    }
}
