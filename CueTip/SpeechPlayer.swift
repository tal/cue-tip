import QuartzCore
import AudioToolbox
import Foundation

enum SpeechPlaybackError: LocalizedError {
    /// The engine's audio could not be decoded. Another engine may still work.
    case invalidAudio
    /// Core Audio refused to play. No engine can help.
    case audioSystem(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidAudio: return "The speech service returned invalid audio."
        case .audioSystem: return "macOS couldn’t play the audio stream."
        }
    }
}

enum PlayerTransport { case running, paused }
enum PlayerStartState { case waitingForAudio, started }

private enum PlayerFinishState { case receiving, finishing }
private enum PlayerLifecycle { case active, stopped, drained }

/// Plays every engine's audio on one continuous timeline.
///
/// Audio is decoded to one PCM format before it reaches the AudioQueue, so requests with different formats (MP3 from
/// one engine, PCM from the fallback) follow each other in the same player, with one clock, rate and transport.
///
/// Playback speed uses the AudioQueue time-pitch unit (spectral algorithm), so `rate` changes apply
/// live and keep pitch. `currentTime` is reported in media seconds (audio consumed, independent of rate).
///
/// An engine may already have spoken faster or slower than normal (`beginRequest(speed:)`). The queue then plays that
/// request's audio at `rate / speed`, switching as each request begins to be heard, so the listener hears `rate`
/// throughout, also when a request at another speed follows (a change of rate, or the fallback taking over).
final class SpeechPlayer {
    /// What the AudioQueue is doing.
    ///
    /// An AudioQueue's clock keeps running when it runs out of audio, and audio enqueued late is dropped up to that
    /// clock (VERIFIED with a processing tap: at 2x a 1.5 s stall lost the next 2 s of speech). So once the queue has
    /// consumed everything, new audio is held until the tail has been heard, and the queue is then restarted.
    private enum Output {
        /// The queue is stopped. Audio is held until there is enough to start.
        case buffering
        /// The queue is running and takes audio directly.
        case flowing
        /// The queue has consumed every buffer, but the end of it is still being heard. New audio is held.
        case tail
    }

    /// Audio needed before the queue starts, so small first buffers do not run it dry at once.
    private static let prerollDuration: TimeInterval = 0.4
    private static let tailPadding: TimeInterval = 0.2
    private static let tailStallLimit: CFTimeInterval = 1.0
    private static let bytesPerSecond = SpeechAudioDecoder.outputFormat.sampleRate * Double(MemoryLayout<Int16>.size)

    private var queue: AudioQueueRef?
    private var decoder = SpeechAudioDecoder()
    private var output: Output = .buffering
    private var held = Data()
    private var pendingBuffers = 0
    /// Where on the player's timeline the current run of the queue began.
    private var runStart: TimeInterval = 0
    /// Where the audio handed to the queue ends.
    private var runEnd: TimeInterval = 0
    private(set) var startState: PlayerStartState = .waitingForAudio
    private var transport: PlayerTransport = .running
    private var finishState: PlayerFinishState = .receiving
    private var lifecycle: PlayerLifecycle = .active
    private var tailTimer: Timer?
    private var tailClock: (media: TimeInterval, since: CFTimeInterval)?
    var onDrained: (() -> Void)?
    /// Playback broke off before the end, with no call in progress that could throw. `onDrained` does not fire then.
    var onFailure: ((Error) -> Void)?

    /// Seconds of audio received and decoded so far: where the next request's audio begins after `endRequest()`.
    var enqueuedDuration: TimeInterval { runEnd + Double(held.count) / Self.bytesPerSecond }

    private var storedRate: Float = 1.0
    /// The speed the listener hears, as a multiple of each voice's normal speed.
    var rate: Float {
        get { storedRate }
        set {
            storedRate = newValue
            applyPlayRate()
        }
    }

    /// Where each run of requests at one speed begins on the timeline, in order. Empty means everything is at 1.
    private var speeds: [(start: TimeInterval, speed: Float)] = []
    /// Polls for the playhead reaching the next entry of `speeds`. Runs only while one is ahead.
    private var speedTimer: Timer?
    private var appliedPlayRate: Float = 1.0

