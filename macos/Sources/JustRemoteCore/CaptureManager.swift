import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import Foundation
@preconcurrency import ScreenCaptureKit
import os

public enum CaptureError: Error, Sendable {
    case permissionDenied
    case targetNotFound(ActiveTarget)
    case noDisplaysAvailable
    case streamStartFailed(String)
}

// MARK: - Live ScreenCaptureKit Provider (macOS 14+)

public final class ScreenCaptureKitProvider: NSObject, CaptureSource, @unchecked Sendable {
    public let isMock: Bool = false

    private struct State {
        var onFrame: (@Sendable (CapturedFrame) -> Void)?
        var onAudio: (@Sendable (CMSampleBuffer) -> Void)?
        var onStreamInterrupted: (@Sendable (ActiveTarget, Error?) -> Void)?
        var stream: SCStream?
        var streamConfig: SCStreamConfiguration?
        // Default false for native decoupled-120Hz cursor clients so mouse movement never triggers lossy video frames!
        var showsCursor: Bool = false
        var audioEnabled: Bool = false
        var excludedWindowIDs: Set<CGWindowID> = []
        var displays: [DisplayInfo] = []
        var windows: [WindowInfo] = []
        var activeTarget: ActiveTarget = ActiveTarget(type: .display, id: 0)
        var activeBounds: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var activeNativeSize: (w: Int, h: Int) = (1440, 900)
        var activeScale: Double = 2.0
        var latestFrame: CapturedFrame?
        var lastContentHash: UInt64?
        var lastBoundsCheckAt: Date = .distantPast
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let sampleQueue = DispatchQueue(label: "com.sunwujie.justremote.capture-sample", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.sunwujie.justremote.capture-audio", qos: .userInteractive)
    private let ciContext: CIContext = {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [
            .useSoftwareRenderer: false,
            .outputColorSpace: srgb
        ])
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

    public override init() {
        super.init()
    }

    public func latestFrame() -> CapturedFrame? {
        lock.withLock { $0.latestFrame }
    }

    public func refreshTargets() async throws -> TargetCatalog {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let screenNames = await MainActor.run { Self.screenLocalizedNamesByDisplayID() }
        let (displays, windows) = buildCatalog(from: content, screenNames: screenNames)

        let catalog = lock.withLock { state -> TargetCatalog in
            state.displays = displays
            state.windows = windows

            let resolvedTarget: ActiveTarget
            if state.activeTarget.id != 0 && Self.targetExists(state.activeTarget, displays: displays, windows: windows) {
                resolvedTarget = state.activeTarget
            } else if let main = displays.first(where: \.isMain) ?? displays.first {
                resolvedTarget = ActiveTarget(type: .display, id: main.id)
            } else {
                resolvedTarget = ActiveTarget(type: .display, id: 0)
            }
            state.activeTarget = resolvedTarget
            let bounds = Self.logicalBounds(for: resolvedTarget, displays: displays, windows: windows)
            state.activeBounds = bounds
            return TargetCatalog(
                displays: displays,
                windows: windows,
                activeTarget: resolvedTarget,
                activeLogicalBounds: bounds
            )
        }
        return catalog
    }

    public func start(target: ActiveTarget?) async throws -> TargetCatalog {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let screenNames = await MainActor.run { Self.screenLocalizedNamesByDisplayID() }
        let (displays, windows) = buildCatalog(from: content, screenNames: screenNames)

        guard !displays.isEmpty else {
            throw CaptureError.noDisplaysAvailable
        }

        let desiredTarget: ActiveTarget
        if let target, Self.targetExists(target, displays: displays, windows: windows) {
            desiredTarget = target
        } else {
            let main = displays.first(where: \.isMain) ?? displays[0]
            desiredTarget = ActiveTarget(type: .display, id: main.id)
        }

        try await configureAndStartStream(
            content: content,
            displays: displays,
            windows: windows,
            target: desiredTarget
        )

        let bounds = Self.logicalBounds(for: desiredTarget, displays: displays, windows: windows)
        return TargetCatalog(
            displays: displays,
            windows: windows,
            activeTarget: desiredTarget,
            activeLogicalBounds: bounds
        )
    }

    public func selectTarget(_ target: ActiveTarget) async throws -> TargetCatalog {
        // Clear any cached frame from the previous display/window BEFORE switching so clients never see a stale frame.
        lock.withLock { state in
            state.latestFrame = nil
            state.lastContentHash = nil
        }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let screenNames = await MainActor.run { Self.screenLocalizedNamesByDisplayID() }
        let (displays, windows) = buildCatalog(from: content, screenNames: screenNames)

        guard Self.targetExists(target, displays: displays, windows: windows) else {
            throw CaptureError.targetNotFound(target)
        }

        await focusWindowIfNeeded(for: target, windows: windows)

        try await configureAndStartStream(
            content: content,
            displays: displays,
            windows: windows,
            target: target
        )

        let bounds = Self.logicalBounds(for: target, displays: displays, windows: windows)
        return TargetCatalog(
            displays: displays,
            windows: windows,
            activeTarget: target,
            activeLogicalBounds: bounds
        )
    }

    public func stop() async {
        let existing = lock.withLock { state -> SCStream? in
            let s = state.stream
            state.stream = nil
            state.streamConfig = nil
            state.latestFrame = nil
            state.lastContentHash = nil
            return s
        }
        if let existing {
            try? await existing.stopCapture()
        }
    }

    /// Dynamically toggles macOS hardware cursor visibility in `SCStream` without restarting capture.
    public func setShowsCursor(_ shows: Bool) async {
        let updateTarget = lock.withLock { state -> (SCStream, SCStreamConfiguration)? in
            guard state.showsCursor != shows else { return nil }
            state.showsCursor = shows
            guard let stream = state.stream, let cfg = state.streamConfig else { return nil }
            cfg.showsCursor = shows
            return (stream, cfg)
        }
        if let (stream, cfg) = updateTarget {
            try? await stream.updateConfiguration(cfg)
        }
    }

    /// Dynamically toggles ScreenCaptureKit 48kHz stereo system audio capture without dropping video.
    public func setAudioEnabled(_ enabled: Bool) async {
        let updateTarget = lock.withLock { state -> (SCStream, SCStreamConfiguration)? in
            guard state.audioEnabled != enabled else { return nil }
            state.audioEnabled = enabled
            guard let stream = state.stream, let cfg = state.streamConfig else { return nil }
            cfg.capturesAudio = enabled
            cfg.sampleRate = 48_000
            cfg.channelCount = 2
            cfg.excludesCurrentProcessAudio = true
            return (stream, cfg)
        }
        if let (stream, cfg) = updateTarget {
            try? await stream.updateConfiguration(cfg)
        }
    }

    /// Returns true if a window belongs to our own process and represents a Privacy Curtain (`.screenSaver` layer
    /// or `PrivacyCurtainController.curtainWindowTitle`), guaranteeing frame-0 exclusion even across screen changes.
    public static func isOwnPrivacyCurtainWindow(
        ownerPID: pid_t?,
        windowLayer: Int,
        title: String?,
        currentPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        guard let ownerPID, ownerPID == currentPID else { return false }
        if title == PrivacyCurtainController.curtainWindowTitle {
            return true
        }
        return windowLayer >= Int(CGWindowLevelForKey(.screenSaverWindow))
    }

    private func shouldExcludeWindow(_ scWin: SCWindow, explicitIDs: Set<CGWindowID>) -> Bool {
        if explicitIDs.contains(scWin.windowID) {
            return true
        }
        return Self.isOwnPrivacyCurtainWindow(
            ownerPID: scWin.owningApplication?.processID,
            windowLayer: scWin.windowLayer,
            title: scWin.title,
            currentPID: ownPID
        )
    }

    /// Dynamically updates `SCContentFilter` excluded windows (used by Privacy Mode to hide pure-black physical curtains from iPhone).
    public func setExcludedWindowIDs(_ ids: Set<CGWindowID>) async {
        let current = lock.withLock { state -> (SCStream?, ActiveTarget) in
            state.excludedWindowIDs = ids
            return (state.stream, state.activeTarget)
        }
        guard let stream = current.0, current.1.type == .display else { return }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let scDisplay = content.displays.first(where: { $0.displayID == current.1.id }) else {
            return
        }
        let excludedWindows = content.windows.filter { shouldExcludeWindow($0, explicitIDs: ids) }
        let updatedFilter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
        try? await stream.updateContentFilter(updatedFilter)
    }

    /// Queries live global CoreGraphics bounds for the active display or window so moving/resizing never drifts clicks.
    public func syncLiveBounds(for target: ActiveTarget) -> CGRect? {
        let liveRect: CGRect?
        switch target.type {
        case .display:
            let b = CGDisplayBounds(CGDirectDisplayID(target.id))
            liveRect = (b.width > 0 && b.height > 0) ? b : nil
        case .window:
            liveRect = Self.queryLiveWindowBounds(windowID: CGWindowID(target.id))
        }
        if let liveRect {
            let resizeUpdate: (SCStream, SCStreamConfiguration)? = lock.withLock { state in
                guard state.activeTarget == target else { return nil }
                let oldBounds = state.activeBounds
                state.activeBounds = liveRect
                state.lastBoundsCheckAt = Date()
                // When streaming a single window and the user resizes it on Mac, update SCStream dimensions
                // so pixels never stretch or letterbox inside stale stream bounds.
                guard target.type == .window,
                      let stream = state.stream,
                      let cfg = state.streamConfig else {
                    return nil
                }
                let sizeChanged = abs(oldBounds.width - liveRect.width) >= 2.0 || abs(oldBounds.height - liveRect.height) >= 2.0
                guard sizeChanged else { return nil }
                let newW = max(2, Int((liveRect.width * state.activeScale).rounded()))
                let newH = max(2, Int((liveRect.height * state.activeScale).rounded()))
                guard newW != cfg.width || newH != cfg.height else { return nil }
                cfg.width = newW
                cfg.height = newH
                state.activeNativeSize = (newW, newH)
                return (stream, cfg)
            }
            if let (stream, cfg) = resizeUpdate {
                Task {
                    try? await stream.updateConfiguration(cfg)
                }
            }
        }
        return liveRect
    }

    public static func queryLiveWindowBounds(windowID: CGWindowID) -> CGRect? {
        guard let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let first = infoList.first,
              let boundsDict = first[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }
        var rect = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
              rect.width > 0, rect.height > 0 else {
            return nil
        }
        return rect
    }

    public func focusWindowIfNeeded(for target: ActiveTarget) async {
        let windows = lock.withLock { $0.windows }
        await focusWindowIfNeeded(for: target, windows: windows)
    }

    private func focusWindowIfNeeded(for target: ActiveTarget, windows: [WindowInfo]) async {
        guard target.type == .window,
              let info = windows.first(where: { $0.id == target.id }),
              let pid = info.ownerPID else {
            return
        }

        await MainActor.run {
            if let app = NSRunningApplication(processIdentifier: pid) {
                app.activate(options: [])
            }
            guard AXIsProcessTrusted() else { return }
            let appElem = AXUIElementCreateApplication(pid)
            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let axWindows = windowsRef as? [AXUIElement] else {
                return
            }
            for axWin in axWindows {
                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(axWin, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let title = titleRef as? String,
                   title == info.title {
                    AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
                    break
                }
            }
        }
    }

    private func configureAndStartStream(
        content: SCShareableContent,
        displays: [DisplayInfo],
        windows: [WindowInfo],
        target: ActiveTarget
    ) async throws {
        await stop()

        let filter: SCContentFilter
        let nativeW: Int
        let nativeH: Int
        let activeScale: Double
        let logicalBounds: CGRect

        let excludedIDs = lock.withLock { $0.excludedWindowIDs }
        switch target.type {
        case .display:
            guard let scDisplay = content.displays.first(where: { $0.displayID == target.id }),
                  let info = displays.first(where: { $0.id == target.id }) else {
                throw CaptureError.targetNotFound(target)
            }
            let excludedWindows: [SCWindow]
            if let allContent = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) {
                excludedWindows = allContent.windows.filter { shouldExcludeWindow($0, explicitIDs: excludedIDs) }
            } else {
                excludedWindows = content.windows.filter { shouldExcludeWindow($0, explicitIDs: excludedIDs) }
            }
            filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            nativeW = max(2, info.width)
            nativeH = max(2, info.height)
            activeScale = max(1.0, info.scale)
            logicalBounds = info.logicalBounds

        case .window:
            guard let scWindow = content.windows.first(where: { $0.windowID == target.id }),
                  let info = windows.first(where: { $0.id == target.id }) else {
                throw CaptureError.targetNotFound(target)
            }
            filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let parentScale = displays.first(where: { $0.id == info.displayId })?.scale ?? 2.0
            nativeW = max(2, Int((Double(info.width) * parentScale).rounded()))
            nativeH = max(2, Int((Double(info.height) * parentScale).rounded()))
            activeScale = max(1.0, parentScale)
            logicalBounds = info.logicalBounds
        }

        let (showsCursor, audioEnabled) = lock.withLock { ($0.showsCursor, $0.audioEnabled) }
        let config = SCStreamConfiguration()
        config.width = nativeW
        config.height = nativeH
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // Lock SCStream to sRGB so Hardware HEVC/H.264 matches Retina PNG crisp tiles 1:1 (zero milky veil!).
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = showsCursor
        config.capturesAudio = audioEnabled
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        config.queueDepth = 6
        // Allow up to 60fps for Apple Silicon VideoToolbox HEVC/H.264 while .complete + hash dedupe keeps idle CPU ~0%.
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.scalesToFit = true

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)

        lock.withLock { state in
            state.stream = stream
            state.streamConfig = config
            state.displays = displays
            state.windows = windows
            state.activeTarget = target
            state.activeBounds = logicalBounds
            state.activeNativeSize = (nativeW, nativeH)
            state.activeScale = activeScale
            state.latestFrame = nil
            state.lastContentHash = nil
            state.lastBoundsCheckAt = Date()
        }

        try await stream.startCapture()
    }

