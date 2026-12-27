// From the repository root, run
// swiftc -O SpeechService/{GeminiSpeak,GeminiTiming,SiriTiming,HelperProtocol,Credentials,OutputControl}.swift CueTip/WordAligner.swift Tests/GeminiSpeechTests.swift -o /tmp/cue-tip-gemini-tests && /tmp/cue-tip-gemini-tests
//
// scripts/check-gemini.sh also uses it on real speech:
//   request <text file> <voice>                              prints the body of the request for the text
//   replay <text file> <pcm file>                            prints the helper's output for recorded sound
//   sound <ndjson> <pcm file>                                writes the sound in the helper's output to a file
//   compare <text file> <ndjson> <whisper json> <silences>   checks the word times, and prints the numbers; exits
//                                                            with 3 when Whisper's own times are not good enough
import AVFoundation
import Foundation

@main
enum GeminiSpeechTests {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "request" where arguments.count == 3:
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            print(String(decoding: try encoder.encode(GeminiRequest(text: try read(arguments[1]), voice: arguments[2])), as: UTF8.self))
        case "replay" where arguments.count == 3:
            for event in try replay(text: try read(arguments[1]), pcm: try Data(contentsOf: URL(fileURLWithPath: arguments[2]))) {
                try send(event)
            }
            try send(OutEvent(status: 200))
        case "sound" where arguments.count == 3:
            struct Line: Decodable { let audio: Data? }
            let sound = try read(arguments[1]).split(separator: "\n").reduce(into: Data()) {
                $0 += try JSONDecoder().decode(Line.self, from: Data($1.utf8)).audio ?? Data()
            }
            try sound.write(to: URL(fileURLWithPath: arguments[2]))
        case "compare" where arguments.count == 5:
            let comparison = try TimingComparison(
                text: read(arguments[1]), output: read(arguments[2]),
                whisper: Data(contentsOf: URL(fileURLWithPath: arguments[3])), silences: read(arguments[4]))
            switch comparison.report() {
            case .passed: exit(0)
            case .failed: exit(1)
            case .noReference: exit(3)
            }
        case nil:
            requestBody()
            neutralisedText()
            networkCuts()
            brokenStreams()
            statuses()
            realSpeech()
            syntheticSpeech()
            longSentence()
            oddSound()
            stoppedEarly()
            failurePartway()
            noSpaces()
            print("Gemini speech tests passed")
        default:
            print("unknown arguments")
            exit(2)
        }
    }

    static func read(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }

    // MARK: Request

    static func requestBody() {
        let body = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(GeminiRequest(text: "Hello.", voice: "Kore"))) as! NSDictionary
        precondition(body == [
            "contents": [["role": "user", "parts": [["text": "Hello."]]]],
            "generationConfig": ["responseModalities": ["AUDIO"], "speechConfig": ["voiceConfig": ["voice": "Kore"]]],
        ] as NSDictionary)
    }

    static func neutralisedText() {
        let cases = [
            ("Plain text, 100% unchanged.\n\nTwo  spaces.", "Plain text, 100% unchanged.\n\nTwo  spaces."),
            ("if a < b then", "if a less than b then"),
            ("a<5 and b>=6", "a less than 5 and b greater than or equal to 6"),
            ("a <= b || c", "a less than or equal to b or c"),
            ("if a<b && c>d", "if a less than b && c greater than d"),
            ("main -> dev", "main to dev"),
            ("an Array<String> here", "an Array String  here"),
            ("Map<String, Array<Int>> here", "Map String, Array Int   here"),
            ("<whispers>Quiet</whispers> now", " whispers Quiet /whispers  now"),
            ("Open Settings > Privacy > Screen Recording.", "Open Settings, Privacy, Screen Recording."),
            ("> A quoted line.\n> Another.", "A quoted line.\nAnother."),
            ("cat log | grep error", "cat log, grep error"),
            ("| Name | Size |\n| Kore | 3 |", "Name, Size\nKore, 3"),
            ("a |b| c <3 <<EOF >>", "a, b, c less than 3  EOF  "),
        ]
        for (text, expected) in cases {
            let sent = geminiText(text)
            precondition(sent == expected, "\(text) became \(sent)")
            precondition(!sent.contains { "<>|".contains($0) })
            // Every word is still there, in order.
            var rest = Substring(sent)
            for word in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                guard let range = rest.range(of: word) else { preconditionFailure("\(text) lost \(word)") }
                rest = rest[range.upperBound...]
            }
        }
    }

    // MARK: Decoding

    static let shortText = "Café is open. It closes at nine."

    static func event(audio: Data, finish: String? = nil) -> String {
        let reason = finish.map { ",\"finishReason\":\"\($0)\"" } ?? ""
        return "data: {\"candidates\":[{\"content\":{\"parts\":[{\"inlineData\":{\"mimeType\":\"audio/l16; rate=24000; channels=1\","
            + "\"data\":\"\(audio.base64EncodedString())\"}}],\"role\":\"model\"}\(reason)}],\"modelVersion\":\"é🙂\"}\r\n\r\n"
    }

    static let stop = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"\"}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{}}\r\n\r\n"

    static func decode(_ stream: String, text: String = shortText, piece: Int = .max) throws -> [OutEvent] {
        var decoder = GeminiDecoder(text: text)
        let bytes = Data(stream.utf8)
        var events: [OutEvent] = []
        for start in stride(from: 0, to: bytes.count, by: min(piece, max(1, bytes.count))) {
            events += try decoder.feed(bytes[start..<min(bytes.count, start + min(piece, bytes.count))])
        }
        events += try decoder.finish()
        if let failure = decoder.failure { throw failure }
        return events
    }

    static func failure(_ stream: String) -> HelperFailure? {
        do {
            _ = try decode(stream)
            return nil
        } catch {
            return error as? HelperFailure
        }
    }

    static func networkCuts() {
        let sound = Speech(shortText).pcm
        // Events of odd lengths, so samples are split between them too.
        var stream = ": comment\r\n\r\n"
        var start = 0
        for size in sequence(first: 333, next: { $0 }) {
            guard start < sound.count else { break }
            stream += event(audio: sound[start..<min(sound.count, start + size)])
            start += size
        }
        let whole = try! decode(stream + stop)
        check(whole, text: shortText, sound: sound)
        for piece in [1, 2, 3, 7, 1_000, 4_096] {
            precondition(lines(try! decode(stream + stop, piece: piece)) == lines(whole), "cut every \(piece) bytes")
        }
        // The last event can carry sound, and the stream can end without a line break.
        let joined = try! decode(event(audio: sound, finish: "STOP").trimmingCharacters(in: .newlines))
        check(joined, text: shortText, sound: sound)
    }

    static func lines(_ events: [OutEvent]) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return events.map { String(decoding: try! encoder.encode($0), as: UTF8.self) }
    }

    static func brokenStreams() {
        let sound = event(audio: Speech(shortText).pcm)
        precondition(failure(sound + stop) == nil)
        precondition(failure(sound)?.status == 502, "no finishReason")
        precondition(failure("")?.status == 502)
        precondition(failure(stop) == HelperFailure(502, "no audio"))
        for reason in ["SAFETY", "MAX_TOKENS", "OTHER"] {
            precondition(failure(sound + event(audio: Data([0, 0]), finish: reason)) == HelperFailure(502, "speech stopped: \(reason)"))
        }
        precondition(failure("data: {\"promptFeedback\":{\"blockReason\":\"PROHIBITED_CONTENT\"}}\n\n")?.status == 502)
        // A rating without a reason is not a block.
        let ratings = "data: {\"promptFeedback\":{\"safetyRatings\":[{\"probability\":\"NEGLIGIBLE\"}]},\"candidates\":[]}\n\n"
        precondition(failure(ratings + sound + stop) == nil)
        precondition(failure(sound + "data: {\"candidates\":\n\n") == HelperFailure(502, "unreadable speech event"))
        precondition(failure("data: {\"candidates\":[{\"content\":{\"parts\":[{\"inlineData\":{\"data\":\"?!\"}}]}}]}\n\n")
            == HelperFailure(502, "invalid audio"))
        precondition(failure(sound.replacingOccurrences(of: "rate=24000", with: "rate=48000") + stop)
            == HelperFailure(502, "unexpected audio format"))
        precondition(failure(sound + "data: {\"error\":{\"code\":429,\"status\":\"RESOURCE_EXHAUSTED\"}}\n\n")
            == HelperFailure(429, "RESOURCE_EXHAUSTED"))
        precondition(failure("data: {\"error\":{\"code\":503,\"status\":\"UNAVAILABLE\"}}\n\n")?.status == 503)
    }

    static func statuses() {
        func status(_ http: Int, _ state: String, reason: String? = nil) -> Int {
            let details = reason.map { ",\"details\":[{\"@type\":\"type.googleapis.com/google.rpc.ErrorInfo\",\"reason\":\"\($0)\"},{\"links\":[]}]" } ?? ""
            let body = "{\"error\":{\"code\":\(http),\"message\":\"secret\",\"status\":\"\(state)\"\(details)}}"
            return helperStatus(http: http, code: geminiErrorCode(Data(body.utf8)))
        }
        precondition(status(400, "INVALID_ARGUMENT", reason: "API_KEY_INVALID") == 401)
        precondition(status(400, "INVALID_ARGUMENT") == 400)
        precondition(status(401, "UNAUTHENTICATED") == 401)
        precondition(status(402, "FAILED_PRECONDITION") == 402)
        precondition(status(403, "PERMISSION_DENIED") == 401)
        precondition(status(429, "RESOURCE_EXHAUSTED") == 429)
        precondition(status(500, "INTERNAL") == 502)
        precondition(status(503, "UNAVAILABLE") == 503)
        precondition(helperStatus(http: 429, code: geminiErrorCode(Data("<html>".utf8))) == 429)
    }

    // MARK: Word times

    /// Runs sound through the segmenter in pieces of 80 ms, as Gemini sends it.
    static func replay(text: String, pcm: Data) throws -> [OutEvent] {
        var stream = GeminiDecoder(text: text)
        var events: [OutEvent] = []
        for start in stride(from: 0, to: pcm.count, by: 3_840) {
            events += try stream.feed(Data(event(audio: pcm[start..<min(pcm.count, start + 3_840)]).utf8))
        }
        events += try stream.feed(Data(stop.utf8)) + stream.finish()
        if let failure = stream.failure { throw failure }
        return events
    }

    struct Result {
        var words: [WordOut] = []
        var ending = GeminiSegmenter.Ending.complete
        /// How much sound had come in when the first piece was given out, and the most that was ever held back.
        var firstRelease = Double.infinity
        var longestHold = 0.0
    }

    /// What must hold for any text and any sound: nothing lost, and each word no later than its sound.
    @discardableResult
    static func check(_ events: [OutEvent], text: String, sound: Data) -> [WordOut] {
        var audio = Data()
        var words: [WordOut] = []
        for event in events {
            if let new = event.words { words += new }
            if let piece = event.audio { audio += Data(base64Encoded: piece)! }
        }
        precondition(audio == sound, "sound changed")
        checkWords(words, text: text, seconds: Double(sound.count) / 48_000)
        return words
    }

    static func checkWords(_ words: [WordOut], text: String, seconds: Double) {
        let expected = text.split(whereSeparator: \.isWhitespace).map(normalized).filter { !$0.isEmpty }
        let found = words.map { normalized(Substring($0.w)) }.filter { !$0.isEmpty }
        precondition(expected == found, "words changed")
        var latest = 0.0
        for word in words {
            precondition(word.s >= latest && word.e >= word.s && word.e <= seconds + 0.000_1, "\(word) after \(latest), of \(seconds)")
            latest = word.s
        }
    }

    static func run(_ text: String, _ sound: Data, step: Int = 3_840) -> Result {
        var segmenter = GeminiSegmenter(text: text)
        var result = Result()
        var given = Data()
        func take(_ pieces: [GeminiSegmenter.Piece], after heard: Int) {
            for piece in pieces {
                if result.firstRelease == .infinity { result.firstRelease = Double(heard) / 48_000 }
                given += piece.audio
                result.words += piece.words
                // If the stream failed here, the words given out must be in the sound given out.
                precondition(piece.words.allSatisfy { $0.e <= Double(given.count) / 48_000 + 0.000_1 }, "word without its sound")
            }
            result.longestHold = max(result.longestHold, Double(heard - given.count) / 48_000)
        }
        for start in stride(from: 0, to: sound.count, by: step) {
            let end = min(sound.count, start + step)
            take(segmenter.append(sound[start..<end]), after: end)
        }
        let (pieces, ending) = segmenter.finish()
        take(pieces, after: sound.count)
        result.ending = ending
        precondition(given == sound, "sound changed")
        let spoken = ending == .complete ? text
            : text.split(whereSeparator: \.isWhitespace).prefix(result.words.count).joined(separator: " ")
        checkWords(result.words, text: spoken, seconds: Double(sound.count) / 48_000)
        return result
    }

    static let realText = "The build passed on the second try. I changed three files, and all forty two tests are green. "
        + "You still need to approve the release before Friday."

    static func realSpeech() {
        let file = try! AVAudioFile(forReading: URL(fileURLWithPath: "Tests/Fixtures/gemini-speech.flac"),
                                    commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try! file.read(into: buffer)
        let sound = Data(bytes: buffer.int16ChannelData![0], count: Int(buffer.frameLength) * 2)
        let result = run(realText, sound)
        // The sentences start where the pauses end.
        precondition(abs(result.words[7].s - 2.09) < 0.05 && result.words[7].w == "I")
        precondition(abs(result.words[18].s - 5.59) < 0.05 && result.words[18].w == "You")
        precondition(result.firstRelease < 2.5, "first sentence held for \(result.firstRelease) s")
        check(try! replay(text: realText, pcm: sound), text: realText, sound: sound)
    }

    static let passage = """
        The update is done, and the app builds again. I moved the settings into their own file, which is called \
        SpeechSettings.swift, and removed 214 lines that nothing used. All good. Tests pass. Nothing else changed. \
        There is one thing left, though: the release notes still say version 2.4.1, so somebody has to correct them \
        before the announcement goes out on Friday.

        Next, the slow start. It came from reading every voice twice, once for the list and once for the menu. The \
        list is now read a single time and kept in memory. That saves about 300 milliseconds, most of it on older Macs.

        Would you like me to look at the menu as well? It has the same problem, but fewer people notice it.


        """

    static func syntheticSpeech() {
        let long = String(repeating: passage, count: 4)
        for seed in 1...6 as ClosedRange<UInt64> {
            let speech = Speech(long, seed: seed, pace: [0.8, 0.9, 1, 1.1, 1.2, 1.3][Int(seed) - 1])
            let result = run(long, speech.pcm)
            precondition(result.ending == .complete)
            let errors = zip(result.words, speech.starts).map { abs($0.s - $1) }.sorted()
            precondition(errors[errors.count / 2] < 0.15 && errors[errors.count * 9 / 10] < 0.4,
                         "seed \(seed): \(errors[errors.count / 2]), \(errors[errors.count * 9 / 10])")
            // No drift: the last words are as close as the first.
            precondition(zip(result.words, speech.starts).suffix(20).allSatisfy { abs($0.s - $1) < 1 })
            precondition(result.firstRelease < 8 && result.longestHold < 14, "\(result.firstRelease), \(result.longestHold)")
        }
        // Sentences that run on, and pauses in the middle of them.
        for style in [Speech.Pauses.none, .extra] {
            for seed in 1...4 as ClosedRange<UInt64> {
                let speech = Speech(long, seed: seed, pauses: style)
                let result = run(long, speech.pcm)
                precondition(result.longestHold < 14 && result.ending == .complete)
                let errors = zip(result.words, speech.starts).map { abs($0.s - $1) }.sorted()
                if style == .extra { precondition(errors[errors.count / 2] < 0.3 && errors[errors.count * 9 / 10] < 1, "\(errors[errors.count * 9 / 10])") }
            }
        }
    }

    static func longSentence() {
        let text = (1...600).map { "word\($0 % 7)" }.joined(separator: " ")
        let result = run(text, Speech(text).pcm)
        precondition(result.firstRelease < 14 && result.longestHold < 14)
    }

    static func oddSound() {
        for text in [shortText, "Hi", "\u{2014} 🙂 Yes. \u{2014}", "? !"] {
            for size in [2, 480, 482, 100_000] {
                _ = run(text, Data(count: size))
                _ = run(text, Data(repeating: 37, count: size), step: 98)
            }
        }
    }

    static func stoppedEarly() {
        for seed in 1...6 as ClosedRange<UInt64> {
            let speech = Speech(passage, seed: seed)
            for part in [0.25, 0.5, 0.8] {
                let half = Data(speech.pcm.prefix(Int(Double(speech.pcm.count) * part) / 2 * 2))
                let result = run(passage, half)
                // Only the words that were spoken are given out, so that another voice speaks the rest.
                let spoken = speech.starts.filter { $0 < Double(half.count) / 48_000 }.count
                precondition(result.ending == .early && abs(result.words.count - spoken) <= 3,
                             "\(result.words.count) words of \(spoken), \(result.ending)")
                let errors = zip(result.words, speech.starts).map { abs($0.s - $1) }.sorted()
                precondition(errors[errors.count * 9 / 10] < 0.6, "\(errors[errors.count * 9 / 10])")
            }
        }
        // The app hears of it after the last sound.
        let speech = Speech(passage)
        let half = Data(speech.pcm.prefix(speech.pcm.count / 4 * 2))
        var decoder = GeminiDecoder(text: passage)
        let events = try! decoder.feed(Data((event(audio: half) + stop).utf8)) + decoder.finish()
        precondition(decoder.failure == HelperFailure(502, "speech ended before the text"))
        precondition(events.reduce(Data()) { $0 + Data(base64Encoded: $1.audio ?? "")! } == half)
        // Speech that is not in the text goes through too.
        let more = Speech(passage + passage)
        precondition(run(passage, more.pcm).longestHold < 14)
        // So do silence and noise.
        precondition(run(passage, Data(count: 48_000 * 30)).ending == .early)
        _ = run(passage, Data(count: 4))
        _ = run(passage, Data(repeating: 37, count: 48_000 * 30))
    }

    /// Runs the first `part` of the sound, then breaks off as a lost connection does. Returns how many seconds were
    /// given out, how many words, and where in the text the app carries on.
    static func fail(_ text: String, _ sound: Data, after part: Double) -> (heard: Double, words: Int, resume: Int) {
        var decoder = GeminiDecoder(text: text)
        var events: [OutEvent] = []
        for start in stride(from: 0, to: Int(Double(sound.count) * part) - 3_840, by: 3_840) {
            events += try! decoder.feed(Data(event(audio: sound[start..<start + 3_840]).utf8))
        }
        precondition((try? decoder.finish()) == nil)
        // As the app does: match the words, then drop those whose sound did not arrive.
        var aligner = WordAligner(text: text)
        let words = events.flatMap { $0.words ?? [] }
        aligner.align(words.map { WordTiming(word: $0.w, start: $0.s, end: $0.e) },
                      in: NSRange(location: 0, length: text.utf16.count), timeOffset: 0)
        let heard = events.reduce(0.0) { $0 + Double(Data(base64Encoded: $1.audio ?? "")!.count) / 48_000 }
        return (heard, words.count, aligner.discardWords(after: heard, textOffset: 0))
    }

    static func failurePartway() {
        let (heard, words, resume) = fail(passage, Speech(passage).pcm, after: 0.5)
        let before = (passage as NSString).substring(to: resume).split(whereSeparator: \.isWhitespace).count
        precondition(heard > 5 && before == words, "resumed after \(before) of \(words) words")
    }

    /// A line of Chinese is a single "word", longer than the most sound that is held back.
    static func noSpaces() {
        let lines = [
            "更新已经完成，应用现在可以正常构建了。我把设置移到了单独的文件里，还删掉了两百多行没有用到的代码。所有测试都通过了。",
            "接下来是启动太慢的问题。原因是每个声音都读取了两次，一次用于列表，一次用于菜单。现在只读取一次，然后保存在内存里。这样大约节省了三百毫秒。",
            "还有一件事需要你决定。发布说明里写的仍然是旧版本号，所以在星期五公布之前必须有人改过来！你想让我来改吗？",
            "菜单也有同样的问题，但是注意到的人比较少；我可以顺便一起修好。改动不大，风险也很低。",
            "最后，旧电脑需要一点时间来重建转换器，这段时间里没有声音。我测到的时间不到半秒，看起来没有问题。不过你可以用自己的耳机再试一次。",
            "如果没有别的意见，我就打开一个合并请求。你也可以先看看改动，然后再告诉我怎么做。",
        ]
        let text = lines.joined(separator: "\n\n")
        for seed in 1...6 as ClosedRange<UInt64> {
            let speech = Speech(text, seed: seed, pace: [0.9, 1.1, 1.3, 1.4, 1.5, 1.6][Int(seed) - 1])
            let result = run(text, speech.pcm)
            let errors = zip(result.words, speech.starts).map { abs($0.s - $1) }
            precondition(errors.max()! < 0.6 && result.ending == .complete, "seed \(seed): \(errors)")
            precondition(result.longestHold < 14 && result.firstRelease < 14)

            // The app carries on at the start of the line that was cut off.
            for part in [0.35, 0.55, 0.75] {
                let (heard, words, resume) = fail(text, speech.pcm, after: part)
                let next = speech.starts.dropFirst().filter { $0 < heard + 0.1 }.count
                let end = next == 0 ? 0 : lines[..<next].joined(separator: "\n\n").utf16.count - 1
                precondition(words == next && resume == end, "seed \(seed): resumed at \(resume), not \(end)")
            }
        }
        // And without any punctuation to go by.
        let endless = String(repeating: "更新已经完成应用现在可以正常构建了", count: 20)
        let result = run(endless, Speech(endless).pcm)
        precondition(result.longestHold < 14 && result.words.count == 1 && result.words[0].s < 0.2)
        _ = run(endless + " " + endless, Speech(endless + " " + endless, pace: 1.3).pcm)
    }

    static func normalized(_ word: Substring) -> String {
        String(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

/// Made-up speech with known word times: a burst of noise for each word, and pauses at the punctuation.
private struct Speech {
    enum Pauses { case usual, none, extra }
    private(set) var pcm = Data()
    private(set) var starts: [Double] = []
    private var random: UInt64

    init(_ text: String, seed: UInt64 = 1, pace: Double = 1, pauses: Pauses = .usual) {
        random = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        add(seconds: 0.05, level: 8)
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            for (index, word) in words.enumerated() {
                starts.append(Double(pcm.count) / 48_000)
                // Chinese has its pauses inside a "word".
                var part = ""
                for character in word.dropLast() {
                    part.append(character)
                    guard "。！？，；".contains(character) else { continue }
                    speak(part, pace: pace)
                    add(seconds: "，；".contains(character) ? between(0.15, 0.35) : between(0.35, 0.6), level: 8)
                    part = ""
                }
                speak(part + String(word.last!), pace: pace)
                let isLast = index == words.count - 1
                switch pauses {
                case .none:
                    break
                case .usual, .extra:
                    if isLast {
                        add(seconds: between(0.5, 0.9), level: 8)
                    } else if ".?!".contains(word.last!) {
                        add(seconds: between(0.3, 0.6), level: 8)
                    } else if ",:;".contains(word.last!), between(0, 1) < 0.7 {
                        add(seconds: between(0.13, 0.35), level: 8)
                    } else if pauses == .extra, between(0, 1) < 0.06 {
                        add(seconds: between(0.15, 0.4), level: 8)
                    }
                }
            }
        }
    }

    private mutating func speak(_ text: String, pace: Double) {
        add(seconds: SiriSentence.weight(text) * 0.048 * pace * between(0.7, 1.35), level: 4_000)
    }

    private mutating func between(_ low: Double, _ high: Double) -> Double {
        random ^= random << 13
        random ^= random >> 7
        random ^= random << 17
        return low + Double(random % 10_000) / 10_000 * (high - low)
    }

    private mutating func add(seconds: Double, level: Double) {
        let samples = (0..<Int(seconds * 24_000)).map { _ in Int16(between(-level, level)).littleEndian }
        pcm.append(samples.withUnsafeBytes { Data($0) })
    }
}

/// Checks the helper's word times on real speech against Whisper's.
private struct TimingComparison {
    enum Outcome { case passed, failed, noReference }
    private struct Heard {
        var text: String
        let start: Double
    }

    private let text: String
    private let words: [WordOut]
    private let heard: [Heard]
    private let silences: [(start: Double, end: Double)]

    init(text: String, output: String, whisper: Data, silences: String) throws {
        struct Line: Decodable {
            struct Word: Decodable { let w: String; let s: Double; let e: Double }
            let words: [Word]?
        }
        self.text = text
        words = try output.split(separator: "\n").flatMap { line in
            try JSONDecoder().decode(Line.self, from: Data(line.utf8)).words ?? []
        }.map { WordOut(w: $0.w, s: $0.s, e: $0.e) }
        self.silences = silences.split(separator: "\n").compactMap { line in
            let times = line.split(separator: " ").compactMap { Double($0) }
            return times.count == 2 ? (times[0], times[1]) : nil
        }
        struct Transcript: Decodable {
            struct Segment: Decodable {
                struct Token: Decodable { let text: String; let t_dtw: Int }
                let tokens: [Token]
            }
            let transcription: [Segment]
        }
        // whisper.cpp stamps a token with the time at which the next one starts, in hundredths of a second.
        var next = 0.0
        var heard: [Heard] = []
        // The JSON can hold half a character in a token, so it is read leniently.
        let json = Data(String(decoding: whisper, as: UTF8.self).utf8)
        for token in try JSONDecoder().decode(Transcript.self, from: json).transcription.flatMap(\.tokens)
        where !token.text.hasPrefix("[_") {
            if token.text.hasPrefix(" ") || heard.isEmpty {
                heard.append(Heard(text: token.text, start: next))
            } else {
                heard[heard.count - 1].text += token.text
            }
            if token.t_dtw >= 0 { next = Double(token.t_dtw) / 100 }
        }
        self.heard = heard
    }

    func report() -> Outcome {
        let expected = text.split(whereSeparator: \.isWhitespace).map(GeminiSpeechTests.normalized).filter { !$0.isEmpty }
        let spoken = words.filter { !GeminiSpeechTests.normalized(Substring($0.w)).isEmpty }
        guard spoken.map({ GeminiSpeechTests.normalized(Substring($0.w)) }) == expected else {
            print("  FAIL  the words reported are not the words of the text")
            return .failed
        }

        // Whisper's own times are only worth comparing with if its sentences start at pauses. Gemini's can be as short as
        // 0.13 s between sentences. A breath in the middle of a pause splits it in two.
        let pauses = silences.reduce(into: [(start: Double, end: Double)]()) { pauses, silence in
            if let last = pauses.last, silence.start - last.end < 0.3 {
                pauses[pauses.count - 1].end = silence.end
            } else {
                pauses.append(silence)
            }
        }
        let sentenceStarts = heard.indices.dropFirst().filter { ".?!".contains(heard[$0 - 1].text.last ?? " ") }.map { heard[$0].start }
        let atPauses = sentenceStarts.filter { start in pauses.contains { start > $0.start - 0.15 && start < $0.end + 0.15 } }.count
        let trust = sentenceStarts.isEmpty ? 0 : Double(atPauses) / Double(sentenceStarts.count)

        let pairs = matches(spoken.map { GeminiSpeechTests.normalized(Substring($0.w)) },
                            heard.map { GeminiSpeechTests.normalized(Substring($0.text)) })
        // A word cannot start during silence: it starts when the silence ends.
        let differences = pairs.map { mine, theirs -> Double in
            let start = heard[theirs].start
            let pause = silences.first { $0.start <= start && start < $0.end }
            return spoken[mine].s - (pause?.end ?? start)
        }
        let errors = differences.map(abs).sorted()
        let share = Double(pairs.count) / Double(max(1, spoken.count))
        // Speech that is missing, at the end or in the middle, shows as a run of words that Whisper did not hear. It
        // writes a few words its own way, but not many in a row.
        let marks = [-1] + pairs.map(\.0) + [spoken.count]
        let longestRun = zip(marks, marks.dropFirst()).map { $1 - $0 - 1 }.max() ?? 0
        let isEndHeard = (pairs.last?.0 ?? -1) >= spoken.count - 3
        func percentile(_ part: Double) -> Double {
            errors.isEmpty ? .infinity : errors[min(errors.count - 1, Int((part * Double(errors.count)).rounded(.up)) - 1)]
        }
        func row(_ name: String, _ value: String, _ limit: String, _ outcome: Outcome) {
            let mark: String
            switch outcome {
            case .passed: mark = "ok  "
            case .failed: mark = "FAIL"
            case .noReference: mark = "poor"
            }
            print("  \(mark)  " + name.padding(toLength: 34, withPad: " ", startingAt: 0)
                + value.padding(toLength: 12, withPad: " ", startingAt: 0) + limit)
        }
        let rows: [(String, String, String, Outcome)] = [
            ("Whisper's sentences at pauses", "\(atPauses) of \(sentenceStarts.count)", "at least 80%", trust >= 0.8 ? .passed : .noReference),
            ("words matched with Whisper", "\(pairs.count) of \(spoken.count)", "at least 95%", share >= 0.95 ? .passed : .failed),
            ("most words missing in a row", "\(longestRun)", "4", longestRun <= 4 ? .passed : .failed),
            ("one of the last 3 words heard", isEndHeard ? "yes" : "no", "yes", isEndHeard ? .passed : .failed),
            ("half the words within", String(format: "%.3f s", percentile(0.5)), "0.25 s", percentile(0.5) <= 0.25 ? .passed : .failed),
            ("90% of the words within", String(format: "%.3f s", percentile(0.9)), "0.6 s", percentile(0.9) <= 0.6 ? .passed : .failed),
        ]
        for (name, value, limit, outcome) in rows { row(name, value, limit, outcome) }
        let average = differences.reduce(0, +) / Double(max(1, differences.count))
        print(String(format: "        average difference %+.3f s, largest %.3f s", average, errors.last ?? 0))
        for (pair, difference) in zip(pairs, differences).sorted(by: { abs($0.1) > abs($1.1) }).prefix(5) {
            print(String(format: "        %+.2f s at %.2f s: %@", difference, spoken[pair.0].s, spoken[pair.0].w))
        }
        if rows[0].3 == .noReference { return .noReference }
        return rows.allSatisfy { $0.3 == .passed } ? .passed : .failed
    }

    /// The longest run of equal words, in order, in both lists.
    private func matches(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        var lengths = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() {
            for j in b.indices.reversed() {
                lengths[i][j] = a[i] == b[j] && !a[i].isEmpty ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j], !a[i].isEmpty, lengths[i][j] == lengths[i + 1][j + 1] + 1 {
                pairs.append((i, j))
                i += 1
                j += 1
            } else if lengths[i + 1][j] >= lengths[i][j + 1] { i += 1 } else { j += 1 }
        }
        return pairs
    }
}
