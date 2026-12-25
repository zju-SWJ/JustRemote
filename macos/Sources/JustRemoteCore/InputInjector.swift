import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import os

public enum RemoteMouseButton: String, Sendable, Codable, Equatable, CaseIterable {
    case left, right, middle

    var cgButton: CGMouseButton {
        switch self {
        case .left: return .left
        case .right: return .right
        case .middle: return .center
        }
    }

    var downEventType: CGEventType {
        switch self {
        case .left: return .leftMouseDown
        case .right: return .rightMouseDown
        case .middle: return .otherMouseDown
        }
    }

    var upEventType: CGEventType {
        switch self {
        case .left: return .leftMouseUp
        case .right: return .rightMouseUp
        case .middle: return .otherMouseUp
        }
    }

    var dragEventType: CGEventType {
        switch self {
        case .left: return .leftMouseDragged
        case .right: return .rightMouseDragged
        case .middle: return .otherMouseDragged
        }
    }
}

public struct KeyModifiers: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let control = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let shift = KeyModifiers(rawValue: 1 << 3)

    static let mapping: [(mod: KeyModifiers, flag: CGEventFlags, keyCodes: [Int])] = [
        (.command, .maskCommand, [kVK_Command, kVK_RightCommand]),
        (.control, .maskControl, [kVK_Control, kVK_RightControl]),
        (.option, .maskAlternate, [kVK_Option, kVK_RightOption]),
        (.shift, .maskShift, [kVK_Shift, kVK_RightShift])
    ]

    public var cgEventFlags: CGEventFlags {
        Self.mapping.reduce(into: CGEventFlags()) { if contains($1.mod) { $0.insert($1.flag) } }
    }

    public static func from(names: [String]) -> KeyModifiers {
        var result: KeyModifiers = []
        for name in names {
            switch name.lowercased() {
            case "cmd", "command", "meta", "super": result.insert(.command)
            case "ctrl", "control": result.insert(.control)
            case "opt", "option", "alt": result.insert(.option)
            case "shift": result.insert(.shift)
            default: break
            }
        }
        return result
    }
}

public enum RemoteScrollPhase: String, Sendable, Codable, Equatable {
    case none, mayBegin, began, changed, ended, cancelled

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
    case none, begin, `continue`, end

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
    case arrow, ibeam, pointer, crosshair, resizeEW, resizeNS, grab, grabbing
}

/// Detects the current macOS system cursor shape (`NSCursor.currentSystem`) for 120Hz decoupled cursor sync.
@MainActor
public enum SystemCursorDetector {
    private static let table: [(cursor: NSCursor, shape: CursorShape, tiffHash: Int?)] = {
        let pairs: [(NSCursor, CursorShape)] = [
            (.arrow, .arrow), (.iBeam, .ibeam), (.pointingHand, .pointer), (.crosshair, .crosshair),
            (.resizeLeftRight, .resizeEW), (.resizeUpDown, .resizeNS), (.openHand, .grab), (.closedHand, .grabbing)
        ]
        return pairs.map { ($0.0, $0.1, $0.0.image.tiffRepresentation?.hashValue) }
    }()

    public static func currentShape() -> CursorShape {
        guard let current = NSCursor.currentSystem else { return .arrow }
        if let exact = table.first(where: { $0.cursor == current }) { return exact.shape }
        if let hash = current.image.tiffRepresentation?.hashValue,
           let match = table.first(where: { $0.tiffHash == hash }) { return match.shape }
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
    private let lock = OSAllocatedUnfairLock(initialState: (assertionID: IOPMAssertionID(0), active: false))
    private let reason: String

    public init(reason: String = "JustRemote active remote control session") { self.reason = reason }
    deinit { deactivate() }
    public var isActive: Bool { lock.withLock { $0.active } }

    @discardableResult
    public func activate() -> Bool {
        lock.withLock { s in
            if s.active { return true }
            var id: IOPMAssertionID = 0
            guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id) == kIOReturnSuccess else {
                return false
            }
            s.assertionID = id; s.active = true
            return true
        }
    }

