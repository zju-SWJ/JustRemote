import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit
import os

/// Snapshot of focused macOS input state (strictly metadata; NEVER reads text/password content).
public struct InputFocusState: Sendable, Equatable {
    public let editable: Bool
    public let secure: Bool
    public static let none = InputFocusState(editable: false, secure: false)
    public init(editable: Bool, secure: Bool) { self.editable = editable; self.secure = secure }
}

/// Pure, unit-testable snapshot of focused `AXUIElement` attributes (never captures `kAXValueAttribute`).
public struct AXFocusedElementSnapshot: Sendable, Equatable {
    public let role: String?
    public let subrole: String?
    public let isEnabled: Bool?
    public let isEditable: Bool?
    public let hasEditableAncestor: Bool
    public let isValueSettable: Bool
    public let hasSelectedTextRange: Bool
    public let frame: CGRect?

    public init(
        role: String? = nil, subrole: String? = nil, isEnabled: Bool? = nil, isEditable: Bool? = nil,
        hasEditableAncestor: Bool = false, isValueSettable: Bool = false, hasSelectedTextRange: Bool = false,
        frame: CGRect? = nil
    ) {
        self.role = role; self.subrole = subrole; self.isEnabled = isEnabled; self.isEditable = isEditable
        self.hasEditableAncestor = hasEditableAncestor; self.isValueSettable = isValueSettable
        self.hasSelectedTextRange = hasSelectedTextRange; self.frame = frame
    }
}

/// Pure, unit-testable snapshot of macOS secure-input environment signals.
public struct SecureInputEnvironmentSnapshot: Sendable, Equatable {
    public let isSecureEventInputEnabled: Bool
    public let frontmostAppBundleID: String?
    public let frontmostAppPID: pid_t?
    public let topmostVisibleWindowBundleID: String?
    public let consoleSecureInputPIDs: Set<pid_t>

    public static let inactive = SecureInputEnvironmentSnapshot()

    public init(
        isSecureEventInputEnabled: Bool = false, frontmostAppBundleID: String? = nil,
        frontmostAppPID: pid_t? = nil, topmostVisibleWindowBundleID: String? = nil,
        consoleSecureInputPIDs: Set<pid_t> = []
    ) {
        self.isSecureEventInputEnabled = isSecureEventInputEnabled
        self.frontmostAppBundleID = frontmostAppBundleID
        self.frontmostAppPID = frontmostAppPID
        self.topmostVisibleWindowBundleID = topmostVisibleWindowBundleID
        self.consoleSecureInputPIDs = consoleSecureInputPIDs
    }
}

public struct InputFocusDeduplicator: Sendable {
    public private(set) var lastSent: InputFocusState?
    public init() {}
    public mutating func reset() { lastSent = nil }

    public mutating func shouldEmit(_ state: InputFocusState, trigger: InputFocusTrigger) -> Bool {
        if trigger == .poll {
            if lastSent == nil && state == .none { lastSent = state; return false }
            guard lastSent != state else { return false }
            lastSent = state
            return true
        }
        guard lastSent != state || state.editable else {
            if lastSent == nil { lastSent = state }
            return false
        }
        lastSent = state
        return true
    }
}

/// Shared macOS focus probe for Tap-to-Keyboard and Automatic Password Field Detection.
/// Executes all AX/CGWindow/IORegistry lookups on a serial background queue with an 80 ms AX timeout,
/// never mutating `AXEnhancedUserInterface` and never reading or logging field text/password values.
public final class InputFocusProbe: @unchecked Sendable {
    public static let securityPromptBundleIDs: Set<String> = [
        "com.apple.SecurityAgent", "com.apple.CoreServicesUIAgent", "com.apple.UserNotificationCenter"
    ]
    public static let standardEditableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    public static let richTextEditableRoles: Set<String> = ["AXGroup"]
    private static let nonVetoingCompactInputHitRoles: Set<String> = ["AXWindow", "AXApplication", "AXWebArea", "AXStaticText", "AXGroup"]
    private static let axTimeoutSeconds: Float = 0.08
    private static let maxHitClimbDepth: Int = 8
    private static let maxTrackedManualAXPIDs: Int = 64
    private static let oversizedContainerHeight: CGFloat = 400
    public static let clickFrameTolerance: CGFloat = 8

