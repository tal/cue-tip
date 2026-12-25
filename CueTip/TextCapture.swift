import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum CaptureResult {
    case text(String)
    case empty
    case needsAccessibility
    /// An earlier capture is still running, and will deliver the selection.
    case busy
}

@MainActor
enum TextCapture {
    static func selection() async -> CaptureResult {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return .needsAccessibility }

        if let selection = accessibilitySelection(), !selection.text.isEmpty {
            switch selection.content {
            case .native: return .text(selection.text)
            case .web:
                switch await copier.copy(of: selection.text) {
                case .text(let copied): return .text(addingBreaks(from: copied, to: selection.text))
                case .nothing: return .text(selection.text)
                case .busy: return .busy
                }
            }
        }
        switch await copier.copy(of: nil) {
        case .text(let copied):
            let text = copied.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .empty : .text(text)
        case .nothing: return .empty
        case .busy: return .busy
        }
    }

    static func clipboard() -> CaptureResult {
        let text = (NSPasteboard.general.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .empty : .text(text)
    }

    // MARK: Breaks

    private enum Gap: Int { case none, space, line, paragraph }

    /// Characters compared to find the place again after one text has something the other lacks.
    nonisolated private static let probeLength = 8
    /// How much accessibility text without a counterpart in the copy is stepped over: a list marker when there are only
    /// a few characters to compare, more (text a page leaves out of copies) when there are enough to be sure.
    nonisolated private static let markerLimit = 12
    nonisolated private static let omissionLimit = 64

    /// The accessibility text with the line breaks and spaces of the copy where it has fewer.
    ///
    /// Every word comes from the accessibility text. The copy can lack list numbers, be cut short or added to by the
    /// page, or be of something else, so it only says where the breaks go, up to where the two texts part.
    nonisolated static func addingBreaks(from copied: String, to accessible: String) -> String {
        let source = pieces(of: accessible), copy = pieces(of: copied)
        var gaps = source.map(\.gap)
        var at = 0, next = 0
        while at < source.count, next < copy.count {
            let gap = copy[next].gap
            if source[at].key != copy[next].key || gap.rawValue >= Gap.line.rawValue {
                // Compare within the line: the next one may start with a marker that the copy lacks.
                var probe = next + 1
                while probe < copy.count, probe - next < probeLength, copy[probe].gap.rawValue < Gap.line.rawValue { probe += 1 }
                let wanted = copy[next..<probe].map(\.key)
                let limit = wanted.count == probeLength ? omissionLimit : markerLimit
                guard let skipped = (0...limit).first(where: { skip in
                    let start = at + skip
                    return start + wanted.count <= source.count
                        && source[start..<(start + wanted.count)].lazy.map(\.key).elementsEqual(wanted)
                }) else { break }
                // The break goes before what was stepped over: a marker belongs to its item.
                if at > 0, gap.rawValue > gaps[at].rawValue { gaps[at] = gap }
                at += skipped
            } else if at > 0, gap.rawValue > gaps[at].rawValue {
                gaps[at] = gap
            }
            at += 1
            next += 1
        }

        var result = ""
        for (piece, gap) in zip(source, gaps) {
            if gap == piece.gap {
                result += piece.space
            } else {
                switch gap {
                case .none: break
                case .space: result += " "
                case .line: result += "\n"
                case .paragraph: result += "\n\n"
                }
            }
            result.append(piece.character)
        }
        return result
    }

    /// A visible character and the whitespace before it.
    private struct Piece {
        let character: Character
        /// Pages can show text in capitals that is not written so.
        let key: String
        let space: String
        let gap: Gap
    }

    nonisolated private static func pieces(of text: String) -> [Piece] {
        var result: [Piece] = []
        var space = ""
        for character in text {
            guard !character.isWhitespace else {
                space.append(character)
                continue
            }
            let gap: Gap
            switch space.count(where: \.isNewline) {
            case 0: gap = space.isEmpty ? .none : .space
            case 1: gap = .line
            default: gap = .paragraph
            }
            result.append(Piece(character: character, key: character.lowercased(), space: space, gap: gap))
            space = ""
        }
        return result
    }

    // MARK: Accessibility

    /// What the selection is in. Chromium (browsers and Electron apps) joins the paragraphs of a web selection with
    /// nothing between them ("did not pass.One event"), and WebKit with a single line break, so a copy shows where the breaks go.
    private enum SelectionContent { case native, web }

    private static func accessibilitySelection() -> (text: String, content: SelectionContent)? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(focused, to: AXUIElement.self)
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let string = selected as? String else { return nil }
        // Only web content has text markers.
        var markers: CFTypeRef?
        let hasMarkers = AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markers) == .success
        return (string.trimmingCharacters(in: .whitespacesAndNewlines), hasMarkers ? .web : .native)
    }

    // MARK: Simulated Cmd-C

    private static let copier = SelectionCopier(pasteboard: .general, sendCopy: postCopyKeystroke)

    private static func postCopyKeystroke() {
        let source = CGEventSource(stateID: .privateState)
        let keyCode = CGKeyCode(kVK_ANSI_C)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// Copies the selection by way of the pasteboard, and puts back what was there.
@MainActor
final class SelectionCopier {
    enum Outcome: Equatable {
        case text(String)
        case nothing
        /// Another copy is in progress. Two at once would take each other's text for the user's clipboard.
        case busy
    }

    private enum Phase { case idle, copying }

    private struct Snapshot {
        let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]
    }

    /// How long a capture waits for the app to copy.
    private static let wait: Duration = .milliseconds(300)
    /// How much longer a copy that comes too late to be used is still undone.
    private static let lateWait: Duration = .seconds(3)
    private static let poll: Duration = .milliseconds(20)

    private let pasteboard: NSPasteboard
    private let sendCopy: () -> Void
    private var phase: Phase = .idle
    private var lateCopy: Task<Void, Never>?

    init(pasteboard: NSPasteboard, sendCopy: @escaping () -> Void) {
        self.pasteboard = pasteboard
        self.sendCopy = sendCopy
    }

    /// `selection` is the selected text when it is already known, and the copy only adds to it.
    func copy(of selection: String?) async -> Outcome {
        guard phase == .idle else { return .busy }
        phase = .copying
        defer { phase = .idle }
        if let lateCopy {
            // The app still owes a copy. A second one would arrive with nothing left to undo it.
            guard selection == nil else { return .nothing }
            await lateCopy.value
        }

        let saved = snapshot()
        let startCount = pasteboard.changeCount
        sendCopy()

        let deadline = ContinuousClock.now + Self.wait
        // The count changes when the app clears the pasteboard, which can be before it has written the text.
        while pasteboard.changeCount == startCount || pasteboard.string(forType: .string) == nil,
              ContinuousClock.now < deadline {
            try? await Task.sleep(for: Self.poll)
        }
        if pasteboard.changeCount != startCount {
            let text = pasteboard.string(forType: .string)
            restore(saved)
            return text.map { .text($0) } ?? .nothing
        }
        if let selection {
            lateCopy = Task { [weak self] in
                await self?.undoLateCopy(of: selection, saved: saved, startCount: startCount)
                self?.lateCopy = nil
            }
        }
        return .nothing
    }

    /// Watches for the copy after its capture gave up on it. Anything else that arrives is the user's, and is kept.
    private func undoLateCopy(of selection: String, saved: Snapshot, startCount: Int) async {
        var saved = saved
        var handled = startCount
        var seen = startCount
        let deadline = ContinuousClock.now + Self.lateWait
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: Self.poll)
            let count = pasteboard.changeCount
            // Look only once the content has had a moment to be written.
            defer { seen = count }
            guard count != handled, count == seen else { continue }
            if let text = pasteboard.string(forType: .string), Self.isCopy(text, of: selection) {
                restore(saved)
                return
            }
            saved = snapshot()
            handled = count
        }
    }

    /// Whether `text` is what copying `selection` gives: its first line is in there, and most of the length.
    private static func isCopy(_ text: String, of selection: String) -> Bool {
        func visible(_ text: some StringProtocol) -> String { text.lowercased().filter { !$0.isWhitespace } }
        guard let line = text.split(whereSeparator: \.isNewline).lazy.map({ visible($0) }).first(where: { !$0.isEmpty })
        else { return false }
        let whole = visible(selection)
        return whole.contains(line) && visible(text).count * 2 >= whole.count
    }

    private func snapshot() -> Snapshot {
        Snapshot(items: (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type: type, data: $0) } }
        })
    }

    private func restore(_ snapshot: Snapshot) {
        pasteboard.clearContents()
        let items = snapshot.items.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