    public func deactivate() {
        let id = lock.withLock { s -> IOPMAssertionID? in
            guard s.active else { return nil }
            defer { s.assertionID = 0; s.active = false }
            return s.assertionID
        }
        if let id { IOPMAssertionRelease(id) }
    }

    @discardableResult
    public static func wakeDisplay() -> Bool {
        var id: IOPMAssertionID = 0
        return IOPMAssertionDeclareUserActivity("JustRemote wake display" as CFString, kIOPMUserActiveLocal, &id) == kIOReturnSuccess
    }
}

/// Maps JS key codes / key names to macOS virtual key codes (HIToolbox).
public enum KeyCodeMapper {
    public static func virtualKeyCode(for code: String) -> UInt16? {
        exactMap[code] ?? lowercasedMap[code.lowercased()]
    }

    public static func asciiKeyChord(for character: Character) -> (keyCode: UInt16, modifiers: KeyModifiers)? {
        guard character.isASCII, let scalar = character.asciiValue, (0x20...0x7E).contains(scalar) else { return nil }
        return asciiChordMap[character]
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
        "Escape": kVK_Escape, "Tab": kVK_Tab,
        "Enter": kVK_Return, "Return": kVK_Return, "NumpadEnter": kVK_ANSI_KeypadEnter,
        "Backspace": kVK_Delete, "Delete": kVK_ForwardDelete, "Space": kVK_Space,
        "ArrowUp": kVK_UpArrow, "ArrowDown": kVK_DownArrow, "ArrowLeft": kVK_LeftArrow, "ArrowRight": kVK_RightArrow,
        "Home": kVK_Home, "End": kVK_End, "PageUp": kVK_PageUp, "PageDown": kVK_PageDown,
        "Fn": kVK_Function, "Function": kVK_Function,
        "MetaLeft": kVK_Command, "MetaRight": kVK_RightCommand,
        "ControlLeft": kVK_Control, "ControlRight": kVK_RightControl,
        "AltLeft": kVK_Option, "AltRight": kVK_RightOption,
        "ShiftLeft": kVK_Shift, "ShiftRight": kVK_RightShift,
        "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4, "F5": kVK_F5, "F6": kVK_F6,
        "F7": kVK_F7, "F8": kVK_F8, "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12
    ]

    private static let exactMap: [String: UInt16] = {
        var map = exactSpecialMap.mapValues(UInt16.init)
        for e in ansiKeyEntries { map[e.code] = UInt16(e.vk) }
        return map
    }()

    private static let lowercasedMap: [String: UInt16] = {
        var map: [String: UInt16] = [
            "esc": UInt16(kVK_Escape), " ": UInt16(kVK_Space),
            "up": UInt16(kVK_UpArrow), "down": UInt16(kVK_DownArrow), "left": UInt16(kVK_LeftArrow), "right": UInt16(kVK_RightArrow),
            "cmd": UInt16(kVK_Command), "command": UInt16(kVK_Command), "meta": UInt16(kVK_Command),
            "ctrl": UInt16(kVK_Control), "control": UInt16(kVK_Control),
            "opt": UInt16(kVK_Option), "option": UInt16(kVK_Option), "alt": UInt16(kVK_Option),
            "shift": UInt16(kVK_Shift)
        ]
        for e in ansiKeyEntries { map[String(e.unshifted)] = UInt16(e.vk) }
        for (k, v) in exactMap { map[k.lowercased()] = v }
        return map
    }()

    private static let asciiChordMap: [Character: (UInt16, KeyModifiers)] = {
        var m: [Character: (UInt16, KeyModifiers)] = [" ": (UInt16(kVK_Space), [])]
        for e in ansiKeyEntries {
            m[e.unshifted] = (UInt16(e.vk), [])
            m[e.shifted] = (UInt16(e.vk), [.shift])
        }
        return m
    }()
}

