import Combine
import CoreGraphics
@preconcurrency import CoreMedia
import CryptoKit
import Foundation
import Network
import os
import UIKit

public extension DiagnosticLog {
    func snapshot() -> [String] { formattedEntries() }
}

// MARK: - Supporting UI State Models

public enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(stage: String)
    case connected
    case reconnecting(attempt: Int, reason: String)
    case failed(String)

    public var isConnected: Bool { if case .connected = self { return true }; return false }
    public var isActiveOrConnecting: Bool {
        switch self {
        case .connected, .connecting, .reconnecting: return true
        case .disconnected, .failed: return false
        }
    }
    public var statusLabel: String {
        switch self {
        case .disconnected: return L10n.tr("未连接", "Disconnected")
        case .connecting(let stage): return stage
        case .connected: return L10n.tr("已连接", "Connected")
        case .reconnecting(let n, _): return L10n.tr("重连中 (\(n))", "Reconnecting (\(n))")
        case .failed(let msg): return msg
        }
    }
}

public struct CursorState: Equatable, Sendable {
    public var x: Double = 0.5, y: Double = 0.5
    public var shape: CursorShape = .arrow
    public var visible = true, isLocalOverride = false
}

public struct CrispTileOverlay: @unchecked Sendable {
    public let image: CGImage
    public let normalizedRect: CGRect
    public let frameId: UInt32
    var reconnectPlaceholder: Self { Self(image: image, normalizedRect: normalizedRect, frameId: 0) }
    public var isPartialViewport: Bool { normalizedRect.width < 0.99 || normalizedRect.height < 0.99 }
}

public struct CrispPatch: @unchecked Sendable {
    public let image: CGImage
    public let normalizedRect: CGRect
    public let frameId: UInt32
}

public struct ClientToast: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case info, success, warning, error
        public var systemImage: String {
            switch self {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }
    }
    public var id = UUID()
    public var kind: Kind = .info
    public let message: String
}

public struct MacInputFocusState: Equatable, Sendable {
    public let editable, secure: Bool
    public let trigger: String
    public let sequence: UInt64
    public static let idle = MacInputFocusState(editable: false, secure: false, trigger: "", sequence: 0)
}

public enum DisplayAdaptationReason: Equatable, Sendable {
    case initialConnect, layoutChange
    public var localizedLabel: String {
        self == .initialConnect ? L10n.tr("正在适配画面…", "Adapting Display…") : L10n.tr("正在调整布局…", "Adjusting Layout…")
    }
}

// MARK: - Native iOS Remote Client

@MainActor
public final class RemoteClient: ObservableObject {
    @Published public private(set) var connectionState: ConnectionState = .disconnected
    @Published public private(set) var activeHost: SavedMacHost?
    @Published public private(set) var activeTransport: TransportRoute?
    @Published public private(set) var activeWireProtocol: String?
    @Published public private(set) var helloEpoch: UInt64 = 0
    @Published public private(set) var hello: HelloMessage?
    @Published public private(set) var displays: [DisplayInfo] = []
    @Published public private(set) var windows: [WindowInfo] = []
    @Published private(set) var switchableApps: [SwitchableApp] = []
    private(set) var appIcons: [Int32: UIImage] = [:]
    @Published public private(set) var activeTarget: ActiveTarget?
    @Published public private(set) var stats: StatsMessage?
    public private(set) var clientDecodeMs: Double?
    @Published public private(set) var clientFps: Double?
    @Published public private(set) var rttMs: Int?
    @Published public private(set) var permissions: PermissionsSnapshot?
    public private(set) var cursorState = CursorState()
    public nonisolated static let layoutAspectShiftThreshold: Double = 0.06
    private nonisolated static let defaultVideoDimensions = CGSize(width: 1920, height: 1200)
    @Published public private(set) var videoDimensions = defaultVideoDimensions
    @Published public private(set) var latestCrispTile: CrispTileOverlay?
    @Published public private(set) var lastToast: ClientToast?
    @Published public private(set) var activeGestureBadge: String?
    @Published public private(set) var isEncrypted = false
    @Published public private(set) var hasConfirmedVideoFrame = false
    @Published public private(set) var audioEnabled = false
    @Published public private(set) var isAudioMuted = true
    @Published public private(set) var isMicDriverInstalled = false
    @Published public private(set) var isPhoneMicEnabled = false
    @Published public private(set) var privacyModeEnabled = false
    @Published public var privacyOverrideAlert = false
    @Published public private(set) var isMacScreenLocked = false
    @Published public private(set) var autoLockOnDisconnect = false
    @Published public private(set) var macInputFocus: MacInputFocusState = .idle
    @Published public var isPiPActive = false
    @Published public private(set) var isAudioSessionReadyForPiP = false
    @Published public private(set) var isAdaptingDisplay = false
    @Published public private(set) var adaptingDisplayReason: DisplayAdaptationReason = .initialConnect
    @Published public private(set) var hasCompletedInitialDisplaySync = false
    @Published public var isObserveOnly = false {
        willSet { if newValue != isObserveOnly { cancelAllTouchInput() } }
    }
    @Published public private(set) var fileTransferProgress: Double?
    @Published public private(set) var pendingMacFileOffer: ClipboardFileOfferMessage?
    @Published public private(set) var incomingFileProgress: Double?
    @Published public var receivedMacFileURL: URL?

    public var hasBiometricPasswordForActiveHost: Bool {
        activeHost.map { hostStore.hasBiometricPassword(for: $0.id) } ?? false
    }

    public let launchAutoConnectURL: String?
    public let launchMockHover: Bool

    public var onFrameImageUpdate: (() -> Void)?
    public var onCrispPatch: ((CrispPatch) -> Void)?
    public var onCursorUpdate: ((CursorState) -> Void)?
    public var onRequiresDisplayLayerFlush: (() -> Void)?
    public var onVisualRipple: ((Double, Double, Bool) -> Void)?
    public var onCanvasPinch: ((Double, CGPoint?) -> Void)?
    public var onCanvasPinchEnded: (() -> Void)?
    public var isCanvasZoomed = false
    public var onCanvasPan: ((Double, Double) -> Void)?
    var cancelTrackpadInput: (() -> Void)?
    var cancelCanvasInput: (() -> Void)?
    var onSendControlForTesting: ((String) -> Void)?
    public var onPiPAudioSessionActivated: (() -> Void)?

    public func cancelAllTouchInput() { cancelTrackpadInput?(); cancelCanvasInput?() }

    public let hostStore: HostStore
    private let videoDecoder = HardwareVideoDecoder()
    private let audioPlayer = AudioPlayer()
    private let decodeQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.decode", qos: .userInteractive)
    private let crispDecodeQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.crisp-decode", qos: .userInitiated)

    private struct HotPathState: @unchecked Sendable {
        var sessionNonce: UInt64 = 0
        var crispEpoch: UInt64 = 0
        var transport: (any RemoteTransportClient)?
        var directVideoHandler: (@Sendable (CMSampleBuffer, BinaryFrameHeader) -> Bool)?
        var lastNetworkActivityTime: CFAbsoluteTime = 0
        var lastKeyframeRequestTime: CFAbsoluteTime = 0
        var latestRTTMs: Int?
        var lastVideoWidth = Int(RemoteClient.defaultVideoDimensions.width)
        var lastVideoHeight = Int(RemoteClient.defaultVideoDimensions.height)
        var lastVideoFrameId: UInt32 = 0
        var hasActiveCrispTile = false, isAdaptingDisplay = false
        var fpsWindowStart = CFAbsoluteTimeGetCurrent(), fpsWindowFrames = 0
        var latestDecodeMs: Double = 0

        mutating func recordFrameForFPS(now: CFAbsoluteTime) -> Double? {
            fpsWindowFrames += 1
            let elapsed = now - fpsWindowStart
            guard elapsed >= 1.0 else { return nil }
            let fps = Double(fpsWindowFrames) / elapsed
            fpsWindowFrames = 0; fpsWindowStart = now
            return fps
        }
    }

    private enum TaskKey: Hashable {
        case connect, wsConnectTimeout, quicConnectTimeout, quicUpgrade, ping, reconnect
        case livenessWatchdog, displayAdaptationTimeout, displayAdaptationSettle
        case toastClear, badgeClear, failureAutoDismiss, fileOfferDismiss, incomingFileTimeout, outgoingFileResultTimeout
        case diagnosticsTimeout, autoUnlock
    }

    private struct TaskBag<Key: Hashable> {
        private var storage: [Key: Task<Void, Never>] = [:]
        mutating func replace(_ key: Key, operation: @escaping @MainActor () async -> Void) {
            storage[key]?.cancel(); storage[key] = Task { await operation() }
        }
        mutating func cancel(_ key: Key) { storage.removeValue(forKey: key)?.cancel() }
        mutating func cancelAll(excluding excluded: Set<Key> = []) {
            for k in Array(storage.keys) where !excluded.contains(k) { storage.removeValue(forKey: k)?.cancel() }
        }
        func contains(_ key: Key) -> Bool { storage[key] != nil }
    }

    private let hotPathLock = OSAllocatedUnfairLock(initialState: HotPathState())
    public nonisolated func setDirectVideoSampleHandler(_ handler: (@Sendable (CMSampleBuffer, BinaryFrameHeader) -> Bool)?) {
        hotPathLock.withLockUnchecked { $0.directVideoHandler = handler }
    }

    public let diagnosticLog = DiagnosticLog()
    public let diagnosticStore: DiagnosticRecordStore?
    private var diagnosticSessionID = DiagnosticRecordStore.makeSessionID()
    private var lastMacDiagnosticReport: String?
    private var hasFinalizedCurrentDiagnosticSession = false
    private let probeSession: URLSession
    private var activeTransportClient: (any RemoteTransportClient)?
    private var tasks = TaskBag<TaskKey>()
    private static let transientFailureDismissSeconds: Double = 8
    private var isFailurePersistent = false
    private var attemptedQUICForCurrentConnect = false
    private var activeCandidate: SavedMacHost.ProbeCandidate?
    private var activePairingToken = ""
    private var pendingUnpersistedHost: SavedMacHost?
    private var pendingDiagnosticsContinuation: CheckedContinuation<String?, Never>?
    private var activeIncomingFile: IncomingFileTransfer?
    public var incomingFileIdleTimeoutSeconds: TimeInterval = 15.0
    private var lockEpoch = 0, autoUnlockEpochTriggered = 0
    private var lastSentCursorVisible: Bool?, smoothedRttMs: Double?

    private final class IncomingFileTransfer {
        let id, fileName: String
        let expectedBytes: Int
        let tempDirURL, fileURL: URL
        var fileHandle: FileHandle?
        var receivedBytes = 0, nextExpectedIndex = 0
        var expectedTotalChunks: Int?
        var hasher = SHA256()
        init(id: String, fileName: String, expectedBytes: Int, tempDirURL: URL, fileURL: URL, fileHandle: FileHandle) {
            self.id = id; self.fileName = fileName; self.expectedBytes = expectedBytes
            self.tempDirURL = tempDirURL; self.fileURL = fileURL; self.fileHandle = fileHandle
        }
        func closeHandle() { try? fileHandle?.close(); fileHandle = nil }
        func cleanupFiles() { closeHandle(); try? FileManager.default.removeItem(at: tempDirURL) }
    }

    private var pathMonitor: NWPathMonitor?
    private let pathQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.netpath", qos: .utility)
    private var hasReceivedInitialPath = false, lastNetworkSatisfied = true
    private var lastInterfaceTypes: Set<NWInterface.InterfaceType> = []
    private nonisolated(unsafe) var intentObserver: NSObjectProtocol?

    private var sessionNonce: UInt64 = 0
    private var reconnectAttempt = 0
    private var shouldMaintainConnection = false
    public var isMaintainingConnection: Bool { shouldMaintainConnection }
    private var isManualDisconnect = false, isAppInForeground = true, hasHandledAutoLaunch = false, sentWoLForSession = false
    private var lastBaseFrameId: UInt32 = 0, adaptationStartFrameId: UInt32 = 0
    private var allowHEVCForSession = true, hevcFailureCount = 0
    private var lastLocalMoveTimestamp: CFAbsoluteTime = 0
    private var desiredVirtualDisplaySize: (width: Int, height: Int, scale: Int)?
    private var appliedVirtualDisplayOnSession: (width: Int, height: Int, scale: Int)?
    private var expectedDisplayAspectRatio: Double?
    private var lastSentViewport: ViewportRect = .full

