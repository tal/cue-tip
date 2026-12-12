import AudioToolbox
import AVFoundation

/// Audio as an engine delivers it. Every case is mono or is mixed down to mono.
enum SpeechAudio: Sendable {
    /// Any slice of an MP3 stream; packets may span slices.
    case mp3(Data)
    /// Little-endian signed 16-bit mono samples; a sample may span slices.
    case pcm16(Data, sampleRate: Double)
    /// Mono samples in -1...1.
    case pcmFloat([Float], sampleRate: Double)
}

/// Turns one request's audio into the player's PCM format. Make a new decoder for each request: a new request
/// starts a new MP3 stream, and after a fallback it may have another format altogether.
final class SpeechAudioDecoder {
    /// The one format the player's queue runs in.
    static let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)!

    private enum Source {
        case undecided
        case mp3
        case pcm(sampleRate: Double)
    }

    private var source: Source = .undecided
    private var converter: AVAudioConverter?
    private var fileStream: AudioFileStreamID?
    private var packets: [AVAudioCompressedBuffer] = []
    private var parseFailure: SpeechPlaybackError?
    /// The first byte of a 16-bit sample whose second byte has not arrived.
    private var splitSample = Data()

    deinit {
        if let fileStream { AudioFileStreamClose(fileStream) }
    }

    /// Returns the audio that can be decoded so far, in `outputFormat`. Throws `.invalidAudio` for data that cannot be
    /// decoded or a format that changes within the request.
    func decode(_ audio: SpeechAudio) throws -> Data {
        switch audio {
        case .mp3(let data):
            return try decodeMP3(data)
        case .pcm16(let data, let sampleRate):
            let whole = splitSample + data
            let count = whole.count / 2
            splitSample = Data(whole.suffix(whole.count - count * 2))
            let samples = whole.withUnsafeBytes { bytes in
                (0..<count).map { index in
                    Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32_768
                }
            }
            return try decodePCM(samples, sampleRate: sampleRate)
        case .pcmFloat(let samples, let sampleRate):
            return try decodePCM(samples, sampleRate: sampleRate)
        }
    }

    /// Returns the audio still held by the decoder. Call once, when the request has ended.
    func finish() throws -> Data {
        guard converter != nil else { return Data() }
        return try convert([], then: .endOfStream)
    }

    // MARK: PCM

    private func decodePCM(_ samples: [Float], sampleRate: Double) throws -> Data {
        switch source {
        case .undecided:
            guard sampleRate > 0,
                  let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
            else { throw SpeechPlaybackError.invalidAudio }
            try makeConverter(from: format)
            source = .pcm(sampleRate: sampleRate)
        case .pcm(let current) where current == sampleRate:
            break
        case .pcm, .mp3:
            throw SpeechPlaybackError.invalidAudio
        }
        guard !samples.isEmpty else { return Data() }
        guard let format = converter?.inputFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw SpeechPlaybackError.invalidAudio }
        channel.update(from: samples, count: samples.count)
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return try convert([buffer], then: .noDataNow)
    }

    // MARK: MP3

    private func decodeMP3(_ data: Data) throws -> Data {
        switch source {
        case .undecided:
            try openFileStream()
            source = .mp3
        case .mp3:
            break
        case .pcm:
            throw SpeechPlaybackError.invalidAudio
        }
        guard let fileStream else { throw SpeechPlaybackError.invalidAudio }
        let status = data.withUnsafeBytes { bytes in
            bytes.baseAddress.map { AudioFileStreamParseBytes(fileStream, UInt32(bytes.count), $0, []) } ?? noErr
        }
        if let parseFailure { throw parseFailure }
        guard status == noErr else { throw SpeechPlaybackError.invalidAudio }
        guard !packets.isEmpty else { return Data() }
        let ready = packets
        packets = []
        return try convert(ready, then: .noDataNow)
    }

    private func openFileStream() throws {
        let status = AudioFileStreamOpen(
            Unmanaged.passUnretained(self).toOpaque(),
            { context, stream, property, _ in
                guard property == kAudioFileStreamProperty_DataFormat else { return }
                Unmanaged<SpeechAudioDecoder>.fromOpaque(context).takeUnretainedValue().readFormat(from: stream)
            },
            { context, byteCount, packetCount, bytes, descriptions in
                Unmanaged<SpeechAudioDecoder>.fromOpaque(context).takeUnretainedValue()
                    .collect(bytes, byteCount: byteCount, packetCount: packetCount, descriptions: descriptions)
            },
            kAudioFileMP3Type,
            &fileStream
        )
        guard status == noErr else { throw SpeechPlaybackError.invalidAudio }
    }

    private func readFormat(from stream: AudioFileStreamID) {
        guard converter == nil else { return }
        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &description) == noErr,
              let format = AVAudioFormat(streamDescription: &description) else {
            parseFailure = .invalidAudio
            return
        }
        do { try makeConverter(from: format) } catch { parseFailure = .invalidAudio }
    }

    private func collect(
        _ bytes: UnsafeRawPointer,
        byteCount: UInt32,
        packetCount: UInt32,
        descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?
    ) {
        guard let format = converter?.inputFormat, let descriptions, packetCount > 0 else {
            parseFailure = .invalidAudio
            return
        }
        let packet = AVAudioCompressedBuffer(format: format, packetCapacity: packetCount, maximumPacketSize: Int(byteCount))
        packet.data.copyMemory(from: bytes, byteCount: Int(byteCount))
        packet.byteLength = byteCount
        packet.packetCount = packetCount
        packet.packetDescriptions?.update(from: descriptions, count: Int(packetCount))
        packets.append(packet)
    }

    // MARK: Conversion

    private func makeConverter(from format: AVAudioFormat) throws {
        guard let made = AVAudioConverter(from: format, to: Self.outputFormat) else { throw SpeechPlaybackError.invalidAudio }
        made.downmix = true
        converter = made
    }

    /// Feeds `inputs` and collects all output they produce. `then` says what follows them: `.noDataNow` keeps the
    /// converter's history for the next call, `.endOfStream` flushes it.
    private func convert(_ inputs: [AVAudioBuffer], then end: AVAudioConverterInputStatus) throws -> Data {
        guard let converter else { throw SpeechPlaybackError.invalidAudio }
        var remaining = inputs[...]
        var result = Data()
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: Self.outputFormat, frameCapacity: 24_000) else {
                throw SpeechPlaybackError.invalidAudio
            }
            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, inputStatus in
                guard let next = remaining.popFirst() else {
                    inputStatus.pointee = end
                    return nil
                }
                inputStatus.pointee = .haveData
                return next
            }
            if let samples = output.int16ChannelData?[0], output.frameLength > 0 {
                result.append(Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size))
            }
            switch status {
            case .haveData: continue
            case .inputRanDry, .endOfStream: return result
            case .error: throw SpeechPlaybackError.invalidAudio
            @unknown default: throw SpeechPlaybackError.invalidAudio
            }
        }
    }
}
