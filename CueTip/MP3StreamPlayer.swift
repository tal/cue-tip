import QuartzCore
import AudioToolbox
import Foundation

enum SpeechPlaybackError: LocalizedError {
    case request(Int)
    case invalidAudio
    case audioSystem(OSStatus)

    var errorDescription: String? {
        switch self {
        case .request(401), .request(403): return "Inworld rejected the backend credentials."
        case .request(428): return "Configure INWORLD_API_KEY for the speech helper."
        case .request(429): return "Inworld has reached a usage limit. Try again later."
        case .request: return "The speech backend couldn’t generate audio."
        case .invalidAudio: return "Inworld returned an invalid audio stream."
        case .audioSystem: return "macOS couldn’t play the audio stream."
        }
    }
}

enum PlayerTransport { case running, paused }
enum PlayerStartState { case waitingForAudio, started }

private enum PlayerFinishState { case receiving, finishing }
private enum PlayerLifecycle { case active, stopped }

/// Parses compressed audio as it arrives and hands complete MP3 packets to Core Audio.
///
/// Playback speed uses the AudioQueue time-pitch unit (spectral algorithm), so `rate` changes apply
/// live and keep pitch. `currentTime` is reported in media seconds (audio consumed, independent of rate).
final class MP3StreamPlayer {
    private var stream: AudioFileStreamID?
    private var queue: AudioQueueRef?
    private var parseError: Error?
    private var pendingBuffers = 0
    private var sampleRate: Double = 0
    private(set) var startState: PlayerStartState = .waitingForAudio
    private var transport: PlayerTransport = .running
    private var finishState: PlayerFinishState = .receiving
    private var lifecycle: PlayerLifecycle = .active
    private var drainNotified = false
    private var tailTimer: Timer?
    private var tailClock: (media: TimeInterval, since: CFTimeInterval)?
    private(set) var enqueuedDuration: TimeInterval = 0
    var onDrained: (() -> Void)?

    private var storedRate: Float = 1.0
    /// Applied live when the queue exists; otherwise applied when the queue is configured.
    var rate: Float {
        get { storedRate }
        set {
            storedRate = newValue
            applyRate()
        }
    }

    init() throws {
        try check(AudioFileStreamOpen(
            Unmanaged.passUnretained(self).toOpaque(),
            { context, stream, property, _ in
                let player = Unmanaged<MP3StreamPlayer>.fromOpaque(context).takeUnretainedValue()
                if property == kAudioFileStreamProperty_DataFormat {
                    player.configureQueue(from: stream)
                }
            },
            { context, byteCount, packetCount, bytes, descriptions in
                let player = Unmanaged<MP3StreamPlayer>.fromOpaque(context).takeUnretainedValue()
                player.enqueue(bytes, byteCount: byteCount, packetCount: packetCount, descriptions: descriptions)
            },
            kAudioFileMP3Type,
            &stream
        ))
    }

    deinit {
        tailTimer?.invalidate()
        if let stream { AudioFileStreamClose(stream) }
        if let queue { AudioQueueDispose(queue, true) }
    }

