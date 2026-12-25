@preconcurrency import AVFoundation
import AVKit
@preconcurrency import CoreMedia
import GameController
import os
import QuartzCore
import SwiftUI
import UIKit

// MARK: - Shared Canvas Viewport Geometry

struct CanvasGeometry: Equatable, Sendable {
    let boundsSize, baseSize: CGSize
    let zoomScale: CGFloat
    let panOffset: CGPoint
    let keyboardOcclusionHeight: CGFloat

    var scaledSize: CGSize { CGSize(width: baseSize.width * zoomScale, height: baseSize.height * zoomScale) }
    var origin: CGPoint {
        CGPoint(x: (boundsSize.width - scaledSize.width) * 0.5 + panOffset.x,
                y: (boundsSize.height - scaledSize.height) * 0.5 + panOffset.y)
    }
    var visibleHeight: CGFloat { max(boundsSize.height - keyboardOcclusionHeight, 120) }
    var naturalBottom: CGFloat { (boundsSize.height + scaledSize.height) * 0.5 }
    var hasPanOverflow: Bool {
        scaledSize.width > boundsSize.width + 1.0 || scaledSize.height > visibleHeight + 1.0 || naturalBottom > visibleHeight + 1.0
    }

    static func aspectFitRect(videoDimensions: CGSize, in boundsSize: CGSize, screenScale: CGFloat) -> CGRect {
        guard boundsSize.width > 0, boundsSize.height > 0, videoDimensions.width > 0, videoDimensions.height > 0 else {
            return CGRect(origin: .zero, size: boundsSize)
        }
        let va = videoDimensions.width / videoDimensions.height, ba = boundsSize.width / boundsSize.height
        let fitW = va > ba ? boundsSize.width : boundsSize.height * va
        let fitH = va > ba ? boundsSize.width / va : boundsSize.height
        let sw = RemoteCanvasZoomController.snapToPixelGrid(fitW, screenScale: screenScale)
        let sh = RemoteCanvasZoomController.snapToPixelGrid(fitH, screenScale: screenScale)
        return CGRect(x: RemoteCanvasZoomController.snapToPixelGrid((boundsSize.width - sw) * 0.5, screenScale: screenScale),
                      y: RemoteCanvasZoomController.snapToPixelGrid((boundsSize.height - sh) * 0.5, screenScale: screenScale),
                      width: sw, height: sh)
    }

    func normalizedPoint(for viewPoint: CGPoint) -> (Double, Double)? {
        guard scaledSize.width > 0, scaledSize.height > 0 else { return nil }
        return (JustRemoteProtocol.clamp01(Double((viewPoint.x - origin.x) / scaledSize.width)),
                JustRemoteProtocol.clamp01(Double((viewPoint.y - origin.y) / scaledSize.height)))
    }

    func viewPoint(forNormalized n: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + n.x * scaledSize.width, y: origin.y + n.y * scaledSize.height)
    }

    func clampedPan(_ proposed: CGPoint) -> CGPoint {
        let maxX = max(0, (scaledSize.width - boundsSize.width) * 0.5)
        let maxYPos = max(0, (scaledSize.height - boundsSize.height) * 0.5)
        let minYNeg = -max(maxYPos, max(0, naturalBottom - visibleHeight))
        return CGPoint(x: min(max(proposed.x, -maxX), maxX), y: min(max(proposed.y, minYNeg), maxYPos))
    }

    func visibleViewportRect(screenScale: CGFloat) -> ViewportRect {
        guard zoomScale > 1.08, boundsSize.width > 0, boundsSize.height > 0, scaledSize.width > 0, scaledSize.height > 0 else {
            return RemoteCanvasZoomController.unzoomedViewportRect(
                canvasWidth: boundsSize.width, canvasHeight: boundsSize.height, screenScale: screenScale, zoomScale: zoomScale
            )
        }
        let left = max(0.0, Double(-origin.x / scaledSize.width))
        let top = max(0.0, Double(-origin.y / scaledSize.height))
        let right = min(1.0, Double((boundsSize.width - origin.x) / scaledSize.width))
        let bottom = min(1.0, Double((boundsSize.height - origin.y) / scaledSize.height))
        return ViewportRect(x: left, y: top, w: max(0.05, right - left), h: max(0.05, bottom - top),
                            cssW: Double(boundsSize.width), cssH: Double(boundsSize.height),
                            dpr: Double(max(screenScale, 1.0)), zoom: Double(zoomScale)).clamped()
    }
}

// MARK: - Zoom & Viewport Controller

@MainActor
final class RemoteCanvasZoomController: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    @Published var isZoomed = false
    @Published var viewportSize: CGSize = .zero
    var screenScale: CGFloat = 3.0
    fileprivate var onResetZoom: (() -> Void)?

    func resetZoom() { onResetZoom?() }

    func recommendedVirtualDisplayLogicalSize(scaleFactor: Double = 1.0) -> (width: Int, height: Int) {
        Self.recommendedVirtualDisplayLogicalSize(for: viewportSize, screenScale: screenScale, scaleFactor: scaleFactor)
    }

    nonisolated static func recommendedVirtualDisplayLogicalSize(
        for size: CGSize, screenScale: CGFloat = 3.0, scaleFactor: Double = 1.0
    ) -> (width: Int, height: Int) {
        guard size.width > 50, size.height > 50 else { return (1180, 830) }
        let clampedScale = min(max(scaleFactor, UserPreferences.minDisplayScaleFactor), UserPreferences.maxDisplayScaleFactor)
        let t = min(max((min(size.width, size.height) - 390.0) / 370.0, 0.0), 1.0)
        let interp = (1180.0 + t * 260.0).rounded()
        let oledAnchored = ceil((max(size.width, size.height) * max(screenScale, 1.0)) / 2.0)
        let targetLong = min(1480.0, max(1180.0, max(interp, oledAnchored))) / CGFloat(clampedScale)
        let aspect = size.width / size.height
        let rawW = aspect >= 1.0 ? targetLong : targetLong * aspect
        let rawH = aspect >= 1.0 ? targetLong / aspect : targetLong
        return RemoteClient.clampVirtualDisplayLogicalSize(width: Int(rawW.rounded()), height: Int(rawH.rounded()))
    }

    nonisolated static func preferredMinificationFilter(
        imagePixelWidth: Int, layerPointWidth: CGFloat, screenScale: CGFloat
    ) -> CALayerContentsFilter {
        guard imagePixelWidth > 0, layerPointWidth > 0, screenScale > 0 else { return .linear }
        return ((layerPointWidth * screenScale) / CGFloat(imagePixelWidth)) >= 0.55 ? .linear : .trilinear
    }

    nonisolated static func snapToPixelGrid(_ value: CGFloat, screenScale: CGFloat) -> CGFloat {
        let s = max(screenScale, 1.0)
        return (value * s).rounded() / s
    }

    nonisolated static func unzoomedViewportRect(
        canvasWidth: CGFloat, canvasHeight: CGFloat, screenScale: CGFloat, zoomScale: CGFloat = 1.0
    ) -> ViewportRect {
        guard canvasWidth > 0, canvasHeight > 0 else { return .full }
        return ViewportRect(x: 0, y: 0, w: 1, h: 1, cssW: Double(canvasWidth), cssH: Double(canvasHeight),
                            dpr: Double(max(screenScale, 1.0)), zoom: Double(max(zoomScale, 1.0)))
    }

    nonisolated static func visibleViewportRect(
        canvasSize: CGSize, baseSize: CGSize, zoomScale: CGFloat, panOffset: CGPoint, screenScale: CGFloat
    ) -> ViewportRect {
        CanvasGeometry(boundsSize: canvasSize, baseSize: baseSize, zoomScale: zoomScale,
                       panOffset: panOffset, keyboardOcclusionHeight: 0).visibleViewportRect(screenScale: screenScale)
    }
}

// MARK: - SwiftUI Bridge

struct RemoteCanvasContainer: UIViewControllerRepresentable {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @ObservedObject var zoomController: RemoteCanvasZoomController
    var isHoverMode: Bool
    var keyboardOcclusionHeight: CGFloat = 0
    var allowHardwareKeyboardFocus = true
    var onCanvasInteraction: (() -> Void)?
    var onToggleKeyboard: (() -> Void)?

    func makeUIViewController(context: Context) -> RemoteCanvasViewController {
        let vc = RemoteCanvasViewController(client: client, zoomController: zoomController)
        applyProps(to: vc)
        return vc
    }

    func updateUIViewController(_ vc: RemoteCanvasViewController, context: Context) {
        applyProps(to: vc)
        if client.connectionState.isConnected && (!client.isAdaptingDisplay || client.videoMatchesExpectedAspect) {
            vc.updateVideoDimensions(client.videoDimensions)
        }
        vc.syncImageLayers()
        vc.syncPictureInPictureState(isConnected: client.connectionState.isConnected)
        vc.syncPreferredZoomForActiveHost()
    }

    private func applyProps(to vc: RemoteCanvasViewController) {
        vc.isHoverMode = isHoverMode
        vc.allowHardwareKeyboardFocus = allowHardwareKeyboardFocus
        vc.onCanvasInteraction = onCanvasInteraction
        vc.onToggleKeyboard = onToggleKeyboard
        vc.syncPreferences(hostStore.preferences)
        vc.syncKeyboardOcclusionHeight(keyboardOcclusionHeight)
    }

