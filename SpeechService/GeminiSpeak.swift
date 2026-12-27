import Foundation

// MARK: - speak with Gemini

// Source: https://ai.google.dev/gemini-api/docs/speech-generation, checked with live calls on 2026-12-26. The answer is
// server-sent events with about 80 ms of raw 16-bit PCM each and no word times; `GeminiSegmenter` works those out.
// The whole chunk is one request, as the free tier counts requests: about 10 a day for each model.

enum GeminiModel: String {
    case flash = "gemini-3.8-flash-tts"
    case flashLite = "gemini-3.8-flash-lite-tts"
}

struct GeminiRequest: Encodable {
    struct Content: Encodable {
        struct Part: Encodable { let text: String }
        let role = "user"
        let parts: [Part]
    }
    /// The 3.8 models reject temperature, topP, topK and system instructions.
    struct GenerationConfig: Encodable {
        struct SpeechConfig: Encodable {
            struct VoiceConfig: Encodable { let voice: String }
            let voiceConfig: VoiceConfig
        }
        let responseModalities = ["AUDIO"]
        let speechConfig: SpeechConfig
    }
    let contents: [Content]
    let generationConfig: GenerationConfig

    init(text: String, voice: String) {
        contents = [Content(parts: [.init(text: geminiText(text))])]
        generationConfig = GenerationConfig(speechConfig: .init(voiceConfig: .init(voice: voice)))
    }
}

/// Puts `<`, `>` and `|` into words or punctuation. Gemini performs text in angle brackets as a tag, such as `<laugh>`,
/// and takes `|` for a listener's interjection. No word of the text is lost, so the text still matches what is heard.
func geminiText(_ text: String) -> String {
    let replacements = [
        ("<<+", " "),
        // A tag or a type parameter: `<div>`, `Array<String>`. The second pass is for one inside another.
        ("<(?![^<>\\n]*&&)([\\p{L}/!?_$][^<>\\n]*)>", " $1 "),
        ("<(?![^<>\\n]*&&)([\\p{L}/!?_$][^<>\\n]*)>", " $1 "),
        // A quoted line.
        ("(?m)^[ \\t]*(>(?!=)[ \\t]*)+", ""),
        ("[ \\t]*(<=|=<)[ \\t]*", " less than or equal to "),
        ("[ \\t]*>=[ \\t]*", " greater than or equal to "),
        ("[ \\t]*(<-+>|<=+>|[-=]+>|<-+)[ \\t]*", " to "),
        (">>+", " "),
        // A path through menus: `Settings > Privacy`.
        ("(?<=[\\p{L}\\p{N}])[ \\t]+>[ \\t]+(?=\\p{Lu}\\p{Ll})", ", "),
        ("[ \\t]*<[ \\t]*", " less than "),
        ("[ \\t]*>[ \\t]*", " greater than "),
        ("[ \\t]*\\|\\|[ \\t]*", " or "),
        // A table's edge, then its columns, or a pipe between commands.
        ("(?m)^[ \\t]*\\|[ \\t]*|[ \\t]*\\|[ \\t]*$", ""),
        ("[ \\t]*\\|[ \\t]*", ", "),
    ]
    guard text.contains(where: { "<>|".contains($0) }) else { return text }
    return replacements.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
}

private struct GeminiEvent: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                struct InlineData: Decodable {
                    let mimeType: String?
                    let data: String?
                }
                let inlineData: InlineData?
            }
            let parts: [Part]?
        }
        let content: Content?
        let finishReason: String?
    }
    struct PromptFeedback: Decodable { let blockReason: String? }
    let candidates: [Candidate]?
    let promptFeedback: PromptFeedback?
}

/// Turns Gemini's server-sent events into helper events. Pure: no network, no exit.
struct GeminiDecoder: SpeechStreamDecoder {
    private var lines = LineSplitter()
    private var segmenter: GeminiSegmenter
    /// Half a sample, when an event ends in the middle of one.
    private var remainder = Data()
    private enum StreamState { case open, done }
    private var streamState = StreamState.open
    private enum AudioState { case missing, received }
    private var audioState = AudioState.missing
    /// Set by `finish()` when Gemini said it was done but left out the end of the text, so that another voice speaks it.
    private(set) var failure: HelperFailure?

    /// `text` is the original text, whose words are the ones reported.
    init(text: String) {
        segmenter = GeminiSegmenter(text: text)
    }

    mutating func feed(_ data: Data) throws -> [OutEvent] {
        try lines.append(data).flatMap { try decode(line: $0) }
    }

    /// Call when the response ended. Throws when the stream was cut off or held no audio.
    mutating func finish() throws -> [OutEvent] {
        var events: [OutEvent] = []
        if let rest = lines.finish() { events = try decode(line: rest) }
        guard streamState == .done else { throw HelperFailure(502, "speech stream ended early") }
        guard audioState == .received else { throw HelperFailure(502, "no audio") }
        let (pieces, ending) = segmenter.finish()
        if ending == .early { failure = HelperFailure(502, "speech ended before the text") }
        return events + pieces.flatMap(Self.events)
    }

