import AppKit
import Carbon.HIToolbox
import CoreGraphics
import CryptoKit
import Foundation
import IOKit.pwr_mgt
import os

public enum RemoteMouseButton: String, Sendable, Codable, Equatable {
    case left
    case right
    case middle
}

public struct KeyModifiers: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let control = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let shift = KeyModifiers(rawValue: 1 << 3)

    public var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.command) { flags.insert(.maskCommand) }
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.shift) { flags.insert(.maskShift) }
        return flags
    }

    public static func from(names: [String]) -> KeyModifiers {
        var result: KeyModifiers = []
        for name in names {
            switch name.lowercased() {
            case "cmd", "command", "meta", "super":
                result.insert(.command)
            case "ctrl", "control":
                result.insert(.control)
            case "opt", "option", "alt":
                result.insert(.option)
            case "shift":
                result.insert(.shift)
            default:
                break
            }
        }
        return result
    }
}

public enum RemoteScrollPhase: String, Sendable, Codable, Equatable {
    case none
    case mayBegin
    case began
    case changed
    case ended
    case cancelled

    /// Raw macOS `CGScrollPhase` integer value for `CGEventField.scrollWheelEventScrollPhase`.
    public var cgRawValue: Int64 {
        switch self {
        case .none: return 0
        case .began: return 1
        case .changed: return 2
        case .ended: return 4
        case .cancelled: return 8
        case .mayBegin: return 128
        }
    }
}

public enum RemoteMomentumScrollPhase: String, Sendable, Codable, Equatable {
    case none
    case begin
    case `continue`
    case end

    /// Raw macOS `CGMomentumScrollPhase` integer value for `CGEventField.scrollWheelEventMomentumPhase`.
    public var cgRawValue: Int64 {
        switch self {
        case .none: return 0
        case .begin: return 1
        case .continue: return 2
        case .end: return 3
        }
    }
}

public enum CursorShape: String, Sendable, Codable, Equatable {
    case arrow
    case ibeam
    case pointer
    case crosshair
    case resizeEW
    case resizeNS
    case grab
    case grabbing
}

/// Detects the current macOS system cursor shape (`NSCursor.currentSystem`) for 120Hz decoupled Apple cursor sync.
@MainActor
public enum SystemCursorDetector {
    private static let knownTIFFHashes: [(Int, CursorShape)] = {
        let pairs: [(NSCursor, CursorShape)] = [
            (.arrow, .arrow),
            (.iBeam, .ibeam),
            (.pointingHand, .pointer),
            (.crosshair, .crosshair),
            (.resizeLeftRight, .resizeEW),
            (.resizeUpDown, .resizeNS),
            (.openHand, .grab),
            (.closedHand, .grabbing)
        ]
        return pairs.compactMap { cursor, shape in
            cursor.image.tiffRepresentation.map { ($0.hashValue, shape) }
        }
    }()

    public static func currentShape() -> CursorShape {
        guard let current = NSCursor.currentSystem else { return .arrow }
        if current == .arrow { return .arrow }
        if current == .iBeam { return .ibeam }
        if current == .pointingHand { return .pointer }
        if current == .crosshair { return .crosshair }
        if current == .resizeLeftRight { return .resizeEW }
        if current == .resizeUpDown { return .resizeNS }
        if current == .openHand { return .grab }
        if current == .closedHand { return .grabbing }
        if let tiff = current.image.tiffRepresentation {
            let hash = tiff.hashValue
            if let match = knownTIFFHashes.first(where: { $0.0 == hash }) {
                return match.1
            }
        }
        return .arrow
    }
}

public enum RecordedInputAction: Sendable, Equatable {
    case mouseMove(x: Double, y: Double, dragging: Bool)
    case mouseDown(button: RemoteMouseButton, x: Double, y: Double, clickState: Int)
    case mouseUp(button: RemoteMouseButton, x: Double, y: Double, clickState: Int)
    case click(button: RemoteMouseButton, x: Double, y: Double, count: Int, clickState: Int)
    case scroll(dx: Double, dy: Double, x: Double, y: Double, phase: RemoteScrollPhase, momentumPhase: RemoteMomentumScrollPhase)
    case keyDown(keyCode: UInt16, modifiers: KeyModifiers)
    case keyUp(keyCode: UInt16, modifiers: KeyModifiers)
    case keyCombo(keyCode: UInt16, modifiers: KeyModifiers)
    case promptInject(text: String, submit: Bool)
    case promptDiff(deleteCount: Int, text: String, submit: Bool)
    /// Records ONLY length & submit flag — raw password text is NEVER stored or logged!
    case typePassword(length: Int, submit: Bool)
}

/// Prevents macOS display & system idle sleep while remote clients are connected.
public final class SleepPreventer: @unchecked Sendable {
    private struct State {
        var assertionID: IOPMAssertionID = 0
        var active: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let reason: String

    public init(reason: String = "JustRemote active remote control session") {
        self.reason = reason
    }

    deinit {
        deactivate()
    }

    public var isActive: Bool {
        lock.withLock { $0.active }
    }

    @discardableResult
    public func activate() -> Bool {
        lock.withLock { state in
            if state.active { return true }
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &id
            )
            if status == kIOReturnSuccess {
                state.assertionID = id
                state.active = true
                return true
            }
            return false
        }
    }

    public func deactivate() {
        let idToRelease: IOPMAssertionID? = lock.withLock { state in
            guard state.active else { return nil }
            let id = state.assertionID
            state.assertionID = 0
            state.active = false
            return id
        }
        if let id = idToRelease {
            IOPMAssertionRelease(id)
        }
    }

    /// Declares local user activity to wake a dimmed or sleeping macOS display.
    @discardableResult
    public static func wakeDisplay() -> Bool {
        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionDeclareUserActivity(
            "JustRemote wake display" as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
        return status == kIOReturnSuccess
    }
}

/// Maps JS key codes / key names to macOS virtual key codes (HIToolbox).
public enum KeyCodeMapper {
    public static func virtualKeyCode(for code: String) -> UInt16? {
        if let exact = exactMap[code] {
            return exact
        }
        return lowercasedMap[code.lowercased()]
    }

