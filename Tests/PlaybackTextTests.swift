// From the repository root, run
// swiftc CueTip/{WordAligner,MarkdownStrip,SpeechMarkup,TextCapture}.swift Tests/PlaybackTextTests.swift -o /tmp/cue-tip-text-tests && /tmp/cue-tip-text-tests
import AppKit

@main
enum PlaybackTextTests {
    static func main() async {
        chunkBoundary()
        literalPlaceholders()
        savedCues()
        splitTokens()
        heldWords()
        copiedSelection()
        await clipboardKept()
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

    /// Every spoken word highlights its own token when the engine splits tokens, however the words are batched.
    static func splitTokens() {
        let text = "Also when that first row did not pass.One event can have more than one theme or topic, and each gets "
            + "its own row. The check does not read it again.I ran more than one of the 30 events."
        let spoken = text.replacing(".One", with: ". One").replacing(".I", with: ". I").split(separator: " ").map(String.init)
        let full = NSRange(location: 0, length: text.utf16.count)
        for batch in [1, 2, 5, spoken.count] {
            var aligner = WordAligner(text: text)
            for start in stride(from: 0, to: spoken.count, by: batch) {
                let words = (start..<min(start + batch, spoken.count)).map {
                    WordTiming(word: spoken[$0], start: Double($0), end: Double($0 + 1))
                }
                aligner.align(words, in: full, timeOffset: 0)
            }
            let shown = spoken.indices.map { aligner.word(at: Double($0))?.index ?? -1 }
            // "One" and "I" stay on the token they are the second half of.
            var expected: [Int] = []
            for word in spoken.indices {
                let isSecondHalf = word > 0 && ["pass.", "again."].contains(spoken[word - 1])
                expected.append((expected.last ?? -1) + (isSecondHalf ? 0 : 1))
            }
            precondition(shown == expected, "batches of \(batch): \(shown)")
        }

        // A word that only looks like the start of a token is still matched on its own.
        var prefix = WordAligner(text: "theme the end")
        prefix.align([WordTiming(word: "the", start: 0, end: 1)], in: NSRange(location: 0, length: 13), timeOffset: 0)
        prefix.align([WordTiming(word: "end", start: 1, end: 2)], in: NSRange(location: 0, length: 13), timeOffset: 0)
        precondition(prefix.word(at: 0)?.index == 1 && prefix.word(at: 1)?.index == 2)
    }

    /// Words held for the rest of a token are matched on their own when the request ends without it.
    static func heldWords() {
        let text = "The value theme the"
        let full = NSRange(location: 0, length: text.utf16.count)
        var aligner = WordAligner(text: text)
        aligner.align(["The", "value", "the"].enumerated().map {
            WordTiming(word: $1, start: Double($0), end: Double($0 + 1))
        }, in: full, timeOffset: 0)
        aligner.finishRequest()
        precondition(aligner.word(at: 2)?.index == 3)
    }

    static func copiedSelection() {
        func check(_ accessible: String, _ copied: String, _ expected: String) {
            let result = TextCapture.addingBreaks(from: copied, to: accessible)
            precondition(result == expected, "\(result.debugDescription) is not \(expected.debugDescription)")
        }
        check("It did not pass.One event• Item1. Step", "It did not pass.\n\nOne event\n\nItem\nStep",
              "It did not pass.\n\nOne event\n\n• Item\n1. Step")
        // The markers of a numbered list stay, also next to a number.
        check("To install:1. Open the app2. 2 clicks3. Restart", "To install:\n\nOpen the app\n2 clicks\nRestart",
              "To install:\n\n1. Open the app\n2. 2 clicks\n3. Restart")
        // Cells are kept apart, without indentation that reads as code.
        let table = "Results by quarter\n\nQ1 Q2\nRevenue 5 6"
        check("Results by quarterQ1Q2Revenue56", "Results by quarter\n\n\tQ1\tQ2\nRevenue\t5\t6", table)
        precondition(MarkdownStrip.strip(table) == "Results by quarter\n\nQ1 Q2 Revenue 5 6")
        // A copy that is cut short, added to, or of something else never changes the words.
        let glued = "It did not pass.One event had a row."
        check(glued, "It did not pass.\n\nOne ev", "It did not pass.\n\nOne event had a row.")
        check(glued, "It did not pass.\n\nOne event had a row.\n\nRead more at example.com",
              "It did not pass.\n\nOne event had a row.")
        check(glued, "It did not\n\nwork at all", glued)
        check(glued, "Something\n\nelse", glued)
        check(glued, "", glued)
        // Breaks that are there already stay.
        check("One.\n\nTwo.\n  Three.", "One. Two. Three.", "One.\n\nTwo.\n  Three.")
    }

    /// The user's clipboard survives a slow copy, a second capture, and something copied in the meantime.
    @MainActor
    static func clipboardKept() async {
        let selection = "It did not pass.One event had a row."
        let copied = "It did not pass.\n\nOne event had a row."
        func capture(delay: Int, _ body: (SelectionCopier, NSPasteboard) async -> Void) async {
            let pasteboard = NSPasteboard.withUniqueName()
            func write(_ text: String) {
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            write("mine")
            let copier = SelectionCopier(pasteboard: pasteboard) {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { write(copied) }
            }
            await body(copier, pasteboard)
            pasteboard.releaseGlobally()
        }

        await capture(delay: 50) { copier, pasteboard in
            async let first = copier.copy(of: selection)
            async let second = copier.copy(of: selection)
            let outcomes = await [first, second]
            precondition(outcomes.contains(.text(copied)) && outcomes.contains(.busy))
            try? await Task.sleep(for: .milliseconds(200))
            precondition(pasteboard.string(forType: .string) == "mine")
        }
        await capture(delay: 500) { copier, pasteboard in
            let first = await copier.copy(of: selection)
            let second = await copier.copy(of: selection)
            precondition(first == .nothing && second == .nothing)
            try? await Task.sleep(for: .milliseconds(500))
            precondition(pasteboard.string(forType: .string) == "mine")
        }
        await capture(delay: 700) { copier, pasteboard in
            _ = await copier.copy(of: selection)
            pasteboard.clearContents()
            pasteboard.setString("newer", forType: .string)
            try? await Task.sleep(for: .milliseconds(200))
            precondition(pasteboard.string(forType: .string) == "newer")
            try? await Task.sleep(for: .milliseconds(500))
            precondition(pasteboard.string(forType: .string) == "newer")
        }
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