    private mutating func decode(line: String) throws -> [OutEvent] {
        guard line.hasPrefix("data:") else { return [] }
        let payload = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
        guard !payload.isEmpty else { return [] }
        if let failure = Self.failure(in: payload) { throw failure }
        guard let event = try? JSONDecoder().decode(GeminiEvent.self, from: payload) else {
            throw HelperFailure(502, "unreadable speech event")
        }
        // Without a reason it is only about safety ratings.
        if let reason = event.promptFeedback?.blockReason { throw HelperFailure(502, "blocked: \(reason)") }
        var pcm = remainder
        for candidate in event.candidates ?? [] {
            for part in candidate.content?.parts ?? [] {
                guard let inline = part.inlineData, let audio = inline.data, !audio.isEmpty else { continue }
                guard Self.isExpectedFormat(inline.mimeType) else { throw HelperFailure(502, "unexpected audio format") }
                guard let bytes = Data(base64Encoded: audio) else { throw HelperFailure(502, "invalid audio") }
                pcm.append(bytes)
                audioState = .received
            }
            if let reason = candidate.finishReason {
                guard reason == "STOP" else { throw HelperFailure(502, "speech stopped: \(reason)") }
                streamState = .done
            }
        }
        let whole = pcm.count / 2 * 2
        remainder = Data(pcm.dropFirst(whole))
        return segmenter.append(Data(pcm.prefix(whole))).flatMap(Self.events)
    }

    /// Words first: the app wants them no later than the audio they cover. Lines of a second or less keep the app's
    /// reader responsive.
    private static func events(_ piece: GeminiSegmenter.Piece) -> [OutEvent] {
        let second = GeminiSegmenter.sampleRate * 2
        let audio = stride(from: 0, to: piece.audio.count, by: second).map { start in
            OutEvent(audio: piece.audio.dropFirst(start).prefix(second).base64EncodedString())
        }
        return (piece.words.isEmpty ? [] : [OutEvent(words: piece.words)]) + audio
    }

    /// Such as "audio/l16; rate=24000; channels=1". Anything else would be noise, or play at the wrong speed.
    private static func isExpectedFormat(_ mimeType: String?) -> Bool {
        guard let type = mimeType?.lowercased().filter({ !$0.isWhitespace }) else { return true }
        let parameters = type.split(separator: ";")
        return parameters.first == "audio/l16"
            && parameters.allSatisfy { !$0.hasPrefix("rate=") || $0 == "rate=\(GeminiSegmenter.sampleRate)" }
            && parameters.allSatisfy { !$0.hasPrefix("channels=") || $0 == "channels=1" }
    }

    /// An error object in the stream, which has the same shape as the body of an HTTP error.
    private static func failure(in object: Data) -> HelperFailure? {
        guard let json = try? JSONSerialization.jsonObject(with: object) as? [String: Any], let error = json["error"] else { return nil }
        let status = (error as? [String: Any])?["code"] as? Int ?? 502
        let code = geminiErrorCode(object)
        return HelperFailure(helperStatus(http: status, code: code), code ?? "speech stream failed")
    }
}

/// The codes in a Gemini error body, joined: "INVALID_ARGUMENT API_KEY_INVALID", "RESOURCE_EXHAUSTED", ...
func geminiErrorCode(_ body: Data) -> String? {
    guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let error = json["error"] as? [String: Any] else { return nil }
    let reasons = (error["details"] as? [[String: Any]] ?? []).compactMap { $0["reason"] as? String }
    let parts = [error["status"] as? String].compactMap { $0 } + reasons
    return parts.isEmpty ? nil : parts.joined(separator: " ")
}

/// Sends 16-bit little-endian mono PCM at 24 kHz as `audio` events, word times as `words` events, then status 200.
func speakGemini(_ text: String, voice: String, model: GeminiModel, apiKey: String?) async throws {
    guard let key = credential(named: "GEMINI_API_KEY", supplied: apiKey) else {
        fail(428, "GEMINI_API_KEY is not set")
    }
    // Text without a single letter or digit has nothing to say, and asking would use up one of the day's requests.
    guard text.contains(where: { $0.isLetter || $0.isNumber }) else {
        try send(OutEvent(status: 200))
        return
    }
    let url = "https://generativelanguage.googleapis.com/v1beta/models/\(model.rawValue):streamGenerateContent?alt=sse"
    var request = URLRequest(url: URL(string: url)!)
    request.httpMethod = "POST"
    request.timeoutInterval = 60
    request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    request.httpBody = try JSONEncoder().encode(GeminiRequest(text: text, voice: voice))

    try await relaySpeech(request, decoder: GeminiDecoder(text: text), errorCode: geminiErrorCode)
}
