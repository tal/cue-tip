import Foundation

// MARK: - speak with ElevenLabs

// Sources: https://elevenlabs.io/docs/api-reference/text-to-speech/stream-with-timestamps.md and voices/search.md.
// The model is eleven_multilingual_v2, the only one the timestamps page shows. UNCONFIRMED (no live call was made): the
// stream framing (the page says only "a stream of JSONs"; `JSONObjectFramer` accepts newline-delimited, `data:`-prefixed
// or pretty-printed), whether times continue across chunks (`WordTimebase` handles both), the sample format of
// `pcm_24000` (read as 16-bit little-endian mono), and timestamp support in other models.

private struct ElevenLabsRequest: Encodable {
    /// Sent only for a speed other than 1, so a voice's saved settings otherwise apply untouched.
    struct VoiceSettings: Encodable { let speed: Double }
    let text: String
    let model_id = "eleven_multilingual_v2"
    let voice_settings: VoiceSettings?
}

private struct ElevenLabsAlignment: Decodable {
    let characters: [String]?
    let character_start_times_seconds: [Double]?
    let character_end_times_seconds: [Double]?
}

private struct ElevenLabsChunk: Decodable {
    let audio_base64: String?
    let alignment: ElevenLabsAlignment?
    let normalized_alignment: ElevenLabsAlignment?
}

/// Turns ElevenLabs' stream of JSON chunks into helper events. Pure: no network, no exit.
///
/// Alignment is per character. Characters are grouped into words between whitespace, and a word that continues into
/// the next chunk is held until it ends. The alignment of the original text is used, and the normalized text's only
/// when the chunk has no other.
struct ElevenLabsDecoder: SpeechStreamDecoder {
    private var framer = JSONObjectFramer()
    private var timebase = WordTimebase()
    private var word = ""
    private var wordStart = 0.0
    private var wordEnd = 0.0
    private enum AudioState { case missing, received }
    private var audioState = AudioState.missing

    mutating func feed(_ data: Data) throws -> [OutEvent] {
        try framer.append(data).flatMap { try decode(object: $0) }
    }

    /// Call when the response ended: flushes the last word, and throws when the stream was cut off or held no audio.
    mutating func finish() throws -> [OutEvent] {
        guard !framer.hasPartialObject else { throw HelperFailure(502, "speech stream ended early") }
        guard audioState == .received else { throw HelperFailure(502, "no audio") }
        let last = flushWord()
        return last.map { [OutEvent(words: [$0])] } ?? []
    }

    private mutating func decode(object: Data) throws -> [OutEvent] {
        if let failure = Self.failure(in: object) { throw failure }
        guard let chunk = try? JSONDecoder().decode(ElevenLabsChunk.self, from: object) else {
            throw HelperFailure(502, "unreadable speech event")
        }
        var events: [OutEvent] = []
        // Words first: the app wants them no later than the audio they cover.
        if let alignment = chunk.alignment ?? chunk.normalized_alignment {
            let words = group(alignment)
            if !words.isEmpty { events.append(OutEvent(words: words)) }
        }
        if let audio = chunk.audio_base64, !audio.isEmpty {
            guard Data(base64Encoded: audio) != nil else { throw HelperFailure(502, "invalid audio") }
            audioState = .received
            events.append(OutEvent(audio: audio))
        }
        return events
    }

    private mutating func group(_ alignment: ElevenLabsAlignment) -> [WordOut] {
        guard let characters = alignment.characters,
              let starts = alignment.character_start_times_seconds,
              let ends = alignment.character_end_times_seconds else { return [] }
        let count = min(characters.count, starts.count, ends.count)
        let kept = (0..<count).filter { starts[$0].isFinite && ends[$0].isFinite }
        let timed = timebase.absolute(starts: kept.map { starts[$0] }, ends: kept.map { ends[$0] })
        var words: [WordOut] = []
        for (position, index) in kept.enumerated() {
            let character = characters[index]
            if character.isEmpty { continue }
            if character.allSatisfy(\.isWhitespace) {
                if let finished = flushWord() { words.append(finished) }
                continue
            }
            if word.isEmpty { wordStart = timed.starts[position] }
            word += character
            wordEnd = timed.ends[position]
        }
        return words
    }

    private mutating func flushWord() -> WordOut? {
        defer { word = "" }
        guard !word.isEmpty else { return nil }
        return WordOut(w: word, s: wordStart, e: max(wordEnd, wordStart))
    }

