import AVFoundation
import Foundation

/// The format of every Siri request's audio: 16-bit mono PCM. The current voices speak at this rate.
let siriSampleRate = 48_000.0

/// Turns what the daemon sends into 16-bit PCM at one rate. New speech comes as PCM; a sentence it has said before
/// comes from its cache as Opus packets.
final class SiriDecoder {
    private let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: siriSampleRate, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var format = AudioStreamBasicDescription()

    func decode(_ data: Data, packets: [AudioStreamPacketDescription], format new: AudioStreamBasicDescription) throws -> [Int16] {
        if new.mFormatID == kAudioFormatLinearPCM, new.mSampleRate == siriSampleRate, new.mChannelsPerFrame == 1,
           new.mBitsPerChannel == 16, new.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian) == 0 {
            return data.withUnsafeBytes { raw in
                (0..<raw.count / 2).map { raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self) }
            }
        }
        if converter == nil || new.mFormatID != format.mFormatID || new.mSampleRate != format.mSampleRate {
            var description = new
            guard let input = AVAudioFormat(streamDescription: &description),
                  let made = AVAudioConverter(from: input, to: output) else {
                throw HelperFailure(SiriStatus.failed, "audio format")
            }
            converter = made
            format = new
        }
        guard let converter, let input = buffer(data, packets: packets, format: converter.inputFormat) else {
            throw HelperFailure(SiriStatus.failed, "audio packets")
        }
        return try pull(converter, input: input)
    }

    private func buffer(_ data: Data, packets: [AudioStreamPacketDescription], format: AVAudioFormat) -> AVAudioBuffer? {
        if format.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM {
            let size = Int(format.streamDescription.pointee.mBytesPerFrame)
            guard size > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(data.count / size)),
                  let target = pcm.mutableAudioBufferList.pointee.mBuffers.mData else { return nil }
            pcm.frameLength = pcm.frameCapacity
            data.copyBytes(to: target.assumingMemoryBound(to: UInt8.self), count: Int(pcm.frameLength) * size)
            return pcm
        }
        guard !packets.isEmpty,
              packets.allSatisfy({ $0.mStartOffset >= 0 && Int($0.mStartOffset) + Int($0.mDataByteSize) <= data.count }) else { return nil }
        let largest = packets.map { Int($0.mDataByteSize) }.max() ?? 1
        let compressed = AVAudioCompressedBuffer(
            format: format, packetCapacity: AVAudioPacketCount(packets.count),
            maximumPacketSize: max(largest, data.count / packets.count + 1))
        guard Int(compressed.byteCapacity) >= data.count, let descriptions = compressed.packetDescriptions else { return nil }
        data.copyBytes(to: compressed.data.assumingMemoryBound(to: UInt8.self), count: data.count)
        for (index, packet) in packets.enumerated() { descriptions[index] = packet }
        compressed.byteLength = UInt32(data.count)
        compressed.packetCount = AVAudioPacketCount(packets.count)
        return compressed
    }

    private enum Input { case waiting, given }

    private func pull(_ converter: AVAudioConverter, input: AVAudioBuffer) throws -> [Int16] {
        var samples: [Int16] = []
        var state = Input.waiting
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 8_192) else { return samples }
            var problem: NSError?
            let status = converter.convert(to: out, error: &problem) { _, inputStatus in
                if state == .given {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                state = .given
                inputStatus.pointee = .haveData
                return input
            }
            if status == .error { throw HelperFailure(SiriStatus.failed, "audio decoding") }
            if let data = out.int16ChannelData, out.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
            }
            if status != .haveData || out.frameLength == 0 { return samples }
        }
    }
}

/// The pause the daemon leaves between sentences when it is given several, measured at 0.23 to 0.37 s.
private func pauseLength(_ pause: SiriSentence.Pause) -> Double {
    switch pause {
    case .sentence: return 0.25
    case .paragraph: return 0.45
    }
}

