import Foundation

struct WordTiming: Sendable, Equatable {
    let word: String
    let start: TimeInterval
    let end: TimeInterval
}

enum WordTimebase: String, Sendable, Decodable { case stream, chunk }

enum SpeechStreamEvent: Sendable {
    case audio(Data)
    case words([WordTiming], WordTimebase)
}

enum HelperError: LocalizedError, Equatable {
    case status(Int, message: String?)
    case invalidOutput
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .status(let code, let message):
            switch code {
            case 401, 403:
                return "The API rejected the credentials."
            case 428:
                if let message, !message.isEmpty { return "Add \(Self.keyName(in: message)) to .env" }
                return "Add INWORLD_API_KEY / ANTHROPIC_API_KEY to .env"
            case 429:
                return "The API usage limit was reached. Try again later."
            case 413:
                return "Too long to rewrite."
            case 422:
                return "The rewrite came back unusable."
            default:
                return "The speech helper failed (status \(code))."
            }
        case .invalidOutput:
            return "The speech helper stopped unexpectedly."
        case .launchFailed:
            return "The speech helper is missing."
        }
    }

    /// Extracts the variable name from the helper's "X is not set" message.
    private static func keyName(in message: String) -> String {
        let name = message.split(separator: " ").first.map(String.init) ?? message
        let allowed = name.allSatisfy { $0.isUppercase || $0 == "_" }
        return allowed ? name : "INWORLD_API_KEY / ANTHROPIC_API_KEY"
    }
}

// MARK: - Helper runner

private struct HelperRequest: Encodable {
    let op: String
    let mode: String?
    let voice: String?
    let text: String
}

private struct HelperLine: Decodable {
    struct Word: Decodable {
        let w: String
        let s: Double
        let e: Double
    }
    let audio: Data?
    let words: [Word]?
    let timebase: WordTimebase?
    let text: String?
    let status: Int?
    let message: String?
}

private enum HelperRunner {
    /// Spawns the helper, writes the envelope, and delivers each NDJSON line on the main actor until a terminal status.
    @MainActor
    static func run(_ request: HelperRequest, onLine: (HelperLine) throws -> Void) async throws {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CueTipSpeechService")
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            process.arguments = [support.appendingPathComponent("CueTip/.env").path]
        }
        if let developmentConfig = ProcessInfo.processInfo.environment["CUETIP_BACKEND_ENV_FILE"] {
            process.arguments = [developmentConfig] + (process.arguments ?? [])
        }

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

// MARK: - Public API

enum InworldSpeech {
    static let maxUTF16PerRequest = 4_000

    /// Spawns the helper with {"op":"speak","voice":voice,"text":text}. Events arrive on main in order; a words event follows the
    /// audio event of the same upstream message. Returns on status 200.
    @MainActor
    static func stream(_ text: String, voice: Voice, onEvent: @MainActor (SpeechStreamEvent) throws -> Void) async throws {
        try await HelperRunner.run(HelperRequest(op: "speak", mode: nil, voice: voice.rawValue, text: text)) { line in
            if let audio = line.audio, !audio.isEmpty {
                try onEvent(.audio(audio))
            }
            if let words = line.words, !words.isEmpty {
                let timings = words.map { WordTiming(word: $0.w, start: $0.s, end: $0.e) }
                try onEvent(.words(timings, line.timebase ?? .stream))
            }
        }
    }
}

enum HaikuRewrite {
    static let model = "claude-haiku-5-5"

    /// Spawns the helper with {"op":"rewrite","mode":...,"text":text} and returns the rewritten text.
    @MainActor
    static func rewrite(_ text: String, mode: RewriteMode) async throws -> String {
        var result: String?
        try await HelperRunner.run(HelperRequest(op: "rewrite", mode: mode.rawValue, voice: nil, text: text)) { line in
            if let text = line.text { result = text }
        }
        guard let result, !result.isEmpty else { throw HelperError.invalidOutput }
        return result
    }
}
