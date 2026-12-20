import AppKit
import CoreGraphics
@preconcurrency import CoreMedia
import CoreText
import CoreVideo
import Foundation
import os

/// Deterministic high-DPI Retina mock capture provider (renders a clean Apple Light-Mode macOS desktop
/// directly into an IOSurface-backed `CVPixelBuffer` via pure thread-safe `CoreGraphics` + `CoreText`
/// on a single serial queue so `--headless --mock` exercises real `VideoToolbox` HEVC/H.264).
public final class MockCaptureProvider: CaptureSource, @unchecked Sendable {
    public let isMock: Bool = true

    public static var mockDisplays: [DisplayInfo] {
        [
            DisplayInfo(
                id: 1,
                name: isEnglishMock ? "Built-in Display" : "内建显示器",
                width: 2400,
                height: 1500,
                logicalWidth: 1200,
                logicalHeight: 750,
                scale: 2.0,
                isMain: true,
                originX: 0,
                originY: 0
            ),
            DisplayInfo(
                id: 2,
                name: "Studio Display",
                width: 2560,
                height: 1440,
                logicalWidth: 1280,
                logicalHeight: 720,
                scale: 2.0,
                isMain: false,
                originX: 1200,
                originY: 0
            )
        ]
    }

    public static var mockWindows: [WindowInfo] {
        let en = isEnglishMock
        return [
            WindowInfo(
                id: 1001,
                title: "Codex — JustRemote",
                appName: "Codex",
                bundleId: "com.openai.codex",
                displayId: 1,
                width: 960,
                height: 620,
                originX: 120,
                originY: 70
            ),
            WindowInfo(
                id: 1002,
                title: en ? "Notes — Weekend Trip" : "备忘录 — 周末出行计划",
                appName: en ? "Notes" : "备忘录",
                bundleId: "com.apple.Notes",
                displayId: 1,
                width: 860,
                height: 540,
                originX: 180,
                originY: 110
            ),
            WindowInfo(
                id: 1003,
                title: en ? "Safari — JustRemote" : "Safari — 轻远控",
                appName: "Safari",
                bundleId: "com.apple.Safari",
                displayId: 2,
                width: 1020,
                height: 640,
                originX: 1320,
                originY: 40
            )
        ]
    }

    public static let mockVirtualDisplayID: UInt32 = 99

    private struct State {
        var onFrame: (@Sendable (CapturedFrame) -> Void)?
        var onAudio: (@Sendable (CMSampleBuffer) -> Void)?
        var onStreamInterrupted: (@Sendable (ActiveTarget, Error?) -> Void)?
        var activeTarget: ActiveTarget = ActiveTarget(type: .display, id: 1)
        var mockVirtualDisplay: DisplayInfo? = nil
        var showsCursor: Bool = true
        var audioEnabled: Bool = false
        var excludedWindowIDs: Set<CGWindowID> = []
        var isRunning: Bool = false
        var latestFrame: CapturedFrame?
        var tick: UInt64 = 0
        var cursorNorm: CGPoint = CGPoint(x: 0.62, y: 0.56)
        var lastRenderedCursorNorm: CGPoint = CGPoint(x: 0.62, y: 0.56)
        var lastRenderedTarget: ActiveTarget? = nil
        var recentPrompts: [String] = []
        var timer: DispatchSourceTimer?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let renderQueue = DispatchQueue(label: "com.sunwujie.justremote.mock-capture", qos: .userInitiated)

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

    public init() {}

    public func latestFrame() -> CapturedFrame? {
        lock.withLock { $0.latestFrame }
    }

    public func syncLiveBounds(for target: ActiveTarget) -> CGRect? {
        let vd = lock.withLock { $0.mockVirtualDisplay }
        return Self.logicalBounds(for: target, virtualDisplay: vd)
    }

    /// Simulates creating/resizing/destroying an adaptive virtual display in `--mock` mode without flickering the host Mac.
    @discardableResult
    public func setMockVirtualDisplay(enabled: Bool, logicalWidth: Int, logicalHeight: Int) -> DisplayInfo? {
        if enabled {
            let clamped = VirtualDisplayManager.clampLogicalSize(width: logicalWidth, height: logicalHeight)
            let vd = DisplayInfo(
                id: Self.mockVirtualDisplayID,
                name: VirtualDisplayManager.displayName,
                width: clamped.width * 2,
                height: clamped.height * 2,
                logicalWidth: clamped.width,
                logicalHeight: clamped.height,
                scale: 2.0,
                isMain: false,
                originX: 2480,
                originY: 0
            )
            lock.withLock { state in
                state.mockVirtualDisplay = vd
                state.lastRenderedTarget = nil
            }
            return vd
        } else {
            lock.withLock { state in
                state.mockVirtualDisplay = nil
                if state.activeTarget == ActiveTarget(type: .display, id: Self.mockVirtualDisplayID) {
                    state.activeTarget = ActiveTarget(type: .display, id: 1)
                }
                state.lastRenderedTarget = nil
            }
            return nil
        }
    }

    private func currentDisplays() -> [DisplayInfo] {
        let vd = lock.withLock { $0.mockVirtualDisplay }
        return vd.map { Self.mockDisplays + [$0] } ?? Self.mockDisplays
    }

    public func setShowsCursor(_ shows: Bool) async {
        let shouldRedraw = lock.withLock { state -> Bool in
            guard state.showsCursor != shows else { return false }
            state.showsCursor = shows
            state.lastRenderedTarget = nil
            return state.isRunning
        }
        if shouldRedraw {
            renderQueue.async { [weak self] in
                self?.emitSingleFrameOnRenderQueue(forceFullDirty: true)
            }
        }
    }

    public func setAudioEnabled(_ enabled: Bool) async {
        lock.withLock { $0.audioEnabled = enabled }
    }

