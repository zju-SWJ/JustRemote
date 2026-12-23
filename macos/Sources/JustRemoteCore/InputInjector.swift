import AppKit
import Carbon.HIToolbox
import CoreGraphics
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

    private static let ansiKeyEntries: [(code: String, unshifted: Character, shifted: Character, vk: Int)] = [
        ("KeyA", "a", "A", kVK_ANSI_A), ("KeyB", "b", "B", kVK_ANSI_B), ("KeyC", "c", "C", kVK_ANSI_C),
        ("KeyD", "d", "D", kVK_ANSI_D), ("KeyE", "e", "E", kVK_ANSI_E), ("KeyF", "f", "F", kVK_ANSI_F),
        ("KeyG", "g", "G", kVK_ANSI_G), ("KeyH", "h", "H", kVK_ANSI_H), ("KeyI", "i", "I", kVK_ANSI_I),
        ("KeyJ", "j", "J", kVK_ANSI_J), ("KeyK", "k", "K", kVK_ANSI_K), ("KeyL", "l", "L", kVK_ANSI_L),
        ("KeyM", "m", "M", kVK_ANSI_M), ("KeyN", "n", "N", kVK_ANSI_N), ("KeyO", "o", "O", kVK_ANSI_O),
        ("KeyP", "p", "P", kVK_ANSI_P), ("KeyQ", "q", "Q", kVK_ANSI_Q), ("KeyR", "r", "R", kVK_ANSI_R),
        ("KeyS", "s", "S", kVK_ANSI_S), ("KeyT", "t", "T", kVK_ANSI_T), ("KeyU", "u", "U", kVK_ANSI_U),
        ("KeyV", "v", "V", kVK_ANSI_V), ("KeyW", "w", "W", kVK_ANSI_W), ("KeyX", "x", "X", kVK_ANSI_X),
        ("KeyY", "y", "Y", kVK_ANSI_Y), ("KeyZ", "z", "Z", kVK_ANSI_Z),
        ("Digit0", "0", ")", kVK_ANSI_0), ("Digit1", "1", "!", kVK_ANSI_1), ("Digit2", "2", "@", kVK_ANSI_2),
        ("Digit3", "3", "#", kVK_ANSI_3), ("Digit4", "4", "$", kVK_ANSI_4), ("Digit5", "5", "%", kVK_ANSI_5),
        ("Digit6", "6", "^", kVK_ANSI_6), ("Digit7", "7", "&", kVK_ANSI_7), ("Digit8", "8", "*", kVK_ANSI_8),
        ("Digit9", "9", "(", kVK_ANSI_9),
        ("Minus", "-", "_", kVK_ANSI_Minus), ("Equal", "=", "+", kVK_ANSI_Equal),
        ("BracketLeft", "[", "{", kVK_ANSI_LeftBracket), ("BracketRight", "]", "}", kVK_ANSI_RightBracket),
        ("Backslash", "\\", "|", kVK_ANSI_Backslash), ("Semicolon", ";", ":", kVK_ANSI_Semicolon),
        ("Quote", "'", "\"", kVK_ANSI_Quote), ("Backquote", "`", "~", kVK_ANSI_Grave),
        ("Comma", ",", "<", kVK_ANSI_Comma), ("Period", ".", ">", kVK_ANSI_Period), ("Slash", "/", "?", kVK_ANSI_Slash)
    ]

    private static let exactSpecialMap: [String: Int] = [
        // Controls
        "Escape": kVK_Escape, "Tab": kVK_Tab,
        "Enter": kVK_Return, "Return": kVK_Return, "NumpadEnter": kVK_ANSI_KeypadEnter,
        "Backspace": kVK_Delete, "Delete": kVK_ForwardDelete, "Space": kVK_Space,
        "ArrowUp": kVK_UpArrow, "ArrowDown": kVK_DownArrow,
        "ArrowLeft": kVK_LeftArrow, "ArrowRight": kVK_RightArrow,
        "Home": kVK_Home, "End": kVK_End, "PageUp": kVK_PageUp, "PageDown": kVK_PageDown,
        // Modifiers
        "Fn": kVK_Function, "Function": kVK_Function,
        "MetaLeft": kVK_Command, "MetaRight": kVK_RightCommand,
        "ControlLeft": kVK_Control, "ControlRight": kVK_RightControl,
        "AltLeft": kVK_Option, "AltRight": kVK_RightOption,
        "ShiftLeft": kVK_Shift, "ShiftRight": kVK_RightShift,
        // Function keys
        "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4,
        "F5": kVK_F5, "F6": kVK_F6, "F7": kVK_F7, "F8": kVK_F8,
        "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12
    ]

    private static let exactMap: [String: UInt16] = {
        var map: [String: UInt16] = [:]
        map.reserveCapacity(ansiKeyEntries.count + exactSpecialMap.count)
        for entry in ansiKeyEntries {
            map[entry.code] = UInt16(entry.vk)
        }
        for (code, vk) in exactSpecialMap {
            map[code] = UInt16(vk)
        }
        return map
    }()

    private static let lowercasedMap: [String: UInt16] = {
        var map: [String: UInt16] = [
            "esc": UInt16(kVK_Escape), " ": UInt16(kVK_Space),
            "up": UInt16(kVK_UpArrow), "down": UInt16(kVK_DownArrow),
            "left": UInt16(kVK_LeftArrow), "right": UInt16(kVK_RightArrow),
            "cmd": UInt16(kVK_Command), "command": UInt16(kVK_Command), "meta": UInt16(kVK_Command),
            "ctrl": UInt16(kVK_Control), "control": UInt16(kVK_Control),
            "opt": UInt16(kVK_Option), "option": UInt16(kVK_Option), "alt": UInt16(kVK_Option),
            "shift": UInt16(kVK_Shift)
        ]
        for entry in ansiKeyEntries {
            map[String(entry.unshifted)] = UInt16(entry.vk)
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
        return asciiChordMap[character]
    }

    private static let asciiChordMap: [Character: (UInt16, KeyModifiers)] = {
        var m: [Character: (UInt16, KeyModifiers)] = [" ": (UInt16(kVK_Space), [])]
        m.reserveCapacity(1 + ansiKeyEntries.count * 2)
        for entry in ansiKeyEntries {
            let vk = UInt16(entry.vk)
            m[entry.unshifted] = (vk, [])
            m[entry.shifted] = (vk, [.shift])
        }
        return m
    }()
}