    private static func classifyAXElement(_ el: AXFocusedElementSnapshot) -> InputFocusState {
        guard el.isEnabled != false, el.isEditable != false else { return .none }
        if el.subrole == "AXSecureTextField" || el.role == "AXSecureTextField" {
            return InputFocusState(editable: true, secure: true)
        }
        guard let role = el.role else { return .none }
        if standardEditableRoles.contains(role) {
            return InputFocusState(editable: el.isEditable == true || el.isValueSettable, secure: false)
        }
        if richTextEditableRoles.contains(role) {
            let writable = (el.isEditable == true || el.hasEditableAncestor) && (el.isValueSettable || el.hasSelectedTextRange)
            return InputFocusState(editable: writable, secure: false)
        }
        return .none
    }

    private static func frameContainsClick(_ frame: CGRect, _ clickPoint: CGPoint) -> Bool {
        frame.width > 0 && frame.height > 0 && frame.insetBy(dx: -clickFrameTolerance, dy: -clickFrameTolerance).contains(clickPoint)
    }

    public static func canClimbFromHitLeaf(_ leaf: AXFocusedElementSnapshot) -> Bool {
        leaf.isEditable != false && (leaf.role == "AXStaticText" || leaf.role == "AXGroup")
    }

    public static func shouldCacheManualAXStatus(_ status: AXError) -> Bool {
        status == .success || status == .attributeUnsupported || status == .actionUnsupported
    }

    public static func evaluate(
        element: AXFocusedElementSnapshot?,
        environment: SecureInputEnvironmentSnapshot,
        trigger: InputFocusTrigger,
        clickPoint: CGPoint? = nil,
        elementAtClickPoint: AXFocusedElementSnapshot? = nil,
        hitMatchesFocused: Bool = false
    ) -> InputFocusState {
        let matchesSecurityBundle = environment.isSecureEventInputEnabled && (
            environment.frontmostAppBundleID.map(securityPromptBundleIDs.contains) == true
            || environment.topmostVisibleWindowBundleID.map(securityPromptBundleIDs.contains) == true
        )
        let matchesSecurePID = environment.isSecureEventInputEnabled
            && (environment.frontmostAppPID.map { $0 > 0 && environment.consoleSecureInputPIDs.contains($0) } == true)
        let corroboratedSecureEnv = matchesSecurityBundle || matchesSecurePID

        if let el = element {
            let classified = classifyAXElement(el)
            if classified.editable {
                if trigger == .click, let clickPoint {
                    guard validateClickContainment(focused: el, clickPoint: clickPoint, hit: elementAtClickPoint, hitMatchesFocused: hitMatchesFocused) else {
                        return .none
                    }
                }
                return InputFocusState(editable: true, secure: classified.secure || corroboratedSecureEnv)
            }
            if corroboratedSecureEnv && (trigger == .poll || (trigger == .click && matchesSecurityBundle)) {
                return InputFocusState(editable: true, secure: true)
            }
            return .none
        }

        if corroboratedSecureEnv && (trigger == .poll || matchesSecurityBundle) {
            return InputFocusState(editable: true, secure: true)
        }

        if trigger == .click, let hit = elementAtClickPoint {
            let hitClassified = classifyAXElement(hit)
            if hitClassified.editable, let role = hit.role, (standardEditableRoles.contains(role) || hitClassified.secure) {
                if let clickPoint {
                    guard let hitFrame = hit.frame, frameContainsClick(hitFrame, clickPoint) else { return .none }
                }
                return hitClassified
            }
        }
        return .none
    }

