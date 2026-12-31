import AppKit
import Carbon.HIToolbox
import Combine

enum HotkeyAction: String, CaseIterable {
    case playPause, skip, stop, readSelection, readClipboard, toggleFloatingBar, focusResponseCards, glassTuning

    var title: String {
        switch self {
        case .playPause: return "Play or Pause"
        case .skip: return "Skip"
        case .stop: return "Stop"
        case .readSelection: return "Read Selection"
        case .readClipboard: return "Read Clipboard"
        case .toggleFloatingBar: return "Toggle Floating Reading Pane"
        case .focusResponseCards: return "Focus Newest Response Card"
        case .glassTuning: return "Toggle Glass Tuning"
        }
    }

    var defaultBinding: HotkeyBinding {
        let chord = UInt32(cmdKey | optionKey | controlKey)
        switch self {
        case .playPause: return HotkeyBinding(kVK_ANSI_P, chord, "P")
        case .skip: return HotkeyBinding(kVK_ANSI_N, chord, "N")
        case .stop: return HotkeyBinding(kVK_ANSI_Period, chord, ".")
        case .readSelection: return HotkeyBinding(kVK_ANSI_S, chord, "S")
        case .readClipboard: return HotkeyBinding(kVK_ANSI_V, chord, "V")
        case .toggleFloatingBar: return HotkeyBinding(kVK_ANSI_B, chord, "B")
        case .focusResponseCards: return HotkeyBinding(kVK_ANSI_R, chord, "R")
        case .glassTuning: return HotkeyBinding(kVK_ANSI_D, UInt32(cmdKey | optionKey), "D")
        }
    }
}

struct HotkeyBinding: Codable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let keyLabel: String

    init(_ keyCode: Int, _ carbonModifiers: UInt32, _ keyLabel: String) {
        self.keyCode = UInt32(keyCode)
        self.carbonModifiers = carbonModifiers
        self.keyLabel = keyLabel
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.intersection([.control, .option, .command]).isEmpty else { return nil }

        var modifiers: Int = 0
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        if flags.contains(.command) { modifiers |= cmdKey }

        let code = Int(event.keyCode)
        let label = Self.specialKeyLabels[code] ?? event.characters(byApplyingModifiers: [])?.uppercased()
        guard let label, !label.isEmpty,
              label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) })
        else { return nil }
        self.init(code, UInt32(modifiers), label)
    }

    var display: String {
        let symbols = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return symbols.compactMap { flag, symbol in carbonModifiers & UInt32(flag) != 0 ? symbol : nil }.joined() + keyLabel
    }

    func matches(_ other: HotkeyBinding) -> Bool {
        keyCode == other.keyCode && carbonModifiers == other.carbonModifiers
    }

    static let specialKeyLabels = [
        kVK_Return: "↩", kVK_Escape: "⎋", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Tab: "⇥", kVK_Space: "Space", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_ANSI_KeypadEnter: "⌤",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]
}

@MainActor
final class HotkeyManager: ObservableObject {
    private static let signature: OSType = 0x43546970 // 'CTip'
    private static let defaultsKey = "hotkeys.bindings"

    private struct Override: Codable {
        // An override with no binding disables the shortcut.
        let binding: HotkeyBinding?
    }

    private struct Registration {
        let id: UInt32
        let ref: EventHotKeyRef
    }

    @Published private var overrides: [String: Override]
    @Published private var registrations: [HotkeyAction: Registration] = [:]
    @Published private(set) var recording: HotkeyAction?
    @Published private(set) var message: String?

    private let defaults: UserDefaults
    private let handler: @MainActor (HotkeyAction) -> Void
    private var eventHandlerRef: EventHandlerRef?
    private var nextRegistrationID: UInt32 = 0

    init(defaults: UserDefaults = .standard, handler: @escaping @MainActor (HotkeyAction) -> Void) {
        self.defaults = defaults
        self.handler = handler
        overrides = Self.savedOverrides(in: defaults)
    }

    // MARK: Saved bindings, for the config file

    /// Nil when the shortcut is turned off.
    static func savedBinding(for action: HotkeyAction, in defaults: UserDefaults) -> HotkeyBinding? {
        binding(for: action, overrides: savedOverrides(in: defaults))
    }

    /// A default that was given to another action yields to it.
    private static func binding(for action: HotkeyAction, overrides: [String: Override]) -> HotkeyBinding? {
        if let override = overrides[action.rawValue] { return override.binding }
        let taken = overrides.values.contains { $0.binding?.matches(action.defaultBinding) == true }
        return taken ? nil : action.defaultBinding
    }

