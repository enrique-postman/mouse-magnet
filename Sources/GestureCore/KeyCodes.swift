/// macOS virtual key codes (the `kVK_*` values from Carbon's Events.h), by name.
/// Kept here, free of any framework import, so config validation can check names.
public enum KeyCodes {
    public static let table: [String: UInt16] = {
        var t: [String: UInt16] = [
            // Letters (ANSI positions)
            "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06,
            "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E,
            "r": 0x0F, "y": 0x10, "t": 0x11, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23,
            "l": 0x25, "j": 0x26, "k": 0x28, "n": 0x2D, "m": 0x2E,
            // Digits
            "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17,
            "9": 0x19, "7": 0x1A, "8": 0x1C, "0": 0x1D,
            // Punctuation
            "equal": 0x18, "minus": 0x1B, "rightbracket": 0x1E, "leftbracket": 0x21,
            "quote": 0x27, "semicolon": 0x29, "backslash": 0x2A, "comma": 0x2B,
            "slash": 0x2C, "period": 0x2F, "grave": 0x32,
            // Editing and navigation
            "return": 0x24, "tab": 0x30, "space": 0x31, "delete": 0x33, "escape": 0x35,
            "forwarddelete": 0x75, "home": 0x73, "end": 0x77, "pageup": 0x74, "pagedown": 0x79,
            "help": 0x72,
            "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
            // Function keys
            "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61,
            "f7": 0x62, "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
            "f13": 0x69, "f14": 0x6B, "f15": 0x71, "f16": 0x6A, "f17": 0x40, "f18": 0x4F,
            "f19": 0x50, "f20": 0x5A,
            // Keypad
            "keypad0": 0x52, "keypad1": 0x53, "keypad2": 0x54, "keypad3": 0x55, "keypad4": 0x56,
            "keypad5": 0x57, "keypad6": 0x58, "keypad7": 0x59, "keypad8": 0x5B, "keypad9": 0x5C,
            "keypaddecimal": 0x41, "keypadmultiply": 0x43, "keypadplus": 0x45, "keypadclear": 0x47,
            "keypaddivide": 0x4B, "keypadenter": 0x4C, "keypadminus": 0x4E, "keypadequals": 0x51,
        ]
        let aliases: [String: String] = [
            "enter": "return", "esc": "escape", "backspace": "delete", "del": "forwarddelete",
            "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
            "-": "minus", "=": "equal", "[": "leftbracket", "]": "rightbracket", ";": "semicolon",
            "'": "quote", "\\": "backslash", ",": "comma", ".": "period", "/": "slash", "`": "grave",
        ]
        for (alias, target) in aliases { t[alias] = t[target] }
        return t
    }()

    /// Case-insensitive lookup; spaces, dashes and underscores in names are ignored
    /// ("page_up", "Page Up" and "pageup" are the same key).
    public static func code(for name: String) -> UInt16? {
        let lowered = name.lowercased()
        if let code = table[lowered] { return code }
        let squashed = lowered.filter { $0 != " " && $0 != "_" && ($0 != "-" || lowered.count == 1) }
        return table[squashed]
    }

    /// Every key once, by its main name, grouped and ordered for a menu.
    public static let menu: [(title: String, keys: [String])] = [
        ("Arrows", ["up", "down", "left", "right"]),
        ("Editing and navigation", ["space", "return", "tab", "escape", "delete", "forwarddelete",
                                    "home", "end", "pageup", "pagedown", "help"]),
        ("Letters", "abcdefghijklmnopqrstuvwxyz".map(String.init)),
        ("Digits", "0123456789".map(String.init)),
        ("Function keys", (1...20).map { "f\($0)" }),
        ("Punctuation", ["minus", "equal", "leftbracket", "rightbracket", "backslash", "semicolon",
                         "quote", "comma", "period", "slash", "grave"]),
        ("Keypad", (0...9).map { "keypad\($0)" }
            + ["keypaddecimal", "keypadplus", "keypadminus", "keypadmultiply", "keypaddivide",
               "keypadequals", "keypadenter", "keypadclear"]),
    ]

    /// Arrow keys: real keyboards send them with the numeric-pad and fn flags set.
    public static func isArrow(_ code: UInt16) -> Bool {
        (0x7B...0x7E).contains(code)
    }
}
