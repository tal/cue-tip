// Runs a markdown reply through cue-tip's own formatter and prints what the app would say, as JSON:
//   speakable: the Claude rewrite, from the installed app's speech helper, with steering tags lifted out as on screen
// Usage: see ../speakable-sample.sh
import Foundation

struct Request: Encodable { let op = "rewrite", mode = "full", control = "steeringTags"; let text: String; let apiKey: String? }
struct Line: Decodable { let text: String?; let status: Int?; let message: String? }
struct Sample: Encodable { let raw, speakable: String }

let raw = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
var key: String?
if case .document(let secrets) = try ConfigFile.secrets.read(), case .string(let saved) = secrets[["api_keys", "anthropic"]] { key = saved }

let helper = Process()
helper.executableURL = URL(fileURLWithPath: "/Applications/cue-tip.app/Contents/Helpers/CueTipSpeechService")
let input = Pipe(), output = Pipe()
helper.standardInput = input
helper.standardOutput = output
try helper.run()
try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(Request(text: raw, apiKey: key)))
try input.fileHandleForWriting.close()
let lines = try output.fileHandleForReading.readDataToEndOfFile().split(separator: 0x0a)
    .map { try JSONDecoder().decode(Line.self, from: $0) }
guard lines.last?.status == 200, let marked = lines.compactMap(\.text).last else {
    FileHandle.standardError.write(Data("rewrite failed: \(lines.last?.status ?? 0) \(lines.last?.message ?? "")\n".utf8))
    exit(1)
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
let sample = Sample(raw: raw, speakable: SpeechMarkup.parse(marked).text)
print(String(decoding: try encoder.encode(sample), as: UTF8.self))
