import AppKit
import CGVirtualDisplayShim
import CoreGraphics
import Darwin
import Foundation
import os

/// Unified process-wide fail-safe restoring mirrored displays, resized windows, muted speakers,
/// and virtual microphone default input on `NSApplication.willTerminateNotification`, `SIGTERM`, and `SIGINT`.
public enum ProcessFailSafe {
    private struct State {
        var observerInstalled = false
        var signalsInstalled = false
        var externalSignalOwner = false
    }
    private static let stateLock = OSAllocatedUnfairLock(initialState: State())
    private static let signalSourcesLock = OSAllocatedUnfairLock<[DispatchSourceSignal]>(initialState: [])

    /// Lets CLI modes (e.g. `--headless`) own `SIGTERM`/`SIGINT` graceful shutdown without competing signal sources.
    public static func deferSignalsToCaller() {
        let hadSignals = stateLock.withLock { state -> Bool in
            state.externalSignalOwner = true
            let had = state.signalsInstalled
            state.signalsInstalled = false
            return had
        }
        guard hadSignals else { return }
        let sources = signalSourcesLock.withLock { list -> [DispatchSourceSignal] in
            defer { list.removeAll() }
            return list
        }
        sources.forEach { $0.cancel() }
    }

    public static func installIfNeeded() {
        let (needObserver, needSignals) = stateLock.withLock { state -> (Bool, Bool) in
            let obs = !state.observerInstalled
            if obs { state.observerInstalled = true }
            let sig = !state.signalsInstalled && !state.externalSignalOwner
            if sig { state.signalsInstalled = true }
            return (obs, sig)
        }

        if needObserver {
            _ = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { _ in restoreAll() }
        }

        if needSignals {
            let sources = [SIGTERM, SIGINT].map { sig -> DispatchSourceSignal in
                signal(sig, SIG_IGN)
                let src = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .userInteractive))
                src.setEventHandler { @Sendable in
                    restoreAll()
                    signal(sig, SIG_DFL)
                    raise(sig)
                }
                src.resume()
                return src
            }
            signalSourcesLock.withLock { $0 = sources }
        }
    }

    public static func restoreAll() {
        VirtualDisplayManager.emergencyRestoreAllMirrors()
        WindowFocusManager.emergencyRestoreAllFrames()
        MacAudioMuter.emergencyRestoreAllMutedDevices()
        VirtualMicBridge.emergencyRestoreDefaultInput()
    }
}

/// Manages an on-demand 2× Retina HiDPI adaptive virtual display matching iPhone / iPhone Duo's exact viewport aspect ratio.
/// Mirrors the active physical display onto the virtual master with explicit 2× HiDPI mode pinning,
/// and cleanly restores the physical display on disable, disconnect, app quit, or `SIGTERM`/`SIGINT`.
@MainActor
public final class VirtualDisplayManager {
    public struct ActiveSpec: Sendable, Equatable {
        public let displayID: CGDirectDisplayID
        public let logicalWidth: Int
        public let logicalHeight: Int
        public let pixelWidth: Int
        public let pixelHeight: Int
    }

    public nonisolated static let minLogicalDimension: Int = 380
    public nonisolated static let maxLogicalDimension: Int = 1920
    public nonisolated static let displayName: String = "JustRemote · iPhone Duo"
    public nonisolated static let virtualDisplayVendorID: UInt32 = 0x4A52 // "JR"

    private nonisolated static let activeMirrorsLock = OSAllocatedUnfairLock<Set<CGDirectDisplayID>>(initialState: [])

    private var display: CGVirtualDisplay?
    private let callbackQueue = DispatchQueue(label: "com.sunwujie.justremote.virtual-display", qos: .utility)
    private let mirroredPhysicalLock = OSAllocatedUnfairLock<(virtualID: CGDirectDisplayID, physicalID: CGDirectDisplayID)?>(initialState: nil)
    private var physicalLogicalSizes: [CGDirectDisplayID: (width: Int, height: Int)] = [:]
    public private(set) var activeSpec: ActiveSpec?

    public init() { ProcessFailSafe.installIfNeeded() }

    deinit {
        if let pair = mirroredPhysicalLock.withLock({ state -> (virtualID: CGDirectDisplayID, physicalID: CGDirectDisplayID)? in
            defer { state = nil }
            return state
        }) {
            Self.unmirrorPhysicalDisplay(pair.physicalID)
        }
    }

    public var isActive: Bool { display != nil && activeSpec != nil }

    public var mirroredPhysicalDisplayID: CGDirectDisplayID? {
        mirroredPhysicalLock.withLock { $0?.physicalID }
    }