    private func buildCatalog(
        from content: SCShareableContent,
        screenNames: [CGDirectDisplayID: String]
    ) -> ([DisplayInfo], [WindowInfo]) {
        let mainDisplayID = CGMainDisplayID()
        var externalCounter = 0

        let displays: [DisplayInfo] = content.displays.map { scDisplay in
            let id = scDisplay.displayID
            let bounds = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id)
            let logicalW = max(1, Int(bounds.width.rounded()))
            let logicalH = max(1, Int(bounds.height.rounded()))
            let pixelW = max(logicalW, mode?.pixelWidth ?? scDisplay.width)
            let pixelH = max(logicalH, mode?.pixelHeight ?? scDisplay.height)
            let scale = max(1.0, (Double(pixelW) / Double(logicalW) * 10.0).rounded() / 10.0)

            let name: String
            if CGDisplayIsBuiltin(id) != 0 {
                name = "内建显示器"
            } else {
                externalCounter += 1
                if let localized = screenNames[id], !localized.isEmpty {
                    name = "外接显示器 · \(localized)"
                } else if externalCounter == 1 {
                    name = "外接显示器"
                } else {
                    name = "外接显示器 \(externalCounter)"
                }
            }

            return DisplayInfo(
                id: id,
                name: name,
                width: pixelW,
                height: pixelH,
                logicalWidth: logicalW,
                logicalHeight: logicalH,
                scale: scale,
                isMain: id == mainDisplayID,
                originX: Int(bounds.origin.x.rounded()),
                originY: Int(bounds.origin.y.rounded())
            )
        }
        .sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            return lhs.originX < rhs.originX
        }