    public func setExcludedWindowIDs(_ ids: Set<CGWindowID>) async {
        lock.withLock { $0.excludedWindowIDs = ids }
    }

    /// Returns a realistic cursor shape for the mock scene so decoupled 120Hz cursor sync changes shape naturally.
    public func mockCursorShape(at nx: Double, ny: Double) -> CursorShape {
        if ny >= 0.24 && ny <= 0.78 && nx >= 0.12 && nx <= 0.88 {
            return .ibeam
        }
        if ny >= 0.08 && ny < 0.24 && nx >= 0.10 && nx <= 0.90 {
            return .pointer
        }
        return .arrow
    }

    /// Simulates a window close or display unplug interruption (for automated fallback tests).
    public func simulateStreamInterruption() {
        let (target, timer, callback) = lock.withLock { state -> (ActiveTarget, DispatchSourceTimer?, (@Sendable (ActiveTarget, Error?) -> Void)?) in
            let t = state.timer
            state.timer = nil
            return (state.activeTarget, t, state.onStreamInterrupted)
        }
        timer?.cancel()
        callback?(target, nil)
    }

    public func updateMockCursor(nx: Double, ny: Double) {
        let running = lock.withLock { state -> Bool in
            state.cursorNorm = CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
            return state.isRunning
        }
        if running {
            renderQueue.async { [weak self] in
                self?.emitSingleFrameOnRenderQueue(forceFullDirty: false)
            }
        }
    }

    public func recordMockPrompt(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let running = lock.withLock { state -> Bool in
            state.recentPrompts.append(trimmed)
            if state.recentPrompts.count > 3 {
                state.recentPrompts.removeFirst(state.recentPrompts.count - 3)
            }
            return state.isRunning
        }
        if running {
            renderQueue.async { [weak self] in
                self?.emitSingleFrameOnRenderQueue(forceFullDirty: true)
            }
        }
    }

    public func refreshTargets() async throws -> TargetCatalog {
        let (target, vd) = lock.withLock { ($0.activeTarget, $0.mockVirtualDisplay) }
        return TargetCatalog(
            displays: currentDisplays(),
            windows: Self.mockWindows,
            activeTarget: target,
            activeLogicalBounds: Self.logicalBounds(for: target, virtualDisplay: vd)
        )
    }

    public func start(target: ActiveTarget?) async throws -> TargetCatalog {
        let vd = lock.withLock { $0.mockVirtualDisplay }
        let displays = currentDisplays()
        let resolved: ActiveTarget
        if let target, Self.targetExists(target, displays: displays) {
            resolved = target
        } else {
            resolved = ActiveTarget(type: .display, id: 1)
        }

        lock.withLock { state in
            state.activeTarget = resolved
            state.lastRenderedTarget = nil
            state.isRunning = true
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            renderQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.emitSingleFrameOnRenderQueue(forceFullDirty: true)
                self.startTimerOnRenderQueue()
                continuation.resume()
            }
        }

        return TargetCatalog(
            displays: displays,
            windows: Self.mockWindows,
            activeTarget: resolved,
            activeLogicalBounds: Self.logicalBounds(for: resolved, virtualDisplay: vd)
        )
    }

    public func selectTarget(_ target: ActiveTarget) async throws -> TargetCatalog {
        let vd = lock.withLock { $0.mockVirtualDisplay }
        let displays = currentDisplays()
        guard Self.targetExists(target, displays: displays) else {
            throw CaptureError.targetNotFound(target)
        }
        lock.withLock { state in
            state.activeTarget = target
            state.latestFrame = nil
            state.lastRenderedTarget = nil
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            renderQueue.async { [weak self] in
                self?.emitSingleFrameOnRenderQueue(forceFullDirty: true)
                continuation.resume()
            }
        }

        return TargetCatalog(
            displays: displays,
            windows: Self.mockWindows,
            activeTarget: target,
            activeLogicalBounds: Self.logicalBounds(for: target, virtualDisplay: vd)
        )
    }

    public func stop() async {
        lock.withLock { state in
            state.isRunning = false
            state.latestFrame = nil
            state.lastRenderedTarget = nil
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            renderQueue.async { [weak self] in
                self?.stopTimerOnRenderQueue()
                continuation.resume()
            }
        }
    }

    public func focusWindowIfNeeded(for target: ActiveTarget) async {
        // No-op in deterministic mock mode.
    }

    private func startTimerOnRenderQueue() {
        stopTimerOnRenderQueue()
        let isStillRunning = lock.withLock { $0.isRunning }
        guard isStillRunning else { return }

        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(deadline: .now() + 0.65, repeating: 0.65)
        timer.setEventHandler { [weak self] in
            self?.emitSingleFrameOnRenderQueue(forceFullDirty: false)
        }
        lock.withLock { state in
            state.timer = timer
        }
        timer.resume()
    }

    private func stopTimerOnRenderQueue() {
        let timer = lock.withLock { state -> DispatchSourceTimer? in
            let t = state.timer
            state.timer = nil
            return t
        }
        timer?.cancel()
    }

