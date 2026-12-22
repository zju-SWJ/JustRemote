import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit
import os

/// Snapshot of the currently focused macOS input state (strictly metadata; NEVER reads text/password content).
public struct InputFocusState: Sendable, Equatable {
    public let editable: Bool
    public let secure: Bool

    public static let none = InputFocusState(editable: false, secure: false)

    public init(editable: Bool, secure: Bool) {
        self.editable = editable
        self.secure = secure
    }
}

/// Pure, unit-testable snapshot of focused `AXUIElement` attributes (never captures `kAXValueAttribute` contents).
public struct AXFocusedElementSnapshot: Sendable, Equatable {
    public let role: String?
    public let subrole: String?
    public let isEnabled: Bool?
    public let isEditable: Bool?
    public let isValueSettable: Bool
    public let hasSelectedTextRange: Bool
    /// Element's on-screen global CoreGraphics frame (`kAXPositionAttribute` + `kAXSizeAttribute`), if available.
    public let frame: CGRect?

    public init(
        role: String? = nil,
        subrole: String? = nil,
        isEnabled: Bool? = nil,
        isEditable: Bool? = nil,
        isValueSettable: Bool = false,
        hasSelectedTextRange: Bool = false,
        frame: CGRect? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.isEnabled = isEnabled
        self.isEditable = isEditable
        self.isValueSettable = isValueSettable
        self.hasSelectedTextRange = hasSelectedTextRange
        self.frame = frame
    }
}

/// Pure, unit-testable snapshot of macOS secure-input environment signals.
public struct SecureInputEnvironmentSnapshot: Sendable, Equatable {
    public let isSecureEventInputEnabled: Bool
    public let frontmostAppBundleID: String?
    public let frontmostAppPID: pid_t?
    public let topmostVisibleWindowBundleID: String?
    public let consoleSecureInputPIDs: Set<pid_t>

    public static let inactive = SecureInputEnvironmentSnapshot(
        isSecureEventInputEnabled: false,
        frontmostAppBundleID: nil,
        frontmostAppPID: nil,
        topmostVisibleWindowBundleID: nil,
        consoleSecureInputPIDs: []
    )

    public init(
        isSecureEventInputEnabled: Bool = false,
        frontmostAppBundleID: String? = nil,
        frontmostAppPID: pid_t? = nil,
        topmostVisibleWindowBundleID: String? = nil,
        consoleSecureInputPIDs: Set<pid_t> = []
    ) {
        self.isSecureEventInputEnabled = isSecureEventInputEnabled
        self.frontmostAppBundleID = frontmostAppBundleID
        self.frontmostAppPID = frontmostAppPID
        self.topmostVisibleWindowBundleID = topmostVisibleWindowBundleID
        self.consoleSecureInputPIDs = consoleSecureInputPIDs
    }
}

/// Deduplicates `inputFocus` emissions across `click` and `poll` triggers:
/// - `poll`: emits strictly on state transitions (and never emits an initial idle `false/false` baseline).
/// - `click`: emits on state transitions OR whenever `editable == true` (so tapping the same input box after
///   manually dismissing the keyboard re-triggers keyboard presentation cleanly).
public struct InputFocusDeduplicator: Sendable {
    public private(set) var lastSent: InputFocusState?

    public init() {}

    public mutating func reset() {
        lastSent = nil
    }

    public mutating func shouldEmit(_ state: InputFocusState, trigger: InputFocusTrigger) -> Bool {
        switch trigger {
        case .poll:
            if lastSent == nil && state == .none {
                lastSent = state
                return false
            }
            guard lastSent != state else { return false }
            lastSent = state
            return true

        case .click:
            let changed = (lastSent != state)
            guard changed || state.editable else {
                if lastSent == nil {
                    lastSent = state
                }
                return false
            }
            lastSent = state
            return true
        }
    }
}

