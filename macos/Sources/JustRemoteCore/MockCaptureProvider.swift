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
        var showsCursorUpdateCount: Int = 0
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

    public var currentShowsCursor: Bool {
        lock.withLock { $0.showsCursor }
    }

    public var showsCursorUpdateCount: Int {
        lock.withLock { $0.showsCursorUpdateCount }
    }

    public func setShowsCursor(_ shows: Bool) async {
        let shouldRedraw = lock.withLock { state -> Bool in
            guard state.showsCursor != shows else { return false }
            state.showsCursor = shows
            state.showsCursorUpdateCount += 1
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

    // MARK: - Procedural High-DPI Test Canvas Renderer

    private static var isEnglishMock: Bool {
        (ProcessInfo.processInfo.environment["JR_MOCK_LANG"]?.lowercased() ?? "").hasPrefix("en")
    }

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
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pbOut) == kCVReturnSuccess,
              let pixelBuffer = pbOut else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(true)

        let w = CGFloat(width)
        let h = CGFloat(height)
        let s = max(0.75, min(1.4, min(w / 1800.0, h / 1100.0)))
        let isSecondary = (target.type == .display && target.id == 2)
        let isWindow = (target.type == .window)

        // 1) Crisp neutral light surface + calibration grid (ideal for Retina sharpness & HEVC/QOI tests)
        ctx.setFillColor(isSecondary
            ? CGColor(red: 0.93, green: 0.96, blue: 0.97, alpha: 1)
            : CGColor(red: 0.94, green: 0.96, blue: 0.99, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let gridStep = max(40, round(80 * s))
        ctx.setStrokeColor(CGColor(red: 0.12, green: 0.20, blue: 0.34, alpha: 0.06))
        ctx.setLineWidth(1)
        var gx: CGFloat = gridStep
        while gx < w {
            ctx.move(to: CGPoint(x: gx, y: 0))
            ctx.addLine(to: CGPoint(x: gx, y: h))
            gx += gridStep
        }
        var gy: CGFloat = gridStep
        while gy < h {
            ctx.move(to: CGPoint(x: 0, y: gy))
            ctx.addLine(to: CGPoint(x: w, y: gy))
            gy += gridStep
        }
        ctx.strokePath()

        // 2) Clean window card with traffic lights, header metadata, prompt feedback, & blinking caret
        let padX = isWindow ? 0 : round(w * 0.08)
        let padY = isWindow ? 0 : round(h * 0.09)
        let winRect = CGRect(x: padX, y: padY, width: max(240, w - padX * 2), height: max(200, h - padY * 2))
        let cornerR: CGFloat = isWindow ? 0 : round(20 * s)
        let winPath = CGPath(roundedRect: winRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        ctx.saveGState()
        ctx.addPath(winPath)
        ctx.clip()
        ctx.setFillColor(CGColor(red: 0.995, green: 0.997, blue: 1.0, alpha: 1))
        ctx.fill(winRect)

        let barH = round(56 * s)
        ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.985, alpha: 1))
        ctx.fill(CGRect(x: winRect.minX, y: winRect.minY, width: winRect.width, height: barH))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.07))
        ctx.fill(CGRect(x: winRect.minX, y: winRect.minY + barH - 1, width: winRect.width, height: 1))

        let dotSize = round(15 * s)
        let dotY = winRect.minY + round((barH - dotSize) * 0.5)
        for (i, rgb) in [(1.0, 0.37, 0.34), (1.0, 0.74, 0.18), (0.16, 0.78, 0.25)].enumerated() {
            ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: winRect.minX + round(22 * s) + CGFloat(i) * round(26 * s), y: dotY, width: dotSize, height: dotSize))
        }

        let title = isWindow
            ? (mockWindows.first(where: { $0.id == target.id })?.title ?? "Window #\(target.id)")
            : (isEnglishMock ? "JustRemote Mock Display #\(target.id)" : "轻远控模拟显示器 #\(target.id)")
        let inkPrimary = CGColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1)
        let inkSecondary = CGColor(red: 0.42, green: 0.46, blue: 0.52, alpha: 1)
        let titleFontSize = round(21 * s)
        drawCoreText(title, in: ctx, at: CGPoint(x: winRect.minX + round(112 * s), y: winRect.minY + round((barH - titleFontSize * 1.2) * 0.5)), size: titleFontSize, weight: .semibold, color: inkPrimary)

        let bodyX = winRect.minX + round(44 * s)
        let bodyY = winRect.minY + barH + round(36 * s)
        let infoText = "\(width)×\(height) · \(target.type.rawValue)#\(target.id) · tick \(tick) · cursor (\(String(format: "%.2f", cursorNorm.x)), \(String(format: "%.2f", cursorNorm.y)))"
        drawCoreText(infoText, in: ctx, at: CGPoint(x: bodyX, y: bodyY), size: round(22 * s), weight: .regular, mono: true, color: inkSecondary)

        let latestLine = prompts.last ?? (isEnglishMock ? "Ready for remote input & Retina sharpness test." : "就绪：等待远控输入与 Retina 清晰度测试。")
        let lineY = bodyY + round(54 * s)
        let lineSize = round(26 * s)
        drawCoreText(latestLine, in: ctx, at: CGPoint(x: bodyX, y: lineY), size: lineSize, weight: .medium, color: inkPrimary)

        let lineW = min(winRect.width - round(108 * s), measureCoreTextWidth(latestLine, size: lineSize, weight: .medium))
        let caretX = bodyX + lineW + round(6 * s)
        let caretH = round(lineSize * 1.18)
        let caretDirtyRect = CGRect(x: caretX - round(6 * s), y: lineY - round(4 * s), width: round(18 * s), height: caretH + round(10 * s))
        if tick % 2 == 1 {
            ctx.setFillColor(CGColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 0.92))
            ctx.fill(CGRect(x: caretX, y: lineY, width: max(2.5, 3.2 * s), height: caretH))
        }
        ctx.restoreGState()

        if !isWindow {
            ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.08))
            ctx.setLineWidth(max(1, 1.4 * s))
            ctx.addPath(winPath)
            ctx.strokePath()
        }

        // 3) Crisp pointer (when OS cursor rendering is enabled)
        if drawCursor {
            drawMacPointer(in: ctx, x: cursorNorm.x * w, y: cursorNorm.y * h, s: s)
        }

        guard let image = ctx.makeImage() else { return nil }
        return (pixelBuffer, image, caretDirtyRect)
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

        ctx.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1))
        ctx.addPath(pointer)
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
        ctx.setLineWidth(2.4 * k)
        ctx.addPath(pointer)
        ctx.strokePath()
    }

    private static func makeCoreTextFont(size: CGFloat, weight: NSFont.Weight, mono: Bool) -> CTFont {
        if mono {
            return CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        }
        let uiType: CTFontUIFontType = (weight == .semibold || weight == .medium) ? .emphasizedSystem : .system
        return CTFontCreateUIFontForLanguage(uiType, size, nil) ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
    }

    private static func measureCoreTextWidth(_ text: String, size: CGFloat, weight: NSFont.Weight, mono: Bool = false) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let attrs: [CFString: Any] = [kCTFontAttributeName: makeCoreTextFont(size: size, weight: weight, mono: mono)]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attrStr), nil, nil, nil))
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
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: makeCoreTextFont(size: size, weight: weight, mono: mono),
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