    init() throws {
        var format = SpeechAudioDecoder.outputFormat.streamDescription.pointee
        try check(AudioQueueNewOutput(
            &format,
            { context, queue, buffer in
                AudioQueueFreeBuffer(queue, buffer)
                guard let context else { return }
                let player = Unmanaged<SpeechPlayer>.fromOpaque(context).takeUnretainedValue()
                // Callbacks arrive on the main run loop. Defer the state change until Core Audio returns.
                DispatchQueue.main.async { [weak player] in player?.bufferConsumed() }
            },
            Unmanaged.passUnretained(self).toOpaque(),
            CFRunLoopGetMain(),
            CFRunLoopMode.commonModes.rawValue,
            0,
            &queue
        ))
        guard let queue else { throw SpeechPlaybackError.audioSystem(kAudio_ParamError) }
        var enable: UInt32 = 1
        try check(AudioQueueSetProperty(queue, kAudioQueueProperty_EnableTimePitch, &enable, UInt32(MemoryLayout<UInt32>.size)))
        var algorithm = kAudioQueueTimePitchAlgorithm_Spectral
        try check(AudioQueueSetProperty(queue, kAudioQueueProperty_TimePitchAlgorithm, &algorithm, UInt32(MemoryLayout<UInt32>.size)))
    }

    deinit {
        tailTimer?.invalidate()
        speedTimer?.invalidate()
        if let queue { AudioQueueDispose(queue, true) }
    }

    /// Starts a request whose audio the engine speaks at `speed` times its normal speed. Call it before the request's
    /// first `append`, after the previous request's `endRequest()`. Without it, a request continues the last one's speed.
    func beginRequest(speed: Float) {
        guard lifecycle == .active else { return }
        let start = enqueuedDuration
        // A request that delivered nothing leaves an entry where this one begins.
        if let last = speeds.last, last.start >= start { speeds.removeLast() }
        if (speeds.last?.speed ?? 1) != speed { speeds.append((start, speed)) }
        applyPlayRate()
        watchSpeedChanges()
    }

    /// Adds a slice of the current request's audio.
    func append(_ audio: SpeechAudio) throws {
        guard lifecycle == .active else { return }
        try enqueue(decoder.decode(audio))
    }

    /// Ends the current request's audio, whether it completed or failed partway. The next `append` starts a new request
    /// at `enqueuedDuration`, and may use another format.
    func endRequest() throws {
        guard lifecycle == .active else { return }
        let finished = decoder
        decoder = SpeechAudioDecoder()
        try enqueue(finished.finish())
    }

    /// Marks the end of input. Throws if there was no audio at all (nothing would ever drain).
    func finish() throws {
        guard lifecycle == .active else { return }
        guard enqueuedDuration > 0 else { throw SpeechPlaybackError.invalidAudio }
        finishState = .finishing
        switch output {
        case .buffering where held.isEmpty: drained()
        case .buffering: try startIfReady()
        case .flowing, .tail: break
        }
    }

    func setTransport(_ newValue: PlayerTransport) throws {
        guard lifecycle == .active, let queue else { return }
        transport = newValue
        switch output {
        case .buffering:
            try startIfReady()
        case .flowing, .tail:
            switch newValue {
            case .paused: try check(AudioQueuePause(queue))
            case .running: try check(AudioQueueStart(queue, nil))
            }
        }
    }

    /// Stops immediately. Neither `onDrained` nor `onFailure` fires afterwards.
    func stop() {
        guard lifecycle == .active else { return }
        lifecycle = .stopped
        onDrained = nil
        onFailure = nil
        stopTailTimer()
        stopSpeedTimer()
        releaseQueue()
    }

    /// Silences the queue now and frees it in the background.
    ///
    /// Stopping or disposing a queue can block for half a second. On the main thread that froze the highlight of
    /// whatever played next, long after the stop when a cancelled engine was the last to let go of its player.
    private func releaseQueue() {
        guard let queue else { return }
        self.queue = nil
        AudioQueuePause(queue)
        DispatchQueue.global(qos: .userInitiated).async {
            AudioQueueDispose(queue, true)
            // The queue's callback points at this player: keep it until a callback already on the main run loop has run.
            DispatchQueue.main.async { withExtendedLifetime(self) {} }
        }
    }

    /// Media seconds played. 0 before start; frozen while paused or waiting for more audio.
    var currentTime: TimeInterval {
        switch output {
        case .buffering: return runStart
        case .flowing, .tail: return min(runEnd, max(runStart, queueTime))
        }
    }

    /// The queue's clock on the player's timeline. It runs past `runEnd` once the queue is out of audio.
    ///
    /// VERIFIED empirically (scratchpad harness, AudioQueue with time-pitch enabled): at PlayRate 2.0
    /// the queue's `sampleTime` advances in MEDIA time (about 2 media seconds per wall second), so it
    /// is used directly without integrating across rate changes.
    private var queueTime: TimeInterval {
        guard let queue else { return runStart }
        var stamp = AudioTimeStamp()
        guard AudioQueueGetCurrentTime(queue, nil, &stamp, nil) == noErr,
              stamp.mFlags.contains(.sampleTimeValid) else { return runStart }
        return runStart + stamp.mSampleTime / SpeechAudioDecoder.outputFormat.sampleRate
    }

