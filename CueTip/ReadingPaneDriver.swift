import AppKit
import QuartzCore

/// The reading pane's scroll view: no visible scroller, a top/bottom edge fade, and hooks for wheel scrolling
/// (pauses auto-follow) and layout (re-measures the words when the width changes).
final class ReadingScrollView: NSScrollView {
    static let topFade: CGFloat = 6
    static let bottomFade: CGFloat = 8

    var onUserScroll: (() -> Void)?
    var onLayout: (() -> Void)?

    private let fadeMask = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        layer?.mask = fadeMask
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func scrollWheel(with event: NSEvent) {
        // Only real vertical movement pauses auto-follow (not fingers resting on the trackpad, not sideways swipes).
        if event.scrollingDeltaY != 0 { onUserScroll?() }
        super.scrollWheel(with: event)
    }

    override func layout() {
        super.layout()
        updateFadeMask()
        onLayout?()
    }

    private func updateFadeMask() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = layer.bounds
        let height = max(bounds.height, 1)
        let top = min(0.5, Self.topFade / height)
        let bottom = min(0.5, Self.bottomFade / height)
        // Gradient runs from startPoint to endPoint in the layer's unit space; flip it if the layer is.
        let topY: CGFloat = layer.contentsAreFlipped() ? 0 : 1
        fadeMask.startPoint = CGPoint(x: 0.5, y: topY)
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1 - topY)
        fadeMask.locations = [0, NSNumber(value: Double(top)), NSNumber(value: Double(1 - bottom)), 1]
        CATransaction.commit()
    }
}

/// Drives the reading text once per glass frame: current word from playback, colour fades, auto-scroll that keeps the
/// spoken line on the second visible row, and the word/line geometry the glass uses for the glow and the line wiper.
@MainActor
final class ReadingPaneDriver {
    private enum Phase { case playing, holding, stopped }
    private enum AutoFollow { case following, pausedUntil(CFTimeInterval) }
    private enum ScrollSync { case ease, snapToNextTarget }
    private enum TickSource { case glass, fallback }

    /// A colour fade. The colour is drawn every frame as a layout-manager temporary attribute (no relayout); the
    /// shadow lives in the text storage and is only rewritten a few times per fade, since storage edits invalidate
    /// layout from the edited line on.
    private struct Fade {
        let from: ReadingWordLook
        let to: ReadingWordLook
        let start: CFTimeInterval
        var shadowStep: Int
    }

    private static let followPause: CFTimeInterval = 3
    private static let scrollEaseRate: CGFloat = 5
    private static let maxScrollDelta: TimeInterval = 0.05
    private static let wiperDurationShare: TimeInterval = 0.85
    private static let minWordDuration: TimeInterval = 0.06
    /// How far past the pane's edges the blade starts and ends, on top of its lean, so that it and its water are out of sight.
    private static let wiperOvershoot: CGFloat = 8
    private static let hitPadding: CGFloat = 4
    /// More words than this changing at once (a long seek) snap instead of fading.
    private static let maxFadingWords = 240
    private static let fallbackTickInterval: CFTimeInterval = 0.25
    /// Storage writes of the shadow per fade (the last one also writes the final colour).
    private static let shadowSteps = 3

    private let playback: PlaybackController
    private let settingsStore: GlassSettingsStore
    private let textView: NSTextView
    private let scrollView: ReadingScrollView
    private weak var paneView: NSView?

    private var settings: GlassSettings
    private(set) var style: ReadingTextStyle
    private var layout = WordLayout.empty
    private var loadedText: String?
    private var layoutWidth: CGFloat = -1
    private var currentIndex: Int?
    private var fades: [Int: Fade] = [:]
    private var follow: AutoFollow = .following
    private var scrollSync: ScrollSync = .snapToNextTarget
    private var scrollPosition: CGFloat = 0
    private var reportedScroll: CGFloat = 0
    private var lastGlassTick: CFTimeInterval = 0
    /// The line the wiper stamped last frame. When the voice moves on to a later line, the old line is stamped to its
    /// end for one frame so a skipped or unfinished tail does not stay fogged.
    private var stampedLine: Int?
    private var settingsToken: ObservationToken?