    /// Saves a shortcut without registering it; nil turns it off.
    static func saveBinding(_ binding: HotkeyBinding?, for action: HotkeyAction, in defaults: UserDefaults) {
        var overrides = savedOverrides(in: defaults)
        // Unchanged: keeps the label the key was recorded with, which depends on the keyboard layout.
        if let binding, let saved = overrides[action.rawValue]?.binding, saved.matches(binding) { return }
        overrides[action.rawValue] = override(binding, for: action)
        save(overrides, in: defaults)
    }

    /// Nil for the default, which is not saved.
    private static func override(_ binding: HotkeyBinding?, for action: HotkeyAction) -> Override? {
        if let binding, action.defaultBinding.matches(binding) { return nil }
        return Override(binding: binding)
    }

    /// Takes up shortcuts that were saved with `saveBinding`.
    func reload() {
        unregisterAll()
        overrides = Self.savedOverrides(in: defaults)
        registerBindings()
    }

    private static func savedOverrides(in defaults: UserDefaults) -> [String: Override] {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode([String: Override].self, from: $0) } ?? [:]
    }

    private static func save(_ overrides: [String: Override], in defaults: UserDefaults) {
        if overrides.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
        } else if let encoded = try? JSONEncoder().encode(overrides) {
            defaults.set(encoded, forKey: defaultsKey)
        }
    }

    func binding(for action: HotkeyAction) -> HotkeyBinding? {
        Self.binding(for: action, overrides: overrides)
    }

    func isRegistered(_ action: HotkeyAction) -> Bool { registrations[action] != nil }
    var hasOverrides: Bool { !overrides.isEmpty }

    func registerBindings() {
        guard installEventHandler() else { return }
        for action in HotkeyAction.allCases where !isRegistered(action) {
            if let binding = binding(for: action) { registrations[action] = register(binding) }
        }
    }

    func beginRecording(_ action: HotkeyAction) {
        message = nil
        recording = action
    }

    func cancelRecording() {
        recording = nil
        message = nil
    }

    func record(_ event: NSEvent) -> Bool {
        guard let action = recording else { return false }
        guard !event.isARepeat else { return true }
        if Int(event.keyCode) == kVK_Escape,
           event.modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty {
            cancelRecording()
        } else if let binding = HotkeyBinding(event: event) {
            assign(binding, to: action)
        } else {
            message = "Press a key with Control, Option, or Command."
        }
        return true
    }

    func clear(_ action: HotkeyAction) {
        cancelRecording()
        unregister(action)
        overrides[action.rawValue] = Override(binding: nil)
        saveOverrides()
        registerBindings()  // A default that had yielded to this shortcut is free again.
    }

    func restoreDefaults() {
        unregisterAll()
        overrides = [:]
        defaults.removeObject(forKey: Self.defaultsKey)
        registerBindings()
    }

    func unregisterAll() {
        cancelRecording()
        for registration in registrations.values { UnregisterEventHotKey(registration.ref) }
        registrations.removeAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func assign(_ binding: HotkeyBinding, to action: HotkeyAction) {
        if let other = HotkeyAction.allCases.first(where: { $0 != action && self.binding(for: $0)?.matches(binding) == true }) {
            message = "\(binding.display) is assigned to \(other.title)."
            return
        }
        if isRegistered(action), self.binding(for: action)?.matches(binding) == true {
            cancelRecording()
            return
        }

        guard installEventHandler(), let registration = register(binding) else {
            message = "\(binding.display) is unavailable. Try another shortcut."
            return
        }
        unregister(action)
        registrations[action] = registration
        overrides[action.rawValue] = Self.override(binding, for: action)
        saveOverrides()
        registerBindings()
        cancelRecording()
    }

    private func saveOverrides() { Self.save(overrides, in: defaults) }

    private func unregister(_ action: HotkeyAction) {
        if let registration = registrations.removeValue(forKey: action) { UnregisterEventHotKey(registration.ref) }
    }

    private func register(_ binding: HotkeyBinding) -> Registration? {
        nextRegistrationID += 1
        let id = EventHotKeyID(signature: Self.signature, id: nextRegistrationID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(binding.keyCode, binding.carbonModifiers, id,
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else {
            NSLog("cue-tip: hotkey %@ unavailable (OSStatus %d)", binding.display, status)
            return nil
        }
        return Registration(id: id.id, ref: ref)
    }

    private func installEventHandler() -> Bool {
        if eventHandlerRef != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard result == noErr, hotKeyID.signature == HotkeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { manager.dispatch(id: id) }
            }
            return noErr
        }, 1, &spec, userData, &eventHandlerRef)
        if status != noErr {
            NSLog("cue-tip: InstallEventHandler failed (OSStatus %d)", status)
        }
        return status == noErr
    }

    private func dispatch(id: UInt32) {
        guard let action = registrations.first(where: { $0.value.id == id })?.key else { return }
        if let recording, let binding = binding(for: action) {
            assign(binding, to: recording)
        } else {
            handler(action)
        }
    }
}
