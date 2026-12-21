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

/// The snapshot of the outgoing text during a switch wipe. Purely visual: it never takes clicks or scroll events,
/// which go to the reading pane underneath.
private final class SwitchWipeSnapshotView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The views and masks behind the switch wipe. The outgoing text is a snapshot laid exactly over the scroll view (same
/// superview and frame, just above it); the incoming text is the live text view, hidden or revealed by a horizontal
/// mask on the clip view's layer. The scroll view's own layer keeps its top/bottom fade mask: the clip view's layer is
/// a sublayer of it, so the two masks compose instead of replacing each other. The snapshot has the same fade baked in.
/// Both masks are wedges about the blade's pivot below the pane (GlassSweepGeometry), built in each view's own
/// coordinates, which its backing layer shares.
@MainActor
private final class SwitchWipeCurtain {
    enum Cover { case covered, unavailable }

    private let scrollView: ReadingScrollView
    private var snapshot: SwitchWipeSnapshotView?
    private let snapshotMask = CAShapeLayer()
    private let textMask = CAShapeLayer()

    init(scrollView: ReadingScrollView) {
        self.scrollView = scrollView
    }

    /// Lays a picture of what the scroll view shows now over it. Call before the text is replaced.
    func coverWithSnapshot() -> Cover {
        removeSnapshot()
        guard let superview = scrollView.superview, let image = Self.snapshotImage(of: scrollView) else { return .unavailable }
        let view = SwitchWipeSnapshotView(frame: scrollView.frame)
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.imageFrameStyle = .none
        view.isEditable = false
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        superview.addSubview(view, positioned: .above, relativeTo: scrollView)
        snapshot = view
        return .covered
    }

    /// Pass 1: the old text survives right of the blade, the new text is hidden.
    func takeOff(bladeAngle: CGFloat, geometry: GlassSweepGeometry, paneView: NSView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let snapshot { reveal(snapshot, with: snapshotMask, rightOf: bladeAngle, geometry: geometry, paneView: paneView) }
        hideText()
        CATransaction.commit()
    }

    /// Pass 2: the snapshot is gone and the new text shows right of the blade.
    func putOn(bladeAngle: CGFloat, geometry: GlassSweepGeometry, paneView: NSView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        removeSnapshot()
        reveal(clipView, with: textMask, rightOf: bladeAngle, geometry: geometry, paneView: paneView)
        CATransaction.commit()
    }

    /// Back to the plain reading pane: no snapshot, no reveal mask.
    func remove() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        removeSnapshot()
        if let layer = clipView.layer, layer.mask === textMask { layer.mask = nil }
        CATransaction.commit()
    }

    private var clipView: NSClipView { scrollView.contentView }

    private func hideText() {
        let clip = clipView
        if clip.layer == nil { clip.wantsLayer = true }
        guard let layer = clip.layer else { return }
        if layer.mask !== textMask { layer.mask = textMask }
        textMask.frame = layer.bounds
        textMask.path = nil
    }

    /// Opaque on the blade's right (angles past bladeAngle about the pivot), clear on its left.
    private func reveal(_ view: NSView, with mask: CAShapeLayer, rightOf bladeAngle: CGFloat, geometry: GlassSweepGeometry,
                        paneView: NSView) {
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return }
        if layer.mask !== mask { layer.mask = mask }
        mask.frame = layer.bounds
        // Out to well past the pane's far corners, round to past its right edge.
        let pane = paneView.bounds
        let corners = [CGPoint(x: pane.minX, y: pane.maxY), CGPoint(x: pane.maxX, y: pane.maxY),
                       CGPoint(x: pane.minX, y: pane.minY), CGPoint(x: pane.maxX, y: pane.minY)]
        let reach = 1.5 * corners.map { hypot($0.x - geometry.pivot.x, $0.y - geometry.pivot.y) }.max()!
        let endAngle = corners.map(geometry.angle(of:)).max()! + 0.2
        guard bladeAngle < endAngle else {
            mask.path = nil
            return
        }
        func local(_ panePoint: CGPoint) -> CGPoint {
            let p = view.convert(panePoint, from: paneView)
            return CGPoint(x: p.x - view.bounds.minX, y: p.y - view.bounds.minY)
        }
        let path = CGMutablePath()
        path.move(to: local(geometry.pivot))
        let steps = 24
        for i in 0...steps {
            let angle = bladeAngle + (endAngle - bladeAngle) * CGFloat(i) / CGFloat(steps)
            path.addLine(to: local(geometry.point(at: angle, distance: reach)))
        }
        path.closeSubpath()
        mask.path = path
    }

    private func removeSnapshot() {
        snapshot?.layer?.mask = nil
        snapshot?.removeFromSuperview()
        snapshot = nil
    }

    /// The scroll view as drawn, with its top/bottom fade baked in (cacheDisplay draws the views, not the layer tree,
    /// so the fade mask is not in the capture; it also ignores any reveal mask, so the text comes out whole).
    private static func snapshotImage(of scrollView: ReadingScrollView) -> NSImage? {
        let bounds = scrollView.bounds
        guard bounds.width >= 1, bounds.height >= 1,
              let capture = scrollView.bitmapImageRepForCachingDisplay(in: bounds),
              let output = scrollView.bitmapImageRepForCachingDisplay(in: bounds),
              let context = NSGraphicsContext(bitmapImageRep: output) else { return nil }
        scrollView.cacheDisplay(in: bounds, to: capture)
        let top = min(0.5, ReadingScrollView.topFade / bounds.height)
        let bottom = min(0.5, ReadingScrollView.bottomFade / bounds.height)
        let locations: [CGFloat] = [0, bottom, 1 - top, 1]
        let fade = NSGradient(colors: [.clear, .black, .black, .clear], atLocations: locations, colorSpace: .sRGB)
        let rect = NSRect(origin: .zero, size: bounds.size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        capture.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: false, hints: nil)
        // Keeps the capture only where the gradient is opaque; 90° runs bottom (location 0) to top.
        context.cgContext.setBlendMode(.destinationIn)
        fade?.draw(in: rect, angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: bounds.size)
        image.addRepresentation(output)
        return image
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
    /// The switch wipe when new text arrives: a full-pane blade swings in an arc, like a windscreen wiper pivoted below
    /// the pane, left to right taking the old text off, then right to left putting the new text on. The new text is loaded at once (word indices always match playback);
    /// the old text is a snapshot shown during the first pass. Each pass carries its start time.
    private enum SwitchWipe: Equatable {
        case idle
        /// Pass 1, rightward: the old text survives only ahead of (right of) the blade; the new text is hidden.
        case takingOff(start: CFTimeInterval)
        /// Pass 2, leftward: the new text shows behind (right of) the blade; nothing yet ahead of it.
        case puttingOn(start: CFTimeInterval)
    }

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
    /// Each of the switch wipe's two passes.
    private static let switchWipePassDuration: CFTimeInterval = 0.55
    /// How far past the pane's bottom corners, along its arc, the switch-wipe blade starts and ends.
    private static let switchWipeOvershoot: CGFloat = 14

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
    private var switchWipe: SwitchWipe = .idle
    private let curtain: SwitchWipeCurtain
    /// Bumped per switch wipe, so a stale watchdog check from an earlier one does nothing.
    private var switchWipeGeneration = 0
    private var settingsToken: ObservationToken?

    init(playback: PlaybackController, settingsStore: GlassSettingsStore, textView: NSTextView, scrollView: ReadingScrollView, paneView: NSView) {
        self.playback = playback
        self.settingsStore = settingsStore
        self.textView = textView
        self.scrollView = scrollView
        self.paneView = paneView
        curtain = SwitchWipeCurtain(scrollView: scrollView)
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
    /// status refreshes do not reset the pane. Replacing text runs the switch wipe when the glass is animating.
    func load(text: String) {
        guard text != loadedText else { return }
        let wipe = prepareSwitchWipe()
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
        beginSwitchWipe(wipe)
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

    /// A click (not a drag) on the pane, in pane coordinates. While playing, any click on the text pauses, and
    /// while loading it does nothing. Otherwise a word seeks there and plays, and a paused click that misses every word
    /// resumes where it stopped.
    func click(at panePoint: NSPoint) {
        guard let paneView else { return }
        let box = scrollView.convert(scrollView.bounds, to: paneView)
        guard box.contains(panePoint) else { return }
        switch playback.status {
        case .playing:
            playback.togglePlayPause()
            return
        case .loading:
            // Like Space and the play/pause button: wait for the audio instead of seeking again.
            return
        case .paused, .idle, .failed:
            break
        }
        let point = textView.convert(panePoint, from: paneView)
        guard let index = layout.wordIndex(at: point, padding: Self.hitPadding) else {
            if case .paused = playback.status { playback.togglePlayPause() }
            return
        }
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
        // No glass frames, or Reduce Motion: a running switch wipe ends at once (the new text simply shows).
        switch (source, Self.motion) {
        case (.glass, .animated): lastGlassTick = now
        case (.glass, .still): lastGlassTick = now; endSwitchWipe()
        case (.fallback, _): endSwitchWipe()
        }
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
        // The switch wipe owns the glass while it runs: no line wiper, ridge or word glow, so the blades do not fight.
        if let sweep = advanceSwitchWipe(at: now) {
            stampedLine = nil
            var input = GlassReadingInput.none
            input.shiftY = shift
            input.sweep = sweep
            return input
        }
        return readingInput(index: index, timing: timing, phase: phase, shiftY: shift)
    }

    // MARK: Switch wipe

    /// Ends any running switch wipe, then decides how the next text comes in, snapshotting the old text if it is to
    /// be wiped off. Call before the text is replaced. A wipe cut short starts over from the text the pane holds now.
    private func prepareSwitchWipe() -> SwitchWipe {
        // Still taking the old text off: the snapshot on screen is what the user last saw, and the text it hides was
        // never shown. Keep that pass going rather than snapshotting the hidden text and wiping it off in turn.
        if case .takingOff = switchWipe { return switchWipe }
        endSwitchWipe()
        let now = CACurrentMediaTime()
        // Animated only with live glass frames to drive it and a pane on screen to show it (not collapsed or hidden).
        guard Self.motion == .animated, now - lastGlassTick <= Self.fallbackTickInterval, let paneView,
              paneView.window?.isVisible == true, !scrollView.isHiddenOrHasHiddenAncestor else { return .idle }
        guard textView.string.contains(where: { !$0.isWhitespace }) else { return .puttingOn(start: now) }
        switch curtain.coverWithSnapshot() {
        case .covered: return .takingOff(start: now)
        case .unavailable: return .puttingOn(start: now)
        }
    }

    /// Starts the wipe chosen by prepareSwitchWipe once the new text is in, masking it before it is ever drawn.
    private func beginSwitchWipe(_ wipe: SwitchWipe) {
        switchWipe = wipe
        guard wipe != .idle else { return }
        _ = advanceSwitchWipe(at: CACurrentMediaTime())
        switchWipeGeneration += 1
        scheduleSwitchWipeWatchdog(generation: switchWipeGeneration)
    }

    /// Moves the wipe on to `now` and masks the text to match. nil when no wipe is running. The frame a pass ends on
    /// still shows its blade at the far edge, so the glass is cleared edge to edge.
    private func advanceSwitchWipe(at now: CFTimeInterval) -> GlassSweep? {
        guard switchWipe != .idle else { return nil }
        // Collapsed or hidden mid-wipe: end it so this frame (possibly the last before the glass freezes) has no blade.
        guard let paneView, paneView.window?.isVisible == true, !scrollView.isHiddenOrHasHiddenAncestor else {
            endSwitchWipe()
            return nil
        }
        // Angles about the pivot where the blade is just off the glass: the bottom corners are the widest it reaches.
        let pane = paneView.bounds
        let geometry = GlassSweepGeometry(pane: pane)
        let bottomRight = CGPoint(x: pane.maxX, y: pane.minY)
        let swing = geometry.angle(of: bottomRight)
            + Self.switchWipeOvershoot / max(hypot(bottomRight.x - geometry.pivot.x, bottomRight.y - geometry.pivot.y), 1)
        let leftmost = -swing
        let rightmost = swing
        switch switchWipe {
        case .idle:
            return nil
        case .takingOff(let start):
            let t = (now - start) / Self.switchWipePassDuration
            if t >= 1 {
                // Reached the right edge: the old text is gone; the blade turns back next frame.
                switchWipe = .puttingOn(start: now)
                curtain.putOn(bladeAngle: rightmost, geometry: geometry, paneView: paneView)
                return .blade(angle: rightmost, direction: .rightward)
            }
            let angle = leftmost + (rightmost - leftmost) * Self.easeInOut(t)
            // The old text survives only ahead of the blade.
            curtain.takeOff(bladeAngle: angle, geometry: geometry, paneView: paneView)
            return .blade(angle: angle, direction: .rightward)
        case .puttingOn(let start):
            let t = (now - start) / Self.switchWipePassDuration
            if t >= 1 {
                endSwitchWipe()
                return .blade(angle: leftmost, direction: .leftward)
            }
            let angle = rightmost + (leftmost - rightmost) * Self.easeInOut(t)
            // The new text shows behind the blade, which is its right side on the way back.
            curtain.putOn(bladeAngle: angle, geometry: geometry, paneView: paneView)
            return .blade(angle: angle, direction: .leftward)
        }
    }

    /// Back to the plain reading pane at once: snapshot and masks gone, the new text whole.
    private func endSwitchWipe() {
        guard switchWipe != .idle else { return }
        switchWipe = .idle
        curtain.remove()
    }

    /// The glass can stop drawing mid-wipe (occluded, collapsed, frozen) with no word change to trigger a fallback
    /// tick, for instance while paused. Checks while the wipe runs and ends it once glass frames have stopped.
    private func scheduleSwitchWipeWatchdog(generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fallbackTickInterval) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, generation == self.switchWipeGeneration, self.switchWipe != .idle else { return }
                if CACurrentMediaTime() - self.lastGlassTick > Self.fallbackTickInterval {
                    self.endSwitchWipe()
                } else {
                    self.scheduleSwitchWipeWatchdog(generation: generation)
                }
            }
        }
    }

    /// The mockup's easeIO.
    private static func easeInOut(_ t: Double) -> CGFloat {
        let x = min(max(t, 0), 1)
        return CGFloat(x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2)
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