    init(playback: PlaybackController, settingsStore: GlassSettingsStore, textView: NSTextView, scrollView: ReadingScrollView, paneView: NSView) {
        self.playback = playback
        self.settingsStore = settingsStore
        self.textView = textView
        self.scrollView = scrollView
        self.paneView = paneView
        settings = settingsStore.settings
        style = ReadingTextStyle(settings: settings)
        settingsToken = settingsStore.addObserver { [weak self] in self?.settingsChanged($0) }
        scrollView.onUserScroll = { [weak self] in self?.userScrolled() }
        // Deferred: re-measuring resizes the document view, which should not happen inside the scroll view's layout pass.
        scrollView.onLayout = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.relayoutIfWidthChanged() } }
        }
    }

    // MARK: Inputs

    /// New text (or none): restyle from scratch, re-measure, scroll to the top. The same text again is a no-op, so
    /// status refreshes do not reset the pane.
    func load(text: String) {
        guard text != loadedText else { return }
        loadedText = text
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: style.baseAttributes))
        clearTemporaryColors()
        currentIndex = nil
        fades = [:]
        stampedLine = nil
        follow = .following
        relayout()
        setScroll(0)
        scrollPosition = 0
        reportedScroll = 0
        scrollSync = .snapToNextTarget
        applyCurrent(index(from: playback.currentWordTiming()), at: CACurrentMediaTime(), animation: .snap)
    }

    /// Keeps the text in step when the glass is not rendering (no Metal, or the panel is occluded).
    func playbackWordChanged() {
        guard CACurrentMediaTime() - lastGlassTick > Self.fallbackTickInterval else { return }
        _ = tick(dt: 0, source: .fallback)
    }

    /// Glass per-frame hook.
    func glassTick(dt: TimeInterval) -> GlassReadingInput {
        tick(dt: dt, source: .glass)
    }

    /// A click (not a drag) on the pane, in pane coordinates. A word seeks there and plays.
    func click(at panePoint: NSPoint) {
        guard let paneView else { return }
        let box = scrollView.convert(scrollView.bounds, to: paneView)
        guard box.contains(panePoint) else { return }
        let point = textView.convert(panePoint, from: paneView)
        guard let index = layout.wordIndex(at: point, padding: Self.hitPadding) else { return }
        follow = .following
        playback.restart(fromUTF16Offset: layout.words[index].range.location)
    }

    private func userScrolled() {
        follow = .pausedUntil(CACurrentMediaTime() + Self.followPause)
    }

    // MARK: Settings and layout

    private func settingsChanged(_ next: GlassSettings) {
        let previous = settings
        settings = next
        guard previous.textSize != next.textSize || previous.upcomingOpacity != next.upcomingOpacity
            || previous.highlight != next.highlight else { return }
        style = ReadingTextStyle(settings: next)
        restyleAll()
        if previous.textSize != next.textSize {
            relayout()
            scrollSync = .snapToNextTarget
        }
    }

    private func relayoutIfWidthChanged() {
        let width = scrollView.contentSize.width
        guard abs(width - layoutWidth) > 0.5 else { return }
        relayout()
        scrollSync = .snapToNextTarget
    }

    private func relayout() {
        let clipSize = scrollView.contentSize
        layoutWidth = clipSize.width
        if abs(textView.frame.width - clipSize.width) > 0.5 {
            textView.setFrameSize(NSSize(width: clipSize.width, height: textView.frame.height))
        }
        layout = WordLayout(textView: textView, style: style)
        stampedLine = nil
        // No extra padding: the document ends at its last line, so the scroll pins there.
        textView.minSize = NSSize(width: 0, height: clipSize.height)
        textView.sizeToFit()
        pinDocumentOrigin()
    }

    /// The text view has been seen sitting 50pt above the clip view's origin, which hid the first line and threw the
    /// centring off by the same amount. The scroll offset is only meaningful with the document at the origin.
    private func pinDocumentOrigin() {
        if textView.frame.origin != .zero { textView.setFrameOrigin(.zero) }
    }

    private func restyleAll() {
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        fades = [:]
        clearTemporaryColors()
        storage.beginEditing()
        storage.setAttributes(style.baseAttributes, range: NSRange(location: 0, length: storage.length))
        for (index, word) in layout.words.enumerated() {
            let state = state(of: index, current: currentIndex)
            guard state != .upcoming else { continue }
            storage.addAttributes(style.look(for: state).attributes, range: word.styleRange)
        }
        storage.endEditing()
    }

    // MARK: Per frame

    private func tick(dt: TimeInterval, source: TickSource) -> GlassReadingInput {
        let now = CACurrentMediaTime()
        if source == .glass { lastGlassTick = now }
        let phase = Self.phase(playback.status)
        let timing = playback.currentWordTiming()

        var index = index(from: timing)
        if index == nil, phase != .stopped { index = currentIndex }
        // Played through to the end: every word stays spoken (an index past the last word) instead of resetting.
        if index == nil, phase == .stopped, playback.lastEnding == .finished { index = layout.words.count }
        // Without glass frames nothing would advance a fade or an eased scroll until the next word: jump instead.
        switch source {
        case .glass:
            applyCurrent(index, at: now, animation: .fade)
            advanceFades(at: now)
        case .fallback:
            applyCurrent(index, at: now, animation: .snap)
            finishFades()
        }
        updateScroll(dt: dt, now: now, source: source)

        // Only glass frames consume scroll and wiper state; a fallback tick's input is discarded.
        guard source == .glass else { return .none }
        let actual = scrollView.contentView.bounds.origin.y.rounded()
        let shift = actual - reportedScroll
        reportedScroll = actual
        return readingInput(index: index, timing: timing, phase: phase, shiftY: shift)
    }

    private func readingInput(index: Int?, timing: (word: AlignedWord, mediaTime: TimeInterval)?, phase: Phase, shiftY: CGFloat) -> GlassReadingInput {
        var input = GlassReadingInput.none
        input.shiftY = shiftY
        guard phase != .stopped, let index, let paneView, let line = layout.line(ofWord: index) else {
            stampedLine = nil
            return input
        }
        let word = layout.words[index]
        let wordRect = textView.convert(word.rect, to: paneView)
        let lineRect = textView.convert(line.rect, to: paneView)
        let box = scrollView.convert(scrollView.bounds, to: paneView)
        let pane = paneView.bounds
        // On screen in the text area and inside the glass (not under a collapsed pane's pill).
        func visible(_ rect: CGRect) -> Bool {
            rect.minY >= max(box.minY, pane.minY) - 0.5 && rect.maxY <= min(box.maxY, pane.maxY) + 0.5
        }
        // Blade centres with the whole leaning blade off the glass. The wipe spans the pane, not just the text area.
        // At the pane's edges the arm leans by 4 * arc / width (see wiperSpace in GlassShaderCommon.h).
        let arc = CGFloat(settings.wiperArc)
        let halfBlade = line.rect.height / 2 + 7 + arc / 2
        let overshoot = halfBlade * 4 * arc / max(pane.width, 1) + Self.wiperOvershoot
        let leftmost = pane.minX - overshoot
        let rightmost = pane.maxX + overshoot

        // Moved forward to a new line: finish the previous one this frame, start the new one next frame.
        let previousLine = stampedLine
        stampedLine = word.line
        if let previousLine, previousLine < word.line, layout.lines.indices.contains(previousLine) {
            let previousRect = textView.convert(layout.lines[previousLine].rect, to: paneView)
            if visible(previousRect) {
                input.lineRect = previousRect
                input.lineStartX = pane.minX
                input.wiperX = rightmost
                input.line = previousLine
                if phase == .playing { input.wordRect = wordRect }
                return input
            }
        }
        guard visible(lineRect) else { return input }
        // No word of this stream has been matched yet (a fresh play of the same text): the index is the old item's,
        // so neither wipe nor show the blade there.
        guard timing != nil else { return input }

        let progress = wiperProgress(index: index, timing: timing)
        input.lineRect = lineRect
        input.line = word.line
        input.lineStartX = pane.minX
        // The blade tracks the spoken point plus the lead, except that the first word of a line sweeps in from the
        // pane's left edge and the last word carries it to the right one, so every line is wiped edge to edge.
        let lead = CGFloat(settings.wiperLead)
        let from = index == line.firstWord ? leftmost : wordRect.minX + lead
        let to = index == line.lastWord ? rightmost : wordRect.maxX + lead
        input.wiperX = from + (to - from) * progress
        // The squeegee rests on the glass between words and while paused, instead of blinking off.
        input.ridge = .on
        if phase == .playing { input.wordRect = wordRect }
        return input
    }

    /// 0...1 across the word, eased, reaching the end at 85% of its spoken duration. Whole word at once with the line
    /// wiper off or Reduce Motion.
    private func wiperProgress(index: Int, timing: (word: AlignedWord, mediaTime: TimeInterval)?) -> CGFloat {
        guard settings.lineWiper == .on, Self.motion == .animated, let timing, timing.word.index == index else { return 1 }
        // A restart anchor (start == end) is a placeholder until the new stream's first word is matched: hold the
        // wiper at the word's start rather than sweeping it and then starting over.
        guard timing.word.end > timing.word.start else { return 0 }
        let duration = max(timing.word.end - timing.word.start, Self.minWordDuration) * Self.wiperDurationShare
        let x = min(max((timing.mediaTime - timing.word.start) / duration, 0), 1)
        return CGFloat(1 - (1 - x) * (1 - x))
    }

    // MARK: Word colours

    private enum StyleAnimation { case fade, snap }

    private func applyCurrent(_ next: Int?, at now: CFTimeInterval, animation: StyleAnimation) {
        guard next != currentIndex else { return }
        let previous = currentIndex
        currentIndex = next
        let count = layout.words.count
        guard count > 0 else { return }
        let low: Int
        let high: Int
        switch (previous, next) {
        case let (a?, b?): low = min(a, b); high = max(a, b)
        case let (a?, nil): low = 0; high = a
        case let (nil, b?): low = 0; high = b
        case (nil, nil): return
        }
        let range = max(0, low)...min(count - 1, high)
        let changed = range.filter { state(of: $0, current: previous) != state(of: $0, current: next) }
        let mode: StyleAnimation = changed.count > Self.maxFadingWords ? .snap : animation

        var edits: [StorageEdit] = []
        for i in changed {
            let target = style.look(for: state(of: i, current: next))
            switch mode {
            case .snap:
                fades[i] = nil
                removeTemporaryColor(layout.words[i].styleRange)
                edits.append((target.attributes, layout.words[i].styleRange))
            case .fade:
                let from = displayedLook(of: i, at: now, fallback: state(of: i, current: previous))
                fades[i] = Fade(from: from, to: target, start: now, shadowStep: 0)
                // The stored look is unchanged until the fade's first shadow step; the colour is drawn on top.
                setTemporaryColor(from, layout.words[i].styleRange)
            }
        }
        apply(edits)
    }

    private func displayedLook(of index: Int, at now: CFTimeInterval, fallback: ReadingWordState) -> ReadingWordLook {
        guard let fade = fades[index] else { return style.look(for: fallback) }
        return ReadingWordLook.mix(fade.from, fade.to, (now - fade.start) / ReadingTextStyle.fadeDuration)
    }

    private func advanceFades(at now: CFTimeInterval) {
        guard !fades.isEmpty else { return }
        var edits: [StorageEdit] = []
        for (index, fade) in fades {
            guard layout.words.indices.contains(index) else {
                fades[index] = nil
                continue
            }
            let range = layout.words[index].styleRange
            let t = (now - fade.start) / ReadingTextStyle.fadeDuration
            if t >= 1 {
                fades[index] = nil
                removeTemporaryColor(range)
                edits.append((fade.to.attributes, range))
                continue
            }
            let look = ReadingWordLook.mix(fade.from, fade.to, t)
            setTemporaryColor(look, range)
            let step = min(Self.shadowSteps - 1, Int(t * Double(Self.shadowSteps)))
            if step > fade.shadowStep {
                fades[index]?.shadowStep = step
                let shadowLook = ReadingWordLook.mix(fade.from, fade.to, Double(step) / Double(Self.shadowSteps))
                if let shadow = shadowLook.attributes[.shadow] { edits.append(([.shadow: shadow], range)) }
            }
        }
        apply(edits)
    }

    /// Ends every fade at its target look (used when no glass frames are running).
    private func finishFades() {
        guard !fades.isEmpty else { return }
        var edits: [StorageEdit] = []
        for (index, fade) in fades where layout.words.indices.contains(index) {
            let range = layout.words[index].styleRange
            removeTemporaryColor(range)
            edits.append((fade.to.attributes, range))
        }
        apply(edits)
        fades = [:]
    }

    private typealias StorageEdit = (attributes: [NSAttributedString.Key: Any], range: NSRange)

    /// Applies style changes as one batch. Temporary colours must be set or removed outside this: that can make the
    /// layout manager generate glyphs, which throws while the text storage is between beginEditing and endEditing.
    private func apply(_ edits: [StorageEdit]) {
        guard !edits.isEmpty, let storage = textView.textStorage else { return }
        storage.beginEditing()
        for edit in edits { storage.addAttributes(edit.attributes, range: edit.range) }
        storage.endEditing()
    }

    private func setTemporaryColor(_ look: ReadingWordLook, _ range: NSRange) {
        guard let color = look.attributes[.foregroundColor] else { return }
        textView.layoutManager?.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
    }

    private func removeTemporaryColor(_ range: NSRange) {
        textView.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
    }

    private func clearTemporaryColors() {
        guard let length = textView.textStorage?.length, length > 0 else { return }
        removeTemporaryColor(NSRange(location: 0, length: length))
    }

    private func state(of index: Int, current: Int?) -> ReadingWordState {
        guard let current else { return .upcoming }
        if index < current { return .spoken }
        if index == current { return .current }
        return .upcoming
    }

    // MARK: Scrolling

    private func updateScroll(dt: TimeInterval, now: CFTimeInterval, source: TickSource) {
        pinDocumentOrigin()
        let clip = scrollView.contentView
        let actual = clip.bounds.origin.y
        if abs(actual - scrollPosition.rounded()) > 0.5 { scrollPosition = actual }

        if case .pausedUntil(let until) = follow {
            guard now >= until else { return }
            follow = .following
        }
        guard let index = currentIndex, let line = layout.line(ofWord: index) else { return }
        let maxScroll = max(0, textView.frame.height - clip.bounds.height)
        // Like a regular text scroll view: the spoken line sits at the centre, pinned at the top and bottom ends.
        let target = min(max(0, line.rect.midY - clip.bounds.height / 2), maxScroll)

        switch scrollSync {
        case .snapToNextTarget:
            scrollPosition = target
            scrollSync = .ease
            setScroll(target.rounded())
            // The text was replaced or re-flowed, not moved: the mask should not scroll with it.
            reportedScroll = clip.bounds.origin.y.rounded()
            return
        case .ease:
            break
        }
        let factor: CGFloat
        switch (Self.motion, source) {
        case (.still, _), (_, .fallback): factor = 1
        case (.animated, .glass): factor = min(1, CGFloat(min(dt, Self.maxScrollDelta)) * Self.scrollEaseRate)
        }
        scrollPosition += (target - scrollPosition) * factor
        let rounded = scrollPosition.rounded()
        if rounded != actual.rounded() || actual != actual.rounded() { setScroll(rounded) }
    }

    private func setScroll(_ y: CGFloat) {
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: Helpers

    private func index(from timing: (word: AlignedWord, mediaTime: TimeInterval)?) -> Int? {
        guard let timing, layout.words.indices.contains(timing.word.index) else { return nil }
        return timing.word.index
    }

    private static func phase(_ status: PlaybackStatus) -> Phase {
        switch status {
        case .playing: return .playing
        case .loading, .paused: return .holding
        case .idle, .failed: return .stopped
        }
    }

    private static var motion: GlassMotion {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .still : .animated
    }
}
