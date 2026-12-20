import Combine
import CoreGraphics
@preconcurrency import CoreMedia
import CryptoKit
import Foundation
import Network
import os
import UIKit

// MARK: - Supporting UI State Models

public enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(stage: String)
    case connected
    case reconnecting(attempt: Int, reason: String)
    case failed(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isActiveOrConnecting: Bool {
        switch self {
        case .connected, .connecting, .reconnecting:
            return true
        case .disconnected, .failed:
            return false
        }
    }

    public var statusLabel: String {
        switch self {
        case .disconnected: return L10n.tr("未连接", "Disconnected")
        case .connecting(let stage): return stage
        case .connected: return L10n.tr("已连接", "Connected")
        case .reconnecting(let attempt, _): return L10n.tr("重连中 (\(attempt))", "Reconnecting (\(attempt))")
        case .failed(let msg): return msg
        }
    }
}

public struct CursorState: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var shape: CursorShape
    public var visible: Bool
    public var isLocalOverride: Bool

    public init(
        x: Double = 0.5,
        y: Double = 0.5,
        shape: CursorShape = .arrow,
        visible: Bool = true,
        isLocalOverride: Bool = false
    ) {
        self.x = x
        self.y = y
        self.shape = shape
        self.visible = visible
        self.isLocalOverride = isLocalOverride
    }
}

public struct CrispTileOverlay: @unchecked Sendable {
    public let image: CGImage
    public let normalizedRect: CGRect
    public let frameId: UInt32

    public var isPartialViewport: Bool {
        normalizedRect.width < 0.99 || normalizedRect.height < 0.99
    }

    public init(image: CGImage, normalizedRect: CGRect, frameId: UInt32) {
        self.image = image
        self.normalizedRect = normalizedRect
        self.frameId = frameId
    }
}

public struct CrispPatch: @unchecked Sendable {
    public let image: CGImage
    public let normalizedRect: CGRect
    public let frameId: UInt32

    public init(image: CGImage, normalizedRect: CGRect, frameId: UInt32) {
        self.image = image
        self.normalizedRect = normalizedRect
        self.frameId = frameId
    }
}

public struct ClientToast: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case info
        case success
        case warning
        case error
    }

    public let id: UUID
    public let kind: Kind
    public let message: String

    public init(id: UUID = UUID(), kind: Kind = .info, message: String) {
        self.id = id
        self.kind = kind
        self.message = message
    }
}

public enum DisplayAdaptationReason: Equatable, Sendable {
    case initialConnect
    case layoutChange

    public var localizedLabel: String {
        switch self {
        case .initialConnect: return L10n.tr("正在适配画面…", "Adapting Display…")
        case .layoutChange: return L10n.tr("正在调整布局…", "Adjusting Layout…")
        }
    }
}

// MARK: - Native iOS Remote Client (`NWConnection` + `NWProtocolWebSocket` + `NWPathMonitor`)

@MainActor
public final class RemoteClient: ObservableObject {
    // MARK: Published Observable State

    @Published public private(set) var connectionState: ConnectionState = .disconnected
    @Published public private(set) var activeHost: SavedMacHost?
    @Published public private(set) var activeTransport: TransportRoute?
    @Published public private(set) var hello: HelloMessage?
    @Published public private(set) var displays: [DisplayInfo] = []
    @Published public private(set) var windows: [WindowInfo] = []
    @Published public private(set) var activeTarget: ActiveTarget?
    @Published public private(set) var stats: StatsMessage?
    /// Non-`@Published` to avoid 60Hz SwiftUI diffing; Telemetry HUD reads it alongside 1Hz `clientFps`/`stats`.
    public private(set) var clientDecodeMs: Double?
    @Published public private(set) var clientFps: Double?
    @Published public private(set) var rttMs: Int?
    @Published public private(set) var qualityMode: QualityMode = .auto
    @Published public private(set) var keepAwake: Bool = true
    @Published public private(set) var permissions: PermissionsSnapshot?
    /// Non-`@Published` to avoid 120Hz SwiftUI diffing; drives `onCursorUpdate` directly.
    public private(set) var cursorState: CursorState = CursorState()
    @Published public private(set) var videoDimensions: CGSize = CGSize(width: 1920, height: 1200)
    @Published public private(set) var latestCrispTile: CrispTileOverlay?
    @Published public private(set) var latestClipboardText: String?
    @Published public private(set) var lastToast: ClientToast?
    @Published public private(set) var activeGestureBadge: String?
    @Published public private(set) var isUsingH264Stream: Bool = false
    @Published public private(set) var isEncrypted: Bool = false
    @Published public private(set) var hasConfirmedVideoFrame: Bool = false
    @Published public private(set) var virtualDisplayActive: Bool = false
    @Published public private(set) var audioEnabled: Bool = false
    @Published public private(set) var isAudioMuted: Bool = true
    @Published public private(set) var privacyModeEnabled: Bool = false
    @Published public var privacyOverrideAlert: Bool = false
    @Published public private(set) var isMacScreenLocked: Bool = false
    @Published public var isPiPActive: Bool = false
    @Published public private(set) var isAudioSessionReadyForPiP: Bool = false
    @Published public private(set) var isAdaptingDisplay: Bool = false
    @Published public private(set) var adaptingDisplayReason: DisplayAdaptationReason = .initialConnect
    @Published public var isObserveOnly: Bool = false {
        willSet {
            // Release any active drag across both full-screen canvas and half-fold trackpad.
            if newValue != isObserveOnly { cancelAllTouchInput() }
        }
    }
    @Published public private(set) var fileTransferProgress: Double?
    @Published public private(set) var pendingMacFileOffer: ClipboardFileOfferMessage?
    @Published public private(set) var incomingFileProgress: Double?
    @Published public var receivedMacFileURL: URL?

    /// True if the currently active Mac host has a Face ID / Touch ID gated unlock password in Keychain.
    public var hasBiometricPasswordForActiveHost: Bool {
        guard let hostID = activeHost?.id else { return false }
        return hostStore.hasBiometricPassword(for: hostID)
    }

    // MARK: Automated Simulator Verification Launch Arguments

    /// Parsed from `-JRAutoConnectURL <url>` launch argument (e.g. `justremote://pair?...` or `http://127.0.0.1:19876/?token=...`).
    public let launchAutoConnectURL: String?
    /// Parsed from `-JRMockHover 1` launch argument so `@verifier` can inspect the Mini-MacBook Hover Deck on Simulator.
    public let launchMockHover: Bool

    // MARK: High-Frequency Direct Video / Cursor Callbacks (60–120Hz zero SwiftUI diffing)

    /// Fallback MainActor callback when `setDirectVideoSampleHandler` is not registered.
    public var onH264SampleBuffer: ((CMSampleBuffer, BinaryFrameHeader) -> Void)?
    /// Delivered on MainActor whenever `latestCrispTile` updates (full Retina tile or cleared).
    public var onFrameImageUpdate: (() -> Void)?
    /// Delivered on MainActor whenever a zero-COW micro-dirty lossless PNG patch (`frameType = 4`) arrives.
    public var onCrispPatch: ((CrispPatch) -> Void)?
    /// Delivered on MainActor at 120Hz for native macOS cursor CALayer rendering.
    public var onCursorUpdate: ((CursorState) -> Void)?
    /// Signals `RemoteCanvasContainer` to flush `AVSampleBufferVideoRenderer` (reconnect / target switch / foreground).
    public var onRequiresDisplayLayerFlush: (() -> Void)?
    /// Visual click ripple callback `(normalizedX, normalizedY, isRightClick)`.
    public var onVisualRipple: ((Double, Double, Bool) -> Void)?
    /// Local canvas pinch. A nil center uses the Mac cursor for indirect input.
    public var onCanvasPinch: ((Double, CGPoint?) -> Void)?
    var cancelTrackpadInput: (() -> Void)?
    var cancelCanvasInput: (() -> Void)?

    public func cancelAllTouchInput() {
        cancelTrackpadInput?()
        cancelCanvasInput?()
    }
    /// Invoked on a clean 3-finger tap anywhere on canvas to toggle the native keyboard.
    public var onToggleKeyboard: (() -> Void)?
    /// Delivered on MainActor strictly after `AVAudioSession` `.playback` (`.moviePlayback`, no `.mixWithOthers`)
    /// is activated so `RemoteCanvasViewController` can initialize / re-invalidate `AVPictureInPictureController`.
    public var onPiPAudioSessionActivated: (() -> Void)?

    // MARK: Dependencies & Private Internals

    public let hostStore: HostStore
    private let videoDecoder = HardwareVideoDecoder()
    private let audioPlayer = AudioPlayer()
    private let decodeQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.decode", qos: .userInteractive)

    private struct HotPathState: @unchecked Sendable {
        var sessionNonce: UInt64 = 0
        var e2ee: E2EESession?
        var connection: NWConnection?
        var directVideoHandler: (@Sendable (CMSampleBuffer, BinaryFrameHeader) -> Bool)?
        var lastNetworkActivityTime: CFAbsoluteTime = 0
        var lastKeyframeRequestTime: CFAbsoluteTime = 0
        var lastVideoWidth: Int = 1920
        var lastVideoHeight: Int = 1200
        var hasActiveCrispTile: Bool = false
        var isAdaptingDisplay: Bool = false
        var isUsingH264Stream: Bool = false
        var fpsWindowStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
        var fpsWindowFrames: Int = 0
        var latestDecodeMs: Double = 0
    }

    private let hotPathLock = OSAllocatedUnfairLock(initialState: HotPathState())

    /// Registers a thread-safe background handler invoked directly on `decodeQueue` (ZERO Main-Thread hop!)
    /// so `RemoteCanvasSurfaceView` can enqueue `CMSampleBuffer` straight into `AVSampleBufferVideoRenderer`.
    /// Return `true` if the renderer accepted the buffer cleanly (`false` triggers MainActor pipeline recovery).
    public nonisolated func setDirectVideoSampleHandler(
        _ handler: (@Sendable (CMSampleBuffer, BinaryFrameHeader) -> Bool)?
    ) {
        hotPathLock.withLockUnchecked { $0.directVideoHandler = handler }
    }

    private let probeSession: URLSession
    private let wsQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.ws", qos: .userInteractive)
    private var wsConnection: NWConnection?
    private var wsConnectTimeoutTask: Task<Void, Never>?
    private var activePairingToken: String = ""
    private var pendingUnpersistedHost: SavedMacHost?
    private var pendingE2EESession: E2EESession?
    private var activeE2EESession: E2EESession?
    private var connectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var livenessWatchdogTask: Task<Void, Never>?
    private var lanUpgradeProbeTask: Task<Void, Never>?
    private var displayAdaptationTimeoutTask: Task<Void, Never>?
    private var displayAdaptationSettleTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var badgeClearTask: Task<Void, Never>?
    private var fileOfferDismissTask: Task<Void, Never>?
    private var incomingFileTimeoutTask: Task<Void, Never>?
    private var outgoingFileResultTimeoutTask: Task<Void, Never>?
    private var activeIncomingFile: IncomingFileTransfer?
    /// Per-chunk inactivity timeout for Mac -> iPhone file fetch (reset on every chunk so slow 5G works smoothly).
    public var incomingFileIdleTimeoutSeconds: TimeInterval = 15.0
    private var lockEpoch: Int = 0

    private final class IncomingFileTransfer {
        let id: String
        let fileName: String
        let expectedBytes: Int
        let tempDirURL: URL
        let fileURL: URL
        var fileHandle: FileHandle?
        var receivedBytes: Int = 0
        var nextExpectedIndex: Int = 0
        var expectedTotalChunks: Int?
        var hasher = SHA256()

        init(id: String, fileName: String, expectedBytes: Int, tempDirURL: URL, fileURL: URL, fileHandle: FileHandle) {
            self.id = id
            self.fileName = fileName
            self.expectedBytes = expectedBytes
            self.tempDirURL = tempDirURL
            self.fileURL = fileURL
            self.fileHandle = fileHandle
        }

        func closeHandle() {
            try? fileHandle?.close()
            fileHandle = nil
        }