    static func dismantleUIViewController(_ vc: RemoteCanvasViewController, coordinator: ()) {
        vc.stopPictureInPictureIfActive()
    }
}

// MARK: - Full-Screen Canvas ViewController

@MainActor
final class RemoteCanvasViewController: UIViewController {
    private let client: RemoteClient
    private let zoomController: RemoteCanvasZoomController
    private let surfaceView: RemoteCanvasSurfaceView
    private var pipController: AVPictureInPictureController?
    private var pipPossibleObservation: NSKeyValueObservation?
    private var lastConnectedForPiP = false
    private var attachedMice: [GCMouse] = []
    private var pressedMouseButtons: Set<RemoteMouseButton> = []
    private var pressedHardwareKeys: [String: HardwareKeyMapper.MappedKey] = [:]
    private var isMouseObserving = false, isLifecycleObserving = false
    private var pendingFocusRetryTask: Task<Void, Never>?

    var allowHardwareKeyboardFocus = true {
        didSet {
            if allowHardwareKeyboardFocus {
                if !oldValue || !isFirstResponder { restoreHardwareKeyboardFocusIfNeeded() }
            } else if oldValue {
                pendingFocusRetryTask?.cancel(); pendingFocusRetryTask = nil
                releaseStuckHardwareKeys()
                if isFirstResponder { resignFirstResponder() }
            }
        }
    }

    private var hasConnectedHardwareMouse: Bool { GCMouse.current != nil || !GCMouse.mice().isEmpty }

    var isHoverMode = false {
        didSet {
            guard oldValue != isHoverMode else { return }
            surfaceView.isHoverMode = isHoverMode
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        }
    }

    var onCanvasInteraction: (() -> Void)? { didSet { surfaceView.onCanvasInteraction = onCanvasInteraction } }
    var onToggleKeyboard: (() -> Void)? { didSet { surfaceView.onToggleKeyboard = onToggleKeyboard } }

    init(client: RemoteClient, zoomController: RemoteCanvasZoomController) {
        self.client = client; self.zoomController = zoomController
        self.surfaceView = RemoteCanvasSurfaceView(client: client, zoomController: zoomController)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    override var canBecomeFirstResponder: Bool { true }
    override var prefersPointerLocked: Bool { hasConnectedHardwareMouse && client.connectionState.isConnected }

    deinit { NotificationCenter.default.removeObserver(self) }
    override func loadView() { view = surfaceView }

    override func viewDidLoad() {
        super.viewDidLoad()
        attachPiPAudioSessionCallback()
        if client.isAudioSessionReadyForPiP { configurePictureInPicture() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsStatusBarAppearanceUpdate(); setNeedsUpdateOfHomeIndicatorAutoHidden(); setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        PointerLockCoordinator.shared.deferAllSystemEdgeGestures = true
        attachPiPAudioSessionCallback(); startLifecycleObservers(); restoreHardwareKeyboardFocusIfNeeded()
        surfaceView.attachClientCallbacks()
        client.cancelCanvasInput = { [weak self] in self?.surfaceView.cancelInput(); self?.releaseStuckMouseButtons() }
        startHardwareMousePassthrough()
        syncPictureInPictureState(isConnected: client.connectionState.isConnected)
        if pipController?.isPictureInPictureActive == true { pipController?.stopPictureInPicture() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        tearDownActiveInteractionState()
    }

    private func tearDownActiveInteractionState() {
        pendingFocusRetryTask?.cancel(); pendingFocusRetryTask = nil
        stopLifecycleObservers()
        PointerLockCoordinator.shared.deferAllSystemEdgeGestures = false
        stopHardwareMousePassthrough(); releaseStuckHardwareKeys(); surfaceView.cancelInput()
        if isFirstResponder { resignFirstResponder() }
    }

    func syncPreferences(_ prefs: UserPreferences) { surfaceView.syncPreferences(prefs) }
    func syncKeyboardOcclusionHeight(_ height: CGFloat) { surfaceView.setKeyboardOcclusionHeight(height) }
    func updateVideoDimensions(_ dims: CGSize) { surfaceView.updateVideoDimensions(dims) }
    func syncImageLayers() { surfaceView.syncImageLayers() }
    func syncPreferredZoomForActiveHost() { surfaceView.restorePreferredZoomIfNeeded() }

    func syncPictureInPictureState(isConnected: Bool) {
        updatePointerLockState(isConnected: isConnected)
        if !isConnected { releaseStuckHardwareKeys(); releaseStuckMouseButtons() }
        let changed = lastConnectedForPiP != isConnected; lastConnectedForPiP = isConnected
        if isConnected {
            if client.isAudioSessionReadyForPiP { if pipController == nil { configurePictureInPicture() } }
            else { client.preparePiPAudioSession() }
        }
        guard let pip = pipController else { return }
        if pip.canStartPictureInPictureAutomaticallyFromInline != isConnected { pip.canStartPictureInPictureAutomaticallyFromInline = isConnected }
        if isConnected { if changed { pip.invalidatePlaybackState() } }
        else if pip.isPictureInPictureActive { pip.stopPictureInPicture() }
    }

    private func attachPiPAudioSessionCallback() {
        client.onPiPAudioSessionActivated = { [weak self] in
            guard let self else { return }
            if self.pipController == nil { self.configurePictureInPicture() }
            if let pip = self.pipController {
                let connected = self.client.connectionState.isConnected
                pip.canStartPictureInPictureAutomaticallyFromInline = connected
                if connected { pip.invalidatePlaybackState() }
            }
        }
    }

    func stopPictureInPictureIfActive() {
        tearDownActiveInteractionState()
        client.onPiPAudioSessionActivated = nil
        surfaceView.detachClientCallbacks()
        pipPossibleObservation?.invalidate(); pipPossibleObservation = nil
        pipController?.canStartPictureInPictureAutomaticallyFromInline = false
        if pipController?.isPictureInPictureActive == true { pipController?.stopPictureInPicture() }
    }

    // MARK: - Lifecycle & Hardware Keyboard Focus

    private func startLifecycleObservers() {
        guard !isLifecycleObserving else { return }
        isLifecycleObserving = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleAppDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleSoftwareKeyboardDidHide), name: UIResponder.keyboardDidHideNotification, object: nil)
    }

    private func stopLifecycleObservers() {
        guard isLifecycleObserving else { return }
        isLifecycleObserving = false
        let nc = NotificationCenter.default
        nc.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.removeObserver(self, name: UIResponder.keyboardDidHideNotification, object: nil)
    }

    @objc private func handleAppDidBecomeActive() {
        restoreHardwareKeyboardFocusIfNeeded(); updatePointerLockState()
        if pipController?.isPictureInPictureActive == true { pipController?.stopPictureInPicture() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if let self, self.pipController?.isPictureInPictureActive != true && self.client.isPiPActive { self.client.setPiPMode(false) }
        }
    }

    @objc private func handleSoftwareKeyboardDidHide() { restoreHardwareKeyboardFocusIfNeeded() }

    private func restoreHardwareKeyboardFocusIfNeeded() {
        guard allowHardwareKeyboardFocus, view.window != nil else { return }
        if let presented = view.window?.rootViewController?.presentedViewController {
            if presented.isBeingDismissed { scheduleFocusRetry() }
            return
        }
        if !isFirstResponder && !becomeFirstResponder() { scheduleFocusRetry() }
    }

    private func scheduleFocusRetry() {
        pendingFocusRetryTask?.cancel()
        pendingFocusRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.allowHardwareKeyboardFocus, self.view.window != nil,
                  self.view.window?.rootViewController?.presentedViewController == nil, !self.isFirstResponder else { return }
            _ = self.becomeFirstResponder()
        }
    }

    // MARK: - Hardware Bluetooth Mouse (`GCMouse` + `UIPointerLockState`)

