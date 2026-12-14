import Foundation

// MARK: - speak with Cartesia

// Sources: https://docs.cartesia.ai/api-reference/tts/sse.md and api-errors.md. The request asks for raw 16-bit PCM
// at 24 kHz and word timestamps. UNCONFIRMED (no live call was made): whether `timestamps` events run from the start of
// the request or restart per event; `WordTimebase` handles both.

private struct CartesiaRequest: Encodable {
    struct Voice: Encodable { let id: String }
    struct OutputFormat: Encodable {
        let container = "raw"
        let encoding = "pcm_s16le"
        let sample_rate = 24_000
    }
    /// Sent only for a speed other than 1.
    struct GenerationConfig: Encodable { let speed: Double }
    let model_id = "sonic-3.6"
    let transcript: String
    let voice: Voice
    let generation_config: GenerationConfig?
    let language = "en"
    let output_format = OutputFormat()
    let add_timestamps = true
}

private struct CartesiaEvent: Decodable {
    struct WordTimestamps: Decodable {
        let words: [String]?
        let start: [Double]?
        let end: [Double]?
    }
    let type: String?
    let data: String?
    let word_timestamps: WordTimestamps?
    let status_code: Int?
    let error_code: String?
    let title: String?
}

/// Turns Cartesia's server-sent events into helper events. Pure: no network, no exit.
struct CartesiaDecoder: SpeechStreamDecoder {
    private var lines = LineSplitter()
    private var timebase = WordTimebase()
    private enum StreamState { case open, done }
    private var streamState = StreamState.open

    /// Decodes one piece of the response body.
    mutating func feed(_ data: Data) throws -> [OutEvent] {
        try lines.append(data).flatMap { try decode(line: $0) }
    }

    /// Call when the response ended. Throws when the stream stopped before Cartesia said it was done.
    mutating func finish() throws -> [OutEvent] {
        var events: [OutEvent] = []
        if let rest = lines.finish() { events = try decode(line: rest) }
        guard streamState == .done else { throw HelperFailure(502, "speech stream ended early") }
        return events
    }

    private mutating func decode(line: String) throws -> [OutEvent] {
        // Only `data:` lines carry events; `event:` names repeat the type inside the data, and `:` lines are comments.
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty else { return [] }
        guard let event = try? JSONDecoder().decode(CartesiaEvent.self, from: Data(payload.utf8)) else {
            throw HelperFailure(502, "unreadable speech event")
        }
        switch event.type {
        case "chunk":
            guard let audio = event.data, !audio.isEmpty else { return [] }
            guard Data(base64Encoded: audio) != nil else { throw HelperFailure(502, "invalid audio") }
            return [OutEvent(audio: audio)]
        case "timestamps":
            guard let stamps = event.word_timestamps else { return [] }
            let words = timedWords(stamps)
            return words.isEmpty ? [] : [OutEvent(words: words)]
        case "done":
            streamState = .done
            return []
        case "error":
            throw HelperFailure(helperStatus(http: event.status_code ?? 502, code: event.error_code), event.error_code ?? event.title)
        default:
            return []  // phoneme timestamps and future event types
        }
    }

    private mutating func timedWords(_ stamps: CartesiaEvent.WordTimestamps) -> [WordOut] {
        guard let words = stamps.words, let starts = stamps.start, let ends = stamps.end else { return [] }
        let count = min(words.count, starts.count, ends.count)
        // Drop empty words and non-finite times, keeping the three arrays in step.
        let kept = (0..<count).filter {
            !words[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && starts[$0].isFinite && ends[$0].isFinite
        }
        guard !kept.isEmpty else { return [] }
        let timed = timebase.absolute(starts: kept.map { starts[$0] }, ends: kept.map { ends[$0] })
        return kept.enumerated().map { position, index in
            WordOut(
                w: words[index].trimmingCharacters(in: .whitespacesAndNewlines),
                s: timed.starts[position],
                e: timed.ends[position]
            )
        }
    }
}

/// The error code in a Cartesia HTTP error body (`error_code`), if the body has one.
func cartesiaErrorCode(_ body: Data) -> String? {
    (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error_code"] as? String
}

/// Sends 16-bit little-endian mono PCM at 24 kHz as `audio` events, word times as `words` events, then status 200.
func speakCartesia(_ text: String, voice: String, speed: Double, apiKey: String?) async throws {
    guard let key = credential(named: "CARTESIA_API_KEY", supplied: apiKey) else {
        fail(428, "CARTESIA_API_KEY is not set")
    }
    var request = URLRequest(url: URL(string: "https://api.cartesia.ai/tts/sse")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 60
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("2026-08-14", forHTTPHeaderField: "Cartesia-Version")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    request.httpBody = try JSONEncoder().encode(CartesiaRequest(
        transcript: text, voice: .init(id: voice), generation_config: speed == 1 ? nil : .init(speed: speed)))

    try await relaySpeech(request, decoder: CartesiaDecoder(), errorCode: cartesiaErrorCode)
}