        func cleanupFiles() {
            closeHandle()
            try? FileManager.default.removeItem(at: tempDirURL)
        }
    }
    private var autoUnlockEpochTriggered: Int = 0
    private var autoUnlockTask: Task<Void, Never>?

    private var pathMonitor: NWPathMonitor?
    private let pathQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.netpath", qos: .utility)
    private var hasReceivedInitialPath: Bool = false
    private var lastNetworkSatisfied: Bool = true
    private var lastInterfaceTypes: Set<NWInterface.InterfaceType> = []
    private nonisolated(unsafe) var intentObserver: NSObjectProtocol?
    private nonisolated(unsafe) var dictationSuspendObserver: NSObjectProtocol?

    private var sessionNonce: UInt64 = 0
    private var reconnectAttempt: Int = 0
    private var shouldMaintainConnection: Bool = false
    private var isManualDisconnect: Bool = false
    private var isAppInForeground: Bool = true
    private var hasHandledAutoLaunch: Bool = false
    private var sentWoLForSession: Bool = false

    private var lastBaseFrameId: UInt32 = 0
    private var allowHEVCForSession: Bool = true
    private var hevcFailureCount: Int = 0
    private var lastRecoveryRequestTime: CFAbsoluteTime = 0
    private var lastLocalMoveTimestamp: CFAbsoluteTime = 0
    private var desiredVirtualDisplaySize: (width: Int, height: Int, scale: Int)?
    private var appliedVirtualDisplayOnSession: (width: Int, height: Int, scale: Int)?
    private var hasCompletedInitialDisplaySync: Bool = false
    private var expectedDisplayAspectRatio: Double?
    private var adaptationStartFrameId: UInt32 = 0
    private var fpsWindowStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var fpsWindowFrames: Int = 0
    private var lastSentViewport: ViewportRect = .full

    public init(hostStore: HostStore = HostStore(), processArguments: [String] = ProcessInfo.processInfo.arguments) {
        self.hostStore = hostStore

        let pConfig = URLSessionConfiguration.ephemeral
        pConfig.waitsForConnectivity = false
        pConfig.timeoutIntervalForRequest = 2.5
        pConfig.timeoutIntervalForResource = 3.0
        self.probeSession = URLSession(configuration: pConfig)

        self.launchAutoConnectURL = Self.parseArgument("-JRAutoConnectURL", from: processArguments)
        if let hoverVal = Self.parseArgument("-JRMockHover", from: processArguments) {
            self.launchMockHover = (hoverVal == "1" || hoverVal.lowercased() == "true")
        } else {
            self.launchMockHover = processArguments.contains("-JRMockHover")
        }

        self.isAudioMuted = hostStore.preferences.audioMuted
        HapticFeedback.isEnabled = hostStore.preferences.hapticsEnabled
        startNetworkPathMonitor()

        self.intentObserver = NotificationCenter.default.addObserver(
            forName: .justRemoteConnectPrimaryMac,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.connectPrimaryHostFromIntent()
            }
        }

