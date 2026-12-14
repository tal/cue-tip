import FluidAudio
import Foundation
import NaturalLanguage

enum KokoroError: LocalizedError {
    case notDownloaded
    case unsupported(String)
    case notLoaded
    case notEnglish
    case failed

    var errorDescription: String? {
        switch self {
        case .notDownloaded: return "Download the Kokoro model in cue-tip Settings."
        case .unsupported(let reason): return reason
        case .notLoaded: return "The Kokoro model didn’t load."
        case .notEnglish: return "Kokoro only speaks English."
        case .failed: return "Kokoro couldn’t speak this text."
        }
    }
}

/// Kokoro, running on this Mac through FluidAudio.
///
/// The model takes at most 510 phonemes at a time and says how long it held each one. So the text is turned into
/// phonemes one word at a time, keeping track of which token of the text each belongs to, and spoken in passages of a few
/// sentences. The first passage is short, which is what makes speech start quickly.
@MainActor
final class KokoroSpeech: SpeechEngine {
    static let shared = KokoroSpeech(store: .shared)

    /// Phonemes in the first passage, at least, so the second is ready before the first has been heard.
    private static let firstPassageLength = 60
    /// Phonemes in later passages, unless a single sentence is longer. About 15 seconds.
    private static let passageLength = 250

    /// FluidAudio's English voices. The first two letters are the accent and gender: `af_heart` is American, female.
    let voices: [SpeechVoice] = KokoroAneConstants.englishVoices.compactMap { id in
        let accents = ["af": "American", "am": "American", "bf": "British", "bm": "British"]
        let parts = id.split(separator: "_")
        guard parts.count == 2, let accent = accents[String(parts[0])] else { return nil }
        let name = parts[1].capitalized
        let gender: VoiceGender? = parts[0].hasSuffix("f") ? .female : parts[0].hasSuffix("m") ? .male : nil
        return SpeechVoice(model: .kokoro, id: id, displayName: "\(name) (\(accent))", name: name, variant: accent,
                           gender: gender)
    }
    var defaultVoice: SpeechVoice { voices.first { $0.id == "af_heart" } ?? voices[0] }
    /// Kokoro divides each phoneme's predicted length by the speed and documents no bounds. Above 2 most phonemes
    /// shrink toward the one-frame minimum and words smear, so the player does the rest.
    let speedRange: ClosedRange<Float>? = 0.5...2.0

    private let store: KokoroModelStore

    init(store: KokoroModelStore) {
        self.store = store
    }

    func stream(_ text: String, voice: SpeechVoice, speed: Float,
                onEvent: @MainActor (SpeechEvent) throws -> Void) async throws {
        try Task.checkCancellation()
        let model = try await store.loadedModel()
        let script = await KokoroScript(text)
        var nextSentence = 0
        /// A sentence that did not fit in the passage before it.
        var held: [KokoroWord] = []
        var passages: [[KokoroWord]] = []
        var clock = KokoroClock(tokens: script.tokens)

        while true {
            try Task.checkCancellation()
            if passages.isEmpty {
                let isFirst = nextSentence == 0
                let limit = isFirst ? Self.firstPassageLength : Self.passageLength
                var passage = held
                held = []
                while nextSentence < script.sentences.count, passage.phonemeCount < limit {
                    let sentence: [KokoroWord]
                    do {
                        sentence = try await script.words(of: script.sentences[nextSentence], model: model)
                    } catch where !passage.isEmpty {
                        // A stop is not a failure, and nothing more should be spoken.
                        try Task.checkCancellation()
                        // Say what comes before it first. It fails again after that, on its own.
                        break
                    }
                    nextSentence += 1
                    guard passage.isEmpty || passage.phonemeCount + sentence.phonemeCount <= Self.passageLength else {
                        held = sentence
                        break
                    }
                    passage += sentence
                }
                guard !passage.isEmpty else { break }
                passages = [passage]
                // A long first sentence would take seconds before anything is heard.
                while isFirst, passages[0].phonemeCount > Self.passageLength {
                    passages.replaceSubrange(0...0, with: try passages[0].halves())
                }
            }
            let passage = passages.removeFirst()
            guard passage.phonemeCount <= KokoroAneConstants.maxPhonemeLength,
                  let speech = try await model.speak(passage.phonemes, voice: voice.id, speed: speed) else {
                passages.insert(contentsOf: try passage.halves(), at: 0)
                continue
            }
            try Task.checkCancellation()
            let words = try clock.advance(through: passage, speech: speech, next: passages.first?.first)
            if !words.isEmpty { try onEvent(.words(words)) }
            try onEvent(.audio(.pcmFloat(speech.samples, sampleRate: speech.sampleRate)))
        }
        guard clock.hasSpoken || script.tokens.isEmpty else { throw KokoroError.failed }
    }
}

