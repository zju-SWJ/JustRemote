import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import os

/// Manages Single-Window Focus Mode window sizing & guaranteed frame restoration on macOS.
/// Snapshots each focused window's original `(origin, size)` ONCE via Accessibility APIs,
/// resizes it to fit the client's viewport proportions within the visible display bounds,
/// and restores all modified windows on exit, disconnect, engine stop, or app termination.
@MainActor
public final class WindowFocusManager {
    public struct SavedWindowFrame: Sendable, Equatable {
        public let windowID: UInt32
        public let ownerPID: pid_t
        public let title: String
        public let originalFrame: CGRect

        public init(windowID: UInt32, ownerPID: pid_t, title: String, originalFrame: CGRect) {
            self.windowID = windowID
            self.ownerPID = ownerPID
            self.title = title
            self.originalFrame = originalFrame
        }
    }

    private nonisolated static let savedFramesRegistry = OSAllocatedUnfairLock<[UInt32: SavedWindowFrame]>(initialState: [:])

    private let isDryRun: Bool
    private var dryRunSavedFrames: [UInt32: SavedWindowFrame] = [:]

    public init(isDryRun: Bool = false) {
        self.isDryRun = isDryRun
        if !isDryRun {
            ProcessFailSafe.installIfNeeded()
        }
    }

    public var hasSavedFrames: Bool {
        isDryRun ? !dryRunSavedFrames.isEmpty : Self.savedFramesRegistry.withLock { !$0.isEmpty }
    }

    public func savedFrame(for windowID: UInt32) -> SavedWindowFrame? {
        isDryRun ? dryRunSavedFrames[windowID] : Self.savedFramesRegistry.withLock { $0[windowID] }
    }

    private func allSavedWindowIDs() -> [UInt32] {
        isDryRun ? Array(dryRunSavedFrames.keys) : Self.savedFramesRegistry.withLock { Array($0.keys) }
    }

    private func storeSavedFrame(_ saved: SavedWindowFrame) {
        if isDryRun {
            dryRunSavedFrames[saved.windowID] = saved
        } else {
            Self.savedFramesRegistry.withLock { $0[saved.windowID] = saved }
        }
    }

    private func takeSavedFrame(for windowID: UInt32) -> SavedWindowFrame? {
        isDryRun ? dryRunSavedFrames.removeValue(forKey: windowID) : Self.savedFramesRegistry.withLock { $0.removeValue(forKey: windowID) }
    }

    private func takeAllSavedFrames() -> [SavedWindowFrame] {
        if isDryRun {
            let all = Array(dryRunSavedFrames.values)
            dryRunSavedFrames.removeAll()
            return all
        }
        return Self.savedFramesRegistry.withLock { map in
            let all = Array(map.values)
            map.removeAll()
            return all
        }
    }

    public nonisolated static func emergencyRestoreAllFrames() {
        let remaining = savedFramesRegistry.withLock { map -> [SavedWindowFrame] in
            let values = Array(map.values)
            map.removeAll()
            return values
        }
        for saved in remaining {
            restoreSavedFrame(saved)
        }
    }

    /// Computes a clamped target window frame filling `visibleDisplayBounds` at the exact requested aspect ratio.
    /// Keeps the window completely on-screen and respects a sane minimum size (`360×360`) so macOS apps stay usable.
    public nonisolated static func computeTargetFrame(
        requestedWidth: Int,
        requestedHeight: Int,
        visibleDisplayBounds: CGRect
    ) -> CGRect {
        let visW = max(360.0, visibleDisplayBounds.width)
        let visH = max(360.0, visibleDisplayBounds.height)
        let reqW = max(1.0, Double(requestedWidth))
        let reqH = max(1.0, Double(requestedHeight))

        let scale = min(visW / reqW, visH / reqH)
        let finalW = max(360.0, min(visW, (reqW * scale).rounded()))
        let finalH = max(360.0, min(visH, (reqH * scale).rounded()))

        let originX = (visibleDisplayBounds.origin.x + (visW - finalW) * 0.5).rounded()
        let originY = (visibleDisplayBounds.origin.y + (visH - finalH) * 0.5).rounded()
        return CGRect(x: originX, y: originY, width: finalW, height: finalH)
    }

    public enum PostSettleAdjustment: Sendable, Equatable {
        case none
        case refitWindow(width: Int, height: Int)
        case expandVirtualDisplay(width: Int, height: Int)
    }