        let playerForDictation = self.audioPlayer
        self.dictationSuspendObserver = NotificationCenter.default.addObserver(
            forName: .justRemoteSuspendAudioForDictation,
            object: nil,
            queue: nil
        ) { _ in
            playerForDictation.suspendSynchronouslyForDictation()
        }
    }

    deinit {
        if let observer = intentObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = dictationSuspendObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        pathMonitor?.cancel()
        wsConnection?.cancel()
        probeSession.invalidateAndCancel()
    }

    // MARK: - Connection Lifecycle

    public func handleAutoLaunchIfNeeded() {
        if !hasHandledAutoLaunch, let autoURL = launchAutoConnectURL {
            hasHandledAutoLaunch = true
            connect(pairingURLString: autoURL)
            return
        }
        if ConnectMacIntent.consumePendingConnectRequest() {
            connectPrimaryHostFromIntent()
        }
    }

    /// Triggered strictly by `ConnectMacIntent` (Siri / Shortcuts / Lock Screen / Action Button).
    public func connectPrimaryHostFromIntent() {
        ConnectMacIntent.clearPendingConnectRequest()
        guard !connectionState.isActiveOrConnecting else { return }
        guard let primary = hostStore.savedHosts.first(where: { !$0.token.isEmpty }) else { return }
        connect(to: primary)
    }

    /// Handles incoming `justremote://pair?...` deep links or scanned QR payloads.
    /// Auth-before-save: holds newly scanned/pasted host as pending and persists/merges into `HostStore`
    /// strictly after encrypted `hello` succeeds so stale/invalid QR codes never overwrite a working Mac.
    @discardableResult
    public func connect(pairingURLString: String) -> Bool {
        guard let parsed = PairingURLParser.parse(pairingURLString) else {
            showToast(.error, L10n.tr("配对链接无效，请重新扫描 Mac 二维码", "Invalid pairing link. Scan the Mac QR code again."))
            return false
        }
        connectInternal(to: parsed, isPendingUnpersisted: true)
        return true
    }

    public func connectManual(baseURL: String, token: String, hostName: String? = nil) {
        guard let normalized = SavedMacHost.normalizeBaseURL(baseURL) else {
            showToast(.error, L10n.tr("请输入有效的 Mac 地址（如 192.168.1.42:9876）", "Enter a valid Mac address (e.g. 192.168.1.42:9876)"))
            return
        }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            showToast(.error, L10n.tr("请输入配对令牌", "Enter the pairing token"))
            return
        }

        let parsedURL = URL(string: normalized)
        let host = parsedURL?.host ?? "Mac"
        let displayName = (hostName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? hostName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : host

        let isBonjour = host.lowercased().hasSuffix(".local")
        let isTS = PairingURLParser.isTailscaleHost(host.lowercased())

        let candidate = SavedMacHost(
            hostName: displayName,
            lanURL: (!isBonjour && !isTS) ? normalized : nil,
            bonjourURL: isBonjour ? normalized : nil,
            tsURL: isTS ? normalized : nil,
            token: cleanToken
        )
        connectInternal(to: candidate, isPendingUnpersisted: true)
    }

    public func connect(to host: SavedMacHost) {
        connectInternal(to: host, isPendingUnpersisted: false)
    }

    private func connectInternal(to host: SavedMacHost, isPendingUnpersisted: Bool) {
        isManualDisconnect = false
        shouldMaintainConnection = true
        reconnectAttempt = 0
        pendingUnpersistedHost = isPendingUnpersisted ? host : nil
        activeHost = host
        lastToast = nil
        sentWoLForSession = false
        hasCompletedInitialDisplaySync = false
        preparePiPAudioSession()
        startConnectionAttempt(for: host, isReconnect: false)
        armDisplayAdaptation(reason: .initialConnect, expectedAspectRatio: nil, timeoutSeconds: 3.0)
    }

    /// Persists the user's settled reading zoom scale for the active Mac host (`1.0×` clears saved zoom).
    public func savePreferredZoomScale(_ scale: Double) {
        guard let hostId = activeHost?.id else { return }
        let normalized: Double? = scale > 1.05 ? min(scale, 4.0) : nil
        activeHost?.preferredZoomScale = normalized
        hostStore.updatePreferredZoomScale(normalized, for: hostId)
    }

    /// Activates the `.playback` (`moviePlayback`, no `.mixWithOthers`) audio session before
    /// `AVPictureInPictureController` initializes so automatic inline PiP is immediately eligible.
    public func preparePiPAudioSession() {
        audioPlayer.activatePiPAudioSession { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.shouldMaintainConnection else { return }
                self.isAudioSessionReadyForPiP = true
                self.onPiPAudioSessionActivated?()
            }
        }
    }

    /// Synchronously suspends Mac audio playback before `VoiceDictationEngine` switches
    /// `AVAudioSession` to `.playAndRecord` so two `AVAudioEngine` instances never collide.
    public func suspendAudioForDictation() {
        audioPlayer.suspendSynchronouslyForDictation()
    }

    /// Restores `.playback` (`.moviePlayback`) audio session & Mac audio engine cleanly
    /// immediately after keyboard-free `VoiceDictationEngine` finishes recording.
    public func restoreAudioAfterDictation() {
        guard shouldMaintainConnection else { return }
        preparePiPAudioSession()
        if connectionState.isConnected && audioEnabled {
            audioPlayer.setMuted(isAudioMuted)
            audioPlayer.start()
        }
    }

    public func disconnect() {
        isManualDisconnect = true
        shouldMaintainConnection = false
        reconnectAttempt = 0
        sessionNonce &+= 1
        tearDownSocket(clearState: true)
        connectionState = .disconnected
        pendingUnpersistedHost = nil
        activeHost = nil
        activeTransport = nil
        lastToast = nil
        activeGestureBadge = nil
    }

    public func handleScenePhase(isActive: Bool) {
        let wasBackground = !isAppInForeground
        isAppInForeground = isActive

        if isActive && wasBackground {
            guard shouldMaintainConnection, let host = activeHost else { return }
            if connectionState.isConnected {
                if isPiPActive {
                    // Returning from live PiP: video pipeline stayed live; just verify liveness & audio.
                    armLivenessWatchdog(reason: L10n.tr("网络已恢复，正在重连", "Connection stale after resume"))
                } else {
                    // Re-arm `.playback` audio session so automatic inline PiP stays ready even if another app took audio focus.
                    preparePiPAudioSession()
                    // Recover hardware AVSampleBufferVideoRenderer cleanly after iOS background suspension,
                    // and verify socket liveness within 1.2s so stale TCP connections trigger instant reconnect.
                    videoDecoder.reset(clearParameterSets: false)
                    onRequiresDisplayLayerFlush?()
                    sendAction(.requestKeyframe)
                    requestCrisp(viewport: lastSentViewport)
                    armLivenessWatchdog(reason: L10n.tr("网络已恢复，正在重连", "Connection stale after resume"))
                }
                if audioEnabled {
                    audioPlayer.setMuted(isAudioMuted)
                    audioPlayer.start()
                }
                scheduleAutoUnlockIfNeeded()
            } else {
                reconnectAttempt = 0
                startConnectionAttempt(for: host, isReconnect: true)
            }
        } else if !isActive {
            // Keep AVAudioSession + audioPlayer alive while connected so iOS automatic PiP
            // starts smoothly when switching to WeChat / Home Screen and streams live in background.
            if !isPiPActive {
                livenessWatchdogTask?.cancel()
                livenessWatchdogTask = nil
            }
            if !connectionState.isConnected {
                audioPlayer.stop(deactivateSession: true)
            }
        }
    }

    /// Call when `AVSampleBufferVideoRenderer` reports `requiresFlushToResumeDecoding` or `.failed`.
    /// Preserves the last rendered crisp tile during recovery (zero black flash) and automatically
    /// falls back from HEVC to H.264 if hardware HEVC decode fails on the device.
    public func reportVideoRendererFailure(encoding: BinaryFrameEncoding? = nil) {
        hasConfirmedVideoFrame = false
        let now = CFAbsoluteTimeGetCurrent()

        if encoding == .hevcAnnexB && allowHEVCForSession {
            hevcFailureCount += 1
            if hevcFailureCount >= 1 {
                negotiateH264Fallback()
                return
            }
        }

        videoDecoder.reset(clearParameterSets: false)
        onRequiresDisplayLayerFlush?()

        guard connectionState.isConnected, (now - lastRecoveryRequestTime) >= 0.35 else { return }
        lastRecoveryRequestTime = now
        sendAction(.requestKeyframe)
    }

    public func recoverVideoPipeline() {
        reportVideoRendererFailure(encoding: nil)
    }

    /// Called by `RemoteCanvasContainer` strictly AFTER `AVSampleBufferVideoRenderer.enqueue` succeeds
    /// with healthy renderer status — ensures `crispTileLayer` is never hidden over a black/failed video layer.
    public func confirmVideoFrameDisplayed(frameId: UInt32) {
        hasConfirmedVideoFrame = true
        hevcFailureCount = 0
        if let tile = latestCrispTile, frameId > tile.frameId {
            latestCrispTile = nil
            hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = false }
            videoDecoder.invalidateCrispBacking()
            onFrameImageUpdate?()
        }
        checkDisplayAdaptationComplete(frameId: frameId)
    }

    /// Raises the frosted glass transition veil immediately when iPhone Duo rotates or folds/unfolds
    /// (before the debounced `setVirtualDisplay` resize completes) so old-aspect frames never flash.
    public func beginLayoutAdaptation(expectedAspectRatio: Double? = nil) {
        guard connectionState.isConnected else { return }
        armDisplayAdaptation(
            reason: hasCompletedInitialDisplaySync ? .layoutChange : .initialConnect,
            expectedAspectRatio: expectedAspectRatio,
            timeoutSeconds: 2.0
        )
    }

    private func armDisplayAdaptation(
        reason: DisplayAdaptationReason,
        expectedAspectRatio: Double?,
        timeoutSeconds: Double = 2.0
    ) {
        displayAdaptationSettleTask?.cancel()
        displayAdaptationSettleTask = nil
        adaptingDisplayReason = reason
        isAdaptingDisplay = true
        hotPathLock.withLockUnchecked { $0.isAdaptingDisplay = true }
        if let expectedAspectRatio, expectedAspectRatio > 0 {
            expectedDisplayAspectRatio = expectedAspectRatio
        }
        adaptationStartFrameId = lastBaseFrameId

        let armedNonce = sessionNonce
        displayAdaptationTimeoutTask?.cancel()
        displayAdaptationTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled, let self, self.sessionNonce == armedNonce else { return }
            self.finishDisplayAdaptationImmediately()
        }
    }

    private func checkDisplayAdaptationComplete(frameId: UInt32) {
        guard isAdaptingDisplay, connectionState.isConnected else { return }
        guard videoDimensions.width > 0, videoDimensions.height > 0 else { return }

        // Ignore frames that were already in flight before the adaptation request was sent.
        if frameId <= adaptationStartFrameId && adaptationStartFrameId > 0 {
            return
        }

        if activeTarget?.type != .window, let expected = expectedDisplayAspectRatio, expected > 0 {
            let actual = Double(videoDimensions.width) / Double(videoDimensions.height)
            let relativeDiff = abs(actual - expected) / max(expected, 0.01)
            guard relativeDiff <= 0.08 else { return }
        }

        // Start the 60ms CoreAnimation commit lift timer ONCE on the very first aspect-matched frame;
        // never cancel/reset it on subsequent 60fps video frames!
        guard displayAdaptationSettleTask == nil else { return }
        let armedNonce = sessionNonce
        displayAdaptationSettleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self, self.sessionNonce == armedNonce else { return }
            self.finishDisplayAdaptationImmediately()
        }
    }

    private func finishDisplayAdaptationImmediately() {
        displayAdaptationTimeoutTask?.cancel()
        displayAdaptationTimeoutTask = nil
        displayAdaptationSettleTask?.cancel()
        displayAdaptationSettleTask = nil
        isAdaptingDisplay = false
        hotPathLock.withLockUnchecked { $0.isAdaptingDisplay = false }
        hasCompletedInitialDisplaySync = true
        expectedDisplayAspectRatio = nil
    }

    private func negotiateH264Fallback() {
        allowHEVCForSession = false
        hasConfirmedVideoFrame = false
        videoDecoder.reset(clearParameterSets: true)
        onRequiresDisplayLayerFlush?()
        guard connectionState.isConnected else { return }
        lastRecoveryRequestTime = CFAbsoluteTimeGetCurrent()
        sendControl(ClientMessageEncoder.ClientHelloMessage(
            capabilities: ClientHelloCapabilitiesPayload(
                webcodecs: true,
                hevc: false,
                h264Profiles: ["avc1.640032", "avc1.640028"],
                decoupledCursor: true,
                dirtyRects: true
            )
        ))
        sendAction(.requestKeyframe)
    }

    /// Requests macOS to enable/resize or disable an adaptive Retina HiDPI virtual display matching
    /// iPhone Duo's live viewport aspect ratio (zero black bars, zero stretching).
    /// Automatically remembered and re-applied on reconnect.
    public func setVirtualDisplay(enabled: Bool, width: Int, height: Int, scale: Double = 2.0) {
        let clampedW = max(640, min(1920, width)) & ~1
        let clampedH = max(640, min(1920, height)) & ~1
        let clampedScale = max(1, min(3, Int(scale.rounded())))

        if enabled {
            let target = (width: clampedW, height: clampedH, scale: clampedScale)
            let targetAspect = Double(clampedW) / Double(clampedH)
            desiredVirtualDisplaySize = target
            guard connectionState.isConnected else {
                if isAdaptingDisplay {
                    expectedDisplayAspectRatio = targetAspect
                }
                return
            }
            if let applied = appliedVirtualDisplayOnSession,
               applied.width == target.width,
               applied.height == target.height,
               applied.scale == target.scale {
                return
            }
            let prev = appliedVirtualDisplayOnSession
            let shouldShowVeil: Bool
            if !hasCompletedInitialDisplaySync || prev == nil {
                shouldShowVeil = true
            } else if let prev {
                let prevAspect = Double(prev.width) / Double(prev.height)
                let aspectDelta = abs(targetAspect - prevAspect) / max(prevAspect, 0.01)
                let sizeDelta = max(abs(target.width - prev.width), abs(target.height - prev.height))
                shouldShowVeil = aspectDelta > 0.06 || sizeDelta > 40
            } else {
                shouldShowVeil = false
            }
            appliedVirtualDisplayOnSession = target
            if shouldShowVeil {
                armDisplayAdaptation(
                    reason: hasCompletedInitialDisplaySync ? .layoutChange : .initialConnect,
                    expectedAspectRatio: targetAspect,
                    timeoutSeconds: 2.0
                )
            }
        } else {
            desiredVirtualDisplaySize = nil
            appliedVirtualDisplayOnSession = nil
            guard connectionState.isConnected else { return }
        }

        sendAction(.setVirtualDisplay, params: [
            "enabled": enabled ? "true" : "false",
            "width": "\(clampedW)",
            "height": "\(clampedH)",
            "scale": "\(clampedScale)"
        ])
    }

    /// Toggles Mac system audio forwarding (`frameType = 5`, 48kHz stereo AAC-LC ADTS).
    public func setAudio(enabled: Bool, muteMac: Bool = true) {
        audioEnabled = enabled
        if enabled {
            audioPlayer.setMuted(isAudioMuted)
            audioPlayer.start()
        } else {
            audioPlayer.stop(deactivateSession: false)
        }
        sendAction(.setAudio, params: [
            "enabled": enabled ? "true" : "false",
            "muteMac": muteMac ? "true" : "false"
        ])
    }

    /// Toggles Mac system audio capture & forwarding (Audio defaults OFF to save battery/5G
    /// and leave Mac speakers untouched until explicitly enabled; keeps `.playback` PiP session active).
    public func toggleAudioMute() {
        isAudioMuted.toggle()
        hostStore.preferences.audioMuted = isAudioMuted
        audioPlayer.setMuted(isAudioMuted)
        if connectionState.isConnected {
            let wantAudio = !isAudioMuted
            setAudio(enabled: wantAudio, muteMac: wantAudio)
        }
        HapticFeedback.selection()
    }

    /// Toggles Mac fail-safe privacy curtain mode (physical Mac screens pitch-black, remote stream clear).
    public func setPrivacyMode(enabled: Bool) {
        privacyModeEnabled = enabled
        if enabled {
            privacyOverrideAlert = false
        }
        sendAction(.setPrivacyMode, params: [
            "enabled": enabled ? "true" : "false"
        ])
    }

    public func dismissPrivacyOverrideAlert() {
        privacyOverrideAlert = false
    }

    /// Notifies Mac host to switch between live continuous HEVC/H.264 streaming (for iOS PiP)
    /// and crisp Retina micro-dirty PNG mode (when returning to full-screen).
    public func setPiPMode(_ enabled: Bool) {
        isPiPActive = enabled
        guard connectionState.isConnected else { return }
        sendAction(.setPiPMode, params: ["enabled": enabled ? "true" : "false"])
        if !enabled {
            requestCrisp(viewport: lastSentViewport)
        }
    }

    // MARK: - Protocol Control Actions

    public func selectTarget(_ target: ActiveTarget) {
        cancelAllTouchInput()
        activeTarget = target
        hasConfirmedVideoFrame = false
        latestCrispTile = nil
        hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = false }
        videoDecoder.invalidateCrispBacking()
        videoDecoder.reset(clearParameterSets: false)
        onRequiresDisplayLayerFlush?()
        sendControl(ClientMessageEncoder.SelectTargetMessage(target: target))
    }

    public func sendViewport(_ rect: ViewportRect) {
        let clamped = rect.clamped()
        lastSentViewport = clamped
        sendControl(ClientMessageEncoder.ViewportMessage(rect: clamped))
    }

    public func sendMouseMove(nx: Double, ny: Double) {
        guard !isObserveOnly else { return }
        let cx = clamp01(nx)
        let cy = clamp01(ny)
        lastLocalMoveTimestamp = CFAbsoluteTimeGetCurrent()
        cursorState.x = cx
        cursorState.y = cy
        cursorState.isLocalOverride = true
        onCursorUpdate?(cursorState)
        sendControl(ClientMessageEncoder.MouseMoveMessage(x: cx, y: cy))
    }

    public func sendMouseDown(nx: Double, ny: Double, button: RemoteMouseButton = .left) {
        guard !isObserveOnly else { return }
        let cx = clamp01(nx)
        let cy = clamp01(ny)
        sendControl(ClientMessageEncoder.MouseButtonMessage(type: "mouseDown", x: cx, y: cy, button: button))
    }

    public func sendMouseUp(nx: Double, ny: Double, button: RemoteMouseButton = .left) {
        guard !isObserveOnly else { return }
        let cx = clamp01(nx)
        let cy = clamp01(ny)
        sendControl(ClientMessageEncoder.MouseButtonMessage(type: "mouseUp", x: cx, y: cy, button: button))
    }

    public func sendClick(nx: Double, ny: Double, button: RemoteMouseButton = .left, clickCount: Int = 1) {
        guard !isObserveOnly else { return }
        let cx = clamp01(nx)
        let cy = clamp01(ny)
        sendControl(ClientMessageEncoder.ClickMessage(x: cx, y: cy, button: button, clickCount: clickCount))
    }

    public func sendRightClick(nx: Double, ny: Double) {
        guard !isObserveOnly else { return }
        let cx = clamp01(nx)
        let cy = clamp01(ny)
        sendControl(ClientMessageEncoder.RightClickMessage(x: cx, y: cy))
    }

    public func sendScroll(
        nx: Double,
        ny: Double,
        dx: Double,
        dy: Double,
        phase: RemoteScrollPhase = .none,
        momentumPhase: RemoteMomentumScrollPhase = .none
    ) {
        guard !isObserveOnly else { return }
        sendControl(ClientMessageEncoder.ScrollMessage(
            x: clamp01(nx),
            y: clamp01(ny),
            dx: dx,
            dy: dy,
            phase: phase,
            momentumPhase: momentumPhase
        ))
    }

    public func sendKeyDown(key: String, code: String, modifiers: [String] = []) {
        guard !isObserveOnly else { return }
        sendControl(ClientMessageEncoder.KeyMessage(type: "keyDown", key: key, code: code, modifiers: modifiers))
    }

    public func sendKeyUp(key: String, code: String, modifiers: [String] = []) {
        guard !isObserveOnly else { return }
        sendControl(ClientMessageEncoder.KeyMessage(type: "keyUp", key: key, code: code, modifiers: modifiers))
    }

    public func sendKeyCombo(key: String, code: String, modifiers: [String] = []) {
        guard !isObserveOnly else { return }
        sendControl(ClientMessageEncoder.KeyMessage(type: "keyCombo", key: key, code: code, modifiers: modifiers))
    }

    /// Injects committed UTF-8 text from the native iOS keyboard, third-party IME, or voice dictation
    /// directly onto Mac via atomic clipboard paste (optionally pressing Return when `submit == true`).
    public func sendText(_ text: String, submit: Bool = false) {
        guard !isObserveOnly, !text.isEmpty else { return }
        sendControl(ClientMessageEncoder.PromptInjectMessage(text: text, submit: submit))
    }

    /// Atomically deletes `deleteCount` trailing characters on Mac and injects `insertText`
    /// within a single serialized FIFO operation (zero duplication during streaming Voice ASR revisions).
    public func sendTextDiff(deleteCount: Int, insertText: String) {
        guard !isObserveOnly else { return }
        let clampedDelete = max(0, deleteCount)
        if clampedDelete == 0 && insertText.isEmpty {
            return
        }
        if clampedDelete == 1 && insertText.isEmpty {
            sendKeyCombo(key: "Backspace", code: "Backspace", modifiers: [])
            return
        }
        sendControl(ClientMessageEncoder.PromptInjectMessage(
            text: insertText,
            submit: false,
            deleteCount: clampedDelete > 0 ? clampedDelete : nil
        ))
    }

    public func setQuality(_ mode: QualityMode) {
        qualityMode = mode
        sendControl(ClientMessageEncoder.SetQualityMessage(mode: mode))
    }

    public func requestCrisp(viewport: ViewportRect? = nil) {
        sendControl(ClientMessageEncoder.RequestCrispMessage(viewport: viewport?.clamped()))
    }

    /// Writes `text` to the Mac clipboard and pastes (`⌘V`) at the focused Mac cursor in one step.
    /// Text MUST be supplied directly from Apple's native `PasteButton` so iOS
    /// never triggers a system "Allow Paste" permission alert.
    public func pasteClipboardToMac(_ text: String) {
        guard !isObserveOnly, !text.isEmpty else { return }
        sendControl(ClientMessageEncoder.ClipboardSetMessage(text: text, paste: true))
        HapticFeedback.light()
    }

    /// Writes an image from native `PasteButton` to the Mac clipboard as PNG (`<= 6 MB`) and pastes (`⌘V`).
    public func pasteImageToMac(_ rawData: Data) {
        guard !isObserveOnly, connectionState.isConnected, !rawData.isEmpty else { return }
        let maxBytes = 6 * 1024 * 1024
        let expectedNonce = sessionNonce

        Task { [weak self] in
            let pngData: Data? = await Task.detached(priority: .userInitiated) {
                Self.preparePNGData(from: rawData, maxBytes: maxBytes)
            }.value
            guard let self, self.sessionNonce == expectedNonce, self.connectionState.isConnected, !self.isObserveOnly else {
                return
            }
            guard let pngData, !pngData.isEmpty else {
                self.showToast(.warning, L10n.tr("图片过大或格式不受支持", "Image too large or unsupported"))
                return
            }
            let b64 = pngData.base64EncodedString()
            self.sendControl(ClientMessageEncoder.ClipboardImageSetMessage(dataBase64: b64, paste: true))
            HapticFeedback.light()
        }
    }

    /// Authenticates via Face ID / Touch ID and types the saved Mac unlock password directly via
    /// encrypted v1.3 `typePassword` (defaults to `submit: false` so accidental taps never press Return
    /// in a chat box; verifies host & session identity AFTER biometric completion).
    public func sendBiometricPassword(submit: Bool = false) async {
        guard !isObserveOnly, connectionState.isConnected, let host = activeHost else { return }
        let startHostID = host.id
        let startNonce = sessionNonce
        let bioKind = KeychainStore.currentBiometricKind()
        do {
            let reason = bioKind.authReason(hostName: host.hostName)
            guard let password = try await hostStore.loadBiometricPassword(for: startHostID, reason: reason),
                  !password.isEmpty else {
                return
            }
            guard connectionState.isConnected,
                  !isObserveOnly,
                  activeHost?.id == startHostID,
                  sessionNonce == startNonce else {
                return
            }
            // Extra safety: auto-Return (`submit: true`) ONLY fires into a verified macOS Lock Screen.
            if submit && !isMacScreenLocked {
                return
            }
            sendControl(ClientMessageEncoder.TypePasswordMessage(password: password, submit: submit))
            HapticFeedback.light()
        } catch let err as KeychainError where err == .authenticationCancelled {
            // User cancelled biometric prompt silently — no noisy error toast.
        } catch {
            showToast(.warning, bioKind.failureToast())
        }
    }

    /// Streams a user-selected file (`<= 50 MB`) from native `.fileImporter` in 512 KB chunks straight
    /// to Mac's `~/Downloads` folder over v1.3 E2EE.
    public func sendFileToMac(url: URL, revealInFinder: Bool = false) async {
        guard connectionState.isConnected else { return }
        let didStartScope = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope { url.stopAccessingSecurityScopedResource() }
        }

        let maxBytes = 50 * 1024 * 1024
        let chunkBytes = 512 * 1024

        let fileSize: Int
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if values.isDirectory == true {
                showToast(.warning, L10n.tr("暂不支持直接发送文件夹", "Folders are not supported yet"))
                return
            }
            fileSize = values.fileSize ?? 0
        } catch {
            showToast(.warning, L10n.tr("无法读取所选文件", "Cannot read selected file"))
            return
        }

        guard fileSize > 0, fileSize <= maxBytes else {
            showToast(.warning, L10n.tr("文件大小需在 50 MB 以内", "File must be 50 MB or smaller"))
            return
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            showToast(.warning, L10n.tr("无法打开所选文件", "Cannot open selected file"))
            return
        }
        defer { try? handle.close() }

        let transferID = UUID().uuidString
        let fileName = url.lastPathComponent.isEmpty ? "SharedFile" : url.lastPathComponent
        let activeNonce = sessionNonce

        fileTransferProgress = 0.02
        sendControl(ClientMessageEncoder.FileDropStartMessage(
            id: transferID,
            fileName: fileName,
            totalBytes: fileSize
        ))

        var chunkIndex = 0
        var bytesSent = 0
        var hasher = SHA256()
        let pacingNs: UInt64 = (activeTransport == .tailscale) ? 10_000_000 : 2_000_000
        while bytesSent < fileSize {
            guard sessionNonce == activeNonce, connectionState.isConnected else {
                fileTransferProgress = nil
                return
            }
            let toRead = min(chunkBytes, fileSize - bytesSent)
            let chunk: Data
            do {
                guard let readData = try handle.read(upToCount: toRead), !readData.isEmpty else {
                    break
                }
                chunk = readData
            } catch {
                fileTransferProgress = nil
                showToast(.warning, L10n.tr("文件读取中断", "File read interrupted"))
                return
            }

            hasher.update(data: chunk)
            let encoded = chunk.base64EncodedString()
            sendControl(ClientMessageEncoder.FileDropChunkMessage(
                id: transferID,
                index: chunkIndex,
                dataBase64: encoded
            ))
            chunkIndex += 1
            bytesSent += chunk.count
            fileTransferProgress = min(0.95, Double(bytesSent) / Double(max(fileSize, 1)))
            if bytesSent < fileSize {
                try? await Task.sleep(nanoseconds: pacingNs)
            }
        }

        guard sessionNonce == activeNonce, connectionState.isConnected else {
            fileTransferProgress = nil
            return
        }
        guard bytesSent == fileSize else {
            fileTransferProgress = nil
            showToast(.warning, L10n.tr("文件读取不完整，请重试", "File changed during read, please retry"))
            return
        }
        let digestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        sendControl(ClientMessageEncoder.FileDropFinishMessage(
            id: transferID,
            revealInFinder: revealInFinder,
            sha256: digestHex
        ))
        outgoingFileResultTimeoutTask?.cancel()
        outgoingFileResultTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, self.sessionNonce == activeNonce else { return }
            if self.fileTransferProgress != nil {
                self.fileTransferProgress = nil
                self.showToast(.warning, L10n.tr("文件保存确认超时，请检查 Mac 下载目录", "File transfer confirmation timed out"))
            }
        }
    }

    public nonisolated static func isActionAllowedInObserveOnly(_ action: HostAction) -> Bool {
        switch action {
        case .requestKeyframe, .setPiPMode, .setVirtualDisplay, .setAudio,
             .setPrivacyMode, .setKeepAwake, .refreshTargets, .wakeDisplay:
            return true
        case .missionControl, .appExpose, .spaceLeft, .spaceRight,
             .showDesktop, .launchpad, .zoomIn, .zoomOut, .lockScreen:
            return false
        }
    }

    public func sendAction(_ action: HostAction, params: [String: String] = [:]) {
        if isObserveOnly && !Self.isActionAllowedInObserveOnly(action) {
            return
        }
        sendControl(ClientMessageEncoder.ActionMessage(name: action.rawValue, params: params))
    }

    public func setKeepAwake(_ enabled: Bool) {
        keepAwake = enabled
        sendAction(.setKeepAwake, params: ["enabled": enabled ? "true" : "false"])
    }

    /// Convenience bridge: dispatches any `GestureAction` emitted by `MacGestureEngine`.
    public func dispatchGestureAction(_ action: GestureAction) {
        switch action {
        case .canvasPinch(let scaleDelta, let center):
            onCanvasPinch?(scaleDelta, center)
        case _ where isObserveOnly:
            return
        case .mouseMove(let nx, let ny):
            sendMouseMove(nx: nx, ny: ny)
        case .mouseDown(let nx, let ny, let button):
            sendMouseDown(nx: nx, ny: ny, button: button)
        case .mouseUp(let nx, let ny, let button):
            sendMouseUp(nx: nx, ny: ny, button: button)
        case .click(let nx, let ny, let button, let clickCount):
            sendClick(nx: nx, ny: ny, button: button, clickCount: clickCount)
        case .rightClick(let nx, let ny):
            sendRightClick(nx: nx, ny: ny)
        case .scroll(let nx, let ny, let dx, let dy, let phase, let momentumPhase):
            sendScroll(nx: nx, ny: ny, dx: dx, dy: dy, phase: phase, momentumPhase: momentumPhase)
        case .hostAction(let hostAction):
            sendAction(hostAction)
        case .toggleKeyboard:
            onToggleKeyboard?()
        case .haptic(let style):
            HapticFeedback.trigger(style)
        case .visualRipple(let nx, let ny, let isRightClick):
            onVisualRipple?(nx, ny, isRightClick)
        case .gestureBadge(let label):
            showGestureBadge(label)
        }
    }

    // MARK: - LAN-First -> Bonjour -> Tailscale Probing & WebSocket Connection

    private func startConnectionAttempt(for host: SavedMacHost, isReconnect: Bool) {
        tearDownSocket(clearState: false)
        sessionNonce &+= 1
        let nonce = sessionNonce

        if !isReconnect {
            connectionState = .connecting(stage: L10n.tr("正在连接…", "Connecting…"))
        }

        let isPureCellular = hasReceivedInitialPath
            && lastInterfaceTypes.contains(.cellular)
            && !lastInterfaceTypes.contains(.wifi)
            && !lastInterfaceTypes.contains(.wiredEthernet)
        let rawCandidates = host.probeCandidates
        let candidates: [SavedMacHost.ProbeCandidate] = isPureCellular
            ? rawCandidates.sorted { ($0.transport == .tailscale ? 0 : 1) < ($1.transport == .tailscale ? 0 : 1) }
            : rawCandidates
        guard !candidates.isEmpty else {
            connectionState = .failed(L10n.tr("未配置可用的 Mac 地址", "No reachable Mac address configured"))
            return
        }

        let session = probeSession
        let attemptIndex = reconnectAttempt
        connectTask = Task { [weak self] in
            guard let self else { return }

            var selected = await Self.selectBestCandidate(candidates: candidates, session: session)
            guard !Task.isCancelled, self.sessionNonce == nonce else { return }

            // Zero-Config LAN Wake-on-LAN: only send on Wi-Fi/wired (useless on pure cellular 5G).
            if selected == nil, !isPureCellular, !self.sentWoLForSession, let mac = host.macAddress, !mac.isEmpty {
                self.sentWoLForSession = true
                self.connectionState = .connecting(stage: L10n.tr("正在唤醒 Mac…", "Waking Mac…"))
                _ = await Task.detached(priority: .utility) {
                    WakeOnLAN.sendMagicPacket(macAddress: mac)
                }.value
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled, self.sessionNonce == nonce else { return }
                selected = await Self.selectBestCandidate(candidates: candidates, session: session)
                guard !Task.isCancelled, self.sessionNonce == nonce else { return }
            }

            let fallbackCandidate = candidates[attemptIndex % candidates.count]
            let chosen = selected ?? fallbackCandidate

            if !isReconnect {
                self.connectionState = .connecting(stage: L10n.tr("正在连接…", "Connecting…"))
            }
            self.activeTransport = chosen.transport
            self.openWebSocket(candidate: chosen, token: host.token, nonce: nonce)
        }
    }

    private nonisolated static func selectBestCandidate(
        candidates: [SavedMacHost.ProbeCandidate],
        session: URLSession
    ) async -> SavedMacHost.ProbeCandidate? {
        guard candidates.count > 1 else {
            return candidates.first
        }

        for candidate in candidates {
            let timeoutSec: TimeInterval = (candidate.transport == .lan || candidate.transport == .bonjour) ? 0.6 : 2.2
            if await probeCandidate(baseURL: candidate.baseURL, timeout: timeoutSec, session: session) {
                return candidate
            }
        }
        return nil
    }

    private nonisolated static func probeCandidate(
        baseURL: String,
        timeout: TimeInterval,
        session: URLSession
    ) async -> Bool {
        guard let url = URL(string: "\(baseURL)/api/ping") else { return false }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = timeout

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return false
            }
            let decoded = try JSONDecoder().decode(PingAPIResponse.self, from: data)
            return decoded.ok
        } catch {
            return false
        }
    }

    private func openWebSocket(
        candidate: SavedMacHost.ProbeCandidate,
        token: String,
        nonce: UInt64
    ) {
        guard let wsURL = Self.makeWebSocketURL(
            baseURL: candidate.baseURL,
            transportHint: candidate.transport.wireTransportHint
        ) else {
            handleConnectionFailure(reason: L10n.tr("WebSocket 地址格式错误", "Invalid WebSocket address."), nonce: nonce)
            return
        }

        videoDecoder.reset(clearParameterSets: true)
        onRequiresDisplayLayerFlush?()
        lastBaseFrameId = 0
        isUsingH264Stream = false
        isEncrypted = false
        hasConfirmedVideoFrame = false
        allowHEVCForSession = true
        hevcFailureCount = 0
        lastRecoveryRequestTime = 0
        activePairingToken = token
        pendingE2EESession = nil
        activeE2EESession = nil

        let isTLS = (wsURL.scheme?.lowercased() == "wss")
        let params = Self.makeWebSocketParameters(isTLS: isTLS)
        let connection = NWConnection(to: .url(wsURL), using: params)
        self.wsConnection = connection
        hotPathLock.withLockUnchecked { state in
            state.sessionNonce = nonce
            state.e2ee = nil
            state.connection = connection
            state.isUsingH264Stream = false
            state.lastKeyframeRequestTime = 0
            state.fpsWindowStart = CFAbsoluteTimeGetCurrent()
            state.fpsWindowFrames = 0
        }

        wsConnectTimeoutTask?.cancel()
        wsConnectTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.sessionNonce == nonce,
                  !self.connectionState.isConnected else {
                return
            }
            self.handleConnectionFailure(reason: L10n.tr("连接超时", "Connection timed out"), nonce: nonce)
        }

        // Wait for TCP + WS upgrade `.ready`, then receive Protocol v1.3 `authChallenge` before sending encrypted `clientHello`.
        connection.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionNonce == nonce else { return }
                switch state {
                case .ready:
                    self.wsConnectTimeoutTask?.cancel()
                    self.wsConnectTimeoutTask = nil
                    self.receiveNextNWMessage(connection: connection, nonce: nonce)
                    self.startPingLoop(nonce: nonce)
                case .waiting(let error):
                    // Only fail fast on explicit port refusal; let transient Local Network permission prompts
                    // or Tailscale WireGuard path wakeups settle within `wsConnectTimeoutTask` (10s).
                    if case .posix(.ECONNREFUSED) = error {
                        self.handleConnectionFailure(reason: Self.describeNWError(error), nonce: nonce)
                    }
                case .failed(let error):
                    self.handleConnectionFailure(reason: Self.describeNWError(error), nonce: nonce)
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }
        connection.start(queue: wsQueue)
    }

    /// Builds Apple-native `Network.framework` WebSocket parameters with `TCP_NODELAY` (no Nagle coalescing
    /// on 40B mouse/scroll/key events) and `.interactiveVideo` WMM `AC_VI` QoS priority.
    public nonisolated static func makeWebSocketParameters(isTLS: Bool) -> NWParameters {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.keepaliveInterval = 5
        tcpOptions.keepaliveCount = 3
        tcpOptions.connectionTimeout = 8

        let params = NWParameters(tls: isTLS ? NWProtocolTLS.Options() : nil, tcp: tcpOptions)
        params.serviceClass = .interactiveVideo
        params.expiredDNSBehavior = .allow

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 16 * 1024 * 1024
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        return params
    }

    /// Builds the v1.3 WebSocket URL (`ws(s)://<host>/ws?v=1.3&transport=...`) with zero plaintext token in URL.
    public nonisolated static func makeWebSocketURL(
        baseURL: String,
        transportHint: String
    ) -> URL? {
        guard var components = URLComponents(string: baseURL) else { return nil }
        let scheme = components.scheme?.lowercased() ?? "http"
        components.scheme = (scheme == "https" || scheme == "wss") ? "wss" : "ws"
        components.path = "/ws"
        components.queryItems = [
            URLQueryItem(name: "v", value: "1.3"),
            URLQueryItem(name: "transport", value: transportHint)
        ]
        return components.url
    }

    private nonisolated func receiveNextNWMessage(connection: NWConnection, nonce: UInt64) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            let opcode = wsMeta?.opcode
            let closeCode = wsMeta?.closeCode

            if let error {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sessionNonce == nonce else { return }
                    self.handleConnectionFailure(reason: Self.describeNWError(error), nonce: nonce)
                }
                return
            }

            if opcode == .close {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sessionNonce == nonce else { return }
                    if let closeCode, Self.isFatalAuthCloseCode(closeCode) {
                        self.shouldMaintainConnection = false
                    }
                    self.handleConnectionFailure(reason: Self.describeNWCloseCode(closeCode), nonce: nonce)
                }
                return
            }

            if opcode == .ping || opcode == .pong {
                let isCurrent = self.hotPathLock.withLockUnchecked { state -> Bool in
                    guard state.sessionNonce == nonce else { return false }
                    state.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent()
                    return true
                }
                if isCurrent {
                    self.receiveNextNWMessage(connection: connection, nonce: nonce)
                }
                return
            }

            guard let payload = data else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sessionNonce == nonce else { return }
                    self.handleConnectionFailure(reason: L10n.tr("连接已中断", "Connection interrupted"), nonce: nonce)
                }
                return
            }

            let snapshot = self.hotPathLock.withLockUnchecked { state -> (valid: Bool, e2ee: E2EESession?) in
                guard state.sessionNonce == nonce else { return (false, nil) }
                return (true, state.e2ee)
            }
            guard snapshot.valid else { return }

            if let e2ee = snapshot.e2ee {
                // Post-auth fast path on serial `wsQueue`: decrypt AES-256-GCM strictly in FIFO order OFF Main Thread!
                if opcode == .binary {
                    do {
                        let (innerOpcode, plaintext) = try e2ee.open(envelope: payload)
                        self.hotPathLock.withLockUnchecked { state in
                            if state.sessionNonce == nonce {
                                state.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent()
                            }
                        }
                        self.receiveNextNWMessage(connection: connection, nonce: nonce)
                        switch innerOpcode {
                        case .jsonText:
                            if let text = String(data: plaintext, encoding: .utf8) {
                                DispatchQueue.main.async { [weak self] in
                                    guard let self, self.sessionNonce == nonce else { return }
                                    self.handleTextMessage(text, nonce: nonce)
                                }
                            }
                        case .binaryFrame:
                            self.handleBinaryFrameOffMain(plaintext, nonce: nonce)
                        }
                    } catch {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.sessionNonce == nonce else { return }
                            self.handleConnectionFailure(reason: L10n.tr("端到端加密校验失败，连接已重置", "Couldn’t verify the encrypted message. The connection was reset."), nonce: nonce)
                        }
                    }
                } else if opcode == .text {
                    // Reject unencrypted plaintext frames once E2EE is established.
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.sessionNonce == nonce else { return }
                        self.handleConnectionFailure(reason: L10n.tr("检测到未加密报文，已中断连接", "Disconnected after receiving an unencrypted message."), nonce: nonce)
                    }
                } else {
                    self.receiveNextNWMessage(connection: connection, nonce: nonce)
                }
                return
            }

            // Pre-auth handshake: process synchronously on MainActor before re-arming receive so `authOk`
            // installs `hotPathLock.e2ee` strictly before the first post-auth encrypted frame is read.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionNonce == nonce else { return }
                if opcode == .text, let text = String(data: payload, encoding: .utf8) {
                    self.handleHandshakeTextMessage(text, nonce: nonce)
                } else if opcode == .binary {
                    self.handleConnectionFailure(reason: L10n.tr("握手阶段收到非法二进制数据", "Received invalid data while establishing the connection."), nonce: nonce)
                    return
                }
                if self.sessionNonce == nonce {
                    self.receiveNextNWMessage(connection: connection, nonce: nonce)
                }
            }
        }
    }

    private func startPingLoop(nonce: UInt64) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.5))
                guard let self, self.sessionNonce == nonce, self.connectionState.isConnected else {
                    continue
                }
                self.sendControl(ClientMessageEncoder.PingMessage())
            }
        }
    }

    // MARK: - Protocol v1.3 E2EE Handshake & Message Handling

    private func handleHandshakeTextMessage(_ text: String, nonce: UInt64) {
        guard let message = ServerMessage.decode(from: text) else { return }

        switch message {
        case .authChallenge(let challenge):
            do {
                let result = try E2EESession.beginClientHandshake(
                    challenge: challenge,
                    pairingToken: activePairingToken
                )
                pendingE2EESession = result.session
                sendPlaintextHandshake(result.responseMessage)
            } catch {
                shouldMaintainConnection = false
                handleConnectionFailure(reason: L10n.tr("端到端加密握手初始化失败", "Couldn’t start an encrypted connection."), nonce: nonce)
            }

        case .authOk(let ok):
            guard let pending = pendingE2EESession else {
                shouldMaintainConnection = false
                handleConnectionFailure(reason: L10n.tr("无效的加密握手状态", "Unexpected state during encrypted connection setup."), nonce: nonce)
                return
            }
            do {
                try pending.verifyServerProof(ok.serverProof)
                activeE2EESession = pending
                pendingE2EESession = nil
                isEncrypted = true
                hotPathLock.withLockUnchecked { state in
                    if state.sessionNonce == nonce {
                        state.e2ee = pending
                        state.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent()
                    }
                }

                // Negotiate 60fps Hardware VideoToolbox HEVC (with automatic H.264 fallback) + 120Hz decoupled cursor!
                sendControl(ClientMessageEncoder.ClientHelloMessage(
                    capabilities: ClientHelloCapabilitiesPayload(
                        webcodecs: true,
                        hevc: allowHEVCForSession,
                        h264Profiles: ["avc1.640032", "avc1.640028"],
                        decoupledCursor: true,
                        dirtyRects: true
                    )
                ))
                sendViewport(lastSentViewport)
            } catch {
                shouldMaintainConnection = false
                handleConnectionFailure(reason: L10n.tr("服务端身份校验失败，请重新配对", "Couldn’t verify your Mac. Pair it again."), nonce: nonce)
            }

        case .error(let err):
            let message = L10n.serverError(err)
            showToast(.error, message)
            if err.code == "unauthorized" || err.code == "rate_limited" {
                shouldMaintainConnection = false
                connectionState = .failed(message)
                tearDownSocket(clearState: false)
            }

        default:
            shouldMaintainConnection = false
            handleConnectionFailure(reason: L10n.tr("服务端未启用 v1.3 端到端加密协议", "Your Mac doesn’t support the v1.3 encrypted connection. Update JustRemote on your Mac."), nonce: nonce)
        }
    }

    private func handleTextMessage(_ text: String, nonce: UInt64) {
        guard let message = ServerMessage.decode(from: text) else { return }

        switch message {
        case .authChallenge, .authOk:
            break

        case .hello(let payload):
            hello = payload
            displays = payload.displays
            windows = payload.windows
            activeTarget = payload.activeTarget
            updateVirtualDisplayActiveFlag()
            qualityMode = payload.qualityMode
            keepAwake = payload.keepAwake ?? true
            permissions = payload.permissions
            audioEnabled = payload.audioEnabled ?? false
            privacyModeEnabled = payload.privacyModeEnabled ?? false
            privacyOverrideAlert = false
            preparePiPAudioSession()
            if audioEnabled {
                audioPlayer.setMuted(isAudioMuted)
                audioPlayer.start()
            } else {
                audioPlayer.stop(deactivateSession: false)
            }
            if let macNatural = payload.macNaturalScroll {
                hostStore.preferences.naturalScroll = macNatural
            }
            reconnectAttempt = 0
            hotPathLock.withLockUnchecked { $0.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent() }
            connectionState = .connected
            appliedVirtualDisplayOnSession = nil
            if let desired = desiredVirtualDisplaySize {
                setVirtualDisplay(
                    enabled: true,
                    width: desired.width,
                    height: desired.height,
                    scale: Double(desired.scale)
                )
            } else if isAdaptingDisplay {
                armDisplayAdaptation(reason: .initialConnect, expectedAspectRatio: expectedDisplayAspectRatio, timeoutSeconds: 2.2)
            }
            // Auto-enable Privacy Mode on connect; keep Audio OFF by default (only enable if user previously unmuted).
            if !privacyModeEnabled {
                setPrivacyMode(enabled: true)
            }
            if !isAudioMuted && !audioEnabled {
                setAudio(enabled: true, muteMac: true)
            } else if isAudioMuted && audioEnabled {
                setAudio(enabled: false, muteMac: false)
            }
            if isPiPActive {
                sendAction(.setPiPMode, params: ["enabled": "true"])
            }
            // Auth-before-save: only persist newly scanned/pasted Mac into HostStore once encrypted `hello` succeeds!
            if let pending = pendingUnpersistedHost, pending.id == activeHost?.id {
                let persisted = hostStore.upsertHost(pending)
                pendingUnpersistedHost = nil
                activeHost = persisted
            }
            if let hostId = activeHost?.id {
                hostStore.updateHostMetadata(id: hostId, from: payload)
                if let refreshed = hostStore.savedHosts.first(where: { $0.id == hostId }) {
                    activeHost = refreshed
                }
            }
            applyScreenLockState(locked: payload.screenLocked ?? false, isFreshConnect: true)
            HapticFeedback.trigger(.success)

        case .targetsUpdate(let update):
            displays = update.displays
            windows = update.windows
            activeTarget = update.activeTarget
            updateVirtualDisplayActiveFlag()

        case .stats(let st):
            stats = st
            qualityMode = st.qualityMode
            if let ka = st.keepAwake { keepAwake = ka }
            if let serverRtt = st.rttMs {
                rttMs = serverRtt
            }

        case .cursor(let cur):
            let now = CFAbsoluteTimeGetCurrent()
            let keepLocalPos = (now - lastLocalMoveTimestamp) < 0.12
            cursorState.shape = cur.shape
            cursorState.visible = cur.visible
            if !keepLocalPos {
                cursorState.x = clamp01(cur.x)
                cursorState.y = clamp01(cur.y)
                cursorState.isLocalOverride = false
            }
            onCursorUpdate?(cursorState)

        case .pong(let pong):
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let measured = max(0, Int(nowMs - pong.ts))
            rttMs = measured

        case .promptAck(let ack):
            // Routine text injection must remain 100% silent; only warn on real injection failure.
            if !ack.ok {
                showToast(.warning, L10n.tr("文本输入失败", "Text injection failed"))
            }

        case .clipboardSync(let sync):
            applyClipboardSync(sync)

        case .clipboardAck:
            break

        case .actionResult(let res):
            if let ka = res.keepAwake { keepAwake = ka }
            if let ae = res.audioEnabled {
                audioEnabled = ae
                if ae {
                    audioPlayer.setMuted(isAudioMuted)
                    audioPlayer.start()
                } else {
                    audioPlayer.stop(deactivateSession: false)
                }
            }
            if let pm = res.privacyModeEnabled {
                privacyModeEnabled = pm
                if pm { privacyOverrideAlert = false }
            }
            if res.name == HostAction.setVirtualDisplay.rawValue && res.ok {
                updateVirtualDisplayActiveFlag()
            }
            if !res.ok {
                if res.name == HostAction.setAudio.rawValue {
                    audioEnabled = false
                    audioPlayer.stop(deactivateSession: false)
                } else if res.name == HostAction.setPrivacyMode.rawValue {
                    privacyModeEnabled = false
                } else if res.name == HostAction.setVirtualDisplay.rawValue {
                    // Don't hold the frosted veil waiting for a virtual display that failed to create.
                    expectedDisplayAspectRatio = nil
                    finishDisplayAdaptationImmediately()
                }
                showToast(.warning, L10n.hostMessage(res.message))
            }

        case .privacyState(let state):
            applyPrivacyState(state)

        case .screenLockState(let state):
            applyScreenLockState(locked: state.locked, isFreshConnect: false)

        case .fileDropResult(let res):
            outgoingFileResultTimeoutTask?.cancel()
            outgoingFileResultTimeoutTask = nil
            fileTransferProgress = nil
            if res.ok {
                let name = res.savedName ?? "File"
                showToast(.success, L10n.tr("已传至 Mac 下载文件夹：\(name)", "Saved to Mac Downloads: \(name)"))
                HapticFeedback.trigger(.success)
            } else {
                showToast(.warning, res.message.isEmpty ? L10n.tr("文件传输失败", "File transfer failed") : L10n.hostMessage(res.message))
            }

        case .clipboardFileOffer(let offer):
            applyClipboardFileOffer(offer)

        case .fileFetchChunk(let chunk):
            handleIncomingFileChunk(chunk)

        case .fileFetchResult(let result):
            handleIncomingFileResult(result)

        case .error(let err):
            let message = L10n.serverError(err)
            showToast(.error, message)
            if err.code == "unauthorized" {
                shouldMaintainConnection = false
                connectionState = .failed(message)
                tearDownSocket(clearState: false)
            }

        case .unknown:
            break
        }
    }

    private nonisolated func sendControlDirect<T: Encodable>(_ message: T, nonce: UInt64) {
        let target = hotPathLock.withLockUnchecked { state -> (NWConnection, E2EESession)? in
            guard state.sessionNonce == nonce,
                  let conn = state.connection,
                  let e2ee = state.e2ee else {
                return nil
            }
            return (conn, e2ee)
        }
        guard let (conn, e2ee) = target,
              let json = ClientMessageEncoder.encodeJSON(message),
              let envelope = try? e2ee.seal(opcode: .jsonText, plaintext: Data(json.utf8)) else {
            return
        }
        let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let ctx = NWConnection.ContentContext(identifier: "jr-e2ee", metadata: [meta])
        conn.send(content: envelope, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    private nonisolated func handleBinaryFrameOffMain(_ data: Data, nonce: UInt64) {
        let decoder = videoDecoder
        let player = audioPlayer
        decodeQueue.async { [weak self] in
            guard let self else { return }
            guard let parsed = BinaryFrameParser.parse(data) else { return }

            // Fast path: AAC-LC ADTS audio frames never touch the Main Thread.
            if parsed.header.frameType == .audioFrame {
                if parsed.header.encoding == .aacADTS {
                    player.enqueueADTS(parsed.payload)
                }
                return
            }

            // S2C Mac -> iPhone Universal Image Clipboard (`frameType = 6`, PNG <= 6 MB): write silently.
            if parsed.header.frameType == .clipboardImage {
                if parsed.header.encoding == .png,
                   !parsed.payload.isEmpty,
                   parsed.payload.count <= 6 * 1024 * 1024 {
                    let pngCopy = Data(parsed.payload)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.sessionNonce == nonce else { return }
                        if let img = UIImage(data: pngCopy) {
                            UIPasteboard.general.image = img
                        }
                    }
                }
                return
            }

            let header = parsed.header
            let event = decoder.decode(frame: parsed)

            if case .awaitingKeyframe = event {
                // Throttled immediate keyframe recovery instead of silently acking dropped P-frames for 4s!
                let shouldRequest = self.hotPathLock.withLockUnchecked { state -> Bool in
                    guard state.sessionNonce == nonce else { return false }
                    let now = CFAbsoluteTimeGetCurrent()
                    if (now - state.lastKeyframeRequestTime) >= 0.35 {
                        state.lastKeyframeRequestTime = now
                        return true
                    }
                    return false
                }
                if shouldRequest {
                    self.sendControlDirect(
                        ClientMessageEncoder.ActionMessage(name: HostAction.requestKeyframe.rawValue, params: [:]),
                        nonce: nonce
                    )
                }
                return
            }

            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

            // Zero-Main-Thread fast path for hardware HEVC/H.264 video frames!
            if case .videoSample(let sampleBuffer, let h, let decodeMs) = event {
                let directHandler = self.hotPathLock.withLockUnchecked { state in
                    state.sessionNonce == nonce ? state.directVideoHandler : nil
                }
                if let directHandler {
                    let accepted = directHandler(sampleBuffer, h)
                    self.sendControlDirect(
                        ClientMessageEncoder.AckMessage(
                            frameId: h.frameId,
                            frameType: h.frameType.rawValue,
                            receivedAt: nowMs,
                            decodeMs: decodeMs
                        ),
                        nonce: nonce
                    )

                    let newW = Int(h.displayW)
                    let newH = Int(h.displayH)
                    let syncPlan = self.hotPathLock.withLockUnchecked { state -> (
                        needsMainSync: Bool,
                        dimsChanged: Bool,
                        fpsToPublish: Double?,
                        decodeMs: Double
                    ) in
                        guard state.sessionNonce == nonce else { return (false, false, nil, decodeMs) }
                        let dimsChanged = newW > 0 && newH > 0 && (state.lastVideoWidth != newW || state.lastVideoHeight != newH)
                        if dimsChanged {
                            state.lastVideoWidth = newW
                            state.lastVideoHeight = newH
                        }
                        state.latestDecodeMs = decodeMs
                        state.fpsWindowFrames += 1
                        let now = CFAbsoluteTimeGetCurrent()
                        let elapsed = now - state.fpsWindowStart
                        var fpsToPublish: Double? = nil
                        if elapsed >= 1.0 {
                            fpsToPublish = Double(state.fpsWindowFrames) / elapsed
                            state.fpsWindowFrames = 0
                            state.fpsWindowStart = now
                        }
                        let needsMain = !accepted
                            || dimsChanged
                            || state.hasActiveCrispTile
                            || state.isAdaptingDisplay
                            || !state.isUsingH264Stream
                            || fpsToPublish != nil
                        if accepted {
                            state.isUsingH264Stream = true
                        }
                        return (needsMain, dimsChanged, fpsToPublish, decodeMs)
                    }

                    if syncPlan.needsMainSync {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.sessionNonce == nonce else { return }
                            if syncPlan.dimsChanged {
                                self.videoDimensions = CGSize(width: newW, height: newH)
                            }
                            if !self.isUsingH264Stream {
                                self.isUsingH264Stream = true
                            }
                            self.lastBaseFrameId = h.frameId
                            self.clientDecodeMs = syncPlan.decodeMs
                            if let fps = syncPlan.fpsToPublish {
                                self.clientFps = fps
                            }
                            if accepted {
                                self.confirmVideoFrameDisplayed(frameId: h.frameId)
                            } else {
                                self.reportVideoRendererFailure(encoding: h.encoding)
                            }
                        }
                    }
                    return
                }
            }

            // Crisp tiles, zero-COW micro-dirty patches, or fallback MainActor video delivery.
            let measuredDecodeMs: Double?
            switch event {
            case .videoSample(_, _, let ms), .crispTile(_, _, _, let ms), .crispPatch(_, _, _, let ms):
                measuredDecodeMs = ms
            case .awaitingKeyframe, .none:
                measuredDecodeMs = nil
            }

            self.sendControlDirect(
                ClientMessageEncoder.AckMessage(
                    frameId: header.frameId,
                    frameType: header.frameType.rawValue,
                    receivedAt: nowMs,
                    decodeMs: measuredDecodeMs
                ),
                nonce: nonce
            )

            guard let event else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionNonce == nonce else { return }
                let newSize = CGSize(width: Int(header.displayW), height: Int(header.displayH))
                if newSize.width > 0, newSize.height > 0, self.videoDimensions != newSize {
                    self.videoDimensions = newSize
                    self.hotPathLock.withLockUnchecked { state in
                        state.lastVideoWidth = Int(header.displayW)
                        state.lastVideoHeight = Int(header.displayH)
                    }
                }

                switch event {
                case .videoSample(let sampleBuffer, let h, let decodeMs):
                    self.isUsingH264Stream = true
                    self.hotPathLock.withLockUnchecked { $0.isUsingH264Stream = true }
                    self.lastBaseFrameId = h.frameId
                    self.onH264SampleBuffer?(sampleBuffer, h)
                    self.recordPresentedFrame(decodeMs: decodeMs)

                case .crispTile(let img, let h, let normRect, let decodeMs):
                    // Explicit zoom/pan crisp requests (`isForcedCrisp`) must never be dropped
                    // if a tiny video delta raced ahead over 5G/Tailscale.
                    if h.isForcedCrisp || h.frameId >= self.lastBaseFrameId {
                        let effectiveFrameId = max(h.frameId, self.lastBaseFrameId)
                        self.latestCrispTile = CrispTileOverlay(
                            image: img,
                            normalizedRect: normRect,
                            frameId: effectiveFrameId
                        )
                        self.hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = true }
                        self.clientDecodeMs = decodeMs
                        self.onFrameImageUpdate?()
                        self.checkDisplayAdaptationComplete(frameId: effectiveFrameId)
                    }

                case .crispPatch(let img, let h, let normRect, let decodeMs):
                    if self.latestCrispTile != nil && h.frameId >= self.lastBaseFrameId {
                        self.onCrispPatch?(CrispPatch(
                            image: img,
                            normalizedRect: normRect,
                            frameId: h.frameId
                        ))
                        self.recordPresentedFrame(decodeMs: decodeMs)
                    }

                case .awaitingKeyframe:
                    break
                }
            }
        }
    }

    private func recordPresentedFrame(decodeMs: Double) {
        clientDecodeMs = decodeMs
        fpsWindowFrames += 1
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - fpsWindowStart
        if elapsed >= 1.0 {
            clientFps = Double(fpsWindowFrames) / elapsed
            fpsWindowFrames = 0
            fpsWindowStart = now
        }
    }

    // MARK: - Reconnection & Network Path Monitoring

    private func handleConnectionFailure(reason: String, nonce: UInt64) {
        guard sessionNonce == nonce, !isManualDisconnect else { return }
        tearDownSocket(clearState: false)

        guard shouldMaintainConnection, let host = activeHost else {
            connectionState = .failed(reason)
            return
        }

        reconnectAttempt += 1
        connectionState = .reconnecting(attempt: reconnectAttempt, reason: reason)

        let delaySeconds = min(pow(1.6, Double(reconnectAttempt - 1)), 6.0)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, self.shouldMaintainConnection else { return }
            self.startConnectionAttempt(for: host, isReconnect: true)
        }
    }

    private func armLivenessWatchdog(reason: String, timeoutSeconds: Double = 1.2) {
        guard connectionState.isConnected, shouldMaintainConnection else { return }
        let armedNonce = sessionNonce
        let armedAt = CFAbsoluteTimeGetCurrent()
        sendControl(ClientMessageEncoder.PingMessage())

        livenessWatchdogTask?.cancel()
        livenessWatchdogTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled, let self else { return }
            guard self.sessionNonce == armedNonce,
                  self.connectionState.isConnected,
                  self.shouldMaintainConnection else {
                return
            }
            let latestActivity = self.hotPathLock.withLockUnchecked { $0.lastNetworkActivityTime }
            if latestActivity < armedAt {
                self.handleConnectionFailure(reason: reason, nonce: armedNonce)
            }
        }
    }

    private func probeLanHotUpgradeIfNeeded(host: SavedMacHost) {
        guard connectionState.isConnected, activeTransport == .tailscale else { return }
        let lanCandidates = host.probeCandidates.filter { $0.transport == .lan || $0.transport == .bonjour }
        guard !lanCandidates.isEmpty else { return }

        let targetNonce = sessionNonce
        let targetHostId = host.id
        let session = probeSession

        lanUpgradeProbeTask?.cancel()
        lanUpgradeProbeTask = Task { [weak self] in
            // Allow Wi-Fi DHCP / local route table a brief moment to settle.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            guard self.sessionNonce == targetNonce,
                  self.connectionState.isConnected,
                  self.activeTransport == .tailscale,
                  self.activeHost?.id == targetHostId else {
                return
            }

            for candidate in lanCandidates {
                if await Self.probeCandidate(baseURL: candidate.baseURL, timeout: 0.6, session: session) {
                    guard !Task.isCancelled,
                          self.sessionNonce == targetNonce,
                          self.connectionState.isConnected,
                          self.activeTransport == .tailscale,
                          self.activeHost?.id == targetHostId else {
                        return
                    }
                    self.reconnectAttempt = 0
                    self.startConnectionAttempt(for: host, isReconnect: true)
                    return
                }
            }
        }
    }

    private func startNetworkPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            var interfaces = Set<NWInterface.InterfaceType>()
            for candidate: NWInterface.InterfaceType in [.wifi, .cellular, .wiredEthernet, .other] {
                if path.usesInterfaceType(candidate) {
                    interfaces.insert(candidate)
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let hadInitialPath = self.hasReceivedInitialPath
                let satisfiedChanged = satisfied != self.lastNetworkSatisfied
                let interfacesChanged = interfaces != self.lastInterfaceTypes
                self.hasReceivedInitialPath = true
                self.lastNetworkSatisfied = satisfied
                self.lastInterfaceTypes = interfaces

                guard hadInitialPath, satisfied, self.shouldMaintainConnection,
                      (self.isAppInForeground || self.isPiPActive),
                      let host = self.activeHost else {
                    return
                }

                if !self.connectionState.isConnected {
                    if satisfiedChanged || interfacesChanged {
                        self.reconnectAttempt = 0
                        self.startConnectionAttempt(for: host, isReconnect: true)
                    }
                } else if interfacesChanged {
                    // Wi-Fi <-> 5G handover: immediately probe socket liveness (1.2s fast failover).
                    self.armLivenessWatchdog(reason: L10n.tr("网络已切换，正在无缝重连", "Network changed, reconnecting"))
                    // If Wi-Fi returned while running over Tailscale, silently probe LAN for hot-upgrade.
                    if interfaces.contains(.wifi) && self.activeTransport == .tailscale {
                        self.probeLanHotUpgradeIfNeeded(host: host)
                    }
                }
            }
        }
        monitor.start(queue: pathQueue)
        self.pathMonitor = monitor
    }

    // MARK: - Utilities

    private func sendPlaintextHandshake<T: Encodable>(_ message: T) {
        guard let conn = wsConnection,
              let json = ClientMessageEncoder.encodeJSON(message) else {
            return
        }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "jr-handshake", metadata: [meta])
        conn.send(content: Data(json.utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func sendControl<T: Encodable>(_ message: T) {
        guard let conn = wsConnection,
              let e2ee = activeE2EESession,
              let json = ClientMessageEncoder.encodeJSON(message),
              let envelope = try? e2ee.seal(opcode: .jsonText, plaintext: Data(json.utf8)) else {
            return
        }
        let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let ctx = NWConnection.ContentContext(identifier: "jr-e2ee", metadata: [meta])
        conn.send(content: envelope, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func tearDownSocket(clearState: Bool) {
        cancelAllTouchInput()
        connectTask?.cancel()
        connectTask = nil
        wsConnectTimeoutTask?.cancel()
        wsConnectTimeoutTask = nil
        pingTask?.cancel()
        pingTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        livenessWatchdogTask?.cancel()
        livenessWatchdogTask = nil
        lanUpgradeProbeTask?.cancel()
        lanUpgradeProbeTask = nil
        displayAdaptationTimeoutTask?.cancel()
        displayAdaptationTimeoutTask = nil
        displayAdaptationSettleTask?.cancel()
        displayAdaptationSettleTask = nil
        fileOfferDismissTask?.cancel()
        fileOfferDismissTask = nil
        incomingFileTimeoutTask?.cancel()
        incomingFileTimeoutTask = nil
        outgoingFileResultTimeoutTask?.cancel()
        outgoingFileResultTimeoutTask = nil
        activeIncomingFile?.cleanupFiles()
        activeIncomingFile = nil
        incomingFileProgress = nil
        pendingMacFileOffer = nil
        autoUnlockTask?.cancel()
        autoUnlockTask = nil
        isMacScreenLocked = false

        wsConnection?.stateUpdateHandler = nil
        wsConnection?.cancel()
        wsConnection = nil
        pendingE2EESession = nil
        activeE2EESession = nil
        hotPathLock.withLockUnchecked { state in
            state.e2ee = nil
            state.connection = nil
            state.isUsingH264Stream = false
            if clearState {
                state.hasActiveCrispTile = false
                state.isAdaptingDisplay = false
            }
        }
        isEncrypted = false
        hasConfirmedVideoFrame = false
        appliedVirtualDisplayOnSession = nil
        audioPlayer.stop(deactivateSession: clearState)
        videoDecoder.reset(clearParameterSets: clearState)

        if clearState {
            hello = nil
            displays = []
            windows = []
            activeTarget = nil
            virtualDisplayActive = false
            desiredVirtualDisplaySize = nil
            audioEnabled = false
            privacyModeEnabled = false
            privacyOverrideAlert = false
            isMacScreenLocked = false
            lockEpoch = 0
            autoUnlockEpochTriggered = 0
            isPiPActive = false
            isAudioSessionReadyForPiP = false
            isAdaptingDisplay = false
            isObserveOnly = false
            fileTransferProgress = nil
            hasCompletedInitialDisplaySync = false
            expectedDisplayAspectRatio = nil
            adaptationStartFrameId = 0
            stats = nil
            clientDecodeMs = nil
            clientFps = nil
            rttMs = nil
            latestCrispTile = nil
            isUsingH264Stream = false
            onRequiresDisplayLayerFlush?()
        }
    }

    private func showToast(_ kind: ClientToast.Kind, _ message: String) {
        lastToast = ClientToast(kind: kind, message: message)
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self?.lastToast = nil
        }
    }

    private func showGestureBadge(_ label: String) {
        activeGestureBadge = label
        badgeClearTask?.cancel()
        badgeClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.activeGestureBadge = nil
        }
    }

    private nonisolated static func parseArgument(_ flag: String, from args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else {
            return nil
        }
        return args[idx + 1]
    }

    private nonisolated static func isFatalAuthCloseCode(_ closeCode: NWProtocolWebSocket.CloseCode) -> Bool {
        switch closeCode {
        case .privateCode(let code):
            return code == 4001 || code == 4029
        case .protocolCode(.policyViolation):
            return true
        default:
            return false
        }
    }

    private nonisolated static func describeNWCloseCode(_ closeCode: NWProtocolWebSocket.CloseCode?) -> String {
        guard let closeCode else {
            return L10n.tr("连接已中断", "Connection interrupted")
        }
        switch closeCode {
        case .privateCode(4001), .protocolCode(.policyViolation):
            return L10n.tr("配对令牌无效", "Invalid pairing token")
        case .privateCode(4029):
            return L10n.tr("验证失败过多，请稍后重试", "Too many failed attempts")
        default:
            return L10n.tr("连接已中断", "Connection interrupted")
        }
    }

    private nonisolated static func describeNWError(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            switch code {
            case .ETIMEDOUT:
                return L10n.tr("连接超时", "Connection timed out")
            case .ECONNREFUSED, .EHOSTUNREACH, .EHOSTDOWN:
                return L10n.tr("无法访问 Mac", "Cannot reach Mac")
            case .ENETUNREACH, .ENETDOWN:
                return L10n.tr("无网络连接", "No network connection")
            default:
                break
            }
        case .dns:
            return L10n.tr("无法访问 Mac", "Cannot reach Mac")
        default:
            break
        }
        return L10n.tr("连接已中断", "Connection interrupted")
    }

    /// Silently writes Mac-synced text into `UIPasteboard.general` (Universal Clipboard behavior: zero toast/alert).
    public func applyClipboardSync(_ sync: ClipboardSyncMessage) {
        guard !sync.text.isEmpty else { return }
        latestClipboardText = sync.text
        UIPasteboard.general.string = sync.text
    }

    // MARK: - Mac -> iPhone On-Demand File Fetch (AirDrop-Style via Mac `⌘C`)

    public nonisolated static func sanitizeIncomingFileName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "JustRemoteFile" }
        let base = URL(fileURLWithPath: trimmed).lastPathComponent
        let replaced = base
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if replaced.isEmpty || replaced == "." || replaced == ".." || replaced == "_" {
            return "JustRemoteFile"
        }
        return String(replaced.prefix(180))
    }

    public func applyClipboardFileOffer(_ offer: ClipboardFileOfferMessage) {
        guard !offer.id.isEmpty, offer.totalBytes > 0, offer.totalBytes <= 50 * 1024 * 1024 else { return }
        // Don't interrupt an active download banner; otherwise show calm auto-dismissing offer pill.
        guard activeIncomingFile == nil else { return }
        pendingMacFileOffer = offer
        fileOfferDismissTask?.cancel()
        let offerID = offer.id
        fileOfferDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8.5))
            guard !Task.isCancelled, let self else { return }
            if self.pendingMacFileOffer?.id == offerID {
                self.pendingMacFileOffer = nil
            }
        }
    }

    public func dismissMacFileOffer() {
        fileOfferDismissTask?.cancel()
        fileOfferDismissTask = nil
        pendingMacFileOffer = nil
    }

    public func fetchPendingMacFile() {
        guard connectionState.isConnected, let offer = pendingMacFileOffer else { return }
        dismissMacFileOffer()
        beginIncomingFileTransfer(for: offer, sendRequest: true)
    }

    /// Starts local temp-file assembly for a Mac file offer (also callable directly by unit tests).
    public func beginIncomingFileTransfer(for offer: ClipboardFileOfferMessage, sendRequest: Bool) {
        let safeName = Self.sanitizeIncomingFileName(offer.fileName)
        let dirURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("JustRemoteInbox", isDirectory: true)
            .appendingPathComponent(offer.id, isDirectory: true)
        let fileURL = dirURL.appendingPathComponent(safeName, isDirectory: false)

        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: fileURL)

            activeIncomingFile?.cleanupFiles()
            activeIncomingFile = IncomingFileTransfer(
                id: offer.id,
                fileName: safeName,
                expectedBytes: offer.totalBytes,
                tempDirURL: dirURL,
                fileURL: fileURL,
                fileHandle: handle
            )
            incomingFileProgress = 0.02
            armIncomingFileTimeout(for: offer.id)
            if sendRequest {
                HapticFeedback.light()
                sendControl(ClientMessageEncoder.FileFetchRequestMessage(id: offer.id))
            }
        } catch {
            try? FileManager.default.removeItem(at: dirURL)
            showToast(.warning, L10n.tr("无法准备本地文件缓存", "Could not prepare local file cache"))
        }
    }

    private func armIncomingFileTimeout(for transferID: String) {
        incomingFileTimeoutTask?.cancel()
        let timeoutSeconds = max(incomingFileIdleTimeoutSeconds, 0.05)
        incomingFileTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled, let self else { return }
            guard let transfer = self.activeIncomingFile, transfer.id == transferID else { return }
            transfer.cleanupFiles()
            self.activeIncomingFile = nil
            self.incomingFileProgress = nil
            self.incomingFileTimeoutTask = nil
            HapticFeedback.trigger(.warning)
            self.showToast(.warning, L10n.tr("文件获取超时，请重试", "File download timed out"))
        }
    }

    public func clearReceivedMacFile() {
        if let url = receivedMacFileURL {
            receivedMacFileURL = nil
            let parentDir = url.deletingLastPathComponent()
            if parentDir.deletingLastPathComponent().lastPathComponent == "JustRemoteInbox" {
                try? FileManager.default.removeItem(at: parentDir)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    public func handleIncomingFileChunk(_ chunk: FileFetchChunkMessage) {
        guard let transfer = activeIncomingFile, transfer.id == chunk.id else { return }
        if let expectedChunks = transfer.expectedTotalChunks {
            guard chunk.totalChunks == expectedChunks else {
                abortIncomingFileTransfer(transfer, message: L10n.tr("文件分片校验失败，请重试", "File chunk count mismatch"))
                return
            }
        } else {
            guard chunk.totalChunks > 0 else {
                abortIncomingFileTransfer(transfer, message: L10n.tr("文件分片校验失败，请重试", "Invalid file chunk metadata"))
                return
            }
            transfer.expectedTotalChunks = chunk.totalChunks
        }

        guard chunk.index == transfer.nextExpectedIndex,
              chunk.index < chunk.totalChunks,
              let data = Data(base64Encoded: chunk.dataBase64),
              !data.isEmpty,
              transfer.receivedBytes + data.count <= transfer.expectedBytes,
              transfer.receivedBytes + data.count <= 50 * 1024 * 1024 else {
            abortIncomingFileTransfer(transfer, message: L10n.tr("文件接收异常，请重试", "File download interrupted"))
            return
        }

        do {
            try transfer.fileHandle?.write(contentsOf: data)
            transfer.hasher.update(data: data)
            transfer.receivedBytes += data.count
            transfer.nextExpectedIndex += 1
            let denom = max(transfer.expectedBytes, 1)
            incomingFileProgress = min(max(Double(transfer.receivedBytes) / Double(denom), 0.05), 0.99)
            armIncomingFileTimeout(for: transfer.id)
        } catch {
            abortIncomingFileTransfer(transfer, message: L10n.tr("写入临时文件失败", "Failed to write temporary file"))
        }
    }

    public func handleIncomingFileResult(_ result: FileFetchResultMessage) {
        guard let transfer = activeIncomingFile, transfer.id == result.id else { return }
        incomingFileTimeoutTask?.cancel()
        incomingFileTimeoutTask = nil
        activeIncomingFile = nil
        incomingFileProgress = nil

        guard result.ok else {
            transfer.cleanupFiles()
            HapticFeedback.trigger(.warning)
            showToast(.warning, result.message.isEmpty ? L10n.tr("文件获取失败", "File download failed") : L10n.hostMessage(result.message))
            return
        }

        // Strict integrity gate: exact byte count, exact chunk count, and SHA-256 digest (when provided).
        let bytesComplete = transfer.receivedBytes > 0 && transfer.receivedBytes == transfer.expectedBytes
        let chunksComplete = (transfer.expectedTotalChunks != nil && transfer.nextExpectedIndex == transfer.expectedTotalChunks)
        guard bytesComplete && chunksComplete else {
            transfer.cleanupFiles()
            HapticFeedback.trigger(.warning)
            showToast(.warning, L10n.tr("文件传输不完整，请重试", "Incomplete file transfer, please retry"))
            return
        }

        if let expectedHash = result.sha256?.trimmingCharacters(in: .whitespacesAndNewlines), !expectedHash.isEmpty {
            let actualHash = transfer.hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame else {
                transfer.cleanupFiles()
                HapticFeedback.trigger(.warning)
                showToast(.warning, L10n.tr("文件校验失败，请重试", "File integrity check failed"))
                return
            }
        }

        transfer.closeHandle()
        HapticFeedback.trigger(.success)
        receivedMacFileURL = transfer.fileURL
    }

    private func abortIncomingFileTransfer(_ transfer: IncomingFileTransfer, message: String) {
        incomingFileTimeoutTask?.cancel()
        incomingFileTimeoutTask = nil
        transfer.cleanupFiles()
        activeIncomingFile = nil
        incomingFileProgress = nil
        HapticFeedback.trigger(.warning)
        showToast(.warning, message)
    }

    /// Processes a real-time S2C `privacyState` broadcast (also exposed internally for unit testing).
    public func applyPrivacyState(_ state: PrivacyStateMessage) {
        privacyModeEnabled = state.enabled
        if !state.enabled && state.reason == "localOverride" {
            HapticFeedback.trigger(.warning)
            privacyOverrideAlert = true
        } else if state.enabled {
            privacyOverrideAlert = false
        }
    }

    /// Updates live macOS lock-screen state and triggers at most one biometric auto-unlock prompt per lock epoch.
    public func applyScreenLockState(locked: Bool, isFreshConnect: Bool = false) {
        let wasLocked = isMacScreenLocked
        isMacScreenLocked = locked

        if locked {
            if !wasLocked || isFreshConnect {
                lockEpoch &+= 1
                scheduleAutoUnlockIfNeeded()
            }
        } else {
            fileOfferDismissTask?.cancel()
        fileOfferDismissTask = nil
        incomingFileTimeoutTask?.cancel()
        incomingFileTimeoutTask = nil
        outgoingFileResultTimeoutTask?.cancel()
        outgoingFileResultTimeoutTask = nil
        activeIncomingFile?.cleanupFiles()
        activeIncomingFile = nil
        incomingFileProgress = nil
        pendingMacFileOffer = nil
        autoUnlockTask?.cancel()
            autoUnlockTask = nil
        }
    }

    private func scheduleAutoUnlockIfNeeded() {
        guard isAppInForeground,
              connectionState.isConnected,
              isMacScreenLocked,
              hasBiometricPasswordForActiveHost,
              !isObserveOnly,
              autoUnlockEpochTriggered != lockEpoch else {
            return
        }
        autoUnlockEpochTriggered = lockEpoch
        fileOfferDismissTask?.cancel()
        fileOfferDismissTask = nil
        incomingFileTimeoutTask?.cancel()
        incomingFileTimeoutTask = nil
        outgoingFileResultTimeoutTask?.cancel()
        outgoingFileResultTimeoutTask = nil
        activeIncomingFile?.cleanupFiles()
        activeIncomingFile = nil
        incomingFileProgress = nil
        pendingMacFileOffer = nil
        autoUnlockTask?.cancel()
        let expectedNonce = sessionNonce
        let expectedEpoch = lockEpoch
        autoUnlockTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled,
                  let self,
                  self.isAppInForeground,
                  self.sessionNonce == expectedNonce,
                  self.lockEpoch == expectedEpoch,
                  self.connectionState.isConnected,
                  self.isMacScreenLocked,
                  !self.isObserveOnly else {
                return
            }
            await self.sendBiometricPassword(submit: true)
        }
    }

    private func updateVirtualDisplayActiveFlag() {
        guard let target = activeTarget, target.type == .display else {
            virtualDisplayActive = false
            return
        }
        if let active = displays.first(where: { $0.id == target.id }) {
            virtualDisplayActive = active.name.localizedCaseInsensitiveContains("JustRemote")
                || active.name.contains("轻远控")
                || active.name.contains("虚拟")
        } else {
            virtualDisplayActive = false
        }
    }

    private nonisolated static func preparePNGData(from rawData: Data, maxBytes: Int) -> Data? {
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        if rawData.count <= maxBytes, rawData.count >= 8, Array(rawData.prefix(8)) == pngMagic {
            return rawData
        }
        guard let image = UIImage(data: rawData) else { return nil }
        if let png = image.pngData(), png.count <= maxBytes {
            return png
        }
        // Downscale progressively to fit Mac's 6 MB PNG ceiling cleanly.
        var scale: CGFloat = 0.75
        while scale >= 0.25 {
            let newSize = CGSize(
                width: max(1, (image.size.width * scale).rounded()),
                height: max(1, (image.size.height * scale).rounded())
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
            let resized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
            if let png = resized.pngData(), png.count <= maxBytes {
                return png
            }
            scale *= 0.72
        }
        return nil
    }

    private func clamp01(_ v: Double) -> Double {
        min(max(v, 0.0), 1.0)
    }
}