// MARK: - Model

/// The loaded model. Its work runs off the main actor.
struct KokoroModel: Sendable {
    struct Speech: Sendable {
        let samples: [Float]
        let sampleRate: Double
        /// How long each phoneme was held, in frames, with the model's start and end markers around them.
        let durations: [Double]
    }

    /// The pronunciation model skips letters in words much longer than this, and fails at 64.
    private static let wordLimit = 30

    private let manager: KokoroAneManager
    private let repository: URL
    /// The phonemes and punctuation the model knows. It skips others without a trace, which would shift the timing.
    private let vocabulary: Set<Unicode.Scalar>

    static func repository(in directory: URL) -> URL {
        directory.appendingPathComponent(Repo.kokoroAne.folderName, isDirectory: true)
    }

    /// Downloads whatever is missing, so only call it with complete files.
    static func load(from directory: URL) async throws -> KokoroModel {
        let repository = repository(in: directory)
        let vocabulary = try KokoroAneVocab.load(from: repository.appendingPathComponent(ModelNames.KokoroAne.vocab))
        let manager = KokoroAneManager(variant: .english, directory: directory)
        try await manager.initialize()
        return KokoroModel(manager: manager, repository: repository,
                           vocabulary: Set(vocabulary.map.keys.flatMap(\.unicodeScalars)))
    }

    /// Empty if there is nothing to pronounce.
    func phonemes(for word: String) async throws -> [Unicode.Scalar] {
        guard word.count <= Self.wordLimit else {
            let cut = word.index(word.startIndex, offsetBy: Self.wordLimit)
            return try await phonemes(for: String(word[..<cut])) + phonemes(for: String(word[cut...]))
        }
        do {
            return try await manager.phonemes(for: word).unicodeScalars.filter(vocabulary.contains)
        } catch KokoroAneError.inputProcessingFailed {
            return []
        } catch {
            throw try Self.failure(error)
        }
    }

    /// Nil if the passage is too long for the model. Most are caught by their phonemes, but slow speech can also run out
    /// of audio frames.
    func speak(_ phonemes: [Unicode.Scalar], voice: String, speed: Float) async throws -> Speech? {
        // The library would download a missing voice.
        guard FileManager.default.fileExists(atPath: repository.appendingPathComponent("\(voice).bin").path) else {
            throw KokoroError.notDownloaded
        }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: phonemes)
        do {
            let result = try await manager.synthesizeFromPhonemesDetailed(String(text), voice: voice, speed: speed)
            return Speech(samples: result.samples, sampleRate: Double(result.sampleRate),
                          durations: result.predictedDurations.map(Double.init))
        } catch KokoroAneError.acousticFramesExceedCap {
            return nil
        } catch KokoroAneError.phonemeSequenceTooLong {
            return nil
        } catch {
            throw try Self.failure(error)
        }
    }

    private static func failure(_ error: Error) throws -> KokoroError {
        try Task.checkCancellation()
        NSLog("cue-tip: Kokoro failed: %@", String(describing: error))
        return .failed
    }
}

// MARK: - Text

/// A spoken word and the token of the text it came from. "$5" is one token and two words.
struct KokoroWord: Sendable {
    let token: Int
    /// Includes the punctuation that follows the word, which the model turns into pauses and intonation.
    var phonemes: [Unicode.Scalar]
}

