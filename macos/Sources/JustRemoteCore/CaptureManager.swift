import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import os

public enum CaptureError: Error, Sendable {
    case permissionDenied
    case targetNotFound(ActiveTarget)
    case noDisplaysAvailable
    case streamStartFailed(String)
}

/// Live ScreenCaptureKit Provider (macOS 14+).
public final class ScreenCaptureKitProvider: NSObject, CaptureSource, @unchecked Sendable {
    public let isMock: Bool = false

    private struct StreamConfigParams: Sendable {
        var width: Int
        var height: Int
        var sourceRect: CGRect?
        var showsCursor: Bool
        var capturesAudio: Bool
    }

    private struct State {
        var onFrame: (@Sendable (CapturedFrame) -> Void)?
        var onAudio: (@Sendable (CMSampleBuffer) -> Void)?
        var onStreamInterrupted: (@Sendable (ActiveTarget, Error?) -> Void)?
        var onDiagnosticEvent: (@Sendable (String, String) -> Void)?
        var streamGeneration: UInt64 = 0
        var stream: SCStream?
        var streamConfigParams: StreamConfigParams?
        var showsCursor = false
        var audioEnabled = false
        var excludedWindowIDs: Set<CGWindowID> = []
        var displays: [DisplayInfo] = []
        var windows: [WindowInfo] = []
        var activeTarget = ActiveTarget(type: .display, id: 0)
        var activeBounds = JustRemoteProtocol.fallbackDisplayBounds
        var activeNativeSize: (w: Int, h: Int) = (Int(JustRemoteProtocol.fallbackDisplayBounds.width), Int(JustRemoteProtocol.fallbackDisplayBounds.height))
        var activeScale: Double = 2.0
        var activeWindowDisplayID: CGDirectDisplayID?
        var activeWindowDisplayBounds: CGRect = .zero
        var latestFrame: CapturedFrame?
        var lastContentHash: UInt64?
        var lastBoundsCheckAt: Date = .distantPast
        var bypassDedupeUntil: Date = .distantPast
        var loggedDirtySampleForTarget = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let sampleQueue = DispatchQueue(label: "com.sunwujie.justremote.capture-sample", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.sunwujie.justremote.capture-audio", qos: .userInteractive)
    private let ciContext: CIContext = {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [.useSoftwareRenderer: false, .outputColorSpace: srgb])
    }()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    public var onFrame: (@Sendable (CapturedFrame) -> Void)? {
        get { lock.withLock { $0.onFrame } }
        set { lock.withLock { $0.onFrame = newValue } }
    }
    public var onAudio: (@Sendable (CMSampleBuffer) -> Void)? {
        get { lock.withLock { $0.onAudio } }
        set { lock.withLock { $0.onAudio = newValue } }
    }
    public var onStreamInterrupted: (@Sendable (ActiveTarget, Error?) -> Void)? {
        get { lock.withLock { $0.onStreamInterrupted } }
        set { lock.withLock { $0.onStreamInterrupted = newValue } }
    }
    public var onDiagnosticEvent: (@Sendable (String, String) -> Void)? {
        get { lock.withLock { $0.onDiagnosticEvent } }
        set { lock.withLock { $0.onDiagnosticEvent = newValue } }
    }

    public override init() { super.init() }
    public func latestFrame() -> CapturedFrame? { lock.withLock { $0.latestFrame } }

    public func noteUserInput() {
        let until = Date().addingTimeInterval(0.6)
        lock.withLock { if until > $0.bypassDedupeUntil { $0.bypassDedupeUntil = until } }
    }

    public static func shouldSkipDuplicateFrame(
        hasPreviousFrame: Bool, rawDirtyRectsCount: Int?, sameSize: Bool,
        contentHash: UInt64?, lastContentHash: UInt64?, isInputBypassActive: Bool
    ) -> Bool {
        guard hasPreviousFrame, !isInputBypassActive else { return false }
        if rawDirtyRectsCount == 0 { return true }
        return contentHash != nil && sameSize && lastContentHash == contentHash
    }

    public static func isOwnPrivacyCurtainWindow(
        ownerPID: pid_t?, windowLayer: Int, title: String?,
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        guard ownerPID == currentPID else { return false }
        return title == PrivacyCurtainController.curtainWindowTitle
            || windowLayer >= Int(CGWindowLevelForKey(.screenSaverWindow))
    }

