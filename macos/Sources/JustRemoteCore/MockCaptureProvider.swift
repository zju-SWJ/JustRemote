import AppKit
import CoreGraphics
@preconcurrency import CoreMedia
import CoreText
import CoreVideo
import Foundation
import os

/// Deterministic high-DPI Retina mock capture provider (renders directly into IOSurface-backed `CVPixelBuffer`
/// via pure thread-safe `CoreText` on a single serial queue so `--headless --mock` exercises real `VideoToolbox` HEVC/H.264).
public final class MockCaptureProvider: CaptureSource, @unchecked Sendable {
    public let isMock: Bool = true

    public static let mockDisplays: [DisplayInfo] = [
        DisplayInfo(
            id: 1,
            name: "内建显示器",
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
            name: "外接显示器 · Studio Display",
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

    public static let mockWindows: [WindowInfo] = [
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
            title: "Terminal — swift test",
            appName: "Terminal",
            bundleId: "com.apple.Terminal",
            displayId: 1,
            width: 860,
            height: 540,
            originX: 180,
            originY: 110
        ),
        WindowInfo(
            id: 1003,
            title: "Safari — JustRemote Protocol",
            appName: "Safari",
            bundleId: "com.apple.Safari",
            displayId: 2,
            width: 1020,
            height: 640,
            originX: 1320,
            originY: 40
        )
    ]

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
        var cursorNorm: CGPoint = CGPoint(x: 0.48, y: 0.52)
        var lastRenderedCursorNorm: CGPoint = CGPoint(x: 0.48, y: 0.52)
        var lastRenderedTarget: ActiveTarget? = nil
        var recentPrompts: [String] = [
            "帮我检查 RemoteEngine 的断网重连逻辑与背压策略",
            "运行 swift test 验证 E2EE 加密与硬件 HEVC 编码"
        ]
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
        let running = lock.withLock { state -> Bool in
            state.recentPrompts.append(text)
            if state.recentPrompts.count > 6 {
                state.recentPrompts.removeFirst(state.recentPrompts.count - 6)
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
        guard let (pixelBuffer, image) = Self.renderSyntheticSceneToPixelBuffer(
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
            let isWindow = (target.type == .window)
            let padX: CGFloat = isWindow ? 0 : 120
            let padBottom: CGFloat = isWindow ? 0 : 110
            let stripRect = CGRect(
                x: padX,
                y: CGFloat(nativeH) - padBottom - 70,
                width: CGFloat(nativeW) - padX * 2,
                height: 70
            )
            if showsCursor && (cursor != prevCursor) {
                let r1 = CGRect(x: prevCursor.x * CGFloat(nativeW) - 12, y: prevCursor.y * CGFloat(nativeH) - 12, width: 64, height: 72)
                let r2 = CGRect(x: cursor.x * CGFloat(nativeW) - 12, y: cursor.y * CGFloat(nativeH) - 12, width: 64, height: 72)
                dirtyRects.append(r1)
                dirtyRects.append(r2)
            } else {
                dirtyRects.append(stripRect)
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

    private static func renderSyntheticSceneToPixelBuffer(
        target: ActiveTarget,
        width: Int,
        height: Int,
        tick: UInt64,
        cursorNorm: CGPoint,
        drawCursor: Bool,
        prompts: [String]
    ) -> (CVPixelBuffer, CGImage)? {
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

        let w = CGFloat(width)
        let h = CGFloat(height)

        let bgColors: [CGColor]
        switch (target.type, target.id) {
        case (.display, 2):
            bgColors = [
                CGColor(red: 0.06, green: 0.08, blue: 0.12, alpha: 1),
                CGColor(red: 0.09, green: 0.12, blue: 0.18, alpha: 1)
            ]
        case (.window, _):
            bgColors = [
                CGColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1),
                CGColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1)
            ]
        default:
            bgColors = [
                CGColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1),
                CGColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1)
            ]
        }

        if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
        }

        let isWindow = (target.type == .window)
        let menubarH: CGFloat = isWindow ? 0 : 56

        if !isWindow {
            ctx.setFillColor(CGColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 0.88))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: menubarH))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
            ctx.fill(CGRect(x: 0, y: menubarH - 2, width: w, height: 2))

            let displayLabel = target.id == 2 ? "外接显示器 · Studio Display (2560×1440)" : "内建显示器 · Retina (2400×1500)"
            drawCoreText("   JustRemote   Codex   Terminal   Window", in: ctx, at: CGPoint(x: 34, y: 14), size: 24, weight: .medium, color: CGColor(gray: 0.93, alpha: 1))
            drawCoreText(displayLabel, in: ctx, at: CGPoint(x: w - 620, y: 15), size: 22, weight: .regular, mono: true, color: CGColor(gray: 0.72, alpha: 1))
        }

        let padX: CGFloat = isWindow ? 0 : 120
        let padTop: CGFloat = isWindow ? 0 : menubarH + 64
        let padBottom: CGFloat = isWindow ? 0 : 110
        let winRect = CGRect(x: padX, y: padTop, width: w - padX * 2, height: h - padTop - padBottom)

        let winPath = CGPath(roundedRect: winRect, cornerWidth: isWindow ? 0 : 24, cornerHeight: isWindow ? 0 : 24, transform: nil)
        ctx.setFillColor(CGColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 0.98))
        ctx.addPath(winPath)
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
        ctx.setLineWidth(2)
        ctx.addPath(winPath)
        ctx.strokePath()

        let titleH: CGFloat = 72
        ctx.setFillColor(CGColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1))
        ctx.fill(CGRect(x: winRect.minX, y: winRect.minY, width: winRect.width, height: titleH))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.08))
        ctx.fill(CGRect(x: winRect.minX, y: winRect.minY + titleH - 2, width: winRect.width, height: 2))

        let lightColors: [CGColor] = [
            CGColor(red: 0.98, green: 0.36, blue: 0.33, alpha: 1),
            CGColor(red: 0.98, green: 0.74, blue: 0.24, alpha: 1),
            CGColor(red: 0.24, green: 0.80, blue: 0.36, alpha: 1)
        ]
        for (i, c) in lightColors.enumerated() {
            ctx.setFillColor(c)
            ctx.fillEllipse(in: CGRect(x: winRect.minX + 30 + CGFloat(i) * 34, y: winRect.minY + 25, width: 22, height: 22))
        }

        let windowTitle: String
        let accent: CGColor
        let lines: [String]
        switch (target.type, target.id) {
        case (.display, 2), (.window, 1003):
            windowTitle = target.type == .window ? "Safari — JustRemote Protocol" : "Studio Display — Architecture & Protocol"
            accent = CGColor(red: 0.38, green: 0.72, blue: 0.98, alpha: 1)
            lines = [
                "// JustRemote Wire Protocol v1.3 — Zero-Cert E2EE + Hardware HEVC",
                "GET  /api/ping    ->  200 OK  (Fast LAN/Bonjour probe)",
                "GET  /ws?v=1.3    ->  Curve25519 ECDH + HKDF-SHA256 + AES-256-GCM",
                "",
                "Binary Header (32B Big-Endian): magic=\"JR\" | v1 | type=3(HEVC/H.264)/2(Crisp)",
                "  • Hardware Video     : VideoToolbox HEVC/H.264 (<=4ms, zero-copy CVPixelBuffer)",
                "  • Viewport Crisp Tile: Retina Native Crop -> Lossless PNG (dedicated crispQueue)",
                "",
                "多显示器坐标映射：CGDisplayBounds 全局坐标系 + 单窗口自动前置聚焦（AXRaise）",
                "原生 iPhone Duo 适配：零边距全屏 · 3/4 指 Mac 触控板手势 · 悬停迷你 MacBook"
            ]
        case (.window, 1002):
            windowTitle = "Terminal — swift test (JustRemoteCoreTests)"
            accent = CGColor(red: 0.34, green: 0.84, blue: 0.56, alpha: 1)
            lines = [
                "$ swift test --package-path macos",
                "Building for debugging... Linking JustRemoteCorePackageTests",
                "Test Suite 'JustRemoteCoreTests' started",
                "  ✓ testE2EEHandshakeAESGCMTamperAndReplayRejection (0.002s)",
                "  ✓ testHardwareVideoToolboxHEVCAndH264Benchmarks   (0.145s)",
                "  ✓ testFrameCodecRetinaViewportPNGCrispCrop        (0.014s)",
                "  ✓ testNetworkDiscoveryLANAndTailscaleParsing      (0.001s)",
                "  ✓ testLiveLoopbackE2EEAndHEVCStreamingRoundTrip   (0.185s)",
                "",
                "Executed all tests, with 0 failures (0 unexpected)"
            ]
        default:
            windowTitle = "Codex — JustRemote (轻远控) · Retina 清晰度测试"
            accent = CGColor(red: 0.45, green: 0.78, blue: 0.96, alpha: 1)
            lines = [
                "● Codex Session · macOS 27.2.1 (arm64) · Swift 6.4.4 · AES-256-GCM",
                "  目标：零模糊 Retina 清晰度 + 硬件 HEVC 60fps + 原生 iPhone Duo 三四指触控手势",
                "",
                "func encodeViewportCrisp(frame: CapturedFrame, viewport: ViewportRect) -> Data? {",
                "    let tile = FrameCodec.computeTilePixelRect(viewport: viewport, ...)",
                "    guard let cropped = frame.image?.cropping(to: cropRect) else { return nil }",
                "    return encodePNG(cropped) // 无损 PNG 局部锐化，小字 11pt 清晰如本地",
                "}",
                "",
                "最近注入指令（剪贴板无损保护）："
            ]
        }

        drawCoreText(windowTitle, in: ctx, at: CGPoint(x: winRect.minX + 150, y: winRect.minY + 20), size: 24, weight: .semibold, color: CGColor(gray: 0.92, alpha: 1))

        var y = winRect.minY + titleH + 42
        for line in lines {
            let color: CGColor
            if line.hasPrefix("●") || line.hasPrefix("func ") || line.hasPrefix("//") || line.hasPrefix("$") {
                color = accent
            } else if line.contains("✓") {
                color = CGColor(red: 0.35, green: 0.85, blue: 0.55, alpha: 1)
            } else {
                color = CGColor(gray: 0.86, alpha: 1)
            }
            drawCoreText(line, in: ctx, at: CGPoint(x: winRect.minX + 44, y: y), size: 25, weight: .regular, mono: true, color: color)
            y += 44
        }

        if target.id == 1 || target.id == 1001 {
            for prompt in prompts.suffix(3) {
                let chipRect = CGRect(x: winRect.minX + 44, y: y, width: winRect.width - 88, height: 50)
                ctx.setFillColor(CGColor(red: 0.16, green: 0.19, blue: 0.24, alpha: 1))
                ctx.addPath(CGPath(roundedRect: chipRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
                ctx.fillPath()
                drawCoreText("› \(prompt)", in: ctx, at: CGPoint(x: chipRect.minX + 18, y: chipRect.minY + 11), size: 23, weight: .medium, color: CGColor(gray: 0.95, alpha: 1))
                y += 62
            }
        }

        let stripY = winRect.maxY - 64
        ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1))
        ctx.fill(CGRect(x: winRect.minX + 2, y: stripY, width: winRect.width - 4, height: 62))
        drawCoreText(
            "RETINA 1:1 CHECK  ·  0123456789  ·  恰如所需，不添纷扰  ·  tick=\(tick)  ·  cursor=(\(String(format: "%.2f", cursorNorm.x)), \(String(format: "%.2f", cursorNorm.y)))",
            in: ctx,
            at: CGPoint(x: winRect.minX + 36, y: stripY + 18),
            size: 20,
            weight: .regular,
            mono: true,
            color: CGColor(gray: 0.66, alpha: 1)
        )

        if drawCursor {
            let cx = cursorNorm.x * w
            let cy = cursorNorm.y * h
            let pointer = CGMutablePath()
            pointer.move(to: CGPoint(x: cx, y: cy))
            pointer.addLine(to: CGPoint(x: cx, y: cy + 36))
            pointer.addLine(to: CGPoint(x: cx + 10, y: cy + 27))
            pointer.addLine(to: CGPoint(x: cx + 18, y: cy + 41))
            pointer.addLine(to: CGPoint(x: cx + 24, y: cy + 38))
            pointer.addLine(to: CGPoint(x: cx + 16, y: cy + 24))
            pointer.addLine(to: CGPoint(x: cx + 28, y: cy + 24))
            pointer.closeSubpath()

            ctx.setFillColor(CGColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1))
            ctx.addPath(pointer)
            ctx.fillPath()
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
            ctx.setLineWidth(3)
            ctx.addPath(pointer)
            ctx.strokePath()
        }

        guard let image = ctx.makeImage() else { return nil }
        return (pixelBuffer, image)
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