/// Shared macOS focus probe for Tap-to-Keyboard and Automatic Password Field Detection.
/// Executes all `AXUIElement`, `IsSecureEventInputEnabled`, `CGWindowList`, and `IORegistry` lookups on a
/// dedicated serial background queue with an 80 ms AX messaging timeout, never mutating `AXEnhancedUserInterface`
/// and never reading or logging field text/password values.
public final class InputFocusProbe: @unchecked Sendable {
    public static let securityPromptBundleIDs: Set<String> = [
        "com.apple.SecurityAgent",
        "com.apple.CoreServicesUIAgent",
        "com.apple.UserNotificationCenter"
    ]

    public static let standardEditableRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField"
    ]

    public static let richTextEditableRoles: Set<String> = [
        "AXWebArea",
        "AXGroup"
    ]

    /// Classifies a single `AXFocusedElementSnapshot` into `(editable, secure)`.
    private static func classifyAXElement(_ el: AXFocusedElementSnapshot) -> InputFocusState {
        if el.isEnabled == false {
            return .none
        }
        if el.subrole == "AXSecureTextField" || el.role == "AXSecureTextField" {
            return InputFocusState(editable: true, secure: true)
        }
        if let role = el.role, standardEditableRoles.contains(role) {
            let writable = el.isValueSettable || (el.isEditable == true)
            return InputFocusState(editable: writable, secure: false)
        }
        if let role = el.role, richTextEditableRoles.contains(role) {
            let writable = (el.isEditable == true) || (el.hasSelectedTextRange && el.isValueSettable)
            return InputFocusState(editable: writable, secure: false)
        }
        return .none
    }

    /// Pure focus classification combining AX element metadata, click hit-testing against the focused element's
    /// bounding box (to prevent stale bottom-input focus in Electron/WeChat from popping the keyboard on blank/message
    /// taps), and verified secure-input ownership. Never uses I-beam cursor shape as an editability fallback.
    public static func evaluate(
        element: AXFocusedElementSnapshot?,
        environment: SecureInputEnvironmentSnapshot,
        trigger: InputFocusTrigger,
        clickPoint: CGPoint? = nil,
        elementAtClickPoint: AXFocusedElementSnapshot? = nil
    ) -> InputFocusState {
        let matchesSecurityBundle = environment.isSecureEventInputEnabled && (
            environment.frontmostAppBundleID.map({ securityPromptBundleIDs.contains($0) }) == true
            || environment.topmostVisibleWindowBundleID.map({ securityPromptBundleIDs.contains($0) }) == true
        )
        let matchesFrontmostSecurePID: Bool = {
            guard environment.isSecureEventInputEnabled,
                  let frontPID = environment.frontmostAppPID, frontPID > 0 else { return false }
            return environment.consoleSecureInputPIDs.contains(frontPID)
        }()
        let corroboratedSecureEnv = matchesSecurityBundle || matchesFrontmostSecurePID

        // 1) Inspect focused AX element first
        if let el = element {
            let classified = classifyAXElement(el)
            if classified.editable {
                if trigger == .click, let clickPoint {
                    if let frame = el.frame, frame.width > 0, frame.height > 0 {
                        guard frame.insetBy(dx: -12, dy: -12).contains(clickPoint) else {
                            return .none
                        }
                    } else if let hit = elementAtClickPoint {
                        let hitClassified = classifyAXElement(hit)
                        guard hitClassified.editable else {
                            return .none
                        }
                    } else {
                        return .none
                    }
                }
                // Upgrade to `secure: true` when the focused editable control (e.g. Terminal.app AXTextArea during `sudo`)
                // is corroborated by live macOS secure-input ownership!
                return InputFocusState(editable: true, secure: classified.secure || corroboratedSecureEnv)
            }
            // Element is explicitly non-editable (e.g. AXButton/read-only text):
            // Allow corroborated secure environment on `.poll`, or on `.click` inside a system SecurityAgent modal.
            if corroboratedSecureEnv && (trigger == .poll || (trigger == .click && matchesSecurityBundle)) {
                return InputFocusState(editable: true, secure: true)
            }
            return .none
        }

        // 2) No focused AX element returned (e.g. SecurityAgent modal or Terminal sudo):
        // Corroborated secure environment still triggers password banner.
        if corroboratedSecureEnv {
            return InputFocusState(editable: true, secure: true)
        }

        // 3) Click hit-test fallback ONLY when AX returned an explicitly editable control at `clickPoint`
        // (never I-beam cursor heuristic, which false-triggers on read-only chat messages/web text/PDFs).
        if trigger == .click, let hit = elementAtClickPoint {
            let hitClassified = classifyAXElement(hit)
            if hitClassified.editable {
                return hitClassified
            }
        }

        return .none
    }

    private struct ControlState: Sendable {
        var clickGeneration: UInt64 = 0
        var deduplicator = InputFocusDeduplicator()
    }

    private let isMock: Bool
    private let probeOverride: (@Sendable (InputFocusTrigger, CGPoint?) -> InputFocusState)?
    private let queue = DispatchQueue(label: "com.sunwujie.justremote.input-focus-probe", qos: .userInitiated)
    private let stateLock = OSAllocatedUnfairLock(initialState: ControlState())
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    public init(
        isMock: Bool = false,
        probeOverride: (@Sendable (InputFocusTrigger, CGPoint?) -> InputFocusState)? = nil
    ) {
        self.isMock = isMock
        self.probeOverride = probeOverride
    }

    public func reset() {
        stateLock.withLock { state in
            state.clickGeneration &+= 1
            state.deduplicator.reset()
        }
    }

    /// Schedules a debounced click probe (default 50 ms so AppKit/WebKit/Electron finishes committing focus).
    public func scheduleClickProbe(
        delayMs: Int = 50,
        clickPoint: CGPoint?,
        shouldContinue: @escaping @Sendable () -> Bool,
        onEmit: @escaping @Sendable (InputFocusMessage) -> Void
    ) {
        let gen = stateLock.withLock { state -> UInt64 in
            state.clickGeneration &+= 1
            return state.clickGeneration
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(max(0, delayMs))) { [weak self] in
            guard let self,
                  self.stateLock.withLock({ $0.clickGeneration == gen }),
                  shouldContinue() else { return }
            let state = self.probeSync(trigger: .click, clickPoint: clickPoint)
            guard shouldContinue() else { return }
            let emit = self.stateLock.withLock { s -> Bool in
                guard s.clickGeneration == gen else { return false }
                return s.deduplicator.shouldEmit(state, trigger: .click)
            }
            if emit {
                onEmit(InputFocusMessage(editable: state.editable, secure: state.secure, trigger: .click))
            }
        }
    }

    /// Runs a single asynchronous background poll probe (750 ms caller cadence), emitting only on state changes.
    public func runPollProbe(
        shouldContinue: @escaping @Sendable () -> Bool,
        onEmit: @escaping @Sendable (InputFocusMessage) -> Void
    ) {
        queue.async { [weak self] in
            guard let self, shouldContinue() else { return }
            let state = self.probeSync(trigger: .poll, clickPoint: nil)
            guard shouldContinue() else { return }
            let emit = self.stateLock.withLock { $0.deduplicator.shouldEmit(state, trigger: .poll) }
            if emit {
                onEmit(InputFocusMessage(editable: state.editable, secure: state.secure, trigger: .poll))
            }
        }
    }

    private func probeSync(trigger: InputFocusTrigger, clickPoint: CGPoint?) -> InputFocusState {
        if let probeOverride {
            return probeOverride(trigger, clickPoint)
        }
        if isMock {
            return .none
        }

        let axTrusted = AXIsProcessTrusted()
        let axElement = axTrusted ? readFocusedAXElementSnapshot() : nil
        // Only perform hit-test AX lookup on click when focused element is missing OR has no valid bounding box.
        let needsClickHitTest = axTrusted && trigger == .click && clickPoint != nil && (axElement == nil || axElement?.frame == nil)
        let elementAtClick = needsClickHitTest ? clickPoint.flatMap { readEditableElementAtPosition($0) } : nil
        let env = readSecureInputEnvironment()
        return Self.evaluate(
            element: axElement,
            environment: env,
            trigger: trigger,
            clickPoint: clickPoint,
            elementAtClickPoint: elementAtClick
        )
    }

    private func readFocusedAXElementSnapshot() -> AXFocusedElementSnapshot? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.08)

        var focusedRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard err == .success, let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let element = unsafeDowncast(focusedRef, to: AXUIElement.self)
        return readAXElementSnapshot(element)
    }

    /// Hit-tests `clickPoint` via `AXUIElementCopyElementAtPosition`, walking up to 2 ancestor levels if the
    /// clicked leaf is nested text inside an editable container (e.g. `AXStaticText` inside `AXTextArea`).
    private func readEditableElementAtPosition(_ point: CGPoint) -> AXFocusedElementSnapshot? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.08)

        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hitElement) == .success,
              let leaf = hitElement else {
            return nil
        }

        var current: AXUIElement? = leaf
        var firstSnapshot: AXFocusedElementSnapshot?
        for _ in 0..<3 {
            guard let el = current else { break }
            let snap = readAXElementSnapshot(el)
            if firstSnapshot == nil {
                firstSnapshot = snap
            }
            if Self.classifyAXElement(snap).editable {
                return snap
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef,
                  CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
                break
            }
            current = unsafeDowncast(parentRef, to: AXUIElement.self)
        }
        return firstSnapshot
    }

    private func readAXElementSnapshot(_ element: AXUIElement) -> AXFocusedElementSnapshot {
        AXUIElementSetMessagingTimeout(element, 0.08)

        let role = MacOSWindowing.copyAXString(element, kAXRoleAttribute as CFString)
        let subrole = MacOSWindowing.copyAXString(element, kAXSubroleAttribute as CFString)
        let isEnabled = MacOSWindowing.copyAXBool(element, kAXEnabledAttribute as CFString)
        let isEditable = MacOSWindowing.copyAXBool(element, "AXEditable" as CFString)

        var settable = DarwinBoolean(false)
        let isValueSettable = (AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success)
            && settable.boolValue

        var rangeRef: CFTypeRef?
        let hasSelectedTextRange = (AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success) && (rangeRef != nil)

        return AXFocusedElementSnapshot(
            role: role,
            subrole: subrole,
            isEnabled: isEnabled,
            isEditable: isEditable,
            isValueSettable: isValueSettable,
            hasSelectedTextRange: hasSelectedTextRange,
            frame: MacOSWindowing.readAXFrame(element)
        )
    }

    private func readSecureInputEnvironment() -> SecureInputEnvironmentSnapshot {
        let secureEnabled = IsSecureEventInputEnabled()
        guard secureEnabled else {
            return .inactive
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontBundle = frontApp?.bundleIdentifier
        let frontPID = frontApp?.processIdentifier
        let topmostBundle = readTopmostVisibleWindowBundleID()
        let consolePIDs = readConsoleSecureInputPIDs()

        return SecureInputEnvironmentSnapshot(
            isSecureEventInputEnabled: true,
            frontmostAppBundleID: frontBundle,
            frontmostAppPID: frontPID,
            topmostVisibleWindowBundleID: topmostBundle,
            consoleSecureInputPIDs: consolePIDs
        )
    }

    private func readTopmostVisibleWindowBundleID() -> String? {
        let statusLayerThreshold = Int(CGWindowLevelForKey(.statusWindow))
        for info in MacOSWindowing.onScreenWindowList() {
            guard let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNum.int32Value)
            if pid <= 0 || pid == ownPID { continue }
            if let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer >= statusLayerThreshold {
                continue
            }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            if let rect = MacOSWindowing.parseWindowBounds(info), (rect.width < 10 || rect.height < 10) {
                continue
            }
            if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
               !bundle.isEmpty,
               !MacOSWindowing.systemChromeBundleIDs.contains(bundle) {
                return bundle
            }
        }
        return nil
    }

    private func readConsoleSecureInputPIDs() -> Set<pid_t> {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return [] }
        defer { IOObjectRelease(root) }

        guard let prop = IORegistryEntryCreateCFProperty(
            root,
            "IOConsoleUsers" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue(),
              let users = prop as? [[String: Any]] else {
            return []
        }

        var pids: Set<pid_t> = []
        for user in users {
            if let pidNum = user["kCGSSessionSecureInputPID"] as? NSNumber, pidNum.int32Value > 0 {
                pids.insert(pid_t(pidNum.int32Value))
            }
        }
        return pids
    }
}
