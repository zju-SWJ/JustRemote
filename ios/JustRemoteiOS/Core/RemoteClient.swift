import Combine
import CoreGraphics
@preconcurrency import CoreMedia
import CryptoKit
import Foundation
import Network
import os
import UIKit

// MARK: - iOS DiagnosticLog Convenience Helpers (Core Ring Buffer & Store Shared with macOS)

public extension DiagnosticLog {
    func snapshot() -> [String] {
        formattedEntries()
    }

    func formattedTimeline() -> String {
        let lines = formattedEntries()
        return lines.isEmpty ? "(empty)" : lines.joined(separator: "\n")
    }
}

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
    public var x: Double = 0.5
    public var y: Double = 0.5
    public var shape: CursorShape = .arrow
    public var visible: Bool = true
    public var isLocalOverride: Bool = false
}

public struct CrispTileOverlay: @unchecked Sendable {
    public let image: CGImage
    public let normalizedRect: CGRect
    public let frameId: UInt32

    // Frame numbers restart at 1 on every socket. The previous image can
    // bridge a reconnect but must yield to the first accepted video frame.
    var reconnectPlaceholder: Self {
        Self(image: image, normalizedRect: normalizedRect, frameId: 0)
    }

    public var isPartialViewport: Bool {
        normalizedRect.width < 0.99 || normalizedRect.height < 0.99
    }
}

public struct CrispPatch: @unchecked Sendable {
    public let image: CGImage
    public let normalizedRect: CGRect
    public let frameId: UInt32
}

public struct ClientToast: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case info
        case success
        case warning
        case error

        public var systemImage: String {
            switch self {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }
    }

    public var id: UUID = UUID()
    public var kind: Kind = .info
    public let message: String
}

public struct MacInputFocusState: Equatable, Sendable {
    public let editable: Bool
    public let secure: Bool
    public let trigger: String
    public let sequence: UInt64

    public static let idle = MacInputFocusState(editable: false, secure: false, trigger: "", sequence: 0)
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
    @Published public private(set) var activeWireProtocol: String?
    @Published public private(set) var helloEpoch: UInt64 = 0
    @Published public private(set) var hello: HelloMessage?
    @Published public private(set) var displays: [DisplayInfo] = []
    @Published public private(set) var windows: [WindowInfo] = []
    @Published private(set) var switchableApps: [SwitchableApp] = []
    private(set) var appIcons: [Int32: UIImage] = [:]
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
    @Published public private(set) var lastToast: ClientToast?
    @Published public private(set) var activeGestureBadge: String?
    @Published public private(set) var isUsingH264Stream: Bool = false
    @Published public private(set) var isEncrypted: Bool = false
    @Published public private(set) var hasConfirmedVideoFrame: Bool = false
    @Published public private(set) var audioEnabled: Bool = false
    @Published public private(set) var isAudioMuted: Bool = true
    @Published public private(set) var isMicDriverInstalled: Bool = false
    @Published public private(set) var isPhoneMicEnabled: Bool = false
    @Published public private(set) var privacyModeEnabled: Bool = false
    @Published public var privacyOverrideAlert: Bool = false
    @Published public private(set) var isMacScreenLocked: Bool = false
    @Published public private(set) var autoLockOnDisconnect: Bool = false
    @Published public private(set) var macInputFocus: MacInputFocusState = .idle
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
    /// Signals that a local canvas pinch gesture ended (used to snap micro-zoom back to `1.0×`).
    public var onCanvasPinchEnded: (() -> Void)?
    /// Live canvas zoom state shared with both full-screen and half-fold touch controllers.
    public var isCanvasZoomed: Bool = false
    /// Local canvas pan (used when 2-finger dragging a zoomed canvas in Direct Touch mode).
    public var onCanvasPan: ((Double, Double) -> Void)?
    var cancelTrackpadInput: (() -> Void)?
    var cancelCanvasInput: (() -> Void)?
    var onSendControlForTesting: ((String) -> Void)?

    public func cancelAllTouchInput() {
        cancelTrackpadInput?()
        cancelCanvasInput?()
    }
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
        var transport: (any RemoteTransportClient)?
        var directVideoHandler: (@Sendable (CMSampleBuffer, BinaryFrameHeader) -> Bool)?
        var lastNetworkActivityTime: CFAbsoluteTime = 0
        var lastKeyframeRequestTime: CFAbsoluteTime = 0
        var latestRTTMs: Int? = nil
        var lastVideoWidth: Int = 1920
        var lastVideoHeight: Int = 1200
        var lastVideoFrameId: UInt32 = 0
        var hasActiveCrispTile: Bool = false
        var isAdaptingDisplay: Bool = false
        var isUsingH264Stream: Bool = false
        var fpsWindowStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
        var fpsWindowFrames: Int = 0
        var latestDecodeMs: Double = 0