        let excludedBundles: Set<String> = [
            "com.apple.WindowServer",
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui",
            "com.apple.systemuiserver",
            "com.apple.loginwindow"
        ]

        let windows: [WindowInfo] = content.windows.compactMap { scWin in
            guard scWin.isOnScreen else { return nil }
            guard scWin.windowLayer == 0 else { return nil }
            guard scWin.frame.width >= 200, scWin.frame.height >= 140 else { return nil }
            guard let app = scWin.owningApplication else { return nil }
            if app.processID == ownPID { return nil }
            if excludedBundles.contains(app.bundleIdentifier) { return nil }

            let title = (scWin.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = title.isEmpty ? app.applicationName : title
            let matchedDisplay = Self.bestMatchingDisplay(for: scWin.frame, displays: displays)

            return WindowInfo(
                id: scWin.windowID,
                title: displayTitle,
                appName: app.applicationName,
                bundleId: app.bundleIdentifier,
                displayId: matchedDisplay?.id ?? mainDisplayID,
                width: Int(scWin.frame.width.rounded()),
                height: Int(scWin.frame.height.rounded()),
                originX: Int(scWin.frame.origin.x.rounded()),
                originY: Int(scWin.frame.origin.y.rounded()),
                ownerPID: app.processID
            )
        }

        return (displays, windows)
    }

