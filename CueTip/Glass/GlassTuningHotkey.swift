import AppKit
import Carbon.HIToolbox

@MainActor final class GlassTuningHotkey {
    static let signature: OSType = 0x4354676C // 'CTgl'
    static let display = "⌥⌘D"

    private let handler: @MainActor () -> Void
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    init(handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    func register() -> HotkeyRegistrationResult {
        guard hotKeyRef == nil else { return .registered }
        installEventHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 0)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(cmdKey | optionKey), id,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            hotKeyRef = ref
            return .registered
        }
        NSLog("cue-tip: hotkey %@ unavailable (OSStatus %d)", Self.display, status)
        return .unavailable(status)
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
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
            guard result == noErr, hotKeyID.signature == GlassTuningHotkey.signature else { return OSStatus(eventNotHandledErr) }
            let hotkey = Unmanaged<GlassTuningHotkey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { hotkey.handler() }
            }
            return noErr
        }, 1, &spec, userData, &eventHandlerRef)
        if status != noErr {
            NSLog("cue-tip: InstallEventHandler failed for glass tuning hotkey (OSStatus %d)", status)
        }
    }
}