    public init(
        hostStore: HostStore = HostStore(),
        processArguments: [String] = ProcessInfo.processInfo.arguments,
        diagnosticStore: DiagnosticRecordStore? = DiagnosticRecordStore.defaultStore()
    ) {
        self.hostStore = hostStore
        self.diagnosticStore = diagnosticStore
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false; cfg.timeoutIntervalForRequest = 4.0; cfg.timeoutIntervalForResource = 4.5
        self.probeSession = URLSession(configuration: cfg)
        HardwareVideoDecoder.warmUpHardwareDecodeCapabilities()

        self.launchAutoConnectURL = Self.parseArgument("-JRAutoConnectURL", from: processArguments)
        if let v = Self.parseArgument("-JRMockHover", from: processArguments) {
            self.launchMockHover = (v == "1" || v.lowercased() == "true")
        } else {
            self.launchMockHover = processArguments.contains("-JRMockHover")
        }
        self.isAudioMuted = hostStore.preferences.audioMuted
        startNetworkPathMonitor()
        self.intentObserver = NotificationCenter.default.addObserver(forName: .justRemoteConnectPrimaryMac, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.connectPrimaryHostFromIntent() }
        }
    }

    deinit {
        if let o = intentObserver { NotificationCenter.default.removeObserver(o) }
        pathMonitor?.cancel(); activeTransportClient?.cancel(); probeSession.invalidateAndCancel()
    }

    // MARK: - Connection Lifecycle

    public func handleAutoLaunchIfNeeded() {
        if !hasHandledAutoLaunch, let url = launchAutoConnectURL { hasHandledAutoLaunch = true; connect(pairingURLString: url); return }
        if ConnectMacIntent.consumePendingConnectRequest() { connectPrimaryHostFromIntent() }
    }

    public func connectPrimaryHostFromIntent() {
        ConnectMacIntent.clearPendingConnectRequest()
        guard !connectionState.isActiveOrConnecting, let primary = hostStore.savedHosts.first(where: { !$0.token.isEmpty }) else { return }
        connect(to: primary)
    }

    @discardableResult
    public func connect(pairingURLString: String) -> Bool {
        guard let parsed = PairingURLParser.parse(pairingURLString) else {
            showToast(.error, L10n.tr("配对链接无效，请重新扫描 Mac 二维码", "Invalid pairing link. Scan the Mac QR code again.")); return false
        }
        connectInternal(to: parsed, isPendingUnpersisted: true)
        return true
    }

    public func connectManual(baseURL: String, token: String, hostName: String? = nil) {
        guard let normalized = SavedMacHost.normalizeBaseURL(baseURL) else {
            showToast(.error, L10n.tr("请输入有效的 Mac 地址（如 192.168.1.42:9876）", "Enter a valid Mac address (e.g. 192.168.1.42:9876)")); return
        }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else { showToast(.error, L10n.tr("请输入配对令牌", "Enter the pairing token")); return }
        let host = URL(string: normalized)?.host ?? "Mac"
        let trimmedName = hostName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (trimmedName?.isEmpty == false) ? trimmedName! : host
        let isBonjour = host.lowercased().hasSuffix(".local"), isTS = PairingURLParser.isTailscaleHost(host.lowercased())
        connectInternal(to: SavedMacHost(hostName: displayName, lanURL: (!isBonjour && !isTS) ? normalized : nil,
                                         bonjourURL: isBonjour ? normalized : nil, tsURL: isTS ? normalized : nil, token: cleanToken),
                        isPendingUnpersisted: true)
    }

    public func connect(to host: SavedMacHost) { connectInternal(to: host, isPendingUnpersisted: false) }

    private func connectInternal(to host: SavedMacHost, isPendingUnpersisted: Bool) {
        if !diagnosticLog.isEmpty || hasFinalizedCurrentDiagnosticSession {
            if !hasFinalizedCurrentDiagnosticSession && !diagnosticLog.isEmpty { persistCurrentDiagnostics() }
            diagnosticSessionID = DiagnosticRecordStore.makeSessionID()
            diagnosticLog.clear(); lastMacDiagnosticReport = nil; hasFinalizedCurrentDiagnosticSession = false
        }
        isManualDisconnect = false; shouldMaintainConnection = true; reconnectAttempt = 0
        pendingUnpersistedHost = isPendingUnpersisted ? host : nil
        activeHost = host; lastToast = nil; sentWoLForSession = false; hasCompletedInitialDisplaySync = false
        preparePiPAudioSession()
        startConnectionAttempt(for: host, isReconnect: false)
        armDisplayAdaptation(reason: .initialConnect, expectedAspectRatio: nil)
    }

    public func savePreferredZoomScale(_ scale: Double) {
        guard let id = activeHost?.id else { return }
        let norm = SavedMacHost.normalizePreferredZoomScale(scale)
        activeHost?.preferredZoomScale = norm
        hostStore.updatePreferredZoomScale(norm, for: id)
    }

    public func preparePiPAudioSession(forcePlaybackCategory: Bool = false) {
        audioPlayer.activatePiPAudioSession(forcePlaybackCategory: forcePlaybackCategory) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.shouldMaintainConnection else { return }
                self.isAudioSessionReadyForPiP = true; self.onPiPAudioSessionActivated?()
            }
        }
    }

    public func suspendAudioForDictation() { audioPlayer.suspendSynchronouslyForDictation() }

    public func resumeAudioAfterPhoneMicStart() {
        guard connectionState.isConnected, audioEnabled, !isAudioMuted else { return }
        audioPlayer.setMuted(false); audioPlayer.start()
    }

    public func restoreAudioAfterDictation() {
        guard shouldMaintainConnection else { return }
        preparePiPAudioSession(forcePlaybackCategory: true)
        if connectionState.isConnected && audioEnabled { audioPlayer.setMuted(isAudioMuted); audioPlayer.start() }
    }

    public nonisolated func logDiagnostic(_ category: String, _ message: String) {
        let c = DiagnosticLog.sanitize(category, maxLength: 24), m = DiagnosticLog.sanitize(message, maxLength: 180)
        if !c.isEmpty && !m.isEmpty { diagnosticLog.record(c, m) }
    }

    public func disconnect() {
        diagnosticLog.recordMilestone("session", "disconnect userRequested")
        persistCurrentDiagnostics(); hasFinalizedCurrentDiagnosticSession = true
        isManualDisconnect = true; shouldMaintainConnection = false; reconnectAttempt = 0
        tearDownSocket(clearState: true)
        connectionState = .disconnected; pendingUnpersistedHost = nil; activeHost = nil; activeTransport = nil
        lastToast = nil; activeGestureBadge = nil
    }

    public func handleScenePhase(isActive: Bool) {
        let wasBg = !isAppInForeground
        isAppInForeground = isActive
        if isActive && wasBg {
            dismissFailure(force: false)
            guard shouldMaintainConnection, let host = activeHost else { return }
            if connectionState.isConnected {
                if !isPiPActive {
                    preparePiPAudioSession()
                    videoDecoder.reset(clearParameterSets: false)
                    onRequiresDisplayLayerFlush?()
                    sendAction(.requestKeyframe)
                }
                armLivenessWatchdog(reason: L10n.tr("网络已恢复，正在重连", "Connection stale after resume"))
                if audioEnabled { audioPlayer.setMuted(isAudioMuted); audioPlayer.start() }
                scheduleAutoUnlockIfNeeded()
            } else {
                reconnectAttempt = 0; startConnectionAttempt(for: host, isReconnect: true)
            }
        } else if !isActive {
            if !diagnosticLog.isEmpty && (connectionState.isActiveOrConnecting || shouldMaintainConnection) { persistCurrentDiagnostics() }
            if !isPiPActive { tasks.cancel(.livenessWatchdog) }
            if !connectionState.isConnected { audioPlayer.stop(deactivateSession: true) }
        }
    }

    // MARK: - Video Recovery & Display Adaptation

    public nonisolated static func recoveryKeyframeCooldownSeconds(rttMs: Int?) -> TimeInterval {
        min(2.5, max(0.35, Double(max(0, rttMs ?? 0)) / 1000.0 * 1.5))
    }

    private nonisolated func shouldRequestRecoveryKeyframe(nonce: UInt64) -> Bool {
        hotPathLock.withLockUnchecked { s in
            let now = CFAbsoluteTimeGetCurrent()
            guard s.sessionNonce == nonce, now - s.lastKeyframeRequestTime >= Self.recoveryKeyframeCooldownSeconds(rttMs: s.latestRTTMs) else { return false }
            s.lastKeyframeRequestTime = now; return true
        }
    }

    public func reportVideoRendererFailure(encoding: BinaryFrameEncoding? = nil) {
        diagnosticLog.recordMilestone("video", "rendererFailure enc=\(encoding?.rawValue ?? 0)")
        hasConfirmedVideoFrame = false
        if encoding == .hevcAnnexB && allowHEVCForSession {
            hevcFailureCount += 1
            if hevcFailureCount >= 1 { negotiateH264Fallback(); return }
        }
        videoDecoder.reset(clearParameterSets: false)
        onRequiresDisplayLayerFlush?()
        if connectionState.isConnected, shouldRequestRecoveryKeyframe(nonce: sessionNonce) { sendAction(.requestKeyframe) }
    }

    public func confirmVideoFrameDisplayed(frameId: UInt32) {
        hasConfirmedVideoFrame = true; hevcFailureCount = 0
        if let tile = latestCrispTile, frameId > tile.frameId {
            latestCrispTile = nil
            hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = false }
            videoDecoder.invalidateCrispBacking(upToFrameId: frameId)
            onFrameImageUpdate?()
        }
        checkDisplayAdaptationComplete(frameId: frameId)
    }

    public func beginLayoutAdaptation(expectedAspectRatio: Double? = nil) {
        guard connectionState.isConnected else { return }
        armDisplayAdaptation(reason: hasCompletedInitialDisplaySync ? .layoutChange : .initialConnect, expectedAspectRatio: expectedAspectRatio)
    }

    private var latestVideoFrameId: UInt32 { max(lastBaseFrameId, hotPathLock.withLockUnchecked { $0.lastVideoFrameId }) }

    public nonisolated static func shouldAcceptCrispTile(
        tileFrameId: UInt32, isForced: Bool, lastBaseFrameId: UInt32,
        lastVideoFrameId: UInt32, hasActiveCrispTile: Bool = false, rttMs: Int? = nil
    ) -> Bool {
        if isForced { return true }
        let latest = max(lastBaseFrameId, lastVideoFrameId)
        if !hasActiveCrispTile {
            let maxLag = UInt32(min(4, max(1, Int(ceil(Double(max(0, rttMs ?? 30)) / 16.7)))))
            return latest <= tileFrameId || (latest - tileFrameId) <= maxLag
        }
        return tileFrameId >= latest
    }

    public nonisolated static func displayAdaptationTimeoutSeconds(rttMs: Int?) -> Double {
        min(5.0, max(2.0, Double(max(0, rttMs ?? 30)) / 1_000.0 * 4.0 + 1.5))
    }

    private func armDisplayAdaptation(reason: DisplayAdaptationReason, expectedAspectRatio: Double?, timeoutSeconds: Double? = nil) {
        let timeout = timeoutSeconds ?? Self.displayAdaptationTimeoutSeconds(rttMs: rttMs)
        tasks.cancel(.displayAdaptationSettle)
        adaptingDisplayReason = reason; isAdaptingDisplay = true
        hotPathLock.withLockUnchecked { $0.isAdaptingDisplay = true }
        if let r = expectedAspectRatio, r > 0 { expectedDisplayAspectRatio = r }
        adaptationStartFrameId = latestVideoFrameId
        let nonce = sessionNonce
        tasks.replace(.displayAdaptationTimeout) { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled, let self, self.sessionNonce == nonce { self.finishDisplayAdaptationImmediately() }
        }
    }

    var videoMatchesExpectedAspect: Bool {
        guard let exp = expectedDisplayAspectRatio, videoDimensions.height > 0 else { return false }
        return abs((videoDimensions.width / videoDimensions.height) - exp) <= exp * 0.08
    }

    private func checkDisplayAdaptationComplete(frameId: UInt32) {
        guard isAdaptingDisplay, connectionState.isConnected, videoDimensions.width > 0, videoDimensions.height > 0 else { return }
        if frameId <= adaptationStartFrameId && adaptationStartFrameId > 0 { return }
        if activeTarget?.type != .window, expectedDisplayAspectRatio != nil, !videoMatchesExpectedAspect { return }
        guard !tasks.contains(.displayAdaptationSettle) else { return }
        let nonce = sessionNonce
        tasks.replace(.displayAdaptationSettle) { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            if !Task.isCancelled, let self, self.sessionNonce == nonce { self.finishDisplayAdaptationImmediately() }
        }
    }

    private func finishDisplayAdaptationImmediately() {
        tasks.cancel(.displayAdaptationTimeout); tasks.cancel(.displayAdaptationSettle)
        isAdaptingDisplay = false; hotPathLock.withLockUnchecked { $0.isAdaptingDisplay = false }
        hasCompletedInitialDisplaySync = true; expectedDisplayAspectRatio = nil
    }

    private func makeClientHelloMessage(hevc: Bool, hevc444: Bool = false, hevc42210: Bool = false) -> ClientMessageEncoder.ClientHelloMessage {
        ClientMessageEncoder.ClientHelloMessage(capabilities: ClientHelloCapabilitiesPayload(hevc: hevc, hevc444: hevc444, hevc42210: hevc42210))
    }

    private func negotiateH264Fallback() {
        allowHEVCForSession = false; hasConfirmedVideoFrame = false
        videoDecoder.reset(clearParameterSets: true); onRequiresDisplayLayerFlush?()
        guard connectionState.isConnected else { return }
        hotPathLock.withLockUnchecked { $0.lastKeyframeRequestTime = CFAbsoluteTimeGetCurrent() }
        sendControl(makeClientHelloMessage(hevc: false))
        sendAction(.requestKeyframe)
    }

    // MARK: - Display, Audio, Privacy, Mic & Focus Controls

    public nonisolated static func clampVirtualDisplayLogicalSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let minDim = 380.0, maxDim = 1920.0
        var w = Double(max(1, width)), h = Double(max(1, height))
        if max(w, h) > maxDim { let s = maxDim / max(w, h); w *= s; h *= s }
        if min(w, h) < minDim { let s = minDim / min(w, h); w *= s; h *= s }
        if max(w, h) > maxDim { let s = maxDim / max(w, h); w *= s; h *= s }
        return (max(Int(minDim), min(Int(maxDim), Int(w.rounded()) & ~1)),
                max(Int(minDim), min(Int(maxDim), Int(h.rounded()) & ~1)))
    }

    public func setVirtualDisplay(enabled: Bool, width: Int, height: Int, scale: Double = 2.0) {
        let clamped = Self.clampVirtualDisplayLogicalSize(width: width, height: height)
        if enabled {
            let target = (width: clamped.width, height: clamped.height, scale: 2)
            let aspect = Double(clamped.width) / Double(clamped.height)
            desiredVirtualDisplaySize = target
            guard connectionState.isConnected else {
                if isAdaptingDisplay { expectedDisplayAspectRatio = aspect }; return
            }
            if let a = appliedVirtualDisplayOnSession, a == target { return }
            let showVeil: Bool = {
                guard hasCompletedInitialDisplaySync, let prev = appliedVirtualDisplayOnSession else { return true }
                let pa = Double(prev.width) / Double(prev.height)
                return abs(aspect - pa) / max(pa, 0.01) > Self.layoutAspectShiftThreshold || max(abs(target.width - prev.width), abs(target.height - prev.height)) > 40
            }()
            appliedVirtualDisplayOnSession = target
            if showVeil { armDisplayAdaptation(reason: hasCompletedInitialDisplaySync ? .layoutChange : .initialConnect, expectedAspectRatio: aspect) }
        } else {
            desiredVirtualDisplaySize = nil; appliedVirtualDisplayOnSession = nil
            guard connectionState.isConnected else { return }
        }
        sendAction(.setVirtualDisplay, params: ["enabled": enabled ? "true" : "false", "width": "\(clamped.width)", "height": "\(clamped.height)"])
    }

    public func setAudio(enabled: Bool, muteMac: Bool = true) {
        audioEnabled = enabled
        if enabled { audioPlayer.setMuted(isAudioMuted); audioPlayer.start() } else { audioPlayer.stop(deactivateSession: false) }
        sendAction(.setAudio, params: ["enabled": enabled ? "true" : "false", "muteMac": muteMac ? "true" : "false"])
    }

    public func toggleAudioMute() {
        isAudioMuted.toggle()
        hostStore.preferences.audioMuted = isAudioMuted
        audioPlayer.setMuted(isAudioMuted)
        if connectionState.isConnected { setAudio(enabled: !isAudioMuted, muteMac: !isAudioMuted) }
        HapticFeedback.selection()
    }

    @discardableResult
    public func setPhoneMicEnabled(_ enabled: Bool, switchDefault: Bool = true) -> Bool {
        if enabled {
            guard connectionState.isConnected, !isObserveOnly else { return false }
            guard isMicDriverInstalled else {
                showToast(.info, L10n.tr("请先在 Mac 菜单栏轻远控中点击“安装虚拟麦克风”", "Install Virtual Microphone from JustRemote in your Mac menu bar first."))
                return false
            }
            isPhoneMicEnabled = true
            sendAction(.setMic, params: ["enabled": "true", "switchDefault": switchDefault ? "true" : "false"])
            return true
        }
        let was = isPhoneMicEnabled; isPhoneMicEnabled = false
        if connectionState.isConnected && was {
            sendAction(.setMic, params: ["enabled": "false", "switchDefault": switchDefault ? "true" : "false"])
        }
        return true
    }

    public nonisolated func sendMicAudioFrame(_ payload: Data) {
        hotPathLock.withLockUnchecked { $0.transport }?.sendAudioBinary(payload)
    }

    public func setAutoLockOnDisconnect(_ enabled: Bool) {
        guard !isObserveOnly else { return }
        autoLockOnDisconnect = enabled
        sendAction(.setAutoLockOnDisconnect, params: ["enabled": enabled ? "true" : "false"])
    }

    public func setCursorVisible(_ visible: Bool) {
        guard connectionState.isConnected, hello?.capabilities?.features.contains("cursorVisibility") == true, lastSentCursorVisible != visible else { return }
        lastSentCursorVisible = visible
        sendAction(.setCursorVisible, params: ["visible": visible ? "true" : "false"])
    }

    public func setPrivacyMode(enabled: Bool) {
        privacyModeEnabled = enabled
        if enabled { privacyOverrideAlert = false }
        sendAction(.setPrivacyMode, params: ["enabled": enabled ? "true" : "false"])
    }

    public func dismissPrivacyOverrideAlert() { privacyOverrideAlert = false }

    public func setPiPMode(_ enabled: Bool) {
        isPiPActive = enabled
        if connectionState.isConnected { sendAction(.setPiPMode, params: ["enabled": enabled ? "true" : "false"]) }
    }

    public var viewDisplayMode: ViewDisplayMode { activeTarget?.type == .window ? .windowFocus : .fullDesktop }

    private func resetVideoPipelineForTargetSwitch() {
        cancelAllTouchInput(); hasConfirmedVideoFrame = false; latestCrispTile = nil
        hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = false; $0.crispEpoch &+= 1 }
        videoDecoder.invalidateCrispBacking(); videoDecoder.reset(clearParameterSets: false)
        onRequiresDisplayLayerFlush?()
    }

    public func setViewDisplayMode(_ mode: ViewDisplayMode, width: Int, height: Int) {
        guard connectionState.isConnected, !isObserveOnly else { return }
        diagnosticLog.recordMilestone("view", "mode=\(mode.rawValue) target=\(width)x\(height)")
        resetVideoPipelineForTargetSwitch()
        sendAction(.setWindowFocusMode, params: ["enabled": mode == .windowFocus ? "true" : "false", "width": "\(width)", "height": "\(height)"])
    }

    public func selectTarget(_ target: ActiveTarget) {
        activeTarget = target; resetVideoPipelineForTargetSwitch()
        sendControl(ClientMessageEncoder.SelectTargetMessage(target: target))
    }

    // MARK: - Pointer, Keyboard, Clipboard, Biometric & File Drop

    public func sendViewport(_ rect: ViewportRect) {
        let c = rect.clamped(); lastSentViewport = c
        sendControl(ClientMessageEncoder.ViewportMessage(rect: c))
    }

    public nonisolated static func cursorEchoSuppressionWindow(rttMs: Int?) -> TimeInterval {
        min(1.8, max(0.16, Double(max(0, rttMs ?? 40)) / 1000.0 * 1.5 + 0.10))
    }

    private func sendPointer<T: Encodable>(nx: Double, ny: Double, updateLocalCursor: Bool = false, allowInObserveOnly: Bool = false, build: (Double, Double) -> T) {
        guard allowInObserveOnly || !isObserveOnly else { return }
        let cx = JustRemoteProtocol.clamp01(nx), cy = JustRemoteProtocol.clamp01(ny)
        lastLocalMoveTimestamp = CFAbsoluteTimeGetCurrent()
        if updateLocalCursor { cursorState.x = cx; cursorState.y = cy; cursorState.isLocalOverride = true; onCursorUpdate?(cursorState) }
        sendControl(build(cx, cy))
    }

    public func sendMouseMove(nx: Double, ny: Double) { sendPointer(nx: nx, ny: ny, updateLocalCursor: true) { ClientMessageEncoder.MouseMoveMessage(x: $0, y: $1) } }
    public func sendMouseDown(nx: Double, ny: Double, button: RemoteMouseButton = .left) { sendPointer(nx: nx, ny: ny) { ClientMessageEncoder.MouseButtonMessage(type: "mouseDown", x: $0, y: $1, button: button) } }
    public func sendMouseUp(nx: Double, ny: Double, button: RemoteMouseButton = .left) { sendPointer(nx: nx, ny: ny, allowInObserveOnly: true) { ClientMessageEncoder.MouseButtonMessage(type: "mouseUp", x: $0, y: $1, button: button) } }
    public func sendClick(nx: Double, ny: Double, button: RemoteMouseButton = .left, clickCount: Int = 1) { sendPointer(nx: nx, ny: ny) { ClientMessageEncoder.ClickMessage(x: $0, y: $1, button: button, clickCount: clickCount) } }
    public func sendRightClick(nx: Double, ny: Double) { sendPointer(nx: nx, ny: ny) { ClientMessageEncoder.RightClickMessage(x: $0, y: $1) } }
    public func sendScroll(nx: Double, ny: Double, dx: Double, dy: Double, phase: RemoteScrollPhase = .none, momentumPhase: RemoteMomentumScrollPhase = .none) {
        sendPointer(nx: nx, ny: ny) { ClientMessageEncoder.ScrollMessage(x: $0, y: $1, dx: dx, dy: dy, phase: phase, momentumPhase: momentumPhase) }
    }

    private func sendKeyEvent(_ type: String, key: String, code: String, modifiers: [String], allowInObserveOnly: Bool = false) {
        guard allowInObserveOnly || !isObserveOnly else { return }
        sendControl(ClientMessageEncoder.KeyMessage(type: type, key: key, code: code, modifiers: modifiers))
    }
    public func sendKeyDown(key: String, code: String, modifiers: [String] = []) { sendKeyEvent("keyDown", key: key, code: code, modifiers: modifiers) }
    public func sendKeyUp(key: String, code: String, modifiers: [String] = []) { sendKeyEvent("keyUp", key: key, code: code, modifiers: modifiers, allowInObserveOnly: true) }
    public func sendKeyCombo(key: String, code: String, modifiers: [String] = []) { sendKeyEvent("keyCombo", key: key, code: code, modifiers: modifiers) }

    public func sendText(_ text: String, submit: Bool = false) {
        guard !isObserveOnly, !text.isEmpty else { return }
        sendControl(ClientMessageEncoder.PromptInjectMessage(text: text, submit: submit))
    }

    public func requestCrisp(viewport: ViewportRect? = nil) { sendControl(ClientMessageEncoder.RequestCrispMessage(viewport: viewport?.clamped())) }

    public func pasteClipboardToMac(_ text: String) {
        guard !isObserveOnly, !text.isEmpty else { return }
        sendControl(ClientMessageEncoder.ClipboardSetMessage(text: text, paste: true))
        HapticFeedback.light()
    }

    public func pasteImageToMac(_ rawData: Data) {
        guard !isObserveOnly, connectionState.isConnected, !rawData.isEmpty else { return }
        let maxBytes = JustRemoteProtocol.maxClipboardImageBytes, nonce = sessionNonce
        Task { [weak self] in
            let png = await Task.detached(priority: .userInitiated) { Self.preparePNGData(from: rawData, maxBytes: maxBytes) }.value
            guard let self, self.sessionNonce == nonce, self.connectionState.isConnected, !self.isObserveOnly else { return }
            guard let png, !png.isEmpty else { self.showToast(.warning, L10n.tr("图片过大或格式不受支持", "Image too large or unsupported")); return }
            self.sendControl(ClientMessageEncoder.ClipboardImageSetMessage(dataBase64: png.base64EncodedString(), paste: true))
            HapticFeedback.light()
        }
    }

    public func sendBiometricPassword(submit: Bool = false) async {
        guard !isObserveOnly, connectionState.isConnected, let host = activeHost else { return }
        let hostID = host.id, nonce = sessionNonce, bioKind = KeychainStore.currentBiometricKind()
        do {
            guard let pwd = try await hostStore.loadBiometricPassword(for: hostID, reason: bioKind.authReason(hostName: host.hostName)),
                  !pwd.isEmpty, connectionState.isConnected, !isObserveOnly, activeHost?.id == hostID, sessionNonce == nonce else { return }
            if submit && !isMacScreenLocked { return }
            sendControl(ClientMessageEncoder.TypePasswordMessage(password: pwd, submit: submit))
            HapticFeedback.light()
        } catch let err as KeychainError where err == .authenticationCancelled {
        } catch { showToast(.warning, bioKind.failureToast()) }
    }

    public func sendFileToMac(url: URL, revealInFinder: Bool = false) async {
        guard connectionState.isConnected else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]) else {
            showToast(.warning, L10n.tr("无法读取所选文件", "Cannot read selected file")); return
        }
        guard values.isDirectory != true else { showToast(.warning, L10n.tr("暂不支持直接发送文件夹", "Folders are not supported yet")); return }
        let fileSize = values.fileSize ?? 0
        guard fileSize > 0, fileSize <= JustRemoteProtocol.maxFileTransferBytes else {
            showToast(.warning, L10n.tr("文件大小需在 50 MB 以内", "File must be 50 MB or smaller")); return
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            showToast(.warning, L10n.tr("无法打开所选文件", "Cannot open selected file")); return
        }
        defer { try? handle.close() }

        let id = UUID().uuidString, fileName = url.lastPathComponent.isEmpty ? "SharedFile" : url.lastPathComponent
        let nonce = sessionNonce, chunkBytes = JustRemoteProtocol.fileTransferChunkBytes
        fileTransferProgress = 0.02
        await sendControlAwaitingProcessed(ClientMessageEncoder.FileDropStartMessage(id: id, fileName: fileName, totalBytes: fileSize), nonce: nonce)

        var idx = 0, sent = 0, hasher = SHA256()
        while sent < fileSize {
            guard sessionNonce == nonce, connectionState.isConnected else { return }
            do {
                guard let chunk = try handle.read(upToCount: min(chunkBytes, fileSize - sent)), !chunk.isEmpty else { break }
                hasher.update(data: chunk)
                await sendControlAwaitingProcessed(ClientMessageEncoder.FileDropChunkMessage(id: id, index: idx, dataBase64: chunk.base64EncodedString()), nonce: nonce)
                idx += 1; sent += chunk.count
                fileTransferProgress = min(0.95, Double(sent) / Double(max(fileSize, 1)))
                if sent < fileSize { try? await Task.sleep(nanoseconds: Self.fileChunkPacingNanoseconds(rttMs: rttMs)) }
            } catch {
                fileTransferProgress = nil; showToast(.warning, L10n.tr("文件读取中断", "File read interrupted")); return
            }
        }
        guard sessionNonce == nonce, connectionState.isConnected else { return }
        guard sent == fileSize else {
            fileTransferProgress = nil; showToast(.warning, L10n.tr("文件读取不完整，请重试", "File changed during read, please retry")); return
        }
        await sendControlAwaitingProcessed(ClientMessageEncoder.FileDropFinishMessage(id: id, revealInFinder: revealInFinder, sha256: QUICWire.hexEncode(hasher.finalize())), nonce: nonce)
        guard sessionNonce == nonce, connectionState.isConnected else { return }
        tasks.replace(.outgoingFileResultTimeout) { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled, let self, self.sessionNonce == nonce, self.fileTransferProgress != nil {
                self.fileTransferProgress = nil
                self.showToast(.warning, L10n.tr("文件保存确认超时，请检查 Mac 下载目录", "File transfer confirmation timed out"))
            }
        }
    }

    public nonisolated static func isActionAllowedInObserveOnly(_ action: HostAction, params: [String: String] = [:]) -> Bool {
        switch action {
        case .requestKeyframe, .setPiPMode, .setVirtualDisplay, .setAudio, .setPrivacyMode,
             .setKeepAwake, .refreshTargets, .wakeDisplay, .getDiagnostics, .setCursorVisible: return true
        case .setMic: return params["enabled"] == "false"
        case .missionControl, .appExpose, .spaceLeft, .spaceRight, .showDesktop, .launchpad,
             .zoomIn, .zoomOut, .lockScreen, .activateApp, .setWindowFocusMode, .setAutoLockOnDisconnect: return false
        }
    }

    public func sendAction(_ action: HostAction, params: [String: String] = [:]) {
        guard !isObserveOnly || Self.isActionAllowedInObserveOnly(action, params: params) else { return }
        sendControl(ClientMessageEncoder.ActionMessage(name: action.rawValue, params: params))
    }

    var canSwitchApps: Bool {
        let features = hello?.capabilities?.features ?? []
        let okTarget = activeTarget?.type == .display || (activeTarget?.type == .window && features.contains("windowFocusMode"))
        return connectionState.isConnected && !isObserveOnly && !isMacScreenLocked && okTarget && features.contains("appSwitcher")
    }

    public func dispatchGestureAction(_ action: GestureAction) {
        switch action {
        case .canvasPinch(let d, let c): onCanvasPinch?(d, c)
        case .canvasPinchEnded: onCanvasPinchEnded?()
        case .canvasPan(let dx, let dy): onCanvasPan?(dx, dy)
        case .mouseUp(let x, let y, let b): sendMouseUp(nx: x, ny: y, button: b)
        case _ where isObserveOnly: return
        case .mouseMove(let x, let y): sendMouseMove(nx: x, ny: y)
        case .mouseDown(let x, let y, let b): sendMouseDown(nx: x, ny: y, button: b)
        case .click(let x, let y, let b, let n): sendClick(nx: x, ny: y, button: b, clickCount: n)
        case .rightClick(let x, let y): sendRightClick(nx: x, ny: y)
        case .scroll(let x, let y, let dx, let dy, let p, let m): sendScroll(nx: x, ny: y, dx: dx, dy: dy, phase: p, momentumPhase: m)
        case .hostAction(let a): sendAction(a)
        case .toggleKeyboard: break
        case .haptic(let s): HapticFeedback.trigger(s)
        case .visualRipple(let x, let y, let r): onVisualRipple?(x, y, r)
        case .gestureBadge(let l): showGestureBadge(l)
        }
    }

    // MARK: - Endpoint Probing & Transport Connection

    private func startConnectionAttempt(for host: SavedMacHost, isReconnect: Bool) {
        tearDownSocket(clearState: false)
        attemptedQUICForCurrentConnect = false; activeCandidate = nil
        let nonce = sessionNonce
        if !isReconnect { connectionState = .connecting(stage: L10n.tr("正在连接…", "Connecting…")) }

        let isPureCellular = hasReceivedInitialPath && lastInterfaceTypes.contains(.cellular)
            && !lastInterfaceTypes.contains(.wifi) && !lastInterfaceTypes.contains(.wiredEthernet)
        let candidates = Self.filteredProbeCandidates(host.probeCandidates, isPureCellular: isPureCellular)
        guard !candidates.isEmpty else {
            enterFailedState(L10n.tr("未配置可用的 Mac 地址", "No reachable Mac address configured"), persistent: false); return
        }
        let session = probeSession, attemptIndex = reconnectAttempt
        let pingCache = OSAllocatedUnfairLock<[String: PingAPIResponse]>(initialState: [:])

        tasks.replace(.connect) { [weak self] in
            guard let self else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            var selected = await Self.selectBestCandidate(candidates: candidates, preferLocal: !isPureCellular, isPureCellular: isPureCellular, session: session, pingCache: pingCache)
            guard !Task.isCancelled, self.sessionNonce == nonce else { return }

            if selected == nil, !isPureCellular, !self.sentWoLForSession, let mac = host.macAddress, !mac.isEmpty {
                self.sentWoLForSession = true
                self.connectionState = .connecting(stage: L10n.tr("正在唤醒 Mac…", "Waking Mac…"))
                _ = await Task.detached(priority: .utility) { WakeOnLAN.sendMagicPacket(macAddress: mac) }.value
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled, self.sessionNonce == nonce else { return }
                selected = await Self.selectBestCandidate(candidates: candidates, preferLocal: !isPureCellular, isPureCellular: isPureCellular, session: session, pingCache: pingCache)
                guard !Task.isCancelled, self.sessionNonce == nonce else { return }
            }

            let chosen = selected ?? candidates[attemptIndex % candidates.count]
            let ping = pingCache.withLock { $0[chosen.baseURL] }
            let hasQUIC = (ping?.quicPort ?? 0) > 0 && (ping?.quicCertSHA256.map { QUICWire.isValidCertSHA256Hex($0) } ?? false)
            self.diagnosticLog.recordMilestone("probe", "winner=\(chosen.transport.rawValue) probed=\(selected != nil) candidates=\(candidates.count) elapsedMs=\(Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded())) cellular=\(isPureCellular) quicAdvertised=\(hasQUIC)")
            if !isReconnect { self.connectionState = .connecting(stage: L10n.tr("正在连接…", "Connecting…")) }
            self.activeTransport = chosen.transport

            if let quicPort = ping?.quicPort, quicPort > 0, let cert = ping?.quicCertSHA256, QUICWire.isValidCertSHA256Hex(cert),
               let addr = URL(string: chosen.baseURL)?.host, !addr.isEmpty {
                self.openQUICWithWebSocketFallback(candidate: chosen, hostAddress: addr, quicPort: quicPort, certSHA256: cert, token: host.token, nonce: nonce)
            } else {
                self.openWebSocket(candidate: chosen, token: host.token, nonce: nonce)
            }
        }
    }

    nonisolated static func fileChunkPacingNanoseconds(rttMs: Int?) -> UInt64 {
        QUICFraming.fileChunkPacingNanoseconds(rttMs: rttMs.map(Double.init), queueSaturated: false)
    }

    public nonisolated static func isLocal(_ candidate: SavedMacHost.ProbeCandidate) -> Bool {
        candidate.transport == .lan || candidate.transport == .bonjour
    }

    public nonisolated static func probeTimeoutSeconds(isLocal: Bool, isPureCellular: Bool) -> TimeInterval {
        isLocal ? 1.4 : (isPureCellular ? 3.5 : 3.0)
    }

    public nonisolated static func filteredProbeCandidates(_ raw: [SavedMacHost.ProbeCandidate], isPureCellular: Bool) -> [SavedMacHost.ProbeCandidate] {
        guard isPureCellular else { return raw }
        let remote = raw.filter { !isLocal($0) }
        return remote.isEmpty ? raw : remote.sorted { ($0.transport == .tailscale ? 0 : 1) < ($1.transport == .tailscale ? 0 : 1) }
    }

    public nonisolated static func quicConnectTimeoutMilliseconds(isLocal: Bool) -> Int { isLocal ? 1500 : 3000 }

    private nonisolated static func selectBestCandidate(
        candidates: [SavedMacHost.ProbeCandidate], preferLocal: Bool, isPureCellular: Bool,
        session: URLSession, pingCache: OSAllocatedUnfairLock<[String: PingAPIResponse]>? = nil
    ) async -> SavedMacHost.ProbeCandidate? {
        await selectBestCandidate(candidates: candidates, preferLocal: preferLocal, isPureCellular: isPureCellular) { cand, timeout in
            guard let ping = await probeCandidate(baseURL: cand.baseURL, timeout: timeout, session: session) else { return false }
            pingCache?.withLock { $0[cand.baseURL] = ping }; return true
        }
    }

    nonisolated static func selectBestCandidate(
        candidates: [SavedMacHost.ProbeCandidate], preferLocal: Bool = true, isPureCellular: Bool = false,
        lanGraceNanoseconds: UInt64 = 350_000_000,
        probe: @escaping @Sendable (SavedMacHost.ProbeCandidate, TimeInterval) async -> Bool
    ) async -> SavedMacHost.ProbeCandidate? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1, let only = candidates.first {
            return await probe(only, probeTimeoutSeconds(isLocal: isLocal(only), isPureCellular: isPureCellular)) ? only : nil
        }
        enum Event: Sendable { case finished(SavedMacHost.ProbeCandidate, Bool), graceExpired }
        let localTotal = preferLocal ? candidates.filter(isLocal).count : 0
        return await withTaskGroup(of: Event.self) { group in
            for c in candidates {
                let t = probeTimeoutSeconds(isLocal: isLocal(c), isPureCellular: isPureCellular)
                group.addTask { .finished(c, await probe(c, t)) }
            }
            var remLocal = localTotal, remoteFallback: SavedMacHost.ProbeCandidate?, graceArmed = false
            while let ev = await group.next() {
                switch ev {
                case .graceExpired:
                    if let fb = remoteFallback { group.cancelAll(); return fb }
                case .finished(let c, let ok):
                    let local = isLocal(c)
                    if local && remLocal > 0 { remLocal -= 1 }
                    if ok {
                        if !preferLocal || local || remLocal == 0 { group.cancelAll(); return c }
                        if remoteFallback == nil { remoteFallback = c }
                        if !graceArmed {
                            graceArmed = true
                            group.addTask { try? await Task.sleep(nanoseconds: lanGraceNanoseconds); return .graceExpired }
                        }
                    } else if remLocal == 0, let fb = remoteFallback { group.cancelAll(); return fb }
                }
            }
            return remoteFallback
        }
    }

    private nonisolated static func probeCandidate(baseURL: String, timeout: TimeInterval, session: URLSession) async -> PingAPIResponse? {
        guard let url = URL(string: "\(baseURL)/api/ping") else { return nil }
        var req = URLRequest(url: url); req.cachePolicy = .reloadIgnoringLocalCacheData; req.timeoutInterval = timeout
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(PingAPIResponse.self, from: data), decoded.ok else { return nil }
        return decoded
    }

    private func prepareTransportSessionState(token: String) {
        videoDecoder.reset(clearParameterSets: true); onRequiresDisplayLayerFlush?()
        lastBaseFrameId = 0
        if let tile = latestCrispTile { latestCrispTile = tile.reconnectPlaceholder }
        isEncrypted = false; activeWireProtocol = nil; hasConfirmedVideoFrame = false
        allowHEVCForSession = true; hevcFailureCount = 0; activePairingToken = token
    }

    private func armConnectHelloTimeout(nonce: UInt64) {
        tasks.replace(.wsConnectTimeout) { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled, let self, self.sessionNonce == nonce {
                self.handleConnectionFailure(reason: L10n.tr("连接超时", "Connection timed out"), nonce: nonce)
            }
        }
    }

    private nonisolated func recordNetworkActivity(nonce: UInt64) {
        hotPathLock.withLockUnchecked { if $0.sessionNonce == nonce { $0.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent() } }
    }

    private nonisolated func dispatchTransportText(_ text: String, nonce: UInt64) {
        recordNetworkActivity(nonce: nonce)
        DispatchQueue.main.async { [weak self] in
            if let self, self.sessionNonce == nonce { self.handleTextMessage(text, nonce: nonce) }
        }
    }

    private nonisolated func dispatchTransportBinary(_ payload: Data, role: QUICStreamRole, recvTimeUs: UInt64, nonce: UInt64) {
        recordNetworkActivity(nonce: nonce)
        if role == .audio, let p = BinaryFrameParser.parse(payload), p.header.frameType == .audioFrame {
            if p.header.encoding == .aacADTS { audioPlayer.enqueueADTS(p.payload) }
            return
        }
        handleBinaryFrameOffMain(payload, nonce: nonce, recvTimeUs: recvTimeUs)
    }

    private func handleTransportAuthenticated(_ active: any RemoteTransportClient, nonce: UInt64) {
        guard sessionNonce == nonce, activeTransportClient === active else { return }
        tasks.cancel(.quicConnectTimeout)
        isEncrypted = true; activeWireProtocol = active.wireProtocol
        hotPathLock.withLockUnchecked { if $0.sessionNonce == nonce { $0.transport = active; $0.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent() } }
        if active.wireProtocol == "quic" {
            diagnosticLog.recordMilestone("quic", "connected")
            armConnectHelloTimeout(nonce: nonce)
        }
        sendClientHelloAndViewport()
        startPingLoop(nonce: nonce)
    }

    private func handleTransportDisconnected(_ active: any RemoteTransportClient, cause: TransportDisconnectCause,
                                             fallbackToWS: (candidate: SavedMacHost.ProbeCandidate, token: String)?, nonce: UInt64) {
        guard sessionNonce == nonce, activeTransportClient === active else { return }
        tasks.cancel(.quicConnectTimeout); activeTransportClient = nil
        hotPathLock.withLockUnchecked { if $0.sessionNonce == nonce { $0.transport = nil } }
        let cat = active.wireProtocol == "quic" ? "quic" : "session"
        switch cause {
        case .serverClosed(let code, let reason):
            let f = Self.quicCloseFailure(code: code, reason: reason)
            diagnosticLog.recordMilestone(cat, "serverClosed code=\(code) retry=\(f.retry)")
            if !f.retry { shouldMaintainConnection = false; if active.wireProtocol == "quic" { showToast(.warning, f.message) } }
            handleConnectionFailure(reason: f.message, nonce: nonce, persistent: f.persistent)
        case .authRejected(let code, let raw) where code == "unauthorized" || code == "rate_limited":
            let msg = L10n.serverError(ServerErrorMessage(type: "error", code: code, message: raw))
            diagnosticLog.recordMilestone(cat, "authRejected code=\(code)")
            shouldMaintainConnection = false; showToast(.error, msg)
            persistCurrentDiagnostics(); hasFinalizedCurrentDiagnosticSession = true; tearDownSocket(clearState: false)
            enterFailedState(msg, persistent: code == "unauthorized")
        case .fatalHandshake(let msg):
            shouldMaintainConnection = false; handleConnectionFailure(reason: msg, nonce: nonce)
        case .networkError(let msg):
            handleConnectionFailure(reason: msg, nonce: nonce)
        case .transport, .authRejected:
            if !isEncrypted, let fb = fallbackToWS {
                diagnosticLog.recordMilestone("quic", "fallback-ws reason=\(cause.logReason)")
                openWebSocket(candidate: fb.candidate, token: fb.token, nonce: nonce)
            } else {
                diagnosticLog.recordMilestone(cat, "closed reason=\(cause.logReason)")
                handleConnectionFailure(reason: L10n.tr("连接已中断", "Connection interrupted"), nonce: nonce)
            }
        }
    }

    private nonisolated func installAuthenticatedTransportEarly(_ active: any RemoteTransportClient, nonce: UInt64) {
        hotPathLock.withLockUnchecked {
            if $0.sessionNonce == nonce { $0.transport = active; $0.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent() }
        }
    }

    private func openQUICWithWebSocketFallback(candidate: SavedMacHost.ProbeCandidate, hostAddress: String, quicPort: UInt16,
                                               certSHA256: String, token: String, nonce: UInt64) {
        attemptedQUICForCurrentConnect = true; activeCandidate = candidate
        prepareTransportSessionState(token: token)
        diagnosticLog.recordMilestone("quic", "connecting port=\(quicPort) transport=\(candidate.transport.rawValue)")
        resetHotPathTransport(nonce: nonce)

        let client = QUICTransportClient(
            host: hostAddress, port: quicPort, expectedCertSHA256: certSHA256, pairingToken: token,
            transportHint: candidate.transport.wireTransportHint,
            onAuthenticated: { [weak self] a in
                self?.installAuthenticatedTransportEarly(a, nonce: nonce)
                DispatchQueue.main.async { self?.handleTransportAuthenticated(a, nonce: nonce) }
            },
            onTextMessage: { [weak self] t in self?.dispatchTransportText(t, nonce: nonce) },
            onBinaryFrame: { [weak self] p, r, ts in self?.dispatchTransportBinary(p, role: r, recvTimeUs: ts, nonce: nonce) },
            onDisconnected: { [weak self] a, c in DispatchQueue.main.async { self?.handleTransportDisconnected(a, cause: c, fallbackToWS: (candidate, token), nonce: nonce) } }
        )
        activeTransportClient = client
        let ms = Self.quicConnectTimeoutMilliseconds(isLocal: Self.isLocal(candidate))
        tasks.replace(.quicConnectTimeout) { [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled, let self, self.sessionNonce == nonce, self.activeTransportClient === client, !self.isEncrypted else { return }
            self.activeTransportClient = nil; client.cancel()
            self.diagnosticLog.recordMilestone("quic", "fallback-ws reason=timeout_\(ms)ms")
            self.openWebSocket(candidate: candidate, token: token, nonce: nonce)
        }
        client.start()
    }

    private func openWebSocket(candidate: SavedMacHost.ProbeCandidate, token: String, nonce: UInt64) {
        activeCandidate = candidate; tasks.cancel(.quicConnectTimeout)
        activeTransportClient?.cancel(); activeTransportClient = nil
        guard let wsURL = Self.makeWebSocketURL(baseURL: candidate.baseURL, transportHint: candidate.transport.wireTransportHint) else {
            handleConnectionFailure(reason: L10n.tr("WebSocket 地址格式错误", "Invalid WebSocket address."), nonce: nonce); return
        }
        prepareTransportSessionState(token: token); resetHotPathTransport(nonce: nonce); armConnectHelloTimeout(nonce: nonce)
        let client = WebSocketTransportClient(
            url: wsURL, pairingToken: token,
            onAuthenticated: { [weak self] a in
                self?.installAuthenticatedTransportEarly(a, nonce: nonce)
                DispatchQueue.main.async { self?.handleTransportAuthenticated(a, nonce: nonce) }
            },
            onTextMessage: { [weak self] t in self?.dispatchTransportText(t, nonce: nonce) },
            onBinaryFrame: { [weak self] p, r, ts in self?.dispatchTransportBinary(p, role: r, recvTimeUs: ts, nonce: nonce) },
            onNetworkActivity: { [weak self] in self?.recordNetworkActivity(nonce: nonce) },
            onDisconnected: { [weak self] a, c in DispatchQueue.main.async { self?.handleTransportDisconnected(a, cause: c, fallbackToWS: nil, nonce: nonce) } }
        )
        activeTransportClient = client
        client.start()
    }

    public nonisolated static func makeWebSocketParameters(isTLS: Bool) -> NWParameters { WebSocketTransportClient.makeParameters(isTLS: isTLS) }
    public nonisolated static func makeWebSocketURL(baseURL: String, transportHint: String) -> URL? { WebSocketTransportClient.makeURL(baseURL: baseURL, transportHint: transportHint) }

    private func startPingLoop(nonce: UInt64) {
        tasks.replace(.ping) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.5))
                if let self, self.sessionNonce == nonce, self.connectionState.isConnected { self.sendControl(ClientMessageEncoder.PingMessage()) }
            }
        }
    }

    // MARK: - Protocol Control & Binary Frame Handling

    private func sendClientHelloAndViewport() {
        let caps = allowHEVCForSession ? HardwareVideoDecoder.hardwareDecodeCapabilities() : HEVCHardwareDecodeCapabilities(supports444: false, supports42210: false)
        diagnosticLog.recordMilestone("caps", "wire=\(activeWireProtocol ?? "ws") hevc=\(allowHEVCForSession) hevc444=\(caps.supports444) hevc42210=\(caps.supports42210) crispQoiLzfse=true")
        sendControl(makeClientHelloMessage(hevc: allowHEVCForSession, hevc444: allowHEVCForSession && caps.supports444, hevc42210: allowHEVCForSession && caps.supports42210))
        sendViewport(lastSentViewport)
    }

    private func resetHotPathTransport(nonce: UInt64) {
        hotPathLock.withLockUnchecked { s in
            s.sessionNonce = nonce; s.transport = nil; s.lastVideoFrameId = 0; s.lastKeyframeRequestTime = 0
            s.fpsWindowStart = CFAbsoluteTimeGetCurrent(); s.fpsWindowFrames = 0
        }
    }

    func handleTextMessage(_ text: String, nonce: UInt64) {
        guard let message = ServerMessage.decode(from: text) else { return }
        switch message {
        case .authChallenge, .authOk, .clipboardAck, .unknown: break

        case .hello(let payload):
            tasks.cancel(.wsConnectTimeout)
            hello = payload; displays = payload.displays; windows = payload.windows; activeTarget = payload.activeTarget
            permissions = payload.permissions; audioEnabled = payload.audioEnabled ?? false
            isMicDriverInstalled = payload.micDriverInstalled ?? false; isPhoneMicEnabled = payload.micEnabled ?? false
            privacyModeEnabled = payload.privacyModeEnabled ?? false; privacyOverrideAlert = false
            autoLockOnDisconnect = payload.autoLockOnDisconnect ?? false; lastSentCursorVisible = nil
            preparePiPAudioSession()
            if audioEnabled { audioPlayer.setMuted(isAudioMuted); audioPlayer.start() } else { audioPlayer.stop(deactivateSession: false) }
            if let macNatural = payload.macNaturalScroll { hostStore.preferences.naturalScroll = macNatural }
            reconnectAttempt = 0
            hotPathLock.withLockUnchecked { $0.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent() }
            if let wp = payload.wireProtocol { activeWireProtocol = wp }
            connectionState = .connected
            diagnosticLog.recordMilestone("hello", "transport=\(payload.transport) wire=\(payload.wireProtocol ?? activeWireProtocol ?? "ws") proto=\(payload.protocolVersion) displays=\(payload.displays.count) windows=\(payload.windows.count) features=\(payload.capabilities?.features.count ?? 0)")
            if (activeWireProtocol ?? "ws") == "ws", !attemptedQUICForCurrentConnect, let cand = activeCandidate,
               let tok = activeHost?.token ?? (!activePairingToken.isEmpty ? activePairingToken : nil) {
                scheduleOneShotQUICUpgrade(candidate: cand, token: tok, nonce: nonce)
            }
            appliedVirtualDisplayOnSession = nil
            if let d = desiredVirtualDisplaySize { setVirtualDisplay(enabled: true, width: d.width, height: d.height, scale: Double(d.scale)) }
            else if isAdaptingDisplay { armDisplayAdaptation(reason: .initialConnect, expectedAspectRatio: expectedDisplayAspectRatio) }
            if !privacyModeEnabled { setPrivacyMode(enabled: true) }
            if !isAudioMuted && !audioEnabled { setAudio(enabled: true, muteMac: true) }
            else if isAudioMuted && audioEnabled { setAudio(enabled: false, muteMac: false) }
            if isPiPActive { sendAction(.setPiPMode, params: ["enabled": "true"]) }
            if payload.capabilities?.features.contains("appSwitcher") == true { sendControl(ClientMessageEncoder.ActionMessage(name: "watchApps", params: [:])) }
            if let pending = pendingUnpersistedHost, pending.id == activeHost?.id {
                activeHost = hostStore.upsertHost(pending); pendingUnpersistedHost = nil
            }
            if let hostId = activeHost?.id {
                hostStore.updateHostMetadata(id: hostId, from: payload)
                if let refreshed = hostStore.savedHosts.first(where: { $0.id == hostId }) { activeHost = refreshed }
            }
            applyScreenLockState(locked: payload.screenLocked ?? false, isFreshConnect: true)
            helloEpoch &+= 1
            HapticFeedback.trigger(.success)

        case .targetsUpdate(let u): displays = u.displays; windows = u.windows; activeTarget = u.activeTarget
        case .stats(let st): stats = st; if let r = st.rttMs { recordRTTMs(r) }
        case .cursor(let cur):
            cursorState.shape = cur.shape; cursorState.visible = cur.visible
            if (CFAbsoluteTimeGetCurrent() - lastLocalMoveTimestamp) >= Self.cursorEchoSuppressionWindow(rttMs: rttMs) {
                cursorState.x = JustRemoteProtocol.clamp01(cur.x); cursorState.y = JustRemoteProtocol.clamp01(cur.y); cursorState.isLocalOverride = false
            }
            onCursorUpdate?(cursorState)
        case .pong(let p): recordRTTMs(max(0, Int(Int64(Date().timeIntervalSince1970 * 1000) - p.ts)))
        case .promptAck(let ack): if !ack.ok { showToast(.warning, L10n.tr("文本输入失败", "Text injection failed")) }
        case .appsUpdate(let u):
            for app in u.apps { if let d = app.icon { appIcons[app.id] = UIImage(data: d) } }
            switchableApps = u.apps

        case .actionResult(let res):
            if res.name == HostAction.getDiagnostics.rawValue { resolvePendingDiagnostics(res.ok ? res.message : nil); return }
            if let ae = res.audioEnabled {
                audioEnabled = ae
                if ae { audioPlayer.setMuted(isAudioMuted); audioPlayer.start() } else { audioPlayer.stop(deactivateSession: false) }
            }
            if let pm = res.privacyModeEnabled { privacyModeEnabled = pm; if pm { privacyOverrideAlert = false } }
            if let al = res.autoLockOnDisconnect { autoLockOnDisconnect = al }
            if let ins = res.micDriverInstalled { isMicDriverInstalled = ins }
            if let en = res.micEnabled { isPhoneMicEnabled = en }
            if !res.ok {
                switch res.name {
                case HostAction.setAudio.rawValue: audioEnabled = false; audioPlayer.stop(deactivateSession: false)
                case HostAction.setPrivacyMode.rawValue: privacyModeEnabled = false
                case HostAction.setMic.rawValue: isPhoneMicEnabled = false
                case HostAction.setVirtualDisplay.rawValue: expectedDisplayAspectRatio = nil; finishDisplayAdaptationImmediately()
                case HostAction.setWindowFocusMode.rawValue: sendAction(.requestKeyframe)
                default: break
                }
                showToast(.warning, L10n.hostMessage(res.message))
            }

        case .privacyState(let s): applyPrivacyState(s)
        case .screenLockState(let s): applyScreenLockState(locked: s.locked, isFreshConnect: false)
        case .inputFocus(let f): applyInputFocus(f)
        case .fileDropResult(let r):
            tasks.cancel(.outgoingFileResultTimeout); fileTransferProgress = nil
            if r.ok {
                showToast(.success, L10n.tr("已传至 Mac 下载文件夹：\(r.savedName ?? "File")", "Saved to Mac Downloads: \(r.savedName ?? "File")"))
                HapticFeedback.trigger(.success)
            } else {
                showToast(.warning, r.message.isEmpty ? L10n.tr("文件传输失败", "File transfer failed") : L10n.hostMessage(r.message))
            }
        case .clipboardFileOffer(let o): applyClipboardFileOffer(o)
        case .fileFetchChunk(let c): handleIncomingFileChunk(c)
        case .fileFetchResult(let r): handleIncomingFileResult(r)
        case .error(let err):
            let msg = L10n.serverError(err); showToast(.error, msg)
            if err.code == "unauthorized" {
                shouldMaintainConnection = false; tearDownSocket(clearState: false); enterFailedState(msg, persistent: true)
            }
        }
    }

    private nonisolated func sendControlDirect<T: Encodable>(_ message: T, nonce: UInt64) {
        guard let t = hotPathLock.withLockUnchecked({ $0.sessionNonce == nonce ? $0.transport : nil }),
              let json = ClientMessageEncoder.encodeJSON(message) else { return }
        t.sendControlJSON(json, completion: nil)
    }

    private nonisolated func sendControlAwaitingProcessed<T: Encodable>(_ message: T, nonce: UInt64) async {
        guard let t = hotPathLock.withLockUnchecked({ $0.sessionNonce == nonce ? $0.transport : nil }),
              let json = ClientMessageEncoder.encodeJSON(message) else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let done = OSAllocatedUnfairLock(initialState: false)
            t.sendControlJSON(json) { if done.withLock({ let d = $0; $0 = true; return !d }) { cont.resume() } }
        }
    }

    private nonisolated func sendAck(_ header: BinaryFrameHeader, nowMs: Int64, decodeMs: Double?, recvTimeUs: UInt64, nonce: UInt64) {
        sendControlDirect(ClientMessageEncoder.AckMessage(frameId: header.frameId, frameType: header.frameType.rawValue,
                                                          receivedAt: nowMs, decodeMs: decodeMs, recvTimeUs: recvTimeUs), nonce: nonce)
    }

    private nonisolated func handleBinaryFrameOffMain(_ data: Data, nonce: UInt64, recvTimeUs: UInt64) {
        guard let parsed = BinaryFrameParser.parse(data) else { return }
        let h = parsed.header
        if h.frameType == .audioFrame { if h.encoding == .aacADTS { audioPlayer.enqueueADTS(parsed.payload) }; return }
        if h.frameType == .clipboardImage { return }
        let isCrisp = h.frameType == .crispTile || h.frameType == .dirtyRectPatch
        let crispEpoch = isCrisp ? hotPathLock.withLockUnchecked { $0.crispEpoch } : 0
        let decoder = videoDecoder
        let targetQueue = isCrisp ? crispDecodeQueue : decodeQueue
        targetQueue.async { [weak self] in
            guard let self, self.hotPathLock.withLockUnchecked({ $0.sessionNonce == nonce && (!isCrisp || $0.crispEpoch == crispEpoch) }) else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

            if h.frameType == .crispTile {
                let (latest, rtt) = self.hotPathLock.withLockUnchecked { ($0.lastVideoFrameId, $0.latestRTTMs) }
                if !Self.shouldAcceptCrispTile(tileFrameId: h.frameId, isForced: h.isForcedCrisp, lastBaseFrameId: latest, lastVideoFrameId: latest, hasActiveCrispTile: false, rttMs: rtt) {
                    self.sendAck(h, nowMs: nowMs, decodeMs: nil, recvTimeUs: recvTimeUs, nonce: nonce)
                    self.diagnosticLog.record("crisp", "tileDrop id=\(h.frameId) base=\(latest) hasTile=false preDecode=true")
                    return
                }
            } else if h.frameType == .dirtyRectPatch {
                let (latest, hasCrisp) = self.hotPathLock.withLockUnchecked { ($0.lastVideoFrameId, $0.hasActiveCrispTile) }
                if h.frameId < latest || !decoder.hasActiveCrispBacking {
                    self.sendAck(h, nowMs: nowMs, decodeMs: nil, recvTimeUs: recvTimeUs, nonce: nonce)
                    self.diagnosticLog.record("crisp", "patchDrop id=\(h.frameId) base=\(latest) hasTile=\(hasCrisp) preDecode=true")
                    return
                }
            }

            let event = decoder.decode(frame: parsed)
            if case .awaitingKeyframe = event {
                if self.shouldRequestRecoveryKeyframe(nonce: nonce) {
                    self.diagnosticLog.record("video", "requestKeyframe awaitingKeyframe frameId=\(h.frameId)")
                    self.sendControlDirect(ClientMessageEncoder.ActionMessage(name: HostAction.requestKeyframe.rawValue, params: [:]), nonce: nonce)
                }
                return
            }

            if case .videoSample(let sb, let vh, let decodeMs) = event,
               let direct = self.hotPathLock.withLockUnchecked({ $0.sessionNonce == nonce ? $0.directVideoHandler : nil }) {
                let accepted = direct(sb, vh)
                self.sendAck(vh, nowMs: nowMs, decodeMs: decodeMs, recvTimeUs: recvTimeUs, nonce: nonce)
                let newW = Int(vh.displayW), newH = Int(vh.displayH)
                let plan = self.hotPathLock.withLockUnchecked { s -> (Bool, Bool, Double?) in
                    guard s.sessionNonce == nonce else { return (false, false, nil) }
                    let dimsChanged = newW > 0 && newH > 0 && (s.lastVideoWidth != newW || s.lastVideoHeight != newH)
                    if dimsChanged { s.lastVideoWidth = newW; s.lastVideoHeight = newH }
                    if accepted { s.lastVideoFrameId = max(s.lastVideoFrameId, vh.frameId) }
                    s.latestDecodeMs = decodeMs
                    let fps = s.recordFrameForFPS(now: CFAbsoluteTimeGetCurrent())
                    if accepted && vh.isKeyframe { s.lastKeyframeRequestTime = 0 }
                    return (!accepted || vh.isKeyframe || dimsChanged || s.hasActiveCrispTile || s.isAdaptingDisplay || fps != nil, dimsChanged, fps)
                }
                if plan.0 {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.sessionNonce == nonce else { return }
                        if plan.1 { self.videoDimensions = CGSize(width: newW, height: newH); self.diagnosticLog.recordMilestone("video", "dimensions=\(newW)x\(newH)") }
                        self.lastBaseFrameId = vh.frameId; self.clientDecodeMs = decodeMs
                        if let fps = plan.2 { self.clientFps = fps }
                        if accepted { self.confirmVideoFrameDisplayed(frameId: vh.frameId) } else { self.reportVideoRendererFailure(encoding: vh.encoding) }
                    }
                }
                return
            }

            let decodeMs: Double? = switch event {
            case .videoSample(_, _, let ms), .crispTile(_, _, _, let ms), .crispPatch(_, _, _, let ms): ms
            case .awaitingKeyframe, .none: nil
            }
            self.sendAck(h, nowMs: nowMs, decodeMs: decodeMs, recvTimeUs: recvTimeUs, nonce: nonce)
            guard let event else {
                self.diagnosticLog.recordMilestone("decode", "failed type=\(h.frameType.rawValue) enc=\(h.encoding.rawValue) bytes=\(parsed.payload.count)"); return
            }
            if isCrisp, self.hotPathLock.withLockUnchecked({ $0.sessionNonce != nonce || $0.crispEpoch != crispEpoch }) {
                decoder.invalidateCrispBacking(upToFrameId: h.frameId)
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionNonce == nonce,
                      !isCrisp || self.hotPathLock.withLockUnchecked({ $0.crispEpoch == crispEpoch }) else { return }
                let syncDims: (BinaryFrameHeader) -> Void = { hdr in
                    let sz = CGSize(width: Int(hdr.displayW), height: Int(hdr.displayH))
                    if sz.width > 0, sz.height > 0, self.videoDimensions != sz {
                        self.videoDimensions = sz
                        self.diagnosticLog.recordMilestone("video", "dimensions=\(Int(sz.width))x\(Int(sz.height))")
                        self.hotPathLock.withLockUnchecked { $0.lastVideoWidth = Int(hdr.displayW); $0.lastVideoHeight = Int(hdr.displayH) }
                    }
                }
                switch event {
                case .crispTile(let img, let ch, let normRect, let ms):
                    self.diagnosticLog.record("crisp", "tile enc=\(Self.encodingLabel(ch.encoding)) \(img.width)x\(img.height) decodeMs=\(String(format: "%.1f", ms)) forced=\(ch.isForcedCrisp)")
                    let latest = self.latestVideoFrameId, hasCrisp = self.latestCrispTile != nil
                    if Self.shouldAcceptCrispTile(tileFrameId: ch.frameId, isForced: ch.isForcedCrisp, lastBaseFrameId: self.lastBaseFrameId,
                                                  lastVideoFrameId: latest, hasActiveCrispTile: hasCrisp, rttMs: self.rttMs) {
                        syncDims(ch)
                        let effId = max(ch.frameId, latest)
                        self.latestCrispTile = CrispTileOverlay(image: img, normalizedRect: normRect, frameId: effId)
                        self.hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = true }
                        self.clientDecodeMs = ms; self.onFrameImageUpdate?(); self.checkDisplayAdaptationComplete(frameId: effId)
                    } else {
                        if !hasCrisp { self.videoDecoder.invalidateCrispBacking(upToFrameId: ch.frameId) }
                        self.diagnosticLog.record("crisp", "tileDrop id=\(ch.frameId) base=\(latest) hasTile=\(hasCrisp)")
                    }
                case .crispPatch(let img, let ph, let normRect, let ms):
                    let latest = self.latestVideoFrameId
                    if self.latestCrispTile != nil && ph.frameId >= latest {
                        syncDims(ph)
                        self.onCrispPatch?(CrispPatch(image: img, normalizedRect: normRect, frameId: ph.frameId))
                        self.clientDecodeMs = ms
                        if let fps = self.hotPathLock.withLockUnchecked({ $0.recordFrameForFPS(now: CFAbsoluteTimeGetCurrent()) }) { self.clientFps = fps }
                    } else {
                        self.diagnosticLog.record("crisp", "patchDrop id=\(ph.frameId) base=\(latest) hasTile=\(self.latestCrispTile != nil)")
                    }
                case .videoSample, .awaitingKeyframe: break
                }
            }
        }
    }

    // MARK: - Reconnection & Network Path Monitoring

    private func handleConnectionFailure(reason: String, nonce: UInt64, persistent: Bool = false) {
        guard sessionNonce == nonce, !isManualDisconnect else { return }
        tearDownSocket(clearState: !shouldMaintainConnection)
        guard shouldMaintainConnection, let host = activeHost else {
            enterFailedState(reason, persistent: persistent); diagnosticLog.recordMilestone("session", "failed")
            persistCurrentDiagnostics(); hasFinalizedCurrentDiagnosticSession = true; return
        }
        reconnectAttempt += 1
        connectionState = .reconnecting(attempt: reconnectAttempt, reason: reason)
        let delay = min(pow(1.6, Double(reconnectAttempt - 1)), 6.0)
        tasks.replace(.reconnect) { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled, let self, self.shouldMaintainConnection { self.startConnectionAttempt(for: host, isReconnect: true) }
        }
    }

    private func armLivenessWatchdog(reason: String) {
        guard connectionState.isConnected, shouldMaintainConnection, isEncrypted else { return }
        let nonce = sessionNonce, armedAt = CFAbsoluteTimeGetCurrent()
        let probeWindowSec = min(3.0, max(1.2, (smoothedRttMs ?? 0) / 1000.0 * 4.0))
        sendControl(ClientMessageEncoder.PingMessage())
        tasks.replace(.livenessWatchdog) { [weak self] in
            for attempt in 1...2 {
                try? await Task.sleep(for: .seconds(probeWindowSec))
                guard !Task.isCancelled, let self, self.sessionNonce == nonce, self.connectionState.isConnected, self.shouldMaintainConnection, self.isEncrypted else { return }
                if self.hotPathLock.withLockUnchecked({ $0.lastNetworkActivityTime }) >= armedAt { return }
                if attempt == 1 { self.sendControl(ClientMessageEncoder.PingMessage()) } else { self.handleConnectionFailure(reason: reason, nonce: nonce) }
            }
        }
    }

    private func startNetworkPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let types = Set([NWInterface.InterfaceType.wifi, .cellular, .wiredEthernet, .other].filter { path.usesInterfaceType($0) })
            Task { @MainActor [weak self] in self?.handleNetworkPath(satisfied: path.status == .satisfied, interfaces: types) }
        }
        monitor.start(queue: pathQueue); pathMonitor = monitor
    }

    func handleNetworkPath(satisfied: Bool, interfaces: Set<NWInterface.InterfaceType>) {
        let changed = hasReceivedInitialPath && (satisfied != lastNetworkSatisfied || interfaces != lastInterfaceTypes)
        hasReceivedInitialPath = true; lastNetworkSatisfied = satisfied; lastInterfaceTypes = interfaces
        guard changed, satisfied, shouldMaintainConnection, isAppInForeground || isPiPActive, let host = activeHost else { return }
        if connectionState.isConnected { armLivenessWatchdog(reason: L10n.tr("网络已切换，正在无缝重连", "Network changed, reconnecting")) }
        else { reconnectAttempt = 0; startConnectionAttempt(for: host, isReconnect: true) }
    }

    private func scheduleOneShotQUICUpgrade(candidate: SavedMacHost.ProbeCandidate, token: String, nonce: UInt64) {
        attemptedQUICForCurrentConnect = true
        let session = probeSession
        tasks.replace(.quicUpgrade) { [weak self] in
            guard let ping = await Self.probeCandidate(baseURL: candidate.baseURL, timeout: 1.5, session: session),
                  !Task.isCancelled, let self, self.sessionNonce == nonce, self.connectionState.isConnected,
                  (self.activeWireProtocol ?? "ws") == "ws",
                  let qPort = ping.quicPort, qPort > 0, let cert = ping.quicCertSHA256, QUICWire.isValidCertSHA256Hex(cert),
                  let addr = URL(string: candidate.baseURL)?.host, !addr.isEmpty else { return }
            self.diagnosticLog.recordMilestone("quic", "upgrade-from-ws port=\(qPort) transport=\(candidate.transport.rawValue)")
            self.tearDownSocket(clearState: false)
            self.openQUICWithWebSocketFallback(candidate: candidate, hostAddress: addr, quicPort: qPort, certSHA256: cert, token: token, nonce: self.sessionNonce)
        }
    }

    // MARK: - Teardown, Utilities & Diagnostics

    private func sendControl<T: Encodable>(_ message: T) {
        if let hook = onSendControlForTesting, let json = ClientMessageEncoder.encodeJSON(message) { hook(json) }
        sendControlDirect(message, nonce: sessionNonce)
    }

    private func tearDownSocket(clearState: Bool) {
        cancelAllTouchInput(); resolvePendingDiagnostics(nil)
        sessionNonce &+= 1; isFailurePersistent = false
        tasks.cancelAll(excluding: [.toastClear, .badgeClear])
        fileTransferProgress = nil; activeIncomingFile?.cleanupFiles(); activeIncomingFile = nil
        incomingFileProgress = nil; pendingMacFileOffer = nil
        isMacScreenLocked = false; isPhoneMicEnabled = false; lastSentCursorVisible = nil; macInputFocus = .idle

        activeTransportClient?.cancel(); activeTransportClient = nil
        hotPathLock.withLockUnchecked { s in
            s.sessionNonce = sessionNonce; s.crispEpoch &+= 1; s.transport = nil; s.lastVideoFrameId = 0
            if clearState { s.latestRTTMs = nil; s.hasActiveCrispTile = false; s.isAdaptingDisplay = false }
        }
        switchableApps = []; appIcons.removeAll(); isEncrypted = false
        hasConfirmedVideoFrame = false; appliedVirtualDisplayOnSession = nil
        audioPlayer.stop(deactivateSession: clearState); videoDecoder.reset(clearParameterSets: clearState)

        guard clearState else { return }
        activeWireProtocol = nil; activeCandidate = nil; attemptedQUICForCurrentConnect = false
        hello = nil; displays = []; windows = []; activeTarget = nil
        desiredVirtualDisplaySize = nil; lastSentViewport = .full
        audioEnabled = false; isMicDriverInstalled = false; privacyModeEnabled = false; privacyOverrideAlert = false
        autoLockOnDisconnect = false; lockEpoch = 0; autoUnlockEpochTriggered = 0
        isPiPActive = false; isAudioSessionReadyForPiP = false; isAdaptingDisplay = false; isObserveOnly = false
        hasCompletedInitialDisplaySync = false; expectedDisplayAspectRatio = nil; adaptationStartFrameId = 0
        stats = nil; clientDecodeMs = nil; clientFps = nil; rttMs = nil; smoothedRttMs = nil; latestCrispTile = nil
        onRequiresDisplayLayerFlush?()
    }

    func enterFailedState(_ message: String, persistent: Bool, autoDismissSeconds: Double = transientFailureDismissSeconds) {
        isFailurePersistent = persistent
        connectionState = .failed(message)
        if persistent {
            tasks.cancel(.failureAutoDismiss)
        } else {
            tasks.replace(.failureAutoDismiss) { [weak self] in
                try? await Task.sleep(for: .seconds(autoDismissSeconds))
                guard !Task.isCancelled, let self, !self.isFailurePersistent, case .failed = self.connectionState else { return }
                self.connectionState = .disconnected
            }
        }
    }

    public func dismissFailure(force: Bool = true) {
        guard case .failed = connectionState else { return }
        if !force && isFailurePersistent { return }
        tasks.cancel(.failureAutoDismiss)
        isFailurePersistent = false
        connectionState = .disconnected
    }

    func showToast(_ kind: ClientToast.Kind, _ message: String) {
        lastToast = ClientToast(kind: kind, message: message)
        tasks.replace(.toastClear) { [weak self] in try? await Task.sleep(for: .seconds(2.6)); if !Task.isCancelled { self?.lastToast = nil } }
    }

    public func showGestureBadge(_ label: String) {
        activeGestureBadge = label
        tasks.replace(.badgeClear) { [weak self] in try? await Task.sleep(for: .milliseconds(900)); if !Task.isCancelled { self?.activeGestureBadge = nil } }
    }

    private nonisolated static func parseArgument(_ flag: String, from args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }; return args[i + 1]
    }

    nonisolated static func quicCloseFailure(code: UInt16, reason: String?) -> (retry: Bool, persistent: Bool, message: String) {
        socketCloseFailure(code == 1008 ? .protocolCode(.policyViolation) : .privateCode(code), reason: reason)
    }

    nonisolated static func socketCloseFailure(_ code: NWProtocolWebSocket.CloseCode?, reason: String?) -> (retry: Bool, persistent: Bool, message: String) {
        switch code {
        case .privateCode(4008): return (true, false, L10n.tr("连接超时", "Connection timed out"))
        case .privateCode(4001): return (false, true, L10n.tr("配对令牌无效", "Invalid pairing token"))
        case .privateCode(4029): return (false, false, L10n.tr("验证失败过多，请稍后重试", "Too many failed attempts"))
        case .protocolCode(.policyViolation) where reason == "Disconnected by host": return (false, false, L10n.tr("Mac 已断开连接", "The Mac ended the connection."))
        case .protocolCode(.policyViolation) where reason == "Replaced by another device": return (false, false, L10n.tr("另一台设备已连接此 Mac", "Another device connected to this Mac."))
        case .protocolCode(.policyViolation): return (false, false, L10n.tr("Mac 拒绝了连接", "The Mac declined the connection."))
        default: return (true, false, L10n.tr("连接已中断", "Connection interrupted"))
        }
    }

    private func resolvePendingDiagnostics(_ report: String?) {
        tasks.cancel(.diagnosticsTimeout)
        let c = pendingDiagnosticsContinuation; pendingDiagnosticsContinuation = nil; c?.resume(returning: report)
    }

    private nonisolated static func encodingLabel(_ encoding: BinaryFrameEncoding) -> String {
        switch encoding {
        case .jpeg: return "JPEG"; case .png: return "PNG"; case .h264AnnexB: return "H.264"
        case .hevcAnnexB: return "HEVC"; case .aacADTS: return "AAC"; case .qoiLzfse: return "QOI+LZFSE"; case .pcmS16LE: return "PCM-S16LE"
        }
    }

    private func buildDiagnosticReport(macReport: String?) -> String {
        let caps = HardwareVideoDecoder.hardwareDecodeCapabilities(), dev = UIDevice.current
        let res = (videoDimensions.width > 0 && videoDimensions.height > 0) ? "\(Int(videoDimensions.width))x\(Int(videoDimensions.height))" : "none"
        let timeline = diagnosticLog.formattedSnapshot()
        return [
            "=== JustRemote Diagnostics ===",
            "device=\(dev.model) os=iOS \(dev.systemVersion) scale=\(String(format: "%.1fx", UIScreen.main.scale))",
            "state=\(connectionState.isConnected ? "connected" : "not_connected") transport=\(stats?.transport ?? activeTransport?.rawValue ?? "none") wire=\(stats?.wireProtocol ?? activeWireProtocol ?? hello?.wireProtocol ?? "none") relay=\(stats?.tailscaleRelay ?? "none") e2ee=\(isEncrypted)",
            "codec=\(stats?.codec ?? "none") resolution=\(res) fps=\((stats?.fps ?? clientFps).map { String(format: "%.1f", $0) } ?? "none") rtt=\(rttMs.map { "\($0)ms" } ?? "none") bitrate=\(stats?.bitrateKbps.map { "\($0)kbps" } ?? "none")",
            "encode=\(stats?.encodeMs.map { String(format: "%.1fms", $0) } ?? "none") decode=\(clientDecodeMs.map { String(format: "%.1fms", $0) } ?? "none") crisp=\(stats?.crispMs.map { String(format: "%.1fms", $0) } ?? "none")",
            "hwProbe hevc444=\(caps.supports444) hevc42210=\(caps.supports42210)",
            "", "--- iOS Timeline ---", timeline.isEmpty ? "(empty)" : timeline,
            "", "--- Mac Host Diagnostics ---", macReport.flatMap { $0.isEmpty ? nil : $0 } ?? "(unavailable)"
        ].joined(separator: "\n")
    }

    @discardableResult
    public func persistCurrentDiagnostics(macReport: String? = nil) -> URL? {
        guard let diagnosticStore, !diagnosticLog.isEmpty else { return nil }
        return diagnosticStore.save(sessionID: diagnosticSessionID, content: buildDiagnosticReport(macReport: macReport ?? lastMacDiagnosticReport))
    }

    public func exportDiagnosticReportFile(timeoutNanoseconds: UInt64 = 800_000_000) async -> (report: String, fileURL: URL?) {
        let macReport: String? = if connectionState.isConnected {
            await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                resolvePendingDiagnostics(nil); pendingDiagnosticsContinuation = cont; sendAction(.getDiagnostics)
                tasks.replace(.diagnosticsTimeout) { [weak self] in
                    try? await Task.sleep(nanoseconds: timeoutNanoseconds); self?.resolvePendingDiagnostics(nil)
                }
            }
        } else { nil }
        if let macReport, !macReport.isEmpty { lastMacDiagnosticReport = macReport }
        let report = buildDiagnosticReport(macReport: macReport ?? lastMacDiagnosticReport)
        return (report, diagnosticStore?.save(sessionID: diagnosticSessionID, content: report))
    }

    public func fetchDiagnosticReport(timeoutNanoseconds: UInt64 = 800_000_000) async -> String {
        await exportDiagnosticReportFile(timeoutNanoseconds: timeoutNanoseconds).report
    }

    // MARK: - Mac -> iPhone File Fetch, RTT, Focus, Privacy & Auto-Unlock

    public nonisolated static func sanitizeIncomingFileName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "JustRemoteFile" }
        let replaced = URL(fileURLWithPath: trimmed).lastPathComponent
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (replaced.isEmpty || replaced == "." || replaced == ".." || replaced == "_") ? "JustRemoteFile" : String(replaced.prefix(180))
    }

    public func applyClipboardFileOffer(_ offer: ClipboardFileOfferMessage) {
        guard !offer.id.isEmpty, offer.totalBytes > 0, offer.totalBytes <= JustRemoteProtocol.maxFileTransferBytes, activeIncomingFile == nil else { return }
        pendingMacFileOffer = offer; let offerID = offer.id
        tasks.replace(.fileOfferDismiss) { [weak self] in
            try? await Task.sleep(for: .seconds(8.5))
            if !Task.isCancelled, self?.pendingMacFileOffer?.id == offerID { self?.pendingMacFileOffer = nil }
        }
    }

    public func dismissMacFileOffer() { tasks.cancel(.fileOfferDismiss); pendingMacFileOffer = nil }

    public func fetchPendingMacFile() {
        guard connectionState.isConnected, let offer = pendingMacFileOffer else { return }
        dismissMacFileOffer(); beginIncomingFileTransfer(for: offer, sendRequest: true)
    }

    public func beginIncomingFileTransfer(for offer: ClipboardFileOfferMessage, sendRequest: Bool) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JustRemoteInbox", isDirectory: true)
            .appendingPathComponent(Self.sanitizeIncomingFileName(offer.id), isDirectory: true)
        let name = Self.sanitizeIncomingFileName(offer.fileName)
        let file = dir.appendingPathComponent(name, isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let handle = try FileHandle(forWritingTo: file)
            activeIncomingFile?.cleanupFiles()
            activeIncomingFile = IncomingFileTransfer(id: offer.id, fileName: name, expectedBytes: offer.totalBytes, tempDirURL: dir, fileURL: file, fileHandle: handle)
            incomingFileProgress = 0.02
            armIncomingFileTimeout(for: offer.id)
            if sendRequest { HapticFeedback.light(); sendControl(ClientMessageEncoder.FileFetchRequestMessage(id: offer.id)) }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            showToast(.warning, L10n.tr("无法准备本地文件缓存", "Could not prepare local file cache"))
        }
    }

    private func armIncomingFileTimeout(for id: String) {
        let sec = max(incomingFileIdleTimeoutSeconds, 0.05)
        tasks.replace(.incomingFileTimeout) { [weak self] in
            try? await Task.sleep(for: .seconds(sec))
            guard !Task.isCancelled, let self, let t = self.activeIncomingFile, t.id == id else { return }
            self.abortIncomingFileTransfer(t, message: L10n.tr("文件获取超时，请重试", "File download timed out"))
        }
    }

    public func clearReceivedMacFile() {
        guard let url = receivedMacFileURL else { return }
        receivedMacFileURL = nil
        let parent = url.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: parent.deletingLastPathComponent().lastPathComponent == "JustRemoteInbox" ? parent : url)
    }

    public func handleIncomingFileChunk(_ chunk: FileFetchChunkMessage) {
        guard let t = activeIncomingFile, t.id == chunk.id else { return }
        if let exp = t.expectedTotalChunks {
            guard chunk.totalChunks == exp else { abortIncomingFileTransfer(t, message: L10n.tr("文件分片校验失败，请重试", "File chunk count mismatch")); return }
        } else {
            guard chunk.totalChunks > 0 else { abortIncomingFileTransfer(t, message: L10n.tr("文件分片校验失败，请重试", "Invalid file chunk metadata")); return }
            t.expectedTotalChunks = chunk.totalChunks
        }
        guard chunk.index == t.nextExpectedIndex, chunk.index < chunk.totalChunks,
              let data = Data(base64Encoded: chunk.dataBase64), !data.isEmpty,
              t.receivedBytes + data.count <= t.expectedBytes, t.receivedBytes + data.count <= JustRemoteProtocol.maxFileTransferBytes else {
            abortIncomingFileTransfer(t, message: L10n.tr("文件接收异常，请重试", "File download interrupted")); return
        }
        do {
            try t.fileHandle?.write(contentsOf: data)
            t.hasher.update(data: data); t.receivedBytes += data.count; t.nextExpectedIndex += 1
            incomingFileProgress = min(max(Double(t.receivedBytes) / Double(max(t.expectedBytes, 1)), 0.05), 0.99)
            armIncomingFileTimeout(for: t.id)
        } catch { abortIncomingFileTransfer(t, message: L10n.tr("写入临时文件失败", "Failed to write temporary file")) }
    }

    public func handleIncomingFileResult(_ result: FileFetchResultMessage) {
        guard let t = activeIncomingFile, t.id == result.id else { return }
        guard result.ok else {
            abortIncomingFileTransfer(t, message: result.message.isEmpty ? L10n.tr("文件获取失败", "File download failed") : L10n.hostMessage(result.message)); return
        }
        guard t.receivedBytes > 0 && t.receivedBytes == t.expectedBytes && t.expectedTotalChunks != nil && t.nextExpectedIndex == t.expectedTotalChunks else {
            abortIncomingFileTransfer(t, message: L10n.tr("文件传输不完整，请重试", "Incomplete file transfer, please retry")); return
        }
        if let exp = result.sha256?.trimmingCharacters(in: .whitespacesAndNewlines), !exp.isEmpty,
           QUICWire.hexEncode(t.hasher.finalize()).caseInsensitiveCompare(exp) != .orderedSame {
            abortIncomingFileTransfer(t, message: L10n.tr("文件校验失败，请重试", "File integrity check failed")); return
        }
        tasks.cancel(.incomingFileTimeout); activeIncomingFile = nil; incomingFileProgress = nil
        t.closeHandle(); HapticFeedback.trigger(.success); receivedMacFileURL = t.fileURL
    }

    private func abortIncomingFileTransfer(_ t: IncomingFileTransfer, message: String) {
        tasks.cancel(.incomingFileTimeout); t.cleanupFiles(); activeIncomingFile = nil; incomingFileProgress = nil
        HapticFeedback.trigger(.warning); showToast(.warning, message)
    }

    public nonisolated static func smoothedRTT(previous: Double?, sample: Int) -> Double {
        let clamped = Double(max(0, sample))
        guard let prev = previous else { return clamped }
        let alpha = clamped < prev ? 0.35 : 0.25
        return prev * (1.0 - alpha) + clamped * alpha
    }

    private func recordRTTMs(_ sample: Int) {
        let next = Self.smoothedRTT(previous: smoothedRttMs, sample: sample)
        smoothedRttMs = next; let rounded = Int(next.rounded()); rttMs = rounded
        hotPathLock.withLockUnchecked { $0.latestRTTMs = rounded }
    }

    public func applyInputFocus(_ msg: InputFocusMessage) {
        macInputFocus = MacInputFocusState(editable: msg.editable, secure: msg.secure, trigger: msg.trigger, sequence: macInputFocus.sequence &+ 1)
    }

    public func applyPrivacyState(_ state: PrivacyStateMessage) {
        privacyModeEnabled = state.enabled
        if !state.enabled && state.reason == "localOverride" { HapticFeedback.trigger(.warning); privacyOverrideAlert = true }
        else if state.enabled { privacyOverrideAlert = false }
    }

    public func applyScreenLockState(locked: Bool, isFreshConnect: Bool = false) {
        let was = isMacScreenLocked; isMacScreenLocked = locked
        if locked { if !was || isFreshConnect { lockEpoch &+= 1; scheduleAutoUnlockIfNeeded() } } else { tasks.cancel(.autoUnlock) }
    }

    private func scheduleAutoUnlockIfNeeded() {
        guard isAppInForeground, connectionState.isConnected, isMacScreenLocked, hasBiometricPasswordForActiveHost,
              !isObserveOnly, autoUnlockEpochTriggered != lockEpoch else { return }
        autoUnlockEpochTriggered = lockEpoch
        let nonce = sessionNonce, epoch = lockEpoch
        tasks.replace(.autoUnlock) { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.isAppInForeground, self.sessionNonce == nonce, self.lockEpoch == epoch,
                  self.connectionState.isConnected, self.isMacScreenLocked, !self.isObserveOnly else { return }
            await self.sendBiometricPassword(submit: true)
        }
    }

    private nonisolated static func preparePNGData(from rawData: Data, maxBytes: Int) -> Data? {
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        if rawData.count <= maxBytes, rawData.count >= 8, Array(rawData.prefix(8)) == pngMagic { return rawData }
        guard let image = UIImage(data: rawData) else { return nil }
        if let png = image.pngData(), png.count <= maxBytes { return png }
        var scale: CGFloat = 0.75
        while scale >= 0.25 {
            let sz = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1.0
            let resized = UIGraphicsImageRenderer(size: sz, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: sz)) }
            if let png = resized.pngData(), png.count <= maxBytes { return png }
            scale *= 0.72
        }
        return nil
    }
}
