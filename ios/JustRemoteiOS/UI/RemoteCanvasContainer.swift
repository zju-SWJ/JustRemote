@preconcurrency import AVFoundation
import AVKit
@preconcurrency import CoreMedia
import GameController
import os
import QuartzCore
import SwiftUI
import UIKit

// MARK: - Shared Canvas Viewport Geometry (Single Source of Truth)

struct CanvasGeometry: Equatable, Sendable {
    let boundsSize: CGSize
    let baseSize: CGSize
    let zoomScale: CGFloat
    let panOffset: CGPoint
    let keyboardOcclusionHeight: CGFloat

    var scaledSize: CGSize {
        CGSize(width: baseSize.width * zoomScale, height: baseSize.height * zoomScale)
    }

    var origin: CGPoint {
        CGPoint(
            x: (boundsSize.width - scaledSize.width) * 0.5 + panOffset.x,
            y: (boundsSize.height - scaledSize.height) * 0.5 + panOffset.y
        )
    }

    var visibleHeight: CGFloat {
        max(boundsSize.height - keyboardOcclusionHeight, 120)
    }

    var naturalBottom: CGFloat {
        (boundsSize.height + scaledSize.height) * 0.5
    }

    var hasPanOverflow: Bool {
        (scaledSize.width > boundsSize.width + 1.0)
            || (scaledSize.height > visibleHeight + 1.0)
            || (naturalBottom > visibleHeight + 1.0)
    }

    static func aspectFitRect(
        videoDimensions: CGSize,
        in boundsSize: CGSize,
        screenScale: CGFloat
    ) -> CGRect {
        guard boundsSize.width > 0, boundsSize.height > 0,
              videoDimensions.width > 0, videoDimensions.height > 0 else {
            return CGRect(origin: .zero, size: boundsSize)
        }
        let videoAspect = videoDimensions.width / videoDimensions.height
        let viewAspect = boundsSize.width / boundsSize.height
        let fitW: CGFloat
        let fitH: CGFloat
        if videoAspect > viewAspect {
            fitW = boundsSize.width
            fitH = boundsSize.width / videoAspect
        } else {
            fitH = boundsSize.height
            fitW = boundsSize.height * videoAspect
        }
        let snappedW = RemoteCanvasZoomController.snapToPixelGrid(fitW, screenScale: screenScale)
        let snappedH = RemoteCanvasZoomController.snapToPixelGrid(fitH, screenScale: screenScale)
        return CGRect(
            x: RemoteCanvasZoomController.snapToPixelGrid((boundsSize.width - snappedW) * 0.5, screenScale: screenScale),
            y: RemoteCanvasZoomController.snapToPixelGrid((boundsSize.height - snappedH) * 0.5, screenScale: screenScale),
            width: snappedW,
            height: snappedH
        )
    }

    func normalizedPoint(for viewPoint: CGPoint) -> (Double, Double)? {
        guard scaledSize.width > 0, scaledSize.height > 0 else { return nil }
        let nx = min(max(Double((viewPoint.x - origin.x) / scaledSize.width), 0.0), 1.0)
        let ny = min(max(Double((viewPoint.y - origin.y) / scaledSize.height), 0.0), 1.0)
        return (nx, ny)
    }

    func viewPoint(forNormalized normalized: CGPoint) -> CGPoint {
        CGPoint(
            x: origin.x + normalized.x * scaledSize.width,
            y: origin.y + normalized.y * scaledSize.height
        )
    }

    func clampedPan(_ proposed: CGPoint) -> CGPoint {
        let maxX = max(0, (scaledSize.width - boundsSize.width) * 0.5)
        let maxUpwardShift = max(0, naturalBottom - visibleHeight)
        let maxYPositive = max(0, (scaledSize.height - boundsSize.height) * 0.5)
        let minYNegative = -max(maxYPositive, maxUpwardShift)
        return CGPoint(
            x: min(max(proposed.x, -maxX), maxX),
            y: min(max(proposed.y, minYNegative), maxYPositive)
        )
    }

    func visibleViewportRect(screenScale: CGFloat) -> ViewportRect {
        guard zoomScale > 1.08,
              boundsSize.width > 0, boundsSize.height > 0,
              scaledSize.width > 0, scaledSize.height > 0 else {
            return RemoteCanvasZoomController.unzoomedViewportRect(
                canvasWidth: boundsSize.width,
                canvasHeight: boundsSize.height,
                screenScale: screenScale,
                zoomScale: zoomScale
            )
        }
        let visLeft = max(0.0, Double((0 - origin.x) / scaledSize.width))
        let visTop = max(0.0, Double((0 - origin.y) / scaledSize.height))
        let visRight = min(1.0, Double((boundsSize.width - origin.x) / scaledSize.width))
        let visBottom = min(1.0, Double((boundsSize.height - origin.y) / scaledSize.height))
        return ViewportRect(
            x: visLeft,
            y: visTop,
            w: max(0.05, visRight - visLeft),
            h: max(0.05, visBottom - visTop),
            cssW: Double(boundsSize.width),
            cssH: Double(boundsSize.height),
            dpr: Double(max(screenScale, 1.0)),
            zoom: Double(zoomScale)
        ).clamped()
    }
}

// MARK: - Zoom & Viewport Controller Shared Between SessionView and RemoteCanvasContainer

@MainActor
final class RemoteCanvasZoomController: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    @Published var isZoomed: Bool = false
    @Published var viewportSize: CGSize = .zero
    var screenScale: CGFloat = 3.0

    fileprivate var onResetZoom: (() -> Void)?

    func resetZoom() {
        onResetZoom?()
    }

    /// Computes even logical Mac virtual-display dimensions (`380...1920`) matching the live unobstructed
    /// viewport ratio, smoothly scaling logical density from `scaleFactor` (`0.50` more space → `1.25` larger text).
    func recommendedVirtualDisplayLogicalSize(scaleFactor: Double = 1.0) -> (width: Int, height: Int) {
        Self.recommendedVirtualDisplayLogicalSize(
            for: viewportSize,
            screenScale: screenScale,
            scaleFactor: scaleFactor
        )
    }

    nonisolated static func recommendedVirtualDisplayLogicalSize(
        for size: CGSize,
        screenScale: CGFloat = 3.0,
        scaleFactor: Double = 1.0
    ) -> (width: Int, height: Int) {
        guard size.width > 50, size.height > 50 else {
            return (1180, 830)
        }
        let clampedScale = min(max(scaleFactor, UserPreferences.minDisplayScaleFactor), UserPreferences.maxDisplayScaleFactor)
        let shortViewEdge = min(size.width, size.height)
        let longViewEdge = max(size.width, size.height)
        let effectiveScreenScale = max(screenScale, 1.0)
        // Anchor 3× iPhones 1:1 to `ceil(oledLongEdge / 2)` (e.g. 393×852 @ 3× -> 1278pt × 2 = 2556px native OLED)
        // while keeping unfolded Duo (~1284pt) and 2× iPad (1440pt) smooth inside `1180...1480pt`.
        let t = min(max((shortViewEdge - 390.0) / 370.0, 0.0), 1.0)
        let interpolatedBase = (1180.0 + t * 260.0).rounded()
        let oledAnchored = ceil((longViewEdge * effectiveScreenScale) / 2.0)
        let baseLongEdge = min(1480.0, max(1180.0, max(interpolatedBase, oledAnchored)))
        // Higher scaleFactor -> fewer logical points -> larger, easier-to-read Mac UI & text.
        let targetLongEdge = baseLongEdge / CGFloat(clampedScale)

        let aspect = size.width / size.height
        let rawW: CGFloat
        let rawH: CGFloat
        if aspect >= 1.0 {
            rawW = targetLongEdge
            rawH = targetLongEdge / aspect
        } else {
            rawH = targetLongEdge
            rawW = targetLongEdge * aspect
        }
        return RemoteClient.clampVirtualDisplayLogicalSize(
            width: Int(rawW.rounded()),
            height: Int(rawH.rounded())
        )
    }

    /// Selects `.linear` minification for normal/Retina downscaling (`renderRatio >= 0.55`) to prevent
    /// `.trilinear` half-res mipmap blur on text, reserving `.trilinear` only for extreme `>1.8×` reduction.
    nonisolated static func preferredMinificationFilter(
        imagePixelWidth: Int,
        layerPointWidth: CGFloat,
        screenScale: CGFloat
    ) -> CALayerContentsFilter {
        guard imagePixelWidth > 0, layerPointWidth > 0, screenScale > 0 else {
            return .linear
        }
        let renderRatio = (layerPointWidth * screenScale) / CGFloat(imagePixelWidth)
        return renderRatio >= 0.55 ? .linear : .trilinear
    }

    /// Snaps a point coordinate or dimension onto the physical display pixel grid (e.g. 1/3pt on 3× OLED).
    nonisolated static func snapToPixelGrid(_ value: CGFloat, screenScale: CGFloat) -> CGFloat {
        let scale = max(screenScale, 1.0)
        return (value * scale).rounded() / scale
    }

    /// Builds an unzoomed full-frame `ViewportRect` (`x=0, y=0, w=1, h=1`) that reports full physical canvas
    /// `cssW/cssH/dpr/zoom` (ignoring temporary software keyboard occlusion) so the Mac host can align its
    /// video resolution ceiling to the client OLED without thrashing on keyboard open/close.
    nonisolated static func unzoomedViewportRect(
        canvasWidth: CGFloat,
        canvasHeight: CGFloat,
        screenScale: CGFloat,
        zoomScale: CGFloat = 1.0
    ) -> ViewportRect {
        guard canvasWidth > 0, canvasHeight > 0 else {
            return .full
        }
        return ViewportRect(
            x: 0,
            y: 0,
            w: 1,
            h: 1,
            cssW: Double(canvasWidth),
            cssH: Double(canvasHeight),
            dpr: Double(max(screenScale, 1.0)),
            zoom: Double(max(zoomScale, 1.0))
        )
    }

    /// Builds the reported `ViewportRect` for both unzoomed (`<= 1.08×`) and zoomed (`> 1.08×`) states,
    /// always using full unobstructed `canvasSize.height` (never subtracting software `keyboardOcclusionHeight`)
    /// so Mac's `clipDirtyRectsToViewport` never drops updates in lower-screen input boxes when the keyboard is open.
    nonisolated static func visibleViewportRect(
        canvasSize: CGSize,
        baseSize: CGSize,
        zoomScale: CGFloat,
        panOffset: CGPoint,
        screenScale: CGFloat
    ) -> ViewportRect {
        CanvasGeometry(
            boundsSize: canvasSize,
            baseSize: baseSize,
            zoomScale: zoomScale,
            panOffset: panOffset,
            keyboardOcclusionHeight: 0
        ).visibleViewportRect(screenScale: screenScale)
    }
}

// MARK: - SwiftUI Bridge (`UIViewControllerRepresentable`)

