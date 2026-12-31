import Carbon.HIToolbox
import Foundation

/// A shortcut as config.toml spells it, such as "ctrl+opt+cmd+p". Keys are named by their place on a US keyboard,
/// which is what a shortcut is bound to; one without a name there is "key" and its code, such as "key10".
extension HotkeyBinding {
    private static let modifierNames: [(flag: Int, names: [String])] = [
        (controlKey, ["ctrl", "control"]), (optionKey, ["opt", "option", "alt"]),
        (shiftKey, ["shift"]), (cmdKey, ["cmd", "command"]),
    ]

    private static let keyNames: [Int: String] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f",
        kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
        kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r",
        kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
        kVK_ANSI_Y: "y", kVK_ANSI_Z: "z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",",
        kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`",
        kVK_Return: "return", kVK_Escape: "escape", kVK_Delete: "delete", kVK_ForwardDelete: "forward_delete",
        kVK_Tab: "tab", kVK_Space: "space", kVK_Home: "home", kVK_End: "end", kVK_PageUp: "page_up",
        kVK_PageDown: "page_down", kVK_LeftArrow: "left", kVK_RightArrow: "right", kVK_UpArrow: "up",
        kVK_DownArrow: "down", kVK_ANSI_KeypadEnter: "enter",
        kVK_F1: "f1", kVK_F2: "f2", kVK_F3: "f3", kVK_F4: "f4", kVK_F5: "f5", kVK_F6: "f6", kVK_F7: "f7",
        kVK_F8: "f8", kVK_F9: "f9", kVK_F10: "f10", kVK_F11: "f11", kVK_F12: "f12", kVK_F13: "f13", kVK_F14: "f14",
        kVK_F15: "f15", kVK_F16: "f16", kVK_F17: "f17", kVK_F18: "f18", kVK_F19: "f19", kVK_F20: "f20",
    ]

    var configText: String {
        let modifiers = Self.modifierNames.filter { carbonModifiers & UInt32($0.flag) != 0 }.map { $0.names[0] }
        return (modifiers + [Self.keyNames[Int(keyCode)] ?? "key\(keyCode)"]).joined(separator: "+")
    }

    init?(configText: String) {
        var parts = configText.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.popLast() else { return nil }

        var modifiers = 0
        for part in parts {
            guard let modifier = Self.modifierNames.first(where: { $0.names.contains(part) }) else { return nil }
            modifiers |= modifier.flag
        }
        // As when recording: without one of these the shortcut would take a key away from typing.
        guard modifiers & (controlKey | optionKey | cmdKey) != 0 else { return nil }

        if let code = Self.keyNames.first(where: { $0.value == key })?.key {
            self.init(code, UInt32(modifiers), Self.specialKeyLabels[code] ?? key.uppercased())
        } else if key.hasPrefix("key"), let code = UInt8(key.dropFirst(3)), code < 0x80 {
            self.init(Int(code), UInt32(modifiers), "Key \(code)")
        } else {
            return nil
        }
    }
}

/// The shortcuts in config.toml, under `[hotkeys]`.
@MainActor
enum HotkeyConfig {
    private static let noHotkey = "none"

    static func path(_ action: HotkeyAction) -> [String] { ["hotkeys", ConfigSetting.snakeCase(action.rawValue)] }

    static func setting(for action: HotkeyAction) -> ConfigSetting {
        ConfigSetting(
            path: path(action),
            decode: { value in
                guard case .string(let text) = value else {
                    throw ConfigValueError(message: "must be a shortcut in quotes, such as \"ctrl+opt+cmd+p\", or \"none\"")
                }
                if text.isEmpty || text == noHotkey { return .string(noHotkey) }
                guard let binding = HotkeyBinding(configText: text) else {
                    throw ConfigValueError(message: "must be \"none\" or a key with ctrl, opt or cmd, such as \"ctrl+opt+cmd+p\"")
                }
                return .string(binding.configText)
            },
            load: { .string(HotkeyManager.savedBinding(for: action, in: $0)?.configText ?? noHotkey) },
            store: { value, defaults in
                guard case .string(let text) = value else {
                    return HotkeyManager.saveBinding(action.defaultBinding, for: action, in: defaults)
                }
                HotkeyManager.saveBinding(HotkeyBinding(configText: text), for: action, in: defaults)
            })
    }

    /// Two actions with the same shortcut in the file are a mistake. A default that the file gives to another action is
    /// not: a new version can bring one that was already taken. `HotkeyManager` then gives that action no shortcut.
    static func crossCheck(_ values: ConfigSync.Values) -> ConfigSync.Findings {
        var findings = ConfigSync.Findings()
        var owners: [String: HotkeyAction] = [:]
        for action in HotkeyAction.allCases {
            guard case .string(let text)? = values[path(action)], text != noHotkey else { continue }
            if let owner = owners[text] {
                findings.problems.append("\(name(owner)) and \(name(action)) are both \"\(text)\"")
            } else {
                owners[text] = action
            }
        }
        for action in HotkeyAction.allCases where values[path(action)] == nil {
            let text = action.defaultBinding.configText
            guard let owner = owners[text] else { continue }
            findings.warnings.append("\(name(action)) has no shortcut, because \(name(owner)) uses its default \"\(text)\"")
        }
        return findings
    }

    private static func name(_ action: HotkeyAction) -> String { path(action).joined(separator: ".") }
}