    private static func validateClickContainment(
        focused: AXFocusedElementSnapshot,
        clickPoint: CGPoint,
        hit: AXFocusedElementSnapshot?,
        hitMatchesFocused: Bool
    ) -> Bool {
        let hasValidFrame = focused.frame.map { $0.width > 0 && $0.height > 0 } ?? false
        if hasValidFrame, let frame = focused.frame {
            let oversized = frame.height > oversizedContainerHeight
            if !frameContainsClick(frame, clickPoint) {
                return hitMatchesFocused && !oversized
            }
            guard let hit else { return !oversized }
            if classifyAXElement(hit).editable {
                return hit.frame.map { $0.width <= 0 || $0.height <= 0 || frameContainsClick($0, clickPoint) } ?? true
            }
            let nonVetoing = hit.isEnabled != false && hit.isEditable != false
                && (hit.role.map(nonVetoingCompactInputHitRoles.contains) ?? false)
            return !oversized && nonVetoing
        }
        guard let hit, classifyAXElement(hit).editable else { return false }
        return hit.frame.map { $0.width <= 0 || $0.height <= 0 || frameContainsClick($0, clickPoint) } ?? true
    }

    private struct ControlState: Sendable {
        var clickGeneration: UInt64 = 0
        var deduplicator = InputFocusDeduplicator()
        var manualAXAttemptedPIDs: Set<pid_t> = []
    }

    private let isMock: Bool
    private let probeOverride: (@Sendable (InputFocusTrigger, CGPoint?) -> InputFocusState)?
    private let onDiagnostic: (@Sendable (String) -> Void)?
    private let queue = DispatchQueue(label: "com.sunwujie.justremote.input-focus-probe", qos: .userInitiated)
    private let stateLock = OSAllocatedUnfairLock(initialState: ControlState())
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    public init(
        isMock: Bool = false,
        probeOverride: (@Sendable (InputFocusTrigger, CGPoint?) -> InputFocusState)? = nil,
        onDiagnostic: (@Sendable (String) -> Void)? = nil
    ) {
        self.isMock = isMock
        self.probeOverride = probeOverride
        self.onDiagnostic = onDiagnostic
    }

    public func reset() {
        stateLock.withLock { $0.clickGeneration &+= 1; $0.deduplicator.reset() }
    }

    public func scheduleClickProbe(
        delayMs: Int = 90,
        retryDelayMs: Int = 160,
        clickPoint: CGPoint?,
        shouldContinue: @escaping @Sendable () -> Bool,
        onEmit: @escaping @Sendable (InputFocusMessage) -> Void
    ) {
        let gen = stateLock.withLock { s -> UInt64 in s.clickGeneration &+= 1; return s.clickGeneration }
        runClickAttempt(gen: gen, delayMs: max(0, delayMs), isRetry: false, retryDelayMs: retryDelayMs, clickPoint: clickPoint, shouldContinue: shouldContinue, onEmit: onEmit)
    }

