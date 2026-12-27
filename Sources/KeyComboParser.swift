import Carbon.HIToolbox
import CoreGraphics
import Foundation

struct KeyCombo: Equatable {
    let keyCode: CGKeyCode
    let flags: CGEventFlags
    let isModifierOnly: Bool
    let normalizedDescription: String
}

enum KeyComboError: Error, LocalizedError, Equatable {
    case empty
    case multiplePrimaryKeys(first: String, second: String)
    case unknownToken(String)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Key combo string cannot be empty"
        case let .multiplePrimaryKeys(first, second):
            return "Key combo specifies multiple non-modifier keys ('\(first)' and '\(second)')"
        case let .unknownToken(token):
            return "Unrecognized key or modifier token '\(token)'"
        }
    }
}

enum KeyComboParser {
    private struct ModifierSpec {
        let flag: CGEventFlags
        let keyCode: CGKeyCode
        let canonicalName: String
    }

    private static let modifierTable: [String: ModifierSpec] = [
        "cmd": ModifierSpec(flag: .maskCommand, keyCode: CGKeyCode(kVK_Command), canonicalName: "cmd"),
        "command": ModifierSpec(flag: .maskCommand, keyCode: CGKeyCode(kVK_Command), canonicalName: "cmd"),
        "super": ModifierSpec(flag: .maskCommand, keyCode: CGKeyCode(kVK_Command), canonicalName: "cmd"),
        "meta": ModifierSpec(flag: .maskCommand, keyCode: CGKeyCode(kVK_Command), canonicalName: "cmd"),
        "⌘": ModifierSpec(flag: .maskCommand, keyCode: CGKeyCode(kVK_Command), canonicalName: "cmd"),
        "rcmd": ModifierSpec(flag: .maskCommand, keyCode: CGKeyCode(kVK_RightCommand), canonicalName: "rcmd"),
        "rightcmd": ModifierSpec(flag: .maskCommand, keyCode: CGKeyCode(kVK_RightCommand), canonicalName: "rcmd"),
        "rightcommand": ModifierSpec(flag: .maskCommand, keyCode: CGKeyCode(kVK_RightCommand), canonicalName: "rcmd"),

        "shift": ModifierSpec(flag: .maskShift, keyCode: CGKeyCode(kVK_Shift), canonicalName: "shift"),
        "⇧": ModifierSpec(flag: .maskShift, keyCode: CGKeyCode(kVK_Shift), canonicalName: "shift"),
        "rshift": ModifierSpec(flag: .maskShift, keyCode: CGKeyCode(kVK_RightShift), canonicalName: "rshift"),
        "rightshift": ModifierSpec(flag: .maskShift, keyCode: CGKeyCode(kVK_RightShift), canonicalName: "rshift"),

        "ctrl": ModifierSpec(flag: .maskControl, keyCode: CGKeyCode(kVK_Control), canonicalName: "ctrl"),
        "control": ModifierSpec(flag: .maskControl, keyCode: CGKeyCode(kVK_Control), canonicalName: "ctrl"),
        "ctl": ModifierSpec(flag: .maskControl, keyCode: CGKeyCode(kVK_Control), canonicalName: "ctrl"),
        "⌃": ModifierSpec(flag: .maskControl, keyCode: CGKeyCode(kVK_Control), canonicalName: "ctrl"),
        "rctrl": ModifierSpec(flag: .maskControl, keyCode: CGKeyCode(kVK_RightControl), canonicalName: "rctrl"),
        "rightctrl": ModifierSpec(flag: .maskControl, keyCode: CGKeyCode(kVK_RightControl), canonicalName: "rctrl"),
        "rightcontrol": ModifierSpec(flag: .maskControl, keyCode: CGKeyCode(kVK_RightControl), canonicalName: "rctrl"),

        "opt": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_Option), canonicalName: "opt"),
        "option": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_Option), canonicalName: "opt"),
        "alt": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_Option), canonicalName: "opt"),
        "⌥": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_Option), canonicalName: "opt"),
        "ropt": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_RightOption), canonicalName: "ropt"),
        "ralt": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_RightOption), canonicalName: "ropt"),
        "rightopt": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_RightOption), canonicalName: "ropt"),
        "rightoption": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_RightOption), canonicalName: "ropt"),
        "rightalt": ModifierSpec(flag: .maskAlternate, keyCode: CGKeyCode(kVK_RightOption), canonicalName: "ropt"),

        "fn": ModifierSpec(flag: .maskSecondaryFn, keyCode: CGKeyCode(kVK_Function), canonicalName: "fn"),
        "function": ModifierSpec(flag: .maskSecondaryFn, keyCode: CGKeyCode(kVK_Function), canonicalName: "fn"),
        "globe": ModifierSpec(flag: .maskSecondaryFn, keyCode: CGKeyCode(kVK_Function), canonicalName: "fn"),

        "caps": ModifierSpec(flag: .maskAlphaShift, keyCode: CGKeyCode(kVK_CapsLock), canonicalName: "capslock"),
        "capslock": ModifierSpec(flag: .maskAlphaShift, keyCode: CGKeyCode(kVK_CapsLock), canonicalName: "capslock")
    ]

    private static let keyTable: [String: CGKeyCode] = [
        // Letters (US ANSI)
        "a": CGKeyCode(kVK_ANSI_A),
        "b": CGKeyCode(kVK_ANSI_B),
        "c": CGKeyCode(kVK_ANSI_C),
        "d": CGKeyCode(kVK_ANSI_D),
        "e": CGKeyCode(kVK_ANSI_E),
        "f": CGKeyCode(kVK_ANSI_F),
        "g": CGKeyCode(kVK_ANSI_G),
        "h": CGKeyCode(kVK_ANSI_H),
        "i": CGKeyCode(kVK_ANSI_I),
        "j": CGKeyCode(kVK_ANSI_J),
        "k": CGKeyCode(kVK_ANSI_K),
        "l": CGKeyCode(kVK_ANSI_L),
        "m": CGKeyCode(kVK_ANSI_M),
        "n": CGKeyCode(kVK_ANSI_N),
        "o": CGKeyCode(kVK_ANSI_O),
        "p": CGKeyCode(kVK_ANSI_P),
        "q": CGKeyCode(kVK_ANSI_Q),
        "r": CGKeyCode(kVK_ANSI_R),
        "s": CGKeyCode(kVK_ANSI_S),
        "t": CGKeyCode(kVK_ANSI_T),
        "u": CGKeyCode(kVK_ANSI_U),
        "v": CGKeyCode(kVK_ANSI_V),
        "w": CGKeyCode(kVK_ANSI_W),
        "x": CGKeyCode(kVK_ANSI_X),
        "y": CGKeyCode(kVK_ANSI_Y),
        "z": CGKeyCode(kVK_ANSI_Z),

        // Digits
        "0": CGKeyCode(kVK_ANSI_0),
        "1": CGKeyCode(kVK_ANSI_1),
        "2": CGKeyCode(kVK_ANSI_2),
        "3": CGKeyCode(kVK_ANSI_3),
        "4": CGKeyCode(kVK_ANSI_4),
        "5": CGKeyCode(kVK_ANSI_5),
        "6": CGKeyCode(kVK_ANSI_6),
        "7": CGKeyCode(kVK_ANSI_7),
        "8": CGKeyCode(kVK_ANSI_8),
        "9": CGKeyCode(kVK_ANSI_9),

        // Punctuation & symbols
        "-": CGKeyCode(kVK_ANSI_Minus),
        "minus": CGKeyCode(kVK_ANSI_Minus),
        "hyphen": CGKeyCode(kVK_ANSI_Minus),
        "=": CGKeyCode(kVK_ANSI_Equal),
        "equal": CGKeyCode(kVK_ANSI_Equal),
        "equals": CGKeyCode(kVK_ANSI_Equal),
        "plus": CGKeyCode(kVK_ANSI_Equal),
        "[": CGKeyCode(kVK_ANSI_LeftBracket),
        "leftbracket": CGKeyCode(kVK_ANSI_LeftBracket),
        "lbracket": CGKeyCode(kVK_ANSI_LeftBracket),
        "]": CGKeyCode(kVK_ANSI_RightBracket),
        "rightbracket": CGKeyCode(kVK_ANSI_RightBracket),
        "rbracket": CGKeyCode(kVK_ANSI_RightBracket),
        "\\": CGKeyCode(kVK_ANSI_Backslash),
        "backslash": CGKeyCode(kVK_ANSI_Backslash),
        ";": CGKeyCode(kVK_ANSI_Semicolon),
        "semicolon": CGKeyCode(kVK_ANSI_Semicolon),
        "'": CGKeyCode(kVK_ANSI_Quote),
        "quote": CGKeyCode(kVK_ANSI_Quote),
        ",": CGKeyCode(kVK_ANSI_Comma),
        "comma": CGKeyCode(kVK_ANSI_Comma),
        ".": CGKeyCode(kVK_ANSI_Period),
        "period": CGKeyCode(kVK_ANSI_Period),
        "dot": CGKeyCode(kVK_ANSI_Period),
        "/": CGKeyCode(kVK_ANSI_Slash),
        "slash": CGKeyCode(kVK_ANSI_Slash),
        "`": CGKeyCode(kVK_ANSI_Grave),
        "grave": CGKeyCode(kVK_ANSI_Grave),
        "backtick": CGKeyCode(kVK_ANSI_Grave),

        // Whitespace / editing / navigation
        "space": CGKeyCode(kVK_Space),
        "spacebar": CGKeyCode(kVK_Space),
        "return": CGKeyCode(kVK_Return),
        "enter": CGKeyCode(kVK_Return),
        "kp_enter": CGKeyCode(kVK_ANSI_KeypadEnter),
        "tab": CGKeyCode(kVK_Tab),
        "delete": CGKeyCode(kVK_Delete),
        "backspace": CGKeyCode(kVK_Delete),
        "forwarddelete": CGKeyCode(kVK_ForwardDelete),
        "fwddelete": CGKeyCode(kVK_ForwardDelete),
        "del": CGKeyCode(kVK_ForwardDelete),
        "esc": CGKeyCode(kVK_Escape),
        "escape": CGKeyCode(kVK_Escape),
        "home": CGKeyCode(kVK_Home),
        "end": CGKeyCode(kVK_End),
        "pageup": CGKeyCode(kVK_PageUp),
        "pgup": CGKeyCode(kVK_PageUp),
        "pagedown": CGKeyCode(kVK_PageDown),
        "pgdn": CGKeyCode(kVK_PageDown),
        "left": CGKeyCode(kVK_LeftArrow),
        "leftarrow": CGKeyCode(kVK_LeftArrow),
        "right": CGKeyCode(kVK_RightArrow),
        "rightarrow": CGKeyCode(kVK_RightArrow),
        "down": CGKeyCode(kVK_DownArrow),
        "downarrow": CGKeyCode(kVK_DownArrow),
        "up": CGKeyCode(kVK_UpArrow),
        "uparrow": CGKeyCode(kVK_UpArrow),
        "help": CGKeyCode(kVK_Help),

        // Function keys F1-F20
        "f1": CGKeyCode(kVK_F1),
        "f2": CGKeyCode(kVK_F2),
        "f3": CGKeyCode(kVK_F3),
        "f4": CGKeyCode(kVK_F4),
        "f5": CGKeyCode(kVK_F5),
        "f6": CGKeyCode(kVK_F6),
        "f7": CGKeyCode(kVK_F7),
        "f8": CGKeyCode(kVK_F8),
        "f9": CGKeyCode(kVK_F9),
        "f10": CGKeyCode(kVK_F10),
        "f11": CGKeyCode(kVK_F11),
        "f12": CGKeyCode(kVK_F12),
        "f13": CGKeyCode(kVK_F13),
        "f14": CGKeyCode(kVK_F14),
        "f15": CGKeyCode(kVK_F15),
        "f16": CGKeyCode(kVK_F16),
        "f17": CGKeyCode(kVK_F17),
        "f18": CGKeyCode(kVK_F18),
        "f19": CGKeyCode(kVK_F19),
        "f20": CGKeyCode(kVK_F20)
    ]

    static func parse(_ raw: String) throws -> KeyCombo {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KeyComboError.empty
        }

        let rawTokens = trimmed
            .split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        if rawTokens.contains(where: { $0.isEmpty }) {
            throw KeyComboError.unknownToken("+")
        }

        var flags: CGEventFlags = []
        var modifierNames: [String] = []
        var lastModifier: ModifierSpec?
        var primaryKey: (name: String, code: CGKeyCode)?

        for token in rawTokens {
            if let mod = modifierTable[token] {
                if !flags.contains(mod.flag) {
                    modifierNames.append(mod.canonicalName)
                }
                flags.insert(mod.flag)
                lastModifier = mod
            } else if let code = keyTable[token] {
                if let existing = primaryKey {
                    throw KeyComboError.multiplePrimaryKeys(first: existing.name, second: token)
                }
                primaryKey = (token, code)
            } else {
                throw KeyComboError.unknownToken(token)
            }
        }

        if let primary = primaryKey {
            let desc = (modifierNames + [primary.name]).joined(separator: "+")
            return KeyCombo(
                keyCode: primary.code,
                flags: flags,
                isModifierOnly: false,
                normalizedDescription: desc
            )
        } else if let mod = lastModifier {
            let desc = modifierNames.joined(separator: "+")
            return KeyCombo(
                keyCode: mod.keyCode,
                flags: flags,
                isModifierOnly: true,
                normalizedDescription: desc
            )
        } else {
            throw KeyComboError.empty
        }
    }
}
