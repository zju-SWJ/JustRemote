import AppKit
import CGVirtualDisplayShim
import CoreGraphics
import Darwin
import Foundation
import os

/// Manages an on-demand 2× Retina HiDPI adaptive virtual display matching iPhone / iPhone Duo's exact viewport aspect ratio.
/// Mirrors the active physical display onto the virtual master (BetterDisplay / Ferry technique) with explicit HiDPI
/// `CGConfigureDisplayWithDisplayMode` pinning so macOS atomically brings the real Menu Bar, working Dock, and all open
/// windows into the exact requested aspect ratio — and 100% cleanly reverts on disable, disconnect, app quit, or `SIGTERM`/`SIGINT`.
@MainActor
public final class VirtualDisplayManager {
    public struct ActiveSpec: Sendable, Equatable {
        public let displayID: CGDirectDisplayID
        public let logicalWidth: Int
        public let logicalHeight: Int
        public let pixelWidth: Int
        public let pixelHeight: Int
    }

    public nonisolated static let minLogicalDimension: Int = 640
    public nonisolated static let maxLogicalDimension: Int = 1920
    public nonisolated static let displayName: String = "JustRemote · iPhone Duo"

    /// Process-wide fail-safe registry of mirrored physical display IDs so `willTerminate` / `SIGTERM` / `SIGINT`
    /// can always un-mirror physical monitors even during abrupt shutdown.
    private nonisolated static let activeMirrorsLock = OSAllocatedUnfairLock<Set<CGDirectDisplayID>>(initialState: [])
    private nonisolated static let signalHandlersLock = OSAllocatedUnfairLock<[DispatchSourceSignal]>(initialState: [])
    private nonisolated static let didInstallSignalHandlers = OSAllocatedUnfairLock<Bool>(initialState: false)

    private var display: CGVirtualDisplay?
    private let callbackQueue = DispatchQueue(label: "com.sunwujie.justremote.virtual-display", qos: .utility)
    private let mirroredPhysicalLock = OSAllocatedUnfairLock<CGDirectDisplayID?>(initialState: nil)
    public private(set) var activeSpec: ActiveSpec?

    public init() {
        Self.installProcessFailSafeIfNeeded()
    }

    deinit {
        if let physicalID = mirroredPhysicalLock.withLock({ id -> CGDirectDisplayID? in
            let current = id
            id = nil
            return current
        }) {
            Self.unmirrorPhysicalDisplay(physicalID)
        }
    }

    public var isActive: Bool {
        display != nil && activeSpec != nil
    }

    public var mirroredPhysicalDisplayID: CGDirectDisplayID? {
        mirroredPhysicalLock.withLock { $0 }
    }

    /// Emergency fail-safe: un-mirrors every physical display ever mirrored by this process.
    public nonisolated static func emergencyRestoreAllMirrors() {
        let physicalIDs = activeMirrorsLock.withLock { ids -> Set<CGDirectDisplayID> in
            let copy = ids
            ids.removeAll()
            return copy
        }
        for physicalID in physicalIDs {
            unmirrorPhysicalDisplay(physicalID)
        }
    }

    private static func installProcessFailSafeIfNeeded() {
        let shouldInstall = didInstallSignalHandlers.withLock { installed -> Bool in
            if installed { return false }
            installed = true
            return true
        }
        guard shouldInstall else { return }

        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            Self.emergencyRestoreAllMirrors()
        }