    func append(_ data: Data) throws {
        guard lifecycle == .active else { return }
        guard let stream else { throw SpeechPlaybackError.invalidAudio }
        try data.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress else { return }
            try check(AudioFileStreamParseBytes(stream, UInt32(bytes.count), address, []))
        }
        if let parseError { throw parseError }
    }

    /// Marks the end of input. Throws if no audio ever started (nothing would ever drain).
    func finish() throws {
        guard lifecycle == .active else { return }
        guard startState == .started else { throw SpeechPlaybackError.invalidAudio }
        finishState = .finishing
        // Push any audio still held by the decoder out to the device.
        if let queue { AudioQueueFlush(queue) }
        notifyIfDrained()
    }

    func setTransport(_ newValue: PlayerTransport) throws {
        guard lifecycle == .active else { return }
        transport = newValue
        guard startState == .started, let queue else { return }
        switch newValue {
        case .paused: try check(AudioQueuePause(queue))
        case .running: try check(AudioQueueStart(queue, nil))
        }
        notifyIfDrained()
    }

    /// Stops immediately. `onDrained` never fires afterwards.
    func stop() {
        guard lifecycle == .active else { return }
        lifecycle = .stopped
        onDrained = nil
        tailTimer?.invalidate()
        tailTimer = nil
        if let queue { AudioQueueStop(queue, true) }
    }

    /// Media seconds played. 0 before start; frozen while paused.
    ///
    /// VERIFIED empirically (scratchpad harness, AudioQueue with time-pitch enabled): at PlayRate 2.0
    /// the queue's `sampleTime` advances in MEDIA time (about 2 media seconds per wall second), so it
    /// is returned directly without integrating across rate changes.
    var currentTime: TimeInterval {
        guard let queue, sampleRate > 0, startState == .started else { return 0 }
        var stamp = AudioTimeStamp()
        guard AudioQueueGetCurrentTime(queue, nil, &stamp, nil) == noErr,
              stamp.mFlags.contains(.sampleTimeValid) else { return 0 }
        return max(0, stamp.mSampleTime / sampleRate)
    }

    private func applyRate() {
        guard let queue else { return }
        AudioQueueSetParameter(queue, kAudioQueueParam_PlayRate, storedRate)
    }

    private func configureQueue(from stream: AudioFileStreamID) {
        guard queue == nil, parseError == nil else { return }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        do {
            try check(AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &format))
            sampleRate = format.mSampleRate
            var newQueue: AudioQueueRef?
            try check(AudioQueueNewOutput(
                &format,
                { context, queue, buffer in
                    guard let context else { return }
                    let player = Unmanaged<MP3StreamPlayer>.fromOpaque(context).takeUnretainedValue()
                    AudioQueueFreeBuffer(queue, buffer)
                    // Callbacks arrive on the main run loop. Defer notification until Core Audio returns.
                    DispatchQueue.main.async { [weak player] in
                        guard let player else { return }
                        player.pendingBuffers -= 1
                        player.notifyIfDrained()
                    }
                },
                Unmanaged.passUnretained(self).toOpaque(),
                CFRunLoopGetMain(),
                CFRunLoopMode.commonModes.rawValue,
                0,
                &newQueue
            ))
            guard let created = newQueue else { throw SpeechPlaybackError.invalidAudio }
            queue = created
            var enable: UInt32 = 1
            try check(AudioQueueSetProperty(created, kAudioQueueProperty_EnableTimePitch, &enable, UInt32(MemoryLayout<UInt32>.size)))
            var algorithm = kAudioQueueTimePitchAlgorithm_Spectral
            try check(AudioQueueSetProperty(created, kAudioQueueProperty_TimePitchAlgorithm, &algorithm, UInt32(MemoryLayout<UInt32>.size)))
            try check(AudioQueueSetParameter(created, kAudioQueueParam_PlayRate, storedRate))
        } catch {
            parseError = error
        }
    }

    private func enqueue(
        _ bytes: UnsafeRawPointer,
        byteCount: UInt32,
        packetCount: UInt32,
        descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?
    ) {
        guard let queue, parseError == nil, lifecycle == .active else { return }
        var newBuffer: AudioQueueBufferRef?
        do {
            try check(AudioQueueAllocateBuffer(queue, byteCount, &newBuffer))
            guard let buffer = newBuffer else { throw SpeechPlaybackError.invalidAudio }
            buffer.pointee.mAudioData.copyMemory(from: bytes, byteCount: Int(byteCount))
            buffer.pointee.mAudioDataByteSize = byteCount
            let result = AudioQueueEnqueueBuffer(queue, buffer, descriptions == nil ? 0 : packetCount, descriptions)
            if result != noErr { AudioQueueFreeBuffer(queue, buffer) }
            try check(result)
            pendingBuffers += 1
            enqueuedDuration += duration(ofPackets: packetCount, descriptions: descriptions, byteCount: byteCount)
            if startState == .waitingForAudio {
                startState = .started
                if transport == .running { try check(AudioQueueStart(queue, nil)) }
            }
        } catch {
            parseError = error
        }
    }

    private func duration(
        ofPackets packetCount: UInt32,
        descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?,
        byteCount: UInt32
    ) -> TimeInterval {
        guard sampleRate > 0, stream != nil else { return 0 }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if let stream, AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &format) == noErr,
           format.mFramesPerPacket > 0 {
            return Double(packetCount) * Double(format.mFramesPerPacket) / sampleRate
        }
        // Variable frames per packet: sum the per-packet descriptions.
        guard let descriptions else { return 0 }
        var frames: UInt64 = 0
        for index in 0..<Int(packetCount) { frames += UInt64(descriptions[index].mVariableFramesInPacket) }
        return Double(frames) / sampleRate
    }

    /// A buffer's callback fires when the queue has consumed it, which is before its audio has been heard: the
    /// decoder and time-pitch stages still hold the tail. So once every buffer is consumed, wait for the playback
    /// clock to pass the end of the enqueued audio before reporting the drain.
    private func notifyIfDrained() {
        guard lifecycle == .active, finishState == .finishing, pendingBuffers == 0, !drainNotified,
              tailTimer == nil else { return }
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.checkTail() }
        RunLoop.main.add(timer, forMode: .common)
        tailTimer = timer
    }

    private static let tailPadding: TimeInterval = 0.2
    private static let tailStallLimit: CFTimeInterval = 1.0

    private func checkTail() {
        guard lifecycle == .active, !drainNotified else {
            tailTimer?.invalidate()
            tailTimer = nil
            return
        }
        guard transport == .running else {
            tailClock = nil
            return
        }
        let media = currentTime
        let now = CACurrentMediaTime()
        if let clock = tailClock, media <= clock.media + 0.001 {
            // The clock stopped advancing (device gone, queue stalled): do not wait forever.
            guard now - clock.since >= Self.tailStallLimit else { return }
        } else {
            tailClock = (media, now)
            guard media >= enqueuedDuration + Self.tailPadding else { return }
        }
        tailTimer?.invalidate()
        tailTimer = nil
        drainNotified = true
        onDrained?()
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw SpeechPlaybackError.audioSystem(status) }
    }
}
