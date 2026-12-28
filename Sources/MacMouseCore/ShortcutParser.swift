import Foundation

public struct ShortcutModifiers: OptionSet, Codable, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let control = ShortcutModifiers(rawValue: 1 << 0)
    public static let option = ShortcutModifiers(rawValue: 1 << 1)
    public static let shift = ShortcutModifiers(rawValue: 1 << 2)
    public static let command = ShortcutModifiers(rawValue: 1 << 3)
}

public struct KeyStroke: Equatable, Sendable {
    public let keyCode: UInt16
    public let modifiers: ShortcutModifiers
    public let display: String

    public init(keyCode: UInt16, modifiers: ShortcutModifiers, display: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
    }
}

public enum ShortcutParser {
    // Standard macOS virtual key codes (HIToolbox/Events.h) without requiring Carbon import in core.
    private static let keyNameToCode: [String: UInt16] = [
        "A": 0x00, "S": 0x01, "D": 0x02, "F": 0x03, "H": 0x04, "G": 0x05, "Z": 0x06, "X": 0x07,
        "C": 0x08, "V": 0x09, "B": 0x0B, "Q": 0x0C, "W": 0x0D, "E": 0x0E, "R": 0x0F, "Y": 0x10,
        "T": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18,
        "+": 0x18, "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E, "O": 0x1F,
        "U": 0x20, "[": 0x21, "I": 0x22, "P": 0x23, "L": 0x25, "J": 0x26, "'": 0x27, "K": 0x28,
        ";": 0x29, "\\": 0x2A, ",": 0x2B, "/": 0x2C, "N": 0x2D, "M": 0x2E, ".": 0x2F, "`": 0x32,
        "RETURN": 0x24, "ENTER": 0x24, "↩": 0x24,
        "TAB": 0x30, "⇥": 0x30,
        "SPACE": 0x31, "空格": 0x31,
        "DELETE": 0x33, "BACKSPACE": 0x33, "⌫": 0x33,
        "ESC": 0x35, "ESCAPE": 0x35, "⎋": 0x35,
        "←": 0x7B, "LEFT": 0x7B,
        "→": 0x7C, "RIGHT": 0x7C,
        "↓": 0x7D, "DOWN": 0x7D,
        "↑": 0x7E, "UP": 0x7E,
        "F1": 0x7A, "F2": 0x78, "F3": 0x63, "F4": 0x76, "F5": 0x60, "F6": 0x61,
        "F7": 0x62, "F8": 0x64, "F9": 0x65, "F10": 0x6D, "F11": 0x67, "F12": 0x6F
    ]

    private static let codeToDisplay: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G", 0x06: "Z", 0x07: "X",
        0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y",
        0x11: "T", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5", 0x18: "=",
        0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]", 0x1F: "O", 0x20: "U",
        0x21: "[", 0x22: "I", 0x23: "P", 0x24: "↩", 0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K",
        0x29: ";", 0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".", 0x30: "⇥",
        0x31: "空格", 0x32: "`", 0x33: "⌫", 0x35: "⎋",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12"
    ]

    public static func format(keyCode: UInt16, modifiers: ShortcutModifiers) -> String? {
        guard let keyLabel = codeToDisplay[keyCode] else { return nil }
        var prefix = ""
        if modifiers.contains(.control) { prefix += "⌃" }
        if modifiers.contains(.option) { prefix += "⌥" }
        if modifiers.contains(.shift) { prefix += "⇧" }
        if modifiers.contains(.command) { prefix += "⌘" }
        return prefix + keyLabel
    }

    public static func parse(_ raw: String) -> KeyStroke? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("kbd-") {
            text = String(text.dropFirst(4))
        }
        guard !text.isEmpty else { return nil }

        var modifiers: ShortcutModifiers = []
        var remainder = ""
        for ch in text {
            switch ch {
            case "⌃": modifiers.insert(.control)
            case "⌥": modifiers.insert(.option)
            case "⇧": modifiers.insert(.shift)
            case "⌘": modifiers.insert(.command)
            case " ", "+": continue
            default: remainder.append(ch)
            }
        }
        let lookup = remainder.uppercased()
        guard let code = keyNameToCode[lookup] else { return nil }
        let formatted = format(keyCode: code, modifiers: modifiers) ?? text
        return KeyStroke(keyCode: code, modifiers: modifiers, display: formatted)
    }
}