    public static func computeWindowCaptureRegion(
        windowFrame: CGRect, displayBounds: CGRect, displayScale: Double
    ) -> (sourceRect: CGRect, globalBounds: CGRect, pixelWidth: Int, pixelHeight: Int)? {
        guard windowFrame.width >= 2, windowFrame.height >= 2,
              displayBounds.width >= 2, displayBounds.height >= 2 else { return nil }
        let local = CGRect(x: windowFrame.origin.x - displayBounds.origin.x, y: windowFrame.origin.y - displayBounds.origin.y, width: windowFrame.width, height: windowFrame.height)
        let clamped = local.intersection(CGRect(origin: .zero, size: displayBounds.size))
        guard !clamped.isNull, clamped.width >= 2, clamped.height >= 2 else { return nil }
        let global = CGRect(x: displayBounds.origin.x + clamped.origin.x, y: displayBounds.origin.y + clamped.origin.y, width: clamped.width, height: clamped.height)
        let scale = max(1.0, displayScale)
        return (clamped, global, max(2, Int((Double(clamped.width) * scale).rounded())), max(2, Int((Double(clamped.height) * scale).rounded())))
    }

    public static func bestMatchingDisplay(for windowFrame: CGRect, displays: [DisplayInfo]) -> DisplayInfo? {
        guard !displays.isEmpty else { return nil }
        let best = displays.max { a, b in
            let ia = a.logicalBounds.intersection(windowFrame), ib = b.logicalBounds.intersection(windowFrame)
            return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
        }
        if let best, !best.logicalBounds.intersection(windowFrame).isNull { return best }
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        return displays.first { $0.logicalBounds.contains(center) } ?? displays.first
    }

    public func refreshTargets() async throws -> TargetCatalog {
        let (_, displays, windows) = try await fetchShareableCatalog(expectedGen: nil)
        return lock.withLock { state in
            state.displays = displays
            state.windows = windows
            let resolved: ActiveTarget
            if state.activeTarget.id != 0 && Self.targetExists(state.activeTarget, displays: displays, windows: windows) {
                resolved = state.activeTarget
            } else {
                resolved = ActiveTarget(type: .display, id: (displays.first(where: \.isMain) ?? displays.first)?.id ?? 0)
            }
            state.activeTarget = resolved
            let bounds = Self.logicalBounds(for: resolved, displays: displays, windows: windows)
            state.activeBounds = bounds
            return TargetCatalog(displays: displays, windows: windows, activeTarget: resolved, activeLogicalBounds: bounds)
        }
    }

    public func start(target: ActiveTarget?) async throws -> TargetCatalog {
        let gen = lock.withLock { s -> UInt64 in s.streamGeneration &+= 1; return s.streamGeneration }
        let (content, displays, windows) = try await fetchShareableCatalog(expectedGen: gen)
        guard !displays.isEmpty else { throw CaptureError.noDisplaysAvailable }
        let desired = (target.flatMap { Self.targetExists($0, displays: displays, windows: windows) ? $0 : nil })
            ?? ActiveTarget(type: .display, id: (displays.first(where: \.isMain) ?? displays[0]).id)
        try await configureAndStartStream(content: content, displays: displays, windows: windows, target: desired, expectedGeneration: gen)
        return TargetCatalog(displays: displays, windows: windows, activeTarget: desired, activeLogicalBounds: lock.withLock { $0.activeBounds })
    }

    public func selectTarget(_ target: ActiveTarget) async throws -> TargetCatalog {
        let gen = lock.withLock { s -> UInt64 in
            s.streamGeneration &+= 1; s.latestFrame = nil; s.lastContentHash = nil; s.loggedDirtySampleForTarget = false
            return s.streamGeneration
        }
        let (content, displays, windows) = try await fetchShareableCatalog(expectedGen: gen)
        guard Self.targetExists(target, displays: displays, windows: windows) else { throw CaptureError.targetNotFound(target) }
        await focusWindowIfNeeded(for: target, windows: windows)
        guard lock.withLock({ $0.streamGeneration == gen }) else { throw CancellationError() }
        try await configureAndStartStream(content: content, displays: displays, windows: windows, target: target, expectedGeneration: gen)
        return TargetCatalog(displays: displays, windows: windows, activeTarget: target, activeLogicalBounds: lock.withLock { $0.activeBounds })
    }

