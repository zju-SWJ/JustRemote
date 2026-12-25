import AppKit
import CoreGraphics
@preconcurrency import CoreMedia
import CoreText
import CoreVideo
import Foundation
import os

/// Deterministic high-DPI mock capture provider rendering into an IOSurface-backed `CVPixelBuffer`
/// on a single serial queue so `--headless --mock` and tests exercise real VideoToolbox HEVC/H.264.
public final class MockCaptureProvider: CaptureSource, @unchecked Sendable {
    public let isMock: Bool = true
    public static let mockVirtualDisplayID: UInt32 = 99

    public static var mockDisplays: [DisplayInfo] {
        [
            DisplayInfo(id: 1, name: isEnglishMock ? "Built-in Display" : "内建显示器", width: 2400, height: 1500, logicalWidth: 1200, logicalHeight: 750, scale: 2.0, isMain: true, originX: 0, originY: 0),
            DisplayInfo(id: 2, name: "Studio Display", width: 2560, height: 1440, logicalWidth: 1280, logicalHeight: 720, scale: 2.0, isMain: false, originX: 1200, originY: 0)
        ]
    }

    public static var mockWindows: [WindowInfo] {
        let en = isEnglishMock
        return [
            WindowInfo(id: 1001, title: "Codex — JustRemote", appName: "Codex", bundleId: "com.openai.codex", displayId: 1, width: 960, height: 620, originX: 120, originY: 70),
            WindowInfo(id: 1002, title: en ? "Notes — Weekend Trip" : "备忘录 — 周末出行计划", appName: en ? "Notes" : "备忘录", bundleId: "com.apple.Notes", displayId: 1, width: 860, height: 540, originX: 180, originY: 110),
            WindowInfo(id: 1003, title: en ? "Safari — JustRemote" : "Safari — 轻远控", appName: "Safari", bundleId: "com.apple.Safari", displayId: 2, width: 1020, height: 640, originX: 1320, originY: 40)
        ]
    }

    private struct State {
        var onFrame: (@Sendable (CapturedFrame) -> Void)?
        var onAudio: (@Sendable (CMSampleBuffer) -> Void)?
        var onStreamInterrupted: (@Sendable (ActiveTarget, Error?) -> Void)?
        var activeTarget = ActiveTarget(type: .display, id: 1)
        var mockVirtualDisplay: DisplayInfo?
        var showsCursor = true
        var showsCursorUpdateCount = 0
        var audioEnabled = false
        var excludedWindowIDs: Set<CGWindowID> = []
        var isRunning = false
        var latestFrame: CapturedFrame?
        var tick: UInt64 = 0
        var cursorNorm = CGPoint(x: 0.62, y: 0.56)
        var lastRenderedCursorNorm = CGPoint(x: 0.62, y: 0.56)
        var lastRenderedTarget: ActiveTarget?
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

    public func latestFrame() -> CapturedFrame? { lock.withLock { $0.latestFrame } }
    public var currentShowsCursor: Bool { lock.withLock { $0.showsCursor } }
    public var showsCursorUpdateCount: Int { lock.withLock { $0.showsCursorUpdateCount } }

    public func syncLiveBounds(for target: ActiveTarget) -> CGRect? {
        Self.logicalBounds(for: target, virtualDisplay: lock.withLock { $0.mockVirtualDisplay })
    }

    @discardableResult
    public func setMockVirtualDisplay(enabled: Bool, logicalWidth: Int, logicalHeight: Int) -> DisplayInfo? {
        if enabled {
            let clamped = VirtualDisplayManager.clampLogicalSize(width: logicalWidth, height: logicalHeight)
            let vd = DisplayInfo(
                id: Self.mockVirtualDisplayID, name: VirtualDisplayManager.displayName,
                width: clamped.width * 2, height: clamped.height * 2,
                logicalWidth: clamped.width, logicalHeight: clamped.height,
                scale: 2.0, isMain: false, originX: 2480, originY: 0
            )
            lock.withLock { $0.mockVirtualDisplay = vd; $0.lastRenderedTarget = nil }
            return vd
        }
        lock.withLock { state in
            state.mockVirtualDisplay = nil
            if state.activeTarget == ActiveTarget(type: .display, id: Self.mockVirtualDisplayID) {
                state.activeTarget = ActiveTarget(type: .display, id: 1)
            }
            state.lastRenderedTarget = nil
        }
        return nil
    }