    /// Last observed native unmirrored logical size of the currently mirrored physical display.
    public var mirroredPhysicalLogicalSize: (width: Int, height: Int)? {
        mirroredPhysicalDisplayID.flatMap { physicalLogicalSizes[$0] }
    }

    /// True if CoreGraphics confirms the active virtual display is currently mirrored with its physical display.
    public var isMirrorConfirmed: Bool {
        guard let vdID = activeSpec?.displayID, vdID != 0,
              let physicalID = mirroredPhysicalDisplayID, physicalID != 0 else {
            return false
        }
        return Self.isMirrorRelationshipActive(physicalID: physicalID, virtualID: vdID)
    }

    public nonisolated static func isVirtualDisplay(_ displayID: CGDirectDisplayID) -> Bool {
        displayID != 0 && CGDisplayVendorNumber(displayID) == virtualDisplayVendorID
    }

    /// True when `physicalDisplayID` is not currently mirroring a JustRemote virtual display,
    /// so its current logical bounds reflect the native physical monitor height (even if two physical displays mirror each other).
    public nonisolated static func shouldCaptureNativePhysicalSize(
        mirrorsDisplayID: CGDirectDisplayID,
        primaryDisplayID: CGDirectDisplayID,
        isVirtual: (CGDirectDisplayID) -> Bool = isVirtualDisplay
    ) -> Bool {
        !isVirtual(mirrorsDisplayID) && !isVirtual(primaryDisplayID)
    }

    public nonisolated static func isMirrorRelationshipActive(
        physicalID: CGDirectDisplayID,
        virtualID: CGDirectDisplayID
    ) -> Bool {
        guard physicalID != 0, virtualID != 0, physicalID != virtualID,
              CGDisplayIsInMirrorSet(virtualID) != 0 else { return false }
        return CGDisplayMirrorsDisplay(physicalID) == virtualID
            || CGDisplayPrimaryDisplay(physicalID) == virtualID
            || CGDisplayMirrorsDisplay(virtualID) == physicalID
    }

    /// Resolves a real online physical display ID to mirror onto the virtual display, excluding JustRemote's own virtual displays.
    public nonisolated static func resolvePhysicalDisplayID(
        preferred: CGDirectDisplayID?,
        onlineDisplays: [CGDirectDisplayID]? = nil,
        mainDisplayID: CGDirectDisplayID = CGMainDisplayID(),
        isVirtual: (CGDirectDisplayID) -> Bool = isVirtualDisplay,
        isBuiltin: (CGDirectDisplayID) -> Bool = { CGDisplayIsBuiltin($0) != 0 }
    ) -> CGDirectDisplayID? {
        let displays: [CGDirectDisplayID]
        if let onlineDisplays {
            displays = onlineDisplays
        } else {
            var count: UInt32 = 0
            guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
            var buffer = [CGDirectDisplayID](repeating: 0, count: Int(count))
            guard CGGetOnlineDisplayList(count, &buffer, &count) == .success else { return nil }
            displays = Array(buffer.prefix(Int(count)))
        }

        let physical = displays.filter { $0 != 0 && !isVirtual($0) }
        guard !physical.isEmpty else { return nil }
        if let preferred, preferred != 0, physical.contains(preferred) { return preferred }
        if mainDisplayID != 0, physical.contains(mainDisplayID) { return mainDisplayID }
        return physical.first(where: isBuiltin) ?? physical.first
    }

    public nonisolated static func emergencyRestoreAllMirrors() {
        let physicalIDs = activeMirrorsLock.withLock { ids -> Set<CGDirectDisplayID> in
            defer { ids.removeAll() }
            return ids
        }
        physicalIDs.forEach(unmirrorPhysicalDisplay)
    }

    /// Clamps requested logical dimensions into `[380, 1920]` while preserving aspect ratio and even 2-pixel alignment.
    public nonisolated static func clampLogicalSize(width: Int, height: Int) -> (width: Int, height: Int) {
        var w = Double(max(1, width))
        var h = Double(max(1, height))
        let maxLimit = Double(maxLogicalDimension)
        let minLimit = Double(minLogicalDimension)

        let maxSide = max(w, h)
        if maxSide > maxLimit {
            let s = maxLimit / maxSide
            w *= s; h *= s
        }
        let minSide = min(w, h)
        if minSide < minLimit {
            let up = minLimit / minSide
            w *= up; h *= up
            let newMax = max(w, h)
            if newMax > maxLimit {
                let down = maxLimit / newMax
                w *= down; h *= down
            }
        }
        return (
            max(minLogicalDimension, min(maxLogicalDimension, Int(w.rounded()) & ~1)),
            max(minLogicalDimension, min(maxLogicalDimension, Int(h.rounded()) & ~1))
        )
    }