    @MainActor
    private static func screenLocalizedNamesByDisplayID() -> [CGDirectDisplayID: String] {
        var map: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                map[CGDirectDisplayID(num.uint32Value)] = screen.localizedName
            }
        }
        return map
    }

    public static func bestMatchingDisplay(for windowFrame: CGRect, displays: [DisplayInfo]) -> DisplayInfo? {
        guard !displays.isEmpty else { return nil }
        var best: DisplayInfo?
        var bestArea: CGFloat = 0
        for display in displays {
            let inter = display.logicalBounds.intersection(windowFrame)
            let area = inter.isNull ? 0 : (inter.width * inter.height)
            if area > bestArea {
                bestArea = area
                best = display
            }
        }
        if let best { return best }
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        return displays.first(where: { $0.logicalBounds.contains(center) }) ?? displays.first
    }

    private static func targetExists(_ target: ActiveTarget, displays: [DisplayInfo], windows: [WindowInfo]) -> Bool {
        switch target.type {
        case .display: return displays.contains(where: { $0.id == target.id })
        case .window: return windows.contains(where: { $0.id == target.id })
        }
    }

    private static func logicalBounds(for target: ActiveTarget, displays: [DisplayInfo], windows: [WindowInfo]) -> CGRect {
        switch target.type {
        case .display:
            return displays.first(where: { $0.id == target.id })?.logicalBounds
                ?? displays.first?.logicalBounds
                ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        case .window:
            return windows.first(where: { $0.id == target.id })?.logicalBounds
                ?? displays.first?.logicalBounds
                ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        }
    }
}