    public func setShowsCursor(_ shows: Bool) async {
        let shouldRedraw = lock.withLock { s -> Bool in
            guard s.showsCursor != shows else { return false }
            s.showsCursor = shows; s.showsCursorUpdateCount += 1; s.lastRenderedTarget = nil
            return s.isRunning
        }
        if shouldRedraw { renderQueue.async { [weak self] in self?.emitSingleFrameOnRenderQueue(forceFullDirty: true) } }
    }

    public func setAudioEnabled(_ enabled: Bool) async { lock.withLock { $0.audioEnabled = enabled } }
    public func setExcludedWindowIDs(_ ids: Set<CGWindowID>) async { lock.withLock { $0.excludedWindowIDs = ids } }
    public func focusWindowIfNeeded(for target: ActiveTarget) async {}

    public func mockCursorShape(at nx: Double, ny: Double) -> CursorShape {
        if (0.24...0.78).contains(ny) && (0.12...0.88).contains(nx) { return .ibeam }
        if (0.08..<0.24).contains(ny) && (0.10...0.90).contains(nx) { return .pointer }
        return .arrow
    }

    public func simulateStreamInterruption() {
        let (target, timer, callback) = lock.withLock { s -> (ActiveTarget, DispatchSourceTimer?, (@Sendable (ActiveTarget, Error?) -> Void)?) in
            let t = s.timer; s.timer = nil
            return (s.activeTarget, t, s.onStreamInterrupted)
        }
        timer?.cancel()
        callback?(target, nil)
    }

    public func updateMockCursor(nx: Double, ny: Double) {
        let running = lock.withLock { s -> Bool in
            s.cursorNorm = CGPoint(x: min(max(nx, 0), 1), y: min(max(ny, 0), 1))
            return s.isRunning
        }
        if running { renderQueue.async { [weak self] in self?.emitSingleFrameOnRenderQueue(forceFullDirty: false) } }
    }

    public func recordMockPrompt(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let running = lock.withLock { s -> Bool in
            s.recentPrompts.append(trimmed)
            if s.recentPrompts.count > 3 { s.recentPrompts.removeFirst(s.recentPrompts.count - 3) }
            return s.isRunning
        }
        if running { renderQueue.async { [weak self] in self?.emitSingleFrameOnRenderQueue(forceFullDirty: true) } }
    }

    public func refreshTargets() async throws -> TargetCatalog {
        let (target, vd) = lock.withLock { ($0.activeTarget, $0.mockVirtualDisplay) }
        return makeCatalog(target: target, virtualDisplay: vd)
    }

    public func start(target: ActiveTarget?) async throws -> TargetCatalog {
        let vd = lock.withLock { $0.mockVirtualDisplay }
        let displays = Self.displays(with: vd)
        let resolved = (target.flatMap { Self.targetExists($0, displays: displays) ? $0 : nil }) ?? ActiveTarget(type: .display, id: 1)
        lock.withLock { $0.activeTarget = resolved; $0.lastRenderedTarget = nil; $0.isRunning = true }
        await runOnRenderQueue {
            self.emitSingleFrameOnRenderQueue(forceFullDirty: true)
            self.startTimerOnRenderQueue()
        }
        return makeCatalog(target: resolved, virtualDisplay: vd)
    }