        mutating func recordFrameForFPS(now: CFAbsoluteTime) -> Double? {
            fpsWindowFrames += 1
            let elapsed = now - fpsWindowStart
            guard elapsed >= 1.0 else { return nil }
            let fps = Double(fpsWindowFrames) / elapsed
            fpsWindowFrames = 0
            fpsWindowStart = now
            return fps
        }
    }

    private enum TaskKey: Hashable {
        case connect
        case wsConnectTimeout
        case quicConnectTimeout
        case quicUpgrade
        case ping
        case reconnect
        case livenessWatchdog
        case displayAdaptationTimeout
        case displayAdaptationSettle
        case toastClear
        case badgeClear
        case fileOfferDismiss
        case incomingFileTimeout
        case outgoingFileResultTimeout
        case diagnosticsTimeout
        case autoUnlock
    }

    private struct TaskBag<Key: Hashable> {
        private var storage: [Key: Task<Void, Never>] = [:]

        mutating func replace(_ key: Key, operation: @escaping @MainActor () async -> Void) {
            storage[key]?.cancel()
            storage[key] = Task { await operation() }
        }

        mutating func cancel(_ key: Key) {
            storage.removeValue(forKey: key)?.cancel()
        }

        mutating func cancelAll(excluding excluded: Set<Key> = []) {
            for key in Array(storage.keys) where !excluded.contains(key) {
                storage.removeValue(forKey: key)?.cancel()
            }
        }

        func contains(_ key: Key) -> Bool {
            storage[key] != nil
        }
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

    public let diagnosticLog = DiagnosticLog()
    public let diagnosticStore: DiagnosticRecordStore?
    private var diagnosticSessionID: String = DiagnosticRecordStore.makeSessionID()
    private var lastMacDiagnosticReport: String? = nil
    private var hasFinalizedCurrentDiagnosticSession: Bool = false
    private let probeSession: URLSession
    private var activeTransportClient: (any RemoteTransportClient)?
    private var tasks = TaskBag<TaskKey>()
    private var attemptedQUICForCurrentConnect: Bool = false
    private var activeCandidate: SavedMacHost.ProbeCandidate?
    private var activePairingToken: String = ""
    private var pendingUnpersistedHost: SavedMacHost?
    private var pendingDiagnosticsContinuation: CheckedContinuation<String?, Never>?
    private var activeIncomingFile: IncomingFileTransfer?
    /// Per-chunk inactivity timeout for Mac -> iPhone file fetch (reset on every chunk so slow 5G works smoothly).
    public var incomingFileIdleTimeoutSeconds: TimeInterval = 15.0
    private var lockEpoch: Int = 0
    private var lastSentCursorVisible: Bool?
    private var smoothedRttMs: Double?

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

    private var pathMonitor: NWPathMonitor?
    private let pathQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.netpath", qos: .utility)
    private var hasReceivedInitialPath: Bool = false
    private var lastNetworkSatisfied: Bool = true
    private var lastInterfaceTypes: Set<NWInterface.InterfaceType> = []
    private nonisolated(unsafe) var intentObserver: NSObjectProtocol?

    private var sessionNonce: UInt64 = 0
    private var reconnectAttempt: Int = 0
    private var shouldMaintainConnection: Bool = false
    /// True while the user's session is active (including temporary auto-reconnect attempts);
    /// becomes false on explicit disconnect or unrecoverable auth/session teardown.
    public var isMaintainingConnection: Bool { shouldMaintainConnection }
    private var isManualDisconnect: Bool = false
    private var isAppInForeground: Bool = true
    private var hasHandledAutoLaunch: Bool = false
    private var sentWoLForSession: Bool = false

    private var lastBaseFrameId: UInt32 = 0
    private var allowHEVCForSession: Bool = true
    private var hevcFailureCount: Int = 0
    private var lastLocalMoveTimestamp: CFAbsoluteTime = 0
    private var desiredVirtualDisplaySize: (width: Int, height: Int, scale: Int)?
    private var appliedVirtualDisplayOnSession: (width: Int, height: Int, scale: Int)?
    @Published public private(set) var hasCompletedInitialDisplaySync: Bool = false
    private var expectedDisplayAspectRatio: Double?
    private var adaptationStartFrameId: UInt32 = 0
    private var lastSentViewport: ViewportRect = .full

    public init(
        hostStore: HostStore = HostStore(),
        processArguments: [String] = ProcessInfo.processInfo.arguments,
        diagnosticStore: DiagnosticRecordStore? = DiagnosticRecordStore.defaultStore()
    ) {
        self.hostStore = hostStore
        self.diagnosticStore = diagnosticStore

        let pConfig = URLSessionConfiguration.ephemeral
        pConfig.waitsForConnectivity = false
        pConfig.timeoutIntervalForRequest = 4.0
        pConfig.timeoutIntervalForResource = 4.5
        self.probeSession = URLSession(configuration: pConfig)
        HardwareVideoDecoder.warmUpHardwareDecodeCapabilities()

        self.launchAutoConnectURL = Self.parseArgument("-JRAutoConnectURL", from: processArguments)
        if let hoverVal = Self.parseArgument("-JRMockHover", from: processArguments) {
            self.launchMockHover = (hoverVal == "1" || hoverVal.lowercased() == "true")
        } else {
            self.launchMockHover = processArguments.contains("-JRMockHover")
        }

        self.isAudioMuted = hostStore.preferences.audioMuted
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
    }

    deinit {
        if let observer = intentObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        pathMonitor?.cancel()
        activeTransportClient?.cancel()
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
        if !diagnosticLog.isEmpty || hasFinalizedCurrentDiagnosticSession {
            if !hasFinalizedCurrentDiagnosticSession && !diagnosticLog.isEmpty {
                persistCurrentDiagnostics()
            }
            diagnosticSessionID = DiagnosticRecordStore.makeSessionID()
            diagnosticLog.clear()
            lastMacDiagnosticReport = nil
            hasFinalizedCurrentDiagnosticSession = false
        }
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
        armDisplayAdaptation(reason: .initialConnect, expectedAspectRatio: nil)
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
    public func preparePiPAudioSession(forcePlaybackCategory: Bool = false) {
        audioPlayer.activatePiPAudioSession(forcePlaybackCategory: forcePlaybackCategory) { [weak self] in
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

    /// Resumes Mac playback inside the active `.playAndRecord` session after `PhoneMicStreamer` starts,
    /// preserving `.playAndRecord` (`AudioPlayer.shouldPreserveRecordCategory`).
    public func resumeAudioAfterPhoneMicStart() {
        guard connectionState.isConnected, audioEnabled, !isAudioMuted else { return }
        audioPlayer.setMuted(false)
        audioPlayer.start()
    }

    /// Restores `.playback` (`.moviePlayback`) audio session & Mac audio engine cleanly
    /// immediately after `VoiceDictationEngine` or `PhoneMicStreamer` finishes recording.
    public func restoreAudioAfterDictation() {
        guard shouldMaintainConnection else { return }
        preparePiPAudioSession(forcePlaybackCategory: true)
        if connectionState.isConnected && audioEnabled {
            audioPlayer.setMuted(isAudioMuted)
            audioPlayer.start()
        }
    }

    public nonisolated func logDiagnostic(_ category: String, _ message: String) {
        let cleanCategory = DiagnosticLog.sanitize(category, maxLength: 24)
        let cleanMessage = DiagnosticLog.sanitize(message, maxLength: 180)
        guard !cleanCategory.isEmpty, !cleanMessage.isEmpty else { return }
        diagnosticLog.record(cleanCategory, cleanMessage)
    }

    public func disconnect() {
        diagnosticLog.recordMilestone("session", "disconnect userRequested")
        persistCurrentDiagnostics()
        hasFinalizedCurrentDiagnosticSession = true
        isManualDisconnect = true
        shouldMaintainConnection = false
        reconnectAttempt = 0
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
                    // then check whether the existing socket is still receiving data.
                    videoDecoder.reset(clearParameterSets: false)
                    onRequiresDisplayLayerFlush?()
                    sendAction(.requestKeyframe)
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
            if !diagnosticLog.isEmpty && (connectionState.isActiveOrConnecting || shouldMaintainConnection) {
                persistCurrentDiagnostics()
            }
            // Keep AVAudioSession + audioPlayer alive while connected so iOS automatic PiP
            // starts smoothly when switching to WeChat / Home Screen and streams live in background.
            if !isPiPActive {
                tasks.cancel(.livenessWatchdog)
            }
            if !connectionState.isConnected {
                audioPlayer.stop(deactivateSession: true)
            }
        }
    }

    /// RTT-adaptive cooldown for recovery keyframe requests so high-latency DERP links don't stack
    /// duplicate IDR requests before the first keyframe can finish flying back.
    public nonisolated static func recoveryKeyframeCooldownSeconds(rttMs: Int?) -> TimeInterval {
        let rttSec = Double(max(0, rttMs ?? 0)) / 1000.0
        return min(2.5, max(0.35, rttSec * 1.5))
    }

    // A renderer reset and the deltas already in flight can signal the same missing keyframe.
    private nonisolated func shouldRequestRecoveryKeyframe(nonce: UInt64) -> Bool {
        hotPathLock.withLockUnchecked { state in
            let now = CFAbsoluteTimeGetCurrent()
            let cooldown = Self.recoveryKeyframeCooldownSeconds(rttMs: state.latestRTTMs)
            guard state.sessionNonce == nonce, now - state.lastKeyframeRequestTime >= cooldown else { return false }
            state.lastKeyframeRequestTime = now
            return true
        }
    }

    /// Keep the last crisp tile during recovery. A hardware HEVC failure triggers H.264 fallback.
    public func reportVideoRendererFailure(encoding: BinaryFrameEncoding? = nil) {
        diagnosticLog.recordMilestone("video", "rendererFailure enc=\(encoding?.rawValue ?? 0)")
        hasConfirmedVideoFrame = false

        if encoding == .hevcAnnexB && allowHEVCForSession {
            hevcFailureCount += 1
            if hevcFailureCount >= 1 {
                negotiateH264Fallback()
                return
            }
        }

        videoDecoder.reset(clearParameterSets: false)
        onRequiresDisplayLayerFlush?()

        guard connectionState.isConnected, shouldRequestRecoveryKeyframe(nonce: sessionNonce) else { return }
        sendAction(.requestKeyframe)
    }

    /// Called by `RemoteCanvasContainer` strictly AFTER `AVSampleBufferVideoRenderer.enqueue` succeeds
    /// with healthy renderer status — ensures `crispTileLayer` is never hidden over a black/failed video layer.
    public func confirmVideoFrameDisplayed(frameId: UInt32) {
        hasConfirmedVideoFrame = true
        hevcFailureCount = 0
        if let tile = latestCrispTile, frameId > tile.frameId {
            latestCrispTile = nil
            hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = false }
            videoDecoder.invalidateCrispBacking(upToFrameId: frameId)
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
            expectedAspectRatio: expectedAspectRatio
        )
    }

    private var latestVideoFrameId: UInt32 {
        let hotId = hotPathLock.withLockUnchecked { $0.lastVideoFrameId }
        return max(lastBaseFrameId, hotId)
    }

    public nonisolated static func shouldAcceptCrispTile(
        tileFrameId: UInt32,
        isForced: Bool,
        lastBaseFrameId: UInt32,
        lastVideoFrameId: UInt32,
        hasActiveCrispTile: Bool = false,
        rttMs: Int? = nil
    ) -> Bool {
        if isForced { return true }
        let latest = max(lastBaseFrameId, lastVideoFrameId)
        if !hasActiveCrispTile {
            // While showing a lossy video frame (no crisp overlay yet), tolerate up to 1 RTT of
            // 60fps video frames (clamped 1...4) emitted concurrently while the crisp tile encodes/transits.
            let maxLag = UInt32(min(4, max(1, Int(ceil(Double(max(0, rttMs ?? 30)) / 16.7)))))
            return latest <= tileFrameId || (latest - tileFrameId) <= maxLag
        }
        return tileFrameId >= latest
    }

    public nonisolated static func displayAdaptationTimeoutSeconds(rttMs: Int?) -> Double {
        let rttSec = Double(max(0, rttMs ?? 30)) / 1_000.0
        return min(5.0, max(2.0, rttSec * 4.0 + 1.5))
    }

    private func armDisplayAdaptation(
        reason: DisplayAdaptationReason,
        expectedAspectRatio: Double?,
        timeoutSeconds: Double? = nil
    ) {
        let resolvedTimeout = timeoutSeconds ?? Self.displayAdaptationTimeoutSeconds(rttMs: rttMs)
        tasks.cancel(.displayAdaptationSettle)
        adaptingDisplayReason = reason
        isAdaptingDisplay = true
        hotPathLock.withLockUnchecked { $0.isAdaptingDisplay = true }
        if let expectedAspectRatio, expectedAspectRatio > 0 {
            expectedDisplayAspectRatio = expectedAspectRatio
        }
        adaptationStartFrameId = latestVideoFrameId

        let armedNonce = sessionNonce
        tasks.replace(.displayAdaptationTimeout) { [weak self] in
            try? await Task.sleep(for: .seconds(resolvedTimeout))
            guard !Task.isCancelled, let self, self.sessionNonce == armedNonce else { return }
            self.finishDisplayAdaptationImmediately()
        }
    }

    var videoMatchesExpectedAspect: Bool {
        guard let expected = expectedDisplayAspectRatio, videoDimensions.height > 0 else { return false }
        let actual = videoDimensions.width / videoDimensions.height
        return abs(actual - expected) <= expected * 0.08
    }

    private func checkDisplayAdaptationComplete(frameId: UInt32) {
        guard isAdaptingDisplay, connectionState.isConnected else { return }
        guard videoDimensions.width > 0, videoDimensions.height > 0 else { return }

        // Ignore frames that were already in flight before the adaptation request was sent.
        if frameId <= adaptationStartFrameId && adaptationStartFrameId > 0 {
            return
        }

        if activeTarget?.type != .window, expectedDisplayAspectRatio != nil {
            guard videoMatchesExpectedAspect else { return }
        }

        // Start the 60ms CoreAnimation commit lift timer ONCE on the very first aspect-matched frame;
        // never cancel/reset it on subsequent 60fps video frames!
        guard !tasks.contains(.displayAdaptationSettle) else { return }
        let armedNonce = sessionNonce
        tasks.replace(.displayAdaptationSettle) { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self, self.sessionNonce == armedNonce else { return }
            self.finishDisplayAdaptationImmediately()
        }
    }

    private func finishDisplayAdaptationImmediately() {
        tasks.cancel(.displayAdaptationTimeout)
        tasks.cancel(.displayAdaptationSettle)
        isAdaptingDisplay = false
        hotPathLock.withLockUnchecked { $0.isAdaptingDisplay = false }
        hasCompletedInitialDisplaySync = true
        expectedDisplayAspectRatio = nil
    }

    private func makeClientHelloMessage(
        hevc: Bool,
        hevc444: Bool = false,
        hevc42210: Bool = false
    ) -> ClientMessageEncoder.ClientHelloMessage {
        ClientMessageEncoder.ClientHelloMessage(
            capabilities: ClientHelloCapabilitiesPayload(
                webcodecs: true,
                hevc: hevc,
                hevc444: hevc444,
                hevc42210: hevc42210,
                crispQoiLzfse: true,
                h264Profiles: ["avc1.640032", "avc1.640028"],
                decoupledCursor: true,
                dirtyRects: true
            )
        )
    }

    private func negotiateH264Fallback() {
        allowHEVCForSession = false
        hasConfirmedVideoFrame = false
        videoDecoder.reset(clearParameterSets: true)
        onRequiresDisplayLayerFlush?()
        guard connectionState.isConnected else { return }
        hotPathLock.withLockUnchecked { $0.lastKeyframeRequestTime = CFAbsoluteTimeGetCurrent() }
        sendControl(makeClientHelloMessage(hevc: false))
        sendAction(.requestKeyframe)
    }

    /// Clamps requested logical dimensions into `[380, 1920]` while preserving aspect ratio and even 2-pixel alignment.
    public nonisolated static func clampVirtualDisplayLogicalSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let minDim = 380.0
        let maxDim = 1920.0
        var w = Double(max(1, width))
        var h = Double(max(1, height))
        let maxSide = max(w, h)
        if maxSide > maxDim {
            let down = maxDim / maxSide
            w *= down
            h *= down
        }
        let minSide = min(w, h)
        if minSide < minDim {
            let up = minDim / minSide
            w *= up
            h *= up
            let newMax = max(w, h)
            if newMax > maxDim {
                let down = maxDim / newMax
                w *= down
                h *= down
            }
        }
        let evenW = max(Int(minDim), min(Int(maxDim), Int(w.rounded()) & ~1))
        let evenH = max(Int(minDim), min(Int(maxDim), Int(h.rounded()) & ~1))
        return (evenW, evenH)
    }

    /// Requests macOS to enable/resize or disable an adaptive Retina HiDPI virtual display matching
    /// iPhone Duo's live viewport aspect ratio (zero black bars, zero stretching).
    /// Automatically remembered and re-applied on reconnect.
    public func setVirtualDisplay(enabled: Bool, width: Int, height: Int, scale: Double = 2.0) {
        let clamped = Self.clampVirtualDisplayLogicalSize(width: width, height: height)
        let clampedW = clamped.width
        let clampedH = clamped.height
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
                    expectedAspectRatio: targetAspect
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

    /// Toggles Mac virtual microphone input forwarding (`setMic`).
    /// Returns `true` when accepted, or `false` if blocked (observe-only / disconnected / driver not installed).
    @discardableResult
    public func setPhoneMicEnabled(_ enabled: Bool, switchDefault: Bool = true) -> Bool {
        if enabled {
            guard connectionState.isConnected, !isObserveOnly else { return false }
            guard isMicDriverInstalled else {
                showToast(
                    .info,
                    L10n.tr(
                        "请先在 Mac 菜单栏轻远控中点击“安装虚拟麦克风”",
                        "Install Virtual Microphone from JustRemote in your Mac menu bar first."
                    )
                )
                return false
            }
            isPhoneMicEnabled = true
            sendAction(.setMic, params: [
                "enabled": "true",
                "switchDefault": switchDefault ? "true" : "false"
            ])
            return true
        } else {
            let wasEnabled = isPhoneMicEnabled
            isPhoneMicEnabled = false
            if connectionState.isConnected && wasEnabled {
                sendAction(.setMic, params: [
                    "enabled": "false",
                    "switchDefault": switchDefault ? "true" : "false"
                ])
            }
            return true
        }
    }

    /// Sends a 20 ms `BinaryFrameType.micAudio` packet to Mac over the active encrypted transport
    /// (QUIC stream `0x04` or WebSocket E2EE binary, both backed by bounded 12-packet `AudioFrameSendQueue`).
    public nonisolated func sendMicAudioFrame(_ payload: Data) {
        hotPathLock.withLockUnchecked { $0.transport }?.sendAudioBinary(payload)
    }

    /// Toggles whether Mac automatically locks its screen after this controller disconnects.
    public func setAutoLockOnDisconnect(_ enabled: Bool) {
        guard !isObserveOnly else { return }
        autoLockOnDisconnect = enabled
        sendAction(.setAutoLockOnDisconnect, params: [
            "enabled": enabled ? "true" : "false"
        ])
    }

    /// Dynamically shows or hides Mac's captured system cursor (`SCStreamConfiguration.showsCursor`).
    public func setCursorVisible(_ visible: Bool) {
        guard connectionState.isConnected,
              hello?.capabilities?.features.contains("cursorVisibility") == true else {
            return
        }
        guard lastSentCursorVisible != visible else { return }
        lastSentCursorVisible = visible
        sendAction(.setCursorVisible, params: [
            "visible": visible ? "true" : "false"
        ])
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
    }

    // MARK: - Protocol Control Actions

    public var viewDisplayMode: ViewDisplayMode {
        activeTarget?.type == .window ? .windowFocus : .fullDesktop
    }

    private func resetVideoPipelineForTargetSwitch() {
        cancelAllTouchInput()
        hasConfirmedVideoFrame = false
        latestCrispTile = nil
        hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = false }
        videoDecoder.invalidateCrispBacking()
        videoDecoder.reset(clearParameterSets: false)
        onRequiresDisplayLayerFlush?()
    }

    /// Peer View Mode toggle (`完整桌面` ↔ `单窗专注`): switches cleanly on hosts supporting `"windowFocusMode"`,
    /// falling back gracefully to `focusWindow` / `selectTarget` on older hosts.
    public func setViewDisplayMode(_ mode: ViewDisplayMode, width: Int, height: Int) {
        guard connectionState.isConnected, !isObserveOnly else { return }
        diagnosticLog.recordMilestone("view", "mode=\(mode.rawValue) target=\(width)x\(height)")
        let features = hello?.capabilities?.features ?? []
        if features.contains("windowFocusMode") {
            resetVideoPipelineForTargetSwitch()
            sendAction(.setWindowFocusMode, params: [
                "enabled": (mode == .windowFocus) ? "true" : "false",
                "width": "\(width)",
                "height": "\(height)"
            ])
            return
        }
        switch mode {
        case .windowFocus:
            if let firstWindow = windows.first {
                focusWindow(id: firstWindow.id, width: width, height: height)
            }
        case .fullDesktop:
            exitWindowFocus()
        }
    }

    public func selectTarget(_ target: ActiveTarget) {
        activeTarget = target
        resetVideoPipelineForTargetSwitch()
        sendControl(ClientMessageEncoder.SelectTargetMessage(target: target))
    }

    /// Enters Single-Window Focus Mode: resizes & captures the chosen Mac window to fit the phone viewport
    /// (falling back cleanly to plain `selectTarget(.window)` on older hosts without `"windowFocus"`).
    public func focusWindow(id: UInt32, width: Int, height: Int) {
        guard connectionState.isConnected, !isObserveOnly else { return }
        if hello?.capabilities?.features.contains("windowFocus") != true {
            selectTarget(ActiveTarget(type: .window, id: id))
            return
        }
        resetVideoPipelineForTargetSwitch()
        sendAction(.focusWindow, params: [
            "id": "\(id)",
            "width": "\(width)",
            "height": "\(height)"
        ])
    }

    /// Exits Single-Window Focus Mode, restoring the Mac window's original frame and returning to full display capture.
    public func exitWindowFocus() {
        guard connectionState.isConnected, !isObserveOnly else { return }
        if hello?.capabilities?.features.contains("windowFocus") != true {
            if let fallback = displays.first(where: \.isMain) ?? displays.first {
                selectTarget(ActiveTarget(type: .display, id: fallback.id))
            }
            return
        }
        resetVideoPipelineForTargetSwitch()
        sendAction(.exitFocusWindow)
    }

    public func sendViewport(_ rect: ViewportRect) {
        let clamped = rect.clamped()
        lastSentViewport = clamped
        sendControl(ClientMessageEncoder.ViewportMessage(rect: clamped))
    }

    /// Computes how long after local pointer activity stale Mac-echoed cursor `(x, y)` updates are suppressed
    /// while still allowing live `shape` / `visible` updates. Anchors to measured RTT so high-latency DERP
    /// links never snap the cursor backward to half-second-old server echoes.
    public nonisolated static func cursorEchoSuppressionWindow(rttMs: Int?) -> TimeInterval {
        let rttSec = Double(max(0, rttMs ?? 40)) / 1000.0
        return min(1.8, max(0.16, rttSec * 1.5 + 0.10))
    }

    private func sendPointerEvent<T: Encodable>(
        nx: Double,
        ny: Double,
        updateLocalCursor: Bool = false,
        allowInObserveOnly: Bool = false,
        build: (Double, Double) -> T
    ) {
        guard allowInObserveOnly || !isObserveOnly else { return }
        let cx = JustRemoteProtocol.clamp01(nx)
        let cy = JustRemoteProtocol.clamp01(ny)
        lastLocalMoveTimestamp = CFAbsoluteTimeGetCurrent()
        if updateLocalCursor {
            cursorState.x = cx
            cursorState.y = cy
            cursorState.isLocalOverride = true
            onCursorUpdate?(cursorState)
        }
        sendControl(build(cx, cy))
    }

    private func sendKeyEvent(_ type: String, key: String, code: String, modifiers: [String], allowInObserveOnly: Bool = false) {
        guard allowInObserveOnly || !isObserveOnly else { return }
        sendControl(ClientMessageEncoder.KeyMessage(type: type, key: key, code: code, modifiers: modifiers))
    }

    public func sendMouseMove(nx: Double, ny: Double) {
        sendPointerEvent(nx: nx, ny: ny, updateLocalCursor: true) { x, y in
            ClientMessageEncoder.MouseMoveMessage(x: x, y: y)
        }
    }

    public func sendMouseDown(nx: Double, ny: Double, button: RemoteMouseButton = .left) {
        sendPointerEvent(nx: nx, ny: ny) { x, y in
            ClientMessageEncoder.MouseButtonMessage(type: "mouseDown", x: x, y: y, button: button)
        }
    }

    public func sendMouseUp(nx: Double, ny: Double, button: RemoteMouseButton = .left) {
        sendPointerEvent(nx: nx, ny: ny, allowInObserveOnly: true) { x, y in
            ClientMessageEncoder.MouseButtonMessage(type: "mouseUp", x: x, y: y, button: button)
        }
    }

    public func sendClick(nx: Double, ny: Double, button: RemoteMouseButton = .left, clickCount: Int = 1) {
        sendPointerEvent(nx: nx, ny: ny) { x, y in
            ClientMessageEncoder.ClickMessage(x: x, y: y, button: button, clickCount: clickCount)
        }
    }

    public func sendRightClick(nx: Double, ny: Double) {
        sendPointerEvent(nx: nx, ny: ny) { x, y in
            ClientMessageEncoder.RightClickMessage(x: x, y: y)
        }
    }

    public func sendScroll(
        nx: Double,
        ny: Double,
        dx: Double,
        dy: Double,
        phase: RemoteScrollPhase = .none,
        momentumPhase: RemoteMomentumScrollPhase = .none
    ) {
        sendPointerEvent(nx: nx, ny: ny) { x, y in
            ClientMessageEncoder.ScrollMessage(
                x: x, y: y, dx: dx, dy: dy, phase: phase, momentumPhase: momentumPhase
            )
        }
    }

    public func sendKeyDown(key: String, code: String, modifiers: [String] = []) {
        sendKeyEvent("keyDown", key: key, code: code, modifiers: modifiers)
    }

    public func sendKeyUp(key: String, code: String, modifiers: [String] = []) {
        // Always allow releasing keys (even if observe-only just engaged) so Mac never gets stuck modifiers.
        sendKeyEvent("keyUp", key: key, code: code, modifiers: modifiers, allowInObserveOnly: true)
    }

    public func sendKeyCombo(key: String, code: String, modifiers: [String] = []) {
        sendKeyEvent("keyCombo", key: key, code: code, modifiers: modifiers)
    }

    /// Injects committed UTF-8 text from the native iOS keyboard, third-party IME, or voice dictation
    /// directly onto Mac via atomic clipboard paste (optionally pressing Return when `submit == true`).
    public func sendText(_ text: String, submit: Bool = false) {
        guard !isObserveOnly, !text.isEmpty else { return }
        sendControl(ClientMessageEncoder.PromptInjectMessage(text: text, submit: submit))
    }

    public func requestCrisp(viewport: ViewportRect? = nil) {
        sendControl(ClientMessageEncoder.RequestCrispMessage(viewport: viewport?.clamped()))
    }

    /// Writes `text` to the Mac clipboard and pastes (`⌘V`) at the focused Mac cursor in one step.
    public func pasteClipboardToMac(_ text: String) {
        guard !isObserveOnly, !text.isEmpty else { return }
        sendControl(ClientMessageEncoder.ClipboardSetMessage(text: text, paste: true))
        HapticFeedback.light()
    }

    /// Writes an image from the iPhone clipboard to the Mac clipboard as PNG (`<= 6 MB`) and pastes (`⌘V`).
    public func pasteImageToMac(_ rawData: Data) {
        guard !isObserveOnly, connectionState.isConnected, !rawData.isEmpty else { return }
        let maxBytes = JustRemoteProtocol.maxClipboardImageBytes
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

        let maxBytes = JustRemoteProtocol.maxFileTransferBytes
        let chunkBytes = JustRemoteProtocol.fileTransferChunkBytes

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
        await sendControlAwaitingProcessed(
            ClientMessageEncoder.FileDropStartMessage(
                id: transferID,
                fileName: fileName,
                totalBytes: fileSize
            ),
            nonce: activeNonce
        )

        var chunkIndex = 0
        var bytesSent = 0
        var hasher = SHA256()
        while bytesSent < fileSize {
            guard sessionNonce == activeNonce, connectionState.isConnected else { return }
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
            await sendControlAwaitingProcessed(
                ClientMessageEncoder.FileDropChunkMessage(
                    id: transferID,
                    index: chunkIndex,
                    dataBase64: encoded
                ),
                nonce: activeNonce
            )
            chunkIndex += 1
            bytesSent += chunk.count
            fileTransferProgress = min(0.95, Double(bytesSent) / Double(max(fileSize, 1)))
            if bytesSent < fileSize {
                try? await Task.sleep(nanoseconds: Self.fileChunkPacingNanoseconds(rttMs: rttMs))
            }
        }

        guard sessionNonce == activeNonce, connectionState.isConnected else { return }
        guard bytesSent == fileSize else {
            fileTransferProgress = nil
            showToast(.warning, L10n.tr("文件读取不完整，请重试", "File changed during read, please retry"))
            return
        }
        let digestHex = QUICWire.hexEncode(hasher.finalize())
        await sendControlAwaitingProcessed(
            ClientMessageEncoder.FileDropFinishMessage(
                id: transferID,
                revealInFinder: revealInFinder,
                sha256: digestHex
            ),
            nonce: activeNonce
        )
        guard sessionNonce == activeNonce, connectionState.isConnected else { return }
        tasks.replace(.outgoingFileResultTimeout) { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, self.sessionNonce == activeNonce else { return }
            if self.fileTransferProgress != nil {
                self.fileTransferProgress = nil
                self.showToast(.warning, L10n.tr("文件保存确认超时，请检查 Mac 下载目录", "File transfer confirmation timed out"))
            }
        }
    }

    public nonisolated static func isActionAllowedInObserveOnly(
        _ action: HostAction,
        params: [String: String] = [:]
    ) -> Bool {
        switch action {
        case .requestKeyframe, .setPiPMode, .setVirtualDisplay, .setAudio,
             .setPrivacyMode, .setKeepAwake, .refreshTargets, .wakeDisplay,
             .getDiagnostics, .setCursorVisible:
            return true
        case .setMic:
            return params["enabled"] == "false"
        case .missionControl, .appExpose, .spaceLeft, .spaceRight,
             .showDesktop, .launchpad, .zoomIn, .zoomOut, .lockScreen, .activateApp,
             .focusWindow, .exitFocusWindow, .setWindowFocusMode,
             .setAutoLockOnDisconnect:
            return false
        }
    }

    public func sendAction(_ action: HostAction, params: [String: String] = [:]) {
        if isObserveOnly && !Self.isActionAllowedInObserveOnly(action, params: params) {
            return
        }
        sendControl(ClientMessageEncoder.ActionMessage(name: action.rawValue, params: params))
    }

    var canSwitchApps: Bool {
        let features = hello?.capabilities?.features ?? []
        let targetSupportsSwitcher = (activeTarget?.type == .display)
            || (activeTarget?.type == .window && features.contains("windowFocusMode"))
        return connectionState.isConnected && !isObserveOnly && !isMacScreenLocked &&
            targetSupportsSwitcher && features.contains("appSwitcher")
    }

    /// Convenience bridge: dispatches any `GestureAction` emitted by `MacGestureEngine`.
    public func dispatchGestureAction(_ action: GestureAction) {
        switch action {
        case .canvasPinch(let scaleDelta, let center):
            onCanvasPinch?(scaleDelta, center)
        case .canvasPinchEnded:
            onCanvasPinchEnded?()
        case .canvasPan(let dx, let dy):
            onCanvasPan?(dx, dy)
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
            break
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
        attemptedQUICForCurrentConnect = false
        activeCandidate = nil
        let nonce = sessionNonce

        if !isReconnect {
            connectionState = .connecting(stage: L10n.tr("正在连接…", "Connecting…"))
        }

        let isPureCellular = hasReceivedInitialPath
            && lastInterfaceTypes.contains(.cellular)
            && !lastInterfaceTypes.contains(.wifi)
            && !lastInterfaceTypes.contains(.wiredEthernet)
        let rawCandidates = host.probeCandidates
        let candidates = Self.filteredProbeCandidates(rawCandidates, isPureCellular: isPureCellular)
        guard !candidates.isEmpty else {
            connectionState = .failed(L10n.tr("未配置可用的 Mac 地址", "No reachable Mac address configured"))
            return
        }

        let session = probeSession
        let attemptIndex = reconnectAttempt
        let pingCache = OSAllocatedUnfairLock<[String: PingAPIResponse]>(initialState: [:])
        tasks.replace(.connect) { [weak self] in
            guard let self else { return }
            let probeStart = CFAbsoluteTimeGetCurrent()
            var selected = await Self.selectBestCandidate(
                candidates: candidates,
                preferLocal: !isPureCellular,
                isPureCellular: isPureCellular,
                session: session,
                pingCache: pingCache
            )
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
                selected = await Self.selectBestCandidate(
                    candidates: candidates,
                    preferLocal: !isPureCellular,
                    isPureCellular: isPureCellular,
                    session: session,
                    pingCache: pingCache
                )
                guard !Task.isCancelled, self.sessionNonce == nonce else { return }
            }

            let fallbackCandidate = candidates[attemptIndex % candidates.count]
            let chosen = selected ?? fallbackCandidate

            let probeMs = Int(((CFAbsoluteTimeGetCurrent() - probeStart) * 1000).rounded())
            let chosenPing = pingCache.withLock { $0[chosen.baseURL] }
            let hasQUIC = (chosenPing?.quicPort ?? 0) > 0
                && (chosenPing?.quicCertSHA256.map { QUICWire.isValidCertSHA256Hex($0) } ?? false)
            self.diagnosticLog.recordMilestone(
                "probe",
                "winner=\(chosen.transport.rawValue) probed=\(selected != nil) candidates=\(candidates.count) elapsedMs=\(probeMs) cellular=\(isPureCellular) quicAdvertised=\(hasQUIC)"
            )

            if !isReconnect {
                self.connectionState = .connecting(stage: L10n.tr("正在连接…", "Connecting…"))
            }
            self.activeTransport = chosen.transport

            if let quicPort = chosenPing?.quicPort, quicPort > 0,
               let quicCert = chosenPing?.quicCertSHA256, QUICWire.isValidCertSHA256Hex(quicCert),
               let hostAddress = URL(string: chosen.baseURL)?.host, !hostAddress.isEmpty {
                self.openQUICWithWebSocketFallback(
                    candidate: chosen,
                    hostAddress: hostAddress,
                    quicPort: quicPort,
                    certSHA256: quicCert,
                    token: host.token,
                    nonce: nonce
                )
            } else {
                self.openWebSocket(candidate: chosen, token: host.token, nonce: nonce)
            }
        }
    }

    /// Transport-agnostic RTT-driven chunk pacing (`2...12 ms`) for iOS -> Mac file transfers.
    nonisolated static func fileChunkPacingNanoseconds(rttMs: Int?) -> UInt64 {
        let rtt = Double(rttMs ?? 15)
        let pacingMs = min(12.0, max(2.0, rtt * 0.12))
        return UInt64((pacingMs * 1_000_000.0).rounded())
    }

    private nonisolated static func selectBestCandidate(
        candidates: [SavedMacHost.ProbeCandidate],
        preferLocal: Bool,
        isPureCellular: Bool,
        session: URLSession,
        pingCache: OSAllocatedUnfairLock<[String: PingAPIResponse]>? = nil
    ) async -> SavedMacHost.ProbeCandidate? {
        await selectBestCandidate(candidates: candidates, preferLocal: preferLocal, isPureCellular: isPureCellular) { candidate, timeout in
            guard let ping = await probeCandidate(baseURL: candidate.baseURL, timeout: timeout, session: session) else {
                return false
            }
            pingCache?.withLock { $0[candidate.baseURL] = ping }
            return true
        }
    }

    public nonisolated static func isLocal(_ candidate: SavedMacHost.ProbeCandidate) -> Bool {
        candidate.transport == .lan || candidate.transport == .bonjour
    }

    /// Gives LAN/Bonjour 1.4s, hybrid Tailscale 3.0s, and pure-cellular cold-start Tailscale 3.5s
    /// so waking a cellular Tailscale tunnel doesn't falsely miss QUIC metadata and lock onto WebSocket.
    public nonisolated static func probeTimeoutSeconds(isLocal: Bool, isPureCellular: Bool) -> TimeInterval {
        if isLocal { return 1.4 }
        return isPureCellular ? 3.5 : 3.0
    }

    /// On pure cellular (no Wi-Fi/Ethernet), drops unreachable LAN/Bonjour candidates whenever a remote
    /// candidate (e.g. Tailscale) exists so probes don't waste slots on guaranteed-unreachable local IPs.
    public nonisolated static func filteredProbeCandidates(
        _ rawCandidates: [SavedMacHost.ProbeCandidate],
        isPureCellular: Bool
    ) -> [SavedMacHost.ProbeCandidate] {
        guard isPureCellular else { return rawCandidates }
        let remoteOnly = rawCandidates.filter { !isLocal($0) }
        if !remoteOnly.isEmpty {
            return remoteOnly.sorted { ($0.transport == .tailscale ? 0 : 1) < ($1.transport == .tailscale ? 0 : 1) }
        }
        return rawCandidates
    }

    /// Gives WAN / Tailscale DERP links 3.0s for QUIC handshake before falling back to WebSocket,
    /// while keeping fast 1.5s fallback on local LAN / Bonjour paths.
    public nonisolated static func quicConnectTimeoutMilliseconds(isLocal: Bool) -> Int {
        isLocal ? 1500 : 3000
    }

    /// Probes all endpoint candidates concurrently (`1.4s` LAN/Bonjour, `3.0s` hybrid Tailscale, `3.5s` pure cellular).
    /// When `preferLocal == true` and Tailscale replies first while LAN/Bonjour probes are still in flight,
    /// waits a brief grace window (`350ms` or until all local probes settle) so waking Wi-Fi still wins LAN.
    nonisolated static func selectBestCandidate(
        candidates: [SavedMacHost.ProbeCandidate],
        preferLocal: Bool = true,
        isPureCellular: Bool = false,
        lanGraceNanoseconds: UInt64 = 350_000_000,
        probe: @escaping @Sendable (SavedMacHost.ProbeCandidate, TimeInterval) async -> Bool
    ) async -> SavedMacHost.ProbeCandidate? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1, let only = candidates.first {
            let timeout = Self.probeTimeoutSeconds(isLocal: Self.isLocal(only), isPureCellular: isPureCellular)
            return await probe(only, timeout) ? only : nil
        }

        enum ProbeEvent: Sendable {
            case finished(candidate: SavedMacHost.ProbeCandidate, ok: Bool)
            case graceExpired
        }

        let localTotal = preferLocal ? candidates.filter(Self.isLocal).count : 0

        return await withTaskGroup(of: ProbeEvent.self) { group in
            for candidate in candidates {
                let timeout = Self.probeTimeoutSeconds(isLocal: Self.isLocal(candidate), isPureCellular: isPureCellular)
                group.addTask {
                    let ok = await probe(candidate, timeout)
                    return .finished(candidate: candidate, ok: ok)
                }
            }

            var remainingLocal = localTotal
            var bestRemoteFallback: SavedMacHost.ProbeCandidate?
            var graceArmed = false

            while let event = await group.next() {
                switch event {
                case .graceExpired:
                    if let fallback = bestRemoteFallback {
                        group.cancelAll()
                        return fallback
                    }
                case .finished(let candidate, let ok):
                    let local = isLocal(candidate)
                    if local && remainingLocal > 0 {
                        remainingLocal -= 1
                    }
                    if ok {
                        if !preferLocal || local || remainingLocal == 0 {
                            group.cancelAll()
                            return candidate
                        }
                        if bestRemoteFallback == nil {
                            bestRemoteFallback = candidate
                        }
                        if !graceArmed {
                            graceArmed = true
                            let graceNs = lanGraceNanoseconds
                            group.addTask {
                                try? await Task.sleep(nanoseconds: graceNs)
                                return .graceExpired
                            }
                        }
                    } else if remainingLocal == 0, let fallback = bestRemoteFallback {
                        group.cancelAll()
                        return fallback
                    }
                }
            }

            return bestRemoteFallback
        }
    }

    private nonisolated static func probeCandidate(
        baseURL: String,
        timeout: TimeInterval,
        session: URLSession
    ) async -> PingAPIResponse? {
        guard let url = URL(string: "\(baseURL)/api/ping") else { return nil }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = timeout

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            let decoded = try JSONDecoder().decode(PingAPIResponse.self, from: data)
            return decoded.ok ? decoded : nil
        } catch {
            return nil
        }
    }

    private func prepareTransportSessionState(token: String) {
        videoDecoder.reset(clearParameterSets: true)
        onRequiresDisplayLayerFlush?()
        lastBaseFrameId = 0
        if let tile = latestCrispTile {
            latestCrispTile = tile.reconnectPlaceholder
        }
        isUsingH264Stream = false
        isEncrypted = false
        activeWireProtocol = nil
        hasConfirmedVideoFrame = false
        allowHEVCForSession = true
        hevcFailureCount = 0
        activePairingToken = token
    }

    private func armConnectHelloTimeout(nonce: UInt64) {
        tasks.replace(.wsConnectTimeout) { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.sessionNonce == nonce else { return }
            self.handleConnectionFailure(reason: L10n.tr("连接超时", "Connection timed out"), nonce: nonce)
        }
    }

    private nonisolated func recordNetworkActivity(nonce: UInt64) {
        hotPathLock.withLockUnchecked { state in
            if state.sessionNonce == nonce {
                state.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent()
            }
        }
    }

    private nonisolated func dispatchTransportText(_ text: String, nonce: UInt64) {
        recordNetworkActivity(nonce: nonce)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sessionNonce == nonce else { return }
            self.handleTextMessage(text, nonce: nonce)
        }
    }

    private nonisolated func dispatchTransportBinary(
        _ payload: Data,
        role: QUICStreamRole,
        recvTimeUs: UInt64,
        nonce: UInt64
    ) {
        recordNetworkActivity(nonce: nonce)
        if role == .audio,
           let parsed = BinaryFrameParser.parse(payload),
           parsed.header.frameType == .audioFrame {
            if parsed.header.encoding == .aacADTS {
                audioPlayer.enqueueADTS(parsed.payload)
            }
            return
        }
        handleBinaryFrameOffMain(payload, nonce: nonce, recvTimeUs: recvTimeUs)
    }

    private func handleTransportAuthenticated(_ active: any RemoteTransportClient, nonce: UInt64) {
        guard sessionNonce == nonce, activeTransportClient === active else { return }
        tasks.cancel(.quicConnectTimeout)
        isEncrypted = true
        activeWireProtocol = active.wireProtocol
        hotPathLock.withLockUnchecked { state in
            if state.sessionNonce == nonce {
                state.transport = active
                state.lastNetworkActivityTime = CFAbsoluteTimeGetCurrent()
            }
        }
        if active.wireProtocol == "quic" {
            diagnosticLog.recordMilestone("quic", "connected")
            armConnectHelloTimeout(nonce: nonce)
        }
        sendClientHelloAndViewport()
        startPingLoop(nonce: nonce)
    }

    private func handleTransportDisconnected(
        _ active: any RemoteTransportClient,
        cause: TransportDisconnectCause,
        fallbackToWS: (candidate: SavedMacHost.ProbeCandidate, token: String)?,
        nonce: UInt64
    ) {
        guard sessionNonce == nonce, activeTransportClient === active else { return }
        tasks.cancel(.quicConnectTimeout)
        activeTransportClient = nil
        hotPathLock.withLockUnchecked { state in
            if state.sessionNonce == nonce {
                state.transport = nil
            }
        }

        let category = active.wireProtocol == "quic" ? "quic" : "session"
        switch cause {
        case .serverClosed(let code, let reason):
            let failure = Self.quicCloseFailure(code: code, reason: reason)
            diagnosticLog.recordMilestone(category, "serverClosed code=\(code) retry=\(failure.retry)")
            if !failure.retry {
                shouldMaintainConnection = false
                if active.wireProtocol == "quic" {
                    showToast(.warning, failure.message)
                }
            }
            handleConnectionFailure(reason: failure.message, nonce: nonce)

        case .authRejected(let code, let rawMsg) where code == "unauthorized" || code == "rate_limited":
            let errMsg = L10n.serverError(ServerErrorMessage(type: "error", code: code, message: rawMsg))
            diagnosticLog.recordMilestone(category, "authRejected code=\(code)")
            shouldMaintainConnection = false
            showToast(.error, errMsg)
            connectionState = .failed(errMsg)
            persistCurrentDiagnostics()
            hasFinalizedCurrentDiagnosticSession = true
            tearDownSocket(clearState: false)

        case .fatalHandshake(let message):
            shouldMaintainConnection = false
            handleConnectionFailure(reason: message, nonce: nonce)

        case .networkError(let message):
            handleConnectionFailure(reason: message, nonce: nonce)

        case .transport, .authRejected:
            if !isEncrypted, let fallback = fallbackToWS {
                diagnosticLog.recordMilestone("quic", "fallback-ws reason=\(cause.logReason)")
                openWebSocket(candidate: fallback.candidate, token: fallback.token, nonce: nonce)
            } else {
                diagnosticLog.recordMilestone(category, "closed reason=\(cause.logReason)")
                handleConnectionFailure(reason: L10n.tr("连接已中断", "Connection interrupted"), nonce: nonce)
            }
        }
    }

    private func openQUICWithWebSocketFallback(
        candidate: SavedMacHost.ProbeCandidate,
        hostAddress: String,
        quicPort: UInt16,
        certSHA256: String,
        token: String,
        nonce: UInt64
    ) {
        attemptedQUICForCurrentConnect = true
        activeCandidate = candidate
        prepareTransportSessionState(token: token)
        diagnosticLog.recordMilestone("quic", "connecting port=\(quicPort) transport=\(candidate.transport.rawValue)")
        resetHotPathTransport(nonce: nonce)

        let client = QUICTransportClient(
            host: hostAddress,
            port: quicPort,
            expectedCertSHA256: certSHA256,
            pairingToken: token,
            transportHint: candidate.transport.wireTransportHint,
            onAuthenticated: { [weak self] active in
                DispatchQueue.main.async {
                    self?.handleTransportAuthenticated(active, nonce: nonce)
                }
            },
            onTextMessage: { [weak self] text in
                self?.dispatchTransportText(text, nonce: nonce)
            },
            onBinaryFrame: { [weak self] payload, role, recvTimeUs in
                self?.dispatchTransportBinary(payload, role: role, recvTimeUs: recvTimeUs, nonce: nonce)
            },
            onDisconnected: { [weak self] active, cause in
                DispatchQueue.main.async {
                    self?.handleTransportDisconnected(
                        active,
                        cause: cause,
                        fallbackToWS: (candidate, token),
                        nonce: nonce
                    )
                }
            }
        )
        activeTransportClient = client

        let timeoutMs = Self.quicConnectTimeoutMilliseconds(isLocal: Self.isLocal(candidate))
        tasks.replace(.quicConnectTimeout) { [weak self] in
            try? await Task.sleep(for: .milliseconds(timeoutMs))
            guard !Task.isCancelled, let self,
                  self.sessionNonce == nonce,
                  self.activeTransportClient === client,
                  !self.isEncrypted else {
                return
            }
            self.activeTransportClient = nil
            client.cancel()
            self.diagnosticLog.recordMilestone("quic", "fallback-ws reason=timeout_\(timeoutMs)ms")
            self.openWebSocket(candidate: candidate, token: token, nonce: nonce)
        }

        client.start()
    }

    private func openWebSocket(
        candidate: SavedMacHost.ProbeCandidate,
        token: String,
        nonce: UInt64
    ) {
        activeCandidate = candidate
        tasks.cancel(.quicConnectTimeout)
        activeTransportClient?.cancel()
        activeTransportClient = nil

        guard let wsURL = Self.makeWebSocketURL(
            baseURL: candidate.baseURL,
            transportHint: candidate.transport.wireTransportHint
        ) else {
            handleConnectionFailure(reason: L10n.tr("WebSocket 地址格式错误", "Invalid WebSocket address."), nonce: nonce)
            return
        }

        prepareTransportSessionState(token: token)
        resetHotPathTransport(nonce: nonce)
        armConnectHelloTimeout(nonce: nonce)

        let client = WebSocketTransportClient(
            url: wsURL,
            pairingToken: token,
            onAuthenticated: { [weak self] active in
                DispatchQueue.main.async {
                    self?.handleTransportAuthenticated(active, nonce: nonce)
                }
            },
            onTextMessage: { [weak self] text in
                self?.dispatchTransportText(text, nonce: nonce)
            },
            onBinaryFrame: { [weak self] payload, role, recvTimeUs in
                self?.dispatchTransportBinary(payload, role: role, recvTimeUs: recvTimeUs, nonce: nonce)
            },
            onNetworkActivity: { [weak self] in
                self?.recordNetworkActivity(nonce: nonce)
            },
            onDisconnected: { [weak self] active, cause in
                DispatchQueue.main.async {
                    self?.handleTransportDisconnected(active, cause: cause, fallbackToWS: nil, nonce: nonce)
                }
            }
        )
        activeTransportClient = client
        client.start()
    }

    public nonisolated static func makeWebSocketParameters(isTLS: Bool) -> NWParameters {
        WebSocketTransportClient.makeParameters(isTLS: isTLS)
    }

    public nonisolated static func makeWebSocketURL(
        baseURL: String,
        transportHint: String
    ) -> URL? {
        WebSocketTransportClient.makeURL(baseURL: baseURL, transportHint: transportHint)
    }

    private func startPingLoop(nonce: UInt64) {
        tasks.replace(.ping) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.5))
                guard let self, self.sessionNonce == nonce, self.connectionState.isConnected else {
                    continue
                }
                self.sendControl(ClientMessageEncoder.PingMessage())
            }
        }
    }

    // MARK: - Protocol v1.3 Control & Video Message Handling

    private func sendClientHelloAndViewport() {
        // Negotiate 60fps Hardware VideoToolbox HEVC (with runtime HW 4:4:4 / 4:2:2-10 probe + H.264 fallback) + QOI+LZFSE crisp tiles!
        let hwCaps = allowHEVCForSession
            ? HardwareVideoDecoder.hardwareDecodeCapabilities()
            : HEVCHardwareDecodeCapabilities(supports444: false, supports42210: false)
        diagnosticLog.recordMilestone(
            "caps",
            "wire=\(activeWireProtocol ?? "ws") hevc=\(allowHEVCForSession) hevc444=\(hwCaps.supports444) hevc42210=\(hwCaps.supports42210) crispQoiLzfse=true"
        )
        sendControl(makeClientHelloMessage(
            hevc: allowHEVCForSession,
            hevc444: allowHEVCForSession && hwCaps.supports444,
            hevc42210: allowHEVCForSession && hwCaps.supports42210
        ))
        sendViewport(lastSentViewport)
    }

    private func resetHotPathTransport(nonce: UInt64) {
        hotPathLock.withLockUnchecked { state in
            state.sessionNonce = nonce
            state.transport = nil
            state.isUsingH264Stream = false
            state.lastVideoFrameId = 0
            state.lastKeyframeRequestTime = 0
            state.fpsWindowStart = CFAbsoluteTimeGetCurrent()
            state.fpsWindowFrames = 0
        }
    }

    func handleTextMessage(_ text: String, nonce: UInt64) {
        guard let message = ServerMessage.decode(from: text) else { return }

        switch message {
        case .authChallenge, .authOk:
            break

        case .hello(let payload):
            // A ready transport can still stall during authentication or capture startup.
            tasks.cancel(.wsConnectTimeout)
            hello = payload
            displays = payload.displays
            windows = payload.windows
            activeTarget = payload.activeTarget
            qualityMode = payload.qualityMode
            keepAwake = payload.keepAwake ?? true
            permissions = payload.permissions
            audioEnabled = payload.audioEnabled ?? false
            isMicDriverInstalled = payload.micDriverInstalled ?? false
            isPhoneMicEnabled = payload.micEnabled ?? false
            privacyModeEnabled = payload.privacyModeEnabled ?? false
            privacyOverrideAlert = false
            autoLockOnDisconnect = payload.autoLockOnDisconnect ?? false
            lastSentCursorVisible = nil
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
            if let wp = payload.wireProtocol {
                activeWireProtocol = wp
            }
            connectionState = .connected
            diagnosticLog.recordMilestone(
                "hello",
                "transport=\(payload.transport) wire=\(payload.wireProtocol ?? activeWireProtocol ?? "ws") proto=\(payload.protocolVersion) displays=\(payload.displays.count) windows=\(payload.windows.count) features=\(payload.capabilities?.features.count ?? 0)"
            )
            // Cold-start cellular/Tailscale fallback: if `/api/ping` missed QUIC metadata while waking the tunnel
            // and we landed directly on WebSocket without ever trying QUIC, run one lightweight `/api/ping` now
            // that the tunnel is warm and seamlessly upgrade to QUIC (at most once per connect attempt).
            if (activeWireProtocol ?? "ws") == "ws",
               !attemptedQUICForCurrentConnect,
               let candidate = activeCandidate,
               let upgradeToken = activeHost?.token ?? (!activePairingToken.isEmpty ? activePairingToken : nil) {
                scheduleOneShotQUICUpgrade(candidate: candidate, token: upgradeToken, nonce: nonce)
            }
            appliedVirtualDisplayOnSession = nil
            if let desired = desiredVirtualDisplaySize {
                setVirtualDisplay(
                    enabled: true,
                    width: desired.width,
                    height: desired.height,
                    scale: Double(desired.scale)
                )
            } else if isAdaptingDisplay {
                armDisplayAdaptation(reason: .initialConnect, expectedAspectRatio: expectedDisplayAspectRatio)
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
            if payload.capabilities?.features.contains("appSwitcher") == true {
                sendControl(ClientMessageEncoder.ActionMessage(name: "watchApps", params: [:]))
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
            helloEpoch &+= 1
            HapticFeedback.trigger(.success)

        case .targetsUpdate(let update):
            displays = update.displays
            windows = update.windows
            activeTarget = update.activeTarget

        case .stats(let st):
            stats = st
            qualityMode = st.qualityMode
            if let ka = st.keepAwake { keepAwake = ka }
            if let serverRtt = st.rttMs {
                recordRTTMs(serverRtt)
            }

        case .cursor(let cur):
            let now = CFAbsoluteTimeGetCurrent()
            let keepLocalPos = (now - lastLocalMoveTimestamp) < Self.cursorEchoSuppressionWindow(rttMs: rttMs)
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
            recordRTTMs(measured)

        case .promptAck(let ack):
            // Routine text injection must remain 100% silent; only warn on real injection failure.
            if !ack.ok {
                showToast(.warning, L10n.tr("文本输入失败", "Text injection failed"))
            }

        case .clipboardAck:
            break

        case .appsUpdate(let update):
            for app in update.apps {
                if let data = app.icon { appIcons[app.id] = UIImage(data: data) }
            }
            switchableApps = update.apps

        case .actionResult(let res):
            if res.name == HostAction.getDiagnostics.rawValue {
                resolvePendingDiagnostics(res.ok ? res.message : nil)
                return
            }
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
            if let al = res.autoLockOnDisconnect {
                autoLockOnDisconnect = al
            }
            if let installed = res.micDriverInstalled {
                isMicDriverInstalled = installed
            }
            if let enabled = res.micEnabled {
                isPhoneMicEnabled = enabled
            }
            if !res.ok {
                if res.name == HostAction.setAudio.rawValue {
                    audioEnabled = false
                    audioPlayer.stop(deactivateSession: false)
                } else if res.name == HostAction.setPrivacyMode.rawValue {
                    privacyModeEnabled = false
                } else if res.name == HostAction.setMic.rawValue {
                    isPhoneMicEnabled = false
                } else if res.name == HostAction.setVirtualDisplay.rawValue {
                    // Don't hold the frosted veil waiting for a virtual display that failed to create.
                    expectedDisplayAspectRatio = nil
                    finishDisplayAdaptationImmediately()
                } else if res.name == HostAction.focusWindow.rawValue
                    || res.name == HostAction.exitFocusWindow.rawValue
                    || res.name == HostAction.setWindowFocusMode.rawValue {
                    // Repaint the unchanged target immediately after a rejected window-focus switch.
                    sendAction(.requestKeyframe)
                }
                showToast(.warning, L10n.hostMessage(res.message))
            }

        case .privacyState(let state):
            applyPrivacyState(state)

        case .screenLockState(let state):
            applyScreenLockState(locked: state.locked, isFreshConnect: false)

        case .inputFocus(let focus):
            applyInputFocus(focus)

        case .fileDropResult(let res):
            tasks.cancel(.outgoingFileResultTimeout)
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
        guard let transport = hotPathLock.withLockUnchecked({ $0.sessionNonce == nonce ? $0.transport : nil }),
              let json = ClientMessageEncoder.encodeJSON(message) else { return }
        transport.sendControlJSON(json, completion: nil)
    }

    private nonisolated func sendControlAwaitingProcessed<T: Encodable>(_ message: T, nonce: UInt64) async {
        guard let transport = hotPathLock.withLockUnchecked({ $0.sessionNonce == nonce ? $0.transport : nil }),
              let json = ClientMessageEncoder.encodeJSON(message) else { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable () -> Void = {
                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldResume {
                    continuation.resume()
                }
            }
            transport.sendControlJSON(json, completion: finish)
        }
    }

    private nonisolated func handleBinaryFrameOffMain(_ data: Data, nonce: UInt64, recvTimeUs: UInt64) {
        let decoder = videoDecoder
        let player = audioPlayer
        decodeQueue.async { [weak self] in
            guard let self, self.hotPathLock.withLockUnchecked({ $0.sessionNonce == nonce }),
                  let parsed = BinaryFrameParser.parse(data) else { return }

            // Fast path: AAC-LC ADTS audio frames never touch the Main Thread.
            if parsed.header.frameType == .audioFrame {
                if parsed.header.encoding == .aacADTS {
                    player.enqueueADTS(parsed.payload)
                }
                return
            }

            // Unsolicited Mac -> iPhone clipboard images (`frameType = 6`) are ignored so older Mac hosts
            // never overwrite `UIPasteboard.general` or trigger third-party keyboard pasteboard popups.
            if parsed.header.frameType == .clipboardImage {
                return
            }

            let header = parsed.header
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

            // Pre-decode rejection for stale crisp tiles and orphan micro-dirty patches so we never
            // burn 20-40ms decoding frames guaranteed to be dropped on MainActor or pollute crisp backing.
            if header.frameType == .crispTile {
                let (latestVideo, currentRtt) = self.hotPathLock.withLockUnchecked {
                    ($0.lastVideoFrameId, $0.latestRTTMs)
                }
                if !Self.shouldAcceptCrispTile(
                    tileFrameId: header.frameId,
                    isForced: header.isForcedCrisp,
                    lastBaseFrameId: latestVideo,
                    lastVideoFrameId: latestVideo,
                    hasActiveCrispTile: false,
                    rttMs: currentRtt
                ) {
                    self.sendControlDirect(
                        ClientMessageEncoder.AckMessage(
                            frameId: header.frameId,
                            frameType: header.frameType.rawValue,
                            receivedAt: nowMs,
                            decodeMs: nil,
                            recvTimeUs: recvTimeUs
                        ),
                        nonce: nonce
                    )
                    self.diagnosticLog.record(
                        "crisp",
                        "tileDrop id=\(header.frameId) base=\(latestVideo) hasTile=false preDecode=true"
                    )
                    return
                }
            } else if header.frameType == .dirtyRectPatch {
                let (latestVideo, hasCrisp) = self.hotPathLock.withLockUnchecked {
                    ($0.lastVideoFrameId, $0.hasActiveCrispTile)
                }
                if header.frameId < latestVideo || !decoder.hasActiveCrispBacking {
                    self.sendControlDirect(
                        ClientMessageEncoder.AckMessage(
                            frameId: header.frameId,
                            frameType: header.frameType.rawValue,
                            receivedAt: nowMs,
                            decodeMs: nil,
                            recvTimeUs: recvTimeUs
                        ),
                        nonce: nonce
                    )
                    self.diagnosticLog.record(
                        "crisp",
                        "patchDrop id=\(header.frameId) base=\(latestVideo) hasTile=\(hasCrisp) preDecode=true"
                    )
                    return
                }
            }

            let event = decoder.decode(frame: parsed)

            if case .awaitingKeyframe = event {
                // Request recovery instead of acknowledging deltas the decoder cannot use.
                if self.shouldRequestRecoveryKeyframe(nonce: nonce) {
                    self.diagnosticLog.record("video", "requestKeyframe awaitingKeyframe frameId=\(header.frameId)")
                    self.sendControlDirect(
                        ClientMessageEncoder.ActionMessage(name: HostAction.requestKeyframe.rawValue, params: [:]),
                        nonce: nonce
                    )
                }
                return
            }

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
                            decodeMs: decodeMs,
                            recvTimeUs: recvTimeUs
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
                        if accepted {
                            state.lastVideoFrameId = max(state.lastVideoFrameId, h.frameId)
                        }
                        state.latestDecodeMs = decodeMs
                        let fpsToPublish = state.recordFrameForFPS(now: CFAbsoluteTimeGetCurrent())
                        // A fresh base completes this recovery, even on a static desktop.
                        if accepted && h.isKeyframe {
                            state.lastKeyframeRequestTime = 0
                        }
                        let needsMain = !accepted
                            || h.isKeyframe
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
                                self.diagnosticLog.recordMilestone("video", "dimensions=\(newW)x\(newH)")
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
                    decodeMs: measuredDecodeMs,
                    recvTimeUs: recvTimeUs
                ),
                nonce: nonce
            )

            guard let event else {
                self.diagnosticLog.recordMilestone("decode", "failed type=\(header.frameType.rawValue) enc=\(header.encoding.rawValue) bytes=\(parsed.payload.count)")
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessionNonce == nonce else { return }
                let syncDimensions: (BinaryFrameHeader) -> Void = { h in
                    let newSize = CGSize(width: Int(h.displayW), height: Int(h.displayH))
                    if newSize.width > 0, newSize.height > 0, self.videoDimensions != newSize {
                        self.videoDimensions = newSize
                        self.diagnosticLog.recordMilestone("video", "dimensions=\(Int(newSize.width))x\(Int(newSize.height))")
                        self.hotPathLock.withLockUnchecked { state in
                            state.lastVideoWidth = Int(h.displayW)
                            state.lastVideoHeight = Int(h.displayH)
                        }
                    }
                }

                switch event {
                case .videoSample(_, let h, let decodeMs):
                    syncDimensions(h)
                    self.isUsingH264Stream = true
                    self.hotPathLock.withLockUnchecked { state in
                        state.isUsingH264Stream = true
                        state.lastVideoFrameId = max(state.lastVideoFrameId, h.frameId)
                    }
                    self.lastBaseFrameId = h.frameId
                    self.recordPresentedFrame(decodeMs: decodeMs)

                case .crispTile(let img, let h, let normRect, let decodeMs):
                    self.diagnosticLog.record(
                        "crisp",
                        "tile enc=\(Self.encodingLabel(h.encoding)) \(img.width)x\(img.height) decodeMs=\(String(format: "%.1f", decodeMs)) forced=\(h.isForcedCrisp)"
                    )
                    // Keep explicitly requested tiles even if a video delta arrived first; compare against
                    // both MainActor and fast-path video frame IDs so QUIC out-of-order crisp tiles never flash stale frames.
                    let latestVideo = self.latestVideoFrameId
                    let hasCrisp = self.latestCrispTile != nil
                    if Self.shouldAcceptCrispTile(
                        tileFrameId: h.frameId,
                        isForced: h.isForcedCrisp,
                        lastBaseFrameId: self.lastBaseFrameId,
                        lastVideoFrameId: latestVideo,
                        hasActiveCrispTile: hasCrisp,
                        rttMs: self.rttMs
                    ) {
                        syncDimensions(h)
                        let effectiveFrameId = max(h.frameId, latestVideo)
                        self.latestCrispTile = CrispTileOverlay(
                            image: img,
                            normalizedRect: normRect,
                            frameId: effectiveFrameId
                        )
                        self.hotPathLock.withLockUnchecked { $0.hasActiveCrispTile = true }
                        self.clientDecodeMs = decodeMs
                        self.onFrameImageUpdate?()
                        self.checkDisplayAdaptationComplete(frameId: effectiveFrameId)
                    } else {
                        if !hasCrisp {
                            self.videoDecoder.invalidateCrispBacking(upToFrameId: h.frameId)
                        }
                        self.diagnosticLog.record(
                            "crisp",
                            "tileDrop id=\(h.frameId) base=\(latestVideo) hasTile=\(hasCrisp)"
                        )
                    }

                case .crispPatch(let img, let h, let normRect, let decodeMs):
                    let latestVideo = self.latestVideoFrameId
                    if self.latestCrispTile != nil && h.frameId >= latestVideo {
                        syncDimensions(h)
                        self.onCrispPatch?(CrispPatch(
                            image: img,
                            normalizedRect: normRect,
                            frameId: h.frameId
                        ))
                        self.recordPresentedFrame(decodeMs: decodeMs)
                    } else {
                        self.diagnosticLog.record(
                            "crisp",
                            "patchDrop id=\(h.frameId) base=\(latestVideo) hasTile=\(self.latestCrispTile != nil)"
                        )
                    }

                case .awaitingKeyframe:
                    break
                }
            }
        }
    }

    private func recordPresentedFrame(decodeMs: Double) {
        clientDecodeMs = decodeMs
        let now = CFAbsoluteTimeGetCurrent()
        if let fps = hotPathLock.withLockUnchecked({ $0.recordFrameForFPS(now: now) }) {
            clientFps = fps
        }
    }

    // MARK: - Reconnection & Network Path Monitoring

    private func handleConnectionFailure(reason: String, nonce: UInt64) {
        guard sessionNonce == nonce, !isManualDisconnect else { return }
        tearDownSocket(clearState: !shouldMaintainConnection)

        guard shouldMaintainConnection, let host = activeHost else {
            connectionState = .failed(reason)
            diagnosticLog.recordMilestone("session", "failed")
            persistCurrentDiagnostics()
            hasFinalizedCurrentDiagnosticSession = true
            return
        }

        reconnectAttempt += 1
        connectionState = .reconnecting(attempt: reconnectAttempt, reason: reason)

        let delaySeconds = min(pow(1.6, Double(reconnectAttempt - 1)), 6.0)
        tasks.replace(.reconnect) { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, self.shouldMaintainConnection else { return }
            self.startConnectionAttempt(for: host, isReconnect: true)
        }
    }

    private func armLivenessWatchdog(reason: String) {
        guard connectionState.isConnected, shouldMaintainConnection, isEncrypted else { return }
        let armedNonce = sessionNonce
        let armedAt = CFAbsoluteTimeGetCurrent()
        sendControl(ClientMessageEncoder.PingMessage())

        // A path handover can stall one probe. Any inbound traffic since the
        // first probe proves the session survived, including a late first reply.
        tasks.replace(.livenessWatchdog) { [weak self] in
            for attempt in 1...2 {
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled, let self, self.sessionNonce == armedNonce,
                      self.connectionState.isConnected, self.shouldMaintainConnection,
                      self.isEncrypted else { return }
                let latest = self.hotPathLock.withLockUnchecked { $0.lastNetworkActivityTime }
                if latest >= armedAt { return }
                if attempt == 1 {
                    self.sendControl(ClientMessageEncoder.PingMessage())
                } else {
                    self.handleConnectionFailure(reason: reason, nonce: armedNonce)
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
                self?.handleNetworkPath(satisfied: satisfied, interfaces: interfaces)
            }
        }
        monitor.start(queue: pathQueue)
        self.pathMonitor = monitor
    }

    func handleNetworkPath(satisfied: Bool, interfaces: Set<NWInterface.InterfaceType>) {
        let changed = hasReceivedInitialPath &&
            (satisfied != lastNetworkSatisfied || interfaces != lastInterfaceTypes)
        hasReceivedInitialPath = true
        lastNetworkSatisfied = satisfied
        lastInterfaceTypes = interfaces

        guard changed, satisfied, shouldMaintainConnection, isAppInForeground || isPiPActive,
              let host = activeHost else { return }

        if connectionState.isConnected {
            // Prefer LAN on the next connection, without preempting a working session.
            armLivenessWatchdog(reason: L10n.tr("网络已切换，正在无缝重连", "Network changed, reconnecting"))
        } else {
            reconnectAttempt = 0
            startConnectionAttempt(for: host, isReconnect: true)
        }
    }

    // MARK: - Utilities

    private func scheduleOneShotQUICUpgrade(
        candidate: SavedMacHost.ProbeCandidate,
        token: String,
        nonce: UInt64
    ) {
        attemptedQUICForCurrentConnect = true
        let session = probeSession
        tasks.replace(.quicUpgrade) { [weak self] in
            guard let ping = await Self.probeCandidate(baseURL: candidate.baseURL, timeout: 1.5, session: session) else {
                return
            }
            guard !Task.isCancelled, let self,
                  self.sessionNonce == nonce,
                  self.connectionState.isConnected,
                  (self.activeWireProtocol ?? "ws") == "ws",
                  let quicPort = ping.quicPort, quicPort > 0,
                  let quicCert = ping.quicCertSHA256, QUICWire.isValidCertSHA256Hex(quicCert),
                  let hostAddress = URL(string: candidate.baseURL)?.host, !hostAddress.isEmpty else {
                return
            }
            self.diagnosticLog.recordMilestone("quic", "upgrade-from-ws port=\(quicPort) transport=\(candidate.transport.rawValue)")
            self.tearDownSocket(clearState: false)
            let upgradeNonce = self.sessionNonce
            self.openQUICWithWebSocketFallback(
                candidate: candidate,
                hostAddress: hostAddress,
                quicPort: quicPort,
                certSHA256: quicCert,
                token: token,
                nonce: upgradeNonce
            )
        }
    }

    private func sendControl<T: Encodable>(_ message: T) {
        if let onSendControlForTesting, let json = ClientMessageEncoder.encodeJSON(message) {
            onSendControlForTesting(json)
        }
        sendControlDirect(message, nonce: sessionNonce)
    }

    private func tearDownSocket(clearState: Bool) {
        cancelAllTouchInput()
        resolvePendingDiagnostics(nil)
        // Invalidate callbacks immediately, including during reconnect backoff.
        sessionNonce &+= 1
        tasks.cancelAll(excluding: [.toastClear, .badgeClear])
        fileTransferProgress = nil
        activeIncomingFile?.cleanupFiles()
        activeIncomingFile = nil
        incomingFileProgress = nil
        pendingMacFileOffer = nil
        isMacScreenLocked = false
        isPhoneMicEnabled = false
        lastSentCursorVisible = nil
        macInputFocus = .idle

        activeTransportClient?.cancel()
        activeTransportClient = nil
        hotPathLock.withLockUnchecked { state in
            state.sessionNonce = sessionNonce
            state.transport = nil
            state.isUsingH264Stream = false
            state.lastVideoFrameId = 0
            if clearState {
                state.latestRTTMs = nil
                state.hasActiveCrispTile = false
                state.isAdaptingDisplay = false
            }
        }
        switchableApps = []
        appIcons.removeAll()
        isEncrypted = false
        if clearState {
            activeWireProtocol = nil
            activeCandidate = nil
            attemptedQUICForCurrentConnect = false
        }
        hasConfirmedVideoFrame = false
        appliedVirtualDisplayOnSession = nil
        audioPlayer.stop(deactivateSession: clearState)
        videoDecoder.reset(clearParameterSets: clearState)

        if clearState {
            hello = nil
            displays = []
            windows = []
            activeTarget = nil
            desiredVirtualDisplaySize = nil
            lastSentViewport = .full
            audioEnabled = false
            isMicDriverInstalled = false
            privacyModeEnabled = false
            privacyOverrideAlert = false
            autoLockOnDisconnect = false
            lockEpoch = 0
            autoUnlockEpochTriggered = 0
            isPiPActive = false
            isAudioSessionReadyForPiP = false
            isAdaptingDisplay = false
            isObserveOnly = false
            hasCompletedInitialDisplaySync = false
            expectedDisplayAspectRatio = nil
            adaptationStartFrameId = 0
            stats = nil
            clientDecodeMs = nil
            clientFps = nil
            rttMs = nil
            smoothedRttMs = nil
            latestCrispTile = nil
            isUsingH264Stream = false
            onRequiresDisplayLayerFlush?()
        }
    }

    func showToast(_ kind: ClientToast.Kind, _ message: String) {
        lastToast = ClientToast(kind: kind, message: message)
        tasks.replace(.toastClear) { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self?.lastToast = nil
        }
    }

    public func showGestureBadge(_ label: String) {
        activeGestureBadge = label
        tasks.replace(.badgeClear) { [weak self] in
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

    nonisolated static func quicCloseFailure(
        code: UInt16, reason: String?
    ) -> (retry: Bool, message: String) {
        let mapped: NWProtocolWebSocket.CloseCode = (code == 1008)
            ? .protocolCode(.policyViolation)
            : .privateCode(code)
        return socketCloseFailure(mapped, reason: reason)
    }

    nonisolated static func socketCloseFailure(
        _ code: NWProtocolWebSocket.CloseCode?, reason: String?
    ) -> (retry: Bool, message: String) {
        switch code {
        case .privateCode(4008):
            return (true, L10n.tr("连接超时", "Connection timed out"))
        case .privateCode(4001):
            return (false, L10n.tr("配对令牌无效", "Invalid pairing token"))
        case .privateCode(4029):
            return (false, L10n.tr("验证失败过多，请稍后重试", "Too many failed attempts"))
        case .protocolCode(.policyViolation) where reason == "Disconnected by host":
            return (false, L10n.tr("Mac 已断开连接", "The Mac ended the connection."))
        case .protocolCode(.policyViolation) where reason == "Replaced by another device":
            return (false, L10n.tr("另一台设备已连接此 Mac", "Another device connected to this Mac."))
        case .protocolCode(.policyViolation):
            return (false, L10n.tr("Mac 拒绝了连接", "The Mac declined the connection."))
        default:
            return (true, L10n.tr("连接已中断", "Connection interrupted"))
        }
    }

    private func resolvePendingDiagnostics(_ report: String?) {
        tasks.cancel(.diagnosticsTimeout)
        if let continuation = pendingDiagnosticsContinuation {
            pendingDiagnosticsContinuation = nil
            continuation.resume(returning: report)
        }
    }

    private nonisolated static func encodingLabel(_ encoding: BinaryFrameEncoding) -> String {
        switch encoding {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .h264AnnexB: return "H.264"
        case .hevcAnnexB: return "HEVC"
        case .aacADTS: return "AAC"
        case .qoiLzfse: return "QOI+LZFSE"
        case .pcmS16LE: return "PCM-S16LE"
        }
    }

    private func buildDiagnosticReport(macReport: String?) -> String {
        let hwCaps = HardwareVideoDecoder.hardwareDecodeCapabilities()
        let device = UIDevice.current
        let screenScale = UIScreen.main.scale
        let resText: String = (videoDimensions.width > 0 && videoDimensions.height > 0)
            ? "\(Int(videoDimensions.width))x\(Int(videoDimensions.height))"
            : "none"
        let transportText = stats?.transport ?? activeTransport?.rawValue ?? "none"
        let wireText = stats?.wireProtocol ?? activeWireProtocol ?? hello?.wireProtocol ?? "none"
        let relayText = stats?.tailscaleRelay ?? "none"
        let codecText = stats?.codec ?? "none"
        let fpsText = (stats?.fps ?? clientFps).map { String(format: "%.1f", $0) } ?? "none"
        let rttText = rttMs.map { "\($0)ms" } ?? "none"
        let bitrateText = stats?.bitrateKbps.map { "\($0)kbps" } ?? "none"
        let encodeText = stats?.encodeMs.map { String(format: "%.1fms", $0) } ?? "none"
        let decodeText = clientDecodeMs.map { String(format: "%.1fms", $0) } ?? "none"
        let crispText = stats?.crispMs.map { String(format: "%.1fms", $0) } ?? "none"

        let timelineText = diagnosticLog.formattedSnapshot()
        let summaryLines = [
            "=== JustRemote Diagnostics ===",
            "device=\(device.model) os=iOS \(device.systemVersion) scale=\(String(format: "%.1fx", screenScale))",
            "state=\(connectionState.isConnected ? "connected" : "not_connected") transport=\(transportText) wire=\(wireText) relay=\(relayText) e2ee=\(isEncrypted)",
            "codec=\(codecText) resolution=\(resText) fps=\(fpsText) rtt=\(rttText) bitrate=\(bitrateText)",
            "encode=\(encodeText) decode=\(decodeText) crisp=\(crispText)",
            "hwProbe hevc444=\(hwCaps.supports444) hevc42210=\(hwCaps.supports42210)",
            "",
            "--- iOS Timeline ---",
            timelineText.isEmpty ? "(empty)" : timelineText,
            "",
            "--- Mac Host Diagnostics ---",
            macReport.flatMap { $0.isEmpty ? nil : $0 } ?? "(unavailable)"
        ]
        return summaryLines.joined(separator: "\n")
    }

    @discardableResult
    public func persistCurrentDiagnostics(macReport: String? = nil) -> URL? {
        guard let diagnosticStore, !diagnosticLog.isEmpty else { return nil }
        let report = buildDiagnosticReport(macReport: macReport ?? lastMacDiagnosticReport)
        return diagnosticStore.save(sessionID: diagnosticSessionID, content: report)
    }

    /// Exports a privacy-safe diagnostic report combining iOS stream metrics + timeline and optional Mac host diagnostics
    /// (with an 800ms timeout so older hosts or offline states still export cleanly) and persists it as UTF-8 `.txt`.
    public func exportDiagnosticReportFile(timeoutNanoseconds: UInt64 = 800_000_000) async -> (report: String, fileURL: URL?) {
        let macReport: String?
        if connectionState.isConnected {
            resolvePendingDiagnostics(nil)
            macReport = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                pendingDiagnosticsContinuation = continuation
                sendAction(.getDiagnostics)
                tasks.replace(.diagnosticsTimeout) { [weak self] in
                    try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                    self?.resolvePendingDiagnostics(nil)
                }
            }
        } else {
            macReport = nil
        }

        if let macReport, !macReport.isEmpty {
            lastMacDiagnosticReport = macReport
        }
        let report = buildDiagnosticReport(macReport: macReport ?? lastMacDiagnosticReport)
        let fileURL = diagnosticStore?.save(sessionID: diagnosticSessionID, content: report)
        return (report, fileURL)
    }

    /// Exports a privacy-safe diagnostic report combining iOS stream metrics + timeline and optional Mac host diagnostics
    /// (with an 800ms timeout so older hosts or offline states still export cleanly).
    public func fetchDiagnosticReport(timeoutNanoseconds: UInt64 = 800_000_000) async -> String {
        await exportDiagnosticReportFile(timeoutNanoseconds: timeoutNanoseconds).report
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
        guard !offer.id.isEmpty, offer.totalBytes > 0, offer.totalBytes <= JustRemoteProtocol.maxFileTransferBytes else { return }
        // Don't interrupt an active download banner; otherwise show calm auto-dismissing offer pill.
        guard activeIncomingFile == nil else { return }
        pendingMacFileOffer = offer
        let offerID = offer.id
        tasks.replace(.fileOfferDismiss) { [weak self] in
            try? await Task.sleep(for: .seconds(8.5))
            guard !Task.isCancelled, let self else { return }
            if self.pendingMacFileOffer?.id == offerID {
                self.pendingMacFileOffer = nil
            }
        }
    }

    public func dismissMacFileOffer() {
        tasks.cancel(.fileOfferDismiss)
        pendingMacFileOffer = nil
    }

    public func fetchPendingMacFile() {
        guard connectionState.isConnected, let offer = pendingMacFileOffer else { return }
        dismissMacFileOffer()
        beginIncomingFileTransfer(for: offer, sendRequest: true)
    }

    /// Starts local temp-file assembly for a Mac file offer (also callable directly by unit tests).
    public func beginIncomingFileTransfer(for offer: ClipboardFileOfferMessage, sendRequest: Bool) {
        let safeID = Self.sanitizeIncomingFileName(offer.id)
        let safeName = Self.sanitizeIncomingFileName(offer.fileName)
        let dirURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("JustRemoteInbox", isDirectory: true)
            .appendingPathComponent(safeID, isDirectory: true)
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
        let timeoutSeconds = max(incomingFileIdleTimeoutSeconds, 0.05)
        tasks.replace(.incomingFileTimeout) { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled, let self else { return }
            guard let transfer = self.activeIncomingFile, transfer.id == transferID else { return }
            transfer.cleanupFiles()
            self.activeIncomingFile = nil
            self.incomingFileProgress = nil
            self.tasks.cancel(.incomingFileTimeout)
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
              transfer.receivedBytes + data.count <= JustRemoteProtocol.maxFileTransferBytes else {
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
        guard result.ok else {
            abortIncomingFileTransfer(
                transfer,
                message: result.message.isEmpty ? L10n.tr("文件获取失败", "File download failed") : L10n.hostMessage(result.message)
            )
            return
        }

        // Strict integrity gate: exact byte count, exact chunk count, and SHA-256 digest (when provided).
        let bytesComplete = transfer.receivedBytes > 0 && transfer.receivedBytes == transfer.expectedBytes
        let chunksComplete = (transfer.expectedTotalChunks != nil && transfer.nextExpectedIndex == transfer.expectedTotalChunks)
        guard bytesComplete && chunksComplete else {
            abortIncomingFileTransfer(transfer, message: L10n.tr("文件传输不完整，请重试", "Incomplete file transfer, please retry"))
            return
        }

        if let expectedHash = result.sha256?.trimmingCharacters(in: .whitespacesAndNewlines), !expectedHash.isEmpty {
            let actualHash = QUICWire.hexEncode(transfer.hasher.finalize())
            guard actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame else {
                abortIncomingFileTransfer(transfer, message: L10n.tr("文件校验失败，请重试", "File integrity check failed"))
                return
            }
        }

        tasks.cancel(.incomingFileTimeout)
        activeIncomingFile = nil
        incomingFileProgress = nil
        transfer.closeHandle()
        HapticFeedback.trigger(.success)
        receivedMacFileURL = transfer.fileURL
    }

    private func abortIncomingFileTransfer(_ transfer: IncomingFileTransfer, message: String) {
        tasks.cancel(.incomingFileTimeout)
        transfer.cleanupFiles()
        activeIncomingFile = nil
        incomingFileProgress = nil
        HapticFeedback.trigger(.warning)
        showToast(.warning, message)
    }

    /// Asymmetric EWMA smoother for live RTT: dampens single-packet Wi-Fi / crisp-tile spikes (`alpha = 0.25` up)
    /// while recovering quickly once latency drops (`alpha = 0.35` down).
    public nonisolated static func smoothedRTT(previous: Double?, sample: Int) -> Double {
        let clamped = Double(max(0, sample))
        guard let prev = previous else { return clamped }
        let alpha = clamped < prev ? 0.35 : 0.25
        return prev * (1.0 - alpha) + clamped * alpha
    }

    private func recordRTTMs(_ sample: Int) {
        let next = Self.smoothedRTT(previous: smoothedRttMs, sample: sample)
        smoothedRttMs = next
        let rounded = Int(next.rounded())
        rttMs = rounded
        hotPathLock.withLockUnchecked { $0.latestRTTMs = rounded }
    }

    public func applyInputFocus(_ msg: InputFocusMessage) {
        macInputFocus = MacInputFocusState(
            editable: msg.editable,
            secure: msg.secure,
            trigger: msg.trigger,
            sequence: macInputFocus.sequence &+ 1
        )
    }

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
            tasks.cancel(.autoUnlock)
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
        let expectedNonce = sessionNonce
        let expectedEpoch = lockEpoch
        tasks.replace(.autoUnlock) { [weak self] in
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
        JustRemoteProtocol.clamp01(v)
    }
}