/// Injects mouse, smooth scroll, keyboard, and clipboard-free UTF-8 prompt/password events into macOS.
public final class InputInjector: InputHandler, @unchecked Sendable {
    private struct State {
        var targetBounds: CGRect
        var currentNormalized = CGPoint(x: 0.5, y: 0.5)
        var pressedButtons: Set<RemoteMouseButton> = []
        var scrollRemainderX: Double = 0
        var scrollRemainderY: Double = 0
        var pressedKeyModifiers: [UInt16: KeyModifiers] = [:]
        var lastClickTime: Date = .distantPast
        var lastClickPoint: CGPoint = .zero
        var lastClickButton: RemoteMouseButton = .left
        var clickStreak: Int64 = 0
        var recordedActions: [RecordedInputAction] = []
        var mockClipboard: String = "https://github.com/zju-SWJ/JustRemote"
        var mockClipboardImage: Data?
        var internalClipboardChangeCounts: [Int] = []

        mutating func resolvePoint(nx: Double?, ny: Double?, dx: Double? = nil, dy: Double? = nil) -> CGPoint {
            let x = (nx != nil && ny != nil) ? nx! : (Double(currentNormalized.x) + (dx ?? 0))
            let y = (nx != nil && ny != nil) ? ny! : (Double(currentNormalized.y) + (dy ?? 0))
            currentNormalized = CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
            return InputInjector.mapNormalizedToGlobal(nx: Double(currentNormalized.x), ny: Double(currentNormalized.y), bounds: targetBounds)
        }

        mutating func nextClickStreak(button: RemoteMouseButton, point: CGPoint, explicitCount: Int = 1) -> Int64 {
            let now = Date()
            let streak: Int64
            if explicitCount > 1 {
                streak = Int64(explicitCount)
            } else if button == lastClickButton,
                      now.timeIntervalSince(lastClickTime) <= InputInjector.multiClickIntervalSeconds,
                      hypot(point.x - lastClickPoint.x, point.y - lastClickPoint.y) <= InputInjector.multiClickMaxDistancePoints {
                streak = (clickStreak >= 3) ? 1 : (clickStreak + 1)
            } else {
                streak = 1
            }
            clickStreak = streak; lastClickTime = now; lastClickPoint = point; lastClickButton = button
            return streak
        }
    }

    public enum UnicodeTextToken: Sendable, Equatable {
        case unicode([UniChar]), returnKey, tabKey
    }

    public static let maxClipboardBytes: Int = 256 * 1024
    public static let maxClipboardImageBytes: Int = JustRemoteProtocol.maxClipboardImageBytes
    /// Reads the user's live macOS System Settings double-click interval (falls back to 0.5s if headless).
    private static var multiClickIntervalSeconds: TimeInterval {
        let sys = NSEvent.doubleClickInterval
        return (sys > 0.1 && sys < 2.0) ? sys : 0.5
    }
    private static let multiClickMaxDistancePoints: Double = 10.0
    private static let hidEventPaceUs: useconds_t = 4_000
    private static let hidPhaseSettleUs: useconds_t = 12_000

    public let isDryRun: Bool
    private let lock: OSAllocatedUnfairLock<State>
    private let keyQueue = DispatchQueue(label: "com.sunwujie.justremote.input-keys", qos: .userInteractive)
    private let unicodeEventSource = CGEventSource(stateID: .privateState)

    public init(targetBounds: CGRect = JustRemoteProtocol.fallbackDisplayBounds, isDryRun: Bool = false) {
        self.isDryRun = isDryRun
        self.lock = OSAllocatedUnfairLock(initialState: State(targetBounds: targetBounds))
    }

    public func updateTargetBounds(_ bounds: CGRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        lock.withLock { $0.targetBounds = bounds }
    }

