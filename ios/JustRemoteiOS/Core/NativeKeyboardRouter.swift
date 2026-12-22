import Foundation

// MARK: - Single-Source-of-Truth ANSI Key Map

/// Unified ANSI physical keycode, shifted symbol, and display glyph table shared by
/// `NativeKeyboardRouter`, `HardwareKeyMapper`, `MacBookANSIKeyboard`, `MacKeyboardAccessoryBar`,
/// and Edge Capsule shortcut badges.
public enum ANSIKeyMap {
    public struct KeyEntry: Equatable, Sendable {
        public let key: String
        public let code: String
        public let shiftSymbol: String?

        public init(key: String, code: String, shiftSymbol: String? = nil) {
            self.key = key
            self.code = code
            self.shiftSymbol = shiftSymbol
        }
    }

    public static let digitEntries: [Character: KeyEntry] = [
        "1": KeyEntry(key: "1", code: "Digit1", shiftSymbol: "!"),
        "2": KeyEntry(key: "2", code: "Digit2", shiftSymbol: "@"),
        "3": KeyEntry(key: "3", code: "Digit3", shiftSymbol: "#"),
        "4": KeyEntry(key: "4", code: "Digit4", shiftSymbol: "$"),
        "5": KeyEntry(key: "5", code: "Digit5", shiftSymbol: "%"),
        "6": KeyEntry(key: "6", code: "Digit6", shiftSymbol: "^"),
        "7": KeyEntry(key: "7", code: "Digit7", shiftSymbol: "&"),
        "8": KeyEntry(key: "8", code: "Digit8", shiftSymbol: "*"),
        "9": KeyEntry(key: "9", code: "Digit9", shiftSymbol: "("),
        "0": KeyEntry(key: "0", code: "Digit0", shiftSymbol: ")"),
    ]

    public static let punctuationEntries: [Character: KeyEntry] = [
        "`": KeyEntry(key: "`", code: "Backquote", shiftSymbol: "~"),
        "-": KeyEntry(key: "-", code: "Minus", shiftSymbol: "_"),
        "=": KeyEntry(key: "=", code: "Equal", shiftSymbol: "+"),
        "[": KeyEntry(key: "[", code: "BracketLeft", shiftSymbol: "{"),
        "]": KeyEntry(key: "]", code: "BracketRight", shiftSymbol: "}"),
        "\\": KeyEntry(key: "\\", code: "Backslash", shiftSymbol: "|"),
        ";": KeyEntry(key: ";", code: "Semicolon", shiftSymbol: ":"),
        "'": KeyEntry(key: "'", code: "Quote", shiftSymbol: "\""),
        ",": KeyEntry(key: ",", code: "Comma", shiftSymbol: "<"),
        ".": KeyEntry(key: ".", code: "Period", shiftSymbol: ">"),
        "/": KeyEntry(key: "/", code: "Slash", shiftSymbol: "?"),
    ]

    private static let shiftedSymbolLookup: [Character: KeyEntry] = {
        var table: [Character: KeyEntry] = [:]
        for entry in digitEntries.values {
            if let sym = entry.shiftSymbol?.first { table[sym] = entry }
        }
        for entry in punctuationEntries.values {
            if let sym = entry.shiftSymbol?.first { table[sym] = entry }
        }
        return table
    }()

    private static let codeToKeyTable: [String: String] = {
        var table: [String: String] = [
            "Space": " ",
            "Tab": "Tab",
            "Escape": "Escape",
            "Enter": "Enter",
            "Backspace": "Backspace",
            "Delete": "Delete",
            "CapsLock": "CapsLock",
            "ArrowLeft": "ArrowLeft",
            "ArrowRight": "ArrowRight",
            "ArrowUp": "ArrowUp",
            "ArrowDown": "ArrowDown",
            "Home": "Home",
            "End": "End",
            "PageUp": "PageUp",
            "PageDown": "PageDown",
            "Fn": "Fn",
            "Function": "Fn",
            "ControlLeft": "Control",
            "ControlRight": "Control",
            "AltLeft": "Alt",
            "AltRight": "Alt",
            "MetaLeft": "Meta",
            "MetaRight": "Meta",
            "ShiftLeft": "Shift",
            "ShiftRight": "Shift",
        ]
        for i in 1...12 {
            table["F\(i)"] = "F\(i)"
        }
        for entry in punctuationEntries.values {
            table[entry.code] = entry.key
        }
        return table
    }()

    /// Maps any printable ASCII character — including uppercase letters and Shift symbols
    /// (`!@#$%^&*()_+~{}|:"<>?`) — to its physical ANSI `(key, code, requiresShift)`.
    public static func mapASCII(_ ch: Character) -> (key: String, code: String, requiresShift: Bool)? {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, scalar.isASCII else {
            return nil
        }
        let v = scalar.value
        if v >= 97 && v <= 122 {
            let upper = String(ch).uppercased()
            return (String(ch), "Key\(upper)", false)
        }
        if v >= 65 && v <= 90 {
            let lower = String(ch).lowercased()
            return (lower, "Key\(ch)", true)
        }
        if v >= 48 && v <= 57 {
            return (String(ch), "Digit\(ch)", false)
        }
        if ch == " " {
            return (" ", "Space", false)
        }
        if let entry = punctuationEntries[ch] {
            return (entry.key, entry.code, false)
        }
        if let shifted = shiftedSymbolLookup[ch] {
            return (shifted.key, shifted.code, true)
        }
        return nil
    }