extension [KokoroWord] {
    /// The words' phonemes, separated by spaces.
    var phonemes: [Unicode.Scalar] { Array<[Unicode.Scalar]>(map(\.phonemes)).joined(separator: [" "]).map { $0 } }

    var phonemeCount: Int { reduce(0) { $0 + $1.phonemes.count + 1 } - (isEmpty ? 0 : 1) }

    /// Splits a passage that is too long near its middle, after punctuation if there is any nearby. Splits a lone word
    /// too: both halves still belong to its token.
    func halves() throws -> [[KokoroWord]] {
        guard count > 1 else {
            guard let word = first, word.phonemes.count > 1 else { throw KokoroError.failed }
            let middle = word.phonemes.count / 2
            return [[KokoroWord(token: word.token, phonemes: Array<Unicode.Scalar>(word.phonemes[..<middle]))],
                    [KokoroWord(token: word.token, phonemes: Array<Unicode.Scalar>(word.phonemes[middle...]))]]
        }
        let total = phonemeCount
        var best = (index: 1, cost: Int.max)
        var length = 0
        for index in 1..<count {
            length += self[index - 1].phonemes.count + 1
            let pause = self[index - 1].phonemes.last.map(KokoroScript.isPunctuation) ?? false
            let cost = abs(total - 2 * length) + (pause ? 0 : total / 2)
            if cost < best.cost { best = (index, cost) }
        }
        return [Array(self[..<best.index]), Array(self[best.index...])]
    }
}

/// The text as the tokens `WordAligner` sees, grouped into sentences.
struct KokoroScript: Sendable {
    struct Token: Sendable {
        /// As reported to the aligner.
        let word: String
        /// With the symbols around it: "$5," rather than "5".
        let raw: String
    }

    struct Sentence: Sendable {
        let text: String
        let tokens: Range<Int>
    }

    let tokens: [Token]
    let sentences: [Sentence]

    private static let terminators: Set<Unicode.Scalar> = [".", "!", "?", ":", ";", ",", "…", "—"]
    private static let openers: Set<Unicode.Scalar> = ["(", "“", "\""]
    private static let closers: Set<Unicode.Scalar> = [")", "”", "\""]
    private static let punctuation = terminators.union(openers).union(closers)

    static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool { punctuation.contains(scalar) }