    public var targetBounds: CGRect { lock.withLock { $0.targetBounds } }
    public var currentNormalizedCursor: CGPoint { lock.withLock { $0.currentNormalized } }
    public var recordedActions: [RecordedInputAction] { lock.withLock { $0.recordedActions } }
    public var pressedKeyCodesSnapshot: Set<UInt16> { lock.withLock { Set($0.pressedKeyModifiers.keys) } }
    public var mockClipboard: String? { lock.withLock { $0.mockClipboard } }
    public func readMockClipboardImage() -> Data? { lock.withLock { $0.mockClipboardImage } }
    public func clearRecordedActions() { lock.withLock { $0.recordedActions.removeAll() } }

    public static func mapNormalizedToGlobal(nx: Double, ny: Double, bounds: CGRect) -> CGPoint {
        CGPoint(
            x: bounds.origin.x + min(max(nx, 0), 1) * max(0, bounds.width - 1),
            y: bounds.origin.y + min(max(ny, 0), 1) * max(0, bounds.height - 1)
        )
    }

    public func moveMouse(nx: Double? = nil, ny: Double? = nil, dx: Double? = nil, dy: Double? = nil) {
        let (point, dragButton) = lock.withLock { s -> (CGPoint, RemoteMouseButton?) in
            let pt = s.resolvePoint(nx: nx, ny: ny, dx: dx, dy: dy)
            let btn = RemoteMouseButton.allCases.first { s.pressedButtons.contains($0) }
            if isDryRun { s.recordedActions.append(.mouseMove(x: pt.x, y: pt.y, dragging: btn != nil)) }
            return (pt, btn)
        }
        guard !isDryRun else { return }
        postMouseEvent(type: dragButton?.dragEventType ?? .mouseMoved, point: point, button: dragButton?.cgButton ?? .left, clickCount: 0)
    }

    public func mouseDown(button: RemoteMouseButton = .left, nx: Double? = nil, ny: Double? = nil) {
        let (point, clickCount) = lock.withLock { s -> (CGPoint, Int64) in
            let pt = s.resolvePoint(nx: nx, ny: ny)
            let streak = s.nextClickStreak(button: button, point: pt)
            s.pressedButtons.insert(button)
            if isDryRun { s.recordedActions.append(.mouseDown(button: button, x: pt.x, y: pt.y, clickState: Int(streak))) }
            return (pt, streak)
        }
        guard !isDryRun else { return }
        postMouseEvent(type: button.downEventType, point: point, button: button.cgButton, clickCount: clickCount)
    }

    public func mouseUp(button: RemoteMouseButton = .left, nx: Double? = nil, ny: Double? = nil) {
        let (point, clickCount) = lock.withLock { s -> (CGPoint, Int64) in
            let pt = s.resolvePoint(nx: nx, ny: ny)
            s.pressedButtons.remove(button)
            let state = max(1, s.clickStreak)
            if isDryRun { s.recordedActions.append(.mouseUp(button: button, x: pt.x, y: pt.y, clickState: Int(state))) }
            return (pt, state)
        }
        guard !isDryRun else { return }
        postMouseEvent(type: button.upEventType, point: point, button: button.cgButton, clickCount: clickCount)
    }

    public func click(button: RemoteMouseButton = .left, nx: Double? = nil, ny: Double? = nil, clickCount: Int = 1) {
        let count = max(1, min(clickCount, 3))
        let (point, streak) = lock.withLock { s -> (CGPoint, Int64) in
            let pt = s.resolvePoint(nx: nx, ny: ny)
            let st = s.nextClickStreak(button: button, point: pt, explicitCount: count)
            if isDryRun { s.recordedActions.append(.click(button: button, x: pt.x, y: pt.y, count: count, clickState: Int(st))) }
            return (pt, st)
        }
        guard !isDryRun else { return }
        let range = count > 1 ? 1...Int64(count) : streak...streak
        for c in range {
            postMouseEvent(type: button.downEventType, point: point, button: button.cgButton, clickCount: c)
            postMouseEvent(type: button.upEventType, point: point, button: button.cgButton, clickCount: c)
        }
    }

    public static func accumulateScrollStep(delta: Double, remainder: inout Double) -> Int32 {
        let total = remainder + delta
        let step = Int32(clamping: Int(total.rounded(.towardZero)))
        remainder = total - Double(step)
        return step
    }