    private static let exactMap: [String: UInt16] = [
        // Letters
        "KeyA": UInt16(kVK_ANSI_A), "KeyB": UInt16(kVK_ANSI_B), "KeyC": UInt16(kVK_ANSI_C),
        "KeyD": UInt16(kVK_ANSI_D), "KeyE": UInt16(kVK_ANSI_E), "KeyF": UInt16(kVK_ANSI_F),
        "KeyG": UInt16(kVK_ANSI_G), "KeyH": UInt16(kVK_ANSI_H), "KeyI": UInt16(kVK_ANSI_I),
        "KeyJ": UInt16(kVK_ANSI_J), "KeyK": UInt16(kVK_ANSI_K), "KeyL": UInt16(kVK_ANSI_L),
        "KeyM": UInt16(kVK_ANSI_M), "KeyN": UInt16(kVK_ANSI_N), "KeyO": UInt16(kVK_ANSI_O),
        "KeyP": UInt16(kVK_ANSI_P), "KeyQ": UInt16(kVK_ANSI_Q), "KeyR": UInt16(kVK_ANSI_R),
        "KeyS": UInt16(kVK_ANSI_S), "KeyT": UInt16(kVK_ANSI_T), "KeyU": UInt16(kVK_ANSI_U),
        "KeyV": UInt16(kVK_ANSI_V), "KeyW": UInt16(kVK_ANSI_W), "KeyX": UInt16(kVK_ANSI_X),
        "KeyY": UInt16(kVK_ANSI_Y), "KeyZ": UInt16(kVK_ANSI_Z),
        // Digits
        "Digit0": UInt16(kVK_ANSI_0), "Digit1": UInt16(kVK_ANSI_1), "Digit2": UInt16(kVK_ANSI_2),
        "Digit3": UInt16(kVK_ANSI_3), "Digit4": UInt16(kVK_ANSI_4), "Digit5": UInt16(kVK_ANSI_5),
        "Digit6": UInt16(kVK_ANSI_6), "Digit7": UInt16(kVK_ANSI_7), "Digit8": UInt16(kVK_ANSI_8),
        "Digit9": UInt16(kVK_ANSI_9),
        // Punctuation
        "Minus": UInt16(kVK_ANSI_Minus), "Equal": UInt16(kVK_ANSI_Equal),
        "BracketLeft": UInt16(kVK_ANSI_LeftBracket), "BracketRight": UInt16(kVK_ANSI_RightBracket),
        "Backslash": UInt16(kVK_ANSI_Backslash), "Semicolon": UInt16(kVK_ANSI_Semicolon),
        "Quote": UInt16(kVK_ANSI_Quote), "Backquote": UInt16(kVK_ANSI_Grave),
        "Comma": UInt16(kVK_ANSI_Comma), "Period": UInt16(kVK_ANSI_Period), "Slash": UInt16(kVK_ANSI_Slash),
        // Controls
        "Escape": UInt16(kVK_Escape), "Tab": UInt16(kVK_Tab),
        "Enter": UInt16(kVK_Return), "Return": UInt16(kVK_Return),
        "NumpadEnter": UInt16(kVK_ANSI_KeypadEnter),
        "Backspace": UInt16(kVK_Delete), "Delete": UInt16(kVK_ForwardDelete),
        "Space": UInt16(kVK_Space),
        "ArrowUp": UInt16(kVK_UpArrow), "ArrowDown": UInt16(kVK_DownArrow),
        "ArrowLeft": UInt16(kVK_LeftArrow), "ArrowRight": UInt16(kVK_RightArrow),
        "Home": UInt16(kVK_Home), "End": UInt16(kVK_End),
        "PageUp": UInt16(kVK_PageUp), "PageDown": UInt16(kVK_PageDown),
        // Modifiers
        "MetaLeft": UInt16(kVK_Command), "MetaRight": UInt16(kVK_RightCommand),
        "ControlLeft": UInt16(kVK_Control), "ControlRight": UInt16(kVK_RightControl),
        "AltLeft": UInt16(kVK_Option), "AltRight": UInt16(kVK_RightOption),
        "ShiftLeft": UInt16(kVK_Shift), "ShiftRight": UInt16(kVK_RightShift),
        // Function keys
        "F1": UInt16(kVK_F1), "F2": UInt16(kVK_F2), "F3": UInt16(kVK_F3), "F4": UInt16(kVK_F4),
        "F5": UInt16(kVK_F5), "F6": UInt16(kVK_F6), "F7": UInt16(kVK_F7), "F8": UInt16(kVK_F8),
        "F9": UInt16(kVK_F9), "F10": UInt16(kVK_F10), "F11": UInt16(kVK_F11), "F12": UInt16(kVK_F12)
    ]