    /// Always executed strictly serially on `renderQueue` — never called concurrently across threads.
    private func emitSingleFrameOnRenderQueue(forceFullDirty: Bool = false) {
        let (running, target, tick, cursor, prevCursor, prevTarget, showsCursor, prompts) = lock.withLock {
            state -> (Bool, ActiveTarget, UInt64, CGPoint, CGPoint, ActiveTarget?, Bool, [String]) in
            guard state.isRunning else {
                return (false, state.activeTarget, state.tick, state.cursorNorm, state.lastRenderedCursorNorm, state.lastRenderedTarget, state.showsCursor, [])
            }
            state.tick += 1
            let prevC = state.lastRenderedCursorNorm
            let prevT = state.lastRenderedTarget
            state.lastRenderedCursorNorm = state.cursorNorm
            state.lastRenderedTarget = state.activeTarget
            return (true, state.activeTarget, state.tick, state.cursorNorm, prevC, prevT, state.showsCursor, state.recentPrompts)
        }
        guard running else { return }

        let vd = lock.withLock { $0.mockVirtualDisplay }
        let (nativeW, nativeH) = Self.nativeResolution(for: target, virtualDisplay: vd)
        guard let (pixelBuffer, image, caretDirtyRect) = Self.renderSyntheticSceneToPixelBuffer(
            target: target,
            width: nativeW,
            height: nativeH,
            tick: tick,
            cursorNorm: cursor,
            drawCursor: showsCursor,
            prompts: prompts
        ) else {
            return
        }

        var dirtyRects: [CGRect] = []
        if !forceFullDirty && prevTarget == target {
            if showsCursor && (cursor != prevCursor) {
                let r1 = CGRect(x: prevCursor.x * CGFloat(nativeW) - 12, y: prevCursor.y * CGFloat(nativeH) - 12, width: 64, height: 72)
                let r2 = CGRect(x: cursor.x * CGFloat(nativeW) - 12, y: cursor.y * CGFloat(nativeH) - 12, width: 64, height: 72)
                dirtyRects.append(r1)
                dirtyRects.append(r2)
            } else {
                dirtyRects.append(caretDirtyRect)
            }
        }

        let frame = CapturedFrame(
            image: image,
            pixelBuffer: pixelBuffer,
            nativeWidth: nativeW,
            nativeHeight: nativeH,
            target: target,
            logicalBounds: Self.logicalBounds(for: target, virtualDisplay: vd),
            dirtyRects: dirtyRects
        )

        let callback = lock.withLock { state -> (@Sendable (CapturedFrame) -> Void)? in
            guard state.isRunning else { return nil }
            state.latestFrame = frame
            return state.onFrame
        }
        callback?(frame)
    }

    private static func targetExists(_ target: ActiveTarget, displays: [DisplayInfo]) -> Bool {
        switch target.type {
        case .display: return displays.contains(where: { $0.id == target.id })
        case .window: return mockWindows.contains(where: { $0.id == target.id })
        }
    }

    private static func logicalBounds(for target: ActiveTarget, virtualDisplay: DisplayInfo?) -> CGRect {
        let displays = virtualDisplay.map { mockDisplays + [$0] } ?? mockDisplays
        switch target.type {
        case .display:
            return displays.first(where: { $0.id == target.id })?.logicalBounds ?? CGRect(x: 0, y: 0, width: 1200, height: 750)
        case .window:
            return mockWindows.first(where: { $0.id == target.id })?.logicalBounds ?? CGRect(x: 120, y: 70, width: 960, height: 620)
        }
    }

    private static func nativeResolution(for target: ActiveTarget, virtualDisplay: DisplayInfo?) -> (Int, Int) {
        let displays = virtualDisplay.map { mockDisplays + [$0] } ?? mockDisplays
        switch target.type {
        case .display:
            if let d = displays.first(where: { $0.id == target.id }) {
                return (d.width, d.height)
            }
            return (2400, 1500)
        case .window:
            if let w = mockWindows.first(where: { $0.id == target.id }) {
                return (w.width * 2, w.height * 2)
            }
            return (1920, 1240)
        }
    }

    // MARK: - Clean Apple Keynote Light-Mode macOS Desktop Renderer