    /// Evaluates a window's settled post-resize bounds against the requested phone aspect ratio.
    /// Detects apps that enforce a wider minimum width or fail to stretch vertically on the first AX resize,
    /// returning either a direct vertical refit or proportional virtual-display expansion (accounting for Menu Bar & Dock insets).
    public nonisolated static func evaluatePostSettleAdjustment(
        settledFrame: CGRect,
        targetFrame: CGRect,
        requestedWidth: Int,
        requestedHeight: Int,
        visibleDisplayBounds: CGRect,
        currentVirtualDisplaySize: (width: Int, height: Int)?
    ) -> PostSettleAdjustment {
        let reqAspect = Double(max(1, requestedWidth)) / Double(max(1, requestedHeight))
        let settledAspect = Double(settledFrame.width) / max(1.0, Double(settledFrame.height))
        let enforcedMinWidth = settledFrame.width > targetFrame.width + 6.0
        let tooWideForPhone = settledAspect > reqAspect * 1.012
        guard enforcedMinWidth || tooWideForPhone else {
            return .none
        }

        if settledFrame.height + 6.0 < visibleDisplayBounds.height,
           settledFrame.width <= visibleDisplayBounds.width + 8.0 {
            let desiredH = min(
                Double(visibleDisplayBounds.height),
                (Double(settledFrame.width) / max(0.25, reqAspect)).rounded()
            )
            if desiredH > Double(settledFrame.height) + 6.0 {
                return .refitWindow(width: Int(ceil(settledFrame.width)), height: Int(desiredH))
            }
        }

        guard let currentVD = currentVirtualDisplaySize else {
            return .none
        }
        let verticalInset = max(0.0, Double(currentVD.height) - Double(visibleDisplayBounds.height))
        let neededW = max(Int(ceil(settledFrame.width)), currentVD.width)
        let neededH = Int((Double(neededW) / max(0.25, reqAspect)).rounded()) + Int(ceil(verticalInset))
        let expanded = VirtualDisplayManager.clampLogicalSize(
            width: min(VirtualDisplayManager.maxLogicalDimension, neededW),
            height: min(VirtualDisplayManager.maxLogicalDimension, neededH)
        )
        if expanded.width > currentVD.width + 6 || expanded.height > currentVD.height + 6 {
            return .expandVirtualDisplay(width: expanded.width, height: expanded.height)
        }
        return .none
    }

    public struct FocusFitOutcome: Sendable, Equatable {
        public let applied: Bool
        public let targetFrame: CGRect
        public let actualFrame: CGRect

        public init(applied: Bool, targetFrame: CGRect, actualFrame: CGRect) {
            self.applied = applied
            self.targetFrame = targetFrame
            self.actualFrame = actualFrame
        }
    }