    /// An error object in the stream: `detail` is an object (`type`, `code`, `status`) or, for validation, an array.
    private static func failure(in object: Data) -> HelperFailure? {
        guard let json = try? JSONSerialization.jsonObject(with: object) as? [String: Any],
              json["audio_base64"] == nil, json["alignment"] == nil,
              let detail = json["detail"] ?? json["error"] else { return nil }
        let code = errorCode(detail)
        return HelperFailure(helperStatus(http: code == nil ? 502 : 400, code: code), code ?? "speech stream failed")
    }
}

/// The codes in an ElevenLabs error `detail` (object or array), joined: "quota_exceeded", "authentication_error", ...
private func errorCode(_ detail: Any) -> String? {
    guard let object = detail as? [String: Any] else { return nil }
    let parts = ["code", "status", "type"].compactMap { object[$0] as? String }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
}

/// The codes in an ElevenLabs HTTP error body, if it has any.
func elevenLabsErrorCode(_ body: Data) -> String? {
    guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let detail = json["detail"] else { return nil }
    return errorCode(detail)
}

/// Sends 16-bit little-endian mono PCM at 24 kHz as `audio` events, word times as `words` events, then status 200.
func speakElevenLabs(_ text: String, voice: String, speed: Double, apiKey: String?) async throws {
    guard let key = credential(named: "ELEVENLABS_API_KEY", supplied: apiKey) else {
        fail(428, "ELEVENLABS_API_KEY is not set")
    }
    // The voice ID goes into the URL path: only the characters of an ID are accepted.
    guard !voice.isEmpty, voice.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
          let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)/stream/with-timestamps?output_format=pcm_24000")
    else { fail(400, "invalid voice") }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = 60
    request.setValue(key, forHTTPHeaderField: "xi-api-key")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(ElevenLabsRequest(text: text, voice_settings: speed == 1 ? nil : .init(speed: speed)))

    try await relaySpeech(request, decoder: ElevenLabsDecoder(), errorCode: elevenLabsErrorCode)
}

// MARK: - list voices

struct ElevenLabsVoicePage {
    let voices: [VoiceOut]
    let nextPageToken: String?
}

/// Decodes one page of GET /v2/voices.
func decodeElevenLabsVoices(_ body: Data) throws -> ElevenLabsVoicePage {
    struct Page: Decodable {
        struct Voice: Decodable {
            struct Labels: Decodable {
                let accent: String?
                let gender: String?
            }
            let voice_id: String?
            let name: String?
            let labels: Labels?
        }
        let voices: [Voice]?
        let has_more: Bool?
        let next_page_token: String?
    }
    guard let page = try? JSONDecoder().decode(Page.self, from: body), let voices = page.voices else {
        throw HelperFailure(502, "unreadable voice list")
    }
    let listed = voices.compactMap { voice -> VoiceOut? in
        guard let id = voice.voice_id, !id.isEmpty else { return nil }
        let name = voice.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let accent = voice.labels?.accent?.trimmingCharacters(in: .whitespacesAndNewlines)
        let gender: VoiceOut.Gender?
        switch voice.labels?.gender?.lowercased() {
        case "female": gender = .female
        case "male": gender = .male
        case "neutral", "non-binary", "nonbinary", "androgynous": gender = .neutral
        default: gender = nil
        }
        return VoiceOut(id: id, name: name.isEmpty ? id : name, accent: accent?.isEmpty == false ? accent : nil,
                        gender: gender)
    }
    return ElevenLabsVoicePage(voices: listed, nextPageToken: page.has_more == true ? page.next_page_token : nil)
}

/// Sends the account's voices as one `voices` event, then status 200.
func listElevenLabsVoices(apiKey: String?) async throws {
    guard let key = credential(named: "ELEVENLABS_API_KEY", supplied: apiKey) else {
        fail(428, "ELEVENLABS_API_KEY is not set")
    }
    var voices: [VoiceOut] = []
    var token: String?
    for _ in 0..<5 {
        var components = URLComponents(string: "https://api.elevenlabs.io/v2/voices")!
        components.queryItems = [URLQueryItem(name: "page_size", value: "100")]
            + (token.map { [URLQueryItem(name: "next_page_token", value: $0)] } ?? [])
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 30
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        let (stream, response) = try await URLSession.shared.bytes(for: request, delegate: NoRedirects())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 502
        let body = await errorBody(of: stream, limit: 4_000_000)
        guard status == 200 else { fail(helperStatus(http: status, code: elevenLabsErrorCode(body))) }
        do {
            let page = try decodeElevenLabsVoices(body)
            voices += page.voices
            token = page.nextPageToken
        } catch let failure as HelperFailure {
            fail(failure.status, failure.message)
        }
        if token == nil { break }
    }
    try send(OutEvent(voices: voices))
    try send(OutEvent(status: 200))
}