    public func selectTarget(_ target: ActiveTarget) async throws -> TargetCatalog {
        let vd = lock.withLock { $0.mockVirtualDisplay }
        guard Self.targetExists(target, displays: Self.displays(with: vd)) else { throw CaptureError.targetNotFound(target) }
        lock.withLock { $0.activeTarget = target; $0.latestFrame = nil; $0.lastRenderedTarget = nil }
        await runOnRenderQueue { self.emitSingleFrameOnRenderQueue(forceFullDirty: true) }
        return makeCatalog(target: target, virtualDisplay: vd)
    }

    public func stop() async {
        lock.withLock { $0.isRunning = false; $0.latestFrame = nil; $0.lastRenderedTarget = nil }
        await runOnRenderQueue { self.stopTimerOnRenderQueue() }
    }

    private func runOnRenderQueue(_ body: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            renderQueue.async { body(); cont.resume() }
        }
    }

    private func makeCatalog(target: ActiveTarget, virtualDisplay: DisplayInfo?) -> TargetCatalog {
        TargetCatalog(
            displays: Self.displays(with: virtualDisplay),
            windows: Self.mockWindows,
            activeTarget: target,
            activeLogicalBounds: Self.logicalBounds(for: target, virtualDisplay: virtualDisplay)
        )
    }

    private func startTimerOnRenderQueue() {
        stopTimerOnRenderQueue()
        guard lock.withLock({ $0.isRunning }) else { return }
        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(deadline: .now() + 0.65, repeating: 0.65)
        timer.setEventHandler { [weak self] in self?.emitSingleFrameOnRenderQueue(forceFullDirty: false) }
        lock.withLock { $0.timer = timer }
        timer.resume()
    }

    private func stopTimerOnRenderQueue() {
        lock.withLock { s -> DispatchSourceTimer? in defer { s.timer = nil }; return s.timer }?.cancel()
    }

    private func emitSingleFrameOnRenderQueue(forceFullDirty: Bool = false) {
        let snap = lock.withLock { s -> (Bool, ActiveTarget, UInt64, CGPoint, CGPoint, ActiveTarget?, Bool, [String], DisplayInfo?) in
            guard s.isRunning else { return (false, s.activeTarget, s.tick, s.cursorNorm, s.lastRenderedCursorNorm, s.lastRenderedTarget, s.showsCursor, [], s.mockVirtualDisplay) }
            s.tick += 1
            let prevC = s.lastRenderedCursorNorm, prevT = s.lastRenderedTarget
            s.lastRenderedCursorNorm = s.cursorNorm; s.lastRenderedTarget = s.activeTarget
            return (true, s.activeTarget, s.tick, s.cursorNorm, prevC, prevT, s.showsCursor, s.recentPrompts, s.mockVirtualDisplay)
        }
        guard snap.0 else { return }
        let (target, tick, cursor, prevCursor, prevTarget, showsCursor, prompts, vd) = (snap.1, snap.2, snap.3, snap.4, snap.5, snap.6, snap.7, snap.8)
        let (nativeW, nativeH) = Self.nativeResolution(for: target, virtualDisplay: vd)
        guard let (pb, image, caretDirtyRect) = Self.renderSyntheticScene(target: target, width: nativeW, height: nativeH, tick: tick, cursorNorm: cursor, drawCursor: showsCursor, prompts: prompts) else { return }

        var dirtyRects: [CGRect] = []
        if !forceFullDirty && prevTarget == target {
            if showsCursor && cursor != prevCursor {
                dirtyRects = [
                    CGRect(x: prevCursor.x * CGFloat(nativeW) - 16, y: prevCursor.y * CGFloat(nativeH) - 16, width: 48, height: 48),
                    CGRect(x: cursor.x * CGFloat(nativeW) - 16, y: cursor.y * CGFloat(nativeH) - 16, width: 48, height: 48)
                ]
            } else {
                dirtyRects = [caretDirtyRect]
            }
        }

        let frame = CapturedFrame(
            image: image, pixelBuffer: pb, nativeWidth: nativeW, nativeHeight: nativeH,
            target: target, logicalBounds: Self.logicalBounds(for: target, virtualDisplay: vd), dirtyRects: dirtyRects
        )
        let cb = lock.withLock { s -> (@Sendable (CapturedFrame) -> Void)? in
            guard s.isRunning else { return nil }
            s.latestFrame = frame
            return s.onFrame
        }
        cb?(frame)
    }