    private static let mouseNotifications: [(Notification.Name, Selector)] = [
        (.GCMouseDidConnect, #selector(handleMouseDidConnect(_:))),
        (.GCMouseDidDisconnect, #selector(handleMouseDidDisconnect(_:))),
        (.GCMouseDidBecomeCurrent, #selector(handleMouseDidBecomeCurrent(_:))),
        (UIPointerLockState.didChangeNotification, #selector(handlePointerLockStateDidChange(_:)))
    ]

    private func startHardwareMousePassthrough() {
        if !isMouseObserving {
            isMouseObserving = true
            Self.mouseNotifications.forEach { NotificationCenter.default.addObserver(self, selector: $0.1, name: $0.0, object: nil) }
        }
        if let current = GCMouse.current { attachHardwareMouse(current) }
        GCMouse.mice().forEach(attachHardwareMouse)
        updatePointerLockState()
    }

    private func stopHardwareMousePassthrough() {
        if isMouseObserving {
            Self.mouseNotifications.forEach { NotificationCenter.default.removeObserver(self, name: $0.0, object: nil) }
            isMouseObserving = false
        }
        attachedMice.forEach(detachHandlers(from:))
        attachedMice.removeAll(); releaseStuckMouseButtons()
        PointerLockCoordinator.shared.prefersPointerLocked = false
        setNeedsUpdateOfPrefersPointerLocked()
        surfaceView.isPointerLockedActive = false
    }

    @objc private func handleMouseDidConnect(_ note: Notification) {
        if let m = note.object as? GCMouse { attachHardwareMouse(m) } else { GCMouse.mice().forEach(attachHardwareMouse) }
        updatePointerLockState()
    }

    @objc private func handleMouseDidBecomeCurrent(_ note: Notification) {
        if let m = (note.object as? GCMouse) ?? GCMouse.current { attachHardwareMouse(m) }
        updatePointerLockState()
    }

    @objc private func handleMouseDidDisconnect(_ note: Notification) {
        if let m = note.object as? GCMouse { detachHandlers(from: m); attachedMice.removeAll { $0 === m } }
        releaseStuckMouseButtons(); updatePointerLockState()
    }

    @objc private func handlePointerLockStateDidChange(_ note: Notification) { syncActualPointerLockState() }

    private func updatePointerLockState(isConnected: Bool? = nil) {
        PointerLockCoordinator.shared.prefersPointerLocked = hasConnectedHardwareMouse && (isConnected ?? client.connectionState.isConnected)
        setNeedsUpdateOfPrefersPointerLocked(); syncActualPointerLockState()
    }

    private func syncActualPointerLockState() {
        surfaceView.isPointerLockedActive = view.window?.windowScene?.pointerLockState?.isLocked == true
        surfaceView.hasConnectedHardwareMouse = hasConnectedHardwareMouse
    }

    private func attachHardwareMouse(_ mouse: GCMouse) {
        guard !attachedMice.contains(where: { $0 === mouse }), let input = mouse.mouseInput else { return }
        mouse.handlerQueue = .main
        attachedMice.append(mouse)
        client.diagnosticLog.recordMilestone("mouse", "connected locked=\(view.window?.windowScene?.pointerLockState?.isLocked == true)")
        input.mouseMovedHandler = { [weak self] _, dx, dy in MainActor.assumeIsolated { self?.handleHardwareMouseMove(deltaX: dx, deltaY: dy) } }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, p in MainActor.assumeIsolated { self?.handleHardwareMouseButton(.left, pressed: p) } }
        input.rightButton?.pressedChangedHandler = { [weak self] _, _, p in MainActor.assumeIsolated { self?.handleHardwareMouseButton(.right, pressed: p) } }
        input.middleButton?.pressedChangedHandler = { [weak self] _, _, p in MainActor.assumeIsolated { self?.handleHardwareMouseButton(.middle, pressed: p) } }
        input.scroll.valueChangedHandler = { [weak self] _, x, y in MainActor.assumeIsolated { self?.handleHardwareMouseScroll(xValue: x, yValue: y) } }
    }

    private func detachHandlers(from mouse: GCMouse) {
        guard let i = mouse.mouseInput else { return }
        i.mouseMovedHandler = nil; i.leftButton.pressedChangedHandler = nil
        i.rightButton?.pressedChangedHandler = nil; i.middleButton?.pressedChangedHandler = nil; i.scroll.valueChangedHandler = nil
    }

    private func releaseStuckMouseButtons() {
        guard !pressedMouseButtons.isEmpty else { return }
        let nx = client.cursorState.x, ny = client.cursorState.y
        pressedMouseButtons.forEach { client.sendMouseUp(nx: nx, ny: ny, button: $0) }
        pressedMouseButtons.removeAll(); surfaceView.isHardwareMouseButtonDown = false
    }

    nonisolated static func shouldYieldHardwareMouseMove(
        isPointerLocked: Bool, hasPressedHardwareButtons: Bool, hasActiveIndirectPointerTouch: Bool,
        isIndirectHoverRecent: Bool, isIndirectPointerTouchRecent: Bool
    ) -> Bool {
        guard !isPointerLocked else { return false }
        if hasActiveIndirectPointerTouch { return true }
        if hasPressedHardwareButtons { return false }
        return isIndirectHoverRecent || isIndirectPointerTouchRecent
    }

    nonisolated static func shouldYieldHardwareMouseButtonDown(
        button: RemoteMouseButton, isPointerLocked: Bool, isIndirectPointerTouchActiveOrRecent: Bool
    ) -> Bool { !isPointerLocked && button != .middle && isIndirectPointerTouchActiveOrRecent }

    nonisolated static func isAssistiveTouchPointerPress(
        hasConnectedHardwareMouse: Bool, isPointerLocked: Bool, touchType: UITouch.TouchType,
        buttonMaskRawValue: Int, activeTouchCount: Int, touchLocation: CGPoint,
        touchMajorRadius: CGFloat, lastHoverLocation: CGPoint?
    ) -> Bool {
        guard !isPointerLocked else { return false }
        if touchType == .indirectPointer || buttonMaskRawValue != 0 { return true }
        guard hasConnectedHardwareMouse, touchType == .direct, activeTouchCount == 1 else { return false }
        if touchMajorRadius <= 0.5 { return true }
        return lastHoverLocation.map { hypot(touchLocation.x - $0.x, touchLocation.y - $0.y) <= 20.0 } ?? false
    }

    private func handleHardwareMouseMove(deltaX: Float, deltaY: Float) {
        guard client.connectionState.isConnected, deltaX != 0 || deltaY != 0,
              !Self.shouldYieldHardwareMouseMove(
                isPointerLocked: surfaceView.isPointerLockedActive, hasPressedHardwareButtons: !pressedMouseButtons.isEmpty,
                hasActiveIndirectPointerTouch: surfaceView.hasActiveIndirectPointerTouch,
                isIndirectHoverRecent: surfaceView.isIndirectHoverRecentlyActive,
                isIndirectPointerTouchRecent: surfaceView.isIndirectPointerTouchRecentlyActive) else { return }
        surfaceView.lastHardwareMouseMoveTime = CACurrentMediaTime()
        let sens = client.hostStore.preferences.trackpadSensitivity, dims = surfaceView.currentVideoDimensions
        let nx = JustRemoteProtocol.clamp01(client.cursorState.x + (Double(deltaX) * sens) / max(Double(dims.width) * 0.5, 960.0))
        let ny = JustRemoteProtocol.clamp01(client.cursorState.y + (-Double(deltaY) * sens) / max(Double(dims.height) * 0.5, 600.0))
        client.sendMouseMove(nx: nx, ny: ny)
    }

    private func handleHardwareMouseButton(_ button: RemoteMouseButton, pressed: Bool) {
        guard client.connectionState.isConnected else { return }
        let nx = client.cursorState.x, ny = client.cursorState.y
        if pressed {
            guard !Self.shouldYieldHardwareMouseButtonDown(button: button, isPointerLocked: surfaceView.isPointerLockedActive,
                                                           isIndirectPointerTouchActiveOrRecent: surfaceView.isIndirectPointerTouchActiveOrRecent),
                  !client.isObserveOnly else { return }
            surfaceView.cancelInput(); client.cancelTrackpadInput?(); onCanvasInteraction?()
            pressedMouseButtons.insert(button); surfaceView.isHardwareMouseButtonDown = true
            client.sendMouseDown(nx: nx, ny: ny, button: button)
        } else if pressedMouseButtons.remove(button) != nil {
            surfaceView.isHardwareMouseButtonDown = !pressedMouseButtons.isEmpty
            client.sendMouseUp(nx: nx, ny: ny, button: button)
        }
    }

    private func handleHardwareMouseScroll(xValue: Float, yValue: Float) {
        guard client.connectionState.isConnected, abs(xValue) > 0.001 || abs(yValue) > 0.001,
              surfaceView.isPointerLockedActive || !surfaceView.isIndirectScrollRecentlyActive else { return }
        let scale = 28.0 * (client.hostStore.preferences.naturalScroll ? 1.0 : -1.0)
        client.sendScroll(nx: client.cursorState.x, ny: client.cursorState.y, dx: Double(xValue) * scale, dy: Double(yValue) * scale)
    }

    private func configurePictureInPicture() {
        guard pipController == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let ctrl = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: surfaceView.displayLayerForPiP, playbackDelegate: self))
        ctrl.delegate = self; ctrl.requiresLinearPlayback = true
        ctrl.canStartPictureInPictureAutomaticallyFromInline = client.connectionState.isConnected
        ctrl.invalidatePlaybackState()
        pipController = ctrl
        pipPossibleObservation?.invalidate()
        pipPossibleObservation = ctrl.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] pip, _ in
            let possible = pip.isPictureInPicturePossible
            Task { @MainActor [weak self] in
                guard let self, possible, let active = self.pipController else { return }
                let connected = self.client.connectionState.isConnected
                active.canStartPictureInPictureAutomaticallyFromInline = connected
                if connected { active.invalidatePlaybackState() }
            }
        }
        surfaceView.onVideoFrameReadyForPiP = { [weak self] in self?.pipController?.invalidatePlaybackState() }
    }

    // MARK: - Hardware Bluetooth Keyboard

    private func releaseStuckHardwareKeys() {
        guard !pressedHardwareKeys.isEmpty else { return }
        let keys = Array(pressedHardwareKeys.values); pressedHardwareKeys.removeAll()
        keys.forEach { client.sendKeyUp(key: $0.key, code: $0.code, modifiers: $0.modifiers) }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard allowHardwareKeyboardFocus else { super.pressesBegan(presses, with: event); return }
        var handled = false
        for p in presses {
            guard let key = p.key, let mapped = HardwareKeyMapper.map(key) else { continue }
            if !client.isObserveOnly {
                pressedHardwareKeys[mapped.code] = mapped
                client.sendKeyDown(key: mapped.key, code: mapped.code, modifiers: mapped.modifiers)
            }
            handled = true
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for p in presses {
            guard let key = p.key, let mapped = HardwareKeyMapper.map(key) else { continue }
            if allowHardwareKeyboardFocus || pressedHardwareKeys.removeValue(forKey: mapped.code) != nil {
                client.sendKeyUp(key: mapped.key, code: mapped.code, modifiers: mapped.modifiers)
                handled = true
            }
        }
        if !handled { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { pressesEnded(presses, with: event) }
}

// MARK: - Picture-in-Picture Delegates

extension RemoteCanvasViewController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor [weak self] in self?.client.setPiPMode(true) }
    }
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if UIApplication.shared.applicationState == .active { self.pipController?.stopPictureInPicture() }
            else { self.client.setPiPMode(true) }
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.client.setPiPMode(false)
            let r = self.surfaceView.displayLayerForPiP.sampleBufferRenderer
            if r.requiresFlushToResumeDecoding || r.status == .failed {
                self.surfaceView.flushVideoRenderer(); self.client.sendAction(.requestKeyframe)
            }
        }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor [weak self] in self?.client.setPiPMode(false) }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { done(true) }
}

