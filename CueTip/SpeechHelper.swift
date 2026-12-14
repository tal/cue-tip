import Foundation

enum HelperError: LocalizedError, Equatable {
    case status(Int, message: String?)
    case invalidOutput
    case launchFailed(String)

    /// The helper's status for a Siri voice that is not on this Mac.
    static let siriVoiceMissing = 521

    var errorDescription: String? {
        switch self {
        case .status(let code, let message):
            switch code {
            case 401, 403:
                return "The API rejected the key. Check it in cue-tip Settings."
            case 428:
                if let name = message?.split(separator: " ").first,
                   let key = APIKey(rawValue: String(name)) {
                    return "Add your \(key.label) in cue-tip Settings."
                }
                return "Add your API keys in cue-tip Settings."
            case 402, 429:
                return "The API usage limit was reached. Try again later."
            case 413:
                return "Too long to rewrite."
            case 422:
                return "The rewrite came back unusable."
            case 503:
                return "The service can’t be reached. Check your connection."
            case 520:
                return "Siri voices aren’t available on this version of macOS."
            case Self.siriVoiceMissing:
                return "This Siri voice isn’t on this Mac."
            case 522:
                return "The Siri speech service didn’t answer."
            case 523:
                return "The Siri speech service failed."
            default:
                return "The speech helper failed (status \(code))."
            }
        case .invalidOutput:
            return "The speech helper stopped unexpectedly."
        case .launchFailed:
            return "The speech helper is missing."
        }
    }
}

/// The JSON envelope the helper reads from stdin (SpeechService/HelperProtocol.swift).
struct HelperRequest: Encodable {
    let op: String
    var mode: String? = nil
    var control: OutputControl? = nil
    var voice: String? = nil
    /// A multiple of the voice's normal speed, for speak ops. Missing means 1.
    var speed: Float? = nil
    let text: String
    let apiKey: String?
}

/// One line of the helper's output.
struct HelperLine: Decodable {
    struct Word: Decodable {
        let w: String
        let s: Double
        let e: Double
    }
    struct Voice: Decodable {
        enum State: String, Decodable { case installed, requested, available }
        enum Timing: String, Decodable { case reported, estimated }
        enum Quality: String, Decodable { case natural, standard }
        let id: String
        let name: String
        let language: String?
        let size: Int?
        let state: State?
        let timing: Timing?
        let quality: Quality?
        let accent: String?
        let gender: VoiceGender?
    }
    let audio: Data?
    let words: [Word]?
    let voices: [Voice]?
    let text: String?
    /// Bytes of a voice download so far. Missing while they cannot be told.
    let received: Int64?
    let status: Int?
    let message: String?

    /// The line's words as event payload; nil when it has none.
    var timings: [WordTiming]? {
        guard let words, !words.isEmpty else { return nil }
        return words.map { WordTiming(word: $0.w, start: $0.s, end: $0.e) }
    }
}

enum SpeechHelper {
    /// The `.env` files that can hold API keys, in the order they are searched.
    static var configFiles: [String] {
        let development = ProcessInfo.processInfo.environment["CUETIP_BACKEND_ENV_FILE"]
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CueTip/.env").path
        return [development, support].compactMap { $0 }
    }

    /// Speaks through the helper. `audio` wraps each line's bytes in the format that the op delivers.
    @MainActor
    static func speak(
        _ request: HelperRequest,
        audio: (Data) -> SpeechAudio,
        onEvent: @MainActor (SpeechEvent) throws -> Void
    ) async throws {
        try await run(request) { line in
            if let data = line.audio, !data.isEmpty { try onEvent(.audio(audio(data))) }
            if let timings = line.timings { try onEvent(.words(timings)) }
        }
    }

    /// Spawns the helper, writes the envelope, and delivers each NDJSON line on the main actor until a terminal status.
    @MainActor
    static func run(_ request: HelperRequest, onLine: (HelperLine) throws -> Void) async throws {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CueTipSpeechService")
        process.arguments = configFiles

        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw HelperError.launchFailed(error.localizedDescription)
        }

        try await withTaskCancellationHandler {
            defer {
                if process.isRunning { process.terminate() }
            }
            try Task.checkCancellation()
            let payload = try JSONEncoder().encode(request)
            let writer = input.fileHandleForWriting
            // Write off the main actor: payloads above the pipe buffer would otherwise block the UI until the
            // helper drains stdin. SIGPIPE is ignored process-wide (AppDelegate), so a dead helper yields EPIPE here.
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try writer.write(contentsOf: payload)
                } catch {
                    // The helper may have exited already; its output (if any) still decides the result.
                }
                try? writer.close()
            }

            let decoder = JSONDecoder()
            for try await line in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard let event = try? decoder.decode(HelperLine.self, from: Data(line.utf8)) else {
                    throw HelperError.invalidOutput
                }
                if let status = event.status {
                    guard status == 200 else { throw HelperError.status(status, message: event.message) }
                    return
                }
                try onLine(event)
            }
            try Task.checkCancellation()
            throw HelperError.invalidOutput
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
