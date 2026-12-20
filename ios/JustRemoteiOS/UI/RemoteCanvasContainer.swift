@preconcurrency import AVFoundation
import AVKit
@preconcurrency import CoreMedia
import GameController
import os
import QuartzCore
import SwiftUI
import UIKit

// MARK: - Zoom & Viewport Controller Shared Between SessionView and RemoteCanvasContainer

@MainActor
final class RemoteCanvasZoomController: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    @Published var isZoomed: Bool = false
    @Published var viewportSize: CGSize = .zero

    fileprivate var onResetZoom: (() -> Void)?
    fileprivate var onTogglePiP: (() -> Void)?

    func resetZoom() {
        onResetZoom?()
    }

    func togglePictureInPicture() {
        onTogglePiP?()
    }

    /// Computes even logical Mac virtual-display dimensions (`640...1920`) matching the live unobstructed viewport ratio.
    func recommendedVirtualDisplayLogicalSize() -> (width: Int, height: Int) {
        let size = viewportSize
        guard size.width > 50, size.height > 50 else {
            return (1336, 940)
        }
        let aspect = size.width / size.height
        let targetLongEdge: CGFloat = 1440.0
        let rawW: CGFloat
        let rawH: CGFloat
        if aspect >= 1.0 {
            rawW = targetLongEdge
            rawH = targetLongEdge / aspect
        } else {
            rawH = targetLongEdge
            rawW = targetLongEdge * aspect
        }
        let evenW = max(640, min(1920, (Int(rawW.rounded()) & ~1)))
        let evenH = max(640, min(1920, (Int(rawH.rounded()) & ~1)))
        return (evenW, evenH)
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
        uiViewController.updateVideoDimensions(client.videoDimensions)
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
    private var isMouseObserving: Bool = false
    private var isLifecycleObserving: Bool = false
    private var pendingFocusRetryTask: Task<Void, Never>?

    var allowHardwareKeyboardFocus: Bool = true {
        didSet {
            if allowHardwareKeyboardFocus && (!oldValue || !isFirstResponder) {
                restoreHardwareKeyboardFocusIfNeeded()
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
        zoomController.onTogglePiP = { [weak self] in
            self?.togglePictureInPicture()
        }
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
        surfaceView.stopMomentumDisplayLink()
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
        let shouldLockPointer = hasConnectedHardwareMouse && isConnected
        PointerLockCoordinator.shared.prefersPointerLocked = shouldLockPointer
        setNeedsUpdateOfPrefersPointerLocked()
        syncActualPointerLockState()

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
        surfaceView.detachClientCallbacks()
        pipPossibleObservation?.invalidate()
        pipPossibleObservation = nil
        pipController?.canStartPictureInPictureAutomaticallyFromInline = false
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        }
    }

    func togglePictureInPicture() {
        guard client.connectionState.isConnected,
              AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if pipController == nil {
            client.preparePiPAudioSession()
            configurePictureInPicture()
        }
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else if pipController.isPictureInPicturePossible {
            pipController.startPictureInPicture()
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

    private func updatePointerLockState() {
        let shouldLock = hasConnectedHardwareMouse && client.connectionState.isConnected
        PointerLockCoordinator.shared.prefersPointerLocked = shouldLock
        setNeedsUpdateOfPrefersPointerLocked()
        syncActualPointerLockState()
    }

    /// Reads the REAL OS pointer-lock state (`windowScene.pointerLockState?.isLocked`) — never assumes lock succeeded!
    private func syncActualPointerLockState() {
        let isActuallyLocked = view.window?.windowScene?.pointerLockState?.isLocked == true
        surfaceView.isPointerLockedActive = isActuallyLocked
    }

    private func attachHardwareMouse(_ mouse: GCMouse) {
        guard !attachedMice.contains(where: { $0 === mouse }),
              let input = mouse.mouseInput else { return }

        mouse.handlerQueue = .main
        attachedMice.append(mouse)

        input.mouseMovedHandler = { [weak self] _, deltaX, deltaY in
            Task { @MainActor [weak self] in
                self?.handleHardwareMouseMove(deltaX: deltaX, deltaY: deltaY)
            }
        }

        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor [weak self] in
                self?.handleHardwareMouseButton(.left, pressed: pressed)
            }
        }

        input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor [weak self] in
                self?.handleHardwareMouseButton(.right, pressed: pressed)
            }
        }

        input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor [weak self] in
                self?.handleHardwareMouseButton(.middle, pressed: pressed)
            }
        }

        input.scroll.valueChangedHandler = { [weak self] _, xValue, yValue in
            Task { @MainActor [weak self] in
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
    }

    private func handleHardwareMouseMove(deltaX: Float, deltaY: Float) {
        guard client.connectionState.isConnected else { return }
        guard deltaX != 0 || deltaY != 0 else { return }
        if !surfaceView.isPointerLockedActive && surfaceView.isIndirectPointerRecentlyActive {
            return
        }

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
        // Avoid double-clicking when unlocked AssistiveTouch indirectPointer already handles left/right clicks.
        if !surfaceView.isPointerLockedActive && surfaceView.isIndirectPointerRecentlyActive && button != .middle {
            return
        }
        let nx = client.cursorState.x
        let ny = client.cursorState.y
        if pressed {
            client.cancelAllTouchInput()
            onCanvasInteraction?()
            pressedMouseButtons.insert(button)
            client.sendMouseDown(nx: nx, ny: ny, button: button)
        } else {
            pressedMouseButtons.remove(button)
            client.sendMouseUp(nx: nx, ny: ny, button: button)
        }
    }

    private func handleHardwareMouseScroll(xValue: Float, yValue: Float) {
        guard client.connectionState.isConnected else { return }
        guard abs(xValue) > 0.001 || abs(yValue) > 0.001 else { return }
        if !surfaceView.isPointerLockedActive && surfaceView.isIndirectPointerRecentlyActive {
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

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let uiKey = press.key,
                  let mapped = HardwareKeyMapper.map(uiKey) else { continue }
            client.sendKeyDown(key: mapped.key, code: mapped.code, modifiers: mapped.modifiers)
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
            client.sendKeyUp(key: mapped.key, code: mapped.code, modifiers: mapped.modifiers)
            handled = true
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
    private let engine = MacGestureEngine()
    private let holdRecognizer = UILongPressGestureRecognizer()

    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private var lastDisplayLinkTimestamp: CFTimeInterval = 0

    var onPinch: ((Double, CGPoint) -> Void)?
    var onToggleKeyboard: (() -> Void)?
    var onActiveTouchCentroid: ((CGPoint?) -> Void)?

    init(client: RemoteClient, view: UIView) {
        self.client = client
        self.hostView = view
        super.init()

        holdRecognizer.addTarget(self, action: #selector(handleHoldDrag(_:)))
        holdRecognizer.minimumPressDuration = 0.25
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

    func syncPreferences(_ prefs: UserPreferences) {
        engine.applyPreferences(prefs)
        HapticFeedback.isEnabled = prefs.hapticsEnabled
    }

    func syncCursor(_ state: CursorState) {
        guard !engine.isDragging else { return }
        engine.syncRemoteCursor(nx: state.x, ny: state.y)
    }

    func handleTouchesBegan(_ touches: Set<UITouch>, allActiveTouches: Set<UITouch>) {
        guard !touches.isEmpty else { return }
        syncPreferences(client.hostStore.preferences)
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

    func handleTouchesCancelled(_ touches: Set<UITouch>) {
        onActiveTouchCentroid?(nil)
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

    private func dispatch(_ actions: [GestureAction]) {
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
    private var lastRenderedCrispTileFrameId: UInt32?
    private var lastPatchOverflowRefreshTime: CFTimeInterval = 0
    private var zoomedCrispNormalizedRect: CGRect?
    private var zoomCrispWorkItem: DispatchWorkItem?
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
    private var lastIndirectPointerEventTime: CFTimeInterval = 0

    var isHoverMode: Bool = false
    var isPointerLockedActive: Bool = false
    var onCanvasInteraction: (() -> Void)?
    var onToggleKeyboard: (() -> Void)?
    var onVideoFrameReadyForPiP: (() -> Void)?

    /// Always non-hidden `AVSampleBufferDisplayLayer` backing native iOS Picture-in-Picture.
    var displayLayerForPiP: AVSampleBufferDisplayLayer { videoLayer }
    var currentVideoDimensions: CGSize { videoDimensions }
    var isIndirectPointerRecentlyActive: Bool {
        (CACurrentMediaTime() - lastIndirectPointerEventTime) < 1.0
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
        crispTileLayer.minificationFilter = .trilinear
        crispTileLayer.isHidden = true
        contentLayer.addSublayer(crispTileLayer)

        zoomedCrispLayer.contentsGravity = .resize
        zoomedCrispLayer.magnificationFilter = .linear
        zoomedCrispLayer.minificationFilter = .trilinear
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
        let controller = MacTouchSurfaceController(client: client, view: self)
        controller.onToggleKeyboard = { [weak self] in
            self?.onToggleKeyboard?()
        }
        touchController = controller
        client.cancelCanvasInput = { [weak self] in
            self?.touchController?.cancelInput()
        }
    }

    private func setupIndirectHoverFallback() {
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleIndirectHover(_:)))
        addGestureRecognizer(hover)

        // Non-locked hardware scroll wheel / Bluetooth trackpad scroll (allowedTouchTypes = [] never steals finger touches).
        let scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleIndirectScroll(_:)))
        scrollPan.allowedScrollTypesMask = .all
        scrollPan.allowedTouchTypes = []
        addGestureRecognizer(scrollPan)
    }

    private func normalizedPoint(for viewPoint: CGPoint) -> (Double, Double)? {
        let base = fittedBaseRect()
        let scaledW = base.width * zoomScale
        let scaledH = base.height * zoomScale
        guard scaledW > 0, scaledH > 0 else { return nil }

        let originX = (bounds.width - scaledW) * 0.5 + panOffset.x
        let originY = (bounds.height - scaledH) * 0.5 + panOffset.y
        let nx = min(max(Double((viewPoint.x - originX) / scaledW), 0.0), 1.0)
        let ny = min(max(Double((viewPoint.y - originY) / scaledH), 0.0), 1.0)
        return (nx, ny)
    }

    @objc private func handleIndirectHover(_ recognizer: UIHoverGestureRecognizer) {
        guard !isPointerLockedActive, client.connectionState.isConnected else { return }
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        guard let (nx, ny) = normalizedPoint(for: recognizer.location(in: self)) else { return }
        lastIndirectPointerEventTime = CACurrentMediaTime()
        client.sendMouseMove(nx: nx, ny: ny)
    }

    @objc private func handleIndirectScroll(_ recognizer: UIPanGestureRecognizer) {
        guard !isPointerLockedActive, client.connectionState.isConnected else { return }
        let translation = recognizer.translation(in: self)
        switch recognizer.state {
        case .began:
            lastIndirectPointerEventTime = CACurrentMediaTime()
            lastIndirectScrollTranslation = .zero
        case .changed:
            let rawDX = translation.x - lastIndirectScrollTranslation.x
            let rawDY = translation.y - lastIndirectScrollTranslation.y
            lastIndirectScrollTranslation = translation
            guard abs(rawDX) > 0.01 || abs(rawDY) > 0.01 else { return }
            lastIndirectPointerEventTime = CACurrentMediaTime()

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

        client.onH264SampleBuffer = { [weak self] sampleBuffer, header in
            self?.enqueueVideoSampleBufferFallback(sampleBuffer, header: header)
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

        syncImageLayers()
        updateCursorLayer(client.cursorState)
    }

    func detachClientCallbacks() {
        viewportThrottleWorkItem?.cancel()
        viewportThrottleWorkItem = nil
        zoomCrispWorkItem?.cancel()
        zoomCrispWorkItem = nil
        zoomPersistWorkItem?.cancel()
        zoomPersistWorkItem = nil
        client.setDirectVideoSampleHandler(nil)
        client.onH264SampleBuffer = nil
        client.onCrispPatch = nil
    }

    func syncPreferences(_ prefs: UserPreferences) {
        touchController?.syncPreferences(prefs)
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
        guard client.connectionState.isConnected else {
            restoredZoomHostID = nil
            return
        }
        guard bounds.width > 0, bounds.height > 0, let host = client.activeHost else { return }
        guard restoredZoomHostID != host.id else { return }
        restoredZoomHostID = host.id
        if let saved = host.preferredZoomScale, saved > 1.05 {
            setZoom(scale: CGFloat(min(max(saved, 1.0), 4.0)), pan: .zero, animated: true, persist: false)
        }
    }

    // MARK: - Zero-Black-Flash Video, Retina Crisp Tile & Zero-COW Micro-Dirty Patch Layers

    private func enqueueVideoSampleBufferFallback(_ sampleBuffer: CMSampleBuffer, header: BinaryFrameHeader) {
        let ok = videoEnqueueBridge.enqueueDirect(
            sampleBuffer,
            header: header,
            onFirstValidKeyframe: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.onVideoFrameReadyForPiP?()
                }
            },
            onDecodeFailure: { [weak self] encoding in
                Task { @MainActor [weak self] in
                    self?.handleVideoDecodeFailure(encoding: encoding)
                }
            }
        )
        if ok {
            client.confirmVideoFrameDisplayed(frameId: header.frameId)
        }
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
        let cw = contentLayer.bounds.width
        let ch = contentLayer.bounds.height
        guard cw > 0, ch > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let patchLayer = CALayer()
        patchLayer.contents = patch.image
        patchLayer.contentsScale = window?.screen.scale ?? 3.0
        patchLayer.contentsGravity = .resize
        patchLayer.magnificationFilter = .nearest
        patchLayer.minificationFilter = .trilinear
        patchLayer.frame = CGRect(
            x: patch.normalizedRect.origin.x * cw,
            y: patch.normalizedRect.origin.y * ch,
            width: patch.normalizedRect.size.width * cw,
            height: patch.normalizedRect.size.height * ch
        )

        crispPatchContainerLayer.isHidden = false
        crispPatchContainerLayer.addSublayer(patchLayer)
        activeCrispPatches.append((patchLayer, patch.normalizedRect))

        let sublayerCount = crispPatchContainerLayer.sublayers?.count ?? activeCrispPatches.count
        if sublayerCount >= 56 {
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
        let cw = contentLayer.bounds.width
        let ch = contentLayer.bounds.height
        guard cw > 0, ch > 0 else { return }
        let scale = window?.screen.scale ?? 3.0
        for entry in activeCrispPatches {
            entry.layer.contentsScale = scale
            entry.layer.frame = CGRect(
                x: entry.normalizedRect.origin.x * cw,
                y: entry.normalizedRect.origin.y * ch,
                width: entry.normalizedRect.size.width * cw,
                height: entry.normalizedRect.size.height * ch
            )
        }
    }

    func syncImageLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let hasValidVideoFrame = videoEnqueueBridge.hasValidFrame
        if let crisp = client.latestCrispTile {
            if lastRenderedCrispTileFrameId != crisp.frameId {
                lastRenderedCrispTileFrameId = crisp.frameId
                clearCrispPatches()
            }
            if crisp.isPartialViewport {
                if zoomScale > 1.08 {
                    zoomedCrispLayer.contents = crisp.image
                    zoomedCrispLayer.isHidden = false
                    zoomedCrispNormalizedRect = crisp.normalizedRect
                    layoutZoomedCrispFrame()
                } else {
                    clearZoomedCrispLayer()
                }
            } else {
                crispTileLayer.contents = crisp.image
                crispTileLayer.isHidden = false
                layoutCrispTileFrame(normalizedRect: crisp.normalizedRect)
                if zoomScale <= 1.08 {
                    clearZoomedCrispLayer()
                }
            }
        } else if hasValidVideoFrame || !client.isUsingH264Stream {
            // Only hide crisp PNG tiles & micro-dirty patches once videoLayer is healthy & rendering, preventing black flashes!
            lastRenderedCrispTileFrameId = nil
            clearCrispPatches()
            clearZoomedCrispLayer()
            crispTileLayer.contents = nil
            crispTileLayer.isHidden = true
        }

        CATransaction.commit()
    }

    private func clearZoomedCrispLayer() {
        zoomedCrispNormalizedRect = nil
        zoomedCrispLayer.contents = nil
        zoomedCrispLayer.isHidden = true
    }

    private func layoutZoomedCrispFrame() {
        guard let normalizedRect = zoomedCrispNormalizedRect else { return }
        let cw = contentLayer.bounds.width
        let ch = contentLayer.bounds.height
        guard cw > 0, ch > 0 else { return }
        zoomedCrispLayer.frame = CGRect(
            x: normalizedRect.origin.x * cw,
            y: normalizedRect.origin.y * ch,
            width: normalizedRect.size.width * cw,
            height: normalizedRect.size.height * ch
        )
    }

    private func layoutCrispTileFrame(normalizedRect: CGRect) {
        let cw = contentLayer.bounds.width
        let ch = contentLayer.bounds.height
        guard cw > 0, ch > 0 else { return }
        crispTileLayer.frame = CGRect(
            x: normalizedRect.origin.x * cw,
            y: normalizedRect.origin.y * ch,
            width: normalizedRect.size.width * cw,
            height: normalizedRect.size.height * ch
        )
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

        cursorLayer.isHidden = !state.visible
        let cw = contentLayer.bounds.width
        let ch = contentLayer.bounds.height
        let pos = CGPoint(x: CGFloat(state.x) * cw, y: CGFloat(state.y) * ch)
        cursorLayer.position = pos

        let invScale = 1.0 / max(zoomScale, 1.0)
        cursorLayer.transform = CATransform3DMakeScale(invScale, invScale, 1.0)

        CATransaction.commit()

        if allowEdgeFollow && hasPanOverflow && state.isLocalOverride {
            keepCursorVisibleInViewport(normalizedCursor: CGPoint(x: state.x, y: state.y))
        }
    }

    private var hasPanOverflow: Bool {
        let base = fittedBaseRect()
        let scaledW = base.width * zoomScale
        let scaledH = base.height * zoomScale
        let visibleHeight = max(bounds.height - keyboardOcclusionHeight, 120)
        let naturalBottom = (bounds.height + scaledH) * 0.5
        return (scaledW > bounds.width + 1.0)
            || (scaledH > visibleHeight + 1.0)
            || (naturalBottom > visibleHeight + 1.0)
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
        let base = fittedBaseRect()
        let scaledH = base.height * zoomScale
        guard scaledH > 0 else { return }

        let visibleHeight = max(bounds.height - keyboardOcclusionHeight, 120)
        let bottomPadding: CGFloat = min(64, max(visibleHeight * 0.35, 24))
        let originY = (bounds.height - scaledH) * 0.5 + panOffset.y
        let cursorScreenY = originY + CGFloat(lastCursorState.y) * scaledH

        var nextPan = panOffset
        if cursorScreenY > visibleHeight - bottomPadding {
            nextPan.y += (visibleHeight - bottomPadding) - cursorScreenY
        }

        let clamped = clampedPan(nextPan, forScale: zoomScale)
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
        let vw = bounds.width
        let vh = bounds.height
        guard vw > 0, vh > 0, videoDimensions.width > 0, videoDimensions.height > 0 else {
            return bounds
        }
        let videoAspect = videoDimensions.width / videoDimensions.height
        let viewAspect = vw / vh
        let fitW: CGFloat
        let fitH: CGFloat
        if videoAspect > viewAspect {
            fitW = vw
            fitH = vw / videoAspect
        } else {
            fitH = vh
            fitW = vh * videoAspect
        }
        return CGRect(
            x: (vw - fitW) * 0.5,
            y: (vh - fitH) * 0.5,
            width: fitW,
            height: fitH
        )
    }

    private func clampedPan(_ proposed: CGPoint, forScale scale: CGFloat) -> CGPoint {
        let base = fittedBaseRect()
        let scaledW = base.width * scale
        let scaledH = base.height * scale
        let maxX = max(0, (scaledW - bounds.width) * 0.5)
        let naturalBottom = (bounds.height + scaledH) * 0.5
        let visibleHeight = max(bounds.height - keyboardOcclusionHeight, 120)
        let maxUpwardShift = max(0, naturalBottom - visibleHeight)
        let maxYPositive = max(0, (scaledH - bounds.height) * 0.5)
        let minYNegative = -max(maxYPositive, maxUpwardShift)
        return CGPoint(
            x: min(max(proposed.x, -maxX), maxX),
            y: min(max(proposed.y, minYNegative), maxYPositive)
        )
    }

    private func layoutContentLayer(animated: Bool) {
        let base = fittedBaseRect()
        guard base.width > 0, base.height > 0 else { return }

        panOffset = clampedPan(panOffset, forScale: zoomScale)
        let scaledW = base.width * zoomScale
        let scaledH = base.height * zoomScale
        let originX = (bounds.width - scaledW) * 0.5 + panOffset.x
        let originY = (bounds.height - scaledH) * 0.5 + panOffset.y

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
    }

    private func setZoom(scale: CGFloat, pan: CGPoint, animated: Bool, persist: Bool = true) {
        let wasZoomed = zoomScale > 1.08
        zoomScale = min(max(scale, 1.0), 4.0)
        panOffset = clampedPan(pan, forScale: zoomScale)
        if zoomScale <= 1.08 {
            clearZoomedCrispLayer()
            if wasZoomed {
                client.requestCrisp(viewport: .full)
            }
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
            client.requestCrisp(viewport: .full)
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
        let base = fittedBaseRect()
        let scaledW = base.width * zoomScale
        let scaledH = base.height * zoomScale
        let originX = (bounds.width - scaledW) * 0.5 + panOffset.x
        let originY = (bounds.height - scaledH) * 0.5 + panOffset.y

        let visibleHeight = max(bounds.height - keyboardOcclusionHeight, 120)
        let naturalBottom = (bounds.height + scaledH) * 0.5
        let cursorInViewX = originX + normalizedCursor.x * scaledW
        let cursorInViewY = originY + normalizedCursor.y * scaledH
        let marginX = min(max(bounds.width * 0.12, 36), 92)
        let topMarginY = min(max(visibleHeight * 0.12, 24), 84)
        let bottomMarginY: CGFloat = keyboardOcclusionHeight > 1.0
            ? min(64, max(visibleHeight * 0.35, 24))
            : topMarginY

        var nextPan = panOffset
        if scaledW > bounds.width + 1.0 {
            if cursorInViewX < marginX {
                nextPan.x += (marginX - cursorInViewX)
            } else if cursorInViewX > bounds.width - marginX {
                nextPan.x -= (cursorInViewX - (bounds.width - marginX))
            }
        }
        if scaledH > visibleHeight + 1.0 || naturalBottom > visibleHeight + 1.0 {
            if cursorInViewY < topMarginY {
                nextPan.y += (topMarginY - cursorInViewY)
            } else if cursorInViewY > visibleHeight - bottomMarginY {
                nextPan.y -= (cursorInViewY - (visibleHeight - bottomMarginY))
            }
        }

        let clamped = clampedPan(nextPan, forScale: zoomScale)
        if abs(clamped.x - panOffset.x) > 0.25 || abs(clamped.y - panOffset.y) > 0.25 {
            panOffset = clamped
            layoutContentLayer(animated: false)
            scheduleViewportReport(immediate: false)
        }
    }

    private func currentVisibleViewportRect() -> ViewportRect {
        let base = fittedBaseRect()
        let scaledW = base.width * zoomScale
        let scaledH = base.height * zoomScale
        guard scaledW > 0, scaledH > 0 else { return .full }

        let visibleHeight = zoomScale > 1.08
            ? max(bounds.height - keyboardOcclusionHeight, 120)
            : bounds.height
        let originX = (bounds.width - scaledW) * 0.5 + panOffset.x
        let originY = (bounds.height - scaledH) * 0.5 + panOffset.y

        let visLeft = max(0.0, Double((0 - originX) / scaledW))
        let visTop = max(0.0, Double((0 - originY) / scaledH))
        let visRight = min(1.0, Double((bounds.width - originX) / scaledW))
        let visBottom = min(1.0, Double((visibleHeight - originY) / scaledH))

        let dpr = Double(window?.screen.scale ?? 3.0)
        return ViewportRect(
            x: visLeft,
            y: visTop,
            w: max(0.05, visRight - visLeft),
            h: max(0.05, visBottom - visTop),
            cssW: Double(bounds.width),
            cssH: Double(visibleHeight),
            dpr: dpr,
            zoom: Double(zoomScale)
        ).clamped()
    }

    private func scheduleViewportReport(immediate: Bool) {
        let rect = currentVisibleViewportRect()
        if let prev = lastReportedViewport,
           abs(prev.x - rect.x) < 0.004,
           abs(prev.y - rect.y) < 0.004,
           abs(prev.w - rect.w) < 0.004,
           abs(prev.h - rect.h) < 0.004,
           !immediate {
            return
        }

        viewportThrottleWorkItem?.cancel()
        let now = CACurrentMediaTime()
        if immediate || (now - lastViewportSentTime) >= 0.14 {
            lastViewportSentTime = now
            lastReportedViewport = rect
            client.sendViewport(rect)
            scheduleZoomedRetinaCrispIfNeeded()
            return
        }

        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let latest = self.currentVisibleViewportRect()
            self.lastViewportSentTime = CACurrentMediaTime()
            self.lastReportedViewport = latest
            self.client.sendViewport(latest)
            self.scheduleZoomedRetinaCrispIfNeeded()
        }
        viewportThrottleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    /// Automatically requests a native 1:1 Retina cropped viewport PNG (`~40–100 KB`) 180ms after pinch/pan settles at `zoomScale > 1.15`.
    private func scheduleZoomedRetinaCrispIfNeeded() {
        zoomCrispWorkItem?.cancel()
        zoomCrispWorkItem = nil
        guard zoomScale > 1.15, client.connectionState.isConnected else { return }

        let item = DispatchWorkItem { [weak self] in
            guard let self, self.zoomScale > 1.15, self.client.connectionState.isConnected else { return }
            let latest = self.currentVisibleViewportRect()
            self.client.sendViewport(latest)
            self.client.requestCrisp(viewport: latest)
        }
        zoomCrispWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: item)
    }

    // MARK: - Direct Multi-Touch (Unified Mac Trackpad) + Non-Locked Indirect Pointer Fallback

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        client.cancelTrackpadInput?()
        onCanvasInteraction?()

        var directTouches = Set<UITouch>()
        for touch in touches {
            if touch.type == .indirectPointer {
                lastIndirectPointerEventTime = CACurrentMediaTime()
                if !isPointerLockedActive,
                   client.connectionState.isConnected,
                   activeIndirectPointerTouch == nil,
                   let (nx, ny) = normalizedPoint(for: touch.location(in: self)) {
                    let button: RemoteMouseButton = (event?.buttonMask.contains(.secondary) == true) ? .right : .left
                    activeIndirectPointerTouch = touch
                    activeIndirectPointerButton = button
                    client.sendMouseMove(nx: nx, ny: ny)
                    client.sendMouseDown(nx: nx, ny: ny, button: button)
                }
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
            if touch.type == .indirectPointer {
                if touch === activeIndirectPointerTouch,
                   !isPointerLockedActive,
                   client.connectionState.isConnected,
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
            if touch.type == .indirectPointer {
                if touch === activeIndirectPointerTouch {
                    let loc = normalizedPoint(for: touch.location(in: self))
                    let nx = loc?.0 ?? client.cursorState.x
                    let ny = loc?.1 ?? client.cursorState.y
                    if !isPointerLockedActive && client.connectionState.isConnected {
                        client.sendMouseMove(nx: nx, ny: ny)
                        client.sendMouseUp(nx: nx, ny: ny, button: activeIndirectPointerButton)
                    }
                    activeIndirectPointerTouch = nil
                }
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
            if touch.type == .indirectPointer {
                if touch === activeIndirectPointerTouch {
                    let loc = normalizedPoint(for: touch.location(in: self))
                    let nx = loc?.0 ?? client.cursorState.x
                    let ny = loc?.1 ?? client.cursorState.y
                    if client.connectionState.isConnected {
                        client.sendMouseUp(nx: nx, ny: ny, button: activeIndirectPointerButton)
                    }
                    activeIndirectPointerTouch = nil
                }
            } else {
                directTouches.insert(touch)
            }
        }

        guard !directTouches.isEmpty else { return }
        touchController.handleTouchesCancelled(directTouches)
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
        var mods: [String] = []
        if uiKey.modifierFlags.contains(.command) { mods.append("cmd") }
        if uiKey.modifierFlags.contains(.control) { mods.append("ctrl") }
        if uiKey.modifierFlags.contains(.alternate) { mods.append("opt") }
        if uiKey.modifierFlags.contains(.shift) { mods.append("shift") }

        switch uiKey.keyCode {
        case .keyboardEscape: return MappedKey(key: "Escape", code: "Escape", modifiers: mods)
        case .keyboardTab: return MappedKey(key: "Tab", code: "Tab", modifiers: mods)
        case .keyboardReturnOrEnter, .keypadEnter: return MappedKey(key: "Enter", code: "Enter", modifiers: mods)
        case .keyboardDeleteOrBackspace: return MappedKey(key: "Backspace", code: "Backspace", modifiers: mods)
        case .keyboardDeleteForward: return MappedKey(key: "Delete", code: "Delete", modifiers: mods)
        case .keyboardSpacebar: return MappedKey(key: " ", code: "Space", modifiers: mods)
        case .keyboardUpArrow: return MappedKey(key: "ArrowUp", code: "ArrowUp", modifiers: mods)
        case .keyboardDownArrow: return MappedKey(key: "ArrowDown", code: "ArrowDown", modifiers: mods)
        case .keyboardLeftArrow: return MappedKey(key: "ArrowLeft", code: "ArrowLeft", modifiers: mods)
        case .keyboardRightArrow: return MappedKey(key: "ArrowRight", code: "ArrowRight", modifiers: mods)
        case .keyboardHome: return MappedKey(key: "Home", code: "Home", modifiers: mods)
        case .keyboardEnd: return MappedKey(key: "End", code: "End", modifiers: mods)
        case .keyboardPageUp: return MappedKey(key: "PageUp", code: "PageUp", modifiers: mods)
        case .keyboardPageDown: return MappedKey(key: "PageDown", code: "PageDown", modifiers: mods)
        case .keyboardF1: return MappedKey(key: "F1", code: "F1", modifiers: mods)
        case .keyboardF2: return MappedKey(key: "F2", code: "F2", modifiers: mods)
        case .keyboardF3: return MappedKey(key: "F3", code: "F3", modifiers: mods)
        case .keyboardF4: return MappedKey(key: "F4", code: "F4", modifiers: mods)
        case .keyboardF5: return MappedKey(key: "F5", code: "F5", modifiers: mods)
        case .keyboardF6: return MappedKey(key: "F6", code: "F6", modifiers: mods)
        case .keyboardF7: return MappedKey(key: "F7", code: "F7", modifiers: mods)
        case .keyboardF8: return MappedKey(key: "F8", code: "F8", modifiers: mods)
        case .keyboardF9: return MappedKey(key: "F9", code: "F9", modifiers: mods)
        case .keyboardF10: return MappedKey(key: "F10", code: "F10", modifiers: mods)
        case .keyboardF11: return MappedKey(key: "F11", code: "F11", modifiers: mods)
        case .keyboardF12: return MappedKey(key: "F12", code: "F12", modifiers: mods)
        case .keyboardHyphen: return MappedKey(key: "-", code: "Minus", modifiers: mods)
        case .keyboardEqualSign: return MappedKey(key: "=", code: "Equal", modifiers: mods)
        case .keyboardOpenBracket: return MappedKey(key: "[", code: "BracketLeft", modifiers: mods)
        case .keyboardCloseBracket: return MappedKey(key: "]", code: "BracketRight", modifiers: mods)
        case .keyboardBackslash: return MappedKey(key: "\\", code: "Backslash", modifiers: mods)
        case .keyboardSemicolon: return MappedKey(key: ";", code: "Semicolon", modifiers: mods)
        case .keyboardQuote: return MappedKey(key: "'", code: "Quote", modifiers: mods)
        case .keyboardGraveAccentAndTilde: return MappedKey(key: "`", code: "Backquote", modifiers: mods)
        case .keyboardComma: return MappedKey(key: ",", code: "Comma", modifiers: mods)
        case .keyboardPeriod: return MappedKey(key: ".", code: "Period", modifiers: mods)
        case .keyboardSlash: return MappedKey(key: "/", code: "Slash", modifiers: mods)
        default:
            break
        }

        let raw = uiKey.keyCode.rawValue
        if raw >= UIKeyboardHIDUsage.keyboardA.rawValue && raw <= UIKeyboardHIDUsage.keyboardZ.rawValue {
            let index = Int(raw - UIKeyboardHIDUsage.keyboardA.rawValue)
            let scalar = UnicodeScalar(65 + index)!
            let upper = String(scalar)
            return MappedKey(key: upper.lowercased(), code: "Key\(upper)", modifiers: mods)
        }

        if raw >= UIKeyboardHIDUsage.keyboard1.rawValue && raw <= UIKeyboardHIDUsage.keyboard9.rawValue {
            let digit = Int(raw - UIKeyboardHIDUsage.keyboard1.rawValue) + 1
            return MappedKey(key: "\(digit)", code: "Digit\(digit)", modifiers: mods)
        }
        if uiKey.keyCode == .keyboard0 {
            return MappedKey(key: "0", code: "Digit0", modifiers: mods)
        }

        return nil
    }
}