extension ScreenCaptureKitProvider: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        // Ignore late in-flight callbacks from a stopped/replaced stream so stale frames can NEVER leak into a new session.
        let isCurrentStream = lock.withLock { $0.stream === stream }
        guard isCurrentStream else { return }

        if outputType == .audio {
            let (enabled, audioCb) = lock.withLock { ($0.audioEnabled, $0.onAudio) }
            if enabled {
                audioCb?(sampleBuffer)
            }
            return
        }
        guard outputType == .screen else { return }

        // Check SCStreamFrameInfo status & extract GPU compositor dirtyRects before touching pixel data.
        var extractedDirtyRects: [CGRect] = []
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let info = attachments.first {
            if let rawStatus = info[.status] as? Int,
               let status = SCFrameStatus(rawValue: rawStatus),
               status != .complete {
                return
            }
            if let rawDirty = info[.dirtyRects] as? [Any] {
                if rawDirty.isEmpty {
                    let hasPrevious = lock.withLock { $0.latestFrame != nil }
                    if hasPrevious { return }
                } else {
                    for entry in rawDirty {
                        if let dict = entry as? NSDictionary {
                            var rect = CGRect.zero
                            if CGRectMakeWithDictionaryRepresentation(dict, &rect), rect.width > 0, rect.height > 0 {
                                extractedDirtyRects.append(rect)
                            }
                        } else if let val = entry as? NSValue {
                            let rect = val.rectValue
                            if rect.width > 0, rect.height > 0 {
                                extractedDirtyRects.append(rect)
                            }
                        }
                    }
                }
            }
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pbWidth = CVPixelBufferGetWidth(pixelBuffer)
        let pbHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard pbWidth > 1, pbHeight > 1 else { return }

        // Zero-readback scrolling optimization:
        // When WindowServer explicitly reported non-empty `dirtyRects`, the frame is guaranteed dirty — skip
        // locking CPU IOSurface memory for `FrameContentHasher` (eliminates 60 CPU GPU-readbacks/sec during scrolling!).
        // Only hash non-dirtyRect frames so static desktops still dedupe at ~0% CPU.
        let hasCompositorDirtyRects = !extractedDirtyRects.isEmpty
        let contentHash: UInt64? = hasCompositorDirtyRects ? nil : FrameContentHasher.hash(pixelBuffer: pixelBuffer)
        let (shouldSkip, needsBoundsRefresh, currentTarget) = lock.withLock { state -> (Bool, Bool, ActiveTarget) in
            let sameSize = (state.latestFrame?.nativeWidth == pbWidth && state.latestFrame?.nativeHeight == pbHeight)
            if let contentHash, state.latestFrame != nil && sameSize && state.lastContentHash == contentHash {
                return (true, false, state.activeTarget)
            }
            let resized = !sameSize
            let staleBounds = Date().timeIntervalSince(state.lastBoundsCheckAt) >= 0.25
            let checkBounds = (state.activeTarget.type == .window) && (resized || staleBounds)
            return (false, checkBounds, state.activeTarget)
        }
        if shouldSkip { return }

        if needsBoundsRefresh {
            if syncLiveBounds(for: currentTarget) == nil {
                // Window closed underneath the stream: trigger recovery cleanly.
                let interruptedCb = lock.withLock { $0.onStreamInterrupted }
                interruptedCb?(currentTarget, nil)
                return
            }
        }

        // Zero-copy CapturedFrame: retains CVPixelBuffer directly for VideoToolbox H.264 and materializes CGImage lazily!
        let dirtyRectsSnapshot = extractedDirtyRects
        let (activeTarget, activeBounds) = lock.withLock { ($0.activeTarget, $0.activeBounds) }
        let frame = CapturedFrame(
            image: nil,
            pixelBuffer: pixelBuffer,
            ciContext: ciContext,
            nativeWidth: pbWidth,
            nativeHeight: pbHeight,
            target: activeTarget,
            logicalBounds: activeBounds,
            dirtyRects: dirtyRectsSnapshot
        )
        let callback = lock.withLock { state -> (@Sendable (CapturedFrame) -> Void)? in
            guard state.stream === stream else { return nil }
            state.lastContentHash = contentHash
            state.latestFrame = frame
            return state.onFrame
        }

        callback?(frame)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Stream stopped externally (window closed, display unplugged, or sleep): notify engine for auto-fallback.
        let (target, interruptedCb) = lock.withLock { state -> (ActiveTarget, (@Sendable (ActiveTarget, Error?) -> Void)?) in
            guard state.stream === stream else { return (state.activeTarget, nil) }
            state.stream = nil
            state.latestFrame = nil
            state.lastContentHash = nil
            return (state.activeTarget, state.onStreamInterrupted)
        }
        interruptedCb?(target, error)
    }
}