extension RemoteCanvasViewController: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange { CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval interval: CMTime, completion done: @escaping () -> Void) { done() }
}

// MARK: - Direct Zero-Main-Thread Video Enqueue Bridge

private final class DirectVideoEnqueueBridge: @unchecked Sendable {
    let renderer: AVSampleBufferVideoRenderer
    private let stateLock = OSAllocatedUnfairLock(initialState: (hasValidFrame: false, lastEncoding: BinaryFrameEncoding.h264AnnexB))

    init(renderer: AVSampleBufferVideoRenderer) { self.renderer = renderer }
    var hasValidFrame: Bool { stateLock.withLock { $0.hasValidFrame } }
    var lastEncoding: BinaryFrameEncoding { stateLock.withLock { $0.lastEncoding } }
    func markInvalid() { stateLock.withLock { $0.hasValidFrame = false } }

    func enqueueDirect(_ sampleBuffer: CMSampleBuffer, header: BinaryFrameHeader,
                       onFirstValidKeyframe: @escaping @Sendable () -> Void,
                       onDecodeFailure: @escaping @Sendable (BinaryFrameEncoding) -> Void) -> Bool {
        stateLock.withLock { $0.lastEncoding = header.encoding }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { markInvalid(); onDecodeFailure(header.encoding); return false }
        renderer.enqueue(sampleBuffer)
        if renderer.status == .failed || renderer.error != nil { markInvalid(); onDecodeFailure(header.encoding); return false }
        if header.isKeyframe {
            if stateLock.withLock({ let w = $0.hasValidFrame; $0.hasValidFrame = true; return !w }) { onFirstValidKeyframe() }
            return true
        }
        return stateLock.withLock { $0.hasValidFrame }
    }
}

// MARK: - Shared UIKit Touch Surface Controller

@MainActor
final class MacTouchSurfaceController: NSObject {
    private let client: RemoteClient
    private weak var hostView: UIView?
    private let allowsDirectTouch: Bool
    private let engine = MacGestureEngine()
    private let holdRecognizer = UILongPressGestureRecognizer()
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private var lastDisplayLinkTimestamp: CFTimeInterval = 0

    var onPinch: ((Double, CGPoint) -> Void)?
    var onPan: ((Double, Double) -> Void)?
    var onToggleKeyboard: (() -> Void)?
    var onActiveTouchCentroid: ((CGPoint?) -> Void)?
    var directLocationMapper: ((CGPoint) -> CGPoint?)? { didSet { engine.directLocationMapper = directLocationMapper } }
    private(set) var isDispatchingDirectTouch = false