/// How a sentence's word times reach the app.
private enum SiriDelivery {
    /// Times arrive before the sound they belong to, so both are passed on at once.
    case streamed
    /// The whole sentence is held back, to check or estimate its times before the app plays it.
    case held
}

/// Short sentences are the ones that the daemon may play from a recording, with times that do not fit.
private let heldSentenceWords = 5

func speakSiri(_ text: String, voice id: String) async throws {
    guard let voice = SiriVoice(id: id) else { fail(400, "unknown voice") }
    let service = try await withDeadline(15) { try SiriService() }
    let timesWords = try await service.timesWords(voice)
    var spoken = 0  // Samples sent so far.

    func sendAudio(_ samples: [Int16]) throws {
        guard !samples.isEmpty else { return }
        spoken += samples.count
        // Lines of a second or less keep the app's reader responsive.
        for start in stride(from: 0, to: samples.count, by: Int(siriSampleRate)) {
            let slice = samples[start..<min(start + Int(siriSampleRate), samples.count)]
            try send(OutEvent(audio: Array(slice).withUnsafeBytes { Data($0) }.base64EncodedString()))
        }
    }

    let sentences = SiriSentence.split(text)
    for (index, sentence) in sentences.enumerated() {
        let base = Double(spoken) / siriSampleRate
        let delivery: SiriDelivery = timesWords && sentence.tokens.count > heldSentenceWords ? .streamed : .held
        let decoder = SiriDecoder()
        var markers: [(start: Double, range: NSRange)] = []
        var samples: [Int16] = []
        var lastWord: WordOut?  // Waits for the end of the sentence, which is its end.
        var sentWords = 0

        func sendWords(_ starts: [Double?], length: Double?) throws {
            let known = zip(sentence.tokens, starts).compactMap { token, start in start.map { (token.word, base + $0) } }
            var words = known.indices.map { i in
                WordOut(w: known[i].0, s: known[i].1, e: i + 1 < known.count ? known[i + 1].1 : base + (length ?? 0))
            }
            if length == nil { lastWord = words.popLast() }
            sentWords += known.count
            if !words.isEmpty { try send(OutEvent(words: words)) }
        }

        for try await piece in try service.synthesize(sentence.spoken, voice: voice) {
            switch piece {
            case .markers(let new):
                markers += new
                if delivery == .streamed, sentWords == 0, let starts = sentence.starts(from: markers) {
                    try sendWords(starts, length: nil)
                }
            case .audio(let data, let packets, let format):
                let decoded = try decoder.decode(data, packets: packets, format: format)
                samples += decoded
                if delivery == .streamed { try sendAudio(decoded) }
            }
        }
        guard !samples.isEmpty else { throw HelperFailure(SiriStatus.failed, "no audio") }
        let length = Double(samples.count) / siriSampleRate
        if let last = lastWord {
            try send(OutEvent(words: [WordOut(w: last.w, s: last.s, e: max(last.s, base + length))]))
        } else if sentWords == 0 {
            let starts = sentence.starts(from: markers).flatMap { $0.contains { ($0 ?? 0) > length } ? nil : $0 }
            try sendWords(starts ?? sentence.estimatedStarts(samples: samples, sampleRate: siriSampleRate), length: length)
        }
        if delivery == .held { try sendAudio(samples) }
        if index + 1 < sentences.count {
            try sendAudio([Int16](repeating: 0, count: Int(pauseLength(sentence.pause) * siriSampleRate)))
        }
    }
    try send(OutEvent(status: 200))
}

// MARK: - Voices