    private static let lowercasedMap: [String: UInt16] = {
        var map: [String: UInt16] = [
            "esc": UInt16(kVK_Escape),
            "escape": UInt16(kVK_Escape),
            "tab": UInt16(kVK_Tab),
            "enter": UInt16(kVK_Return),
            "return": UInt16(kVK_Return),
            "backspace": UInt16(kVK_Delete),
            "delete": UInt16(kVK_ForwardDelete),
            "space": UInt16(kVK_Space),
            " ": UInt16(kVK_Space),
            "up": UInt16(kVK_UpArrow),
            "down": UInt16(kVK_DownArrow),
            "left": UInt16(kVK_LeftArrow),
            "right": UInt16(kVK_RightArrow),
            "cmd": UInt16(kVK_Command),
            "command": UInt16(kVK_Command),
            "meta": UInt16(kVK_Command),
            "ctrl": UInt16(kVK_Control),
            "control": UInt16(kVK_Control),
            "opt": UInt16(kVK_Option),
            "option": UInt16(kVK_Option),
            "alt": UInt16(kVK_Option),
            "shift": UInt16(kVK_Shift),
            "-": UInt16(kVK_ANSI_Minus),
            "=": UInt16(kVK_ANSI_Equal),
            "[": UInt16(kVK_ANSI_LeftBracket),
            "]": UInt16(kVK_ANSI_RightBracket),
            "\\": UInt16(kVK_ANSI_Backslash),
            ";": UInt16(kVK_ANSI_Semicolon),
            "'": UInt16(kVK_ANSI_Quote),
            "`": UInt16(kVK_ANSI_Grave),
            ",": UInt16(kVK_ANSI_Comma),
            ".": UInt16(kVK_ANSI_Period),
            "/": UInt16(kVK_ANSI_Slash)
        ]
        let letterCodes: [(String, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D),
            ("e", kVK_ANSI_E), ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H),
            ("i", kVK_ANSI_I), ("j", kVK_ANSI_J), ("k", kVK_ANSI_K), ("l", kVK_ANSI_L),
            ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O), ("p", kVK_ANSI_P),
            ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X),
            ("y", kVK_ANSI_Y), ("z", kVK_ANSI_Z),
            ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
            ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7),
            ("8", kVK_ANSI_8), ("9", kVK_ANSI_9)
        ]
        for (ch, code) in letterCodes {
            map[ch] = UInt16(code)
        }
        for (k, v) in exactMap {
            map[k.lowercased()] = v
        }
        return map
    }()

    /// Maps any single US ANSI printable ASCII character (`0x20...0x7E`) to its exact macOS HIToolbox virtual keycode + Shift modifier.
    /// Returns `nil` for non-ASCII (Chinese, emoji, accents) or control characters (`\n`, `\t`), which route through serialized paste or dedicated keys.
    public static func asciiKeyChord(for character: Character) -> (keyCode: UInt16, modifiers: KeyModifiers)? {
        guard character.isASCII, let scalar = character.asciiValue, scalar >= 0x20 && scalar <= 0x7E else {
            return nil
        }
        if let entry = asciiChordMap[character] {
            return entry
        }
        return nil
    }

    private static let asciiChordMap: [Character: (UInt16, KeyModifiers)] = {
        var m: [Character: (UInt16, KeyModifiers)] = [
            " ": (UInt16(kVK_Space), [])
        ]
        let unshifted: [(Character, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D),
            ("e", kVK_ANSI_E), ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H),
            ("i", kVK_ANSI_I), ("j", kVK_ANSI_J), ("k", kVK_ANSI_K), ("l", kVK_ANSI_L),
            ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O), ("p", kVK_ANSI_P),
            ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X),
            ("y", kVK_ANSI_Y), ("z", kVK_ANSI_Z),
            ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
            ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7),
            ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
            ("-", kVK_ANSI_Minus), ("=", kVK_ANSI_Equal),
            ("[", kVK_ANSI_LeftBracket), ("]", kVK_ANSI_RightBracket), ("\\", kVK_ANSI_Backslash),
            (";", kVK_ANSI_Semicolon), ("'", kVK_ANSI_Quote), ("`", kVK_ANSI_Grave),
            (",", kVK_ANSI_Comma), (".", kVK_ANSI_Period), ("/", kVK_ANSI_Slash)
        ]
        for (ch, code) in unshifted {
            m[ch] = (UInt16(code), [])
        }
        let shifted: [(Character, Int)] = [
            ("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C), ("D", kVK_ANSI_D),
            ("E", kVK_ANSI_E), ("F", kVK_ANSI_F), ("G", kVK_ANSI_G), ("H", kVK_ANSI_H),
            ("I", kVK_ANSI_I), ("J", kVK_ANSI_J), ("K", kVK_ANSI_K), ("L", kVK_ANSI_L),
            ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("O", kVK_ANSI_O), ("P", kVK_ANSI_P),
            ("Q", kVK_ANSI_Q), ("R", kVK_ANSI_R), ("S", kVK_ANSI_S), ("T", kVK_ANSI_T),
            ("U", kVK_ANSI_U), ("V", kVK_ANSI_V), ("W", kVK_ANSI_W), ("X", kVK_ANSI_X),
            ("Y", kVK_ANSI_Y), ("Z", kVK_ANSI_Z),
            (")", kVK_ANSI_0), ("!", kVK_ANSI_1), ("@", kVK_ANSI_2), ("#", kVK_ANSI_3),
            ("$", kVK_ANSI_4), ("%", kVK_ANSI_5), ("^", kVK_ANSI_6), ("&", kVK_ANSI_7),
            ("*", kVK_ANSI_8), ("(", kVK_ANSI_9),
            ("_", kVK_ANSI_Minus), ("+", kVK_ANSI_Equal),
            ("{", kVK_ANSI_LeftBracket), ("}", kVK_ANSI_RightBracket), ("|", kVK_ANSI_Backslash),
            (":", kVK_ANSI_Semicolon), ("\"", kVK_ANSI_Quote), ("~", kVK_ANSI_Grave),
            ("<", kVK_ANSI_Comma), (">", kVK_ANSI_Period), ("?", kVK_ANSI_Slash)
        ]
        for (ch, code) in shifted {
            m[ch] = (UInt16(code), [.shift])
        }
        return m
    }()
}

/// Generation-counted, FIFO-serialized clipboard paste transaction coordinator.
/// - Snapshots the user's real pasteboard ONLY when entering from idle.
/// - 0ms wait at normal typing pace; applies `minBurstSpacingNs` pacing ONLY when back-to-back pastes arrive faster than focused apps can read `⌘V`.
/// - Restores original user pasteboard `restoreDelayNs` after the LAST paste, strictly guarded by both `generation` and `changeCount`.
@MainActor
public final class ClipboardPasteCoordinator<Snapshot> {
    private struct Request {
        let deleteCount: Int
        let text: String
        let submit: Bool
    }

    private let minBurstSpacingNs: UInt64
    private let backspaceDelayNs: UInt64
    private let submitDelayNs: UInt64
    private let restoreDelayNs: UInt64
    private let readChangeCount: () -> Int
    private let captureSnapshot: () -> Snapshot
    private let writeString: (String) -> Int
    private let restoreSnapshot: (Snapshot) -> Void
    private let performBackspace: () -> Void
    private let performPaste: () -> Void
    private let performReturn: () -> Void

    private var queue: [Request] = []
    private var isDraining: Bool = false
    private var lastPasteDispatchedAt: Date?
    private var generation: UInt64 = 0
    private var savedSnapshot: Snapshot?
    private var lastWrittenChangeCount: Int?
    private var restoreTask: Task<Void, Never>?

    public init(
        minBurstSpacingMs: UInt64 = 32,
        backspaceDelayMs: UInt64 = 1,
        submitDelayMs: UInt64 = 90,
        restoreDelayMs: UInt64 = 450,
        readChangeCount: @escaping () -> Int,
        captureSnapshot: @escaping () -> Snapshot,
        writeString: @escaping (String) -> Int,
        restoreSnapshot: @escaping (Snapshot) -> Void,
        performBackspace: @escaping () -> Void = {},
        performPaste: @escaping () -> Void,
        performReturn: @escaping () -> Void
    ) {
        self.minBurstSpacingNs = minBurstSpacingMs * 1_000_000
        self.backspaceDelayNs = backspaceDelayMs * 1_000_000
        self.submitDelayNs = submitDelayMs * 1_000_000
        self.restoreDelayNs = restoreDelayMs * 1_000_000
        self.readChangeCount = readChangeCount
        self.captureSnapshot = captureSnapshot
        self.writeString = writeString
        self.restoreSnapshot = restoreSnapshot
        self.performBackspace = performBackspace
        self.performPaste = performPaste
        self.performReturn = performReturn
    }

    public func enqueue(text: String, submit: Bool, deleteCount: Int = 0) {
        let clampedDeletes = max(0, min(512, deleteCount))
        guard clampedDeletes > 0 || !text.isEmpty || submit else { return }
        generation &+= 1
        restoreTask?.cancel()
        restoreTask = nil
        queue.append(Request(deleteCount: clampedDeletes, text: text, submit: submit))
        if !isDraining {
            isDraining = true
            Task { @MainActor [weak self] in
                await self?.drainLoop()
            }
        }
    }

