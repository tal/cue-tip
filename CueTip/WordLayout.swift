import AppKit

/// Word and line geometry of the reading text, read once from the TextKit 1 layout manager.
///
/// Word indices are `WordAligner.wordRanges(in:)` indices, so they equal `AlignedWord.index`. All rects are in the text
/// view's own coordinates (flipped, y-down). Rebuilt on text, width or text-size changes, never per frame.
struct WordLayout {
    struct Word {
        /// The aligner's (trimmed) word range.
        let range: NSRange
        /// The range that takes the word's colour: from the start of its whitespace-delimited token up to the start
        /// of the next word's token, so punctuation and dropped tokens (a lone dash) change colour with it.
        let styleRange: NSRange
        /// Glyph box: the word's horizontal extent, and the line's ascender-to-descender box vertically.
        let rect: CGRect
        let line: Int
    }

    struct Line {
        let firstWord: Int
        let lastWord: Int
        /// The full line fragment (lineHeight tall), used for scrolling.
        let fragment: CGRect
        /// From the first word's left edge to the last word's right edge, glyph-box tall.
        let rect: CGRect
    }

    static let empty = WordLayout(words: [], lines: [], contentHeight: 0)

    let words: [Word]
    let lines: [Line]
    /// Height of the laid-out text, without any scroll padding.
    let contentHeight: CGFloat

    init(words: [Word], lines: [Line], contentHeight: CGFloat) {
        self.words = words
        self.lines = lines
        self.contentHeight = contentHeight
    }

    init(textView: NSTextView, style: ReadingTextStyle) {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage, storage.length > 0 else {
            self = .empty
            return
        }
        layoutManager.ensureLayout(for: container)
        let origin = textView.textContainerOrigin
        let ranges = WordAligner.wordRanges(in: storage.string)
        let styleRanges = Self.styleRanges(for: ranges, in: storage.string as NSString)
        let boxInset = (style.lineHeight - style.glyphBoxHeight) / 2

        var words: [Word] = []
        var lines: [Line] = []
        words.reserveCapacity(ranges.count)
        var lineFirst = 0
        var lineFragment: CGRect?
        var lineMinX: CGFloat = 0
        var lineMaxX: CGFloat = 0

        func closeLine(lastWord: Int) {
            guard let fragment = lineFragment else { return }
            let box = CGRect(x: lineMinX, y: fragment.minY + boxInset, width: lineMaxX - lineMinX, height: style.glyphBoxHeight)
            lines.append(Line(firstWord: lineFirst, lastWord: lastWord, fragment: fragment, rect: box))
        }

        for (index, range) in ranges.enumerated() {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else {
                // Should not happen for a non-empty token; keep indices aligned with a zero-size box.
                let previous = words.last?.rect ?? CGRect(origin: origin, size: .zero)
                let rect = CGRect(x: previous.maxX, y: previous.minY, width: 0, height: previous.height)
                words.append(Word(range: range, styleRange: styleRanges[index], rect: rect, line: lines.count))
                continue
            }
            var fragmentGlyphs = NSRange()
            var fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &fragmentGlyphs)
            fragment = fragment.offsetBy(dx: origin.x, dy: origin.y)
            // A token that wraps (a long path or URL) is boxed on its first line only.
            let onLine = NSIntersectionRange(glyphs, fragmentGlyphs)
            let bounds = layoutManager.boundingRect(forGlyphRange: onLine.length > 0 ? onLine : glyphs, in: container)
                .offsetBy(dx: origin.x, dy: origin.y)

            if let current = lineFragment, abs(current.minY - fragment.minY) < 0.5 {
                lineMaxX = max(lineMaxX, bounds.maxX)
            } else {
                closeLine(lastWord: index - 1)
                lineFirst = index
                lineFragment = fragment
                lineMinX = bounds.minX
                lineMaxX = bounds.maxX
            }
            let rect = CGRect(x: bounds.minX, y: fragment.minY + boxInset, width: bounds.width, height: style.glyphBoxHeight)
            words.append(Word(range: range, styleRange: styleRanges[index], rect: rect, line: lines.count))
        }
        closeLine(lastWord: ranges.count - 1)

        self.words = words
        self.lines = lines
        contentHeight = layoutManager.usedRect(for: container).height + origin.y * 2
    }

    private static func styleRanges(for ranges: [NSRange], in ns: NSString) -> [NSRange] {
        func isWhitespace(_ unit: unichar) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        var starts: [Int] = []
        starts.reserveCapacity(ranges.count)
        var floor = 0
        for range in ranges {
            var start = range.location
            while start > floor, !isWhitespace(ns.character(at: start - 1)) { start -= 1 }
            starts.append(start)
            floor = NSMaxRange(range)
        }
        return ranges.indices.map { index in
            let end = index + 1 < starts.count ? starts[index + 1] : ns.length
            return NSRange(location: starts[index], length: max(0, end - starts[index]))
        }
    }

    func line(ofWord index: Int) -> Line? {
        guard words.indices.contains(index) else { return nil }
        let line = words[index].line
        return lines.indices.contains(line) ? lines[line] : nil
    }

    /// The word whose glyph box, padded by `padding`, contains `point` (text-view coordinates).
    func wordIndex(at point: CGPoint, padding: CGFloat) -> Int? {
        // Lines are in reading order, top to bottom: binary search for the line containing y.
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].fragment.maxY <= point.y { low = mid + 1 } else { high = mid }
        }
        guard low < lines.count, lines[low].fragment.minY <= point.y else { return nil }
        let line = lines[low]
        guard line.firstWord <= line.lastWord else { return nil }
        for index in line.firstWord...line.lastWord {
            let box = words[index].rect
            let hit = CGRect(x: box.minX - padding, y: line.fragment.minY, width: box.width + padding * 2, height: line.fragment.height)
            if hit.contains(point) { return index }
        }
        return nil
    }
}
