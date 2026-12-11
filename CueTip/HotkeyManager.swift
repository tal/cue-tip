import AppKit
import Carbon.HIToolbox

enum HotkeyAction: CaseIterable {
    case playPause, skip, stop, readSelection, readClipboard, toggleFloatingBar, focusResponseCards
}

struct HotkeyBinding {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let display: String
}

enum HotkeyRegistrationResult {
    case registered
    case unavailable(OSStatus)
}

@MainActor
final class HotkeyManager {
    private static let signature: OSType = 0x43546970 // 'CTip'
    private static let chord = UInt32(cmdKey | optionKey | controlKey)

    static let defaults: [HotkeyAction: HotkeyBinding] = [
        .playPause: HotkeyBinding(keyCode: UInt32(kVK_ANSI_P), carbonModifiers: chord, display: "⌃⌥⌘P"),
        .skip: HotkeyBinding(keyCode: UInt32(kVK_ANSI_N), carbonModifiers: chord, display: "⌃⌥⌘N"),
        .stop: HotkeyBinding(keyCode: UInt32(kVK_ANSI_Period), carbonModifiers: chord, display: "⌃⌥⌘."),
        .readSelection: HotkeyBinding(keyCode: UInt32(kVK_ANSI_S), carbonModifiers: chord, display: "⌃⌥⌘S"),
        .readClipboard: HotkeyBinding(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: chord, display: "⌃⌥⌘V"),
        .toggleFloatingBar: HotkeyBinding(keyCode: UInt32(kVK_ANSI_B), carbonModifiers: chord, display: "⌃⌥⌘B"),
        .focusResponseCards: HotkeyBinding(keyCode: UInt32(kVK_ANSI_R), carbonModifiers: chord, display: "⌃⌥⌘R")
    ]

    private let handler: @MainActor (HotkeyAction) -> Void
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]

    init(handler: @escaping @MainActor (HotkeyAction) -> Void) {
        self.handler = handler
    }

    private static var orderedActions: [HotkeyAction] { HotkeyAction.allCases }

    func registerDefaults() -> [HotkeyAction: HotkeyRegistrationResult] {
        unregisterAll()
        installEventHandlerIfNeeded()

        var results: [HotkeyAction: HotkeyRegistrationResult] = [:]
        for (index, action) in Self.orderedActions.enumerated() {
            guard let binding = Self.defaults[action] else { continue }
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: UInt32(index))
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(binding.keyCode, binding.carbonModifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                hotKeyRefs[UInt32(index)] = ref
                results[action] = .registered
            } else {
                NSLog("cue-tip: hotkey %@ unavailable (OSStatus %d)", binding.display, status)
                results[action] = .unavailable(status)
            }
        }
        return results
    }

    func unregisterAll() {
        for ref in hotKeyRefs.values { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard result == noErr, hotKeyID.signature == HotkeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let index = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { manager.dispatch(index: index) }
            }
            return noErr
        }, 1, &spec, userData, &eventHandlerRef)
        if status != noErr {
            NSLog("cue-tip: InstallEventHandler failed (OSStatus %d)", status)
        }
    }

    private func dispatch(index: UInt32) {
        let actions = Self.orderedActions
        guard Int(index) < actions.count else { return }
        handler(actions[Int(index)])
    }
}