struct RemoteCanvasContainer: UIViewControllerRepresentable {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @ObservedObject var zoomController: RemoteCanvasZoomController
    var isHoverMode: Bool
    var keyboardOcclusionHeight: CGFloat = 0
    var allowHardwareKeyboardFocus: Bool = true
    var onCanvasInteraction: (() -> Void)? = nil
    var onToggleKeyboard: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> RemoteCanvasViewController {
        let vc = RemoteCanvasViewController(client: client, zoomController: zoomController)
        vc.isHoverMode = isHoverMode
        vc.allowHardwareKeyboardFocus = allowHardwareKeyboardFocus
        vc.onCanvasInteraction = onCanvasInteraction
        vc.onToggleKeyboard = onToggleKeyboard
        vc.syncPreferences(hostStore.preferences)
        vc.syncKeyboardOcclusionHeight(keyboardOcclusionHeight)
        return vc
    }

    func updateUIViewController(_ uiViewController: RemoteCanvasViewController, context: Context) {
        uiViewController.isHoverMode = isHoverMode
        uiViewController.allowHardwareKeyboardFocus = allowHardwareKeyboardFocus
        uiViewController.onCanvasInteraction = onCanvasInteraction
        uiViewController.onToggleKeyboard = onToggleKeyboard
        uiViewController.syncPreferences(hostStore.preferences)
        uiViewController.syncKeyboardOcclusionHeight(keyboardOcclusionHeight)
        // Fit the requested display under the veil, skipping a temporary physical display on reconnect.
        if client.connectionState.isConnected && (!client.isAdaptingDisplay || client.videoMatchesExpectedAspect) {
            uiViewController.updateVideoDimensions(client.videoDimensions)
        }
        uiViewController.syncImageLayers()
        uiViewController.syncPictureInPictureState(isConnected: client.connectionState.isConnected)
        uiViewController.syncPreferredZoomForActiveHost()
    }

    static func dismantleUIViewController(_ uiViewController: RemoteCanvasViewController, coordinator: ()) {
        uiViewController.stopPictureInPictureIfActive()
    }
}

// MARK: - Zero-Waste Full-Screen Canvas ViewController

@MainActor
final class RemoteCanvasViewController: UIViewController {
    private let client: RemoteClient
    private let zoomController: RemoteCanvasZoomController
    private let surfaceView: RemoteCanvasSurfaceView
    private var pipController: AVPictureInPictureController?
    private var pipPossibleObservation: NSKeyValueObservation?
    private var lastConnectedForPiP: Bool = false
    private var attachedMice: [GCMouse] = []
    private var pressedMouseButtons: Set<RemoteMouseButton> = []
    private var pressedHardwareKeys: [String: HardwareKeyMapper.MappedKey] = [:]
    private var isMouseObserving: Bool = false
    private var isLifecycleObserving: Bool = false
    private var pendingFocusRetryTask: Task<Void, Never>?

    var allowHardwareKeyboardFocus: Bool = true {
        didSet {
            if allowHardwareKeyboardFocus {
                if !oldValue || !isFirstResponder {
                    restoreHardwareKeyboardFocusIfNeeded()
                }
            } else if oldValue {
                pendingFocusRetryTask?.cancel()
                pendingFocusRetryTask = nil
                releaseStuckHardwareKeys()
                if isFirstResponder {
                    resignFirstResponder()
                }
            }
        }
    }

    private var hasConnectedHardwareMouse: Bool {
        GCMouse.current != nil || !GCMouse.mice().isEmpty
    }

    var isHoverMode: Bool = false {
        didSet {
            if oldValue != isHoverMode {
                surfaceView.isHoverMode = isHoverMode
                setNeedsUpdateOfHomeIndicatorAutoHidden()
                setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
            }
        }
    }

    var onCanvasInteraction: (() -> Void)? {
        didSet {
            surfaceView.onCanvasInteraction = onCanvasInteraction
        }
    }

    var onToggleKeyboard: (() -> Void)? {
        didSet {
            surfaceView.onToggleKeyboard = onToggleKeyboard
        }
    }

    init(client: RemoteClient, zoomController: RemoteCanvasZoomController) {
        self.client = client
        self.zoomController = zoomController
        self.surfaceView = RemoteCanvasSurfaceView(client: client, zoomController: zoomController)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // ZERO wasted pixels, ZERO system edge hijacking, ZERO 3-finger Undo/Copy/Paste HUD!
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    override var canBecomeFirstResponder: Bool { true }
    override var prefersPointerLocked: Bool { hasConnectedHardwareMouse && client.connectionState.isConnected }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func loadView() {
        view = surfaceView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        attachPiPAudioSessionCallback()
        if client.isAudioSessionReadyForPiP {
            configurePictureInPicture()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        PointerLockCoordinator.shared.deferAllSystemEdgeGestures = true
        attachPiPAudioSessionCallback()
        startLifecycleObservers()
        restoreHardwareKeyboardFocusIfNeeded()
        surfaceView.attachClientCallbacks()
        client.cancelCanvasInput = { [weak self] in
            self?.surfaceView.cancelInput()
            self?.releaseStuckMouseButtons()
        }
        startHardwareMousePassthrough()
        syncPictureInPictureState(isConnected: client.connectionState.isConnected)
        if let pipController, pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pendingFocusRetryTask?.cancel()
        pendingFocusRetryTask = nil
        stopLifecycleObservers()
        PointerLockCoordinator.shared.deferAllSystemEdgeGestures = false
        stopHardwareMousePassthrough()
        releaseStuckHardwareKeys()
        surfaceView.cancelInput()
        if isFirstResponder {
            resignFirstResponder()
        }
    }

    func syncPreferences(_ prefs: UserPreferences) {
        surfaceView.syncPreferences(prefs)
    }

    func syncKeyboardOcclusionHeight(_ height: CGFloat) {
        surfaceView.setKeyboardOcclusionHeight(height)
    }

    func updateVideoDimensions(_ dims: CGSize) {
        surfaceView.updateVideoDimensions(dims)
    }

    func syncImageLayers() {
        surfaceView.syncImageLayers()
    }

    func syncPreferredZoomForActiveHost() {
        surfaceView.restorePreferredZoomIfNeeded()
    }

    func syncPictureInPictureState(isConnected: Bool) {
        updatePointerLockState(isConnected: isConnected)

        if !isConnected {
            releaseStuckHardwareKeys()
            releaseStuckMouseButtons()
        }

        let connectionTransitioned = (lastConnectedForPiP != isConnected)
        lastConnectedForPiP = isConnected

        if isConnected {
            if client.isAudioSessionReadyForPiP {
                if pipController == nil {
                    configurePictureInPicture()
                }
            } else {
                client.preparePiPAudioSession()
            }
        }

        guard let pipController else { return }
        if pipController.canStartPictureInPictureAutomaticallyFromInline != isConnected {
            pipController.canStartPictureInPictureAutomaticallyFromInline = isConnected
        }
        if isConnected {
            if connectionTransitioned {
                pipController.invalidatePlaybackState()
            }
        } else if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        }
    }

    private func attachPiPAudioSessionCallback() {
        client.onPiPAudioSessionActivated = { [weak self] in
            guard let self else { return }
            if self.pipController == nil {
                self.configurePictureInPicture()
            }
            if let pip = self.pipController {
                let connected = self.client.connectionState.isConnected
                pip.canStartPictureInPictureAutomaticallyFromInline = connected
                if connected {
                    pip.invalidatePlaybackState()
                }
            }
        }
    }

    func stopPictureInPictureIfActive() {
        pendingFocusRetryTask?.cancel()
        pendingFocusRetryTask = nil
        stopLifecycleObservers()
        PointerLockCoordinator.shared.deferAllSystemEdgeGestures = false
        stopHardwareMousePassthrough()
        releaseStuckHardwareKeys()
        surfaceView.cancelInput()
        if isFirstResponder {
            resignFirstResponder()
        }
        client.onPiPAudioSessionActivated = nil
        surfaceView.detachClientCallbacks()
        pipPossibleObservation?.invalidate()
        pipPossibleObservation = nil
        pipController?.canStartPictureInPictureAutomaticallyFromInline = false
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        }
    }

    // MARK: - Lifecycle & Hardware Bluetooth Keyboard Focus Recovery