    private func runClickAttempt(
        gen: UInt64, delayMs: Int, isRetry: Bool, retryDelayMs: Int,
        clickPoint: CGPoint?, shouldContinue: @escaping @Sendable () -> Bool,
        onEmit: @escaping @Sendable (InputFocusMessage) -> Void
    ) {
        queue.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
            guard let self, self.stateLock.withLock({ $0.clickGeneration == gen }), shouldContinue() else { return }
            let state = self.probeSync(trigger: .click, clickPoint: clickPoint)
            guard shouldContinue() else { return }
            if !isRetry || state.editable || state.secure {
                let emit = self.stateLock.withLock { $0.clickGeneration == gen && $0.deduplicator.shouldEmit(state, trigger: .click) }
                if emit { onEmit(InputFocusMessage(editable: state.editable, secure: state.secure, trigger: .click)) }
            }
            if !isRetry, !state.editable, !state.secure, retryDelayMs > 0 {
                self.runClickAttempt(gen: gen, delayMs: retryDelayMs, isRetry: true, retryDelayMs: 0, clickPoint: clickPoint, shouldContinue: shouldContinue, onEmit: onEmit)
            }
        }
    }

    public func runPollProbe(shouldContinue: @escaping @Sendable () -> Bool, onEmit: @escaping @Sendable (InputFocusMessage) -> Void) {
        queue.async { [weak self] in
            guard let self, shouldContinue() else { return }
            let state = self.probeSync(trigger: .poll, clickPoint: nil)
            guard shouldContinue() else { return }
            if self.stateLock.withLock({ $0.deduplicator.shouldEmit(state, trigger: .poll) }) {
                onEmit(InputFocusMessage(editable: state.editable, secure: state.secure, trigger: .poll))
            }
        }
    }

    private func probeSync(trigger: InputFocusTrigger, clickPoint: CGPoint?) -> InputFocusState {
        if let probeOverride { return probeOverride(trigger, clickPoint) }
        if isMock { return .none }
        let axTrusted = AXIsProcessTrusted()
        var focused = axTrusted ? readFocusedAXElement() : nil
        if axTrusted && trigger == .click && (focused == nil || !Self.classifyAXElement(focused!.snapshot).editable) {
            if enableManualAccessibilityIfNeeded() { focused = readFocusedAXElement() }
        }
        let axElement = focused?.snapshot
        let needsHit = axTrusted && trigger == .click && clickPoint != nil && (axElement == nil || Self.classifyAXElement(axElement!).editable)
        let hitResult = needsHit ? clickPoint.flatMap { readEditableElementAtPosition($0, focused: focused) } : nil
        let hit = hitResult?.snapshot
        let hitMatchesFocused = hitResult?.matchesFocused ?? false
        let result = Self.evaluate(
            element: axElement, environment: readSecureInputEnvironment(), trigger: trigger,
            clickPoint: clickPoint, elementAtClickPoint: hit, hitMatchesFocused: hitMatchesFocused
        )
        if trigger == .click && (result.editable || axElement.map { Self.classifyAXElement($0).editable } == true), let onDiagnostic {
            let desc: (AXFocusedElementSnapshot?) -> String = { el in
                let r = el?.role ?? "nil"
                let e = el?.isEditable.map { $0 ? "1" : "0" } ?? (el?.hasEditableAncestor == true ? "a" : "-")
                let sz = el?.frame.map { "\(Int($0.width.rounded()))x\(Int($0.height.rounded()))" } ?? "-"
                return "\(r)(e:\(e),\(sz))"
            }
            onDiagnostic("click editable=\(result.editable ? 1 : 0) secure=\(result.secure ? 1 : 0) m=\(hitMatchesFocused ? 1 : 0) f=\(desc(axElement)) h=\(desc(hit))")
        }
        return result
    }

    private func enableManualAccessibilityIfNeeded() -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid > 0, pid != ownPID else { return false }
        if stateLock.withLock({ $0.manualAXAttemptedPIDs.contains(pid) }) { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.axTimeoutSeconds)
        let status = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if Self.shouldCacheManualAXStatus(status) {
            stateLock.withLock {
                if $0.manualAXAttemptedPIDs.count >= Self.maxTrackedManualAXPIDs { $0.manualAXAttemptedPIDs.removeAll() }
                $0.manualAXAttemptedPIDs.insert(pid)
            }
            onDiagnostic?("manualAX pid=\(pid) status=\(status.rawValue)")
        }
        return status == .success
    }

    private func readFocusedAXElement() -> (element: AXUIElement, snapshot: AXFocusedElementSnapshot)? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, Self.axTimeoutSeconds)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let el = unsafeDowncast(ref, to: AXUIElement.self)
        return (el, readAXElementSnapshot(el))
    }

    private func readEditableElementAtPosition(
        _ point: CGPoint,
        focused: (element: AXUIElement, snapshot: AXFocusedElementSnapshot)? = nil
    ) -> (snapshot: AXFocusedElementSnapshot, matchesFocused: Bool)? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, Self.axTimeoutSeconds)
        var hitEl: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(point.x), Float(point.y), &hitEl) == .success, let leaf = hitEl else { return nil }
        if let focused, CFEqual(leaf, focused.element) { return (focused.snapshot, true) }
        let first = readAXElementSnapshot(leaf)
        if Self.classifyAXElement(first).editable || !Self.canClimbFromHitLeaf(first) { return (first, false) }

        var current = leaf
        for _ in 0..<Self.maxHitClimbDepth {
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef, CFGetTypeID(parentRef) == AXUIElementGetTypeID() else { break }
            let parent = unsafeDowncast(parentRef, to: AXUIElement.self)
            if let focused, CFEqual(parent, focused.element) { return (focused.snapshot, true) }
            let snap = readAXElementSnapshot(parent)
            if Self.classifyAXElement(snap).editable { return (snap, false) }
            guard Self.canClimbFromHitLeaf(snap) else { break }
            current = parent
        }
        return (first, false)
    }

    private func readAXElementSnapshot(_ element: AXUIElement) -> AXFocusedElementSnapshot {
        AXUIElementSetMessagingTimeout(element, Self.axTimeoutSeconds)
        var ancestorRef: CFTypeRef?
        let hasEditableAncestor: Bool = {
            guard AXUIElementCopyAttributeValue(element, "AXEditableAncestor" as CFString, &ancestorRef) == .success,
                  let ref = ancestorRef, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return false }
            let ancestor = unsafeDowncast(ref, to: AXUIElement.self)
            AXUIElementSetMessagingTimeout(ancestor, Self.axTimeoutSeconds)
            let role = MacOSWindowing.copyAXString(ancestor, kAXRoleAttribute as CFString)
            return role != nil && role != "AXWebArea"
        }()
        var settable = DarwinBoolean(false)
        let isSettable = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
        var rangeRef: CFTypeRef?
        let hasRange = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success && rangeRef != nil
        return AXFocusedElementSnapshot(
            role: MacOSWindowing.copyAXString(element, kAXRoleAttribute as CFString),
            subrole: MacOSWindowing.copyAXString(element, kAXSubroleAttribute as CFString),
            isEnabled: MacOSWindowing.copyAXBool(element, kAXEnabledAttribute as CFString),
            isEditable: MacOSWindowing.copyAXBool(element, "AXIsEditable" as CFString) ?? MacOSWindowing.copyAXBool(element, "AXEditable" as CFString),
            hasEditableAncestor: hasEditableAncestor,
            isValueSettable: isSettable,
            hasSelectedTextRange: hasRange,
            frame: MacOSWindowing.readAXFrame(element)
        )
    }

    private func readSecureInputEnvironment() -> SecureInputEnvironmentSnapshot {
        guard IsSecureEventInputEnabled() else { return .inactive }
        let front = NSWorkspace.shared.frontmostApplication
        return SecureInputEnvironmentSnapshot(
            isSecureEventInputEnabled: true,
            frontmostAppBundleID: front?.bundleIdentifier,
            frontmostAppPID: front?.processIdentifier,
            topmostVisibleWindowBundleID: readTopmostVisibleWindowBundleID(),
            consoleSecureInputPIDs: readConsoleSecureInputPIDs()
        )
    }

    private func readTopmostVisibleWindowBundleID() -> String? {
        let statusLayer = Int(CGWindowLevelForKey(.statusWindow))
        for info in MacOSWindowing.onScreenWindowList() {
            guard let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNum.int32Value)
            if pid <= 0 || pid == ownPID { continue }
            if let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer >= statusLayer { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            if let rect = MacOSWindowing.parseWindowBounds(info), rect.width < 10 || rect.height < 10 { continue }
            if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
               !bundle.isEmpty, !MacOSWindowing.systemChromeBundleIDs.contains(bundle) { return bundle }
        }
        return nil
    }

    private func readConsoleSecureInputPIDs() -> Set<pid_t> {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return [] }
        defer { IOObjectRelease(root) }
        guard let prop = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let users = prop as? [[String: Any]] else { return [] }
        return Set(users.compactMap { ($0["kCGSSessionSecureInputPID"] as? NSNumber).flatMap { $0.int32Value > 0 ? pid_t($0.int32Value) : nil } })
    }
}
