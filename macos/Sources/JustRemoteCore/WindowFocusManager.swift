import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

/// Manages Single-Window Focus Mode window sizing & guaranteed frame restoration on macOS.
/// Snapshots each focused window's original `(origin, size)` ONCE via Accessibility APIs,
/// fits it into the client's viewport proportions, and restores all modified windows on exit/disconnect/quit.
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

    public enum PostSettleAdjustment: Sendable, Equatable {
        case none
        case refitWindow(width: Int, height: Int, maxHeight: Int? = nil)
        case resizeVirtualDisplay(width: Int, height: Int)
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

    public nonisolated static let minWindowDimension: CGFloat = 360.0
    public nonisolated static let frameSettleTolerance: CGFloat = 6.0
    public nonisolated static let fallbackMenuBarHeight: CGFloat = 30.0
    private nonisolated static let aspectRatioOverflowFactor: Double = 1.012
    private nonisolated static let minSupportedAspectRatio: Double = 0.25

    private nonisolated static let savedFramesRegistry = OSAllocatedUnfairLock<[UInt32: SavedWindowFrame]>(initialState: [:])

    private let isDryRun: Bool
    private var savedFrames: [UInt32: SavedWindowFrame] = [:]

    public init(isDryRun: Bool = false) {
        self.isDryRun = isDryRun
        if !isDryRun { ProcessFailSafe.installIfNeeded() }
    }

    public var hasSavedFrames: Bool { !savedFrames.isEmpty }
    public func savedFrame(for windowID: UInt32) -> SavedWindowFrame? { savedFrames[windowID] }

    private func storeSavedFrame(_ saved: SavedWindowFrame) {
        savedFrames[saved.windowID] = saved
        if !isDryRun { Self.savedFramesRegistry.withLock { $0[saved.windowID] = saved } }
    }

    private func takeSavedFrame(for windowID: UInt32) -> SavedWindowFrame? {
        let removed = savedFrames.removeValue(forKey: windowID)
        if !isDryRun { _ = Self.savedFramesRegistry.withLock { $0.removeValue(forKey: windowID) } }
        return removed
    }

    private func takeAllSavedFrames() -> [SavedWindowFrame] {
        let all = Array(savedFrames.values)
        savedFrames.removeAll()
        if !isDryRun { Self.savedFramesRegistry.withLock { $0.removeAll() } }
        return all
    }

    public nonisolated static func emergencyRestoreAllFrames() {
        let remaining = savedFramesRegistry.withLock { map -> [SavedWindowFrame] in
            defer { map.removeAll() }
            return Array(map.values)
        }
        remaining.forEach(restoreSavedFrame)
    }

    // MARK: - Pure Geometry

    /// Computes a clamped target window frame filling `visibleDisplayBounds` at the exact requested aspect ratio.
    public nonisolated static func computeTargetFrame(
        requestedWidth: Int,
        requestedHeight: Int,
        visibleDisplayBounds: CGRect
    ) -> CGRect {
        let visW = max(minWindowDimension, visibleDisplayBounds.width)
        let visH = max(minWindowDimension, visibleDisplayBounds.height)
        let reqW = max(1.0, Double(requestedWidth))
        let reqH = max(1.0, Double(requestedHeight))

        let scale = min(visW / reqW, visH / reqH)
        let finalW = max(minWindowDimension, min(visW, (reqW * scale).rounded()))
        let finalH = max(minWindowDimension, min(visH, (reqH * scale).rounded()))
        let originX = (visibleDisplayBounds.origin.x + (visW - finalW) * 0.5).rounded()
        let originY = (visibleDisplayBounds.origin.y + (visH - finalH) * 0.5).rounded()
        return CGRect(x: originX, y: originY, width: finalW, height: finalH)
    }

    public nonisolated static func evaluatePostSettleAdjustment(
        settledFrame: CGRect,
        targetFrame: CGRect,
        requestedWidth: Int,
        requestedHeight: Int,
        visibleDisplayBounds: CGRect,
        currentVirtualDisplaySize: (width: Int, height: Int)?,
        physicalDisplayLogicalHeight: Int? = nil,
        allowVerticalRefit: Bool = true
    ) -> PostSettleAdjustment {
        let tol = frameSettleTolerance
        let tolInt = Int(tol)
        let reqAspect = Double(max(1, requestedWidth)) / Double(max(1, requestedHeight))
        let settledAspect = Double(settledFrame.width) / max(1.0, Double(settledFrame.height))
        let enforcedMinWidth = settledFrame.width > targetFrame.width + tol
        let tooWideForPhone = settledAspect > reqAspect * aspectRatioOverflowFactor
        let overflowsDisplayWidth = settledFrame.width > visibleDisplayBounds.width + tol

        if !allowVerticalRefit, overflowsDisplayWidth, let currentVD = currentVirtualDisplaySize {
            let horizontalInset = max(0.0, Double(currentVD.width) - Double(visibleDisplayBounds.width))
            let rawW = Int(ceil(settledFrame.width)) + Int(ceil(horizontalInset))
            let clampedW = max(VirtualDisplayManager.minLogicalDimension, min(VirtualDisplayManager.maxLogicalDimension, (rawW + 1) & ~1))
            if clampedW > currentVD.width + tolInt {
                return .resizeVirtualDisplay(width: clampedW, height: currentVD.height)
            }
        }

        guard enforcedMinWidth || tooWideForPhone else { return .none }

        let heightFellShort = settledFrame.height + tol < targetFrame.height
        let minD = VirtualDisplayManager.minLogicalDimension
        let maxD = VirtualDisplayManager.maxLogicalDimension

        if heightFellShort, let currentVD = currentVirtualDisplaySize, let physH = physicalDisplayLogicalHeight, physH > 0 {
            let verticalInset = max(0.0, Double(currentVD.height) - Double(visibleDisplayBounds.height))
            let horizontalInset = max(0.0, Double(currentVD.width) - Double(visibleDisplayBounds.width))
            let physVisibleH = Double(physH) - verticalInset
            if physVisibleH >= minWindowDimension && physVisibleH < Double(targetFrame.height) - tol {
                var rawW = Int((physVisibleH * reqAspect).rounded()) & ~1
                if !allowVerticalRefit {
                    let minFitW = (Int(ceil(settledFrame.width + horizontalInset)) + 1) & ~1
                    rawW = max(rawW, minFitW)
                }
                let evenW = max(minD, min(maxD, rawW))
                let evenH = max(minD, min(maxD, physH & ~1))
                if evenW < currentVD.width - tolInt || evenH < currentVD.height - tolInt {
                    return .resizeVirtualDisplay(width: evenW, height: evenH)
                }
            }
        }

        if allowVerticalRefit,
           settledFrame.height + tol < visibleDisplayBounds.height,
           settledFrame.width <= visibleDisplayBounds.width + tol + 2.0 {
            let desiredH = min(Double(visibleDisplayBounds.height), (Double(settledFrame.width) / max(minSupportedAspectRatio, reqAspect)).rounded())
            if desiredH > Double(settledFrame.height) + tol {
                return .refitWindow(width: Int(ceil(settledFrame.width)), height: Int(desiredH))
            }
        }

        if heightFellShort && (enforcedMinWidth || !allowVerticalRefit) {
            let acceptedH = max(minWindowDimension, Double(settledFrame.height))
            let matchedW = max(minWindowDimension, (acceptedH * reqAspect).rounded())
            if matchedW < Double(settledFrame.width) - tol {
                let hInt = Int(acceptedH.rounded())
                return .refitWindow(width: Int(matchedW), height: hInt, maxHeight: hInt)
            }
            return .none
        }

        guard let currentVD = currentVirtualDisplaySize else { return .none }
        let verticalInset = max(0.0, Double(currentVD.height) - Double(visibleDisplayBounds.height))
        let horizontalInset = max(0.0, Double(currentVD.width) - Double(visibleDisplayBounds.width))
        let contentW = max(Int(ceil(settledFrame.width)), max(1, currentVD.width - Int(ceil(horizontalInset))))
        let neededW = max((contentW + Int(ceil(horizontalInset)) + 1) & ~1, currentVD.width)
        let neededH = Int((Double(contentW) / max(minSupportedAspectRatio, reqAspect)).rounded()) + Int(ceil(verticalInset))
        let expanded = VirtualDisplayManager.clampLogicalSize(width: min(maxD, neededW), height: min(maxD, neededH))
        if expanded.width > currentVD.width + tolInt || expanded.height > currentVD.height + tolInt {
            return .resizeVirtualDisplay(width: expanded.width, height: expanded.height)
        }
        return .none
    }

    /// Returns a clamped top-left origin when a window's actual frame overhangs `visibleDisplayBounds`, or `nil` if already inside.
    public nonisolated static func clampedOriginInsideDisplay(
        actualFrame: CGRect,
        visibleDisplayBounds: CGRect
    ) -> CGPoint? {
        let x = max(visibleDisplayBounds.minX, min(actualFrame.origin.x, visibleDisplayBounds.maxX - actualFrame.width)).rounded()
        let y = max(visibleDisplayBounds.minY, min(actualFrame.origin.y, visibleDisplayBounds.maxY - actualFrame.height)).rounded()
        guard abs(x - actualFrame.origin.x) > 1.0 || abs(y - actualFrame.origin.y) > 1.0 else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// Converts AppKit `NSScreen` `(frame, visibleFrame)` chrome insets into CoreGraphics top-left usable bounds.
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
            width: max(minWindowDimension, fullFrame.width - left - right),
            height: max(minWindowDimension, fullFrame.height - top - bottom)
        )
    }

    public static func visibleDisplayBounds(for displayID: CGDirectDisplayID) -> CGRect {
        let full = CGDisplayBounds(displayID)
        guard full.width > 0 && full.height > 0 else {
            let fb = JustRemoteProtocol.fallbackDisplayBounds
            return CGRect(x: fb.origin.x, y: fb.origin.y + fallbackMenuBarHeight, width: fb.width, height: max(minWindowDimension, fb.height - fallbackMenuBarHeight))
        }
        if let screen = MacOSWindowing.matchedNSScreen(for: displayID) {
            return visibleBounds(fullFrame: full, screenFrame: screen.frame, visibleScreenFrame: screen.visibleFrame)
        }
        let top: CGFloat = (displayID == CGMainDisplayID() || full.origin.y == 0) ? fallbackMenuBarHeight : 0
        return CGRect(x: full.origin.x, y: full.origin.y + top, width: max(minWindowDimension, full.width), height: max(minWindowDimension, full.height - top))
    }

    public static func verticalChromeInset(for displayID: CGDirectDisplayID, isVirtualDisplay: Bool? = nil) -> Int {
        let targetIsVirtual = isVirtualDisplay ?? VirtualDisplayManager.isVirtualDisplay(displayID)
        if let screen = MacOSWindowing.matchedNSScreen(for: displayID) {
            let rawTop = max(0, (screen.frame.maxY - screen.visibleFrame.maxY).rounded())
            let bottom = max(0, (screen.visibleFrame.minY - screen.frame.minY).rounded())
            let effectiveTop = targetIsVirtual ? rawTop : (rawTop > 0 ? min(fallbackMenuBarHeight, rawTop) : 0)
            return max(0, Int((effectiveTop + bottom).rounded()))
        }
        let full = CGDisplayBounds(displayID)
        return (displayID == CGMainDisplayID() || full.origin.y == 0) ? Int(fallbackMenuBarHeight) : 0
    }

    /// Adds `verticalChromeInset` (Menu Bar + visible Dock) up front so usable workspace matches `(requestedWidth, requestedHeight)`.
    public nonisolated static func focusModeVirtualDisplaySize(
        requestedWidth: Int,
        requestedHeight: Int,
        verticalChromeInset: Int
    ) -> (width: Int, height: Int) {
        let base = VirtualDisplayManager.clampLogicalSize(width: requestedWidth, height: requestedHeight)
        let inset = max(0, verticalChromeInset)
        guard inset > 0 else { return base }
        let evenH = min(VirtualDisplayManager.maxLogicalDimension, (base.height + inset + 1) & ~1)
        return (base.width, max(VirtualDisplayManager.minLogicalDimension, evenH))
    }

    // MARK: - Accessibility Operations

    @discardableResult
    public func focusAndFit(
        window: WindowInfo,
        requestedWidth: Int,
        requestedHeight: Int,
        visibleDisplayBounds: CGRect
    ) -> FocusFitOutcome {
        for otherID in Array(savedFrames.keys) where otherID != window.id {
            restore(windowID: otherID)
        }
        let targetFrame = Self.computeTargetFrame(
            requestedWidth: requestedWidth,
            requestedHeight: requestedHeight,
            visibleDisplayBounds: visibleDisplayBounds
        )
        if isDryRun {
            if savedFrames[window.id] == nil {
                storeSavedFrame(SavedWindowFrame(windowID: window.id, ownerPID: window.ownerPID ?? 0, title: window.title, originalFrame: window.logicalBounds))
            }
            return FocusFitOutcome(applied: true, targetFrame: targetFrame, actualFrame: targetFrame)
        }

        guard AXIsProcessTrusted(), let pid = window.ownerPID else {
            return FocusFitOutcome(applied: false, targetFrame: targetFrame, actualFrame: window.logicalBounds)
        }
        let liveFrame = MacOSWindowing.queryWindowBounds(windowID: CGWindowID(window.id)) ?? window.logicalBounds
        guard let axWindow = Self.locateAXWindow(pid: pid, windowID: CGWindowID(window.id), title: window.title, expectedFrame: liveFrame) else {
            return FocusFitOutcome(applied: false, targetFrame: targetFrame, actualFrame: liveFrame)
        }

        let wasAlreadySaved = savedFrames[window.id] != nil
        if !wasAlreadySaved {
            storeSavedFrame(SavedWindowFrame(
                windowID: window.id,
                ownerPID: pid,
                title: window.title,
                originalFrame: MacOSWindowing.readAXFrame(axWindow) ?? liveFrame
            ))
        }

        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
        let applied = Self.applyAXFrame(axWindow, frame: targetFrame)
        if !applied && !wasAlreadySaved { _ = takeSavedFrame(for: window.id) }
        var actualFrame = MacOSWindowing.readAXFrame(axWindow) ?? targetFrame
        if applied {
            actualFrame = Self.clampAXOriginIfNeeded(axWindow, actualFrame: actualFrame, visibleDisplayBounds: visibleDisplayBounds)
        }
        return FocusFitOutcome(applied: applied, targetFrame: targetFrame, actualFrame: actualFrame)
    }

    @discardableResult
    public func clampOriginInsideDisplayIfNeeded(
        window: WindowInfo,
        liveFrame: CGRect,
        visibleDisplayBounds: CGRect
    ) -> CGRect {
        guard !isDryRun, AXIsProcessTrusted(), let pid = window.ownerPID,
              Self.clampedOriginInsideDisplay(actualFrame: liveFrame, visibleDisplayBounds: visibleDisplayBounds) != nil,
              let axWindow = Self.locateAXWindow(pid: pid, windowID: CGWindowID(window.id), title: window.title, expectedFrame: liveFrame) else {
            return liveFrame
        }
        return Self.clampAXOriginIfNeeded(axWindow, actualFrame: liveFrame, visibleDisplayBounds: visibleDisplayBounds)
    }

    public func restore(windowID: UInt32) {
        guard let saved = takeSavedFrame(for: windowID), !isDryRun else { return }
        Self.restoreSavedFrame(saved)
    }

    public func restoreAll() {
        let all = takeAllSavedFrames()
        guard !isDryRun else { return }
        all.forEach(Self.restoreSavedFrame)
    }

    private nonisolated static func restoreSavedFrame(_ saved: SavedWindowFrame) {
        guard AXIsProcessTrusted(), saved.ownerPID > 0,
              let liveFrame = MacOSWindowing.queryWindowBounds(windowID: CGWindowID(saved.windowID)),
              let axWindow = locateAXWindow(pid: saved.ownerPID, windowID: CGWindowID(saved.windowID), title: saved.title, expectedFrame: liveFrame) else {
            return
        }
        _ = applyAXFrame(axWindow, frame: saved.originalFrame)
    }

    public nonisolated static func locateAXWindow(
        pid: pid_t,
        windowID: CGWindowID? = nil,
        title: String,
        expectedFrame: CGRect
    ) -> AXUIElement? {
        let axWindows = MacOSWindowing.copyAXWindows(for: pid)
        guard !axWindows.isEmpty else { return nil }
        if let targetID = windowID, targetID != 0,
           let exact = axWindows.first(where: { MacOSWindowing.windowID(for: $0) == targetID }) {
            return exact
        }
        var best: (element: AXUIElement, score: Double, geomDelta: Double)?
        for candidate in axWindows {
            let geomDelta: Double = MacOSWindowing.readAXFrame(candidate).map {
                abs(Double($0.origin.x - expectedFrame.origin.x))
                    + abs(Double($0.origin.y - expectedFrame.origin.y))
                    + abs(Double($0.width - expectedFrame.width))
                    + abs(Double($0.height - expectedFrame.height))
            } ?? 5000.0
            let titlePenalty = (!title.isEmpty && MacOSWindowing.copyAXString(candidate, kAXTitleAttribute as CFString) != title) ? 6.0 : 0.0
            let score = geomDelta + titlePenalty
            if best == nil || score < best!.score {
                best = (candidate, score, geomDelta)
            }
        }
        return (best?.geomDelta ?? .infinity) <= 120.0 ? best?.element : nil
    }

    @discardableResult
    private nonisolated static func applyAXFrame(_ axWindow: AXUIElement, frame: CGRect) -> Bool {
        var pos = frame.origin
        var size = frame.size
        guard let posVal = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize, &size) else { return false }
        let p1 = AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posVal)
        let s1 = AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, sizeVal)
        _ = AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posVal)
        return p1 == .success || s1 == .success
    }

    private nonisolated static func clampAXOriginIfNeeded(
        _ axWindow: AXUIElement,
        actualFrame: CGRect,
        visibleDisplayBounds: CGRect
    ) -> CGRect {
        guard var pos = clampedOriginInsideDisplay(actualFrame: actualFrame, visibleDisplayBounds: visibleDisplayBounds),
              let posVal = AXValueCreate(.cgPoint, &pos) else { return actualFrame }
        _ = AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, posVal)
        return MacOSWindowing.readAXFrame(axWindow) ?? CGRect(origin: pos, size: actualFrame.size)
    }
}