    private static func renderSyntheticSceneToPixelBuffer(
        target: ActiveTarget,
        width: Int,
        height: Int,
        tick: UInt64,
        cursorNorm: CGPoint,
        drawCursor: Bool,
        prompts: [String]
    ) -> (CVPixelBuffer, CGImage, CGRect)? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pbOut: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pbOut
        )
        guard status == kCVReturnSuccess, let pixelBuffer = pbOut else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(true)

        let w = CGFloat(width)
        let h = CGFloat(height)
        let aspect = w / max(h, 1)
        let isPortrait = aspect < 0.92
        let isWideShort = aspect >= 1.65
        let isWindow = (target.type == .window)

        let s: CGFloat
        if isPortrait {
            s = max(0.75, min(1.55, w / 920.0))
        } else if isWideShort {
            s = max(0.72, min(1.35, min(w / 1880.0, h / 900.0)))
        } else {
            s = max(0.80, min(1.45, min(w / 2060.0, h / 1380.0)))
        }

        // 1) Soft airy Apple Light-Mode macOS wallpaper (luminous sky-silver abstract waves)
        drawLightMacWallpaper(in: ctx, colorSpace: colorSpace, w: w, h: h, isSecondaryDisplay: target.type == .display && target.id == 2)

        // 2) Translucent white macOS Menu Bar
        let menubarH: CGFloat = isWindow ? 0 : round(48 * s)
        if !isWindow {
            drawMacMenuBar(in: ctx, w: w, menubarH: menubarH, s: s, isPortrait: isPortrait)
        }

        // 3) Clean floating Light-Mode macOS Dock
        let dockH: CGFloat = isWindow ? 0 : round((isWideShort ? 74 : 86) * s)
        let dockBottomGap: CGFloat = isWindow ? 0 : round((isWideShort ? 14 : 20) * s)
        if !isWindow {
            drawMacDock(in: ctx, w: w, h: h, dockH: dockH, bottomGap: dockBottomGap, s: s, isPortrait: isPortrait)
        }

        // 4) ONE clean, calm, spacious Light-Mode macOS Notes / Workspace Window
        let winRect: CGRect
        if isWindow {
            winRect = CGRect(x: 0, y: 0, width: w, height: h)
        } else if isPortrait {
            let sideMargin = round(w * 0.055)
            let topLimit = menubarH + round(h * 0.045)
            let bottomLimit = h - dockH - dockBottomGap - round(h * 0.045)
            let availH = max(320, bottomLimit - topLimit)
            let desiredH = min(availH, round(w * 1.24))
            let winY = topLimit + round((availH - desiredH) * 0.42)
            winRect = CGRect(x: sideMargin, y: winY, width: w - sideMargin * 2, height: desiredH)
        } else if isWideShort {
            let sideMargin = round(w * 0.085)
            let topY = menubarH + round(22 * s)
            let bottomY = h - dockH - dockBottomGap - round(22 * s)
            winRect = CGRect(x: sideMargin, y: topY, width: w - sideMargin * 2, height: max(260, bottomY - topY))
        } else {
            let sideMargin = round(w * 0.095)
            let topGap = round(max(44 * s, (h - menubarH - dockH - dockBottomGap) * 0.075))
            let bottomGap = round(max(44 * s, (h - menubarH - dockH - dockBottomGap) * 0.08))
            let topY = menubarH + topGap
            let bottomY = h - dockH - dockBottomGap - bottomGap
            winRect = CGRect(x: sideMargin, y: topY, width: w - sideMargin * 2, height: max(320, bottomY - topY))
        }

        let caretDirtyRect = drawCleanNotesWindow(
            in: ctx,
            winRect: winRect,
            s: s,
            isWindow: isWindow,
            isPortrait: isPortrait,
            isWideShort: isWideShort,
            tick: tick,
            prompts: prompts
        )

        // 5) Crisp macOS pointer (only when showsCursor is enabled)
        if drawCursor {
            drawMacPointer(in: ctx, x: cursorNorm.x * w, y: cursorNorm.y * h, s: s)
        }

        guard let image = ctx.makeImage() else { return nil }
        return (pixelBuffer, image, caretDirtyRect)
    }

    private static func drawLightMacWallpaper(
        in ctx: CGContext,
        colorSpace: CGColorSpace,
        w: CGFloat,
        h: CGFloat,
        isSecondaryDisplay: Bool
    ) {
        let baseColors: [CGColor] = isSecondaryDisplay
            ? [
                CGColor(red: 0.87, green: 0.94, blue: 0.96, alpha: 1),
                CGColor(red: 0.92, green: 0.96, blue: 0.98, alpha: 1),
                CGColor(red: 0.95, green: 0.94, blue: 0.98, alpha: 1)
            ]
            : [
                CGColor(red: 0.84, green: 0.92, blue: 0.99, alpha: 1),
                CGColor(red: 0.92, green: 0.96, blue: 1.00, alpha: 1),
                CGColor(red: 0.95, green: 0.93, blue: 0.99, alpha: 1)
            ]

        if let grad = CGGradient(colorsSpace: colorSpace, colors: baseColors as CFArray, locations: [0, 0.52, 1]) {
            ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
        }

        // Soft luminous abstract atmospheric blooms (pure smooth radial gradients, zero clutter)
        let blooms: [(center: CGPoint, radius: CGFloat, color: CGColor)] = [
            (
                CGPoint(x: w * 0.16, y: h * 0.22),
                max(w, h) * 0.55,
                CGColor(red: 0.62, green: 0.82, blue: 1.00, alpha: 0.42)
            ),
            (
                CGPoint(x: w * 0.86, y: h * 0.28),
                max(w, h) * 0.52,
                CGColor(red: 0.72, green: 0.93, blue: 0.88, alpha: 0.34)
            ),
            (
                CGPoint(x: w * 0.54, y: h * 0.86),
                max(w, h) * 0.58,
                CGColor(red: 0.86, green: 0.84, blue: 1.00, alpha: 0.36)
            )
        ]

        for bloom in blooms {
            let transparent = bloom.color.copy(alpha: 0.0) ?? CGColor(red: 1, green: 1, blue: 1, alpha: 0)
            if let radial = CGGradient(colorsSpace: colorSpace, colors: [bloom.color, transparent] as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(
                    radial,
                    startCenter: bloom.center,
                    startRadius: 0,
                    endCenter: bloom.center,
                    endRadius: bloom.radius,
                    options: []
                )
            }
        }
    }

    private static var isEnglishMock: Bool {
        let lang = ProcessInfo.processInfo.environment["JR_MOCK_LANG"]?.lowercased() ?? ""
        return lang.hasPrefix("en")
    }

    private static func drawMacMenuBar(
        in ctx: CGContext,
        w: CGFloat,
        menubarH: CGFloat,
        s: CGFloat,
        isPortrait: Bool
    ) {
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.78))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: menubarH))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.06))
        ctx.fill(CGRect(x: 0, y: menubarH - 1, width: w, height: 1))

        let en = isEnglishMock
        let inkPrimary = CGColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 0.92)
        let inkSecondary = CGColor(red: 0.16, green: 0.18, blue: 0.21, alpha: 0.78)
        let fontSize = round(21 * s)
        let textY = round((menubarH - fontSize * 1.18) * 0.5)

        let leftX = round(26 * s)
        drawCoreText("", in: ctx, at: CGPoint(x: leftX, y: textY - round(1 * s)), size: round(23 * s), weight: .semibold, color: inkPrimary)
        drawCoreText(en ? "Notes" : "备忘录", in: ctx, at: CGPoint(x: leftX + round(38 * s), y: textY), size: fontSize, weight: .semibold, color: inkPrimary)

        if !isPortrait {
            let items = en ? ["File", "Edit", "Format", "View"] : ["文件", "编辑", "格式", "显示"]
            var x = leftX + round((en ? 124 : 128) * s)
            for item in items {
                drawCoreText(item, in: ctx, at: CGPoint(x: x, y: textY), size: fontSize, weight: .regular, color: inkSecondary)
                x += round((en ? 76 : 74) * s)
            }
        }

        // Right-side clean time + battery + Wi-Fi (upright vector icons, zero personal/debug labels)
        let timeStr = "10:09"
        let timeWidth = measureCoreTextWidth(timeStr, size: fontSize, weight: .medium)
        let rightPad = round(26 * s)
        let timeX = w - rightPad - timeWidth
        drawCoreText(timeStr, in: ctx, at: CGPoint(x: timeX, y: textY), size: fontSize, weight: .medium, color: inkPrimary)

        // Battery capsule
        let batW = round(34 * s)
        let batH = round(17 * s)
        let batX = timeX - round(22 * s) - batW
        let batY = round((menubarH - batH) * 0.5)
        let batRect = CGRect(x: batX, y: batY, width: batW, height: batH)
        ctx.setStrokeColor(CGColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 0.72))
        ctx.setLineWidth(max(1.5, 1.8 * s))
        ctx.addPath(CGPath(roundedRect: batRect, cornerWidth: 4 * s, cornerHeight: 4 * s, transform: nil))
        ctx.strokePath()
        ctx.setFillColor(CGColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 0.85))
        let fillRect = batRect.insetBy(dx: 3 * s, dy: 3 * s)
        ctx.addPath(CGPath(roundedRect: CGRect(x: fillRect.minX, y: fillRect.minY, width: fillRect.width * 0.82, height: fillRect.height), cornerWidth: 2 * s, cornerHeight: 2 * s, transform: nil))
        ctx.fillPath()
        ctx.fill(CGRect(x: batRect.maxX + 2 * s, y: batRect.midY - 3 * s, width: 2.5 * s, height: 6 * s))

        // Wi-Fi arcs
        let wifiCenterX = batX - round(26 * s)
        let wifiCenterY = menubarH * 0.64
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 0.82))
        ctx.setLineWidth(max(1.8, 2.2 * s))
        ctx.setLineCap(.round)
        for radius in [5.5 * s, 10.5 * s, 15.5 * s] {
            ctx.beginPath()
            ctx.addArc(
                center: CGPoint(x: wifiCenterX, y: wifiCenterY),
                radius: radius,
                startAngle: .pi * 1.24,
                endAngle: .pi * 1.76,
                clockwise: false
            )
            ctx.strokePath()
        }
        ctx.setFillColor(CGColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 0.88))
        ctx.fillEllipse(in: CGRect(x: wifiCenterX - 2 * s, y: wifiCenterY - 2 * s, width: 4 * s, height: 4 * s))
        ctx.restoreGState()
    }

    private static func drawCleanNotesWindow(
        in ctx: CGContext,
        winRect: CGRect,
        s: CGFloat,
        isWindow: Bool,
        isPortrait: Bool,
        isWideShort: Bool,
        tick: UInt64,
        prompts: [String]
    ) -> CGRect {
        let cornerR: CGFloat = isWindow ? 0 : round(24 * s)
        let winPath = CGPath(roundedRect: winRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        // Subtle soft elevation shadow
        if !isWindow {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -18 * s),
                blur: 48 * s,
                color: CGColor(red: 0.08, green: 0.14, blue: 0.26, alpha: 0.14)
            )
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.98))
            ctx.addPath(winPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Clip interior of rounded window cleanly
        ctx.saveGState()
        ctx.addPath(winPath)
        ctx.clip()

        // Main pure white canvas background
        ctx.setFillColor(CGColor(red: 0.995, green: 0.997, blue: 1.0, alpha: 0.99))
        ctx.fill(winRect)

        let showSidebar = !isPortrait && winRect.width >= 960 * s
        let sidebarW: CGFloat = showSidebar ? round(min(360 * s, winRect.width * 0.265)) : 0

        if showSidebar {
            let sidebarRect = CGRect(x: winRect.minX, y: winRect.minY, width: sidebarW, height: winRect.height)
            ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.985, alpha: 1))
            ctx.fill(sidebarRect)
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.06))
            ctx.fill(CGRect(x: sidebarRect.maxX - 1, y: winRect.minY, width: 1, height: winRect.height))
        }

        // Authentic macOS traffic light buttons
        let lightSize = round(16 * s)
        let lightGap = round(28 * s)
        let lightY = winRect.minY + round(24 * s)
        let lightX0 = winRect.minX + round(26 * s)
        let trafficColors: [CGColor] = [
            CGColor(red: 1.00, green: 0.37, blue: 0.34, alpha: 1),
            CGColor(red: 1.00, green: 0.74, blue: 0.18, alpha: 1),
            CGColor(red: 0.16, green: 0.78, blue: 0.25, alpha: 1)
        ]
        for (i, c) in trafficColors.enumerated() {
            ctx.setFillColor(c)
            ctx.fillEllipse(in: CGRect(x: lightX0 + CGFloat(i) * lightGap, y: lightY, width: lightSize, height: lightSize))
        }

        // Clean sidebar note list (minimal, calm, zero noise)
        let en = isEnglishMock
        if showSidebar {
            let sideItems: [(title: String, sub: String, active: Bool)] = en
                ? [
                    ("Weekend Trip", "3 items", true),
                    ("Design Notes", "Light & minimal", false),
                    ("Weekly Sync", "Mon 2:00 PM", false)
                ]
                : [
                    ("周末出行计划", "3 项待办", true),
                    ("产品视觉灵感", "浅色留白与呼吸感", false),
                    ("下周会议纪要", "周一下午 2:00", false)
                ]
            var itemY = winRect.minY + round(76 * s)
            let itemH = round((isWideShort ? 78 : 88) * s)
            let itemPadX = round(18 * s)
            let itemW = sidebarW - itemPadX * 2

            for item in sideItems {
                if itemY + itemH > winRect.maxY - round(24 * s) { break }
                let rowRect = CGRect(x: winRect.minX + itemPadX, y: itemY, width: itemW, height: itemH)
                if item.active {
                    ctx.setFillColor(CGColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 0.11))
                    ctx.addPath(CGPath(roundedRect: rowRect, cornerWidth: 14 * s, cornerHeight: 14 * s, transform: nil))
                    ctx.fillPath()
                }
                let titleColor = item.active
                    ? CGColor(red: 0.04, green: 0.36, blue: 0.84, alpha: 1)
                    : CGColor(red: 0.16, green: 0.17, blue: 0.20, alpha: 0.92)
                let subColor = CGColor(red: 0.45, green: 0.48, blue: 0.53, alpha: 0.92)
                drawCoreText(item.title, in: ctx, at: CGPoint(x: rowRect.minX + round(18 * s), y: rowRect.minY + round(15 * s)), size: round(22 * s), weight: .semibold, color: titleColor)
                drawCoreText(item.sub, in: ctx, at: CGPoint(x: rowRect.minX + round(18 * s), y: rowRect.minY + round(48 * s)), size: round(17 * s), weight: .regular, color: subColor)
                itemY += itemH + round(10 * s)
            }
        }

        // Main spacious note canvas
        let contentX = winRect.minX + sidebarW + round((isPortrait ? 44 : 66) * s)
        let contentRight = winRect.maxX - round((isPortrait ? 44 : 66) * s)
        let contentW = max(200, contentRight - contentX)

        let titleSize = round((isPortrait ? 38 : (isWideShort ? 36 : 42)) * s)
        let metaSize = round((isPortrait ? 20 : 20) * s)
        let bodySize = round((isPortrait ? 25 : (isWideShort ? 23 : 26)) * s)

        let titleY = winRect.minY + round((isPortrait ? 78 : (isWideShort ? 52 : 76)) * s)
        drawCoreText(
            en ? "Weekend Trip" : "周末出行计划",
            in: ctx,
            at: CGPoint(x: contentX, y: titleY),
            size: titleSize,
            weight: .semibold,
            color: CGColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1)
        )

        let metaY = titleY + round(titleSize * 1.38)
        drawCoreText(
            en ? "Today · 10:09" : "今天 · 10:09",
            in: ctx,
            at: CGPoint(x: contentX, y: metaY),
            size: metaSize,
            weight: .regular,
            color: CGColor(red: 0.52, green: 0.55, blue: 0.59, alpha: 1)
        )

        // Subtle divider hairline
        let divY = metaY + round(metaSize * 1.7)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.06))
        ctx.fill(CGRect(x: contentX, y: divY, width: contentW, height: 1))

        // Clean airy checklist rows
        let checklist: [(done: Bool, text: String)] = en
            ? [
                (true, "Book Saturday morning train & hotel"),
                (true, "Pack camera lens and travel charger"),
                (false, "Sync favorite photos to Mac")
            ]
            : [
                (true, "预订周六上午高铁票与酒店"),
                (true, "整理相机镜头与便携充电器"),
                (false, "出发前同步精选相册到 Mac")
            ]

        var rowY = divY + round((isWideShort ? 26 : 36) * s)
        let rowStep = round((isPortrait ? 76 : (isWideShort ? 58 : 72)) * s)
        let checkR = round((isWideShort ? 13 : 15) * s)

        for item in checklist {
            if rowY + rowStep > winRect.maxY - round(96 * s) { break }
            let circleRect = CGRect(x: contentX, y: rowY + round(3 * s), width: checkR * 2, height: checkR * 2)
            if item.done {
                ctx.setFillColor(CGColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1))
                ctx.fillEllipse(in: circleRect)
                ctx.saveGState()
                ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.setLineWidth(max(2.2, 2.8 * s))
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: circleRect.minX + checkR * 0.56, y: circleRect.midY + checkR * 0.04))
                ctx.addLine(to: CGPoint(x: circleRect.minX + checkR * 0.90, y: circleRect.midY + checkR * 0.38))
                ctx.addLine(to: CGPoint(x: circleRect.minX + checkR * 1.48, y: circleRect.midY - checkR * 0.34))
                ctx.strokePath()
                ctx.restoreGState()
            } else {
                ctx.setStrokeColor(CGColor(red: 0.72, green: 0.75, blue: 0.80, alpha: 1))
                ctx.setLineWidth(max(2.0, 2.4 * s))
                ctx.strokeEllipse(in: circleRect)
            }

            let textColor = item.done
                ? CGColor(red: 0.24, green: 0.26, blue: 0.30, alpha: 0.82)
                : CGColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1)
            drawCoreText(
                item.text,
                in: ctx,
                at: CGPoint(x: contentX + checkR * 2 + round(20 * s), y: rowY),
                size: bodySize,
                weight: item.done ? .regular : .medium,
                color: textColor
            )
            rowY += rowStep
        }

        // Calm soft-tinted note summary card at bottom (with subtle blinking insertion caret for live delta/dirty-rect tests)
        let latestLine = prompts.last ?? (en ? "Check the forecast before heading out." : "出发前确认天气预报，资料已整理在桌面。")
        let cardH = round((isWideShort ? 78 : 96) * s)
        let cardY = min(rowY + round((isWideShort ? 12 : 24) * s), winRect.maxY - cardH - round(26 * s))
        var caretDirtyRect = CGRect(x: contentX, y: max(winRect.minY, cardY), width: round(32 * s), height: round(48 * s))

        if cardY > divY + round(60 * s) && cardY + cardH <= winRect.maxY - round(16 * s) {
            let cardRect = CGRect(x: contentX, y: cardY, width: contentW, height: cardH)
            let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 16 * s, cornerHeight: 16 * s, transform: nil)
            ctx.setFillColor(CGColor(red: 0.945, green: 0.968, blue: 1.0, alpha: 1))
            ctx.addPath(cardPath)
            ctx.fillPath()
            ctx.setStrokeColor(CGColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 0.14))
            ctx.setLineWidth(max(1, 1.5 * s))
            ctx.addPath(cardPath)
            ctx.strokePath()

            let cardTextSize = round((isWideShort ? 21 : 23) * s)
            let textX = cardRect.minX + round(24 * s)
            let textY = cardRect.minY + round((cardH - cardTextSize * 1.25) * 0.5)
            drawCoreText(
                latestLine,
                in: ctx,
                at: CGPoint(x: textX, y: textY),
                size: cardTextSize,
                weight: .regular,
                color: CGColor(red: 0.16, green: 0.24, blue: 0.38, alpha: 0.92)
            )

            let lineW = min(contentW - round(56 * s), measureCoreTextWidth(latestLine, size: cardTextSize, weight: .regular))
            let caretX = textX + lineW + round(6 * s)
            let caretH = round(cardTextSize * 1.18)
            let caretY = cardRect.minY + round((cardH - caretH) * 0.5)
            caretDirtyRect = CGRect(x: caretX - round(6 * s), y: caretY - round(6 * s), width: round(16 * s), height: caretH + round(12 * s))

            if tick % 2 == 1 {
                ctx.setFillColor(CGColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 0.92))
                ctx.addPath(CGPath(roundedRect: CGRect(x: caretX, y: caretY, width: max(2.5, 3.2 * s), height: caretH), cornerWidth: 1.5 * s, cornerHeight: 1.5 * s, transform: nil))
                ctx.fillPath()
            }
        }

        ctx.restoreGState()

        // Crisp subtle 1px window border
        if !isWindow {
            ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.08))
            ctx.setLineWidth(max(1, 1.4 * s))
            ctx.addPath(winPath)
            ctx.strokePath()
        }

        return caretDirtyRect
    }

    private static func drawMacDock(
        in ctx: CGContext,
        w: CGFloat,
        h: CGFloat,
        dockH: CGFloat,
        bottomGap: CGFloat,
        s: CGFloat,
        isPortrait: Bool
    ) {
        let iconCount = isPortrait ? 5 : 7
        let iconSize = round(dockH * 0.68)
        let iconGap = round(iconSize * 0.26)
        let padX = round(iconSize * 0.34)
        let dockW = CGFloat(iconCount) * iconSize + CGFloat(iconCount - 1) * iconGap + padX * 2
        let dockRect = CGRect(x: round((w - dockW) * 0.5), y: h - bottomGap - dockH, width: dockW, height: dockH)
        let dockRadius = round(dockH * 0.30)
        let dockPath = CGPath(roundedRect: dockRect, cornerWidth: dockRadius, cornerHeight: dockRadius, transform: nil)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -8 * s),
            blur: 24 * s,
            color: CGColor(red: 0.08, green: 0.14, blue: 0.24, alpha: 0.12)
        )
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.64))
        ctx.addPath(dockPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.84))
        ctx.setLineWidth(max(1.2, 1.5 * s))
        ctx.addPath(dockPath)
        ctx.strokePath()

        let iconY = dockRect.minY + round((dockH - iconSize) * 0.44)
        let iconKinds: [Int] = isPortrait ? [0, 1, 2, 3, 4] : [0, 1, 2, 3, 4, 5, 6]

        for (idx, kind) in iconKinds.enumerated() {
            let iconX = dockRect.minX + padX + CGFloat(idx) * (iconSize + iconGap)
            let rect = CGRect(x: iconX, y: iconY, width: iconSize, height: iconSize)
            drawDockIcon(kind: kind, in: ctx, rect: rect, s: s)

            // Active indicator dot under Notes (kind == 2)
            if kind == 2 {
                let dotR = max(2.2, 2.8 * s)
                ctx.setFillColor(CGColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 0.72))
                ctx.fillEllipse(in: CGRect(x: rect.midX - dotR, y: dockRect.maxY - round(8 * s) - dotR, width: dotR * 2, height: dotR * 2))
            }
        }
    }

    private static func drawDockIcon(kind: Int, in ctx: CGContext, rect: CGRect, s: CGFloat) {
        let r = round(rect.width * 0.23)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        switch kind {
        case 0: // Finder
            ctx.setFillColor(CGColor(red: 0.22, green: 0.61, blue: 0.99, alpha: 1))
            ctx.fill(rect)
            ctx.setFillColor(CGColor(red: 0.44, green: 0.76, blue: 1.0, alpha: 1))
            ctx.fill(CGRect(x: rect.midX, y: rect.minY, width: rect.width * 0.5, height: rect.height))
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.94))
            ctx.setLineWidth(max(1.8, 2.2 * s))
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.addArc(center: CGPoint(x: rect.midX, y: rect.midY - rect.height * 0.04), radius: rect.width * 0.26, startAngle: 0.22 * .pi, endAngle: 0.78 * .pi, clockwise: false)
            ctx.strokePath()
        case 1: // Safari
            ctx.setFillColor(CGColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 1))
            ctx.fill(rect)
            let dial = rect.insetBy(dx: rect.width * 0.12, dy: rect.height * 0.12)
            ctx.setFillColor(CGColor(red: 0.11, green: 0.56, blue: 0.98, alpha: 1))
            ctx.fillEllipse(in: dial)
            ctx.setFillColor(CGColor(red: 1.0, green: 0.34, blue: 0.30, alpha: 1))
            let needle = CGMutablePath()
            needle.move(to: CGPoint(x: rect.midX + rect.width * 0.18, y: rect.midY - rect.height * 0.18))
            needle.addLine(to: CGPoint(x: rect.midX - rect.width * 0.05, y: rect.midY - rect.height * 0.05))
            needle.addLine(to: CGPoint(x: rect.midX + rect.width * 0.05, y: rect.midY + rect.height * 0.05))
            needle.closeSubpath()
            ctx.addPath(needle)
            ctx.fillPath()
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
            let needle2 = CGMutablePath()
            needle2.move(to: CGPoint(x: rect.midX - rect.width * 0.18, y: rect.midY + rect.height * 0.18))
            needle2.addLine(to: CGPoint(x: rect.midX - rect.width * 0.05, y: rect.midY - rect.height * 0.05))
            needle2.addLine(to: CGPoint(x: rect.midX + rect.width * 0.05, y: rect.midY + rect.height * 0.05))
            needle2.closeSubpath()
            ctx.addPath(needle2)
            ctx.fillPath()
        case 2: // Notes
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(rect)
            ctx.setFillColor(CGColor(red: 1.0, green: 0.79, blue: 0.18, alpha: 1))
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 0.30))
            ctx.setFillColor(CGColor(red: 0.85, green: 0.87, blue: 0.90, alpha: 1))
            for row in 0..<3 {
                let y = rect.minY + rect.height * (0.48 + CGFloat(row) * 0.16)
                ctx.fill(CGRect(x: rect.minX + rect.width * 0.16, y: y, width: rect.width * 0.68, height: max(1.2, 1.5 * s)))
            }
        case 3: // Photos
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(rect)
            let petalColors: [CGColor] = [
                CGColor(red: 1.00, green: 0.38, blue: 0.35, alpha: 0.85),
                CGColor(red: 1.00, green: 0.68, blue: 0.20, alpha: 0.85),
                CGColor(red: 0.98, green: 0.86, blue: 0.22, alpha: 0.85),
                CGColor(red: 0.26, green: 0.80, blue: 0.44, alpha: 0.85),
                CGColor(red: 0.20, green: 0.62, blue: 0.98, alpha: 0.85),
                CGColor(red: 0.62, green: 0.42, blue: 0.96, alpha: 0.85)
            ]
            let pr = rect.width * 0.155
            let ringR = rect.width * 0.19
            for (i, c) in petalColors.enumerated() {
                let angle = CGFloat(i) * (.pi / 3.0) - .pi / 2.0
                let px = rect.midX + cos(angle) * ringR
                let py = rect.midY + sin(angle) * ringR
                ctx.setFillColor(c)
                ctx.fillEllipse(in: CGRect(x: px - pr, y: py - pr, width: pr * 2, height: pr * 2))
            }
        case 4: // Messages
            ctx.setFillColor(CGColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1))
            ctx.fill(rect)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
            let bubble = rect.insetBy(dx: rect.width * 0.20, dy: rect.height * 0.24)
            ctx.fillEllipse(in: bubble)
        case 5: // Calendar
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(rect)
            ctx.setFillColor(CGColor(red: 0.98, green: 0.27, blue: 0.24, alpha: 1))
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 0.30))
            let daySize = round(rect.height * 0.40)
            let dayW = measureCoreTextWidth("20", size: daySize, weight: .semibold)
            drawCoreText("20", in: ctx, at: CGPoint(x: rect.midX - dayW * 0.5, y: rect.minY + rect.height * 0.38), size: daySize, weight: .semibold, color: CGColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1))
        default: // Settings
            ctx.setFillColor(CGColor(red: 0.84, green: 0.86, blue: 0.89, alpha: 1))
            ctx.fill(rect)
            let gear = rect.insetBy(dx: rect.width * 0.22, dy: rect.height * 0.22)
            ctx.setStrokeColor(CGColor(red: 0.34, green: 0.37, blue: 0.42, alpha: 1))
            ctx.setLineWidth(max(3, rect.width * 0.11))
            ctx.strokeEllipse(in: gear)
        }

        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.08))
        ctx.setLineWidth(max(0.8, 1.0 * s))
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawMacPointer(in ctx: CGContext, x cx: CGFloat, y cy: CGFloat, s: CGFloat) {
        let k = max(0.85, min(1.25, s))
        let pointer = CGMutablePath()
        pointer.move(to: CGPoint(x: cx, y: cy))
        pointer.addLine(to: CGPoint(x: cx, y: cy + 32 * k))
        pointer.addLine(to: CGPoint(x: cx + 9 * k, y: cy + 24 * k))
        pointer.addLine(to: CGPoint(x: cx + 16 * k, y: cy + 36 * k))
        pointer.addLine(to: CGPoint(x: cx + 21 * k, y: cy + 33 * k))
        pointer.addLine(to: CGPoint(x: cx + 14 * k, y: cy + 21 * k))
        pointer.addLine(to: CGPoint(x: cx + 24 * k, y: cy + 21 * k))
        pointer.closeSubpath()

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2 * k), blur: 5 * k, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22))
        ctx.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1))
        ctx.addPath(pointer)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
        ctx.setLineWidth(2.6 * k)
        ctx.addPath(pointer)
        ctx.strokePath()
    }

    private static func measureCoreTextWidth(_ text: String, size: CGFloat, weight: NSFont.Weight, mono: Bool = false) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let ctFont: CTFont
        if mono {
            ctFont = CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        } else {
            let uiType: CTFontUIFontType = (weight == .semibold || weight == .medium) ? .emphasizedSystem : .system
            ctFont = CTFontCreateUIFontForLanguage(uiType, size, nil) ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
        }
        let attrs: [CFString: Any] = [kCTFontAttributeName: ctFont]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private static func drawCoreText(
        _ text: String,
        in ctx: CGContext,
        at topLeftPoint: CGPoint,
        size: CGFloat,
        weight: NSFont.Weight,
        mono: Bool = false,
        color: CGColor
    ) {
        guard !text.isEmpty else { return }
        let ctFont: CTFont
        if mono {
            ctFont = CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        } else {
            let uiType: CTFontUIFontType = (weight == .semibold || weight == .medium) ? .emphasizedSystem : .system
            ctFont = CTFontCreateUIFontForLanguage(uiType, size, nil) ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
        }

        let attrs: [CFString: Any] = [
            kCTFontAttributeName: ctFont,
            kCTForegroundColorAttributeName: color
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)

        var ascent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, nil, nil)

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: topLeftPoint.x, y: topLeftPoint.y + ascent)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