    public func stop() async {
        lock.withLock { $0.streamGeneration &+= 1 }
        await stopCurrentStream()
    }

    public func setShowsCursor(_ shows: Bool) async {
        await updateStreamConfig { s in
            guard s.showsCursor != shows else { return false }
            s.showsCursor = shows
            s.streamConfigParams?.showsCursor = shows
            return true
        }
    }

    public func setAudioEnabled(_ enabled: Bool) async {
        await updateStreamConfig { s in
            guard s.audioEnabled != enabled else { return false }
            s.audioEnabled = enabled
            s.streamConfigParams?.capturesAudio = enabled
            return true
        }
    }

    public func setExcludedWindowIDs(_ ids: Set<CGWindowID>) async {
        let (stream, displayID, gen) = lock.withLock { s -> (SCStream?, CGDirectDisplayID?, UInt64) in
            s.excludedWindowIDs = ids
            let did: CGDirectDisplayID? = s.activeTarget.type == .display ? CGDirectDisplayID(s.activeTarget.id) : s.activeWindowDisplayID
            return (s.stream, did, s.streamGeneration)
        }
        guard let stream, let displayID,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              lock.withLock({ $0.streamGeneration == gen && $0.stream === stream }),
              let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else { return }
        let excluded = content.windows.filter { shouldExcludeWindow($0, explicitIDs: ids) }
        try? await stream.updateContentFilter(SCContentFilter(display: scDisplay, excludingWindows: excluded))
    }

    public func syncLiveBounds(for target: ActiveTarget) -> CGRect? {
        let liveRect: CGRect? = target.type == .display
            ? { let b = CGDisplayBounds(CGDirectDisplayID(target.id)); return (b.width > 0 && b.height > 0) ? b : nil }()
            : MacOSWindowing.queryWindowBounds(windowID: CGWindowID(target.id))
        guard let liveRect else { return nil }

        let (resolved, configUpdate, offDisplayCb): (CGRect, (SCStream, StreamConfigParams)?, (@Sendable (ActiveTarget, Error?) -> Void)?) = lock.withLock { s in
            guard s.activeTarget == target else { return (liveRect, nil, nil) }
            s.lastBoundsCheckAt = Date()
            guard target.type == .window, let stream = s.stream, var params = s.streamConfigParams, let hostDisplayID = s.activeWindowDisplayID else {
                s.activeBounds = liveRect
                return (liveRect, nil, nil)
            }
            let raw = CGDisplayBounds(hostDisplayID)
            let dispBounds = (raw.width >= 2 && raw.height >= 2) ? raw : s.activeWindowDisplayBounds
            s.activeWindowDisplayBounds = dispBounds
            guard let region = Self.computeWindowCaptureRegion(windowFrame: liveRect, displayBounds: dispBounds, displayScale: s.activeScale) else {
                s.activeBounds = liveRect
                s.activeWindowDisplayID = nil
                return (liveRect, nil, s.onStreamInterrupted)
            }
            s.activeBounds = region.globalBounds
            let prev = params.sourceRect ?? .zero
            let changed = abs(prev.origin.x - region.sourceRect.origin.x) >= 1
                || abs(prev.origin.y - region.sourceRect.origin.y) >= 1
                || abs(prev.width - region.sourceRect.width) >= 1
                || abs(prev.height - region.sourceRect.height) >= 1
                || region.pixelWidth != params.width || region.pixelHeight != params.height
            guard changed else { return (region.globalBounds, nil, nil) }
            params.sourceRect = region.sourceRect; params.width = region.pixelWidth; params.height = region.pixelHeight
            s.streamConfigParams = params
            s.activeNativeSize = (region.pixelWidth, region.pixelHeight)
            return (region.globalBounds, (stream, params), nil)
        }
        if let offDisplayCb {
            offDisplayCb(target, nil)
        } else if let (stream, params) = configUpdate {
            Task { try? await stream.updateConfiguration(Self.makeStreamConfiguration(params)) }
        }
        return resolved
    }

