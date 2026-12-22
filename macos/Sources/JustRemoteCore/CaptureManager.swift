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
        /// When capturing a focused `.window` via a display-level `SCContentFilter` + `config.sourceRect`
        /// (which preserves macOS window traffic lights with zero `[🖥️ person]` sharing badge and keeps
        /// in-window context menus visible), tracks the backing display ID and its logical bounds.
        var activeWindowDisplayID: CGDirectDisplayID? = nil
        var activeWindowDisplayBounds: CGRect = .zero
        var latestFrame: CapturedFrame?
        var lastContentHash: UInt64?
        var lastBoundsCheckAt: Date = .distantPast
        /// Short post-input window during which sparse 24x24 hash & empty-dirtyRect dedupe are bypassed
        /// so single-character edits (e.g. Backspace) and Electron/Chromium text updates are never dropped.
        var bypassDedupeUntil: Date = .distantPast
        var loggedDirtySampleForTarget: Bool = false
    }

    private static func makeStreamConfiguration(_ p: StreamConfigParams) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = p.width
        config.height = p.height
        if let sourceRect = p.sourceRect {
            config.sourceRect = sourceRect
        }
        config.captureResolution = .best
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // Lock SCStream to sRGB so Hardware HEVC/H.264 matches Retina crisp tiles 1:1 (zero milky veil!).
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = p.showsCursor
        config.capturesAudio = p.capturesAudio
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        // 4 IOSurfaces: 1 held by latestFrame, 1 encoding on encodeQueue, 1 crisp snapshot, 1 free for WindowServer 60Hz.
        config.queueDepth = 4
        // Allow up to 60fps for Apple Silicon VideoToolbox HEVC/H.264 while .complete + hash dedupe keeps idle CPU ~0%.
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.scalesToFit = true
        return config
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

    public var onDiagnosticEvent: (@Sendable (String, String) -> Void)? {
        get { lock.withLock { $0.onDiagnosticEvent } }
        set { lock.withLock { $0.onDiagnosticEvent = newValue } }
    }

    /// Briefly suspends sparse-grid content-hash and empty-dirtyRect frame dedupe right after remote
    /// keyboard/paste/click input so tiny 1-glyph edits (e.g. Backspace) always update `latestFrame`.
    public func noteUserInput() {
        let until = Date().addingTimeInterval(0.6)
        lock.withLock { state in
            if until > state.bypassDedupeUntil {
                state.bypassDedupeUntil = until
            }
        }
    }

    /// Pure frame-skip decision helper (unit-testable without live ScreenCaptureKit).
    public static func shouldSkipDuplicateFrame(
        hasPreviousFrame: Bool,
        rawDirtyRectsCount: Int?,
        sameSize: Bool,
        contentHash: UInt64?,
        lastContentHash: UInt64?,
        isInputBypassActive: Bool
    ) -> Bool {
        guard hasPreviousFrame else { return false }
        if isInputBypassActive { return false }
        if let rawCount = rawDirtyRectsCount, rawCount == 0 {
            return true
        }
        if let contentHash, sameSize, lastContentHash == contentHash {
            return true
        }
        return false
    }

    public override init() {
        super.init()
    }

    public func latestFrame() -> CapturedFrame? {
        lock.withLock { $0.latestFrame }
    }

    public func refreshTargets() async throws -> TargetCatalog {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let screenNames = await MainActor.run { MacOSWindowing.screenLocalizedNamesByDisplayID() }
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
        let expectedGen = lock.withLock { state -> UInt64 in
            state.streamGeneration &+= 1
            return state.streamGeneration
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard lock.withLock({ $0.streamGeneration == expectedGen }) else { throw CancellationError() }
        let screenNames = await MainActor.run { MacOSWindowing.screenLocalizedNamesByDisplayID() }
        guard lock.withLock({ $0.streamGeneration == expectedGen }) else { throw CancellationError() }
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
            target: desiredTarget,
            expectedGeneration: expectedGen
        )

        let bounds = lock.withLock { $0.activeBounds }
        return TargetCatalog(
            displays: displays,
            windows: windows,
            activeTarget: desiredTarget,
            activeLogicalBounds: bounds
        )
    }

    public func selectTarget(_ target: ActiveTarget) async throws -> TargetCatalog {
        // Clear any cached frame from the previous display/window BEFORE switching so clients never see a stale frame.
        let expectedGen = lock.withLock { state -> UInt64 in
            state.streamGeneration &+= 1
            state.latestFrame = nil
            state.lastContentHash = nil
            state.loggedDirtySampleForTarget = false
            return state.streamGeneration
        }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard lock.withLock({ $0.streamGeneration == expectedGen }) else { throw CancellationError() }
        let screenNames = await MainActor.run { MacOSWindowing.screenLocalizedNamesByDisplayID() }
        guard lock.withLock({ $0.streamGeneration == expectedGen }) else { throw CancellationError() }
        let (displays, windows) = buildCatalog(from: content, screenNames: screenNames)

        guard Self.targetExists(target, displays: displays, windows: windows) else {
            throw CaptureError.targetNotFound(target)
        }

        await focusWindowIfNeeded(for: target, windows: windows)
        guard lock.withLock({ $0.streamGeneration == expectedGen }) else { throw CancellationError() }

        try await configureAndStartStream(
            content: content,
            displays: displays,
            windows: windows,
            target: target,
            expectedGeneration: expectedGen
        )

        let bounds = lock.withLock { $0.activeBounds }
        return TargetCatalog(
            displays: displays,
            windows: windows,
            activeTarget: target,
            activeLogicalBounds: bounds
        )
    }

    public func stop() async {
        lock.withLock { $0.streamGeneration &+= 1 }
        await stopCurrentStream()
    }

    private func stopCurrentStream() async {
        let existing = lock.withLock { state -> SCStream? in
            let s = state.stream
            state.stream = nil
            state.streamConfigParams = nil
            state.activeWindowDisplayID = nil
            state.activeWindowDisplayBounds = .zero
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
        let updateTarget = lock.withLock { state -> (SCStream, StreamConfigParams)? in
            guard state.showsCursor != shows else { return nil }
            state.showsCursor = shows
            guard let stream = state.stream, var params = state.streamConfigParams else { return nil }
            params.showsCursor = shows
            state.streamConfigParams = params
            return (stream, params)
        }
        if let (stream, params) = updateTarget {
            try? await stream.updateConfiguration(Self.makeStreamConfiguration(params))
        }
    }

    /// Dynamically toggles ScreenCaptureKit 48kHz stereo system audio capture without dropping video.
    public func setAudioEnabled(_ enabled: Bool) async {
        let updateTarget = lock.withLock { state -> (SCStream, StreamConfigParams)? in
            guard state.audioEnabled != enabled else { return nil }
            state.audioEnabled = enabled
            guard let stream = state.stream, var params = state.streamConfigParams else { return nil }
            params.capturesAudio = enabled
            state.streamConfigParams = params
            return (stream, params)
        }
        if let (stream, params) = updateTarget {
            try? await stream.updateConfiguration(Self.makeStreamConfiguration(params))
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

    /// Pure geometry helper translating a window's global CoreGraphics frame into a clamped display-local
    /// `SCStreamConfiguration.sourceRect`, matching global pointer bounds, and Retina pixel dimensions.
    public static func computeWindowCaptureRegion(
        windowFrame: CGRect,
        displayBounds: CGRect,
        displayScale: Double
    ) -> (sourceRect: CGRect, globalBounds: CGRect, pixelWidth: Int, pixelHeight: Int)? {
        guard windowFrame.width >= 2, windowFrame.height >= 2,
              displayBounds.width >= 2, displayBounds.height >= 2 else {
            return nil
        }
        let localRect = CGRect(
            x: windowFrame.origin.x - displayBounds.origin.x,
            y: windowFrame.origin.y - displayBounds.origin.y,
            width: windowFrame.width,
            height: windowFrame.height
        )
        let clampedLocal = localRect.intersection(CGRect(origin: .zero, size: displayBounds.size))
        guard !clampedLocal.isNull, clampedLocal.width >= 2, clampedLocal.height >= 2 else {
            return nil
        }
        let globalBounds = CGRect(
            x: displayBounds.origin.x + clampedLocal.origin.x,
            y: displayBounds.origin.y + clampedLocal.origin.y,
            width: clampedLocal.width,
            height: clampedLocal.height
        )
        let scale = max(1.0, displayScale)
        let pixelWidth = max(2, Int((Double(clampedLocal.width) * scale).rounded()))
        let pixelHeight = max(2, Int((Double(clampedLocal.height) * scale).rounded()))
        return (clampedLocal, globalBounds, pixelWidth, pixelHeight)
    }

    /// Dynamically updates `SCContentFilter` excluded windows (used by Privacy Mode to hide pure-black physical curtains from iPhone).
    /// Applies to both `.display` streams and display-backed `.window` (`sourceRect`) streams.
    public func setExcludedWindowIDs(_ ids: Set<CGWindowID>) async {
        let current = lock.withLock { state -> (SCStream?, CGDirectDisplayID?, UInt64) in
            state.excludedWindowIDs = ids
            let displayID: CGDirectDisplayID? = switch state.activeTarget.type {
            case .display:
                CGDirectDisplayID(state.activeTarget.id)
            case .window:
                state.activeWindowDisplayID
            }
            return (state.stream, displayID, state.streamGeneration)
        }
        guard let stream = current.0, let displayID = current.1 else { return }
        let expectedGen = current.2
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              lock.withLock({ $0.streamGeneration == expectedGen && $0.stream === stream }),
              let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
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
        guard let liveRect else { return nil }

        let (resolvedBounds, configUpdate, offDisplayCallback): (CGRect, (SCStream, StreamConfigParams)?, (@Sendable (ActiveTarget, Error?) -> Void)?) = lock.withLock { state in
            guard state.activeTarget == target else { return (liveRect, nil, nil) }
            state.lastBoundsCheckAt = Date()

            guard target.type == .window,
                  let stream = state.stream,
                  var params = state.streamConfigParams,
                  let hostDisplayID = state.activeWindowDisplayID else {
                state.activeBounds = liveRect
                return (liveRect, nil, nil)
            }

            // Display-backed `.window` stream: keep `config.sourceRect` + `width/height` tightly locked
            // to the window's live position and size so dragging/resizing never clips or drifts clicks.
            let rawDisplayBounds = CGDisplayBounds(hostDisplayID)
            let displayBounds = (rawDisplayBounds.width >= 2 && rawDisplayBounds.height >= 2)
                ? rawDisplayBounds
                : state.activeWindowDisplayBounds
            state.activeWindowDisplayBounds = displayBounds
            guard let region = Self.computeWindowCaptureRegion(
                windowFrame: liveRect,
                displayBounds: displayBounds,
                displayScale: state.activeScale
            ) else {
                // Window was dragged completely off its bound display: clear hostDisplayID and notify engine once to re-bind!
                state.activeBounds = liveRect
                state.activeWindowDisplayID = nil
                return (liveRect, nil, state.onStreamInterrupted)
            }
            state.activeBounds = region.globalBounds
            let prevRect = params.sourceRect ?? .zero
            let rectChanged = abs(prevRect.origin.x - region.sourceRect.origin.x) >= 1.0
                || abs(prevRect.origin.y - region.sourceRect.origin.y) >= 1.0
                || abs(prevRect.width - region.sourceRect.width) >= 1.0
                || abs(prevRect.height - region.sourceRect.height) >= 1.0
            let sizeChanged = region.pixelWidth != params.width || region.pixelHeight != params.height
            if rectChanged || sizeChanged {
                params.sourceRect = region.sourceRect
                params.width = region.pixelWidth
                params.height = region.pixelHeight
                state.streamConfigParams = params
                state.activeNativeSize = (region.pixelWidth, region.pixelHeight)
                return (region.globalBounds, (stream, params), nil)
            }
            return (region.globalBounds, nil, nil)
        }
        if let offDisplayCallback {
            offDisplayCallback(target, nil)
        } else if let (stream, params) = configUpdate {
            Task {
                try? await stream.updateConfiguration(Self.makeStreamConfiguration(params))
            }
        }
        return resolvedBounds
    }

    public static func queryLiveWindowBounds(windowID: CGWindowID) -> CGRect? {
        MacOSWindowing.queryWindowBounds(windowID: windowID)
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
            if let axWin = WindowFocusManager.locateAXWindow(
                pid: pid,
                windowID: CGWindowID(info.id),
                title: info.title,
                expectedFrame: info.logicalBounds
            ) {
                AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
            }
        }
    }

    private func configureAndStartStream(
        content: SCShareableContent,
        displays: [DisplayInfo],
        windows: [WindowInfo],
        target: ActiveTarget,
        expectedGeneration: UInt64
    ) async throws {
        await stopCurrentStream()
        guard lock.withLock({ $0.streamGeneration == expectedGeneration }) else { throw CancellationError() }

        let filter: SCContentFilter
        let nativeW: Int
        let nativeH: Int
        let activeScale: Double
        let logicalBounds: CGRect
        var windowSourceRect: CGRect? = nil
        var windowDisplayID: CGDirectDisplayID? = nil
        var windowDisplayBounds: CGRect = .zero

        let excludedIDs = lock.withLock { $0.excludedWindowIDs }
        let loadExcludedWindows: () async -> [SCWindow] = { [self] in
            if let allContent = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) {
                return allContent.windows.filter { self.shouldExcludeWindow($0, explicitIDs: excludedIDs) }
            }
            return content.windows.filter { self.shouldExcludeWindow($0, explicitIDs: excludedIDs) }
        }

        switch target.type {
        case .display:
            guard let scDisplay = content.displays.first(where: { $0.displayID == target.id }),
                  let info = displays.first(where: { $0.id == target.id }) else {
                throw CaptureError.targetNotFound(target)
            }
            let excludedWindows = await loadExcludedWindows()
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
            let liveWindowFrame = Self.queryLiveWindowBounds(windowID: scWindow.windowID) ?? scWindow.frame
            let matchedDisplayInfo = Self.bestMatchingDisplay(for: liveWindowFrame, displays: displays)
                ?? displays.first(where: { $0.id == info.displayId })
                ?? displays.first
            guard let dispInfo = matchedDisplayInfo,
                  let scDisplay = content.displays.first(where: { $0.displayID == dispInfo.id }),
                  let region = Self.computeWindowCaptureRegion(
                      windowFrame: liveWindowFrame,
                      displayBounds: dispInfo.logicalBounds,
                      displayScale: dispInfo.scale
                  ) else {
                throw CaptureError.targetNotFound(target)
            }
            // Display-level filter + `config.sourceRect` cropped tightly to the raised window:
            // preserves native macOS red/yellow/green traffic lights (eliminates `[🖥️ person]` sharing badge),
            // captures in-window context/dropdown menus & IME popups, and excludes Privacy Curtains cleanly.
            let excludedWindows = await loadExcludedWindows()
            filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            windowSourceRect = region.sourceRect
            windowDisplayID = scDisplay.displayID
            windowDisplayBounds = dispInfo.logicalBounds
            nativeW = region.pixelWidth
            nativeH = region.pixelHeight
            activeScale = max(1.0, dispInfo.scale)
            logicalBounds = region.globalBounds
        }

        guard lock.withLock({ $0.streamGeneration == expectedGeneration }) else { throw CancellationError() }

        let (showsCursor, audioEnabled) = lock.withLock { ($0.showsCursor, $0.audioEnabled) }
        let params = StreamConfigParams(
            width: nativeW,
            height: nativeH,
            sourceRect: windowSourceRect,
            showsCursor: showsCursor,
            capturesAudio: audioEnabled
        )
        let config = Self.makeStreamConfiguration(params)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)

        let capturedWindowDisplayID = windowDisplayID
        let capturedWindowDisplayBounds = windowDisplayBounds
        let installed = lock.withLock { state -> Bool in
            guard state.streamGeneration == expectedGeneration else { return false }
            state.stream = stream
            state.streamConfigParams = params
            state.displays = displays
            state.windows = windows
            state.activeTarget = target
            state.activeBounds = logicalBounds
            state.activeNativeSize = (nativeW, nativeH)
            state.activeScale = activeScale
            state.activeWindowDisplayID = capturedWindowDisplayID
            state.activeWindowDisplayBounds = capturedWindowDisplayBounds
            state.latestFrame = nil
            state.lastContentHash = nil
            state.lastBoundsCheckAt = Date()
            state.loggedDirtySampleForTarget = false
            return true
        }
        guard installed else { throw CancellationError() }

        do {
            try await stream.startCapture()
        } catch {
            lock.withLock { state in
                if state.stream === stream {
                    state.stream = nil
                    state.streamConfigParams = nil
                    state.activeWindowDisplayID = nil
                    state.activeWindowDisplayBounds = .zero
                }
            }
            throw error
        }

        // If a newer start/selectTarget/stop superseded us while `startCapture()` was awaiting, stop immediately so no SCStream leaks!
        let stillCurrent = lock.withLock { $0.streamGeneration == expectedGeneration && $0.stream === stream }
        if !stillCurrent {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    private func buildCatalog(
        from content: SCShareableContent,
        screenNames: [CGDirectDisplayID: String]
    ) -> ([DisplayInfo], [WindowInfo]) {
        let mainDisplayID = CGMainDisplayID()
        var externalCounter = 0

        let displays: [DisplayInfo] = content.displays.map { scDisplay in
            let id = scDisplay.displayID
            let metrics = MacOSWindowing.displayMetrics(
                for: id,
                fallbackPixelWidth: scDisplay.width,
                fallbackPixelHeight: scDisplay.height
            )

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
                width: metrics.pixelW,
                height: metrics.pixelH,
                logicalWidth: metrics.logicalW,
                logicalHeight: metrics.logicalH,
                scale: metrics.scale,
                isMain: id == mainDisplayID,
                originX: Int(metrics.bounds.origin.x.rounded()),
                originY: Int(metrics.bounds.origin.y.rounded())
            )
        }
        .sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            return lhs.originX < rhs.originX
        }

        let windows: [WindowInfo] = content.windows.compactMap { scWin in
            guard scWin.isOnScreen else { return nil }
            guard scWin.windowLayer == 0 else { return nil }
            guard scWin.frame.width >= 200, scWin.frame.height >= 140 else { return nil }
            guard let app = scWin.owningApplication else { return nil }
            if app.processID == ownPID { return nil }
            if MacOSWindowing.systemChromeBundleIDs.contains(app.bundleIdentifier) { return nil }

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

        // Check SCStreamFrameInfo status, live window contentRect/scale, & GPU compositor dirtyRects before touching pixel data.
        var extractedDirtyRects: [CGRect] = []
        var rawDirtyRectsCount: Int?
        var frameContentRect: CGRect?
        var frameScaleFactor: Double?
        var frameContentScale: Double?
        let isInputBypassActive = lock.withLock { Date() <= $0.bypassDedupeUntil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let info = attachments.first {
            if let rawStatus = info[.status] as? Int,
               let status = SCFrameStatus(rawValue: rawStatus),
               status != .complete {
                return
            }
            if let rectDict = info[.contentRect] as? NSDictionary {
                var parsed = CGRect.zero
                if CGRectMakeWithDictionaryRepresentation(rectDict, &parsed), parsed.width > 1, parsed.height > 1 {
                    frameContentRect = parsed
                }
            }
            if let s = (info[.scaleFactor] as? NSNumber)?.doubleValue, s >= 1.0 {
                frameScaleFactor = s
            }
            if let cs = (info[.contentScale] as? NSNumber)?.doubleValue, cs > 0 {
                frameContentScale = cs
            }
            if let rawDirty = info[.dirtyRects] as? [Any] {
                rawDirtyRectsCount = rawDirty.count
                if rawDirty.isEmpty {
                    let hasPrevious = lock.withLock { $0.latestFrame != nil }
                    if Self.shouldSkipDuplicateFrame(
                        hasPreviousFrame: hasPrevious,
                        rawDirtyRectsCount: 0,
                        sameSize: true,
                        contentHash: nil,
                        lastContentHash: nil,
                        isInputBypassActive: isInputBypassActive
                    ) {
                        return
                    }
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

        // Adapt backing scale changes (e.g. 1× <-> 2×) for display-backed `.window` streams without fighting `sourceRect`.
        if let capturedScaleFactor = frameScaleFactor {
            let liveResize: (SCStream, StreamConfigParams)? = lock.withLock { state in
                guard state.stream === stream,
                      state.activeTarget.type == .window,
                      var params = state.streamConfigParams,
                      let srcRect = params.sourceRect,
                      abs(capturedScaleFactor - state.activeScale) >= 0.05,
                      srcRect.width >= 2, srcRect.height >= 2 else {
                    return nil
                }
                let desiredW = max(2, Int((Double(srcRect.width) * capturedScaleFactor).rounded()))
                let desiredH = max(2, Int((Double(srcRect.height) * capturedScaleFactor).rounded()))
                state.activeScale = capturedScaleFactor
                params.width = desiredW
                params.height = desiredH
                state.streamConfigParams = params
                state.activeNativeSize = (desiredW, desiredH)
                return (stream, params)
            }
            if let (liveStream, liveParams) = liveResize {
                Task {
                    try? await liveStream.updateConfiguration(Self.makeStreamConfiguration(liveParams))
                }
            }
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pbWidth = CVPixelBufferGetWidth(pixelBuffer)
        let pbHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard pbWidth > 1, pbHeight > 1 else { return }

        // Zero-readback scrolling optimization:
        // When WindowServer explicitly reported non-empty `dirtyRects` (or right after remote user input),
        // skip locking CPU IOSurface memory for `FrameContentHasher`.
        // Outside post-input windows, hash non-dirtyRect frames so static desktops still dedupe at ~0% CPU.
        let hasCompositorDirtyRects = !extractedDirtyRects.isEmpty
        let capturedRawDirtyCount = rawDirtyRectsCount
        let contentHash: UInt64? = (hasCompositorDirtyRects || isInputBypassActive)
            ? nil
            : FrameContentHasher.hash(pixelBuffer: pixelBuffer)
        let (shouldSkip, needsBoundsRefresh, currentTarget, dirtyDiag) = lock.withLock { state -> (Bool, Bool, ActiveTarget, (@Sendable (String, String) -> Void)?) in
            let sameSize = (state.latestFrame?.nativeWidth == pbWidth && state.latestFrame?.nativeHeight == pbHeight)
            if Self.shouldSkipDuplicateFrame(
                hasPreviousFrame: state.latestFrame != nil,
                rawDirtyRectsCount: capturedRawDirtyCount,
                sameSize: sameSize,
                contentHash: contentHash,
                lastContentHash: state.lastContentHash,
                isInputBypassActive: isInputBypassActive
            ) {
                return (true, false, state.activeTarget, nil)
            }
            let resized = !sameSize
            let staleBounds = Date().timeIntervalSince(state.lastBoundsCheckAt) >= 0.15
            let checkBounds = (state.activeTarget.type == .window) && (resized || staleBounds)
            var diagCb: (@Sendable (String, String) -> Void)?
            if hasCompositorDirtyRects && !state.loggedDirtySampleForTarget {
                state.loggedDirtySampleForTarget = true
                diagCb = state.onDiagnosticEvent
            }
            return (false, checkBounds, state.activeTarget, diagCb)
        }
        if shouldSkip { return }

        if let dirtyDiag, let firstDirty = extractedDirtyRects.first {
            let contentDesc: String = {
                guard let cr = frameContentRect else { return "nil" }
                return "\(Int(cr.origin.x.rounded())),\(Int(cr.origin.y.rounded())),\(Int(cr.width.rounded()))x\(Int(cr.height.rounded()))"
            }()
            let scaleDesc = frameScaleFactor.map { String(format: "%.1f", $0) } ?? "nil"
            let cScaleDesc = frameContentScale.map { String(format: "%.2f", $0) } ?? "nil"
            let dirtyDesc = "\(Int(firstDirty.origin.x.rounded())),\(Int(firstDirty.origin.y.rounded())),\(Int(firstDirty.width.rounded()))x\(Int(firstDirty.height.rounded()))"
            dirtyDiag(
                "capture",
                "dirtySample target=\(currentTarget.type.rawValue) pb=\(pbWidth)x\(pbHeight) content=\(contentDesc) scale=\(scaleDesc) cScale=\(cScaleDesc) n=\(extractedDirtyRects.count) d0=\(dirtyDesc)"
            )
        }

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