    public func scroll(dx: Double, dy: Double, nx: Double? = nil, ny: Double? = nil, phase: RemoteScrollPhase = .none, momentumPhase: RemoteMomentumScrollPhase = .none) {
        let cDX = min(max(dx, -2400), 2400), cDY = min(max(dy, -2400), 2400)
        let (point, wheelX, wheelY) = lock.withLock { s -> (CGPoint, Int32, Int32) in
            let pt = s.resolvePoint(nx: nx, ny: ny)
            if phase == .began { s.scrollRemainderX = 0; s.scrollRemainderY = 0 }
            let sx = Self.accumulateScrollStep(delta: cDX, remainder: &s.scrollRemainderX)
            let sy = Self.accumulateScrollStep(delta: cDY, remainder: &s.scrollRemainderY)
            if phase == .ended || phase == .cancelled { s.scrollRemainderX = 0; s.scrollRemainderY = 0 }
            if isDryRun { s.recordedActions.append(.scroll(dx: cDX, dy: cDY, x: pt.x, y: pt.y, phase: phase, momentumPhase: momentumPhase)) }
            return (pt, sx, sy)
        }
        guard !isDryRun else { return }
        postMouseEvent(type: .mouseMoved, point: point, button: .left, clickCount: 0)
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: wheelY, wheel2: wheelX, wheel3: 0) else { return }
        event.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: cDY)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: cDX)
        if phase != .none { event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.cgRawValue) }
        if momentumPhase != .none { event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase.cgRawValue) }
        event.post(tap: .cghidEventTap)
    }

    public static func heldStandaloneModifiers(from pressedKeyCodes: Set<UInt16>) -> KeyModifiers {
        KeyModifiers.mapping.reduce(into: KeyModifiers()) { mods, entry in
            if entry.keyCodes.contains(where: { pressedKeyCodes.contains(UInt16($0)) }) { mods.insert(entry.mod) }
        }
    }

    private static func modifierKeyCodes(for mods: KeyModifiers) -> [UInt16] {
        KeyModifiers.mapping.compactMap { mods.contains($0.mod) ? UInt16($0.keyCodes[0]) : nil }
    }

    public func keyDown(code: String, modifiers: KeyModifiers = []) { postKey(code: code, down: true, modifiers: modifiers) }
    public func keyUp(code: String, modifiers: KeyModifiers = []) { postKey(code: code, down: false, modifiers: modifiers) }

    private func postKey(code: String, down: Bool, modifiers: KeyModifiers) {
        guard let keyCode = KeyCodeMapper.virtualKeyCode(for: code) else { return }
        let heldKeys = lock.withLock { s -> Set<UInt16> in
            if down { s.pressedKeyModifiers[keyCode] = modifiers } else { s.pressedKeyModifiers.removeValue(forKey: keyCode) }
            if isDryRun { s.recordedActions.append(down ? .keyDown(keyCode: keyCode, modifiers: modifiers) : .keyUp(keyCode: keyCode, modifiers: modifiers)) }
            return Set(s.pressedKeyModifiers.keys)
        }
        guard !isDryRun else { return }
        let mods = Self.isStandaloneModifierKeyCode(keyCode) ? modifiers : modifiers.union(Self.heldStandaloneModifiers(from: heldKeys))
        keyQueue.async { [weak self] in
            self?.postKeyEvent(keyCode: keyCode, keyDown: down, modifiers: mods, pressedKeyCodes: heldKeys)
        }
    }

    public func keyCombo(code: String, modifiers: KeyModifiers = []) {
        guard let keyCode = KeyCodeMapper.virtualKeyCode(for: code) else { return }
        guard !recordIfDryRun(.keyCombo(keyCode: keyCode, modifiers: modifiers)) else { return }
        let isStandalone = Self.isStandaloneModifierKeyCode(keyCode)
        keyQueue.async { [weak self] in
            self?.postKeyEvent(keyCode: keyCode, keyDown: true, modifiers: modifiers)
            if isStandalone { usleep(Self.hidPhaseSettleUs * 3) }
            self?.postKeyEvent(keyCode: keyCode, keyDown: false, modifiers: modifiers)
        }
    }

    public func releaseAllInputs() {
        let (point, buttons, keys, extraMods) = lock.withLock { s -> (CGPoint, [RemoteMouseButton], [UInt16], [UInt16]) in
            let pt = Self.mapNormalizedToGlobal(nx: Double(s.currentNormalized.x), ny: Double(s.currentNormalized.y), bounds: s.targetBounds)
            let btns = RemoteMouseButton.allCases.filter { s.pressedButtons.remove($0) != nil }
            let ks = Array(s.pressedKeyModifiers.keys).sorted()
            let mods = s.pressedKeyModifiers.values.reduce(KeyModifiers()) { $0.union($1) }
            let extras = Self.modifierKeyCodes(for: mods).filter { !ks.contains($0) }
            s.pressedKeyModifiers.removeAll(); s.scrollRemainderX = 0; s.scrollRemainderY = 0
            if isDryRun {
                btns.forEach { s.recordedActions.append(.mouseUp(button: $0, x: pt.x, y: pt.y, clickState: 1)) }
                (ks + extras).forEach { s.recordedActions.append(.keyUp(keyCode: $0, modifiers: [])) }
            }
            return (pt, btns, ks, extras)
        }
        guard !isDryRun else { return }
        buttons.forEach { postMouseEvent(type: $0.upEventType, point: point, button: $0.cgButton, clickCount: 1) }
        let allKeys = keys + extraMods
        if !allKeys.isEmpty {
            keyQueue.async { [weak self] in allKeys.forEach { self?.postKeyEvent(keyCode: $0, keyDown: false, modifiers: []) } }
        }
    }

    public static func splitIntoUnicodeTokens(_ text: String, maxUTF16Units: Int = 18) -> [UnicodeTextToken] {
        let limit = max(2, min(20, maxUTF16Units))
        var tokens: [UnicodeTextToken] = []
        var current: [UniChar] = []
        func flush() { if !current.isEmpty { tokens.append(.unicode(current)); current.removeAll(keepingCapacity: true) } }
        func appendUnits(_ units: [UniChar]) {
            if current.count + units.count > limit { flush() }
            current.append(contentsOf: units)
        }
        for ch in text {
            if ch == "\n" || ch == "\r" || ch == "\r\n" { flush(); tokens.append(.returnKey); continue }
            if ch == "\t" { flush(); tokens.append(.tabKey); continue }
            let units = Array(String(ch).utf16)
            if units.count <= limit { appendUnits(units) }
            else { ch.unicodeScalars.forEach { appendUnits(Array(String($0).utf16)) } }
        }
        flush()
        return tokens
    }

    public func injectPrompt(text: String, submit: Bool, deleteCount: Int = 0, onComplete: (@Sendable () -> Void)? = nil) {
        let deletes = max(0, min(512, deleteCount))
        guard deletes > 0 || !text.isEmpty || submit else { onComplete?(); return }

        if deletes == 0, !submit, text.count == 1, let ch = text.first, let chord = KeyCodeMapper.asciiKeyChord(for: ch) {
            if recordIfDryRun(.keyCombo(keyCode: chord.keyCode, modifiers: chord.modifiers)) { onComplete?(); return }
            keyQueue.async { [weak self] in self?.postKeyTap(keyCode: chord.keyCode, modifiers: chord.modifiers, unicodeChar: ch); onComplete?() }
            return
        }
        if recordIfDryRun(deletes > 0 ? .promptDiff(deleteCount: deletes, text: text, submit: submit) : .promptInject(text: text, submit: submit)) {
            onComplete?(); return
        }

        let tokens = Self.splitIntoUnicodeTokens(text)
        keyQueue.async { [weak self] in
            guard let self else { return }
            for idx in 0..<deletes {
                self.postKeyTap(keyCode: UInt16(kVK_Delete))
                if idx + 1 < deletes || !tokens.isEmpty || submit { usleep(Self.hidEventPaceUs) }
            }
            if deletes > 0 && !tokens.isEmpty { usleep(Self.hidPhaseSettleUs) }
            for (idx, token) in tokens.enumerated() {
                switch token {
                case .unicode(let units):
                    self.postUnicodeChunk(units)
                    if idx + 1 < tokens.count { usleep(Self.hidEventPaceUs) }
                case .returnKey:
                    self.postKeyTap(keyCode: UInt16(kVK_Return), modifiers: .shift); usleep(Self.hidEventPaceUs)
                case .tabKey:
                    self.postKeyTap(keyCode: UInt16(kVK_Tab)); usleep(Self.hidEventPaceUs)
                }
            }
            if submit { usleep(Self.hidPhaseSettleUs); self.postKeyTap(keyCode: UInt16(kVK_Return)) }
            onComplete?()
        }
    }

    public func typePassword(_ password: String, submit: Bool) {
        guard !password.isEmpty, !recordIfDryRun(.typePassword(length: password.count, submit: submit)) else { return }
        keyQueue.async { [weak self] in
            guard let self else { return }
            for ch in password {
                if let chord = KeyCodeMapper.asciiKeyChord(for: ch) {
                    self.postKeyTap(keyCode: chord.keyCode, modifiers: chord.modifiers, unicodeChar: ch)
                } else {
                    self.postKeyTap(keyCode: 0, unicodeChar: ch)
                }
                usleep(Self.hidPhaseSettleUs)
            }
            if submit { usleep(Self.hidPhaseSettleUs); self.postKeyTap(keyCode: UInt16(kVK_Return)) }
        }
    }

    public func writeClipboard(_ text: String, paste: Bool = false) async {
        let capped = text.utf8.count > Self.maxClipboardBytes
            ? String(decoding: Data(text.utf8.prefix(Self.maxClipboardBytes)), as: UTF8.self) : text
        if isDryRun {
            lock.withLock { $0.mockClipboard = capped; if paste { $0.recordedActions.append(.keyCombo(keyCode: UInt16(kVK_ANSI_V), modifiers: [.command])) } }
            return
        }
        _ = await writePasteboard(paste: paste) { $0.setString(capped, forType: .string) }
    }

    @discardableResult
    public func writeClipboardImage(_ pngData: Data, paste: Bool) async -> Bool {
        guard !pngData.isEmpty, pngData.count <= Self.maxClipboardImageBytes else { return false }
        if isDryRun {
            lock.withLock { $0.mockClipboardImage = pngData; if paste { $0.recordedActions.append(.keyCombo(keyCode: UInt16(kVK_ANSI_V), modifiers: [.command])) } }
            return true
        }
        return await writePasteboard(paste: paste) { NSImage(data: pngData) != nil && $0.setData(pngData, forType: .png) }
    }

    private func writePasteboard(paste: Bool, write: @Sendable @escaping (NSPasteboard) -> Bool) async -> Bool {
        await MainActor.run {
            let pb = NSPasteboard.general
            pb.prepareForNewContents(with: .currentHostOnly)
            let ok = write(pb)
            self.recordInternalClipboardChangeCount(pb.changeCount)
            if ok && paste {
                self.keyQueue.async { [weak self] in self?.postKeyTap(keyCode: UInt16(kVK_ANSI_V), modifiers: .command) }
            }
            return ok
        }
    }

    public func isInternalClipboardChangeCount(_ changeCount: Int) -> Bool {
        lock.withLock { $0.internalClipboardChangeCounts.contains(changeCount) }
    }

    private func recordInternalClipboardChangeCount(_ changeCount: Int) {
        lock.withLock { s in
            guard !s.internalClipboardChangeCounts.contains(changeCount) else { return }
            s.internalClipboardChangeCounts.append(changeCount)
            if s.internalClipboardChangeCounts.count > 64 { s.internalClipboardChangeCounts.removeFirst(s.internalClipboardChangeCounts.count - 64) }
        }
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

    private func postMouseEvent(type: CGEventType, point: CGPoint, button: CGMouseButton, clickCount: Int64) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
        let held = lock.withLock { Self.heldStandaloneModifiers(from: Set($0.pressedKeyModifiers.keys)) }
        if !held.isEmpty { event.flags.insert(held.cgEventFlags) }
        if clickCount > 0 { event.setIntegerValueField(.mouseEventClickState, value: clickCount) }
        event.post(tap: .cghidEventTap)
    }

    public static let secondaryFnKeyCodes: Set<UInt16> = Set([
        kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete,
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12
    ].map(UInt16.init))

    public static func standaloneModifierFlag(for keyCode: UInt16) -> CGEventFlags? {
        if Int(keyCode) == kVK_Function { return .maskSecondaryFn }
        return KeyModifiers.mapping.first { $0.keyCodes.contains(Int(keyCode)) }?.flag
    }

    public static func isStandaloneModifierKeyCode(_ keyCode: UInt16) -> Bool {
        standaloneModifierFlag(for: keyCode) != nil
    }

    public static func standaloneModifierFlags(forKeyCode keyCode: UInt16, keyDown: Bool, otherModifiers: KeyModifiers = [], pressedKeyCodes: Set<UInt16> = []) -> CGEventFlags {
        var flags = otherModifiers.cgEventFlags
        for held in pressedKeyCodes where held != keyCode {
            if let f = standaloneModifierFlag(for: held) { flags.insert(f) }
        }
        if let selfFlag = standaloneModifierFlag(for: keyCode) {
            if keyDown { flags.insert(selfFlag) }
            else if !pressedKeyCodes.contains(where: { $0 != keyCode && standaloneModifierFlag(for: $0) == selfFlag }) { flags.remove(selfFlag) }
        }
        return flags
    }

    public static func effectiveCGEventFlags(forKeyCode keyCode: UInt16, modifiers: KeyModifiers) -> CGEventFlags {
        var flags = modifiers.cgEventFlags
        if secondaryFnKeyCodes.contains(keyCode) { flags.insert(.maskSecondaryFn) }
        return flags
    }

    public static func makeKeyEvent(keyCode: UInt16, keyDown: Bool, modifiers: KeyModifiers = [], pressedKeyCodes: Set<UInt16> = [], unicodeChar: Character? = nil) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) else { return nil }
        event.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
        if isStandaloneModifierKeyCode(keyCode) {
            event.type = .flagsChanged
            event.flags = standaloneModifierFlags(forKeyCode: keyCode, keyDown: keyDown, otherModifiers: modifiers, pressedKeyCodes: pressedKeyCodes)
        } else {
            event.flags = effectiveCGEventFlags(forKeyCode: keyCode, modifiers: modifiers)
            if let unicodeChar {
                var utf16 = Array(String(unicodeChar).utf16)
                if !utf16.isEmpty { event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16) }
            }
        }
        return event
    }

    private func postKeyEvent(keyCode: UInt16, keyDown: Bool, modifiers: KeyModifiers, pressedKeyCodes: Set<UInt16> = [], unicodeChar: Character? = nil) {
        Self.makeKeyEvent(keyCode: keyCode, keyDown: keyDown, modifiers: modifiers, pressedKeyCodes: pressedKeyCodes, unicodeChar: unicodeChar)?.post(tap: .cghidEventTap)
    }

    private func postUnicodeChunk(_ units: [UniChar]) {
        guard !units.isEmpty else { return }
        var buf = units
        if let down = CGEvent(keyboardEventSource: unicodeEventSource, virtualKey: 0, keyDown: true) {
            down.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
            down.flags = []
            down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: &buf)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: unicodeEventSource, virtualKey: 0, keyDown: false) {
            up.setIntegerValueField(.eventSourceUserData, value: PrivacyInputFilter.remoteEventMagicTag)
            up.flags = []
            up.post(tap: .cghidEventTap)
        }
    }
}