    private static func displays(with vd: DisplayInfo?) -> [DisplayInfo] { vd.map { mockDisplays + [$0] } ?? mockDisplays }

    private static func targetExists(_ target: ActiveTarget, displays: [DisplayInfo]) -> Bool {
        target.type == .display ? displays.contains { $0.id == target.id } : mockWindows.contains { $0.id == target.id }
    }

    private static func logicalBounds(for target: ActiveTarget, virtualDisplay: DisplayInfo?) -> CGRect {
        if target.type == .display {
            return displays(with: virtualDisplay).first { $0.id == target.id }?.logicalBounds ?? CGRect(x: 0, y: 0, width: 1200, height: 750)
        }
        return mockWindows.first { $0.id == target.id }?.logicalBounds ?? CGRect(x: 120, y: 70, width: 960, height: 620)
    }

    private static func nativeResolution(for target: ActiveTarget, virtualDisplay: DisplayInfo?) -> (Int, Int) {
        if target.type == .display {
            return displays(with: virtualDisplay).first { $0.id == target.id }.map { ($0.width, $0.height) } ?? (2400, 1500)
        }
        return mockWindows.first { $0.id == target.id }.map { ($0.width * 2, $0.height * 2) } ?? (1920, 1240)
    }

    private static var isEnglishMock: Bool {
        (ProcessInfo.processInfo.environment["JR_MOCK_LANG"]?.lowercased() ?? "").hasPrefix("en")
    }

    private static func renderSyntheticScene(
        target: ActiveTarget, width: Int, height: Int, tick: UInt64,
        cursorNorm: CGPoint, drawCursor: Bool, prompts: [String]
    ) -> (CVPixelBuffer, CGImage, CGRect)? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pbOut: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pbOut) == kCVReturnSuccess,
              let pb = pbOut else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: cs, bitmapInfo: info) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let w = CGFloat(width), h = CGFloat(height)
        ctx.setFillColor(CGColor(gray: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let title = target.type == .window
            ? (mockWindows.first { $0.id == target.id }?.title ?? "Window #\(target.id)")
            : "JustRemote Mock #\(target.id)"
        let status = "\(width)x\(height) \(target.type.rawValue)#\(target.id) tick=\(tick)"
        let prompt = prompts.last ?? "Ready"
        let ink = CGColor(gray: 0.12, alpha: 1)
        drawText(title, in: ctx, at: CGPoint(x: 48, y: 48), size: 28, color: ink)
        drawText(status, in: ctx, at: CGPoint(x: 48, y: 96), size: 20, color: CGColor(gray: 0.45, alpha: 1))
        drawText(prompt, in: ctx, at: CGPoint(x: 48, y: 144), size: 24, color: ink)

        let caretRect = CGRect(x: 48, y: 184, width: 12, height: 28)
        if tick % 2 == 1 {
            ctx.setFillColor(CGColor(red: 0, green: 0.48, blue: 1, alpha: 1))
            ctx.fill(caretRect)
        }
        if drawCursor {
            let cx = cursorNorm.x * w, cy = cursorNorm.y * h
            ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: cx - 8, y: cy - 8, width: 16, height: 16))
        }
        guard let img = ctx.makeImage() else { return nil }
        return (pb, img, caretRect.insetBy(dx: -4, dy: -4))
    }

    private static func drawText(_ text: String, in ctx: CGContext, at pt: CGPoint, size: CGFloat, color: CGColor) {
        guard !text.isEmpty else { return }
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        let attr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attr)
        var ascent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, nil, nil)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: pt.x, y: pt.y + ascent)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
