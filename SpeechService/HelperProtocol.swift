import Foundation

// MARK: - Protocol v3
// stdin: one JSON envelope {op, text, mode?, control?, voice?, speed?, apiKey?} then EOF. `speed` is a multiple of the
// voice's normal speed for speak ops, already inside the provider's range (the app's `SpeechEngine.speedRange`); missing is 1.
// stdout: NDJSON events {audio}, {words}, {text}, {received} (bytes of a voice download so far), terminal {status, message?}.
// Word times are seconds from the start of this request's audio, whatever the provider's own convention.
// The app turns a status into the sentence the user sees (CueTip/SpeechHelper.swift): 401/403 rejected key, 428 missing
// key (the message starts with the key's name), 402/429 quota, 503 unreachable, 520 to 523 Siri (SiriStatus). Never put a key in a message.

let speakLimit = 4_000

struct Envelope: Decodable {
    let op: String
    let text: String?
    let mode: String?
    /// For rewrites: what the selected speech model supports. Missing means `.steeringTags`.
    let control: OutputControl?
    let voice: String?
    let speed: Double?
    let apiKey: String?
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// A spoken word, in seconds from the start of this request's audio.
struct WordOut: Encodable {
    let w: String
    let s: Double
    let e: Double
}

/// A voice the account can use, for ops that list voices.
struct VoiceOut: Encodable {
    enum State: String, Encodable { case installed, requested, available }
    enum Timing: String, Encodable { case reported, estimated }
    enum Quality: String, Encodable { case natural, standard }
    enum Gender: String, Encodable { case female, male, neutral }
    let id: String
    let name: String
    var language: String? = nil
    /// Download size in bytes.
    var size: Int? = nil
    var state: State? = nil
    var timing: Timing? = nil
    var quality: Quality? = nil
    /// The accent the service labels the voice with, such as ElevenLabs' "american".
    var accent: String? = nil
    var gender: Gender? = nil
}

struct OutEvent: Encodable {
    var audio: String? = nil
    var words: [WordOut]? = nil
    var voices: [VoiceOut]? = nil
    var text: String? = nil
    var received: Int64? = nil
    var status: Int? = nil
    var message: String? = nil
}

func send(_ event: OutEvent) throws {
    var line = try JSONEncoder().encode(event)
    line.append(0x0a)
    try FileHandle.standardOutput.write(contentsOf: line)
}

func fail(_ status: Int, _ message: String? = nil) -> Never {
    try? send(OutEvent(status: status, message: message))
    exit(1)
}

func credential(named name: String, supplied: String?) -> String? {
    if let key = supplied?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
        return key
    }
    return Credentials.external(named: name, files: Array(CommandLine.arguments.dropFirst()))
}

// MARK: - Shared streaming pieces

/// A failure with the status the app turns into a sentence. Thrown by the pure decoders; the transport calls `fail`.
struct HelperFailure: Error, Equatable {
    let status: Int
    let message: String?
    init(_ status: Int, _ message: String? = nil) {
        self.status = status
        self.message = message
    }
}

/// Maps an upstream HTTP status and error code to the helper's statuses. Quota and rate limits are 429 whatever the
/// HTTP status (ElevenLabs can report an exhausted quota as 401), and a rejected key is 401 (Gemini reports it as 400).
/// Other server errors are 502, and 503 stays 503.
/// 413 and 422 become 400, because the app's sentences for those two are about rewrites.
func helperStatus(http: Int, code: String?) -> Int {
    if let code = code?.lowercased() {
        if code.contains("quota") || code.contains("rate_limit") || code.contains("concurrency") || code.contains("too_many")
            || code.contains("resource_exhausted") {
            return 429
        }
        if code.contains("plan_upgrade") { return 402 }
        if code.contains("authentication") || code.contains("invalid_api_key") || code.contains("unauthorized")
            || code.contains("api_key_invalid") || code.contains("unauthenticated") { return 401 }
    }
    switch http {
    case 401, 403: return 401
    case 402, 429: return http
    case 503: return 503
    case 500...599: return 502
    case 200...299, 0: return 502
    case 413, 422: return 400
    default: return http
    }
}

/// Splits a byte stream into lines, however the network cut it. Splitting on bytes keeps a multi-byte character that
/// straddles two chunks intact.
struct LineSplitter {
    private var buffer = Data()

    mutating func append(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0a) {
            var line = buffer[buffer.startIndex..<newline]
            if line.last == 0x0d { line = line.dropLast() }
            lines.append(String(decoding: line, as: UTF8.self))
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        return lines
    }