    private func startLifecycleObservers() {
        guard !isLifecycleObserving else { return }
        isLifecycleObserving = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSoftwareKeyboardDidHide),
            name: UIResponder.keyboardDidHideNotification,
            object: nil
        )
    }

    private func stopLifecycleObservers() {
        guard isLifecycleObserving else { return }
        isLifecycleObserving = false
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardDidHideNotification, object: nil)
    }

    @objc private func handleAppDidBecomeActive() {
        restoreHardwareKeyboardFocusIfNeeded()
        updatePointerLockState()
        if let pipController, pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        }
        // Reconcile stuck `isPiPActive` when user bounces back mid-PiP transition and iOS aborts without firing DidStop.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self else { return }
            if self.pipController?.isPictureInPictureActive != true && self.client.isPiPActive {
                self.client.setPiPMode(false)
            }
        }
    }

    @objc private func handleSoftwareKeyboardDidHide() {
        restoreHardwareKeyboardFocusIfNeeded()
    }

    private func restoreHardwareKeyboardFocusIfNeeded() {
        guard allowHardwareKeyboardFocus, view.window != nil else { return }

        // SwiftUI sheets are presented on the root PointerLockHostingController, not this child VC.
        if let rootPresented = view.window?.rootViewController?.presentedViewController {
            if rootPresented.isBeingDismissed {
                scheduleFocusRetry()
            }
            return
        }

        if !isFirstResponder {
            let acquired = becomeFirstResponder()
            if !acquired {
                scheduleFocusRetry()
            }
        }
    }

    private func scheduleFocusRetry() {
        pendingFocusRetryTask?.cancel()
        pendingFocusRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            guard self.allowHardwareKeyboardFocus,
                  self.view.window != nil,
                  self.view.window?.rootViewController?.presentedViewController == nil,
                  !self.isFirstResponder else { return }
            _ = self.becomeFirstResponder()
        }
    }

    // MARK: - Native Hardware Bluetooth Mouse Passthrough (`GameController.GCMouse` + Real `UIPointerLockState`)

    private func startHardwareMousePassthrough() {
        if !isMouseObserving {
            isMouseObserving = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleMouseDidConnect(_:)),
                name: .GCMouseDidConnect,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleMouseDidDisconnect(_:)),
                name: .GCMouseDidDisconnect,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleMouseDidBecomeCurrent(_:)),
                name: .GCMouseDidBecomeCurrent,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handlePointerLockStateDidChange(_:)),
                name: UIPointerLockState.didChangeNotification,
                object: nil
            )
        }
        if let current = GCMouse.current {
            attachHardwareMouse(current)
        }
        for mouse in GCMouse.mice() {
            attachHardwareMouse(mouse)
        }
        updatePointerLockState()
    }

    private func stopHardwareMousePassthrough() {
        if isMouseObserving {
            NotificationCenter.default.removeObserver(self, name: .GCMouseDidConnect, object: nil)
            NotificationCenter.default.removeObserver(self, name: .GCMouseDidDisconnect, object: nil)
            NotificationCenter.default.removeObserver(self, name: .GCMouseDidBecomeCurrent, object: nil)
            NotificationCenter.default.removeObserver(self, name: UIPointerLockState.didChangeNotification, object: nil)
            isMouseObserving = false
        }
        for mouse in attachedMice {
            detachHandlers(from: mouse)
        }
        attachedMice.removeAll()
        releaseStuckMouseButtons()
        PointerLockCoordinator.shared.prefersPointerLocked = false
        setNeedsUpdateOfPrefersPointerLocked()
        surfaceView.isPointerLockedActive = false
    }

    @objc private func handleMouseDidConnect(_ notification: Notification) {
        if let mouse = notification.object as? GCMouse {
            attachHardwareMouse(mouse)
        } else {
            for mouse in GCMouse.mice() {
                attachHardwareMouse(mouse)
            }
        }
        updatePointerLockState()
    }

    @objc private func handleMouseDidBecomeCurrent(_ notification: Notification) {
        if let mouse = notification.object as? GCMouse {
            attachHardwareMouse(mouse)
        } else if let current = GCMouse.current {
            attachHardwareMouse(current)
        }
        updatePointerLockState()
    }

    @objc private func handleMouseDidDisconnect(_ notification: Notification) {
        if let mouse = notification.object as? GCMouse {
            detachHandlers(from: mouse)
            attachedMice.removeAll { $0 === mouse }
        }
        releaseStuckMouseButtons()
        updatePointerLockState()
    }

    @objc private func handlePointerLockStateDidChange(_ notification: Notification) {
        syncActualPointerLockState()
    }

    private func updatePointerLockState(isConnected: Bool? = nil) {
        let connected = isConnected ?? client.connectionState.isConnected
        PointerLockCoordinator.shared.prefersPointerLocked = hasConnectedHardwareMouse && connected
        setNeedsUpdateOfPrefersPointerLocked()
        syncActualPointerLockState()
    }

    /// Reads the REAL OS pointer-lock state (`windowScene.pointerLockState?.isLocked`) — never assumes lock succeeded!
    private func syncActualPointerLockState() {
        let isActuallyLocked = view.window?.windowScene?.pointerLockState?.isLocked == true
        surfaceView.isPointerLockedActive = isActuallyLocked
        surfaceView.hasConnectedHardwareMouse = hasConnectedHardwareMouse
    }

    private func attachHardwareMouse(_ mouse: GCMouse) {
        guard !attachedMice.contains(where: { $0 === mouse }),
              let input = mouse.mouseInput else { return }

        mouse.handlerQueue = .main
        attachedMice.append(mouse)
        client.diagnosticLog.recordMilestone(
            "mouse",
            "connected locked=\(view.window?.windowScene?.pointerLockState?.isLocked == true)"
        )

        input.mouseMovedHandler = { [weak self] _, deltaX, deltaY in
            MainActor.assumeIsolated {
                self?.handleHardwareMouseMove(deltaX: deltaX, deltaY: deltaY)
            }
        }

        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated {
                self?.handleHardwareMouseButton(.left, pressed: pressed)
            }
        }

        input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated {
                self?.handleHardwareMouseButton(.right, pressed: pressed)
            }
        }

        input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            MainActor.assumeIsolated {
                self?.handleHardwareMouseButton(.middle, pressed: pressed)
            }
        }

        input.scroll.valueChangedHandler = { [weak self] _, xValue, yValue in
            MainActor.assumeIsolated {
                self?.handleHardwareMouseScroll(xValue: xValue, yValue: yValue)
            }
        }
    }

    private func detachHandlers(from mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }
        input.mouseMovedHandler = nil
        input.leftButton.pressedChangedHandler = nil
        input.rightButton?.pressedChangedHandler = nil
        input.middleButton?.pressedChangedHandler = nil
        input.scroll.valueChangedHandler = nil
    }

    private func releaseStuckMouseButtons() {
        guard !pressedMouseButtons.isEmpty else { return }
        let nx = client.cursorState.x
        let ny = client.cursorState.y
        for button in pressedMouseButtons {
            client.sendMouseUp(nx: nx, ny: ny, button: button)
        }
        pressedMouseButtons.removeAll()
        surfaceView.isHardwareMouseButtonDown = false
    }

    nonisolated static func shouldYieldHardwareMouseMove(
        isPointerLocked: Bool,
        hasPressedHardwareButtons: Bool,
        hasActiveIndirectPointerTouch: Bool,
        isIndirectHoverRecent: Bool,
        isIndirectPointerTouchRecent: Bool
    ) -> Bool {
        guard !isPointerLocked else { return false }
        if hasActiveIndirectPointerTouch { return true }
        // While a GCMouse button is held (e.g. iPhone AssistiveTouch drag), GCMouse owns movement.
        if hasPressedHardwareButtons { return false }
        return isIndirectHoverRecent || isIndirectPointerTouchRecent
    }

    nonisolated static func shouldYieldHardwareMouseButtonDown(
        button: RemoteMouseButton,
        isPointerLocked: Bool,
        isIndirectPointerTouchActiveOrRecent: Bool
    ) -> Bool {
        guard !isPointerLocked, button != .middle else { return false }
        // Only yield when real indirect-pointer/buttonMask touches are handling clicks & drags.
        // UIHoverGestureRecognizer alone (e.g. iPhone AssistiveTouch) must NEVER block GCMouse buttons.
        return isIndirectPointerTouchActiveOrRecent
    }

    nonisolated static func isAssistiveTouchPointerPress(
        hasConnectedHardwareMouse: Bool,
        isPointerLocked: Bool,
        touchType: UITouch.TouchType,
        buttonMaskRawValue: Int,
        activeTouchCount: Int,
        touchLocation: CGPoint,
        touchMajorRadius: CGFloat,
        lastHoverLocation: CGPoint?
    ) -> Bool {
        guard !isPointerLocked else { return false }
        if touchType == .indirectPointer || buttonMaskRawValue != 0 {
            return true
        }
        // iPhone AssistiveTouch translates unlocked Bluetooth mouse clicks/drags into a single
        // `.direct` UITouch with empty buttonMask, zero capacitive majorRadius, and/or exact
        // spatial match with the last UIHoverGestureRecognizer pointer location.
        guard hasConnectedHardwareMouse, touchType == .direct, activeTouchCount == 1 else {
            return false
        }
        if touchMajorRadius <= 0.5 {
            return true
        }
        if let hover = lastHoverLocation,
           hypot(touchLocation.x - hover.x, touchLocation.y - hover.y) <= 20.0 {
            return true
        }
        return false
    }

    private func handleHardwareMouseMove(deltaX: Float, deltaY: Float) {
        guard client.connectionState.isConnected else { return }
        guard deltaX != 0 || deltaY != 0 else { return }
        if Self.shouldYieldHardwareMouseMove(
            isPointerLocked: surfaceView.isPointerLockedActive,
            hasPressedHardwareButtons: !pressedMouseButtons.isEmpty,
            hasActiveIndirectPointerTouch: surfaceView.hasActiveIndirectPointerTouch,
            isIndirectHoverRecent: surfaceView.isIndirectHoverRecentlyActive,
            isIndirectPointerTouchRecent: surfaceView.isIndirectPointerTouchRecentlyActive
        ) {
            return
        }

        surfaceView.lastHardwareMouseMoveTime = CACurrentMediaTime()
        let sensitivity = client.hostStore.preferences.trackpadSensitivity
        let dims = surfaceView.currentVideoDimensions
        let logicalW = max(Double(dims.width) * 0.5, 960.0)
        let logicalH = max(Double(dims.height) * 0.5, 600.0)

        // GCMouse +Y is up -> invert to screen Y-down while preserving 1:1 isotropic pointer movement.
        let nx = min(max(client.cursorState.x + (Double(deltaX) * sensitivity) / logicalW, 0.0), 1.0)
        let ny = min(max(client.cursorState.y + (-Double(deltaY) * sensitivity) / logicalH, 0.0), 1.0)
        client.sendMouseMove(nx: nx, ny: ny)
    }

    private func handleHardwareMouseButton(_ button: RemoteMouseButton, pressed: Bool) {
        guard client.connectionState.isConnected else { return }
        let nx = client.cursorState.x
        let ny = client.cursorState.y
        if pressed {
            let yielded = Self.shouldYieldHardwareMouseButtonDown(
                button: button,
                isPointerLocked: surfaceView.isPointerLockedActive,
                isIndirectPointerTouchActiveOrRecent: surfaceView.isIndirectPointerTouchActiveOrRecent
            )
            guard !yielded else {
                return
            }
            guard !client.isObserveOnly else { return }
            surfaceView.cancelInput()
            client.cancelTrackpadInput?()
            onCanvasInteraction?()
            pressedMouseButtons.insert(button)
            surfaceView.isHardwareMouseButtonDown = true
            client.sendMouseDown(nx: nx, ny: ny, button: button)
        } else {
            // Always release a held hardware button even if indirect state changed mid-drag;
            // ignore releases for buttons that were yielded to indirectPointer or observe-only.
            guard pressedMouseButtons.remove(button) != nil else { return }
            surfaceView.isHardwareMouseButtonDown = !pressedMouseButtons.isEmpty
            client.sendMouseUp(nx: nx, ny: ny, button: button)
        }
    }

    private func handleHardwareMouseScroll(xValue: Float, yValue: Float) {
        guard client.connectionState.isConnected else { return }
        guard abs(xValue) > 0.001 || abs(yValue) > 0.001 else { return }
        if !surfaceView.isPointerLockedActive && surfaceView.isIndirectScrollRecentlyActive {
            return
        }

        let sign: Double = client.hostStore.preferences.naturalScroll ? 1.0 : -1.0
        let gain: Double = 28.0
        let nx = client.cursorState.x
        let ny = client.cursorState.y
        client.sendScroll(
            nx: nx,
            ny: ny,
            dx: Double(xValue) * gain * sign,
            dy: Double(yValue) * gain * sign
        )
    }

    private func configurePictureInPicture() {
        guard pipController == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: surfaceView.displayLayerForPiP,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.requiresLinearPlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = client.connectionState.isConnected
        controller.invalidatePlaybackState()
        pipController = controller

        // Re-apply automatic inline PiP once iOS activates AVAudioSession and flips `isPictureInPicturePossible` -> true.
        pipPossibleObservation?.invalidate()
        pipPossibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] pip, _ in
            let isPossible = pip.isPictureInPicturePossible
            Task { @MainActor [weak self] in
                guard let self, isPossible, let activePiP = self.pipController else { return }
                let connected = self.client.connectionState.isConnected
                activePiP.canStartPictureInPictureAutomaticallyFromInline = connected
                if connected {
                    activePiP.invalidatePlaybackState()
                }
            }
        }

        surfaceView.onVideoFrameReadyForPiP = { [weak self] in
            self?.pipController?.invalidatePlaybackState()
        }
    }

    // MARK: - Hardware Bluetooth Keyboard Pass-Through (`UIKey` -> Protocol)

    private func releaseStuckHardwareKeys() {
        guard !pressedHardwareKeys.isEmpty else { return }
        let keys = Array(pressedHardwareKeys.values)
        pressedHardwareKeys.removeAll()
        for mapped in keys {
            client.sendKeyUp(key: mapped.key, code: mapped.code, modifiers: mapped.modifiers)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard allowHardwareKeyboardFocus else {
            super.pressesBegan(presses, with: event)
            return
        }
        var handled = false
        for press in presses {
            guard let uiKey = press.key,
                  let mapped = HardwareKeyMapper.map(uiKey) else { continue }
            if !client.isObserveOnly {
                pressedHardwareKeys[mapped.code] = mapped
                client.sendKeyDown(key: mapped.key, code: mapped.code, modifiers: mapped.modifiers)
            }
            handled = true
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let uiKey = press.key,
                  let mapped = HardwareKeyMapper.map(uiKey) else { continue }
            let wasTracked = pressedHardwareKeys.removeValue(forKey: mapped.code) != nil
            if allowHardwareKeyboardFocus || wasTracked {
                client.sendKeyUp(key: mapped.key, code: mapped.code, modifiers: mapped.modifiers)
                handled = true
            }
        }
        if !handled {
            super.pressesEnded(presses, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        pressesEnded(presses, with: event)
    }
}

// MARK: - Native System Picture-in-Picture (`AVPictureInPictureController`)

extension RemoteCanvasViewController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            self?.client.setPiPMode(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if UIApplication.shared.applicationState == .active {
                self.pipController?.stopPictureInPicture()
            } else {
                self.client.setPiPMode(true)
            }
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.client.setPiPMode(false)
            let renderer = self.surfaceView.displayLayerForPiP.sampleBufferRenderer
            if renderer.requiresFlushToResumeDecoding || renderer.status == .failed {
                self.surfaceView.flushVideoRenderer()
                self.client.sendAction(.requestKeyframe)
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.client.setPiPMode(false)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

extension RemoteCanvasViewController: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        // Live remote desktop stream — always playing.
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        // Never trigger Mac virtual display resize from PiP window transitions.
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

// MARK: - Thread-Safe Direct `decodeQueue -> AVSampleBufferVideoRenderer` Bridge (Zero Main-Thread Hop)

private final class DirectVideoEnqueueBridge: @unchecked Sendable {
    let renderer: AVSampleBufferVideoRenderer
    private let stateLock = OSAllocatedUnfairLock(initialState: (hasValidFrame: false, lastEncoding: BinaryFrameEncoding.h264AnnexB))

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
    }

    var hasValidFrame: Bool {
        stateLock.withLock { $0.hasValidFrame }
    }

    var lastEncoding: BinaryFrameEncoding {
        stateLock.withLock { $0.lastEncoding }
    }

    func markInvalid() {
        stateLock.withLock { $0.hasValidFrame = false }
    }

    func enqueueDirect(
        _ sampleBuffer: CMSampleBuffer,
        header: BinaryFrameHeader,
        onFirstValidKeyframe: @escaping @Sendable () -> Void,
        onDecodeFailure: @escaping @Sendable (BinaryFrameEncoding) -> Void
    ) -> Bool {
        stateLock.withLock { $0.lastEncoding = header.encoding }

        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            markInvalid()
            onDecodeFailure(header.encoding)
            return false
        }

        renderer.enqueue(sampleBuffer)

        if renderer.status == .failed || renderer.error != nil {
            markInvalid()
            onDecodeFailure(header.encoding)
            return false
        }

        if header.isKeyframe {
            let becameValid = stateLock.withLock { state -> Bool in
                let was = state.hasValidFrame
                state.hasValidFrame = true
                return !was
            }
            if becameValid {
                onFirstValidKeyframe()
            }
            return true
        }

        return stateLock.withLock { $0.hasValidFrame }
    }
}

// MARK: - Shared UIKit Touch Surface Controller (Single Source of Truth for Full-Screen Canvas & Half-Fold Trackpad)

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
    var directLocationMapper: ((CGPoint) -> CGPoint?)? {
        didSet {
            engine.directLocationMapper = directLocationMapper
        }
    }

    init(client: RemoteClient, view: UIView, allowsDirectTouch: Bool = false) {
        self.client = client
        self.hostView = view
        self.allowsDirectTouch = allowsDirectTouch
        super.init()

        holdRecognizer.addTarget(self, action: #selector(handleHoldDrag(_:)))
        holdRecognizer.minimumPressDuration = 0.36
        holdRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        holdRecognizer.cancelsTouchesInView = false
        holdRecognizer.delaysTouchesEnded = false
        view.addGestureRecognizer(holdRecognizer)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        syncPreferences(client.hostStore.preferences)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        displayLink?.invalidate()
    }

    func updateSurfaceSize(_ size: CGSize) {
        engine.surfaceSize = size
    }

    func updateCanvasZoomed(_ zoomed: Bool) {
        engine.isCanvasZoomed = zoomed
    }

    func syncPreferences(_ prefs: UserPreferences) {
        engine.applyPreferences(prefs)
        let effectiveMode: TouchInputMode = allowsDirectTouch ? prefs.touchInputMode : .trackpad
        engine.touchInputMode = effectiveMode
        holdRecognizer.minimumPressDuration = (effectiveMode == .direct) ? 0.38 : 0.36
    }

    func syncCursor(_ state: CursorState) {
        guard !engine.isDragging else { return }
        engine.syncRemoteCursor(nx: state.x, ny: state.y)
    }

    func handleTouchesBegan(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch>) {
        guard !touches.isEmpty else { return }
        syncPreferences(client.hostStore.preferences)
        engine.isCanvasZoomed = client.isCanvasZoomed
        HapticFeedback.prepare()
        syncCursor(client.cursorState)
        onActiveTouchCentroid?(centroid(of: allActiveTouches))
        dispatch(engine.touchesBegan(makeSamples(from: touches)))
        updateDisplayLink()
    }

    func handleTouchesMoved(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch>) {
        guard !touches.isEmpty else { return }
        onActiveTouchCentroid?(centroid(of: allActiveTouches))
        dispatch(engine.touchesMoved(makeSamples(from: touches)))
    }

    func handleTouchesEnded(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch>) {
        guard !touches.isEmpty else { return }
        onActiveTouchCentroid?(centroid(of: allActiveTouches))
        dispatch(engine.touchesEnded(makeSamples(from: touches)))
        updateDisplayLink()
    }

    func handleTouchesCancelled(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch> = []) {
        onActiveTouchCentroid?(centroid(of: allActiveTouches))
        dispatch(engine.touchesCancelled(makeSamples(from: touches)))
        updateDisplayLink()
    }

    func cancelInput() {
        onActiveTouchCentroid?(nil)
        dispatch(engine.touchesCancelled([]))
        stopDisplayLink()
    }

    func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleWillResignActive() {
        cancelInput()
    }

    @objc private func handleHoldDrag(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, client.connectionState.isConnected, !client.isObserveOnly else { return }
        dispatch(engine.beginHoldDrag())
    }

    private func makeSamples(from touches: Set<UITouch>) -> [TouchSample] {
        guard let hostView else { return [] }
        return touches.map { touch in
            TouchSample(
                id: ObjectIdentifier(touch).hashValue,
                location: touch.location(in: hostView),
                timestamp: touch.timestamp
            )
        }
    }

    private func centroid(of touches: Set<UITouch>) -> CGPoint? {
        guard let hostView else { return nil }
        let active = touches.filter { $0.phase != .ended && $0.phase != .cancelled }
        guard !active.isEmpty else { return nil }
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        for t in active {
            let loc = t.location(in: hostView)
            sx += loc.x
            sy += loc.y
        }
        return CGPoint(x: sx / CGFloat(active.count), y: sy / CGFloat(active.count))
    }

    private(set) var isDispatchingDirectTouch: Bool = false

    private func dispatch(_ actions: [GestureAction]) {
        let wasDirect = isDispatchingDirectTouch
        if allowsDirectTouch && engine.touchInputMode == .direct {
            isDispatchingDirectTouch = true
        }
        defer { isDispatchingDirectTouch = wasDirect }
        for action in actions {
            switch action {
            case .toggleKeyboard:
                onToggleKeyboard?()
            case .canvasPinch(let scaleDelta, let center):
                if let onPinch {
                    onPinch(scaleDelta, center)
                } else {
                    client.dispatchGestureAction(action)
                }
            case .canvasPan(let dx, let dy):
                if let onPan {
                    onPan(dx, dy)
                } else {
                    client.dispatchGestureAction(action)
                }
            default:
                client.dispatchGestureAction(action)
            }
        }
    }

    private func updateDisplayLink() {
        if engine.isMomentumActive {
            if displayLink == nil {
                lastDisplayLinkTimestamp = CACurrentMediaTime()
                let link = CADisplayLink(target: self, selector: #selector(handleMomentumTick(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            stopDisplayLink()
        }
    }

    @objc private func handleMomentumTick(_ link: CADisplayLink) {
        let dt = link.timestamp - lastDisplayLinkTimestamp
        lastDisplayLinkTimestamp = link.timestamp
        dispatch(engine.tickMomentum(dt: min(max(dt, 0.004), 0.05)))
        if !engine.isMomentumActive {
            stopDisplayLink()
        }
    }
}

// MARK: - Core Animation Video + Crisp Tile + Zero-COW Micro-Dirty Patch Layers + 120Hz Cursor Surface

@MainActor
private final class RemoteCanvasSurfaceView: UIView {
    private let client: RemoteClient
    private let zoomController: RemoteCanvasZoomController
    private var touchController: MacTouchSurfaceController!

    // Layer hierarchy inside `contentLayer` (pixel-exact alignment at any zoom level)
    private let contentLayer = CALayer()
    private let videoLayer = AVSampleBufferDisplayLayer()
    private let crispTileLayer = CALayer()
    private let zoomedCrispLayer = CALayer()
    private let crispPatchContainerLayer = CALayer()
    private let cursorLayer = CALayer()
    private let rippleContainerLayer = CALayer()

    private lazy var videoEnqueueBridge = DirectVideoEnqueueBridge(renderer: videoLayer.sampleBufferRenderer)
    private var activeCrispPatches: [(layer: CALayer, normalizedRect: CGRect)] = []
    private weak var lastRenderedCrispImage: CGImage?
    private var crispTilePixelWidth: Int = 0
    private var zoomedCrispPixelWidth: Int = 0
    private var lastPatchOverflowRefreshTime: CFTimeInterval = 0
    private var zoomedCrispNormalizedRect: CGRect?
    private var zoomPersistWorkItem: DispatchWorkItem?
    private var restoredZoomHostID: UUID?

    private var videoDimensions: CGSize = CGSize(width: 1920, height: 1200)
    private var zoomScale: CGFloat = 1.0
    private var panOffset: CGPoint = .zero
    private var keyboardOcclusionHeight: CGFloat = 0
    private var preKeyboardPanOffset: CGPoint?
    private var lastLayoutBoundsSize: CGSize = .zero
    private var lastLayoutVideoDimensions: CGSize = .zero
    private var currentCursorShape: CursorShape = .arrow
    private var lastCursorState: CursorState = CursorState()

    // Zero-black-flash video health tracking
    private var decodeFailureObserver: NSObjectProtocol?

    private var viewportThrottleWorkItem: DispatchWorkItem?
    private var lastViewportSentTime: CFTimeInterval = 0
    private var lastReportedViewport: ViewportRect?
    private var activeIndirectPointerTouch: UITouch?
    private var activeIndirectPointerButton: RemoteMouseButton = .left
    private var lastIndirectScrollTranslation: CGPoint = .zero
    private var lastIndirectHoverTime: CFTimeInterval = 0
    private var lastIndirectHoverLocation: CGPoint? = nil
    private var lastIndirectScrollTime: CFTimeInterval = 0
    private var lastIndirectPointerTouchTime: CFTimeInterval = 0
    var hasConnectedHardwareMouse: Bool = false

    var isHoverMode: Bool = false {
        didSet {
            if oldValue != isHoverMode {
                syncDirectTouchCursorVisibility()
            }
        }
    }
    private var prefersDirectTouchMode: Bool = false
    private var hideCursorForDirectTouch: Bool {
        !isHoverMode && prefersDirectTouchMode
    }
    var isPointerLockedActive: Bool = false
    var isHardwareMouseButtonDown: Bool = false
    var lastHardwareMouseMoveTime: CFTimeInterval = 0
    var onCanvasInteraction: (() -> Void)?
    var onToggleKeyboard: (() -> Void)?
    var onVideoFrameReadyForPiP: (() -> Void)?

    /// Always non-hidden `AVSampleBufferDisplayLayer` backing native iOS Picture-in-Picture.
    var displayLayerForPiP: AVSampleBufferDisplayLayer { videoLayer }
    var currentVideoDimensions: CGSize { videoDimensions }
    var hasActiveIndirectPointerTouch: Bool { activeIndirectPointerTouch != nil }
    var isIndirectHoverRecentlyActive: Bool {
        (CACurrentMediaTime() - lastIndirectHoverTime) < 1.0
    }
    var isIndirectScrollRecentlyActive: Bool {
        (CACurrentMediaTime() - lastIndirectScrollTime) < 1.0
    }
    var isIndirectPointerTouchRecentlyActive: Bool {
        (CACurrentMediaTime() - lastIndirectPointerTouchTime) < 1.0
    }
    var isIndirectPointerTouchActiveOrRecent: Bool {
        activeIndirectPointerTouch != nil || isIndirectPointerTouchRecentlyActive
    }

    init(client: RemoteClient, zoomController: RemoteCanvasZoomController) {
        self.client = client
        self.zoomController = zoomController
        super.init(frame: .zero)

        backgroundColor = .black
        isMultipleTouchEnabled = true
        clipsToBounds = true

        setupLayers()
        setupDecodeFailureObserver()
        setupGestureEngine()
        setupIndirectHoverFallback()
        bindZoomController()
        attachClientCallbacks()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = decodeFailureObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    private func setupLayers() {
        contentLayer.anchorPoint = CGPoint(x: 0, y: 0)
        contentLayer.masksToBounds = true
        contentLayer.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(contentLayer)

        videoLayer.videoGravity = .resize
        videoLayer.isOpaque = true
        videoLayer.backgroundColor = UIColor.black.cgColor
        videoLayer.preventsDisplaySleepDuringVideoPlayback = true
        configureRunningControlTimebase()
        contentLayer.addSublayer(videoLayer)

        crispTileLayer.contentsGravity = .resize
        crispTileLayer.magnificationFilter = .linear
        crispTileLayer.minificationFilter = .linear
        crispTileLayer.isHidden = true
        contentLayer.addSublayer(crispTileLayer)

        zoomedCrispLayer.contentsGravity = .resize
        zoomedCrispLayer.magnificationFilter = .linear
        zoomedCrispLayer.minificationFilter = .linear
        zoomedCrispLayer.isHidden = true
        contentLayer.addSublayer(zoomedCrispLayer)

        crispPatchContainerLayer.backgroundColor = UIColor.clear.cgColor
        crispPatchContainerLayer.masksToBounds = true
        crispPatchContainerLayer.isHidden = true
        contentLayer.addSublayer(crispPatchContainerLayer)

        rippleContainerLayer.backgroundColor = UIColor.clear.cgColor
        contentLayer.addSublayer(rippleContainerLayer)

        applyCursorShape(.arrow)
        cursorLayer.zPosition = 20
        contentLayer.addSublayer(cursorLayer)
    }

    private func configureRunningControlTimebase() {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase
        )
        if status == noErr, let tb = timebase {
            CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(tb, rate: 1.0)
            videoLayer.controlTimebase = tb
        }
    }

    private func keepControlTimebaseRunning() {
        if let tb = videoLayer.controlTimebase {
            CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(tb, rate: 1.0)
        } else {
            configureRunningControlTimebase()
        }
    }

    private func setupDecodeFailureObserver() {
        decodeFailureObserver = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.didFailToDecodeNotification,
            object: videoLayer.sampleBufferRenderer,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleVideoDecodeFailure(encoding: self.videoEnqueueBridge.lastEncoding)
            }
        }
    }

    private func setupGestureEngine() {
        let controller = MacTouchSurfaceController(client: client, view: self, allowsDirectTouch: true)
        controller.directLocationMapper = { [weak self] viewPoint in
            guard let self, let (nx, ny) = self.normalizedPoint(for: viewPoint) else { return nil }
            return CGPoint(x: nx, y: ny)
        }
        controller.onPan = { [weak self] dx, dy in
            self?.applyPan(dx: dx, dy: dy)
        }
        controller.onToggleKeyboard = { [weak self] in
            self?.onToggleKeyboard?()
        }
        touchController = controller
        client.cancelCanvasInput = { [weak self] in
            self?.cancelInput()
        }
    }

    func cancelInput() {
        touchController?.cancelInput()
        if activeIndirectPointerTouch != nil {
            if client.connectionState.isConnected {
                client.sendMouseUp(
                    nx: client.cursorState.x,
                    ny: client.cursorState.y,
                    button: activeIndirectPointerButton
                )
            }
            activeIndirectPointerTouch = nil
        }
    }

    private func setupIndirectHoverFallback() {
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleIndirectHover(_:)))
        addGestureRecognizer(hover)

        // Non-locked hardware scroll wheel / Bluetooth trackpad scroll (allowedTouchTypes = [] never steals finger touches).
        let scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleIndirectScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.allowedTouchTypes = []
        scrollPan.cancelsTouchesInView = false
        addGestureRecognizer(scrollPan)
    }

    private func canvasGeometry(scale: CGFloat? = nil, pan: CGPoint? = nil) -> CanvasGeometry {
        CanvasGeometry(
            boundsSize: bounds.size,
            baseSize: fittedBaseRect().size,
            zoomScale: scale ?? zoomScale,
            panOffset: pan ?? panOffset,
            keyboardOcclusionHeight: keyboardOcclusionHeight
        )
    }

    private func normalizedPoint(for viewPoint: CGPoint) -> (Double, Double)? {
        canvasGeometry().normalizedPoint(for: viewPoint)
    }

    @objc private func handleIndirectHover(_ recognizer: UIHoverGestureRecognizer) {
        guard !isPointerLockedActive,
              !isHardwareMouseButtonDown,
              activeIndirectPointerTouch == nil,
              client.connectionState.isConnected else { return }
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        let viewPoint = recognizer.location(in: self)
        guard let (nx, ny) = normalizedPoint(for: viewPoint) else { return }
        lastIndirectHoverLocation = viewPoint
        lastIndirectHoverTime = CACurrentMediaTime()
        client.sendMouseMove(nx: nx, ny: ny)
    }

    @objc private func handleIndirectScroll(_ recognizer: UIPanGestureRecognizer) {
        guard !isPointerLockedActive, client.connectionState.isConnected else { return }
        let translation = recognizer.translation(in: self)
        switch recognizer.state {
        case .began:
            lastIndirectScrollTime = CACurrentMediaTime()
            lastIndirectScrollTranslation = .zero
        case .changed:
            let rawDX = translation.x - lastIndirectScrollTranslation.x
            let rawDY = translation.y - lastIndirectScrollTranslation.y
            lastIndirectScrollTranslation = translation
            guard abs(rawDX) > 0.01 || abs(rawDY) > 0.01 else { return }
            lastIndirectScrollTime = CACurrentMediaTime()

            let sign: Double = client.hostStore.preferences.naturalScroll ? 1.0 : -1.0
            let gain: Double = 1.65
            let loc = normalizedPoint(for: recognizer.location(in: self))
            let nx = loc?.0 ?? client.cursorState.x
            let ny = loc?.1 ?? client.cursorState.y
            client.sendScroll(
                nx: nx,
                ny: ny,
                dx: Double(rawDX) * gain * sign,
                dy: Double(rawDY) * gain * sign,
                phase: .changed
            )
        case .ended, .cancelled, .failed:
            lastIndirectScrollTranslation = .zero
        default:
            break
        }
    }

    private func bindZoomController() {
        zoomController.onResetZoom = { [weak self] in
            self?.setZoom(scale: 1.0, pan: .zero, animated: true)
        }
    }

    func attachClientCallbacks() {
        let bridge = videoEnqueueBridge
        // A replacement renderer needs its own keyframe before it can accept deltas.
        if !bridge.hasValidFrame && client.hasConfirmedVideoFrame {
            client.reportVideoRendererFailure(encoding: nil)
        }
        let onFirstKeyframe: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                self?.onVideoFrameReadyForPiP?()
            }
        }
        let onDecodeFailure: @Sendable (BinaryFrameEncoding) -> Void = { [weak self] encoding in
            Task { @MainActor [weak self] in
                self?.handleVideoDecodeFailure(encoding: encoding)
            }
        }
        client.setDirectVideoSampleHandler { sampleBuffer, header in
            bridge.enqueueDirect(
                sampleBuffer,
                header: header,
                onFirstValidKeyframe: onFirstKeyframe,
                onDecodeFailure: onDecodeFailure
            )
        }

        client.onFrameImageUpdate = { [weak self] in
            self?.syncImageLayers()
        }

        client.onCrispPatch = { [weak self] patch in
            self?.appendCrispPatch(patch)
        }

        client.onCursorUpdate = { [weak self] state in
            self?.updateCursorLayer(state)
        }

        client.onRequiresDisplayLayerFlush = { [weak self] in
            self?.flushVideoRenderer()
        }

        client.onVisualRipple = { [weak self] nx, ny, isRightClick in
            self?.spawnClickRipple(nx: nx, ny: ny, isRightClick: isRightClick)
        }

        client.onCanvasPinch = { [weak self] scaleDelta, center in
            guard let self else { return }
            let anchor = center ?? contentLayer.convert(cursorLayer.position, to: layer)
            applyPinch(scaleDelta: scaleDelta, center: anchor)
        }

        client.onCanvasPinchEnded = { [weak self] in
            self?.snapMicroZoomBackToRestIfNeeded()
        }

        client.onCanvasPan = { [weak self] dx, dy in
            self?.applyPan(dx: dx, dy: dy)
        }

        syncImageLayers()
        updateCursorLayer(client.cursorState)
    }

    func detachClientCallbacks() {
        viewportThrottleWorkItem?.cancel()
        viewportThrottleWorkItem = nil
        zoomPersistWorkItem?.cancel()
        zoomPersistWorkItem = nil
        client.setDirectVideoSampleHandler(nil)
        client.onFrameImageUpdate = nil
        client.onCrispPatch = nil
        client.onCursorUpdate = nil
        client.onRequiresDisplayLayerFlush = nil
        client.onVisualRipple = nil
        client.onCanvasPinch = nil
        client.onCanvasPinchEnded = nil
        client.isCanvasZoomed = false
        client.onCanvasPan = nil
        client.cancelCanvasInput = nil
    }

    func syncPreferences(_ prefs: UserPreferences) {
        touchController?.syncPreferences(prefs)
        prefersDirectTouchMode = (prefs.touchInputMode == .direct)
        syncDirectTouchCursorVisibility()
    }

    private func syncDirectTouchCursorVisibility() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.isHidden = !lastCursorState.visible || hideCursorForDirectTouch
        CATransaction.commit()
    }

    func updateVideoDimensions(_ dims: CGSize) {
        guard dims.width > 0, dims.height > 0, dims != videoDimensions else { return }
        videoDimensions = dims
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        touchController.updateSurfaceSize(bounds.size)
        if zoomController.viewportSize != bounds.size {
            zoomController.viewportSize = bounds.size
        }

        let scale = window?.screen.scale ?? 3.0
        zoomController.screenScale = scale
        contentLayer.contentsScale = scale
        videoLayer.contentsScale = scale
        crispTileLayer.contentsScale = scale
        zoomedCrispLayer.contentsScale = scale
        cursorLayer.contentsScale = scale

        let geometryChanged = (bounds.size != lastLayoutBoundsSize) || (videoDimensions != lastLayoutVideoDimensions)
        if geometryChanged && bounds.width > 0 && bounds.height > 0 {
            lastLayoutBoundsSize = bounds.size
            lastLayoutVideoDimensions = videoDimensions
            zoomScale = min(max(zoomScale, 1.0), 4.0)
        }

        layoutContentLayer(animated: false)
        restorePreferredZoomIfNeeded()
        scheduleViewportReport(immediate: false)
    }

    func restorePreferredZoomIfNeeded() {
        // The same canvas survives automatic reconnects. Keep its live pan and zoom.
        guard client.connectionState.isConnected else { return }
        guard bounds.width > 0, bounds.height > 0, let host = client.activeHost else { return }
        guard restoredZoomHostID != host.id else { return }
        restoredZoomHostID = host.id
        if let saved = host.preferredZoomScale, saved > 1.05 {
            setZoom(scale: CGFloat(min(max(saved, 1.0), 4.0)), pan: .zero, animated: true, persist: false)
        }
    }

    // MARK: - Zero-Black-Flash Video, Retina Crisp Tile & Zero-COW Micro-Dirty Patch Layers

    private func contentFrame(for normalizedRect: CGRect) -> CGRect? {
        let cw = contentLayer.bounds.width
        let ch = contentLayer.bounds.height
        guard cw > 0, ch > 0 else { return nil }
        return CGRect(
            x: normalizedRect.origin.x * cw,
            y: normalizedRect.origin.y * ch,
            width: normalizedRect.size.width * cw,
            height: normalizedRect.size.height * ch
        )
    }

    private func handleVideoDecodeFailure(encoding: BinaryFrameEncoding) {
        // Flush decode queue WITHOUT removing the last displayed image -> zero black flash!
        videoLayer.sampleBufferRenderer.flush()
        keepControlTimebaseRunning()
        videoEnqueueBridge.markInvalid()
        client.reportVideoRendererFailure(encoding: encoding)
    }

    func flushVideoRenderer() {
        // Keep last displayed frame / crisp tile visible while flushing pipeline (never flash black).
        videoLayer.sampleBufferRenderer.flush()
        keepControlTimebaseRunning()
        videoEnqueueBridge.markInvalid()
    }

    private func appendCrispPatch(_ patch: CrispPatch) {
        guard let patchFrame = contentFrame(for: patch.normalizedRect) else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // A blinking caret can replace the same pixels indefinitely.
        activeCrispPatches.removeAll { existing in
            guard patch.normalizedRect.contains(existing.normalizedRect) else { return false }
            existing.layer.removeFromSuperlayer()
            return true
        }

        let patchLayer = CALayer()
        patchLayer.contents = patch.image
        patchLayer.contentsScale = window?.screen.scale ?? 3.0
        patchLayer.contentsGravity = .resize
        // A patch can include unchanged glyphs. Sample them just like the tile underneath.
        patchLayer.magnificationFilter = crispTileLayer.magnificationFilter
        patchLayer.minificationFilter = crispTileLayer.minificationFilter
        patchLayer.frame = patchFrame

        crispPatchContainerLayer.isHidden = false
        crispPatchContainerLayer.addSublayer(patchLayer)
        activeCrispPatches.append((patchLayer, patch.normalizedRect))

        if activeCrispPatches.count >= 56 {
            let now = CACurrentMediaTime()
            if (now - lastPatchOverflowRefreshTime) >= 0.5, client.connectionState.isConnected {
                lastPatchOverflowRefreshTime = now
                client.requestCrisp(viewport: currentVisibleViewportRect())
            }
        }

        if activeCrispPatches.count > 64 {
            let oldest = activeCrispPatches.removeFirst()
            oldest.layer.removeFromSuperlayer()
        }

        CATransaction.commit()
    }

    private func clearCrispPatches() {
        guard !activeCrispPatches.isEmpty else {
            crispPatchContainerLayer.isHidden = true
            return
        }
        for entry in activeCrispPatches {
            entry.layer.removeFromSuperlayer()
        }
        activeCrispPatches.removeAll()
        crispPatchContainerLayer.isHidden = true
    }

    private func layoutCrispPatches() {
        guard !activeCrispPatches.isEmpty else { return }
        let scale = window?.screen.scale ?? 3.0
        for entry in activeCrispPatches {
            guard let frame = contentFrame(for: entry.normalizedRect) else { return }
            entry.layer.contentsScale = scale
            entry.layer.frame = frame
        }
    }

    func syncImageLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let hasValidVideoFrame = videoEnqueueBridge.hasValidFrame
        if let crisp = client.latestCrispTile {
            if lastRenderedCrispImage !== crisp.image {
                lastRenderedCrispImage = crisp.image
                clearCrispPatches()
            }
            if crisp.isPartialViewport {
                if zoomScale > 1.08 {
                    zoomedCrispLayer.contents = crisp.image
                    zoomedCrispPixelWidth = crisp.image.width
                    zoomedCrispLayer.isHidden = false
                    zoomedCrispNormalizedRect = crisp.normalizedRect
                    layoutZoomedCrispFrame()
                } else {
                    clearZoomedCrispLayer()
                }
            } else {
                crispTileLayer.contents = crisp.image
                crispTilePixelWidth = crisp.image.width
                crispTileLayer.isHidden = false
                layoutCrispTileFrame(normalizedRect: crisp.normalizedRect)
                clearZoomedCrispLayer()
            }
            updateCrispMinificationFilters()
        } else if hasValidVideoFrame || !client.isUsingH264Stream {
            // Only hide crisp PNG tiles & micro-dirty patches once videoLayer is healthy & rendering, preventing black flashes!
            lastRenderedCrispImage = nil
            crispTilePixelWidth = 0
            clearCrispPatches()
            clearZoomedCrispLayer()
            crispTileLayer.contents = nil
            crispTileLayer.isHidden = true
        }

        CATransaction.commit()
    }

    private func clearZoomedCrispLayer() {
        zoomedCrispNormalizedRect = nil
        zoomedCrispPixelWidth = 0
        zoomedCrispLayer.contents = nil
        zoomedCrispLayer.isHidden = true
    }

    private func updateCrispMinificationFilters() {
        let scale = window?.screen.scale ?? 3.0
        let crispFilter = RemoteCanvasZoomController.preferredMinificationFilter(
            imagePixelWidth: crispTilePixelWidth,
            layerPointWidth: crispTileLayer.bounds.width * zoomScale,
            screenScale: scale
        )
        crispTileLayer.minificationFilter = crispFilter
        zoomedCrispLayer.minificationFilter = RemoteCanvasZoomController.preferredMinificationFilter(
            imagePixelWidth: zoomedCrispPixelWidth,
            layerPointWidth: zoomedCrispLayer.bounds.width * zoomScale,
            screenScale: scale
        )
        for entry in activeCrispPatches {
            entry.layer.minificationFilter = crispFilter
        }
    }

    private func layoutZoomedCrispFrame() {
        guard let normalizedRect = zoomedCrispNormalizedRect,
              let frame = contentFrame(for: normalizedRect) else { return }
        zoomedCrispLayer.frame = frame
    }

    private func layoutCrispTileFrame(normalizedRect: CGRect) {
        guard let frame = contentFrame(for: normalizedRect) else { return }
        crispTileLayer.frame = frame
    }

    // MARK: - 120Hz Decoupled Native macOS Cursor Rendering

    private func applyCursorShape(_ shape: CursorShape) {
        currentCursorShape = shape
        let rendered = MacCursorRenderer.cursor(for: shape)
        cursorLayer.contents = rendered.image
        cursorLayer.bounds = CGRect(origin: .zero, size: rendered.size)
        cursorLayer.anchorPoint = rendered.anchorPoint
    }

    private func updateCursorLayer(_ state: CursorState, allowEdgeFollow: Bool = true) {
        lastCursorState = state
        touchController.syncCursor(state)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if state.shape != currentCursorShape {
            applyCursorShape(state.shape)
        }

        cursorLayer.isHidden = !state.visible || hideCursorForDirectTouch
        let cw = contentLayer.bounds.width
        let ch = contentLayer.bounds.height
        let pos = CGPoint(x: CGFloat(state.x) * cw, y: CGFloat(state.y) * ch)
        cursorLayer.position = pos

        let invScale = 1.0 / max(zoomScale, 1.0)
        cursorLayer.transform = CATransform3DMakeScale(invScale, invScale, 1.0)

        CATransaction.commit()

        if allowEdgeFollow && hasPanOverflow && state.isLocalOverride
            && !touchController.isDispatchingDirectTouch {
            keepCursorVisibleInViewport(normalizedCursor: CGPoint(x: state.x, y: state.y))
        }
    }

    private var hasPanOverflow: Bool {
        canvasGeometry().hasPanOverflow
    }

    func setKeyboardOcclusionHeight(_ rawHeight: CGFloat) {
        let nextHeight = max(0, rawHeight)
        guard abs(nextHeight - keyboardOcclusionHeight) > 0.5 else { return }

        let wasOpen = keyboardOcclusionHeight > 1.0
        let isNowOpen = nextHeight > 1.0
        keyboardOcclusionHeight = nextHeight

        guard bounds.width > 0, bounds.height > 0 else { return }

        if !wasOpen && isNowOpen {
            preKeyboardPanOffset = panOffset
            nudgePanToRevealCursorAboveKeyboard(animated: true)
        } else if wasOpen && isNowOpen {
            nudgePanToRevealCursorAboveKeyboard(animated: true)
        } else if wasOpen && !isNowOpen {
            let targetPan = preKeyboardPanOffset ?? panOffset
            preKeyboardPanOffset = nil
            panOffset = clampedPan(targetPan, forScale: zoomScale)
            layoutContentLayer(animated: true)
            scheduleViewportReport(immediate: false)
        }
    }

    private func nudgePanToRevealCursorAboveKeyboard(animated: Bool) {
        let geom = canvasGeometry()
        guard geom.scaledSize.height > 0 else { return }

        let bottomPadding: CGFloat = min(64, max(geom.visibleHeight * 0.35, 24))
        let cursorScreenY = geom.viewPoint(forNormalized: CGPoint(x: lastCursorState.x, y: lastCursorState.y)).y

        var nextPan = panOffset
        if cursorScreenY > geom.visibleHeight - bottomPadding {
            nextPan.y += (geom.visibleHeight - bottomPadding) - cursorScreenY
        }

        let clamped = geom.clampedPan(nextPan)
        if abs(clamped.x - panOffset.x) > 0.25 || abs(clamped.y - panOffset.y) > 0.25 {
            panOffset = clamped
            layoutContentLayer(animated: animated)
        }
        scheduleViewportReport(immediate: false)
    }

    private func spawnClickRipple(nx: Double, ny: Double, isRightClick: Bool) {
        let cw = contentLayer.bounds.width
        let ch = contentLayer.bounds.height
        guard cw > 0, ch > 0 else { return }

        let center = CGPoint(x: CGFloat(nx) * cw, y: CGFloat(ny) * ch)
        let invScale = 1.0 / max(zoomScale, 1.0)
        let radius: CGFloat = (isRightClick ? 16.0 : 12.0) * invScale

        let ring = CAShapeLayer()
        ring.path = UIBezierPath(
            ovalIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
        ).cgPath
        ring.position = center
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = (isRightClick ? UIColor.systemOrange : UIColor.white).withAlphaComponent(0.75).cgColor
        ring.lineWidth = 1.8 * invScale
        ring.opacity = 0

        rippleContainerLayer.addSublayer(ring)

        let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
        scaleAnim.fromValue = 0.45
        scaleAnim.toValue = 1.55

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = 0.85
        opacityAnim.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scaleAnim, opacityAnim]
        group.duration = 0.24
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = true

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak ring] in
            ring?.removeFromSuperlayer()
        }
        ring.add(group, forKey: "clickRipple")
        CATransaction.commit()
    }

    // MARK: - 1:1 Aspect-Fit Canvas + Smooth Free Pinch Zoom (`1.0 ... 4.0`)

    /// Returns the exact Aspect Fit rect (`zoomScale == 1.0` matches the Adaptive Virtual Display 1:1 with zero black bars).
    private func fittedBaseRect() -> CGRect {
        CanvasGeometry.aspectFitRect(
            videoDimensions: videoDimensions,
            in: bounds.size,
            screenScale: window?.screen.scale ?? 3.0
        )
    }

    private func clampedPan(_ proposed: CGPoint, forScale scale: CGFloat) -> CGPoint {
        canvasGeometry(scale: scale).clampedPan(proposed)
    }

    private func layoutContentLayer(animated: Bool) {
        let base = fittedBaseRect()
        guard base.width > 0, base.height > 0 else { return }

        panOffset = clampedPan(panOffset, forScale: zoomScale)
        let scale = window?.screen.scale ?? 3.0
        let geom = CanvasGeometry(
            boundsSize: bounds.size,
            baseSize: base.size,
            zoomScale: zoomScale,
            panOffset: panOffset,
            keyboardOcclusionHeight: keyboardOcclusionHeight
        )
        let originX = RemoteCanvasZoomController.snapToPixelGrid(geom.origin.x, screenScale: scale)
        let originY = RemoteCanvasZoomController.snapToPixelGrid(geom.origin.y, screenScale: scale)

        let applyLayout = {
            self.contentLayer.bounds = CGRect(origin: .zero, size: base.size)
            self.contentLayer.position = CGPoint(x: originX, y: originY)
            self.contentLayer.transform = CATransform3DMakeScale(self.zoomScale, self.zoomScale, 1.0)

            let fullBounds = CGRect(origin: .zero, size: base.size)
            self.videoLayer.frame = fullBounds
            self.crispPatchContainerLayer.frame = fullBounds
            self.rippleContainerLayer.frame = fullBounds

            if let crisp = self.client.latestCrispTile, !crisp.isPartialViewport {
                self.layoutCrispTileFrame(normalizedRect: crisp.normalizedRect)
            }
            self.layoutZoomedCrispFrame()
            self.layoutCrispPatches()
            self.updateCrispMinificationFilters()
            self.updateCursorLayer(self.lastCursorState, allowEdgeFollow: false)
        }

        if animated {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.26)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            applyLayout()
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyLayout()
            CATransaction.commit()
        }

        zoomController.zoomScale = zoomScale
        zoomController.isZoomed = zoomScale > 1.05
        client.isCanvasZoomed = zoomScale > 1.05
        touchController?.updateCanvasZoomed(zoomScale > 1.05)
    }

    private func applyPan(dx: Double, dy: Double) {
        guard zoomScale > 1.05 else { return }
        let proposed = CGPoint(x: panOffset.x + CGFloat(dx), y: panOffset.y + CGFloat(dy))
        let clamped = clampedPan(proposed, forScale: zoomScale)
        if abs(clamped.x - panOffset.x) > 0.25 || abs(clamped.y - panOffset.y) > 0.25 {
            panOffset = clamped
            layoutContentLayer(animated: false)
            scheduleViewportReport(immediate: false)
        }
    }

    private func setZoom(scale: CGFloat, pan: CGPoint, animated: Bool, persist: Bool = true) {
        zoomScale = min(max(scale, 1.0), 4.0)
        panOffset = clampedPan(pan, forScale: zoomScale)
        if zoomScale <= 1.08 {
            clearZoomedCrispLayer()
        }
        layoutContentLayer(animated: animated)
        scheduleViewportReport(immediate: true)
        if persist {
            scheduleZoomPersist()
        }
    }

    private func applyPinch(scaleDelta: Double, center: CGPoint, animated: Bool = false) {
        let oldScale = zoomScale
        let newScale = min(max(oldScale * CGFloat(scaleDelta), 1.0), 4.0)
        guard abs(newScale - oldScale) > 0.0005 else { return }

        let viewCenter = CGPoint(x: bounds.width * 0.5, y: bounds.height * 0.5)
        let ratio = newScale / oldScale
        let anchorDeltaX = center.x - viewCenter.x
        let anchorDeltaY = center.y - viewCenter.y
        let newPan = CGPoint(
            x: (panOffset.x - anchorDeltaX) * ratio + anchorDeltaX,
            y: (panOffset.y - anchorDeltaY) * ratio + anchorDeltaY
        )

        zoomScale = newScale
        panOffset = clampedPan(newPan, forScale: newScale)
        if oldScale > 1.08 && newScale <= 1.08 {
            clearZoomedCrispLayer()
        }
        layoutContentLayer(animated: animated)
        scheduleViewportReport(immediate: false)
        scheduleZoomPersist()
    }

    private func scheduleZoomPersist() {
        zoomPersistWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.client.connectionState.isConnected else { return }
            self.client.savePreferredZoomScale(Double(self.zoomScale))
        }
        zoomPersistWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func keepCursorVisibleInViewport(normalizedCursor: CGPoint) {
        let geom = canvasGeometry()
        let cursorInView = geom.viewPoint(forNormalized: normalizedCursor)
        let marginX = min(max(bounds.width * 0.12, 36), 92)
        let topMarginY = min(max(geom.visibleHeight * 0.12, 24), 84)
        let bottomMarginY: CGFloat = keyboardOcclusionHeight > 1.0
            ? min(64, max(geom.visibleHeight * 0.35, 24))
            : topMarginY

        var nextPan = panOffset
        if geom.scaledSize.width > bounds.width + 1.0 {
            if cursorInView.x < marginX {
                nextPan.x += (marginX - cursorInView.x)
            } else if cursorInView.x > bounds.width - marginX {
                nextPan.x -= (cursorInView.x - (bounds.width - marginX))
            }
        }
        if geom.scaledSize.height > geom.visibleHeight + 1.0 || geom.naturalBottom > geom.visibleHeight + 1.0 {
            if cursorInView.y < topMarginY {
                nextPan.y += (topMarginY - cursorInView.y)
            } else if cursorInView.y > geom.visibleHeight - bottomMarginY {
                nextPan.y -= (cursorInView.y - (geom.visibleHeight - bottomMarginY))
            }
        }

        let clamped = geom.clampedPan(nextPan)
        if abs(clamped.x - panOffset.x) > 0.25 || abs(clamped.y - panOffset.y) > 0.25 {
            panOffset = clamped
            layoutContentLayer(animated: false)
            scheduleViewportReport(immediate: false)
        }
    }

    private func currentVisibleViewportRect() -> ViewportRect {
        canvasGeometry().visibleViewportRect(screenScale: CGFloat(window?.screen.scale ?? 3.0))
    }

    private func scheduleViewportReport(immediate: Bool) {
        let rect = currentVisibleViewportRect()
        if let prev = lastReportedViewport,
           abs(prev.x - rect.x) < 0.004,
           abs(prev.y - rect.y) < 0.004,
           abs(prev.w - rect.w) < 0.004,
           abs(prev.h - rect.h) < 0.004,
           abs((prev.cssW ?? 0) - (rect.cssW ?? 0)) < 1.0,
           abs((prev.cssH ?? 0) - (rect.cssH ?? 0)) < 1.0,
           abs((prev.dpr ?? 0) - (rect.dpr ?? 0)) < 0.05,
           !immediate {
            return
        }

        viewportThrottleWorkItem?.cancel()
        let now = CACurrentMediaTime()
        if immediate || (now - lastViewportSentTime) >= 0.14 {
            lastViewportSentTime = now
            lastReportedViewport = rect
            client.sendViewport(rect)
            return
        }

        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let latest = self.currentVisibleViewportRect()
            self.lastViewportSentTime = CACurrentMediaTime()
            self.lastReportedViewport = latest
            self.client.sendViewport(latest)
        }
        viewportThrottleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    // MARK: - Direct Multi-Touch (Unified Mac Trackpad) + Non-Locked Indirect Pointer / AssistiveTouch Fallback

    private func isPointerButtonTouch(_ touch: UITouch, event: UIEvent?, isBegan: Bool = false) -> Bool {
        if touch === activeIndirectPointerTouch {
            return true
        }
        if touch.type == .indirectPointer {
            return true
        }
        let maskRaw = event?.buttonMask.rawValue ?? 0
        if maskRaw != 0 {
            return true
        }
        guard isBegan else { return false }
        let activeCount = event?.touches(for: self)?.count ?? 1
        return RemoteCanvasViewController.isAssistiveTouchPointerPress(
            hasConnectedHardwareMouse: hasConnectedHardwareMouse,
            isPointerLocked: isPointerLockedActive,
            touchType: touch.type,
            buttonMaskRawValue: maskRaw,
            activeTouchCount: activeCount,
            touchLocation: touch.location(in: self),
            touchMajorRadius: touch.majorRadius,
            lastHoverLocation: lastIndirectHoverLocation
        )
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        client.cancelTrackpadInput?()
        onCanvasInteraction?()

        var directTouches = Set<UITouch>()
        for touch in touches {
            if isPointerButtonTouch(touch, event: event, isBegan: true) {
                lastIndirectPointerTouchTime = CACurrentMediaTime()
                if !isPointerLockedActive,
                   !isHardwareMouseButtonDown,
                   client.connectionState.isConnected,
                   activeIndirectPointerTouch == nil,
                   let (nx, ny) = normalizedPoint(for: touch.location(in: self)) {
                    let button: RemoteMouseButton = (event?.buttonMask.contains(.secondary) == true) ? .right : .left
                    activeIndirectPointerTouch = touch
                    activeIndirectPointerButton = button
                    client.sendMouseMove(nx: nx, ny: ny)
                    client.sendMouseDown(nx: nx, ny: ny, button: button)
                }
            } else if isHardwareMouseButtonDown {
                // Ignore AssistiveTouch-synthesized direct touches while a GCMouse button is held.
                continue
            } else {
                directTouches.insert(touch)
            }
        }

        guard !directTouches.isEmpty else { return }
        touchController.handleTouchesBegan(directTouches, allActiveTouches: event?.touches(for: self) ?? directTouches)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        var directTouches = Set<UITouch>()
        for touch in touches {
            if isPointerButtonTouch(touch, event: event) {
                lastIndirectPointerTouchTime = CACurrentMediaTime()
                let viewPoint = touch.location(in: self)
                lastIndirectHoverLocation = viewPoint
                if touch === activeIndirectPointerTouch,
                   !isPointerLockedActive,
                   client.connectionState.isConnected,
                   let (nx, ny) = normalizedPoint(for: viewPoint) {
                    client.sendMouseMove(nx: nx, ny: ny)
                }
            } else if isHardwareMouseButtonDown {
                // Fallback if iOS swallows GCMouse.mouseMovedHandler during an AssistiveTouch drag.
                if !isPointerLockedActive,
                   client.connectionState.isConnected,
                   (CACurrentMediaTime() - lastHardwareMouseMoveTime) > 0.12,
                   let (nx, ny) = normalizedPoint(for: touch.location(in: self)) {
                    client.sendMouseMove(nx: nx, ny: ny)
                }
            } else {
                directTouches.insert(touch)
            }
        }

        guard !directTouches.isEmpty else { return }
        touchController.handleTouchesMoved(directTouches, allActiveTouches: event?.touches(for: self) ?? directTouches)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        var directTouches = Set<UITouch>()
        for touch in touches {
            if isPointerButtonTouch(touch, event: event) {
                lastIndirectPointerTouchTime = CACurrentMediaTime()
                let viewPoint = touch.location(in: self)
                lastIndirectHoverLocation = viewPoint
                if touch === activeIndirectPointerTouch {
                    let loc = normalizedPoint(for: viewPoint)
                    let nx = loc?.0 ?? client.cursorState.x
                    let ny = loc?.1 ?? client.cursorState.y
                    if !isPointerLockedActive && client.connectionState.isConnected {
                        client.sendMouseMove(nx: nx, ny: ny)
                        client.sendMouseUp(nx: nx, ny: ny, button: activeIndirectPointerButton)
                    }
                    activeIndirectPointerTouch = nil
                }
            } else if isHardwareMouseButtonDown {
                continue
            } else {
                directTouches.insert(touch)
            }
        }

        guard !directTouches.isEmpty else { return }
        touchController.handleTouchesEnded(directTouches, allActiveTouches: event?.touches(for: self) ?? [])
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        var directTouches = Set<UITouch>()
        for touch in touches {
            if isPointerButtonTouch(touch, event: event) {
                lastIndirectPointerTouchTime = CACurrentMediaTime()
                if touch === activeIndirectPointerTouch {
                    let loc = normalizedPoint(for: touch.location(in: self))
                    let nx = loc?.0 ?? client.cursorState.x
                    let ny = loc?.1 ?? client.cursorState.y
                    if client.connectionState.isConnected {
                        client.sendMouseUp(nx: nx, ny: ny, button: activeIndirectPointerButton)
                    }
                    activeIndirectPointerTouch = nil
                }
            } else if isHardwareMouseButtonDown {
                continue
            } else {
                directTouches.insert(touch)
            }
        }

        guard !directTouches.isEmpty else { return }
        touchController.handleTouchesCancelled(directTouches, allActiveTouches: event?.touches(for: self) ?? [])
    }

    private func snapMicroZoomBackToRestIfNeeded() {
        guard zoomScale > 1.0, zoomScale < 1.06 else { return }
        setZoom(scale: 1.0, pan: .zero, animated: true)
    }

    func stopMomentumDisplayLink() {
        touchController.stopDisplayLink()
    }
}