    /// Creates (or dynamically resizes without recreation) a 2× Retina HiDPI virtual display.
    public func enableOrResize(logicalWidth: Int, logicalHeight: Int) -> (spec: ActiveSpec, created: Bool)? {
        let clamped = Self.clampLogicalSize(width: logicalWidth, height: logicalHeight)
        if let existing = activeSpec, display != nil,
           existing.logicalWidth == clamped.width, existing.logicalHeight == clamped.height {
            return (existing, false)
        }

        // Recreate on Landscape <-> Portrait flip so `sizeInMillimeters` matches orientation for true 2× HiDPI.
        if let old = activeSpec, (old.logicalWidth >= old.logicalHeight) != (clamped.width >= clamped.height) {
            disable(preservePhysicalSizeCache: true)
        }

        let createdNow: Bool
        let targetDisplay: CGVirtualDisplay
        if let existing = display {
            targetDisplay = existing
            createdNow = false
        } else {
            guard NSClassFromString("CGVirtualDisplay") != nil else { return nil }
            let descriptor = CGVirtualDisplayDescriptor()
            descriptor.name = Self.displayName
            descriptor.vendorID = Self.virtualDisplayVendorID
            descriptor.productID = 0x0100
            descriptor.serialNum = 0x20260001
            descriptor.sizeInMillimeters = CGSize(
                width: max(80.0, Double(clamped.width) * 0.14),
                height: max(80.0, Double(clamped.height) * 0.14)
            )
            descriptor.maxPixelsWide = 3840
            descriptor.maxPixelsHigh = 3840
            descriptor.redPrimary = CGPoint(x: 0.6400, y: 0.3300)
            descriptor.greenPrimary = CGPoint(x: 0.3000, y: 0.6000)
            descriptor.bluePrimary = CGPoint(x: 0.1500, y: 0.0600)
            descriptor.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
            descriptor.queue = callbackQueue
            let physicalLock = mirroredPhysicalLock
            descriptor.terminationHandler = { terminatedDisplay, _ in
                guard let terminatedID = (terminatedDisplay as? CGVirtualDisplay)?.displayID, terminatedID != 0 else { return }
                if let physicalID = physicalLock.withLock({ pair -> CGDirectDisplayID? in
                    guard let current = pair, current.virtualID == terminatedID else { return nil }
                    pair = nil
                    return current.physicalID
                }) {
                    Self.unmirrorPhysicalDisplay(physicalID)
                }
            }
            guard let created = CGVirtualDisplay(descriptor: descriptor), created.displayID != 0 else { return nil }
            display = created
            targetDisplay = created
            createdNow = true
        }

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.rotation = 0
        settings.modes = [CGVirtualDisplayMode(width: UInt(clamped.width), height: UInt(clamped.height), refreshRate: 60.0)]
        guard targetDisplay.apply(settings) else {
            if createdNow { display = nil; activeSpec = nil }
            return nil
        }

        let spec = ActiveSpec(
            displayID: targetDisplay.displayID,
            logicalWidth: clamped.width,
            logicalHeight: clamped.height,
            pixelWidth: clamped.width * 2,
            pixelHeight: clamped.height * 2
        )
        activeSpec = spec
        return (spec, createdNow)
    }