    public func focusWindowIfNeeded(for target: ActiveTarget) async {
        await focusWindowIfNeeded(for: target, windows: lock.withLock { $0.windows })
    }

    private func focusWindowIfNeeded(for target: ActiveTarget, windows: [WindowInfo]) async {
        guard target.type == .window, let info = windows.first(where: { $0.id == target.id }), let pid = info.ownerPID else { return }
        await MainActor.run {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [])
            guard AXIsProcessTrusted(),
                  let axWin = WindowFocusManager.locateAXWindow(pid: pid, windowID: CGWindowID(info.id), title: info.title, expectedFrame: info.logicalBounds) else { return }
            AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
        }
    }

    private func fetchShareableCatalog(expectedGen: UInt64?) async throws -> (SCShareableContent, [DisplayInfo], [WindowInfo]) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        if let expectedGen, lock.withLock({ $0.streamGeneration != expectedGen }) { throw CancellationError() }
        let screenNames = await MainActor.run { MacOSWindowing.screenLocalizedNamesByDisplayID() }
        if let expectedGen, lock.withLock({ $0.streamGeneration != expectedGen }) { throw CancellationError() }
        let (displays, windows) = buildCatalog(from: content, screenNames: screenNames)
        return (content, displays, windows)
    }

    private func updateStreamConfig(_ mutate: @Sendable (inout State) -> Bool) async {
        let target = lock.withLock { s -> (SCStream, StreamConfigParams)? in
            guard mutate(&s), let stream = s.stream, let params = s.streamConfigParams else { return nil }
            return (stream, params)
        }
        if let (stream, params) = target {
            try? await stream.updateConfiguration(Self.makeStreamConfiguration(params))
        }
    }

    private func stopCurrentStream() async {
        let existing = lock.withLock { s -> SCStream? in
            let st = s.stream
            s.stream = nil; s.streamConfigParams = nil; s.activeWindowDisplayID = nil
            s.activeWindowDisplayBounds = .zero; s.latestFrame = nil; s.lastContentHash = nil
            return st
        }
        if let existing { try? await existing.stopCapture() }
    }

    private func shouldExcludeWindow(_ scWin: SCWindow, explicitIDs: Set<CGWindowID>) -> Bool {
        explicitIDs.contains(scWin.windowID) || Self.isOwnPrivacyCurtainWindow(
            ownerPID: scWin.owningApplication?.processID, windowLayer: scWin.windowLayer, title: scWin.title, currentPID: ownPID
        )
    }

    private static func makeStreamConfiguration(_ p: StreamConfigParams) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        cfg.width = p.width; cfg.height = p.height
        if let rect = p.sourceRect { cfg.sourceRect = rect }
        cfg.captureResolution = .best
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.showsCursor = p.showsCursor
        cfg.capturesAudio = p.capturesAudio
        cfg.sampleRate = 48_000
        cfg.channelCount = 2
        cfg.excludesCurrentProcessAudio = true
        cfg.queueDepth = 6
        // 1/62s (~16.13ms) absorbs ±0.5ms VSync jitter on 60Hz displays (preventing 60->30fps phase-beat drops)
        // while still capping 120Hz displays (8.33ms VSync) cleanly at 60fps.
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 62)
        cfg.scalesToFit = true
        return cfg
    }

    private func configureAndStartStream(
        content: SCShareableContent, displays: [DisplayInfo], windows: [WindowInfo],
        target: ActiveTarget, expectedGeneration: UInt64
    ) async throws {
        await stopCurrentStream()
        guard lock.withLock({ $0.streamGeneration == expectedGeneration }) else { throw CancellationError() }

        let excludedIDs = lock.withLock { $0.excludedWindowIDs }
        let scDisplay: SCDisplay
        let nativeW: Int, nativeH: Int
        let activeScale: Double
        let logicalBounds: CGRect
        var windowSourceRect: CGRect?
        var windowDisplayID: CGDirectDisplayID?
        var windowDisplayBounds: CGRect = .zero

        switch target.type {
        case .display:
            guard let d = content.displays.first(where: { $0.displayID == target.id }),
                  let info = displays.first(where: { $0.id == target.id }) else { throw CaptureError.targetNotFound(target) }
            scDisplay = d; nativeW = max(2, info.width); nativeH = max(2, info.height)
            activeScale = max(1.0, info.scale); logicalBounds = info.logicalBounds

        case .window:
            guard let scWin = content.windows.first(where: { $0.windowID == target.id }),
                  let info = windows.first(where: { $0.id == target.id }) else { throw CaptureError.targetNotFound(target) }
            let liveFrame = MacOSWindowing.queryWindowBounds(windowID: scWin.windowID) ?? scWin.frame
            guard let dispInfo = Self.bestMatchingDisplay(for: liveFrame, displays: displays) ?? displays.first(where: { $0.id == info.displayId }) ?? displays.first,
                  let d = content.displays.first(where: { $0.displayID == dispInfo.id }),
                  let region = Self.computeWindowCaptureRegion(windowFrame: liveFrame, displayBounds: dispInfo.logicalBounds, displayScale: dispInfo.scale) else {
                throw CaptureError.targetNotFound(target)
            }
            scDisplay = d; windowSourceRect = region.sourceRect
            windowDisplayID = d.displayID; windowDisplayBounds = dispInfo.logicalBounds
            nativeW = region.pixelWidth; nativeH = region.pixelHeight
            activeScale = max(1.0, dispInfo.scale); logicalBounds = region.globalBounds
        }

        let allWindows = (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false))?.windows ?? content.windows
        let filter = SCContentFilter(display: scDisplay, excludingWindows: allWindows.filter { shouldExcludeWindow($0, explicitIDs: excludedIDs) })
        guard lock.withLock({ $0.streamGeneration == expectedGeneration }) else { throw CancellationError() }

        let (showsCursor, audioEnabled) = lock.withLock { ($0.showsCursor, $0.audioEnabled) }
        let params = StreamConfigParams(width: nativeW, height: nativeH, sourceRect: windowSourceRect, showsCursor: showsCursor, capturesAudio: audioEnabled)
        let stream = SCStream(filter: filter, configuration: Self.makeStreamConfiguration(params), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)

        let capturedWindowDisplayID = windowDisplayID
        let capturedWindowDisplayBounds = windowDisplayBounds
        let installed = lock.withLock { s -> Bool in
            guard s.streamGeneration == expectedGeneration else { return false }
            s.stream = stream; s.streamConfigParams = params; s.displays = displays; s.windows = windows
            s.activeTarget = target; s.activeBounds = logicalBounds; s.activeNativeSize = (nativeW, nativeH)
            s.activeScale = activeScale; s.activeWindowDisplayID = capturedWindowDisplayID; s.activeWindowDisplayBounds = capturedWindowDisplayBounds
            s.latestFrame = nil; s.lastContentHash = nil; s.lastBoundsCheckAt = Date(); s.loggedDirtySampleForTarget = false
            return true
        }
        guard installed else { throw CancellationError() }

        do {
            try await stream.startCapture()
        } catch {
            lock.withLock { if $0.stream === stream { $0.stream = nil; $0.streamConfigParams = nil; $0.activeWindowDisplayID = nil; $0.activeWindowDisplayBounds = .zero } }
            throw error
        }
        if !lock.withLock({ $0.streamGeneration == expectedGeneration && $0.stream === stream }) {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    private func buildCatalog(from content: SCShareableContent, screenNames: [CGDirectDisplayID: String]) -> ([DisplayInfo], [WindowInfo]) {
        let mainID = CGMainDisplayID()
        var extCount = 0
        let displays: [DisplayInfo] = content.displays.map { scDisplay in
            let id = scDisplay.displayID
            let m = MacOSWindowing.displayMetrics(for: id, fallbackPixelWidth: scDisplay.width, fallbackPixelHeight: scDisplay.height)
            let name: String
            if CGDisplayIsBuiltin(id) != 0 {
                name = "内建显示器"
            } else {
                extCount += 1
                name = (screenNames[id].flatMap { $0.isEmpty ? nil : "外接显示器 · \($0)" }) ?? (extCount == 1 ? "外接显示器" : "外接显示器 \(extCount)")
            }
            return DisplayInfo(id: id, name: name, width: m.pixelW, height: m.pixelH, logicalWidth: m.logicalW, logicalHeight: m.logicalH, scale: m.scale, isMain: id == mainID, originX: Int(m.bounds.origin.x.rounded()), originY: Int(m.bounds.origin.y.rounded()))
        }.sorted { $0.isMain != $1.isMain ? $0.isMain : $0.originX < $1.originX }

        let windows: [WindowInfo] = content.windows.compactMap { w in
            guard w.isOnScreen, w.windowLayer == 0, w.frame.width >= 200, w.frame.height >= 140,
                  let app = w.owningApplication, app.processID != ownPID,
                  !MacOSWindowing.systemChromeBundleIDs.contains(app.bundleIdentifier) else { return nil }
            let trimmed = (w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return WindowInfo(
                id: w.windowID, title: trimmed.isEmpty ? app.applicationName : trimmed,
                appName: app.applicationName, bundleId: app.bundleIdentifier,
                displayId: Self.bestMatchingDisplay(for: w.frame, displays: displays)?.id ?? mainID,
                width: Int(w.frame.width.rounded()), height: Int(w.frame.height.rounded()),
                originX: Int(w.frame.origin.x.rounded()), originY: Int(w.frame.origin.y.rounded()), ownerPID: app.processID
            )
        }
        return (displays, windows)
    }

    private static func targetExists(_ target: ActiveTarget, displays: [DisplayInfo], windows: [WindowInfo]) -> Bool {
        target.type == .display ? displays.contains { $0.id == target.id } : windows.contains { $0.id == target.id }
    }

    private static func logicalBounds(for target: ActiveTarget, displays: [DisplayInfo], windows: [WindowInfo]) -> CGRect {
        let fallback = displays.first?.logicalBounds ?? JustRemoteProtocol.fallbackDisplayBounds
        return target.type == .display
            ? (displays.first { $0.id == target.id }?.logicalBounds ?? fallback)
            : (windows.first { $0.id == target.id }?.logicalBounds ?? fallback)
    }
}

extension ScreenCaptureKitProvider: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard lock.withLock({ $0.stream === stream }) else { return }
        if outputType == .audio {
            let (enabled, cb) = lock.withLock { ($0.audioEnabled, $0.onAudio) }
            if enabled { cb?(sampleBuffer) }
            return
        }
        guard outputType == .screen else { return }

        var dirtyRects: [CGRect] = []
        var rawDirtyCount: Int?
        var contentRect: CGRect?
        var scaleFactor: Double?
        var contentScale: Double?
        let isInputBypass = lock.withLock { Date() <= $0.bypassDedupeUntil }

        if let info = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first {
            if let rawStatus = info[.status] as? Int, SCFrameStatus(rawValue: rawStatus) != .complete { return }
            if let dict = info[.contentRect] as? NSDictionary {
                var parsed = CGRect.zero
                if CGRectMakeWithDictionaryRepresentation(dict, &parsed), parsed.width > 1, parsed.height > 1 { contentRect = parsed }
            }
            if let s = (info[.scaleFactor] as? NSNumber)?.doubleValue, s >= 1.0 { scaleFactor = s }
            if let cs = (info[.contentScale] as? NSNumber)?.doubleValue, cs > 0 { contentScale = cs }
            if let rawDirty = info[.dirtyRects] as? [Any] {
                rawDirtyCount = rawDirty.count
                if rawDirty.isEmpty, Self.shouldSkipDuplicateFrame(hasPreviousFrame: lock.withLock { $0.latestFrame != nil }, rawDirtyRectsCount: 0, sameSize: true, contentHash: nil, lastContentHash: nil, isInputBypassActive: isInputBypass) {
                    return
                }
                for entry in rawDirty {
                    var rect = CGRect.zero
                    if let d = entry as? NSDictionary, CGRectMakeWithDictionaryRepresentation(d, &rect), rect.width > 0, rect.height > 0 {
                        dirtyRects.append(rect)
                    } else if let v = entry as? NSValue, v.rectValue.width > 0, v.rectValue.height > 0 {
                        dirtyRects.append(v.rectValue)
                    }
                }
            }
        }

        if let sf = scaleFactor {
            let liveResize = lock.withLock { s -> (SCStream, StreamConfigParams)? in
                guard s.stream === stream, s.activeTarget.type == .window, var p = s.streamConfigParams,
                      let src = p.sourceRect, abs(sf - s.activeScale) >= 0.05, src.width >= 2, src.height >= 2 else { return nil }
                let w = max(2, Int((Double(src.width) * sf).rounded())), h = max(2, Int((Double(src.height) * sf).rounded()))
                s.activeScale = sf; p.width = w; p.height = h; s.streamConfigParams = p; s.activeNativeSize = (w, h)
                return (stream, p)
            }
            if let (liveStream, liveParams) = liveResize {
                Task { try? await liveStream.updateConfiguration(Self.makeStreamConfiguration(liveParams)) }
            }
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pbW = CVPixelBufferGetWidth(pixelBuffer), pbH = CVPixelBufferGetHeight(pixelBuffer)
        guard pbW > 1, pbH > 1 else { return }

        let hasDirty = !dirtyRects.isEmpty
        let hash: UInt64? = (hasDirty || isInputBypass) ? nil : FrameContentHasher.hash(pixelBuffer: pixelBuffer)
        let capturedRawDirtyCount = rawDirtyCount
        let (skip, needsBounds, target, dirtyDiag) = lock.withLock { s -> (Bool, Bool, ActiveTarget, (@Sendable (String, String) -> Void)?) in
            let sameSize = s.latestFrame?.nativeWidth == pbW && s.latestFrame?.nativeHeight == pbH
            if Self.shouldSkipDuplicateFrame(hasPreviousFrame: s.latestFrame != nil, rawDirtyRectsCount: capturedRawDirtyCount, sameSize: sameSize, contentHash: hash, lastContentHash: s.lastContentHash, isInputBypassActive: isInputBypass) {
                return (true, false, s.activeTarget, nil)
            }
            let checkBounds = s.activeTarget.type == .window && (!sameSize || Date().timeIntervalSince(s.lastBoundsCheckAt) >= 0.15)
            var diag: (@Sendable (String, String) -> Void)?
            if hasDirty && !s.loggedDirtySampleForTarget { s.loggedDirtySampleForTarget = true; diag = s.onDiagnosticEvent }
            return (false, checkBounds, s.activeTarget, diag)
        }
        if skip { return }

        if let dirtyDiag, let d0 = dirtyRects.first {
            let cr = contentRect.map { "\(Int($0.origin.x.rounded())),\(Int($0.origin.y.rounded())),\(Int($0.width.rounded()))x\(Int($0.height.rounded()))" } ?? "nil"
            let sf = scaleFactor.map { String(format: "%.1f", $0) } ?? "nil"
            let cs = contentScale.map { String(format: "%.2f", $0) } ?? "nil"
            let d0s = "\(Int(d0.origin.x.rounded())),\(Int(d0.origin.y.rounded())),\(Int(d0.width.rounded()))x\(Int(d0.height.rounded()))"
            dirtyDiag("capture", "dirtySample target=\(target.type.rawValue) pb=\(pbW)x\(pbH) content=\(cr) scale=\(sf) cScale=\(cs) n=\(dirtyRects.count) d0=\(d0s)")
        }

        if needsBounds, syncLiveBounds(for: target) == nil {
            lock.withLock { $0.onStreamInterrupted }?(target, nil)
            return
        }

        let (activeTarget, activeBounds) = lock.withLock { ($0.activeTarget, $0.activeBounds) }
        let frame = CapturedFrame(image: nil, pixelBuffer: pixelBuffer, ciContext: ciContext, nativeWidth: pbW, nativeHeight: pbH, target: activeTarget, logicalBounds: activeBounds, dirtyRects: dirtyRects)
        let cb = lock.withLock { s -> (@Sendable (CapturedFrame) -> Void)? in
            guard s.stream === stream else { return nil }
            s.lastContentHash = hash; s.latestFrame = frame
            return s.onFrame
        }
        cb?(frame)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let (target, cb) = lock.withLock { s -> (ActiveTarget, (@Sendable (ActiveTarget, Error?) -> Void)?) in
            guard s.stream === stream else { return (s.activeTarget, nil) }
            s.stream = nil; s.latestFrame = nil; s.lastContentHash = nil
            return (s.activeTarget, s.onStreamInterrupted)
        }
        cb?(target, error)
    }
}