    /// Physical key descriptor for a lowercase letter (`a`–`z`), digit (`0`–`9`), or ANSI punctuation character.
    public static func entry(forBaseCharacter ch: Character) -> KeyEntry? {
        if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 {
            let v = scalar.value
            if v >= 97 && v <= 122 {
                let upper = String(ch).uppercased()
                return KeyEntry(key: String(ch), code: "Key\(upper)", shiftSymbol: upper)
            }
            if v >= 48 && v <= 57 {
                return digitEntries[ch]
            }
        }
        return punctuationEntries[ch]
    }

    /// Resolves the protocol `key` string for a standard Web/ANSI `code` (e.g. `"KeyC"` -> `"c"`, `"Space"` -> `" "`).
    public static func keyForCode(_ code: String) -> String? {
        if code.hasPrefix("Key"), code.count == 4, let ch = code.last, ch.isASCII && ch.isLetter {
            return String(ch).lowercased()
        }
        if code.hasPrefix("Digit"), code.count == 6, let ch = code.last, ch.isASCII && ch.isNumber {
            return String(ch)
        }
        return codeToKeyTable[code]
    }

    /// Compact keycap badge glyph for Edge Capsule shortcuts.
    public static func displayGlyph(key: String, code: String, isChinese: Bool) -> String {
        switch code {
        case "Fn", "Function": return "Fn"
        case "ControlLeft": return isChinese ? "左⌃" : "L⌃"
        case "AltLeft": return isChinese ? "左⌥" : "L⌥"
        case "MetaLeft": return isChinese ? "左⌘" : "L⌘"
        case "ShiftLeft": return isChinese ? "左⇧" : "L⇧"
        case "ControlRight": return isChinese ? "右⌃" : "R⌃"
        case "AltRight": return isChinese ? "右⌥" : "R⌥"
        case "MetaRight": return isChinese ? "右⌘" : "R⌘"
        case "ShiftRight": return isChinese ? "右⇧" : "R⇧"
        default:
            switch key {
            case " ": return "␣"
            case "Tab": return "⇥"
            case "Escape": return "Esc"
            case "Enter": return "↵"
            case "Backspace": return "⌫"
            case "Delete": return "⌦"
            case "ArrowLeft": return "←"
            case "ArrowRight": return "→"
            case "ArrowUp": return "↑"
            case "ArrowDown": return "↓"
            default: return key.uppercased()
            }
        }
    }
}

// MARK: - Pure Native iOS Keyboard / IME / Dictation -> Mac Wire Router

public enum RoutedKeyboardEvent: Equatable, Sendable {
    case keyCombo(key: String, code: String, modifiers: [String])
    case text(String)
}

/// Pure, unit-testable router translating committed strings from the native iOS keyboard
/// (Apple Pinyin, English, WeChat/Sogou third-party IMEs, and iOS Voice Dictation) plus
/// sticky Mac accessory modifiers (`cmd`, `opt`, `ctrl`) into protocol events.
public enum NativeKeyboardRouter {
    /// Routes a committed (non-marked) string from `UITextView` into Mac key combos or UTF-8 text injection.
    public static func route(
        committed: String,
        stickyModifiers: [String]
    ) -> (events: [RoutedKeyboardEvent], shouldClearStickyModifiers: Bool) {
        guard !committed.isEmpty else { return ([], false) }

        if committed == "\n" || committed == "\r" {
            return ([.keyCombo(key: "Enter", code: "Enter", modifiers: stickyModifiers)], !stickyModifiers.isEmpty)
        }

        if committed == "\t" {
            return ([.keyCombo(key: "Tab", code: "Tab", modifiers: stickyModifiers)], !stickyModifiers.isEmpty)
        }

        // When sticky Mac modifiers (⌘ / ⌥ / ⌃) are armed and the user types a single mappable ASCII key,
        // emit an atomic `keyCombo` (e.g., ⌘C, ⌘V, ⌘Space, ⌃C) and auto-clear sticky modifiers.
        if !stickyModifiers.isEmpty,
           committed.count == 1,
           let ch = committed.first,
           let mapped = mapASCIICharacter(ch) {
            var mods = stickyModifiers
            if mapped.requiresShift && !mods.contains("shift") {
                mods.append("shift")
            }
            return ([.keyCombo(key: mapped.key, code: mapped.code, modifiers: mods)], true)
        }

        // Trailing newline in a multi-character paste/dictation commit: inject text then Return.
        if committed.hasSuffix("\n") {
            let body = String(committed.dropLast())
            var events: [RoutedKeyboardEvent] = []
            if !body.isEmpty {
                events.append(.text(body))
            }
            events.append(.keyCombo(key: "Enter", code: "Enter", modifiers: []))
            return (events, false)
        }

        return ([.text(committed)], false)
    }

    public static func mapASCIICharacter(_ ch: Character) -> (key: String, code: String, requiresShift: Bool)? {
        ANSIKeyMap.mapASCII(ch)
    }
}