    /// Atomically pins `vdID` to the exact 2× HiDPI mode and mirrors `physicalDisplayID` onto `vdID`.
    @discardableResult
    public func attachMirrorAndPinHiDPIMode(
        physicalDisplayID: CGDirectDisplayID,
        requireHiDPI: Bool = false
    ) -> Bool {
        guard let spec = activeSpec, spec.displayID != 0,
              physicalDisplayID != 0, physicalDisplayID != spec.displayID,
              !Self.isVirtualDisplay(physicalDisplayID) else { return false }
        let vdID = spec.displayID

        if physicalLogicalSizes[physicalDisplayID] == nil,
           Self.shouldCaptureNativePhysicalSize(
               mirrorsDisplayID: CGDisplayMirrorsDisplay(physicalDisplayID),
               primaryDisplayID: CGDisplayPrimaryDisplay(physicalDisplayID)
           ) {
            let b = CGDisplayBounds(physicalDisplayID)
            let w = Int(b.width.rounded()), h = Int(b.height.rounded())
            if w > 0 && h > 0 { physicalLogicalSizes[physicalDisplayID] = (w, h) }
        }
        if let prev = mirroredPhysicalLock.withLock({ $0?.physicalID }), prev != physicalDisplayID {
            Self.unmirrorPhysicalDisplay(prev)
        }

        let exactMode = Self.findBestHiDPIMode(for: vdID, spec: spec, requireHiDPI: requireHiDPI)
        if requireHiDPI && exactMode == nil { return false }

        let attached = Self.withDisplayConfig { config in
            if let exactMode { _ = CGConfigureDisplayWithDisplayMode(config, vdID, exactMode, nil) }
            return CGConfigureDisplayMirrorOfDisplay(config, physicalDisplayID, vdID) == .success
        }
        guard attached else { return false }

        mirroredPhysicalLock.withLock { $0 = (virtualID: vdID, physicalID: physicalDisplayID) }
        _ = Self.activeMirrorsLock.withLock { $0.insert(physicalDisplayID) }

        // Re-pin exact 2× HiDPI if macOS mirror negotiator downgraded logical/pixel mode.
        if let exactMode, let live = CGDisplayCopyDisplayMode(vdID),
           (live.width != spec.logicalWidth || live.height != spec.logicalHeight
                || live.pixelWidth < spec.pixelWidth || live.pixelHeight < spec.pixelHeight) {
            _ = Self.withDisplayConfig { CGConfigureDisplayWithDisplayMode($0, vdID, exactMode, nil) == .success }
        }

        func rollback() {
            mirroredPhysicalLock.withLock { if $0?.virtualID == vdID { $0 = nil } }
            Self.unmirrorPhysicalDisplay(physicalDisplayID)
        }

        guard Self.isMirrorRelationshipActive(physicalID: physicalDisplayID, virtualID: vdID) else {
            rollback()
            return false
        }
        if requireHiDPI {
            guard let live = CGDisplayCopyDisplayMode(vdID),
                  abs(live.width - spec.logicalWidth) <= 4,
                  abs(live.height - spec.logicalHeight) <= 4,
                  live.pixelWidth >= spec.pixelWidth - 4,
                  live.pixelHeight >= spec.pixelHeight - 4 else {
                rollback()
                return false
            }
        }
        return true
    }

    public func liveDimensions() -> (logicalWidth: Int, logicalHeight: Int, pixelWidth: Int, pixelHeight: Int)? {
        guard let vdID = activeSpec?.displayID, vdID != 0 else { return nil }
        let m = MacOSWindowing.displayMetrics(for: vdID, fallbackPixelWidth: 1, fallbackPixelHeight: 1)
        return (m.logicalW, m.logicalH, m.pixelW, m.pixelH)
    }

    public func disable(preservePhysicalSizeCache: Bool = false) {
        if let pair = mirroredPhysicalLock.withLock({ state -> (virtualID: CGDirectDisplayID, physicalID: CGDirectDisplayID)? in
            defer { state = nil }
            return state
        }) {
            Self.unmirrorPhysicalDisplay(pair.physicalID)
        }
        display = nil
        activeSpec = nil
        if !preservePhysicalSizeCache { physicalLogicalSizes.removeAll() }
    }

    private nonisolated static func withDisplayConfig(_ configure: (CGDisplayConfigRef) -> Bool) -> Bool {
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else { return false }
        guard configure(config) else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    private nonisolated static func findBestHiDPIMode(
        for displayID: CGDirectDisplayID,
        spec: ActiveSpec,
        requireHiDPI: Bool
    ) -> CGDisplayMode? {
        let opts: [CFString: Any] = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any]
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, opts as CFDictionary) as? [CGDisplayMode],
              !modes.isEmpty else { return nil }

        func rank(_ m: CGDisplayMode) -> Int {
            let isHiDPI = m.pixelWidth > m.width && m.pixelHeight > m.height
            if m.width == spec.logicalWidth && m.height == spec.logicalHeight {
                if m.pixelWidth == spec.pixelWidth && m.pixelHeight == spec.pixelHeight { return 4 }
                if isHiDPI { return 3 }
            }
            if requireHiDPI { return 0 }
            if m.pixelWidth == spec.pixelWidth && m.pixelHeight == spec.pixelHeight { return 2 }
            return 1
        }
        guard let best = modes.max(by: { rank($0) < rank($1) }), rank(best) > 0 else { return nil }
        return best
    }

    private nonisolated static func unmirrorPhysicalDisplay(_ physicalID: CGDirectDisplayID) {
        guard physicalID != 0 else { return }
        _ = activeMirrorsLock.withLock { $0.remove(physicalID) }
        _ = withDisplayConfig { CGConfigureDisplayMirrorOfDisplay($0, physicalID, kCGNullDirectDisplay) == .success }
    }
}