    /// Snapshots the window's original frame (only once per focus cycle) and resizes it to fit the requested proportions.
    /// Returns the applied outcome including the live post-resize frame so callers can detect app minimum-width clamps.
    @discardableResult
    public func focusAndFit(
        window: WindowInfo,
        requestedWidth: Int,
        requestedHeight: Int,
        visibleDisplayBounds: CGRect
    ) -> FocusFitOutcome {
        // Restore any previously focused DIFFERENT window before fitting the new one.
        for otherID in allSavedWindowIDs() where otherID != window.id {
            restore(windowID: otherID)
        }

        let targetFrame = Self.computeTargetFrame(
            requestedWidth: requestedWidth,
            requestedHeight: requestedHeight,
            visibleDisplayBounds: visibleDisplayBounds
        )

        if isDryRun {
            if savedFrame(for: window.id) == nil {
                storeSavedFrame(SavedWindowFrame(
                    windowID: window.id,
                    ownerPID: window.ownerPID ?? 0,
                    title: window.title,
                    originalFrame: window.logicalBounds
                ))
            }
            return FocusFitOutcome(applied: true, targetFrame: targetFrame, actualFrame: targetFrame)
        }

        guard AXIsProcessTrusted(), let pid = window.ownerPID else {
            return FocusFitOutcome(applied: false, targetFrame: targetFrame, actualFrame: window.logicalBounds)
        }

        let liveFrame = MacOSWindowing.queryWindowBounds(windowID: CGWindowID(window.id))
            ?? window.logicalBounds
        guard let axWindow = Self.locateAXWindow(
            pid: pid,
            windowID: CGWindowID(window.id),
            title: window.title,
            expectedFrame: liveFrame
        ) else {
            return FocusFitOutcome(applied: false, targetFrame: targetFrame, actualFrame: liveFrame)
        }

        let wasAlreadySaved = savedFrame(for: window.id) != nil
        if !wasAlreadySaved {
            let original = Self.readAXFrame(axWindow) ?? liveFrame
            storeSavedFrame(SavedWindowFrame(
                windowID: window.id,
                ownerPID: pid,
                title: window.title,
                originalFrame: original
            ))
        }

        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [])
        }
        AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
        let applied = Self.applyAXFrame(axWindow, frame: targetFrame)
        if !applied && !wasAlreadySaved {
            _ = takeSavedFrame(for: window.id)
        }
        let actualFrame = Self.readAXFrame(axWindow) ?? targetFrame
        return FocusFitOutcome(applied: applied, targetFrame: targetFrame, actualFrame: actualFrame)
    }

    /// Restores a single focused window back to its pre-focus position and size.
    public func restore(windowID: UInt32) {
        guard let saved = takeSavedFrame(for: windowID), !isDryRun else { return }
        Self.restoreSavedFrame(saved)
    }

    /// Restores every window resized during the session back to its exact original frame.
    public func restoreAll() {
        let all = takeAllSavedFrames()
        guard !isDryRun else { return }
        for saved in all {
            Self.restoreSavedFrame(saved)
        }
    }

    /// Resolves the live `NSScreen` backing `displayID` (accounting for mirror-set primary display IDs).
    public static func matchedNSScreen(for displayID: CGDirectDisplayID) -> NSScreen? {
        MacOSWindowing.matchedNSScreen(for: displayID)
    }

    private static func chromeInsets(for displayID: CGDirectDisplayID) -> (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat) {
        if let screen = matchedNSScreen(for: displayID) {
            return (
                top: max(0, (screen.frame.maxY - screen.visibleFrame.maxY).rounded()),
                bottom: max(0, (screen.visibleFrame.minY - screen.frame.minY).rounded()),
                left: max(0, (screen.visibleFrame.minX - screen.frame.minX).rounded()),
                right: max(0, (screen.frame.maxX - screen.visibleFrame.maxX).rounded())
            )
        }
        let full = CGDisplayBounds(displayID)
        return (top: (displayID == CGMainDisplayID() || full.origin.y == 0) ? 30 : 0, bottom: 0, left: 0, right: 0)
    }

    /// Pure geometry helper converting AppKit `NSScreen` `(frame, visibleFrame)` chrome insets (Menu Bar +
    /// Bottom/Left/Right Dock) into CoreGraphics top-left usable display bounds.
    public nonisolated static func visibleBounds(
        fullFrame: CGRect,
        screenFrame: CGRect,
        visibleScreenFrame: CGRect
    ) -> CGRect {
        let top = max(0, (screenFrame.maxY - visibleScreenFrame.maxY).rounded())
        let bottom = max(0, (visibleScreenFrame.minY - screenFrame.minY).rounded())
        let left = max(0, (visibleScreenFrame.minX - screenFrame.minX).rounded())
        let right = max(0, (screenFrame.maxX - visibleScreenFrame.maxX).rounded())
        return CGRect(
            x: fullFrame.origin.x + left,
            y: fullFrame.origin.y + top,
            width: max(360, fullFrame.width - left - right),
            height: max(360, fullFrame.height - top - bottom)
        )
    }

    /// Returns the total vertical system chrome inset (Menu Bar + visible bottom Dock) in logical points.
    /// When estimating for a brand-new `CGVirtualDisplay` from a notched physical display (`isVirtualDisplay == false`),
    /// caps the top inset to the standard 30pt virtual Menu Bar height since virtual displays have no camera notch.
    public static func verticalChromeInset(
        for displayID: CGDirectDisplayID,
        isVirtualDisplay: Bool? = nil
    ) -> Int {
        let insets = chromeInsets(for: displayID)
        let targetIsVirtual = isVirtualDisplay ?? VirtualDisplayManager.isVirtualDisplay(displayID)
        let effectiveTop: CGFloat = targetIsVirtual
            ? insets.top
            : (insets.top > 0 ? min(30, insets.top) : 0)
        return max(0, Int((effectiveTop + insets.bottom).rounded()))
    }

    /// Computes the virtual-display logical size for Single-Window Focus Mode by adding `verticalChromeInset`
    /// (Menu Bar + visible Dock) up front so the usable workspace below the Menu Bar natively matches the
    /// client's exact `(requestedWidth, requestedHeight)` aspect ratio with 0px black bars.
    public nonisolated static func focusModeVirtualDisplaySize(
        requestedWidth: Int,
        requestedHeight: Int,
        verticalChromeInset: Int
    ) -> (width: Int, height: Int) {
        let base = VirtualDisplayManager.clampLogicalSize(width: requestedWidth, height: requestedHeight)
        let inset = max(0, verticalChromeInset)
        guard inset > 0 else { return base }
        let rawH = base.height + inset
        // Round UP to an even logical height so `visibleDisplayBounds.height >= base.height` is guaranteed.
        let evenH = min(VirtualDisplayManager.maxLogicalDimension, (rawH + 1) & ~1)
        return (base.width, max(VirtualDisplayManager.minLogicalDimension, evenH))
    }

    /// Queries the real usable CoreGraphics top-left bounds from `NSScreen` (subtracting actual Menu Bar
    /// `topInset` and non-hidden Bottom/Left/Right Dock insets).
    public static func visibleDisplayBounds(for displayID: CGDirectDisplayID) -> CGRect {
        let full = CGDisplayBounds(displayID)
        guard full.width > 0 && full.height > 0 else {
            return CGRect(x: 0, y: 30, width: 1440, height: 870)
        }
        if let screen = matchedNSScreen(for: displayID) {
            return Self.visibleBounds(fullFrame: full, screenFrame: screen.frame, visibleScreenFrame: screen.visibleFrame)
        }
        let insets = chromeInsets(for: displayID)
        return CGRect(
            x: full.origin.x + insets.left,
            y: full.origin.y + insets.top,
            width: max(360, full.width - insets.left - insets.right),
            height: max(360, full.height - insets.top - insets.bottom)
        )
    }

    // MARK: - Accessibility Helpers

    private nonisolated static func restoreSavedFrame(_ saved: SavedWindowFrame) {
        guard AXIsProcessTrusted(), saved.ownerPID > 0 else { return }
        // Only restore if the exact CGWindowID is still alive; never fall back to another window of the same app.
        guard let liveFrame = MacOSWindowing.queryWindowBounds(windowID: CGWindowID(saved.windowID)) else {
            return
        }
        guard let axWindow = locateAXWindow(
            pid: saved.ownerPID,
            windowID: CGWindowID(saved.windowID),
            title: saved.title,
            expectedFrame: liveFrame
        ) else {
            return
        }
        _ = applyAXFrame(axWindow, frame: saved.originalFrame)
    }

    /// Dynamically resolves the exact `CGWindowID` backing an `AXUIElement` via `dlsym("_AXUIElementGetWindow")`.
    public nonisolated static func windowID(for axWindow: AXUIElement) -> CGWindowID? {
        MacOSWindowing.windowID(for: axWindow)
    }

    public nonisolated static func locateAXWindow(
        pid: pid_t,
        windowID: CGWindowID? = nil,
        title: String,
        expectedFrame: CGRect
    ) -> AXUIElement? {
        let axWindows = MacOSWindowing.copyAXWindows(for: pid)
        guard !axWindows.isEmpty else {
            return nil
        }

        // Primary exact match: `_AXUIElementGetWindow` binds `AXUIElement` 1:1 to `CGWindowID`.
        if let targetID = windowID, targetID != 0 {
            for candidate in axWindows where MacOSWindowing.windowID(for: candidate) == targetID {
                return candidate
            }
        }

        // Prefer closest geometric + title match so multi-window apps always hit the exact CGWindowID.
        var best: AXUIElement?
        var bestScore = Double.greatestFiniteMagnitude
        var bestGeometryDelta = Double.greatestFiniteMagnitude
        for candidate in axWindows {
            let geomDelta: Double
            if let frame = MacOSWindowing.readAXFrame(candidate) {
                geomDelta = abs(Double(frame.origin.x - expectedFrame.origin.x))
                    + abs(Double(frame.origin.y - expectedFrame.origin.y))
                    + abs(Double(frame.width - expectedFrame.width))
                    + abs(Double(frame.height - expectedFrame.height))
            } else {
                geomDelta = 5000.0
            }
            var score = geomDelta
            let axTitle = MacOSWindowing.copyAXString(candidate, kAXTitleAttribute as CFString)
            // Keep title as a tiny tie-breaker only: `expectedFrame` is the exact live CGWindowBounds of `windowID`,
            // while browser/editor/terminal titles frequently change during a focus session.
            if let axTitle, !title.isEmpty, axTitle != title {
                score += 6.0
            }
            if score < bestScore {
                bestScore = score
                bestGeometryDelta = geomDelta
                best = candidate
            }
        }
        guard bestGeometryDelta <= 120.0 else { return nil }
        return best
    }

    public nonisolated static func readAXFrame(_ axWindow: AXUIElement) -> CGRect? {
        MacOSWindowing.readAXFrame(axWindow)
    }

    @discardableResult
    private nonisolated static func applyAXFrame(_ axWindow: AXUIElement, frame: CGRect) -> Bool {
        var pos = frame.origin
        var size = frame.size
        guard let posVal = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize, &size) else {
            return false
        }
        // Set position -> size -> position so macOS apps that constrain size against screen edges settle accurately.
        let p1 = AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posVal)
        let s1 = AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, sizeVal)
        _ = AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posVal)
        return p1 == .success || s1 == .success
    }
}