        var sources: [DispatchSourceSignal] = []
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.global(qos: .userInteractive))
            src.setEventHandler {
                Self.emergencyRestoreAllMirrors()
                MacAudioMuter.emergencyRestoreAllMutedDevices()
                signal(sig, SIG_DFL)
                raise(sig)
            }
            src.resume()
            sources.append(src)
        }
        let installedSources = sources
        signalHandlersLock.withLock { $0 = installedSources }
    }

    /// Clamps requested logical dimensions into `[640, 1920]` while preserving aspect ratio and even 2-pixel alignment.
    public nonisolated static func clampLogicalSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let rawW = Double(max(1, width))
        let rawH = Double(max(1, height))
        var scale = 1.0

        let maxSide = max(rawW, rawH)
        if maxSide > Double(maxLogicalDimension) {
            scale = Double(maxLogicalDimension) / maxSide
        }
        var w = rawW * scale
        var h = rawH * scale

        let minSide = min(w, h)
        if minSide < Double(minLogicalDimension) {
            let up = Double(minLogicalDimension) / minSide
            w *= up
            h *= up
            // Re-cap if extreme aspect ratio pushed long side past maxLogicalDimension
            let newMax = max(w, h)
            if newMax > Double(maxLogicalDimension) {
                let down = Double(maxLogicalDimension) / newMax
                w *= down
                h *= down
            }
        }

        let clampedW = max(minLogicalDimension, min(maxLogicalDimension, Int(w.rounded()) & ~1))
        let clampedH = max(minLogicalDimension, min(maxLogicalDimension, Int(h.rounded()) & ~1))
        return (clampedW, clampedH)
    }

    /// Creates (or dynamically resizes without recreation) a 2× Retina HiDPI virtual display.
    /// Returns `(spec, wasNewlyCreated)` or `nil` if creation failed.
    public func enableOrResize(logicalWidth: Int, logicalHeight: Int) -> (spec: ActiveSpec, created: Bool)? {
        let clamped = Self.clampLogicalSize(width: logicalWidth, height: logicalHeight)
        let pixelW = clamped.width * 2
        let pixelH = clamped.height * 2

        // Idempotent fast path: avoid touching WindowServer if exact logical size is already active.
        if let existingSpec = activeSpec,
           display != nil,
           existingSpec.logicalWidth == clamped.width,
           existingSpec.logicalHeight == clamped.height {
            return (existingSpec, false)
        }

        let createdNow: Bool
        let targetDisplay: CGVirtualDisplay

        // If orientation flipped (Landscape <-> Portrait), recreate CGVirtualDisplay cleanly so
        // `descriptor.sizeInMillimeters` matches the new aspect ratio and macOS generates true 2× HiDPI modes!
        let orientationFlipped: Bool = {
            guard let old = activeSpec else { return false }
            let oldLandscape = old.logicalWidth >= old.logicalHeight
            let newLandscape = clamped.width >= clamped.height
            return oldLandscape != newLandscape
        }()
        if orientationFlipped {
            disable()
        }

        if let existing = display {
            targetDisplay = existing
            createdNow = false
        } else {
            guard NSClassFromString("CGVirtualDisplay") != nil else {
                return nil
            }
            let descriptor = CGVirtualDisplayDescriptor()
            descriptor.name = Self.displayName
            descriptor.vendorID = 0x4A52 // "JR"
            descriptor.productID = 0x0100
            descriptor.serialNum = 0x20260001
            // Proportional physical dimensions ensure macOS preserves exact 1:1 square pixels for any aspect ratio.
            descriptor.sizeInMillimeters = CGSize(
                width: max(80.0, Double(clamped.width) * 0.14),
                height: max(80.0, Double(clamped.height) * 0.14)
            )
            descriptor.maxPixelsWide = 3840
            descriptor.maxPixelsHigh = 3840
            // Standard sRGB / D65 color primaries
            descriptor.redPrimary = CGPoint(x: 0.6400, y: 0.3300)
            descriptor.greenPrimary = CGPoint(x: 0.3000, y: 0.6000)
            descriptor.bluePrimary = CGPoint(x: 0.1500, y: 0.0600)
            descriptor.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
            descriptor.queue = callbackQueue
            let physicalLock = mirroredPhysicalLock
            descriptor.terminationHandler = { _, _ in
                if let physicalID = physicalLock.withLock({ id -> CGDirectDisplayID? in
                    let current = id
                    id = nil
                    return current
                }) {
                    Self.unmirrorPhysicalDisplay(physicalID)
                }
            }

            guard let created = CGVirtualDisplay(descriptor: descriptor), created.displayID != 0 else {
                return nil
            }
            self.display = created
            targetDisplay = created
            createdNow = true
        }

        // CRITICAL: With `hiDPI = 1`, `CGVirtualDisplayMode(width:height:)` takes LOGICAL POINTS (not raw pixels);
        // macOS automatically backs it with a 2× Retina framebuffer (`pixelW × pixelH`, capped by `maxPixelsWide/High`).
        // Passing ONLY the exact logical mode guarantees zero blurry 1× or mismatched aspect-ratio fallback!
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.rotation = 0
        settings.modes = [
            CGVirtualDisplayMode(width: UInt(clamped.width), height: UInt(clamped.height), refreshRate: 60.0)
        ]

        guard targetDisplay.apply(settings) else {
            if createdNow {
                self.display = nil
                self.activeSpec = nil
            }
            return nil
        }

        let spec = ActiveSpec(
            displayID: targetDisplay.displayID,
            logicalWidth: clamped.width,
            logicalHeight: clamped.height,
            pixelWidth: pixelW,
            pixelHeight: pixelH
        )
        self.activeSpec = spec
        return (spec, createdNow)
    }

    /// Atomically pins `vdID` to the exact requested 2× HiDPI mode AND mirrors `physicalDisplayID` onto `vdID`
    /// (`vdID` = mirror master) using `.forSession` display configuration so macOS brings the real Menu Bar,
    /// working Dock, and all open windows into the exact iPhone/Duo aspect ratio (never letterboxed to 16:9!).
    /// Re-verifies & re-pins 2× HiDPI AFTER mirroring attaches so macOS's mirror negotiator never downgrades Portrait to 1×!
    @discardableResult
    public func attachMirrorAndPinHiDPIMode(
        physicalDisplayID: CGDirectDisplayID,
        requireHiDPI: Bool = false
    ) -> Bool {
        guard let spec = activeSpec,
              spec.displayID != 0,
              physicalDisplayID != 0,
              physicalDisplayID != spec.displayID else {
            return false
        }
        let vdID = spec.displayID

        // If we were previously mirroring a DIFFERENT physical display, un-mirror it cleanly first.
        if let previousPhysical = mirroredPhysicalLock.withLock({ $0 }),
           previousPhysical != physicalDisplayID {
            Self.unmirrorPhysicalDisplay(previousPhysical)
        }

        let exactHiDPIMode = Self.findBestHiDPIMode(
            for: vdID,
            logicalWidth: spec.logicalWidth,
            logicalHeight: spec.logicalHeight,
            pixelWidth: spec.pixelWidth,
            pixelHeight: spec.pixelHeight,
            requireHiDPI: requireHiDPI
        )
        if requireHiDPI && exactHiDPIMode == nil {
            return false
        }

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            return false
        }

        if let mode = exactHiDPIMode {
            _ = CGConfigureDisplayWithDisplayMode(config, vdID, mode, nil)
        }
        guard CGConfigureDisplayMirrorOfDisplay(config, physicalDisplayID, vdID) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        guard CGCompleteDisplayConfiguration(config, .forSession) == .success else {
            return false
        }

        // Post-mirror HiDPI enforcement: when mirroring a Landscape physical panel onto a Portrait virtual display,
        // macOS WindowServer can momentarily downgrade the mirror set to 1× unless we explicitly re-pin 2× HiDPI!
        if let mode = exactHiDPIMode,
           let liveMode = CGDisplayCopyDisplayMode(vdID),
           (liveMode.pixelWidth < spec.pixelWidth || liveMode.pixelHeight < spec.pixelHeight) {
            var repinConfigRef: CGDisplayConfigRef?
            if CGBeginDisplayConfiguration(&repinConfigRef) == .success, let repinConfig = repinConfigRef {
                if CGConfigureDisplayWithDisplayMode(repinConfig, vdID, mode, nil) == .success {
                    _ = CGCompleteDisplayConfiguration(repinConfig, .forSession)
                } else {
                    CGCancelDisplayConfiguration(repinConfig)
                }
            }
        }

        mirroredPhysicalLock.withLock { $0 = physicalDisplayID }
        _ = Self.activeMirrorsLock.withLock { $0.insert(physicalDisplayID) }
        return true
    }

    /// Backwards-compatible alias for `attachMirrorAndPinHiDPIMode`.
    @discardableResult
    public func attachMirror(physicalDisplayID: CGDirectDisplayID) -> Bool {
        attachMirrorAndPinHiDPIMode(physicalDisplayID: physicalDisplayID)
    }

    /// Queries the live rendered logical + pixel dimensions of the active virtual display directly from CoreGraphics.
    public func liveDimensions() -> (logicalWidth: Int, logicalHeight: Int, pixelWidth: Int, pixelHeight: Int)? {
        guard let vdID = activeSpec?.displayID, vdID != 0 else { return nil }
        let bounds = CGDisplayBounds(vdID)
        let mode = CGDisplayCopyDisplayMode(vdID)
        let lw = max(1, Int(bounds.width.rounded()))
        let lh = max(1, Int(bounds.height.rounded()))
        let pw = max(lw, mode?.pixelWidth ?? lw)
        let ph = max(lh, mode?.pixelHeight ?? lh)
        return (lw, lh, pw, ph)
    }

    /// Un-mirrors the physical display first, then destroys the virtual display so macOS snaps cleanly back to native Retina.
    public func disable() {
        if let physicalID = mirroredPhysicalLock.withLock({ id -> CGDirectDisplayID? in
            let current = id
            id = nil
            return current
        }) {
            Self.unmirrorPhysicalDisplay(physicalID)
        }
        display = nil
        activeSpec = nil
    }

    private nonisolated static func findBestHiDPIMode(
        for displayID: CGDirectDisplayID,
        logicalWidth: Int,
        logicalHeight: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        requireHiDPI: Bool = false
    ) -> CGDisplayMode? {
        let options: [CFString: Any] = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any]
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, options as CFDictionary) as? [CGDisplayMode],
              !modes.isEmpty else {
            return nil
        }
        // 1. Exact 2× HiDPI match (logical == clamped && pixel == 2× clamped)
        if let exact = modes.first(where: {
            $0.width == logicalWidth && $0.height == logicalHeight &&
            $0.pixelWidth == pixelWidth && $0.pixelHeight == pixelHeight
        }) {
            return exact
        }
        // 2. Any HiDPI mode matching logical dimensions
        if let hiDPILogical = modes.first(where: {
            $0.width == logicalWidth && $0.height == logicalHeight &&
            $0.pixelWidth > $0.width && $0.pixelHeight > $0.height
        }) {
            return hiDPILogical
        }
        if requireHiDPI {
            return nil
        }
        // 3. Exact pixel match
        if let pixelMatch = modes.first(where: {
            $0.pixelWidth == pixelWidth && $0.pixelHeight == pixelHeight
        }) {
            return pixelMatch
        }
        return modes.first
    }

    private nonisolated static func unmirrorPhysicalDisplay(_ physicalID: CGDirectDisplayID) {
        guard physicalID != 0 else { return }
        _ = activeMirrorsLock.withLock { $0.remove(physicalID) }
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            return
        }
        if CGConfigureDisplayMirrorOfDisplay(config, physicalID, kCGNullDirectDisplay) == .success {
            CGCompleteDisplayConfiguration(config, .forSession)
        } else {
            CGCancelDisplayConfiguration(config)
        }
    }
}