    // MARK: Output

    private func enqueue(_ pcm: Data) throws {
        guard !pcm.isEmpty else { return }
        switch output {
        case .flowing:
            try handToQueue(pcm)
        case .tail:
            held.append(pcm)
        case .buffering:
            held.append(pcm)
            try startIfReady()
        }
    }

    private func handToQueue(_ pcm: Data) throws {
        guard let queue else { return }
        var newBuffer: AudioQueueBufferRef?
        try check(AudioQueueAllocateBuffer(queue, UInt32(pcm.count), &newBuffer))
        guard let buffer = newBuffer else { throw SpeechPlaybackError.audioSystem(kAudio_MemFullError) }
        pcm.copyBytes(to: buffer.pointee.mAudioData.assumingMemoryBound(to: UInt8.self), count: pcm.count)
        buffer.pointee.mAudioDataByteSize = UInt32(pcm.count)
        let result = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        if result != noErr { AudioQueueFreeBuffer(queue, buffer) }
        try check(result)
        pendingBuffers += 1
        runEnd += Double(pcm.count) / Self.bytesPerSecond
    }

    private func startIfReady() throws {
        guard let queue, transport == .running, !held.isEmpty,
              finishState == .finishing || Double(held.count) / Self.bytesPerSecond >= Self.prerollDuration else { return }
        let pcm = held
        held = Data()
        try handToQueue(pcm)
        // Stopping a queue can reset its parameters.
        applyPlayRate()
        try check(AudioQueueStart(queue, nil))
        output = .flowing
        startState = .started
    }

    /// A buffer is consumed before its audio has been heard: the time-pitch stage reads ahead. So once every buffer is
    /// consumed, wait for the clock to pass the end of the enqueued audio.
    private func bufferConsumed() {
        pendingBuffers -= 1
        guard lifecycle == .active, pendingBuffers == 0 else { return }
        output = .tail
        tailClock = nil
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.checkTail() }
        RunLoop.main.add(timer, forMode: .common)
        tailTimer = timer
    }

    private func checkTail() {
        guard transport == .running else {
            tailClock = nil
            return
        }
        let media = queueTime
        let now = CACurrentMediaTime()
        if let clock = tailClock, media <= clock.media + 0.001 {
            // The clock stopped advancing (device gone, queue stalled): do not wait forever.
            guard now - clock.since >= Self.tailStallLimit else { return }
        } else {
            tailClock = (media, now)
            guard media >= runEnd + Self.tailPadding else { return }
        }
        tailHeard()
    }

    private func tailHeard() {
        stopTailTimer()
        runStart = runEnd
        output = .buffering
        switch finishState {
        case .finishing where held.isEmpty:
            drained()
        case .receiving, .finishing:
            // The queue's clock starts again at 0 when it is restarted.
            if let queue { AudioQueueStop(queue, true) }
            do {
                try startIfReady()
            } catch {
                // The device is gone. Say so instead of waiting for audio that cannot play.
                NSLog("cue-tip: the audio queue did not restart: %@", error.localizedDescription)
                lifecycle = .stopped
                releaseQueue()
                onFailure?(error)
            }
        }
    }

    private func drained() {
        lifecycle = .drained
        stopSpeedTimer()
        releaseQueue()
        onDrained?()
    }

    private func stopTailTimer() {
        tailTimer?.invalidate()
        tailTimer = nil
    }

    // MARK: Speed

    /// The queue's rate for the audio being heard: what makes up the difference between its speed and `rate`.
    private var playRate: Float {
        let time = currentTime
        let speed = speeds.last { $0.start <= time }?.speed ?? 1
        return storedRate / speed
    }

    private func applyPlayRate() {
        guard let queue else { return }
        appliedPlayRate = playRate
        AudioQueueSetParameter(queue, kAudioQueueParam_PlayRate, appliedPlayRate)
    }

    private func watchSpeedChanges() {
        guard speedTimer == nil, speeds.contains(where: { $0.start > currentTime }) else { return }
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.checkSpeed() }
        RunLoop.main.add(timer, forMode: .common)
        speedTimer = timer
    }

    private func checkSpeed() {
        if playRate != appliedPlayRate { applyPlayRate() }
        if !speeds.contains(where: { $0.start > currentTime }) { stopSpeedTimer() }
    }

    private func stopSpeedTimer() {
        speedTimer?.invalidate()
        speedTimer = nil
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw SpeechPlaybackError.audioSystem(status) }
    }
}