    private func drainLoop() async {
        defer { isDraining = false }

        while !queue.isEmpty {
            let req = queue.removeFirst()

            // Pace ONLY rapid back-to-back mutations so focused apps (Electron/Codex/WeChat/Safari)
            // finish applying a prior Cmd+V BEFORE any queued backspaces or subsequent Cmd+V run!
            if let last = lastPasteDispatchedAt, minBurstSpacingNs > 0 {
                let elapsedNs = UInt64(max(0.0, Date().timeIntervalSince(last) * 1_000_000_000.0))
                if elapsedNs < minBurstSpacingNs {
                    try? await Task.sleep(nanoseconds: minBurstSpacingNs - elapsedNs)
                }
            }

            // 1) Execute serialized backspaces STRICTLY BEFORE writing/pasting replacement text.
            if req.deleteCount > 0 {
                for idx in 0..<req.deleteCount {
                    performBackspace()
                    if backspaceDelayNs > 0 && (idx + 1 < req.deleteCount || !req.text.isEmpty || req.submit) {
                        try? await Task.sleep(nanoseconds: backspaceDelayNs)
                    }
                }
            }

            // 2) Write & paste replacement text ONLY when non-empty (delete-only diffs never touch NSPasteboard).
            if !req.text.isEmpty {
                // Snapshot user's original pasteboard ONLY when entering from idle (or if user copied something externally on Mac).
                let currentCount = readChangeCount()
                let continuingOurBurst = (savedSnapshot != nil) && (lastWrittenChangeCount == currentCount)
                if !continuingOurBurst {
                    savedSnapshot = captureSnapshot()
                }

                let writtenCount = writeString(req.text)
                lastWrittenChangeCount = writtenCount
                lastPasteDispatchedAt = Date()
                performPaste()
            }

            if req.submit {
                if submitDelayNs > 0 {
                    try? await Task.sleep(nanoseconds: submitDelayNs)
                }
                performReturn()
            }
        }

        guard savedSnapshot != nil, let expectedChangeCount = lastWrittenChangeCount else {
            return
        }
        let expectedGen = generation
        let delay = restoreDelayNs
        restoreTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let self else { return }
            guard self.generation == expectedGen else { return }
            defer {
                self.savedSnapshot = nil
                self.lastWrittenChangeCount = nil
                self.restoreTask = nil
            }
            guard self.readChangeCount() == expectedChangeCount else {
                // User copied new content locally on Mac during the window — never clobber!
                return
            }
            if let snap = self.savedSnapshot {
                self.restoreSnapshot(snap)
            }
        }
    }
}

/// Pure, unit-testable evaluator for silent Mac → iPhone Universal-Clipboard-grade auto-sync.
/// - Skips unchanged `changeCount` (O(1) integer check).
/// - Skips internal JustRemote writes (typing paste / remote clipboard pushes) to guarantee zero echo loops.
/// - Skips password-manager concealed/transient/auto-generated pasteboard items (1Password, Apple Passwords, Bitwarden).
/// - Caps payload at 256 KB UTF-8 and deduplicates identical consecutive text.
public struct ClipboardSyncEvaluator: Sendable {
    public static let maxSyncBytes: Int = 262_144 // 256 KB
    public static let maxImageBytes: Int = 6 * 1024 * 1024 // 6 MB
    public static let concealedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType"
    ]

    public private(set) var lastObservedChangeCount: Int?
    public private(set) var lastSyncedText: String?
    public private(set) var lastSyncedImageDigest: Data?

    public init() {}

    public mutating func seed(changeCount: Int) {
        lastObservedChangeCount = changeCount
    }

    public mutating func reset() {
        lastObservedChangeCount = nil
        lastSyncedText = nil
        lastSyncedImageDigest = nil
    }

    public mutating func noteRemoteWrite(text: String) {
        lastSyncedText = text
    }

    public mutating func noteRemoteImageWrite(pngData: Data) {
        lastSyncedImageDigest = Data(SHA256.hash(data: pngData))
    }

    public mutating func evaluate(
        changeCount: Int,
        isInternalWrite: Bool,
        types: [String],
        text: String?
    ) -> String? {
        if lastObservedChangeCount == changeCount {
            return nil
        }
        lastObservedChangeCount = changeCount

        guard !isInternalWrite else { return nil }
        if types.contains(where: { Self.concealedTypes.contains($0) }) {
            return nil
        }
        guard let text, !text.isEmpty, text.utf8.count <= Self.maxSyncBytes else {
            return nil
        }
        guard text != lastSyncedText else {
            return nil
        }
        lastSyncedText = text
        return text
    }

    /// Evaluates a Mac pasteboard image snapshot (`<= 6 MB` PNG), skipping concealed/transient/internal items and deduping by SHA-256.
    public mutating func evaluateImage(
        changeCount: Int,
        isInternalWrite: Bool,
        types: [String],
        pngData: Data?
    ) -> Data? {
        if lastObservedChangeCount == changeCount {
            return nil
        }
        lastObservedChangeCount = changeCount

        guard !isInternalWrite else { return nil }
        if types.contains(where: { Self.concealedTypes.contains($0) }) {
            return nil
        }
        guard let pngData, !pngData.isEmpty, pngData.count <= Self.maxImageBytes else {
            return nil
        }
        let digest = Data(SHA256.hash(data: pngData))
        guard digest != lastSyncedImageDigest else {
            return nil
        }
        lastSyncedImageDigest = digest
        return pngData
    }
}

