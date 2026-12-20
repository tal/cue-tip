// From the repository root, run
// swiftc CueTip/{WordAligner,MarkdownStrip,SpeechMarkup}.swift Tests/PlaybackTextTests.swift -o /tmp/cue-tip-text-tests && /tmp/cue-tip-text-tests
import Foundation

@main
enum PlaybackTextTests {
    static func main() {
        chunkBoundary()
        literalPlaceholders()
        savedCues()
        print("Playback text tests passed")
    }

    static func chunkBoundary() {
        let first = String(repeating: "Here is a sentence. ", count: 174) + "The price is $20. "
        let second = "Twenty more words follow."
        var aligner = WordAligner(text: first + second)
        let range = NSRange(location: 0, length: first.utf16.count)
        let words = first.split(separator: " ").dropLast().map(String.init) + ["twenty"]
        let timings = words.enumerated().map {
            WordTiming(word: $1, start: Double($0), end: Double($0 + 1))
        }
        aligner.align(timings, in: range, timeOffset: 0)
        // The provider expanded "$20" and then failed. "Twenty" belongs to the next request.
        let end = Double(timings.count)
        let resume = aligner.discardWords(after: end, textOffset: 0)
        precondition((first as NSString).substring(from: resume) == " $20. ")
        let next = NSRange(location: NSMaxRange(range), length: second.utf16.count)
        aligner.align([WordTiming(word: "Twenty", start: 0, end: 1)], in: next, timeOffset: end)
        precondition(aligner.range(at: end) == NSRange(location: next.location, length: 6))

        // A hard cut can also leave a single token straddling the boundary.
        var split = WordAligner(text: "abcde")
        split.align([WordTiming(word: "abcde", start: 0, end: 1)], in: NSRange(location: 0, length: 3), timeOffset: 0)
        precondition(split.range(at: 1) == nil)
    }

    static func literalPlaceholders() {
        let spans = (1...14).map { String(repeating: "\u{E000}\($0)\u{E001}", count: 2) } + ["x"]
        let markdown = spans.map { "`\($0)`" }.joined(separator: " ")
        precondition(MarkdownStrip.strip(markdown) == spans.joined(separator: " "))
        let literal = "\u{E000}0\u{E001}"
        precondition(MarkdownStrip.strip("\(literal) `**ok**` **yes**") == "\(literal) **ok** yes")
        precondition(MarkdownStrip.strip("`cafe`\u{0301}") == "café")
        precondition(MarkdownStrip.strip("[`a_b`](https://example.com) and ``a`b``") == "a_b and a`b")
    }

    static func savedCues() {
        let text = "🍎 red apple"
        let cues = [
            SpeechCue(offset: 7, tag: "reset", kind: .reset),
            SpeechCue(offset: 3, tag: "warmly", kind: .instruction),
            SpeechCue(offset: 3, tag: "laugh", kind: .sound),
            SpeechCue(offset: 1, tag: "sigh", kind: .sound),
            SpeechCue(offset: -1, tag: "invalid", kind: .instruction),
            SpeechCue(offset: Int.max, tag: "invalid", kind: .sound),
        ]
        let full = NSRange(location: 0, length: text.utf16.count)
        precondition(SpeechMarkup.render(text, cues: cues, in: full) == "🍎 [warmly] [laugh] red [reset] apple")
        let last = NSRange(location: 7, length: 5)
        precondition(SpeechMarkup.render(text, cues: cues, in: last) == "[warmly] [reset] apple")
    }
}