// MARK: - Hardware Bluetooth Keyboard (`UIKey` -> JustRemote Protocol)

@MainActor
enum HardwareKeyMapper {
    struct MappedKey {
        let key: String
        let code: String
        let modifiers: [String]
    }

    static func map(_ uiKey: UIKey) -> MappedKey? {
        guard let code = protocolCode(for: uiKey.keyCode),
              let key = ANSIKeyMap.keyForCode(code) else {
            return nil
        }
        var mods: [String] = []
        if uiKey.modifierFlags.contains(.command) && code != "MetaLeft" && code != "MetaRight" { mods.append("cmd") }
        if uiKey.modifierFlags.contains(.control) && code != "ControlLeft" && code != "ControlRight" { mods.append("ctrl") }
        if uiKey.modifierFlags.contains(.alternate) && code != "AltLeft" && code != "AltRight" { mods.append("opt") }
        if uiKey.modifierFlags.contains(.shift) && code != "ShiftLeft" && code != "ShiftRight" { mods.append("shift") }
        return MappedKey(key: key, code: code, modifiers: mods)
    }

    nonisolated static func protocolCode(for usage: UIKeyboardHIDUsage) -> String? {
        switch usage {
        case .keyboardLeftGUI: return "MetaLeft"
        case .keyboardRightGUI: return "MetaRight"
        case .keyboardLeftControl: return "ControlLeft"
        case .keyboardRightControl: return "ControlRight"
        case .keyboardLeftAlt: return "AltLeft"
        case .keyboardRightAlt: return "AltRight"
        case .keyboardLeftShift: return "ShiftLeft"
        case .keyboardRightShift: return "ShiftRight"
        case .keyboardEscape: return "Escape"
        case .keyboardTab: return "Tab"
        case .keyboardReturnOrEnter, .keypadEnter: return "Enter"
        case .keyboardDeleteOrBackspace: return "Backspace"
        case .keyboardDeleteForward: return "Delete"
        case .keyboardSpacebar: return "Space"
        case .keyboardUpArrow: return "ArrowUp"
        case .keyboardDownArrow: return "ArrowDown"
        case .keyboardLeftArrow: return "ArrowLeft"
        case .keyboardRightArrow: return "ArrowRight"
        case .keyboardHome: return "Home"
        case .keyboardEnd: return "End"
        case .keyboardPageUp: return "PageUp"
        case .keyboardPageDown: return "PageDown"
        case .keyboardF1: return "F1"
        case .keyboardF2: return "F2"
        case .keyboardF3: return "F3"
        case .keyboardF4: return "F4"
        case .keyboardF5: return "F5"
        case .keyboardF6: return "F6"
        case .keyboardF7: return "F7"
        case .keyboardF8: return "F8"
        case .keyboardF9: return "F9"
        case .keyboardF10: return "F10"
        case .keyboardF11: return "F11"
        case .keyboardF12: return "F12"
        case .keyboardHyphen: return "Minus"
        case .keyboardEqualSign: return "Equal"
        case .keyboardOpenBracket: return "BracketLeft"
        case .keyboardCloseBracket: return "BracketRight"
        case .keyboardBackslash: return "Backslash"
        case .keyboardSemicolon: return "Semicolon"
        case .keyboardQuote: return "Quote"
        case .keyboardGraveAccentAndTilde: return "Backquote"
        case .keyboardComma: return "Comma"
        case .keyboardPeriod: return "Period"
        case .keyboardSlash: return "Slash"
        case .keyboard0: return "Digit0"
        default: break
        }

        let raw = usage.rawValue
        if raw >= UIKeyboardHIDUsage.keyboardA.rawValue && raw <= UIKeyboardHIDUsage.keyboardZ.rawValue {
            let scalar = UnicodeScalar(65 + Int(raw - UIKeyboardHIDUsage.keyboardA.rawValue))!
            return "Key\(String(scalar))"
        }
        if raw >= UIKeyboardHIDUsage.keyboard1.rawValue && raw <= UIKeyboardHIDUsage.keyboard9.rawValue {
            return "Digit\(Int(raw - UIKeyboardHIDUsage.keyboard1.rawValue) + 1)"
        }
        return nil
    }
}