/// Injects mouse, smooth scroll, keyboard, and clipboard-preserving UTF-8 prompt events into macOS.
public final class InputInjector: InputHandler, @unchecked Sendable {
    private struct State {
        var targetBounds: CGRect
        var currentNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5)
        var leftButtonDown: Bool = false
        var rightButtonDown: Bool = false
        var middleButtonDown: Bool = false
        var pressedKeyCodes: Set<UInt16> = []
        var pressedModifiers: KeyModifiers = []
        var lastClickTime: Date = .distantPast
        var lastClickPoint: CGPoint = .zero
        var lastClickButton: RemoteMouseButton = .left
        var clickStreak: Int64 = 0
        var recordedActions: [RecordedInputAction] = []
        var mockClipboard: String = "https://github.com/sunwujie/JustRemote"
        var mockClipboardImage: Data? = nil
        var internalClipboardChangeCounts: [Int] = []
    }

    public static let maxClipboardBytes: Int = 256 * 1024
    public static let maxClipboardImageBytes: Int = 6 * 1024 * 1024
    private static let multiClickIntervalSeconds: TimeInterval = 0.45
    private static let multiClickMaxDistancePoints: Double = 10.0

    public let isDryRun: Bool
    private let lock: OSAllocatedUnfairLock<State>
    private let passwordTypeQueue = DispatchQueue(label: "com.sunwujie.justremote.password-type", qos: .userInteractive)
    @MainActor private var pasteCoordinator: ClipboardPasteCoordinator<[[(NSPasteboard.PasteboardType, Data)]]>?

    public init(targetBounds: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900), isDryRun: Bool = false) {
        self.isDryRun = isDryRun
        self.lock = OSAllocatedUnfairLock(initialState: State(targetBounds: targetBounds))
    }

    public func updateTargetBounds(_ bounds: CGRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        lock.withLock { $0.targetBounds = bounds }
    }

    public var targetBounds: CGRect {
        lock.withLock { $0.targetBounds }
    }

    public var currentNormalizedCursor: CGPoint {
        lock.withLock { $0.currentNormalized }
    }

    public var recordedActions: [RecordedInputAction] {
        lock.withLock { $0.recordedActions }
    }

    public func clearRecordedActions() {
        lock.withLock { $0.recordedActions.removeAll() }
    }

    /// Maps normalized `[0, 1] x [0, 1]` coordinates into global CoreGraphics display coordinates.
    public static func mapNormalizedToGlobal(nx: Double, ny: Double, bounds: CGRect) -> CGPoint {
        let clampedX = min(max(nx, 0.0), 1.0)
        let clampedY = min(max(ny, 0.0), 1.0)
        let gx = bounds.origin.x + clampedX * max(0.0, bounds.width - 1.0)
        let gy = bounds.origin.y + clampedY * max(0.0, bounds.height - 1.0)
        return CGPoint(x: gx, y: gy)
    }

    /// Moves cursor either to absolute normalized coordinates `(nx, ny)` or by relative delta `(dx, dy)` in normalized space.
    public func moveMouse(nx: Double? = nil, ny: Double? = nil, dx: Double? = nil, dy: Double? = nil) {
        let (point, dragging, dragButton) = lock.withLock { state -> (CGPoint, Bool, RemoteMouseButton) in
            let nextNX: Double
            let nextNY: Double
            if let nx, let ny {
                nextNX = min(max(nx, 0.0), 1.0)
                nextNY = min(max(ny, 0.0), 1.0)
            } else {
                nextNX = min(max(Double(state.currentNormalized.x) + (dx ?? 0), 0.0), 1.0)
                nextNY = min(max(Double(state.currentNormalized.y) + (dy ?? 0), 0.0), 1.0)
            }
            state.currentNormalized = CGPoint(x: nextNX, y: nextNY)
            let global = Self.mapNormalizedToGlobal(nx: nextNX, ny: nextNY, bounds: state.targetBounds)
            let isDragging = state.leftButtonDown || state.rightButtonDown || state.middleButtonDown
            let btn: RemoteMouseButton = state.leftButtonDown ? .left : (state.rightButtonDown ? .right : .middle)
            if isDryRun {
                state.recordedActions.append(.mouseMove(x: global.x, y: global.y, dragging: isDragging))
            }
            return (global, isDragging, btn)
        }

        guard !isDryRun else { return }
        let eventType: CGEventType
        let cgButton: CGMouseButton
        if dragging {
            switch dragButton {
            case .left:
                eventType = .leftMouseDragged
                cgButton = .left
            case .right:
                eventType = .rightMouseDragged
                cgButton = .right
            case .middle:
                eventType = .otherMouseDragged
                cgButton = .center
            }
        } else {
            eventType = .mouseMoved
            cgButton = .left
        }
        postMouseEvent(type: eventType, point: point, button: cgButton, clickCount: 0)
    }

    public func mouseDown(button: RemoteMouseButton = .left, nx: Double? = nil, ny: Double? = nil) {
        let (point, clickCount) = lock.withLock { state -> (CGPoint, Int64) in
            if let nx, let ny {
                state.currentNormalized = CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
            }
            let global = Self.mapNormalizedToGlobal(
                nx: Double(state.currentNormalized.x),
                ny: Double(state.currentNormalized.y),
                bounds: state.targetBounds
            )
            let now = Date()
            let dist = hypot(global.x - state.lastClickPoint.x, global.y - state.lastClickPoint.y)
            if button == state.lastClickButton
                && now.timeIntervalSince(state.lastClickTime) <= Self.multiClickIntervalSeconds
                && dist <= Self.multiClickMaxDistancePoints {
                state.clickStreak = (state.clickStreak >= 3) ? 1 : (state.clickStreak + 1)
            } else {
                state.clickStreak = 1
            }
            state.lastClickTime = now
            state.lastClickPoint = global
            state.lastClickButton = button
            switch button {
            case .left: state.leftButtonDown = true
            case .right: state.rightButtonDown = true
            case .middle: state.middleButtonDown = true
            }
            if isDryRun {
                state.recordedActions.append(.mouseDown(button: button, x: global.x, y: global.y, clickState: Int(state.clickStreak)))
            }
            return (global, state.clickStreak)
        }

        guard !isDryRun else { return }
        let (downType, cgButton) = cgDownMapping(for: button)
        postMouseEvent(type: downType, point: point, button: cgButton, clickCount: clickCount)
    }

    public func mouseUp(button: RemoteMouseButton = .left, nx: Double? = nil, ny: Double? = nil) {
        let (point, clickCount) = lock.withLock { state -> (CGPoint, Int64) in
            if let nx, let ny {
                state.currentNormalized = CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
            }
            let global = Self.mapNormalizedToGlobal(
                nx: Double(state.currentNormalized.x),
                ny: Double(state.currentNormalized.y),
                bounds: state.targetBounds
            )
            switch button {
            case .left: state.leftButtonDown = false
            case .right: state.rightButtonDown = false
            case .middle: state.middleButtonDown = false
            }
            let effectiveState = max(1, state.clickStreak)
            if isDryRun {
                state.recordedActions.append(.mouseUp(button: button, x: global.x, y: global.y, clickState: Int(effectiveState)))
            }
            return (global, effectiveState)
        }

        guard !isDryRun else { return }
        let (upType, cgButton) = cgUpMapping(for: button)
        postMouseEvent(type: upType, point: point, button: cgButton, clickCount: clickCount)
    }

    public func click(button: RemoteMouseButton = .left, nx: Double? = nil, ny: Double? = nil, clickCount: Int = 1) {
        let count = max(1, min(clickCount, 3))
        let (point, startClickState) = lock.withLock { state -> (CGPoint, Int64) in
            if let nx, let ny {
                state.currentNormalized = CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
            }
            let global = Self.mapNormalizedToGlobal(
                nx: Double(state.currentNormalized.x),
                ny: Double(state.currentNormalized.y),
                bounds: state.targetBounds
            )
            let now = Date()
            let dist = hypot(global.x - state.lastClickPoint.x, global.y - state.lastClickPoint.y)

            let resolvedStart: Int64
            if count > 1 {
                // Explicit multi-click sequence (e.g. clickCount: 2 -> synthesize clickState 1 then 2)
                resolvedStart = 1
                state.clickStreak = Int64(count)
            } else if button == state.lastClickButton
                && now.timeIntervalSince(state.lastClickTime) <= Self.multiClickIntervalSeconds
                && dist <= Self.multiClickMaxDistancePoints {
                // Rapid single taps natively escalate clickState (1 -> 2 -> 3) for macOS double/triple-click!
                let next = (state.clickStreak >= 3) ? 1 : (state.clickStreak + 1)
                resolvedStart = next
                state.clickStreak = next
            } else {
                resolvedStart = 1
                state.clickStreak = 1
            }

            state.lastClickTime = now
            state.lastClickPoint = global
            state.lastClickButton = button

            let finalState = count > 1 ? Int(count) : Int(resolvedStart)
            if isDryRun {
                state.recordedActions.append(.click(button: button, x: global.x, y: global.y, count: count, clickState: finalState))
            }
            return (global, resolvedStart)
        }

        guard !isDryRun else { return }
        let (downType, cgButton) = cgDownMapping(for: button)
        let (upType, _) = cgUpMapping(for: button)
        if count > 1 {
            for i in 1...count {
                postMouseEvent(type: downType, point: point, button: cgButton, clickCount: Int64(i))
                postMouseEvent(type: upType, point: point, button: cgButton, clickCount: Int64(i))
            }
        } else {
            postMouseEvent(type: downType, point: point, button: cgButton, clickCount: startClickState)
            postMouseEvent(type: upType, point: point, button: cgButton, clickCount: startClickState)
        }
    }

    public func scroll(
        dx: Double,
        dy: Double,
        nx: Double? = nil,
        ny: Double? = nil,
        phase: RemoteScrollPhase = .none,
        momentumPhase: RemoteMomentumScrollPhase = .none
    ) {
        let clampedDX = min(max(dx, -2400.0), 2400.0)
        let clampedDY = min(max(dy, -2400.0), 2400.0)
        let point = lock.withLock { state -> CGPoint in
            if let nx, let ny {
                state.currentNormalized = CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
            }
            let global = Self.mapNormalizedToGlobal(
                nx: Double(state.currentNormalized.x),
                ny: Double(state.currentNormalized.y),
                bounds: state.targetBounds
            )
            if isDryRun {
                state.recordedActions.append(.scroll(
                    dx: clampedDX,
                    dy: clampedDY,
                    x: global.x,
                    y: global.y,
                    phase: phase,
                    momentumPhase: momentumPhase
                ))
            }
            return global
        }

        guard !isDryRun else { return }
        // Ensure cursor is positioned at target before scrolling so the right window receives wheel events.
        postMouseEvent(type: .mouseMoved, point: point, button: .left, clickCount: 0)
        let wheelY = Int32(clamping: Int(clampedDY.rounded()))
        let wheelX = Int32(clamping: Int(clampedDX.rounded()))
        if let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: wheelY,
            wheel2: wheelX,
            wheel3: 0
        ) {
            event.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            if phase != .none {
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.cgRawValue)
            }
            if momentumPhase != .none {
                event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase.cgRawValue)
            }
            event.post(tap: .cghidEventTap)
        }
    }

    public func keyDown(code: String, modifiers: KeyModifiers = []) {
        guard let keyCode = KeyCodeMapper.virtualKeyCode(for: code) else { return }
        lock.withLock { state in
            state.pressedKeyCodes.insert(keyCode)
            state.pressedModifiers.formUnion(modifiers)
            if isDryRun {
                state.recordedActions.append(.keyDown(keyCode: keyCode, modifiers: modifiers))
            }
        }
        guard !isDryRun else { return }
        postKeyEvent(keyCode: keyCode, keyDown: true, modifiers: modifiers)
    }

    public func keyUp(code: String, modifiers: KeyModifiers = []) {
        guard let keyCode = KeyCodeMapper.virtualKeyCode(for: code) else { return }
        lock.withLock { state in
            state.pressedKeyCodes.remove(keyCode)
            state.pressedModifiers.subtract(modifiers)
            if isDryRun {
                state.recordedActions.append(.keyUp(keyCode: keyCode, modifiers: modifiers))
            }
        }
        guard !isDryRun else { return }
        postKeyEvent(keyCode: keyCode, keyDown: false, modifiers: modifiers)
    }

    public func keyCombo(code: String, modifiers: KeyModifiers = []) {
        guard let keyCode = KeyCodeMapper.virtualKeyCode(for: code) else { return }
        if isDryRun {
            lock.withLock { $0.recordedActions.append(.keyCombo(keyCode: keyCode, modifiers: modifiers)) }
            return
        }
        postKeyEvent(keyCode: keyCode, keyDown: true, modifiers: modifiers)
        postKeyEvent(keyCode: keyCode, keyDown: false, modifiers: modifiers)
    }

    /// Safety cleanup called on client disconnect or server stop so mouse buttons & modifier keys never stick down.
    public func releaseAllInputs() {
        let (point, buttonsToRelease, keysToRelease, modsToRelease) = lock.withLock {
            state -> (CGPoint, [RemoteMouseButton], [UInt16], KeyModifiers) in
            let global = Self.mapNormalizedToGlobal(
                nx: Double(state.currentNormalized.x),
                ny: Double(state.currentNormalized.y),
                bounds: state.targetBounds
            )
            var buttons: [RemoteMouseButton] = []
            if state.leftButtonDown {
                state.leftButtonDown = false
                buttons.append(.left)
            }
            if state.rightButtonDown {
                state.rightButtonDown = false
                buttons.append(.right)
            }
            if state.middleButtonDown {
                state.middleButtonDown = false
                buttons.append(.middle)
            }
            let keys = Array(state.pressedKeyCodes).sorted()
            state.pressedKeyCodes.removeAll()
            let mods = state.pressedModifiers
            state.pressedModifiers = []

            if isDryRun {
                for btn in buttons {
                    state.recordedActions.append(.mouseUp(button: btn, x: global.x, y: global.y, clickState: 1))
                }
                for kc in keys {
                    state.recordedActions.append(.keyUp(keyCode: kc, modifiers: []))
                }
                for modCode in Self.modifierKeyCodes(for: mods) where !keys.contains(modCode) {
                    state.recordedActions.append(.keyUp(keyCode: modCode, modifiers: []))
                }
            }
            return (global, buttons, keys, mods)
        }

        guard !isDryRun else { return }
        for btn in buttonsToRelease {
            let (upType, cgButton) = cgUpMapping(for: btn)
            postMouseEvent(type: upType, point: point, button: cgButton, clickCount: 1)
        }
        for kc in keysToRelease {
            postKeyEvent(keyCode: kc, keyDown: false, modifiers: [])
        }
        for modCode in Self.modifierKeyCodes(for: modsToRelease) where !keysToRelease.contains(modCode) {
            postKeyEvent(keyCode: modCode, keyDown: false, modifiers: [])
        }
    }

    private static func modifierKeyCodes(for mods: KeyModifiers) -> [UInt16] {
        var result: [UInt16] = []
        if mods.contains(.command) { result.append(UInt16(kVK_Command)) }
        if mods.contains(.control) { result.append(UInt16(kVK_Control)) }
        if mods.contains(.option) { result.append(UInt16(kVK_Option)) }
        if mods.contains(.shift) { result.append(UInt16(kVK_Shift)) }
        return result
    }

    /// Injects text (with optional atomic leading `deleteCount` backspaces for streaming Voice ASR diffs) with zero-race fast paths:
    /// 1. Single printable US ANSI ASCII character (`submit == false`, `deleteCount == 0`): direct native `CGEvent` keycode tap (~0.2ms, zero clipboard touch!).
    /// 2. Chinese / IME / Dictation / streaming Voice ASR diff (`deleteCount > 0`) / multi-character / `submit == true`:
    ///    generation-counted, FIFO-serialized transaction executing `deleteCount` × `kVK_Delete` (1ms pacing) strictly before `⌘V`,
    ///    snapshotting once on idle, pacing rapid back-to-back bursts (~32ms), and restoring the user's clipboard 450ms after the last paste.
    public func injectPrompt(text: String, submit: Bool) {
        injectPrompt(text: text, submit: submit, deleteCount: 0)
    }

    public func injectPrompt(text: String, submit: Bool, deleteCount: Int) {
        let clampedDeletes = max(0, min(512, deleteCount))
        guard clampedDeletes > 0 || !text.isEmpty else { return }

        // Fast path: single printable ASCII character without submit or deletes -> direct native CGEvent keycode tap (~0.2ms, zero clipboard mutation!)
        if clampedDeletes == 0, !submit, text.count == 1, let ch = text.first, let chord = KeyCodeMapper.asciiKeyChord(for: ch) {
            if isDryRun {
                lock.withLock { $0.recordedActions.append(.keyCombo(keyCode: chord.keyCode, modifiers: chord.modifiers)) }
                return
            }
            postKeyEvent(keyCode: chord.keyCode, keyDown: true, modifiers: chord.modifiers, unicodeChar: ch)
            postKeyEvent(keyCode: chord.keyCode, keyDown: false, modifiers: chord.modifiers, unicodeChar: ch)
            return
        }

        if isDryRun {
            if clampedDeletes > 0 {
                lock.withLock { $0.recordedActions.append(.promptDiff(deleteCount: clampedDeletes, text: text, submit: submit)) }
            } else {
                lock.withLock { $0.recordedActions.append(.promptInject(text: text, submit: submit)) }
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.getOrCreatePasteCoordinator().enqueue(text: text, submit: submit, deleteCount: clampedDeletes)
        }
    }

    /// Directly types a password character-by-character via native `CGEvent` keystrokes (~10ms pacing).
    /// STRICTLY NEVER touches `NSPasteboard` and NEVER logs the password — works on macOS Lock Screen, `sudo`, and secure password sheets!
    public func typePassword(_ password: String, submit: Bool) {
        guard !password.isEmpty else { return }
        if isDryRun {
            lock.withLock { $0.recordedActions.append(.typePassword(length: password.count, submit: submit)) }
            return
        }

        passwordTypeQueue.async { [weak self] in
            guard let self else { return }
            for ch in password {
                if let chord = KeyCodeMapper.asciiKeyChord(for: ch) {
                    self.postKeyEvent(keyCode: chord.keyCode, keyDown: true, modifiers: chord.modifiers, unicodeChar: ch)
                    self.postKeyEvent(keyCode: chord.keyCode, keyDown: false, modifiers: chord.modifiers, unicodeChar: ch)
                } else {
                    self.postKeyEvent(keyCode: 0, keyDown: true, modifiers: [], unicodeChar: ch)
                    self.postKeyEvent(keyCode: 0, keyDown: false, modifiers: [], unicodeChar: ch)
                }
                usleep(10_000) // ~10ms pacing for macOS Lock Screen & secure input fields
            }
            if submit {
                usleep(12_000)
                self.postKeyEvent(keyCode: UInt16(kVK_Return), keyDown: true, modifiers: [])
                self.postKeyEvent(keyCode: UInt16(kVK_Return), keyDown: false, modifiers: [])
            }
        }
    }

    @MainActor
    private func getOrCreatePasteCoordinator() -> ClipboardPasteCoordinator<[[(NSPasteboard.PasteboardType, Data)]]> {
        if let existing = pasteCoordinator {
            return existing
        }
        let coordinator = ClipboardPasteCoordinator<[[(NSPasteboard.PasteboardType, Data)]]>(
            minBurstSpacingMs: 32,
            backspaceDelayMs: 1,
            submitDelayMs: 90,
            restoreDelayMs: 450,
            readChangeCount: { NSPasteboard.general.changeCount },
            captureSnapshot: {
                (NSPasteboard.general.pasteboardItems ?? []).map { item in
                    item.types.compactMap { type in
                        item.data(forType: type).map { (type, $0) }
                    }
                }
            },
            writeString: { [weak self] text in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                let count = pb.changeCount
                self?.recordInternalClipboardChangeCount(count)
                return count
            },
            restoreSnapshot: { [weak self] savedItems in
                let pb = NSPasteboard.general
                pb.clearContents()
                if !savedItems.isEmpty {
                    let restored: [NSPasteboardItem] = savedItems.compactMap { pairs in
                        guard !pairs.isEmpty else { return nil }
                        let item = NSPasteboardItem()
                        for (type, data) in pairs {
                            item.setData(data, forType: type)
                        }
                        return item
                    }
                    if !restored.isEmpty {
                        pb.writeObjects(restored)
                    }
                }
                self?.recordInternalClipboardChangeCount(pb.changeCount)
            },
            performBackspace: { [weak self] in
                self?.postKeyEvent(keyCode: UInt16(kVK_Delete), keyDown: true, modifiers: [])
                self?.postKeyEvent(keyCode: UInt16(kVK_Delete), keyDown: false, modifiers: [])
            },
            performPaste: { [weak self] in
                self?.postKeyEvent(keyCode: UInt16(kVK_ANSI_V), keyDown: true, modifiers: .command)
                self?.postKeyEvent(keyCode: UInt16(kVK_ANSI_V), keyDown: false, modifiers: .command)
            },
            performReturn: { [weak self] in
                self?.postKeyEvent(keyCode: UInt16(kVK_Return), keyDown: true, modifiers: [])
                self?.postKeyEvent(keyCode: UInt16(kVK_Return), keyDown: false, modifiers: [])
            }
        )
        self.pasteCoordinator = coordinator
        return coordinator
    }

    /// Reads current UTF-8 clipboard text (capped safely at 256 KB).
    public func readClipboard() async -> String? {
        if isDryRun {
            return lock.withLock { $0.mockClipboard }
        }
        return await MainActor.run {
            guard let raw = NSPasteboard.general.string(forType: .string) else { return nil }
            let utf8 = raw.utf8
            if utf8.count <= Self.maxClipboardBytes {
                return raw
            }
            let prefix = Data(utf8.prefix(Self.maxClipboardBytes))
            return String(decoding: prefix, as: UTF8.self)
        }
    }

    /// Writes UTF-8 text directly to macOS pasteboard (without pasting).
    public func writeClipboard(_ text: String) async {
        await writeClipboard(text, paste: false)
    }

    /// Writes UTF-8 text to macOS pasteboard, records its `changeCount` so the Mac→iPhone clipboard watcher
    /// never echoes it back, and optionally posts `⌘V` immediately at the focused Mac cursor.
    public func writeClipboard(_ text: String, paste: Bool) async {
        let capped: String
        if text.utf8.count > Self.maxClipboardBytes {
            capped = String(decoding: Data(text.utf8.prefix(Self.maxClipboardBytes)), as: UTF8.self)
        } else {
            capped = text
        }

        if isDryRun {
            lock.withLock { state in
                state.mockClipboard = capped
                if paste {
                    state.recordedActions.append(.keyCombo(keyCode: UInt16(kVK_ANSI_V), modifiers: [.command]))
                }
            }
            return
        }
        await MainActor.run {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(capped, forType: .string)
            self.recordInternalClipboardChangeCount(pb.changeCount)
            if paste {
                self.postKeyEvent(keyCode: UInt16(kVK_ANSI_V), keyDown: true, modifiers: .command)
                self.postKeyEvent(keyCode: UInt16(kVK_ANSI_V), keyDown: false, modifiers: .command)
            }
        }
    }

    /// Reads the mock clipboard image in dry-run tests.
    public func readMockClipboardImage() -> Data? {
        lock.withLock { $0.mockClipboardImage }
    }

    /// Writes a PNG image (`<= 6 MB`) to macOS pasteboard, records its `changeCount` for zero-echo sync,
    /// and optionally posts `⌘V` immediately at the focused Mac cursor.
    @discardableResult
    public func writeClipboardImage(_ pngData: Data, paste: Bool) async -> Bool {
        guard !pngData.isEmpty, pngData.count <= Self.maxClipboardImageBytes else {
            return false
        }
        if isDryRun {
            lock.withLock { state in
                state.mockClipboardImage = pngData
                if paste {
                    state.recordedActions.append(.keyCombo(keyCode: UInt16(kVK_ANSI_V), modifiers: [.command]))
                }
            }
            return true
        }
        return await MainActor.run {
            guard NSImage(data: pngData) != nil else { return false }
            let pb = NSPasteboard.general
            pb.clearContents()
            let ok = pb.setData(pngData, forType: .png)
            self.recordInternalClipboardChangeCount(pb.changeCount)
            if ok && paste {
                self.postKeyEvent(keyCode: UInt16(kVK_ANSI_V), keyDown: true, modifiers: .command)
                self.postKeyEvent(keyCode: UInt16(kVK_ANSI_V), keyDown: false, modifiers: .command)
            }
            return ok
        }
    }

    public func isInternalClipboardChangeCount(_ changeCount: Int) -> Bool {
        lock.withLock { $0.internalClipboardChangeCounts.contains(changeCount) }
    }

    private func recordInternalClipboardChangeCount(_ changeCount: Int) {
        lock.withLock { state in
            if !state.internalClipboardChangeCounts.contains(changeCount) {
                state.internalClipboardChangeCounts.append(changeCount)
                if state.internalClipboardChangeCounts.count > 64 {
                    state.internalClipboardChangeCounts.removeFirst(state.internalClipboardChangeCounts.count - 64)
                }
            }
        }
    }

    private func postMouseEvent(type: CGEventType, point: CGPoint, button: CGMouseButton, clickCount: Int64) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            return
        }
        event.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
        if clickCount > 0 {
            event.setIntegerValueField(.mouseEventClickState, value: clickCount)
        }
        event.post(tap: .cghidEventTap)
    }

    /// Key codes that macOS WindowServer/Dock expect to carry `CGEventFlags.maskSecondaryFn` for symbolic hotkeys (`⌃←`, `⌃→`, `⌃↑`, `⌃↓`, `F11`).
    public static let secondaryFnKeyCodes: Set<UInt16> = [
        UInt16(kVK_UpArrow), UInt16(kVK_DownArrow), UInt16(kVK_LeftArrow), UInt16(kVK_RightArrow),
        UInt16(kVK_Home), UInt16(kVK_End), UInt16(kVK_PageUp), UInt16(kVK_PageDown), UInt16(kVK_ForwardDelete),
        UInt16(kVK_F1), UInt16(kVK_F2), UInt16(kVK_F3), UInt16(kVK_F4),
        UInt16(kVK_F5), UInt16(kVK_F6), UInt16(kVK_F7), UInt16(kVK_F8),
        UInt16(kVK_F9), UInt16(kVK_F10), UInt16(kVK_F11), UInt16(kVK_F12)
    ]

    public static func effectiveCGEventFlags(forKeyCode keyCode: UInt16, modifiers: KeyModifiers) -> CGEventFlags {
        var flags = modifiers.cgEventFlags
        if secondaryFnKeyCodes.contains(keyCode) {
            flags.insert(.maskSecondaryFn)
        }
        return flags
    }

    private func postKeyEvent(keyCode: UInt16, keyDown: Bool, modifiers: KeyModifiers, unicodeChar: Character? = nil) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) else {
            return
        }
        event.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
        event.flags = Self.effectiveCGEventFlags(forKeyCode: keyCode, modifiers: modifiers)
        if let unicodeChar {
            var utf16 = Array(String(unicodeChar).utf16)
            if !utf16.isEmpty {
                event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
            }
        }
        event.post(tap: .cghidEventTap)
    }

    private func cgDownMapping(for button: RemoteMouseButton) -> (CGEventType, CGMouseButton) {
        switch button {
        case .left: return (.leftMouseDown, .left)
        case .right: return (.rightMouseDown, .right)
        case .middle: return (.otherMouseDown, .center)
        }
    }

    private func cgUpMapping(for button: RemoteMouseButton) -> (CGEventType, CGMouseButton) {
        switch button {
        case .left: return (.leftMouseUp, .left)
        case .right: return (.rightMouseUp, .right)
        case .middle: return (.otherMouseUp, .center)
        }
    }
}