    /// Async so that it runs off the main actor.
    init(_ text: String) async {
        let ns = text as NSString
        func isSpace(_ index: Int) -> Bool {
            Unicode.Scalar(ns.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
        }
        var starts: [Int] = []
        tokens = WordAligner.wordRanges(in: text).map { range in
            var start = range.location, end = NSMaxRange(range)
            while start > 0, !isSpace(start - 1) { start -= 1 }
            while end < ns.length, !isSpace(end) { end += 1 }
            starts.append(start)
            return Token(word: ns.substring(with: range),
                         raw: ns.substring(with: NSRange(location: start, length: end - start)))
        }

        // A sentence may only start where a token does.
        let breaks = Self.sentenceStarts(in: text).filter { $0 > 0 && $0 < ns.length && isSpace($0 - 1) }
        var sentences: [Sentence] = []
        var token = 0
        for (start, end) in zip([0] + breaks, breaks + [ns.length]) {
            let first = token
            while token < starts.count, starts[token] < end { token += 1 }
            guard token > first else { continue }
            sentences.append(Sentence(text: ns.substring(with: NSRange(location: start, length: end - start)),
                                      tokens: first..<token))
        }
        self.sentences = sentences
    }

    /// UTF-16 offsets. A line is a sentence of its own, as headings and list items are, unless it was only wrapped.
    private static func sentenceStarts(in text: String) -> [Int] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).compactMap { range in
            let before = text[..<range.lowerBound]
            let gap = before.reversed().prefix { $0.isWhitespace }
            if gap.filter(\.isNewline).count == 1, text[range].first?.isLowercase == true,
               let last = before.dropLast(gap.count).last, last.isLetter || last.isNumber || last == "," {
                return nil
            }
            return range.lowerBound.utf16Offset(in: text)
        }
    }

    // MARK: Words

    func words(of sentence: Sentence, model: KokoroModel) async throws -> [KokoroWord] {
        let letters = sentence.text.unicodeScalars.filter(\.properties.isAlphabetic)
        // A foreign word or symbol in an English sentence is skipped. Anything more is for a voice that can read it.
        guard letters.filter(Self.isForeign).count * 2 <= letters.count else { throw KokoroError.notEnglish }

        var words: [KokoroWord] = []
        for (token, spoken) in spokenWords(of: sentence) {
            try Task.checkCancellation()
            let text = Self.readable(spoken)
            var phonemes: [Unicode.Scalar]
            if text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) {
                phonemes = try await model.phonemes(for: text)
            } else {
                phonemes = text.unicodeScalars.filter(Self.isPunctuation)
            }
            while phonemes.last == " " { phonemes.removeLast() }
            // Punctuation before a word is silence that belongs to the previous one.
            let lead = phonemes.prefix { Self.isPunctuation($0) || $0 == " " }
            phonemes.removeFirst(lead.count)
            if !words.isEmpty { words[words.count - 1].phonemes += lead.filter { $0 != " " } }
            if !phonemes.isEmpty { words.append(KokoroWord(token: token, phonemes: phonemes)) }
        }
        // A heading has no full stop, but should sound as if it had.
        if let last = words.last?.phonemes.last(where: { !Self.closers.contains($0) }), !Self.terminators.contains(last) {
            words[words.count - 1].phonemes.append(".")
        }
        return words
    }

    /// The sentence the way it is said ("$5" is "five dollars"), each word with its token.
    ///
    /// What a number means depends on its neighbours, so the whole sentence is normalized at once. That loses track of
    /// the tokens, so each is normalized alone as well, and the two are matched. Words without a match belong to the
    /// tokens without one at the same place.
    private func spokenWords(of sentence: Sentence) -> [(token: Int, spoken: String)] {
        let source = sentence.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let spoken = Self.normalized(source).split(separator: " ").map(String.init)
        let keys = spoken.map(Self.key)
        let heard = spoken.indices.filter { !keys[$0].isEmpty }

        var expected: [(key: String, token: Int, weight: Int)] = []
        for token in sentence.tokens {
            let raw = tokens[token].raw
            if Self.isPlain(raw) {
                expected.append((Self.key(raw), token, 2))
            } else {
                for word in Self.normalized(raw).split(separator: " ") where !Self.key(String(word)).isEmpty {
                    expected.append((Self.key(String(word)), token, 1))
                }
            }
        }
        guard !expected.isEmpty else { return spoken.map { (sentence.tokens.lowerBound, $0) } }

        var owners = [Int?](repeating: nil, count: spoken.count)
        var last = (heard: -1, expected: -1)
        for match in Self.matches(heard.map { keys[$0] }, expected) + [(heard.count, expected.count)] {
            let free = (last.expected + 1)..<match.expected
            let unmatched = (last.heard + 1)..<match.heard
            for (offset, index) in unmatched.enumerated() {
                let owner = free.isEmpty ? max(last.expected, 0) : free.lowerBound + offset * free.count / unmatched.count
                owners[heard[index]] = expected[owner].token
            }
            if match.heard < heard.count { owners[heard[match.heard]] = expected[match.expected].token }
            last = match
        }
        var token = sentence.tokens.lowerBound
        return spoken.enumerated().map { index, word in
            token = owners[index] ?? token
            return (token, Self.corrected(word, next: index + 1 < spoken.count ? spoken[index + 1] : nil,
                                          position: index == 0 ? .first : .later))
        }
    }

    private enum WordPosition { case first, later }

    /// Words that the pronunciation model gets wrong.
    private static func corrected(_ word: String, next: String?, position: WordPosition) -> String {
        switch word {
        // It would read the letter's name.
        case "A" where position == .first && next != nil: return "a"
        // It would say "stat".
        case "St.": return next?.first?.isUppercase == true ? "Saint" : "Street"
        default: return word
        }
    }

    /// The heaviest common subsequence.
    private static func matches(_ heard: [String], _ expected: [(key: String, token: Int, weight: Int)])
        -> [(heard: Int, expected: Int)] {
        let width = expected.count + 1
        var score = [Int](repeating: 0, count: (heard.count + 1) * width)
        for row in heard.indices.reversed() {
            for column in expected.indices.reversed() {
                let skip = max(score[(row + 1) * width + column], score[row * width + column + 1])
                let take = heard[row] == expected[column].key
                    ? score[(row + 1) * width + column + 1] + expected[column].weight : 0
                score[row * width + column] = max(skip, take)
            }
        }
        var result: [(heard: Int, expected: Int)] = []
        var row = 0, column = 0
        while row < heard.count, column < expected.count {
            let here = score[row * width + column]
            if heard[row] == expected[column].key,
               here == score[(row + 1) * width + column + 1] + expected[column].weight {
                result.append((row, column))
                row += 1
                column += 1
            } else if here == score[(row + 1) * width + column] {
                row += 1
            } else {
                column += 1
            }
        }
        return result
    }

    private static func normalized(_ text: String) -> String {
        NemoTextNormalizer.normalize(text, language: .english)
    }

    private static func key(_ word: String) -> String {
        String(String.UnicodeScalarView(word.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    /// A word that normalizing leaves alone. One that ends in a period may be an abbreviation.
    private static func isPlain(_ raw: String) -> Bool {
        raw.allSatisfy { $0.isLetter || ",;:!?\"“”()".contains($0) }
    }

    /// Without the accents and foreign letters that the pronunciation model cannot read.
    private static func readable(_ word: String) -> String {
        let plain = word.folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.filter { !isForeign($0) }
        return String(String.UnicodeScalarView(plain))
    }

    private static func isForeign(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic && scalar.value >= 0x250 && !(0x1E00...0x1EFF).contains(scalar.value)
    }
}

// MARK: - Timing

/// Turns phoneme durations into word times, in seconds from the start of the request.
private struct KokoroClock {
    private let tokens: [KokoroScript.Token]
    private var elapsed: TimeInterval = 0
    /// A token that the next passage continues. It is reported once, when its end is known.
    private var open: (token: Int, start: TimeInterval, end: TimeInterval)?

    var hasSpoken: Bool { elapsed > 0 }

    init(tokens: [KokoroScript.Token]) {
        self.tokens = tokens
    }

    /// `next` is the word that follows the passage, if it was split off from it.
    mutating func advance(through passage: [KokoroWord], speech: KokoroModel.Speech, next: KokoroWord?) throws
        -> [WordTiming] {
        let frames = speech.durations.reduce(0, +)
        guard speech.durations.count == passage.phonemeCount + 2, frames > 0, speech.sampleRate > 0, !speech.samples.isEmpty
        else { throw KokoroError.failed }
        let length = Double(speech.samples.count) / speech.sampleRate
        var ends: [TimeInterval] = []
        var total = 0.0
        for duration in speech.durations {
            total += duration
            ends.append(elapsed + total / frames * length)
        }

        var result: [WordTiming] = []
        // The start marker is at 0, so a phoneme starts where the entry before it ends.
        var index = 1
        for word in passage {
            let spoken = word.phonemes.lastIndex { !KokoroScript.isPunctuation($0) } ?? 0
            let start = ends[index - 1], end = ends[index + spoken]
            if let current = open, current.token == word.token {
                open = (current.token, current.start, end)
            } else {
                report(into: &result)
                open = (word.token, start, end)
            }
            index += word.phonemes.count + 1
        }
        if next?.token != open?.token { report(into: &result) }
        elapsed += length
        return result
    }

    private mutating func report(into result: inout [WordTiming]) {
        guard let word = open else { return }
        result.append(WordTiming(word: tokens[word.token].word, start: word.start, end: word.end))
        open = nil
    }
}