func listSiriVoices() async throws {
    let service = try await withDeadline(15) { try SiriService() }
    let installed = try await service.installedVoices()
    let requested = (try? await service.requestedVoices()) ?? []
    let catalog = await withDeadline(15) { service.catalog() }

    var voices: [VoiceOut] = []
    for voice in installed {
        let entry = catalog.first { $0.voice.isSame(as: voice) }
        voices.append(VoiceOut(id: voice.id, name: entry?.label ?? voice.name, language: voice.language, size: entry?.size,
                               state: .installed, timing: try await service.timesWords(voice) ? .reported : .estimated,
                               quality: voice.quality, gender: entry?.gender))
    }
    for entry in catalog where !installed.contains(where: entry.voice.isSame) {
        voices.append(VoiceOut(id: entry.voice.id, name: entry.label, language: entry.voice.language, size: entry.size,
                               state: requested.contains(where: entry.voice.isSame) ? .requested : .available,
                               gender: entry.gender))
    }
    try send(OutEvent(voices: voices))
    try send(OutEvent(status: 200))
}

/// Asks for a voice and waits for it to arrive. macOS does the download and reports no progress. It carries on if this
/// process ends, and asking again only waits again.
func downloadSiriVoice(_ id: String) async throws {
    guard let voice = SiriVoice(id: id) else { fail(400, "unknown voice") }
    let service = try await withDeadline(15) { try SiriService() }
    try await service.request(voice)
    let deadline = Date().addingTimeInterval(3_600)
    while Date() < deadline {
        if try await service.installedVoices().contains(where: voice.isSame) {
            try send(OutEvent(status: 200))
            return
        }
        for _ in 0..<3 {
            // Sent even when empty: writing it fails, and ends this process, once the app is gone.
            try send(OutEvent(received: SiriDownloadFolder.receivedBytes(for: voice)))
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
    fail(SiriStatus.noReply, "download timed out")
}

/// macOS reports no progress for a voice, but unpacks it as it arrives into a folder that every process may read.
enum SiriDownloadFolder {
    private static let path = "/System/Library/AssetsV2/downloadDir"
    private static let voicePrefix = "com_apple_MobileAsset_UAF_Siri_TextToSpeech."

    /// The bytes of `voice` that have arrived. Several voices can be on their way at once, and their folders are named by
    /// hash, so a folder is matched by the asset name in its `Info.plist`, such as
    /// "com.apple.siri.tts.voice.en_US.en-US-G.natural.premium". Without one, a lone folder is taken to be the voice's.
    /// Nil before the download starts, once macOS moves the voice into place, and when the folder can't be told.
    static func receivedBytes(for voice: SiriVoice) -> Int64? {
        let root = URL(fileURLWithPath: path)
        let folders = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
            .filter { $0.hasPrefix(voicePrefix) }.map { root.appendingPathComponent($0) }
        let marker = ".\(voice.language.replacingOccurrences(of: "-", with: "_")).\(voice.name).".lowercased()
        let named = folders.map { (folder: $0, asset: assetName(in: $0)) }
        let folder: URL
        if let match = named.first(where: { $0.asset?.lowercased().contains(marker) == true }) {
            folder = match.folder
        } else if folders.count == 1, named[0].asset == nil {
            folder = folders[0]
        } else {
            return nil
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileAllocatedSizeKey]
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
        var bytes: Int64 = 0
        while let file = files?.nextObject() as? URL {
            // The allocated size grows while a file is being written; its length is set only at the end.
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            bytes += Int64(values.fileAllocatedSize ?? 0)
        }
        return bytes
    }

    /// The asset name in the first `Info.plist` within a few levels of `folder`, if there is one yet.
    private static func assetName(in folder: URL) -> String? {
        guard let paths = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return nil }
        while let url = paths.nextObject() as? URL {
            if paths.level > 3 { paths.skipDescendants(); continue }
            guard url.lastPathComponent == "Info.plist", let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            let properties = plist["MobileAssetProperties"] as? [String: Any]
            if let name = properties?["AssetSpecifier"] as? String ?? plist["CFBundleName"] as? String { return name }
        }
        return nil
    }
}

func withdrawSiriVoice(_ id: String) async throws {
    guard let voice = SiriVoice(id: id) else { fail(400, "unknown voice") }
    let service = try await withDeadline(15) { try SiriService() }
    try await service.withdraw(voice)
    try send(OutEvent(status: 200))
}
