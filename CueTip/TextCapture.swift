import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum CaptureResult {
    case text(String)
    case empty
    case needsAccessibility
}

@MainActor
enum TextCapture {
    static func selection() async -> CaptureResult {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return .needsAccessibility }

        if let text = accessibilitySelection(), !text.isEmpty {
            return .text(text)
        }
        let copied = await simulatedCopy()
        return copied.isEmpty ? .empty : .text(copied)
    }

    static func clipboard() -> CaptureResult {
        let text = (NSPasteboard.general.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .empty : .text(text)
    }

    // MARK: Accessibility

    private static func accessibilitySelection() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(focused, to: AXUIElement.self)
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let string = selected as? String else { return nil }
        return string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Simulated Cmd-C

    private struct PasteboardSnapshot {
        let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> PasteboardSnapshot {
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type: type, data: $0) } }
        }
        return PasteboardSnapshot(items: items)
    }

    private static func restore(_ snapshot: PasteboardSnapshot, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let items = snapshot.items.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    private static func simulatedCopy() async -> String {
        let pasteboard = NSPasteboard.general
        let saved = snapshot(pasteboard)
        let startCount = pasteboard.changeCount

        let source = CGEventSource(stateID: .privateState)
        let keyCode = CGKeyCode(kVK_ANSI_C)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }

        var waited = 0
        while pasteboard.changeCount == startCount && waited < 300 {
            try? await Task.sleep(for: .milliseconds(20))
            waited += 20
        }

        var result = ""
        if pasteboard.changeCount != startCount {
            result = (pasteboard.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            restore(saved, to: pasteboard)
        }
        return result
    }
}