    init(client: RemoteClient, view: UIView, allowsDirectTouch: Bool = false) {
        self.client = client; self.hostView = view; self.allowsDirectTouch = allowsDirectTouch
        super.init()
        holdRecognizer.addTarget(self, action: #selector(handleHoldDrag(_:)))
        holdRecognizer.minimumPressDuration = 0.36
        holdRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        holdRecognizer.cancelsTouchesInView = false; holdRecognizer.delaysTouchesEnded = false
        view.addGestureRecognizer(holdRecognizer)
        NotificationCenter.default.addObserver(self, selector: #selector(handleWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        syncPreferences(client.hostStore.preferences)
    }

    deinit { NotificationCenter.default.removeObserver(self); displayLink?.invalidate() }

    func updateSurfaceSize(_ size: CGSize) { engine.surfaceSize = size }
    func updateCanvasZoomed(_ zoomed: Bool) { engine.isCanvasZoomed = zoomed }

    func syncPreferences(_ prefs: UserPreferences) {
        engine.applyPreferences(prefs)
        let mode: TouchInputMode = allowsDirectTouch ? prefs.touchInputMode : .trackpad
        engine.touchInputMode = mode
        holdRecognizer.minimumPressDuration = (mode == .direct) ? 0.38 : 0.36
    }

    func syncCursor(_ state: CursorState) { if !engine.isDragging { engine.syncRemoteCursor(nx: state.x, ny: state.y) } }

    func handleTouchesBegan(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch>) {
        guard !touches.isEmpty else { return }
        syncPreferences(client.hostStore.preferences); engine.isCanvasZoomed = client.isCanvasZoomed
        HapticFeedback.prepare(); syncCursor(client.cursorState)
        onActiveTouchCentroid?(centroid(of: allActiveTouches))
        dispatch(engine.touchesBegan(makeSamples(from: touches))); updateDisplayLink()
    }

    func handleTouchesMoved(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch>) {
        guard !touches.isEmpty else { return }
        onActiveTouchCentroid?(centroid(of: allActiveTouches))
        dispatch(engine.touchesMoved(makeSamples(from: touches)))
    }

    func handleTouchesEnded(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch>) {
        guard !touches.isEmpty else { return }
        onActiveTouchCentroid?(centroid(of: allActiveTouches))
        dispatch(engine.touchesEnded(makeSamples(from: touches))); updateDisplayLink()
    }

    func handleTouchesCancelled(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch> = []) {
        onActiveTouchCentroid?(centroid(of: allActiveTouches))
        dispatch(engine.touchesCancelled(makeSamples(from: touches))); updateDisplayLink()
    }

    func cancelInput() { onActiveTouchCentroid?(nil); dispatch(engine.touchesCancelled([])); stopDisplayLink() }
    func stopDisplayLink() { displayLink?.invalidate(); displayLink = nil }

    @objc private func handleWillResignActive() { cancelInput() }
    @objc private func handleHoldDrag(_ r: UILongPressGestureRecognizer) {
        if r.state == .began, client.connectionState.isConnected, !client.isObserveOnly { dispatch(engine.beginHoldDrag()) }
    }

    private func makeSamples(from touches: Set<UITouch>) -> [TouchSample] {
        guard let hostView else { return [] }
        return touches.map { TouchSample(id: ObjectIdentifier($0).hashValue, location: $0.location(in: hostView), timestamp: $0.timestamp) }
    }

    private func centroid(of touches: Set<UITouch>) -> CGPoint? {
        guard let hostView else { return nil }
        let active = touches.filter { $0.phase != .ended && $0.phase != .cancelled }
        guard !active.isEmpty else { return nil }
        let sum = active.reduce(CGPoint.zero) { let p = $1.location(in: hostView); return CGPoint(x: $0.x + p.x, y: $0.y + p.y) }
        return CGPoint(x: sum.x / CGFloat(active.count), y: sum.y / CGFloat(active.count))
    }

    private func dispatch(_ actions: [GestureAction]) {
        let prev = isDispatchingDirectTouch
        if allowsDirectTouch && engine.touchInputMode == .direct { isDispatchingDirectTouch = true }
        defer { isDispatchingDirectTouch = prev }
        for action in actions {
            switch action {
            case .toggleKeyboard: onToggleKeyboard?()
            case .canvasPinch(let d, let c): if let onPinch { onPinch(d, c) } else { client.dispatchGestureAction(action) }
            case .canvasPan(let dx, let dy): if let onPan { onPan(dx, dy) } else { client.dispatchGestureAction(action) }
            default: client.dispatchGestureAction(action)
            }
        }
    }

    private func updateDisplayLink() {
        if engine.isMomentumActive {
            if displayLink == nil {
                lastDisplayLinkTimestamp = CACurrentMediaTime()
                let link = CADisplayLink(target: self, selector: #selector(handleMomentumTick(_:)))
                link.add(to: .main, forMode: .common); displayLink = link
            }
        } else { stopDisplayLink() }
    }

    @objc private func handleMomentumTick(_ link: CADisplayLink) {
        let dt = link.timestamp - lastDisplayLinkTimestamp; lastDisplayLinkTimestamp = link.timestamp
        dispatch(engine.tickMomentum(dt: min(max(dt, 0.004), 0.05)))
        if !engine.isMomentumActive { stopDisplayLink() }
    }
}

// MARK: - Core Animation Video, Crisp Tile, Patch & 120Hz Cursor Surface

@MainActor
private final class RemoteCanvasSurfaceView: UIView {
    private let client: RemoteClient
    private let zoomController: RemoteCanvasZoomController
    private var touchController: MacTouchSurfaceController!

    private let contentLayer = CALayer(), videoLayer = AVSampleBufferDisplayLayer()
    private let crispTileLayer = CALayer(), zoomedCrispLayer = CALayer()
    private let crispPatchContainerLayer = CALayer(), cursorLayer = CALayer(), rippleContainerLayer = CALayer()

    private lazy var videoEnqueueBridge = DirectVideoEnqueueBridge(renderer: videoLayer.sampleBufferRenderer)
    private var activeCrispPatches: [(layer: CALayer, normalizedRect: CGRect)] = []
    private weak var lastRenderedCrispImage: CGImage?
    private var crispTilePixelWidth = 0, zoomedCrispPixelWidth = 0
    private var lastPatchOverflowRefreshTime: CFTimeInterval = 0
    private var zoomedCrispNormalizedRect: CGRect?
    private var zoomPersistWorkItem: DispatchWorkItem?, viewportThrottleWorkItem: DispatchWorkItem?
    private var restoredZoomHostID: UUID?

    private var videoDimensions = CGSize(width: 1920, height: 1200)
    private var zoomScale: CGFloat = 1.0, keyboardOcclusionHeight: CGFloat = 0
    private var panOffset = CGPoint.zero, preKeyboardPanOffset: CGPoint?
    private var lastLayoutBoundsSize = CGSize.zero, lastLayoutVideoDimensions = CGSize.zero
    private var currentCursorShape: CursorShape = .arrow, lastCursorState = CursorState()
    private var decodeFailureObserver: NSObjectProtocol?
    private var lastViewportSentTime: CFTimeInterval = 0
    private var lastReportedViewport: ViewportRect?

    private var activeIndirectPointerTouch: UITouch?
    private var activeIndirectPointerButton: RemoteMouseButton = .left
    private var lastIndirectScrollTranslation = CGPoint.zero
    private var lastIndirectHoverLocation: CGPoint?
    private var lastIndirectHoverTime: CFTimeInterval = 0, lastIndirectScrollTime: CFTimeInterval = 0, lastIndirectPointerTouchTime: CFTimeInterval = 0
    var hasConnectedHardwareMouse = false, isPointerLockedActive = false, isHardwareMouseButtonDown = false
    var lastHardwareMouseMoveTime: CFTimeInterval = 0
    var isHoverMode = false { didSet { if oldValue != isHoverMode { syncDirectTouchCursorVisibility() } } }
    private var prefersDirectTouchMode = false
    private var hideCursorForDirectTouch: Bool { !isHoverMode && prefersDirectTouchMode }
    var onCanvasInteraction: (() -> Void)?, onToggleKeyboard: (() -> Void)?, onVideoFrameReadyForPiP: (() -> Void)?

    var displayLayerForPiP: AVSampleBufferDisplayLayer { videoLayer }
    var currentVideoDimensions: CGSize { videoDimensions }
    var hasActiveIndirectPointerTouch: Bool { activeIndirectPointerTouch != nil }
    var isIndirectHoverRecentlyActive: Bool { (CACurrentMediaTime() - lastIndirectHoverTime) < 1.0 }
    var isIndirectScrollRecentlyActive: Bool { (CACurrentMediaTime() - lastIndirectScrollTime) < 1.0 }
    var isIndirectPointerTouchRecentlyActive: Bool { (CACurrentMediaTime() - lastIndirectPointerTouchTime) < 1.0 }
    var isIndirectPointerTouchActiveOrRecent: Bool { activeIndirectPointerTouch != nil || isIndirectPointerTouchRecentlyActive }

    init(client: RemoteClient, zoomController: RemoteCanvasZoomController) {
        self.client = client; self.zoomController = zoomController
        super.init(frame: .zero)
        backgroundColor = .black; isMultipleTouchEnabled = true; clipsToBounds = true
        setupLayers()
        decodeFailureObserver = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.didFailToDecodeNotification, object: videoLayer.sampleBufferRenderer, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in if let self { self.handleVideoDecodeFailure(encoding: self.videoEnqueueBridge.lastEncoding) } } }

        let tc = MacTouchSurfaceController(client: client, view: self, allowsDirectTouch: true)
        tc.directLocationMapper = { [weak self] pt in self?.normalizedPoint(for: pt).map { CGPoint(x: $0.0, y: $0.1) } }
        tc.onPan = { [weak self] dx, dy in self?.applyPan(dx: dx, dy: dy) }
        tc.onToggleKeyboard = { [weak self] in self?.onToggleKeyboard?() }
        touchController = tc
        client.cancelCanvasInput = { [weak self] in self?.cancelInput() }

        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleIndirectHover(_:))))
        let scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleIndirectScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all; scrollPan.allowedTouchTypes = []; scrollPan.cancelsTouchesInView = false
        addGestureRecognizer(scrollPan)
        zoomController.onResetZoom = { [weak self] in self?.setZoom(scale: 1.0, pan: .zero, animated: true) }
        attachClientCallbacks()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { if let o = decodeFailureObserver { NotificationCenter.default.removeObserver(o) } }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    private func setupLayers() {
        contentLayer.anchorPoint = .zero; contentLayer.masksToBounds = true; contentLayer.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(contentLayer)
        videoLayer.videoGravity = .resize; videoLayer.isOpaque = true; videoLayer.backgroundColor = UIColor.black.cgColor
        videoLayer.preventsDisplaySleepDuringVideoPlayback = true
        keepControlTimebaseRunning()
        contentLayer.addSublayer(videoLayer)
        for l in [crispTileLayer, zoomedCrispLayer] {
            l.contentsGravity = .resize; l.magnificationFilter = .linear; l.minificationFilter = .linear; l.isHidden = true
            contentLayer.addSublayer(l)
        }
        crispPatchContainerLayer.backgroundColor = UIColor.clear.cgColor; crispPatchContainerLayer.masksToBounds = true; crispPatchContainerLayer.isHidden = true
        contentLayer.addSublayer(crispPatchContainerLayer)
        rippleContainerLayer.backgroundColor = UIColor.clear.cgColor
        contentLayer.addSublayer(rippleContainerLayer)
        applyCursorShape(.arrow); cursorLayer.zPosition = 20
        contentLayer.addSublayer(cursorLayer)
    }

    private func keepControlTimebaseRunning() {
        if let tb = videoLayer.controlTimebase {
            CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock())); CMTimebaseSetRate(tb, rate: 1.0)
        } else {
            var tb: CMTimebase?
            if CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb) == noErr, let tb {
                CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock())); CMTimebaseSetRate(tb, rate: 1.0)
                videoLayer.controlTimebase = tb
            }
        }
    }

    func cancelInput() {
        touchController?.cancelInput()
        if activeIndirectPointerTouch != nil {
            if client.connectionState.isConnected {
                client.sendMouseUp(nx: client.cursorState.x, ny: client.cursorState.y, button: activeIndirectPointerButton)
            }
            activeIndirectPointerTouch = nil
        }
    }

    private func canvasGeometry(scale: CGFloat? = nil, pan: CGPoint? = nil) -> CanvasGeometry {
        CanvasGeometry(boundsSize: bounds.size, baseSize: fittedBaseRect().size, zoomScale: scale ?? zoomScale,
                       panOffset: pan ?? panOffset, keyboardOcclusionHeight: keyboardOcclusionHeight)
    }

    private func normalizedPoint(for viewPoint: CGPoint) -> (Double, Double)? { canvasGeometry().normalizedPoint(for: viewPoint) }

    @objc private func handleIndirectHover(_ r: UIHoverGestureRecognizer) {
        guard !isPointerLockedActive, !isHardwareMouseButtonDown, activeIndirectPointerTouch == nil, client.connectionState.isConnected,
              r.state == .began || r.state == .changed else { return }
        let pt = r.location(in: self)
        guard let (nx, ny) = normalizedPoint(for: pt) else { return }
        lastIndirectHoverLocation = pt; lastIndirectHoverTime = CACurrentMediaTime()
        client.sendMouseMove(nx: nx, ny: ny)
    }

    @objc private func handleIndirectScroll(_ r: UIPanGestureRecognizer) {
        guard !isPointerLockedActive, client.connectionState.isConnected else { return }
        let tr = r.translation(in: self)
        switch r.state {
        case .began: lastIndirectScrollTime = CACurrentMediaTime(); lastIndirectScrollTranslation = .zero
        case .changed:
            let dx = tr.x - lastIndirectScrollTranslation.x, dy = tr.y - lastIndirectScrollTranslation.y
            lastIndirectScrollTranslation = tr
            guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return }
            lastIndirectScrollTime = CACurrentMediaTime()
            let scale = 1.65 * (client.hostStore.preferences.naturalScroll ? 1.0 : -1.0)
            let loc = normalizedPoint(for: r.location(in: self))
            client.sendScroll(nx: loc?.0 ?? client.cursorState.x, ny: loc?.1 ?? client.cursorState.y, dx: Double(dx) * scale, dy: Double(dy) * scale, phase: .changed)
        case .ended, .cancelled, .failed: lastIndirectScrollTranslation = .zero
        default: break
        }
    }

    func attachClientCallbacks() {
        let bridge = videoEnqueueBridge
        if !bridge.hasValidFrame && client.hasConfirmedVideoFrame { client.reportVideoRendererFailure(encoding: nil) }
        let onFirstKeyframe: @Sendable () -> Void = { [weak self] in Task { @MainActor [weak self] in self?.onVideoFrameReadyForPiP?() } }
        let onDecodeFailure: @Sendable (BinaryFrameEncoding) -> Void = { [weak self] enc in Task { @MainActor [weak self] in self?.handleVideoDecodeFailure(encoding: enc) } }
        client.setDirectVideoSampleHandler { sb, header in
            bridge.enqueueDirect(sb, header: header, onFirstValidKeyframe: onFirstKeyframe, onDecodeFailure: onDecodeFailure)
        }
        client.onFrameImageUpdate = { [weak self] in self?.syncImageLayers() }
        client.onCrispPatch = { [weak self] in self?.appendCrispPatch($0) }
        client.onCursorUpdate = { [weak self] in self?.updateCursorLayer($0) }
        client.onRequiresDisplayLayerFlush = { [weak self] in self?.flushVideoRenderer() }
        client.onVisualRipple = { [weak self] x, y, r in self?.spawnClickRipple(nx: x, ny: y, isRightClick: r) }
        client.onCanvasPinch = { [weak self] d, c in
            guard let self else { return }
            self.applyPinch(scaleDelta: d, center: c ?? self.contentLayer.convert(self.cursorLayer.position, to: self.layer))
        }
        client.onCanvasPinchEnded = { [weak self] in
            if let self, self.zoomScale > 1.0, self.zoomScale < 1.06 { self.setZoom(scale: 1.0, pan: .zero, animated: true) }
        }
        client.onCanvasPan = { [weak self] dx, dy in self?.applyPan(dx: dx, dy: dy) }
        syncImageLayers(); updateCursorLayer(client.cursorState)
    }

    func detachClientCallbacks() {
        viewportThrottleWorkItem?.cancel(); viewportThrottleWorkItem = nil
        zoomPersistWorkItem?.cancel(); zoomPersistWorkItem = nil
        client.setDirectVideoSampleHandler(nil)
        client.onFrameImageUpdate = nil; client.onCrispPatch = nil; client.onCursorUpdate = nil
        client.onRequiresDisplayLayerFlush = nil; client.onVisualRipple = nil
        client.onCanvasPinch = nil; client.onCanvasPinchEnded = nil; client.onCanvasPan = nil
        client.isCanvasZoomed = false; client.cancelCanvasInput = nil
    }

    func syncPreferences(_ prefs: UserPreferences) {
        touchController?.syncPreferences(prefs); prefersDirectTouchMode = (prefs.touchInputMode == .direct); syncDirectTouchCursorVisibility()
    }

    private func syncDirectTouchCursorVisibility() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        cursorLayer.isHidden = !lastCursorState.visible || hideCursorForDirectTouch
        CATransaction.commit()
    }

    func updateVideoDimensions(_ dims: CGSize) {
        guard dims.width > 0, dims.height > 0, dims != videoDimensions else { return }
        videoDimensions = dims; setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        touchController.updateSurfaceSize(bounds.size)
        if zoomController.viewportSize != bounds.size { zoomController.viewportSize = bounds.size }
        let scale = window?.screen.scale ?? 3.0
        zoomController.screenScale = scale
        for l in [contentLayer, videoLayer, crispTileLayer, zoomedCrispLayer, cursorLayer] { l.contentsScale = scale }
        if (bounds.size != lastLayoutBoundsSize || videoDimensions != lastLayoutVideoDimensions), bounds.width > 0, bounds.height > 0 {
            lastLayoutBoundsSize = bounds.size; lastLayoutVideoDimensions = videoDimensions
            zoomScale = min(max(zoomScale, 1.0), 4.0)
        }
        layoutContentLayer(animated: false); restorePreferredZoomIfNeeded(); scheduleViewportReport(immediate: false)
    }

    func restorePreferredZoomIfNeeded() {
        guard client.connectionState.isConnected, bounds.width > 0, bounds.height > 0,
              let host = client.activeHost, restoredZoomHostID != host.id else { return }
        restoredZoomHostID = host.id
        if let saved = host.preferredZoomScale, saved > 1.05 { setZoom(scale: CGFloat(min(max(saved, 1.0), 4.0)), pan: .zero, animated: true, persist: false) }
    }

    private func contentFrame(for rect: CGRect) -> CGRect? {
        let cw = contentLayer.bounds.width, ch = contentLayer.bounds.height
        guard cw > 0, ch > 0 else { return nil }
        return CGRect(x: rect.origin.x * cw, y: rect.origin.y * ch, width: rect.size.width * cw, height: rect.size.height * ch)
    }

    private func handleVideoDecodeFailure(encoding: BinaryFrameEncoding) {
        flushVideoRenderer(); client.reportVideoRendererFailure(encoding: encoding)
    }

    func flushVideoRenderer() {
        videoLayer.sampleBufferRenderer.flush(); keepControlTimebaseRunning(); videoEnqueueBridge.markInvalid()
    }

    private func appendCrispPatch(_ patch: CrispPatch) {
        guard let patchFrame = contentFrame(for: patch.normalizedRect) else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        activeCrispPatches.removeAll { guard patch.normalizedRect.contains($0.normalizedRect) else { return false }; $0.layer.removeFromSuperlayer(); return true }
        let l = CALayer()
        l.contents = patch.image; l.contentsScale = window?.screen.scale ?? 3.0; l.contentsGravity = .resize
        l.magnificationFilter = crispTileLayer.magnificationFilter; l.minificationFilter = crispTileLayer.minificationFilter
        l.frame = patchFrame
        crispPatchContainerLayer.isHidden = false; crispPatchContainerLayer.addSublayer(l)
        activeCrispPatches.append((l, patch.normalizedRect))
        if activeCrispPatches.count >= 56 {
            let now = CACurrentMediaTime()
            if now - lastPatchOverflowRefreshTime >= 0.5, client.connectionState.isConnected {
                lastPatchOverflowRefreshTime = now; client.requestCrisp(viewport: currentVisibleViewportRect())
            }
        }
        if activeCrispPatches.count > 64 { activeCrispPatches.removeFirst().layer.removeFromSuperlayer() }
        CATransaction.commit()
    }

    private func clearCrispPatches() {
        activeCrispPatches.forEach { $0.layer.removeFromSuperlayer() }; activeCrispPatches.removeAll()
        crispPatchContainerLayer.isHidden = true
    }

    func syncImageLayers() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let crisp = client.latestCrispTile {
            if lastRenderedCrispImage !== crisp.image { lastRenderedCrispImage = crisp.image; clearCrispPatches() }
            if crisp.isPartialViewport {
                if zoomScale > 1.08 {
                    zoomedCrispLayer.contents = crisp.image; zoomedCrispPixelWidth = crisp.image.width
                    zoomedCrispLayer.isHidden = false; zoomedCrispNormalizedRect = crisp.normalizedRect
                    if let f = contentFrame(for: crisp.normalizedRect) { zoomedCrispLayer.frame = f }
                } else { clearZoomedCrispLayer() }
            } else {
                crispTileLayer.contents = crisp.image; crispTilePixelWidth = crisp.image.width; crispTileLayer.isHidden = false
                if let f = contentFrame(for: crisp.normalizedRect) { crispTileLayer.frame = f }
                clearZoomedCrispLayer()
            }
            updateCrispMinificationFilters()
        } else if videoEnqueueBridge.hasValidFrame {
            lastRenderedCrispImage = nil; crispTilePixelWidth = 0; clearCrispPatches(); clearZoomedCrispLayer()
            crispTileLayer.contents = nil; crispTileLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private func clearZoomedCrispLayer() {
        zoomedCrispNormalizedRect = nil; zoomedCrispPixelWidth = 0; zoomedCrispLayer.contents = nil; zoomedCrispLayer.isHidden = true
    }

    private func updateCrispMinificationFilters() {
        let scale = window?.screen.scale ?? 3.0
        let f = RemoteCanvasZoomController.preferredMinificationFilter(imagePixelWidth: crispTilePixelWidth, layerPointWidth: crispTileLayer.bounds.width * zoomScale, screenScale: scale)
        crispTileLayer.minificationFilter = f
        zoomedCrispLayer.minificationFilter = RemoteCanvasZoomController.preferredMinificationFilter(imagePixelWidth: zoomedCrispPixelWidth, layerPointWidth: zoomedCrispLayer.bounds.width * zoomScale, screenScale: scale)
        activeCrispPatches.forEach { $0.layer.minificationFilter = f }
    }

    private func applyCursorShape(_ shape: CursorShape) {
        currentCursorShape = shape
        let r = MacCursorRenderer.cursor(for: shape)
        cursorLayer.contents = r.image; cursorLayer.bounds = CGRect(origin: .zero, size: r.size); cursorLayer.anchorPoint = r.anchorPoint
    }

    private func updateCursorLayer(_ state: CursorState, allowEdgeFollow: Bool = true) {
        lastCursorState = state; touchController.syncCursor(state)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if state.shape != currentCursorShape { applyCursorShape(state.shape) }
        cursorLayer.isHidden = !state.visible || hideCursorForDirectTouch
        cursorLayer.position = CGPoint(x: CGFloat(state.x) * contentLayer.bounds.width, y: CGFloat(state.y) * contentLayer.bounds.height)
        let inv = 1.0 / max(zoomScale, 1.0)
        cursorLayer.transform = CATransform3DMakeScale(inv, inv, 1.0)
        CATransaction.commit()
        if allowEdgeFollow && canvasGeometry().hasPanOverflow && state.isLocalOverride && !touchController.isDispatchingDirectTouch {
            keepCursorVisibleInViewport(normalizedCursor: CGPoint(x: state.x, y: state.y))
        }
    }

    func setKeyboardOcclusionHeight(_ rawHeight: CGFloat) {
        let next = max(0, rawHeight)
        guard abs(next - keyboardOcclusionHeight) > 0.5 else { return }
        let wasOpen = keyboardOcclusionHeight > 1.0, isNowOpen = next > 1.0
        keyboardOcclusionHeight = next
        guard bounds.width > 0, bounds.height > 0 else { return }
        if isNowOpen {
            if !wasOpen { preKeyboardPanOffset = panOffset }
            let geom = canvasGeometry()
            guard geom.scaledSize.height > 0 else { return }
            let pad = min(64, max(geom.visibleHeight * 0.35, 24))
            let curY = geom.viewPoint(forNormalized: CGPoint(x: lastCursorState.x, y: lastCursorState.y)).y
            var nextPan = panOffset
            if curY > geom.visibleHeight - pad { nextPan.y += (geom.visibleHeight - pad) - curY }
            let clamped = geom.clampedPan(nextPan)
            if abs(clamped.x - panOffset.x) > 0.25 || abs(clamped.y - panOffset.y) > 0.25 { panOffset = clamped; layoutContentLayer(animated: true) }
            scheduleViewportReport(immediate: false)
        } else if wasOpen {
            panOffset = canvasGeometry().clampedPan(preKeyboardPanOffset ?? panOffset); preKeyboardPanOffset = nil
            layoutContentLayer(animated: true); scheduleViewportReport(immediate: false)
        }
    }

    private func spawnClickRipple(nx: Double, ny: Double, isRightClick: Bool) {
        let cw = contentLayer.bounds.width, ch = contentLayer.bounds.height
        guard cw > 0, ch > 0 else { return }
        let inv = 1.0 / max(zoomScale, 1.0), r = (isRightClick ? 16.0 : 12.0) * inv
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(ovalIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)).cgPath
        ring.position = CGPoint(x: CGFloat(nx) * cw, y: CGFloat(ny) * ch)
        ring.fillColor = UIColor.clear.cgColor; ring.opacity = 0; ring.lineWidth = 1.8 * inv
        ring.strokeColor = (isRightClick ? UIColor.systemOrange : UIColor.white).withAlphaComponent(0.75).cgColor
        rippleContainerLayer.addSublayer(ring)
        let sAnim = CABasicAnimation(keyPath: "transform.scale"); sAnim.fromValue = 0.45; sAnim.toValue = 1.55
        let oAnim = CABasicAnimation(keyPath: "opacity"); oAnim.fromValue = 0.85; oAnim.toValue = 0.0
        let grp = CAAnimationGroup(); grp.animations = [sAnim, oAnim]; grp.duration = 0.24
        grp.timingFunction = CAMediaTimingFunction(name: .easeOut); grp.isRemovedOnCompletion = true
        CATransaction.begin(); CATransaction.setCompletionBlock { [weak ring] in ring?.removeFromSuperlayer() }
        ring.add(grp, forKey: "clickRipple"); CATransaction.commit()
    }

    private func fittedBaseRect() -> CGRect {
        CanvasGeometry.aspectFitRect(videoDimensions: videoDimensions, in: bounds.size, screenScale: window?.screen.scale ?? 3.0)
    }

    private func layoutContentLayer(animated: Bool) {
        let base = fittedBaseRect()
        guard base.width > 0, base.height > 0 else { return }
        panOffset = canvasGeometry().clampedPan(panOffset)
        let scale = window?.screen.scale ?? 3.0
        let geom = CanvasGeometry(boundsSize: bounds.size, baseSize: base.size, zoomScale: zoomScale, panOffset: panOffset, keyboardOcclusionHeight: keyboardOcclusionHeight)
        let apply = {
            self.contentLayer.bounds = CGRect(origin: .zero, size: base.size)
            self.contentLayer.position = CGPoint(x: RemoteCanvasZoomController.snapToPixelGrid(geom.origin.x, screenScale: scale),
                                                 y: RemoteCanvasZoomController.snapToPixelGrid(geom.origin.y, screenScale: scale))
            self.contentLayer.transform = CATransform3DMakeScale(self.zoomScale, self.zoomScale, 1.0)
            let full = CGRect(origin: .zero, size: base.size)
            self.videoLayer.frame = full; self.crispPatchContainerLayer.frame = full; self.rippleContainerLayer.frame = full
            if let crisp = self.client.latestCrispTile, !crisp.isPartialViewport, let f = self.contentFrame(for: crisp.normalizedRect) { self.crispTileLayer.frame = f }
            if let r = self.zoomedCrispNormalizedRect, let f = self.contentFrame(for: r) { self.zoomedCrispLayer.frame = f }
            for e in self.activeCrispPatches { if let f = self.contentFrame(for: e.normalizedRect) { e.layer.contentsScale = scale; e.layer.frame = f } }
            self.updateCrispMinificationFilters(); self.updateCursorLayer(self.lastCursorState, allowEdgeFollow: false)
        }
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(0.26); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut)) }
        else { CATransaction.setDisableActions(true) }
        apply(); CATransaction.commit()
        let zoomed = zoomScale > 1.05
        zoomController.zoomScale = zoomScale; zoomController.isZoomed = zoomed
        client.isCanvasZoomed = zoomed; touchController?.updateCanvasZoomed(zoomed)
    }

    private func applyPan(dx: Double, dy: Double) {
        guard zoomScale > 1.05 else { return }
        let clamped = canvasGeometry().clampedPan(CGPoint(x: panOffset.x + CGFloat(dx), y: panOffset.y + CGFloat(dy)))
        guard abs(clamped.x - panOffset.x) > 0.25 || abs(clamped.y - panOffset.y) > 0.25 else { return }
        panOffset = clamped; layoutContentLayer(animated: false); scheduleViewportReport(immediate: false)
    }

    private func setZoom(scale: CGFloat, pan: CGPoint, animated: Bool, persist: Bool = true) {
        zoomScale = min(max(scale, 1.0), 4.0)
        panOffset = canvasGeometry().clampedPan(pan)
        if zoomScale <= 1.08 { clearZoomedCrispLayer() }
        layoutContentLayer(animated: animated); scheduleViewportReport(immediate: true)
        if persist { scheduleZoomPersist() }
    }

    private func applyPinch(scaleDelta: Double, center: CGPoint) {
        let old = zoomScale, next = min(max(old * CGFloat(scaleDelta), 1.0), 4.0)
        guard abs(next - old) > 0.0005 else { return }
        let ratio = next / old, ax = center.x - bounds.width * 0.5, ay = center.y - bounds.height * 0.5
        zoomScale = next
        panOffset = canvasGeometry().clampedPan(CGPoint(x: (panOffset.x - ax) * ratio + ax, y: (panOffset.y - ay) * ratio + ay))
        if old > 1.08 && next <= 1.08 { clearZoomedCrispLayer() }
        layoutContentLayer(animated: false); scheduleViewportReport(immediate: false); scheduleZoomPersist()
    }

    private func scheduleZoomPersist() {
        zoomPersistWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if let self, self.client.connectionState.isConnected { self.client.savePreferredZoomScale(Double(self.zoomScale)) }
        }
        zoomPersistWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func keepCursorVisibleInViewport(normalizedCursor: CGPoint) {
        let geom = canvasGeometry(), cur = geom.viewPoint(forNormalized: normalizedCursor)
        let mx = min(max(bounds.width * 0.12, 36), 92), topY = min(max(geom.visibleHeight * 0.12, 24), 84)
        let botY = keyboardOcclusionHeight > 1.0 ? min(64, max(geom.visibleHeight * 0.35, 24)) : topY
        var next = panOffset
        if geom.scaledSize.width > bounds.width + 1.0 {
            if cur.x < mx { next.x += mx - cur.x } else if cur.x > bounds.width - mx { next.x -= cur.x - (bounds.width - mx) }
        }
        if geom.scaledSize.height > geom.visibleHeight + 1.0 || geom.naturalBottom > geom.visibleHeight + 1.0 {
            if cur.y < topY { next.y += topY - cur.y } else if cur.y > geom.visibleHeight - botY { next.y -= cur.y - (geom.visibleHeight - botY) }
        }
        let clamped = geom.clampedPan(next)
        if abs(clamped.x - panOffset.x) > 0.25 || abs(clamped.y - panOffset.y) > 0.25 {
            panOffset = clamped; layoutContentLayer(animated: false); scheduleViewportReport(immediate: false)
        }
    }

    private func currentVisibleViewportRect() -> ViewportRect {
        canvasGeometry().visibleViewportRect(screenScale: CGFloat(window?.screen.scale ?? 3.0))
    }

    private func scheduleViewportReport(immediate: Bool) {
        let rect = currentVisibleViewportRect()
        if !immediate, let p = lastReportedViewport,
           abs(p.x - rect.x) < 0.004, abs(p.y - rect.y) < 0.004, abs(p.w - rect.w) < 0.004, abs(p.h - rect.h) < 0.004,
           abs((p.cssW ?? 0) - (rect.cssW ?? 0)) < 1.0, abs((p.cssH ?? 0) - (rect.cssH ?? 0)) < 1.0, abs((p.dpr ?? 0) - (rect.dpr ?? 0)) < 0.05 { return }
        viewportThrottleWorkItem?.cancel()
        let now = CACurrentMediaTime()
        if immediate || (now - lastViewportSentTime) >= 0.14 {
            lastViewportSentTime = now; lastReportedViewport = rect; client.sendViewport(rect); return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let latest = self.currentVisibleViewportRect()
            self.lastViewportSentTime = CACurrentMediaTime(); self.lastReportedViewport = latest; self.client.sendViewport(latest)
        }
        viewportThrottleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    // MARK: - Touch Partitioning (Direct Multi-Touch vs Indirect Pointer / AssistiveTouch)

    private func isPointerButtonTouch(_ touch: UITouch, event: UIEvent?, isBegan: Bool = false) -> Bool {
        if touch === activeIndirectPointerTouch || touch.type == .indirectPointer { return true }
        let mask = event?.buttonMask.rawValue ?? 0
        if mask != 0 { return true }
        guard isBegan else { return false }
        return RemoteCanvasViewController.isAssistiveTouchPointerPress(
            hasConnectedHardwareMouse: hasConnectedHardwareMouse, isPointerLocked: isPointerLockedActive,
            touchType: touch.type, buttonMaskRawValue: mask, activeTouchCount: event?.touches(for: self)?.count ?? 1,
            touchLocation: touch.location(in: self), touchMajorRadius: touch.majorRadius, lastHoverLocation: lastIndirectHoverLocation
        )
    }

    private func partitionTouches(_ touches: Set<UITouch>, event: UIEvent?, isBegan: Bool, onPointer: (UITouch) -> Void,
                                  onHardwareDragTouch: ((UITouch) -> Void)? = nil) -> Set<UITouch> {
        var direct = Set<UITouch>()
        for t in touches {
            if isPointerButtonTouch(t, event: event, isBegan: isBegan) { lastIndirectPointerTouchTime = CACurrentMediaTime(); onPointer(t) }
            else if isHardwareMouseButtonDown { onHardwareDragTouch?(t) }
            else { direct.insert(t) }
        }
        return direct
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        client.cancelTrackpadInput?(); onCanvasInteraction?()
        let direct = partitionTouches(touches, event: event, isBegan: true, onPointer: { t in
            guard !isPointerLockedActive, !isHardwareMouseButtonDown, client.connectionState.isConnected,
                  activeIndirectPointerTouch == nil, let (nx, ny) = normalizedPoint(for: t.location(in: self)) else { return }
            let btn: RemoteMouseButton = event?.buttonMask.contains(.secondary) == true ? .right : .left
            activeIndirectPointerTouch = t; activeIndirectPointerButton = btn
            client.sendMouseMove(nx: nx, ny: ny); client.sendMouseDown(nx: nx, ny: ny, button: btn)
        })
        if !direct.isEmpty { touchController.handleTouchesBegan(direct, allActiveTouches: event?.touches(for: self) ?? direct) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let direct = partitionTouches(touches, event: event, isBegan: false, onPointer: { t in
            let pt = t.location(in: self); lastIndirectHoverLocation = pt
            if t === activeIndirectPointerTouch, !isPointerLockedActive, client.connectionState.isConnected, let (nx, ny) = normalizedPoint(for: pt) {
                client.sendMouseMove(nx: nx, ny: ny)
            }
        }, onHardwareDragTouch: { t in
            if !self.isPointerLockedActive, self.client.connectionState.isConnected, (CACurrentMediaTime() - self.lastHardwareMouseMoveTime) > 0.12,
               let (nx, ny) = self.normalizedPoint(for: t.location(in: self)) { self.client.sendMouseMove(nx: nx, ny: ny) }
        })
        if !direct.isEmpty { touchController.handleTouchesMoved(direct, allActiveTouches: event?.touches(for: self) ?? direct) }
    }

    private func finishIndirectPointer(_ touch: UITouch, moveFirst: Bool) {
        guard touch === activeIndirectPointerTouch else { return }
        let loc = normalizedPoint(for: touch.location(in: self))
        let nx = loc?.0 ?? client.cursorState.x, ny = loc?.1 ?? client.cursorState.y
        if client.connectionState.isConnected && (!moveFirst || !isPointerLockedActive) {
            if moveFirst { client.sendMouseMove(nx: nx, ny: ny) }
            client.sendMouseUp(nx: nx, ny: ny, button: activeIndirectPointerButton)
        }
        activeIndirectPointerTouch = nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let direct = partitionTouches(touches, event: event, isBegan: false, onPointer: { t in
            lastIndirectHoverLocation = t.location(in: self); finishIndirectPointer(t, moveFirst: true)
        })
        if !direct.isEmpty { touchController.handleTouchesEnded(direct, allActiveTouches: event?.touches(for: self) ?? []) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let direct = partitionTouches(touches, event: event, isBegan: false, onPointer: { finishIndirectPointer($0, moveFirst: false) })
        if !direct.isEmpty { touchController.handleTouchesCancelled(direct, allActiveTouches: event?.touches(for: self) ?? []) }
    }
}

// MARK: - Hardware Bluetooth Keyboard Mapper

@MainActor
enum HardwareKeyMapper {
    struct MappedKey { let key, code: String; let modifiers: [String] }

    private nonisolated static let fixedCodes: [UIKeyboardHIDUsage: String] = [
        .keyboardLeftGUI: "MetaLeft", .keyboardRightGUI: "MetaRight",
        .keyboardLeftControl: "ControlLeft", .keyboardRightControl: "ControlRight",
        .keyboardLeftAlt: "AltLeft", .keyboardRightAlt: "AltRight",
        .keyboardLeftShift: "ShiftLeft", .keyboardRightShift: "ShiftRight",
        .keyboardEscape: "Escape", .keyboardTab: "Tab", .keyboardReturnOrEnter: "Enter", .keypadEnter: "Enter",
        .keyboardDeleteOrBackspace: "Backspace", .keyboardDeleteForward: "Delete", .keyboardSpacebar: "Space",
        .keyboardUpArrow: "ArrowUp", .keyboardDownArrow: "ArrowDown", .keyboardLeftArrow: "ArrowLeft", .keyboardRightArrow: "ArrowRight",
        .keyboardHome: "Home", .keyboardEnd: "End", .keyboardPageUp: "PageUp", .keyboardPageDown: "PageDown",
        .keyboardF1: "F1", .keyboardF2: "F2", .keyboardF3: "F3", .keyboardF4: "F4", .keyboardF5: "F5", .keyboardF6: "F6",
        .keyboardF7: "F7", .keyboardF8: "F8", .keyboardF9: "F9", .keyboardF10: "F10", .keyboardF11: "F11", .keyboardF12: "F12",
        .keyboardHyphen: "Minus", .keyboardEqualSign: "Equal", .keyboardOpenBracket: "BracketLeft", .keyboardCloseBracket: "BracketRight",
        .keyboardBackslash: "Backslash", .keyboardSemicolon: "Semicolon", .keyboardQuote: "Quote", .keyboardGraveAccentAndTilde: "Backquote",
        .keyboardComma: "Comma", .keyboardPeriod: "Period", .keyboardSlash: "Slash", .keyboard0: "Digit0"
    ]

    static func map(_ uiKey: UIKey) -> MappedKey? {
        guard let code = protocolCode(for: uiKey.keyCode), let key = ANSIKeyMap.keyForCode(code) else { return nil }
        var mods: [String] = []
        if uiKey.modifierFlags.contains(.command) && code != "MetaLeft" && code != "MetaRight" { mods.append("cmd") }
        if uiKey.modifierFlags.contains(.control) && code != "ControlLeft" && code != "ControlRight" { mods.append("ctrl") }
        if uiKey.modifierFlags.contains(.alternate) && code != "AltLeft" && code != "AltRight" { mods.append("opt") }
        if uiKey.modifierFlags.contains(.shift) && code != "ShiftLeft" && code != "ShiftRight" { mods.append("shift") }
        return MappedKey(key: key, code: code, modifiers: mods)
    }

    nonisolated static func protocolCode(for usage: UIKeyboardHIDUsage) -> String? {
        if let fixed = fixedCodes[usage] { return fixed }
        let raw = usage.rawValue
        if raw >= UIKeyboardHIDUsage.keyboardA.rawValue && raw <= UIKeyboardHIDUsage.keyboardZ.rawValue {
            return "Key\(UnicodeScalar(65 + Int(raw - UIKeyboardHIDUsage.keyboardA.rawValue))!)"
        }
        if raw >= UIKeyboardHIDUsage.keyboard1.rawValue && raw <= UIKeyboardHIDUsage.keyboard9.rawValue {
            return "Digit\(Int(raw - UIKeyboardHIDUsage.keyboard1.rawValue) + 1)"
        }
        return nil
    }
}