    /// The last line when the stream ended without a newline.
    mutating func finish() -> String? {
        defer { buffer = Data() }
        guard !buffer.isEmpty else { return nil }
        return String(decoding: buffer, as: UTF8.self)
    }
}

/// Finds top-level JSON objects in a byte stream, whatever separates them (newlines, `data:` prefixes, nothing) and
/// however the network cut them. Bytes between objects are skipped.
struct JSONObjectFramer {
    private var object = Data()
    private var depth = 0
    /// Braces count only in `structure`. `escape` is the byte after a backslash in a string.
    private enum Position { case structure, string, escape }
    private var position = Position.structure

    /// True while an object has been started and not finished.
    var hasPartialObject: Bool { depth > 0 }

    mutating func append(_ data: Data) -> [Data] {
        var found: [Data] = []
        for byte in data {
            if depth == 0 {
                if byte == UInt8(ascii: "{") {
                    depth = 1
                    object = Data([byte])
                }
                continue
            }
            object.append(byte)
            switch position {
            case .escape:
                position = .string
                continue
            case .string:
                if byte == UInt8(ascii: "\\") {
                    position = .escape
                } else if byte == UInt8(ascii: "\"") {
                    position = .structure
                }
                continue
            case .structure:
                break
            }
            switch byte {
            case UInt8(ascii: "\""): position = .string
            case UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 {
                    found.append(object)
                    object = Data()
                }
            default: break
            }
        }
        return found
    }
}

/// Puts word times from a provider on the clock of this request's audio. Whether a provider restarts its times at
/// each chunk or counts on from the last one is not documented; a batch that starts before the previous one ended is
/// taken as restarted and moved to follow it.
struct WordTimebase {
    private var offset = 0.0
    private var lastEnd = 0.0

    mutating func absolute(starts: [Double], ends: [Double]) -> (starts: [Double], ends: [Double]) {
        guard let first = starts.first else { return ([], []) }
        if first + offset < lastEnd - 0.05 { offset = lastEnd - first }
        let shiftedStarts = starts.map { $0 + offset }
        let shiftedEnds = zip(ends, shiftedStarts).map { max($0 + offset, $1) }
        lastEnd = max(lastEnd, shiftedEnds.max() ?? lastEnd)
        return (shiftedStarts, shiftedEnds)
    }
}

/// Feeds a response body to `body` in pieces; the pieces end where the network happened to cut, which is the point.
func forEachPiece(of bytes: URLSession.AsyncBytes, _ body: (Data) throws -> Void) async throws {
    var piece = Data()
    for try await byte in bytes {
        piece.append(byte)
        if piece.count >= 4096 {
            try body(piece)
            piece = Data()
        }
    }
    if !piece.isEmpty { try body(piece) }
}

/// The start of a response body (an error's codes, or a short list), at most `limit` bytes.
func errorBody(of bytes: URLSession.AsyncBytes, limit: Int = 65_536) async -> Data {
    var body = Data()
    do {
        for try await byte in bytes {
            body.append(byte)
            if body.count >= limit { break }
        }
    } catch {
        // A truncated error body still has its status.
    }
    return body
}

/// A decoder for a streamed speech response body.
protocol SpeechStreamDecoder {
    mutating func feed(_ data: Data) throws -> [OutEvent]
    mutating func finish() throws -> [OutEvent]
    /// What was wrong although the response ended properly. Unlike an error from `finish()`, it comes after the last events.
    var failure: HelperFailure? { get }
}

extension SpeechStreamDecoder {
    var failure: HelperFailure? { nil }
}

/// Sends `request`, relays the decoded events of its streamed body, then sends status 200. A response other than 200
/// ends the helper with the status `errorCode` maps from the error body.
func relaySpeech<Decoder: SpeechStreamDecoder>(
    _ request: URLRequest, decoder: Decoder, errorCode: (Data) -> String?
) async throws {
    var decoder = decoder
    let (stream, response) = try await URLSession.shared.bytes(for: request, delegate: NoRedirects())
    let status = (response as? HTTPURLResponse)?.statusCode ?? 502
    guard status == 200 else {
        fail(helperStatus(http: status, code: errorCode(await errorBody(of: stream))))
    }
    do {
        try await forEachPiece(of: stream) { piece in
            for event in try decoder.feed(piece) { try send(event) }
        }
        for event in try decoder.finish() { try send(event) }
        if let failure = decoder.failure { throw failure }
    } catch let failure as HelperFailure {
        fail(failure.status, failure.message)
    }
    try send(OutEvent(status: 200))
}