/// Injects mouse, smooth scroll, keyboard, and clipboard-preserving UTF-8 prompt events into macOS.
public final class InputInjector: InputHandler, @unchecked Sendable {
    private struct State {
        var targetBounds: CGRect
        var currentNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5)
        var leftButtonDown: Bool = false
        var rightButtonDown: Bool = false
        var middleButtonDown: Bool = false
        var scrollRemainderX: Double = 0
        var scrollRemainderY: Double = 0
        var pressedKeyModifiers: [UInt16: KeyModifiers] = [:]
        var lastClickTime: Date = .distantPast
        var lastClickPoint: CGPoint = .zero
        var lastClickButton: RemoteMouseButton = .left
        var clickStreak: Int64 = 0
        var recordedActions: [RecordedInputAction] = []
        var mockClipboard: String = "https://github.com/zju-SWJ/JustRemote"
        var mockClipboardImage: Data? = nil
        var internalClipboardChangeCounts: [Int] = []
    }

    public enum UnicodeTextToken: Sendable, Equatable {
        case unicode([UniChar])
        case returnKey
        case tabKey
    }

    public static let maxClipboardBytes: Int = 256 * 1024
    public static let maxClipboardImageBytes: Int = JustRemoteProtocol.maxClipboardImageBytes
    private static let multiClickIntervalSeconds: TimeInterval = 0.45
    private static let multiClickMaxDistancePoints: Double = 10.0

    public let isDryRun: Bool
    private let lock: OSAllocatedUnfairLock<State>
    private let promptTypeQueue = DispatchQueue(label: "com.sunwujie.justremote.prompt-type", qos: .userInteractive)
    private let passwordTypeQueue = DispatchQueue(label: "com.sunwujie.justremote.password-type", qos: .userInteractive)
    /// Isolated private HID state for Unicode text injection so physical CapsLock/modifier state cannot corrupt pasted text.
    private let unicodeEventSource = CGEventSource(stateID: .privateState)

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

    /// Accumulates fractional scroll deltas across continuous trackpad ticks so slow reading never stalls at 0.
    public static func accumulateScrollStep(delta: Double, remainder: inout Double) -> Int32 {
        let total = remainder + delta
        let step = Int32(clamping: Int(total.rounded(.towardZero)))
        remainder = total - Double(step)
        return step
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
        let (point, wheelX, wheelY) = lock.withLock { state -> (CGPoint, Int32, Int32) in
            if let nx, let ny {
                state.currentNormalized = CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
            }
            if phase == .began {
                state.scrollRemainderX = 0
                state.scrollRemainderY = 0
            }
            let stepX = Self.accumulateScrollStep(delta: clampedDX, remainder: &state.scrollRemainderX)
            let stepY = Self.accumulateScrollStep(delta: clampedDY, remainder: &state.scrollRemainderY)
            if phase == .ended || phase == .cancelled {
                state.scrollRemainderX = 0
                state.scrollRemainderY = 0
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
            return (global, stepX, stepY)
        }

        guard !isDryRun else { return }
        // Ensure cursor is positioned at target before scrolling so the right window receives wheel events.
        postMouseEvent(type: .mouseMoved, point: point, button: .left, clickCount: 0)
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
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: clampedDY)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: clampedDX)
            if phase != .none {
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.cgRawValue)
            }
            if momentumPhase != .none {
                event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase.cgRawValue)
            }
            event.post(tap: .cghidEventTap)
        }
    }

    /// Snapshot of currently held virtual key codes (including standalone modifiers), exposed for deterministic tests.
    public var pressedKeyCodesSnapshot: Set<UInt16> {
        lock.withLock { Set($0.pressedKeyModifiers.keys) }
    }

    /// Derives currently held `KeyModifiers` strictly from held standalone modifier key codes in `pressedKeyCodes`.
    public static func heldStandaloneModifiers(from pressedKeyCodes: Set<UInt16>) -> KeyModifiers {
        var mods: KeyModifiers = []
        for kc in pressedKeyCodes {
            switch Int(kc) {
            case kVK_Command, kVK_RightCommand: mods.insert(.command)
            case kVK_Control, kVK_RightControl: mods.insert(.control)
            case kVK_Option, kVK_RightOption: mods.insert(.option)
            case kVK_Shift, kVK_RightShift: mods.insert(.shift)
            default: break
            }
        }
        return mods
    }

    private static func modifierKeyCodes(for mods: KeyModifiers) -> [UInt16] {
        var result: [UInt16] = []
        if mods.contains(.command) { result.append(UInt16(kVK_Command)) }
        if mods.contains(.control) { result.append(UInt16(kVK_Control)) }
        if mods.contains(.option) { result.append(UInt16(kVK_Option)) }
        if mods.contains(.shift) { result.append(UInt16(kVK_Shift)) }
        return result
    }

    private func recordIfDryRun(_ action: RecordedInputAction) -> Bool {
        guard isDryRun else { return false }
        lock.withLock { $0.recordedActions.append(action) }
        return true
    }

    private func postKeyTap(keyCode: UInt16, modifiers: KeyModifiers = [], unicodeChar: Character? = nil) {
        postKeyEvent(keyCode: keyCode, keyDown: true, modifiers: modifiers, unicodeChar: unicodeChar)
        postKeyEvent(keyCode: keyCode, keyDown: false, modifiers: modifiers, unicodeChar: unicodeChar)
    }

    public func keyDown(code: String, modifiers: KeyModifiers = []) {
        guard let keyCode = KeyCodeMapper.virtualKeyCode(for: code) else { return }
        let heldKeys = lock.withLock { state -> Set<UInt16> in
            state.pressedKeyModifiers[keyCode] = modifiers
            if isDryRun {
                state.recordedActions.append(.keyDown(keyCode: keyCode, modifiers: modifiers))
            }
            return Set(state.pressedKeyModifiers.keys)
        }
        guard !isDryRun else { return }
        let dispatchMods = Self.isStandaloneModifierKeyCode(keyCode)
            ? modifiers
            : modifiers.union(Self.heldStandaloneModifiers(from: heldKeys))
        // Serialize on `promptTypeQueue` so keystrokes never overtake an in-flight multi-chunk `injectPrompt`.
        promptTypeQueue.async { [weak self] in
            self?.postKeyEvent(keyCode: keyCode, keyDown: true, modifiers: dispatchMods, pressedKeyCodes: heldKeys)
        }
    }

    public func keyUp(code: String, modifiers: KeyModifiers = []) {
        guard let keyCode = KeyCodeMapper.virtualKeyCode(for: code) else { return }
        let remainingKeys = lock.withLock { state -> Set<UInt16> in
            state.pressedKeyModifiers.removeValue(forKey: keyCode)
            if isDryRun {
                state.recordedActions.append(.keyUp(keyCode: keyCode, modifiers: modifiers))
            }
            return Set(state.pressedKeyModifiers.keys)
        }
        guard !isDryRun else { return }
        let dispatchMods = Self.isStandaloneModifierKeyCode(keyCode)
            ? modifiers
            : modifiers.union(Self.heldStandaloneModifiers(from: remainingKeys))
        promptTypeQueue.async { [weak self] in
            self?.postKeyEvent(keyCode: keyCode, keyDown: false, modifiers: dispatchMods, pressedKeyCodes: remainingKeys)
        }
    }

    public func keyCombo(code: String, modifiers: KeyModifiers = []) {
        guard let keyCode = KeyCodeMapper.virtualKeyCode(for: code) else { return }
        guard !recordIfDryRun(.keyCombo(keyCode: keyCode, modifiers: modifiers)) else { return }
        let isStandaloneMod = Self.isStandaloneModifierKeyCode(keyCode)
        // Serialize on `promptTypeQueue` so Backspace/Enter/shortcuts stay strictly FIFO with `injectPrompt`.
        promptTypeQueue.async { [weak self] in
            guard let self else { return }
            self.postKeyEvent(keyCode: keyCode, keyDown: true, modifiers: modifiers)
            if isStandaloneMod {
                usleep(35_000)
            }
            self.postKeyEvent(keyCode: keyCode, keyDown: false, modifiers: modifiers)
        }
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
            let keys = Array(state.pressedKeyModifiers.keys).sorted()
            let mods = state.pressedKeyModifiers.values.reduce(KeyModifiers()) { $0.union($1) }
            state.pressedKeyModifiers.removeAll()
            state.scrollRemainderX = 0
            state.scrollRemainderY = 0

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
        let extraModCodes = Self.modifierKeyCodes(for: modsToRelease).filter { !keysToRelease.contains($0) }
        if !keysToRelease.isEmpty || !extraModCodes.isEmpty {
            promptTypeQueue.async { [weak self] in
                guard let self else { return }
                for kc in keysToRelease {
                    self.postKeyEvent(keyCode: kc, keyDown: false, modifiers: [])
                }
                for modCode in extraModCodes {
                    self.postKeyEvent(keyCode: modCode, keyDown: false, modifiers: [])
                }
            }
        }
    }

    /// Splits UTF-8 text into safe `CGEventKeyboardSetUnicodeString` chunks (`<= 16` UTF-16 code units,
    /// well under macOS's 20-unit hardware event limit, never splitting UTF-16 surrogate pairs) while mapping
    /// newlines and tabs to native hardware keys.
    public static func splitIntoUnicodeTokens(_ text: String, maxUTF16Units: Int = 18) -> [UnicodeTextToken] {
        let limit = max(2, min(20, maxUTF16Units))
        var tokens: [UnicodeTextToken] = []
        var current: [UniChar] = []
        current.reserveCapacity(limit)

        func flushCurrent() {
            if !current.isEmpty {
                tokens.append(.unicode(current))
                current.removeAll(keepingCapacity: true)
            }
        }

        for ch in text {
            if ch == "\n" || ch == "\r" || ch == "\r\n" {
                flushCurrent()
                tokens.append(.returnKey)
                continue
            }
            if ch == "\t" {
                flushCurrent()
                tokens.append(.tabKey)
                continue
            }

            let units = Array(String(ch).utf16)
            guard !units.isEmpty else { continue }
            if units.count <= limit {
                if current.count + units.count > limit {
                    flushCurrent()
                }
                current.append(contentsOf: units)
            } else {
                // Rare long grapheme (e.g. multi-person ZWJ emoji): split on scalar boundaries without breaking surrogate pairs.
                for scalar in ch.unicodeScalars {
                    let sUnits = Array(String(scalar).utf16)
                    if current.count + sUnits.count > limit {
                        flushCurrent()
                    }
                    current.append(contentsOf: sUnits)
                }
            }
        }
        flushCurrent()
        return tokens
    }

    /// Injects UTF-8 text directly via serialized `CGEventKeyboardSetUnicodeString` without EVER touching `NSPasteboard`.
    /// This completely prevents both Apple Universal Clipboard and third-party cross-device clipboard tools
    /// (such as macOS WeChat Keyboard) from echoing typed/dictated text back to the user's iPhone.
    public func injectPrompt(
        text: String,
        submit: Bool,
        deleteCount: Int = 0,
        onComplete: (@Sendable () -> Void)? = nil
    ) {
        let clampedDeletes = max(0, min(512, deleteCount))
        guard clampedDeletes > 0 || !text.isEmpty || submit else {
            onComplete?()
            return
        }

        // Fast path: single printable ASCII character without submit or deletes -> direct native CGEvent keycode tap (~0.2ms, zero clipboard mutation!)
        // Dispatched onto `promptTypeQueue` to preserve strict FIFO ordering behind any in-flight multi-char prompt.
        if clampedDeletes == 0, !submit, text.count == 1, let ch = text.first, let chord = KeyCodeMapper.asciiKeyChord(for: ch) {
            if recordIfDryRun(.keyCombo(keyCode: chord.keyCode, modifiers: chord.modifiers)) {
                onComplete?()
                return
            }
            promptTypeQueue.async { [weak self] in
                guard let self else { return }
                self.postKeyTap(keyCode: chord.keyCode, modifiers: chord.modifiers, unicodeChar: ch)
                onComplete?()
            }
            return
        }

        let dryAction: RecordedInputAction = clampedDeletes > 0
            ? .promptDiff(deleteCount: clampedDeletes, text: text, submit: submit)
            : .promptInject(text: text, submit: submit)
        if recordIfDryRun(dryAction) {
            onComplete?()
            return
        }

        let tokens = Self.splitIntoUnicodeTokens(text)
        promptTypeQueue.async { [weak self] in
            guard let self else { return }
            if clampedDeletes > 0 {
                for idx in 0..<clampedDeletes {
                    self.postKeyTap(keyCode: UInt16(kVK_Delete))
                    if idx + 1 < clampedDeletes || !tokens.isEmpty || submit {
                        usleep(3_000)
                    }
                }
                if !tokens.isEmpty {
                    usleep(12_000)
                }
            }

            for (idx, token) in tokens.enumerated() {
                switch token {
                case .unicode(let units):
                    self.postUnicodeChunk(units)
                    if idx + 1 < tokens.count {
                        usleep(3_500)
                    }
                case .returnKey:
                    // Use Shift+Return for embedded newlines so multi-paragraph dictated/polished text
                    // inserts a line break instead of prematurely submitting chat apps (WeChat, Slack, Antigravity).
                    self.postKeyTap(keyCode: UInt16(kVK_Return), modifiers: .shift)
                    usleep(6_000)
                case .tabKey:
                    self.postKeyTap(keyCode: UInt16(kVK_Tab))
                    usleep(4_000)
                }
            }

            if submit {
                usleep(15_000)
                self.postKeyTap(keyCode: UInt16(kVK_Return))
            }
            onComplete?()
        }
    }

    /// Directly types a password character-by-character via native `CGEvent` keystrokes (~10ms pacing).
    /// STRICTLY NEVER touches `NSPasteboard` and NEVER logs the password — works on macOS Lock Screen, `sudo`, and secure password sheets!
    public func typePassword(_ password: String, submit: Bool) {
        guard !password.isEmpty else { return }
        guard !recordIfDryRun(.typePassword(length: password.count, submit: submit)) else { return }

        passwordTypeQueue.async { [weak self] in
            guard let self else { return }
            for ch in password {
                if let chord = KeyCodeMapper.asciiKeyChord(for: ch) {
                    self.postKeyTap(keyCode: chord.keyCode, modifiers: chord.modifiers, unicodeChar: ch)
                } else {
                    self.postKeyTap(keyCode: 0, unicodeChar: ch)
                }
                usleep(10_000) // ~10ms pacing for macOS Lock Screen & secure input fields
            }
            if submit {
                usleep(12_000)
                self.postKeyTap(keyCode: UInt16(kVK_Return))
            }
        }
    }

    /// Dry-run clipboard snapshot for deterministic unit tests (never reads real `NSPasteboard`).
    public var mockClipboard: String? {
        lock.withLock { $0.mockClipboard }
    }

    /// Writes UTF-8 text to macOS pasteboard, records its `changeCount` so the Mac→iPhone clipboard watcher
    /// never echoes it back, and optionally posts `⌘V` immediately at the focused Mac cursor.
    public func writeClipboard(_ text: String, paste: Bool = false) async {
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
            pb.prepareForNewContents(with: .currentHostOnly)
            pb.setString(capped, forType: .string)
            self.recordInternalClipboardChangeCount(pb.changeCount)
            if paste {
                self.promptTypeQueue.async { [weak self] in
                    self?.postKeyTap(keyCode: UInt16(kVK_ANSI_V), modifiers: .command)
                }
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
            pb.prepareForNewContents(with: .currentHostOnly)
            let ok = pb.setData(pngData, forType: .png)
            self.recordInternalClipboardChangeCount(pb.changeCount)
            if ok && paste {
                self.promptTypeQueue.async { [weak self] in
                    self?.postKeyTap(keyCode: UInt16(kVK_ANSI_V), modifiers: .command)
                }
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
        let heldMods = lock.withLock { Self.heldStandaloneModifiers(from: Set($0.pressedKeyModifiers.keys)) }
        if !heldMods.isEmpty {
            event.flags.insert(heldMods.cgEventFlags)
        }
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

    /// Returns the macOS `CGEventFlags` bit for standalone modifier / `Fn` keys that real keyboards emit as `.flagsChanged`.
    public static func standaloneModifierFlag(for keyCode: UInt16) -> CGEventFlags? {
        switch Int(keyCode) {
        case kVK_Function: return .maskSecondaryFn
        case kVK_Command, kVK_RightCommand: return .maskCommand
        case kVK_Option, kVK_RightOption: return .maskAlternate
        case kVK_Control, kVK_RightControl: return .maskControl
        case kVK_Shift, kVK_RightShift: return .maskShift
        default: return nil
        }
    }

    public static func isStandaloneModifierKeyCode(_ keyCode: UInt16) -> Bool {
        standaloneModifierFlag(for: keyCode) != nil
    }

    /// Computes exact `CGEventFlags` for a standalone modifier `.flagsChanged` event, merging any other held modifiers.
    public static func standaloneModifierFlags(
        forKeyCode keyCode: UInt16,
        keyDown: Bool,
        otherModifiers: KeyModifiers = [],
        pressedKeyCodes: Set<UInt16> = []
    ) -> CGEventFlags {
        var flags = otherModifiers.cgEventFlags
        for heldCode in pressedKeyCodes where heldCode != keyCode {
            if let heldFlag = standaloneModifierFlag(for: heldCode) {
                flags.insert(heldFlag)
            }
        }
        if let selfFlag = standaloneModifierFlag(for: keyCode) {
            if keyDown {
                flags.insert(selfFlag)
            } else if !pressedKeyCodes.contains(where: { $0 != keyCode && standaloneModifierFlag(for: $0) == selfFlag }) {
                flags.remove(selfFlag)
            }
        }
        return flags
    }

    public static func effectiveCGEventFlags(forKeyCode keyCode: UInt16, modifiers: KeyModifiers) -> CGEventFlags {
        var flags = modifiers.cgEventFlags
        if secondaryFnKeyCodes.contains(keyCode) {
            flags.insert(.maskSecondaryFn)
        }
        return flags
    }

    private func postUnicodeChunk(_ units: [UniChar]) {
        guard !units.isEmpty else { return }
        var buffer = units
        if let down = CGEvent(keyboardEventSource: unicodeEventSource, virtualKey: 0, keyDown: true) {
            down.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
            down.flags = []
            down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: &buffer)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: unicodeEventSource, virtualKey: 0, keyDown: false) {
            up.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
            up.flags = []
            up.post(tap: .cghidEventTap)
        }
    }

    public static func makeKeyEvent(
        keyCode: UInt16,
        keyDown: Bool,
        modifiers: KeyModifiers = [],
        pressedKeyCodes: Set<UInt16> = [],
        unicodeChar: Character? = nil
    ) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) else {
            return nil
        }
        event.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
        if isStandaloneModifierKeyCode(keyCode) {
            event.type = .flagsChanged
            event.flags = standaloneModifierFlags(
                forKeyCode: keyCode,
                keyDown: keyDown,
                otherModifiers: modifiers,
                pressedKeyCodes: pressedKeyCodes
            )
        } else {
            event.flags = effectiveCGEventFlags(forKeyCode: keyCode, modifiers: modifiers)
            if let unicodeChar {
                var utf16 = Array(String(unicodeChar).utf16)
                if !utf16.isEmpty {
                    event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                }
            }
        }
        return event
    }

    private func postKeyEvent(
        keyCode: UInt16,
        keyDown: Bool,
        modifiers: KeyModifiers,
        pressedKeyCodes: Set<UInt16> = [],
        unicodeChar: Character? = nil
    ) {
        Self.makeKeyEvent(
            keyCode: keyCode,
            keyDown: keyDown,
            modifiers: modifiers,
            pressedKeyCodes: pressedKeyCodes,
            unicodeChar: unicodeChar
        )?.post(tap: .cghidEventTap)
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
