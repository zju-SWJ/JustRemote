import Foundation

// MARK: - Pure Native iOS Keyboard / IME / Dictation -> Mac Wire Router

public enum RoutedKeyboardEvent: Equatable, Sendable {
    case keyCombo(key: String, code: String, modifiers: [String])
    case text(String)
}

public struct TextDiff: Equatable, Sendable {
    public let deleteCount: Int
    public let insertText: String

    public var isEmpty: Bool {
        deleteCount == 0 && insertText.isEmpty
    }

    public init(deleteCount: Int, insertText: String) {
        self.deleteCount = deleteCount
        self.insertText = insertText
    }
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

    /// Computes the exact common-prefix diff between the previous committed shadow buffer
    /// and the current `UITextView` buffer, handling streaming third-party Voice ASR revisions
    /// (WeChat Input, Sogou, iFlytek), partial rewrites, backspaces, and CJK/emoji grapheme clusters.
    public static func diff(previous: String, current: String) -> TextDiff {
        if previous == current {
            return TextDiff(deleteCount: 0, insertText: "")
        }
        var pIdx = previous.startIndex
        var cIdx = current.startIndex
        var commonCount = 0
        while pIdx < previous.endIndex && cIdx < current.endIndex && previous[pIdx] == current[cIdx] {
            pIdx = previous.index(after: pIdx)
            cIdx = current.index(after: cIdx)
            commonCount += 1
        }
        let deleteCount = previous.count - commonCount
        let insertText = String(current[cIdx...])
        return TextDiff(deleteCount: deleteCount, insertText: insertText)
    }

    /// Computes only the newly appended finalized suffix during iOS Voice Dictation sessions,
    /// avoiding duplicate injection when iOS updates the text buffer incrementally.
    public static func dictationDelta(previous: String, current: String) -> String? {
        guard !current.isEmpty else { return nil }
        if previous.isEmpty {
            return current
        }
        if current.hasPrefix(previous) {
            let delta = String(current.dropFirst(previous.count))
            return delta.isEmpty ? nil : delta
        }
        return nil
    }

    public static func mapASCIICharacter(_ ch: Character) -> (key: String, code: String, requiresShift: Bool)? {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, scalar.isASCII else {
            return nil
        }
        let v = scalar.value
        // Lowercase a-z
        if v >= 97 && v <= 122 {
            let upper = String(ch).uppercased()
            return (String(ch), "Key\(upper)", false)
        }
        // Uppercase A-Z
        if v >= 65 && v <= 90 {
            let lower = String(ch).lowercased()
            return (lower, "Key\(ch)", true)
        }
        // Digits 0-9
        if v >= 48 && v <= 57 {
            return (String(ch), "Digit\(ch)", false)
        }
        switch ch {
        case " ": return (" ", "Space", false)
        case "-": return ("-", "Minus", false)
        case "=": return ("=", "Equal", false)
        case "[": return ("[", "BracketLeft", false)
        case "]": return ("]", "BracketRight", false)
        case "\\": return ("\\", "Backslash", false)
        case ";": return (";", "Semicolon", false)
        case "'": return ("'", "Quote", false)
        case ",": return (",", "Comma", false)
        case ".": return (".", "Period", false)
        case "/": return ("/", "Slash", false)
        case "`": return ("`", "Backquote", false)
        default:
            return nil
        }
    }
}
