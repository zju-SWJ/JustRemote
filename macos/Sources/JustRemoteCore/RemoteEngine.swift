import AppKit
import ApplicationServices
import Combine
import CoreGraphics
@preconcurrency import CoreMedia
import CryptoKit
import Darwin
import Foundation
import os

/// Real-Time AIMD Adaptive Bitrate & Clarity Controller driven by measured drops, queue pressure, and RTT.
/// Even a Tailscale DERP link automatically climbs to full 2880px Retina clarity (up to 14 Mbps) when fast & clean,
/// while a congested LAN smoothly backs off via live `VTSessionSetProperty` with zero session teardown or flicker!
public struct AdaptiveLinkController: Sendable, Equatable {
    public enum LinkHint: String, Sendable, Equatable {
        case lan
        case tailscaleDirect
        case tailscaleDERP
    }

    public enum ResolutionTier: Int, Comparable, Sendable, Equatable {
        case compact = 0 // 1440px video, 1600px crisp (500 KB PNG budget)
        case high = 1    // 1920px video, 2200px crisp (1.1 MB PNG budget)
        case ultra = 2   // 2880px video, 2880px crisp (2.4 MB PNG budget)

        public static func < (lhs: ResolutionTier, rhs: ResolutionTier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        public var videoMaxLongEdge: Int {
            switch self {
            case .compact: return 1440
            case .high: return 1920
            case .ultra: return 2880
            }
        }

        public var crispMaxLongEdge: Int {
            switch self {
            case .compact: return 1600
            case .high: return 2200
            case .ultra: return 2880
            }
        }

        public var crispPNGBudget: Int {
            switch self {
            case .compact: return 500_000
            case .high: return 1_100_000
            case .ultra: return 2_400_000
            }
        }

        public var microPatchMaxBytes: Int {
            switch self {
            case .compact: return 110_000
            case .high: return 160_000
            case .ultra: return 220_000
            }
        }
    }

    public struct EncodingProfile: Sendable, Equatable {
        public let videoMaxLongEdge: Int
        public let bitrateBps: Int
        public let videoQuality: Double
        public let crispMaxLongEdge: Int
        public let crispPNGBudget: Int
        public let microPatchMaxBytes: Int
    }

    public let hint: LinkHint
    public let minBitrateBps: Int
    public let maxBitrateBps: Int
    public private(set) var bitrateBps: Int
    public private(set) var resolutionTier: ResolutionTier
    public private(set) var baselineRTTMs: Double?

    private var healthyStreakSeconds: TimeInterval = 0
    private var pendingTier: ResolutionTier?
    private var pendingTierDuration: TimeInterval = 0

    public init(hint: LinkHint) {
        self.hint = hint
        switch hint {
        case .lan:
            self.minBitrateBps = 4_000_000
            self.maxBitrateBps = 24_000_000
            self.bitrateBps = 16_000_000
            self.resolutionTier = .ultra
        case .tailscaleDirect:
            self.minBitrateBps = 2_000_000
            self.maxBitrateBps = 16_000_000
            self.bitrateBps = 8_000_000
            self.resolutionTier = .high
        case .tailscaleDERP:
            self.minBitrateBps = 1_500_000
            self.maxBitrateBps = 14_000_000
            self.bitrateBps = 4_000_000
            self.resolutionTier = .compact
        }
    }

    public init(isTailscale: Bool, tailscaleRelay: String) {
        if !isTailscale {
            self.init(hint: .lan)
        } else if tailscaleRelay == "direct" {
            self.init(hint: .tailscaleDirect)
        } else {
            self.init(hint: .tailscaleDERP)
        }
    }

    /// Updates AIMD bitrate and hysteresis-stabilized resolution tier from live telemetry.
    public mutating func update(
        droppedFrames: UInt64,
        queueSaturated: Bool,
        rttMs: Double?,
        elapsedSeconds: TimeInterval
    ) {
        let dt = max(0.0, elapsedSeconds)

        var severeRTTSpike = false
        if let rtt = rttMs, rtt > 0 {
            if let base = baselineRTTMs {
                let spikeThreshold = max(120.0, base * 2.5)
                if rtt > spikeThreshold {
                    severeRTTSpike = true
                }
                if rtt < base {
                    baselineRTTMs = base * 0.7 + rtt * 0.3
                } else if !severeRTTSpike {
                    // Gently adapt baseline upward on stable links without masking spikes.
                    baselineRTTMs = base * 0.96 + rtt * 0.04
                }
            } else {
                baselineRTTMs = rtt
            }
        }

        let congested = (droppedFrames > 0) || queueSaturated || severeRTTSpike
        if congested {
            // Multiplicative Decrease (0.75×) immediately eases congestion without tearing down VideoToolbox.
            bitrateBps = max(minBitrateBps, Int((Double(bitrateBps) * 0.75).rounded()))
            healthyStreakSeconds = 0
        } else {
            // Additive Increase after >= 2.0s of zero-drop, low-queue, stable-RTT delivery.
            healthyStreakSeconds += dt
            if healthyStreakSeconds >= 2.0 {
                let step = max(1_000_000, Int((Double(bitrateBps) * 0.15).rounded()))
                bitrateBps = min(maxBitrateBps, bitrateBps + step)
                healthyStreakSeconds = 0
            }
        }

        // Dynamic clarity tier driven by actual sustained speed & RTT (with >= 4.0s hysteresis to prevent thrashing!).
        let desiredTier: ResolutionTier
        if bitrateBps >= 10_000_000 && (rttMs ?? 0) < 80.0 {
            desiredTier = .ultra
        } else if bitrateBps >= 5_000_000 {
            desiredTier = .high
        } else {
            desiredTier = .compact
        }

        if desiredTier == resolutionTier {
            pendingTier = nil
            pendingTierDuration = 0
        } else if desiredTier == pendingTier {
            pendingTierDuration += dt
            if pendingTierDuration >= 4.0 {
                resolutionTier = desiredTier
                pendingTier = nil
                pendingTierDuration = 0
            }
        } else {
            pendingTier = desiredTier
            pendingTierDuration = dt
            if pendingTierDuration >= 4.0 {
                resolutionTier = desiredTier
                pendingTier = nil
                pendingTierDuration = 0
            }
        }
    }

    /// Immediate multiplicative backoff when a video frame drop occurs mid-interval.
    public mutating func recordImmediateDrop() {
        bitrateBps = max(minBitrateBps, Int((Double(bitrateBps) * 0.75).rounded()))
        healthyStreakSeconds = 0
    }

    public func encodingProfile(quality: QualityMode) -> EncodingProfile {
        let targetBitrate: Int
        switch quality {
        case .crisp:
            targetBitrate = min(maxBitrateBps, Int((Double(bitrateBps) * 1.15).rounded()))
        case .auto:
            targetBitrate = bitrateBps
        }
        let vtQuality: Double
        switch (resolutionTier, quality) {
        case (.ultra, .crisp): vtQuality = 0.88
        case (.ultra, .auto): vtQuality = 0.85
        case (.high, .crisp): vtQuality = 0.82
        case (.high, .auto): vtQuality = 0.78
        case (.compact, .crisp): vtQuality = 0.74
        case (.compact, .auto): vtQuality = 0.70
        }
        return EncodingProfile(
            videoMaxLongEdge: resolutionTier.videoMaxLongEdge,
            bitrateBps: targetBitrate,
            videoQuality: vtQuality,
            crispMaxLongEdge: resolutionTier.crispMaxLongEdge,
            crispPNGBudget: resolutionTier.crispPNGBudget,
            microPatchMaxBytes: resolutionTier.microPatchMaxBytes
        )
    }
}

/// Per-session streaming, backpressure, viewport crisp-up, and real telemetry state.
final class ClientStreamTracker: @unchecked Sendable {
    struct MetricsSnapshot: Sendable {
        let fps: Double?
        let rttMs: Int?
        let bitrateKbps: Int?
        let lastFrameBytes: Int?
        let lastCrispBytes: Int?
        let droppedFrames: UInt64
        let transport: String
        let qualityMode: QualityMode
        let codec: String
        let encodeMs: Double?
        let crispMs: Double?
    }

    struct State {
        var nextFrameId: UInt32 = 1
        var inFlightDynamic: [(id: UInt32, sentAt: Date)] = []
        var viewport: ViewportRect = .full
        var qualityMode: QualityMode = .auto
        var capabilities: ClientHelloCapabilities = ClientHelloCapabilities(
            webcodecs: true,
            hevc: false,
            h264Profiles: [],
            decoupledCursor: true,
            dirtyRects: true
        )
        var hasSentInitialBaseFrame: Bool = false
        var hasActiveCrispScreen: Bool = false
        var isPiPModeActive: Bool = false
        var forceNextKeyframe: Bool = true
        var activeCodec: String = "videotoolbox-h264"
        var lastEncodeMs: Double?
        var lastCrispMs: Double?
        var lastCursorMessage: CursorUpdateMessage?
        var needsCrisp: Bool = true
        var needsFullCrispRecovery: Bool = false
        /// Tracks the `frameId` of a micro-dirty patch currently parked unsent in `session.pendingCrisp`
        /// so an overwrite evicts it from `inFlightDynamic` immediately instead of stalling for 1.5s.
        var pendingMicroDirtyFrameId: UInt32? = nil
        var crispScheduledToken: UInt64 = 0
        /// Window-full pacing skips (`inFlight >= maxInFlightDynamic`): never treated as socket congestion!
        var windowFullSkips: UInt64 = 0
        /// Genuine outbound send rejections (distinct from high-RTT window pacing).
        var genuineSendDrops: UInt64 = 0
        var lastAdaptiveDropSnapshot: UInt64 = 0
        var lastAdaptiveUpdateAt: Date = Date()
        var lastImmediateDropAt: Date = .distantPast
        var adaptiveLink: AdaptiveLinkController = AdaptiveLinkController(hint: .lan)
        // Telemetry accumulators (real measured values only; nil until measured!)
        var windowStartedAt: Date = Date()
        var windowFrameCount: Int = 0
        var windowByteCount: Int = 0
        var hasMeasuredWindow: Bool = false
        var lastMeasuredFPS: Double?
        var lastMeasuredBitrateKbps: Int?
        var lastFrameBytes: Int?
        var lastCrispBytes: Int?
        var lastMeasuredRTTMs: Double?
    }

    let session: WebSocketClientSession
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let videoEncoderLock = OSAllocatedUnfairLock<HardwareVideoEncoder?>(initialState: nil)

    init(session: WebSocketClientSession, initialQuality: QualityMode, tailscaleRelay: String = "unavailable") {
        self.session = session
        let isTailscale = (session.wireTransport == "tailscale")
        self.lock.withLock { state in
            state.qualityMode = initialQuality
            state.adaptiveLink = AdaptiveLinkController(isTailscale: isTailscale, tailscaleRelay: tailscaleRelay)
        }
    }

    func currentEncodingProfile(quality: QualityMode? = nil) -> AdaptiveLinkController.EncodingProfile {
        lock.withLock { state in
            state.adaptiveLink.encodingProfile(quality: quality ?? state.qualityMode)
        }
    }

    func noteImmediateVideoDrop() {
        let now = Date()
        lock.withLock { state in
            // Throttle immediate drop impulses to <= 2/sec so bursty drops back off smoothly instead of slamming to floor.
            guard now.timeIntervalSince(state.lastImmediateDropAt) >= 0.5 else { return }
            state.lastImmediateDropAt = now
            state.adaptiveLink.recordImmediateDrop()
        }
    }

    deinit {
        videoEncoderLock.withLock { enc in
            enc?.reset()
            enc = nil
        }
    }

    var viewport: ViewportRect {
        lock.withLock { $0.viewport }
    }

    var qualityMode: QualityMode {
        lock.withLock { $0.qualityMode }
    }

    var capabilities: ClientHelloCapabilities {
        lock.withLock { $0.capabilities }
    }

    var activeCodec: String {
        lock.withLock { $0.activeCodec }
    }

    func applyClientCapabilities(_ caps: ClientHelloCapabilities) {
        lock.withLock { state in
            state.capabilities = caps
            state.hasSentInitialBaseFrame = false
            state.hasActiveCrispScreen = false
            state.forceNextKeyframe = true
            // Clear stale pre-negotiation in-flight entries so the negotiated IDR keyframe is never dropped.
            state.inFlightDynamic.removeAll()
            if caps.webcodecs {
                state.activeCodec = caps.hevc ? "videotoolbox-hevc" : "videotoolbox-h264"
            } else if caps.dirtyRects {
                state.activeCodec = "dirty-rect-jpeg"
            } else {
                state.activeCodec = "dynamic-jpeg"
            }
        }
        if caps.webcodecs {
            _ = getOrCreateVideoEncoder()
        } else {
            videoEncoderLock.withLock { enc in
                enc?.reset()
                enc = nil
            }
        }
    }

    func getOrCreateVideoEncoder() -> HardwareVideoEncoder {
        videoEncoderLock.withLock { existing in
            if let existing { return existing }
            let created = HardwareVideoEncoder()
            existing = created
            return created
        }
    }

    func resetForTargetSwitch() {
        lock.withLock { state in
            state.hasSentInitialBaseFrame = false
            state.hasActiveCrispScreen = false
            state.forceNextKeyframe = true
            state.inFlightDynamic.removeAll()
            state.pendingMicroDirtyFrameId = nil
            state.lastCursorMessage = nil
        }
        videoEncoderLock.withLock { $0?.requestKeyframe() }
    }

    func forceKeyframeAfterDrop() {
        lock.withLock { $0.forceNextKeyframe = true }
        videoEncoderLock.withLock { $0?.requestKeyframe() }
    }

    func shouldForceKeyframe() -> Bool {
        lock.withLock { $0.forceNextKeyframe }
    }

    func markKeyframeDelivered() {
        lock.withLock { $0.forceNextKeyframe = false }
    }

    var hasSentInitialBaseFrame: Bool {
        lock.withLock { $0.hasSentInitialBaseFrame }
    }

    var hasActiveCrispScreen: Bool {
        lock.withLock { $0.hasActiveCrispScreen }
    }

    var isPiPModeActive: Bool {
        lock.withLock { $0.isPiPModeActive }
    }

    func setPiPMode(_ enabled: Bool) {
        lock.withLock { state in
            state.isPiPModeActive = enabled
            state.crispScheduledToken &+= 1
            if enabled {
                state.hasActiveCrispScreen = false
                state.forceNextKeyframe = true
                state.needsCrisp = false
                // Clear stale in-flight entries so the immediate PiP IDR keyframe is never dropped.
                state.inFlightDynamic.removeAll()
            } else {
                state.needsCrisp = true
            }
        }
        if enabled {
            videoEncoderLock.withLock { $0?.requestKeyframe() }
        }
    }

    var hasPendingForceKeyframe: Bool {
        lock.withLock { $0.forceNextKeyframe }
    }

    func shouldSendCursor(_ msg: CursorUpdateMessage) -> Bool {
        lock.withLock { state in
            guard state.capabilities.decoupledCursor else { return false }
            if let prev = state.lastCursorMessage,
               prev.shape == msg.shape && prev.visible == msg.visible &&
               abs(prev.x - msg.x) < 0.002 && abs(prev.y - msg.y) < 0.002 {
                return false
            }
            state.lastCursorMessage = msg
            return true
        }
    }

    func shutdown() {
        videoEncoderLock.withLock { enc in
            enc?.reset()
            enc = nil
        }
    }

    func setViewport(_ rect: ViewportRect) -> UInt64 {
        lock.withLock { state in
            state.viewport = rect.clamped()
            state.needsCrisp = true
            state.crispScheduledToken &+= 1
            return state.crispScheduledToken
        }
    }

    func setQualityMode(_ mode: QualityMode) -> UInt64 {
        lock.withLock { state in
            state.qualityMode = mode
            state.needsCrisp = true
            state.crispScheduledToken &+= 1
            return state.crispScheduledToken
        }
    }

    func bumpCrispToken(markNeedsCrisp: Bool = true) -> UInt64 {
        lock.withLock { state in
            if markNeedsCrisp {
                state.needsCrisp = true
            }
            state.crispScheduledToken &+= 1
            return state.crispScheduledToken
        }
    }

    func shouldEmitCrisp(forToken token: UInt64) -> Bool {
        lock.withLock { state in
            guard state.crispScheduledToken == token, state.needsCrisp else { return false }
            state.needsCrisp = false
            return true
        }
    }

    var needsFullCrispRecovery: Bool {
        lock.withLock { $0.needsFullCrispRecovery }
    }

    var currentBitrateBps: Int {
        lock.withLock { $0.adaptiveLink.bitrateBps }
    }

    var inFlightDynamicCount: Int {
        lock.withLock { $0.inFlightDynamic.count }
    }

    var windowFullSkipCount: UInt64 {
        lock.withLock { $0.windowFullSkips }
    }

    func markNeedsFullCrispRecovery() -> UInt64 {
        lock.withLock { state in
            state.needsFullCrispRecovery = true
            state.needsCrisp = true
            state.crispScheduledToken &+= 1
            return state.crispScheduledToken
        }
    }

    /// Checks RTT-adaptive in-flight dynamic frame window (`<25ms -> 2`, `25...65ms -> 3`, `>65ms -> 4`) with 1500ms ack safety timeout.
    /// Deliberately does NOT reject on `session.isBusy` so 47Hz AAC audio/control writes never drop 60fps video frames,
    /// and does NOT count window-full pacing skips as congestion drops in `AdaptiveLinkController`!
    func tryReserveDynamicFrame() -> UInt32? {
        let sessionRTT = session.lastRTTMs
        return lock.withLock { state in
            let now = Date()
            // Expire any in-flight entry older than 1500ms so lost acks never deadlock.
            state.inFlightDynamic.removeAll { now.timeIntervalSince($0.sentAt) > 1.5 }
            let rtt = state.lastMeasuredRTTMs ?? sessionRTT
            let maxInFlight = RemoteEngine.maxInFlightDynamic(forRTTMs: rtt)
            if state.inFlightDynamic.count >= maxInFlight {
                state.windowFullSkips += 1
                return nil
            }
            let id = state.nextFrameId
            state.nextFrameId &+= 1
            if state.nextFrameId == 0 { state.nextFrameId = 1 }
            state.inFlightDynamic.append((id: id, sentAt: now))
            return id
        }
    }

    func allocateCrispFrameId() -> UInt32 {
        lock.withLock { state in
            let id = state.nextFrameId
            state.nextFrameId &+= 1
            if state.nextFrameId == 0 { state.nextFrameId = 1 }
            return id
        }
    }

    func recordDynamicSent(
        frameId: UInt32,
        bytes: Int,
        accepted: Bool,
        codec: String,
        encodeMs: Double?,
        markBaseInitialized: Bool = true
    ) -> UInt64 {
        lock.withLock { state in
            if !accepted {
                state.inFlightDynamic.removeAll { $0.id == frameId }
                state.genuineSendDrops += 1
                return state.crispScheduledToken
            }
            if markBaseInitialized {
                state.hasSentInitialBaseFrame = true
            }
            // Full-screen video or full-screen JPEG replaces the crisp Retina layer until motion settles.
            state.hasActiveCrispScreen = false
            state.activeCodec = codec
            if let encodeMs {
                if let prev = state.lastEncodeMs {
                    state.lastEncodeMs = ((prev * 0.7 + encodeMs * 0.3) * 10.0).rounded() / 10.0
                } else {
                    state.lastEncodeMs = (encodeMs * 10.0).rounded() / 10.0
                }
            }
            state.lastFrameBytes = bytes
            state.windowFrameCount += 1
            state.windowByteCount += bytes
            state.needsCrisp = true
            state.crispScheduledToken &+= 1
            return state.crispScheduledToken
        }
    }

    /// Records a zero-blur lossless micro-dirty PNG patch (`frameType = 4, encoding = 2`)
    /// without clearing `hasActiveCrispScreen` or scheduling a redundant full-viewport crisp tile!
    /// If `overwrotePendingCrisp` is true (congestion dropped an earlier unsent micro-patch), flags
    /// `needsFullCrispRecovery = true` and returns a recovery token so a full current-viewport crisp tile
    /// heals any missed sub-region once the queue settles.
    @discardableResult
    func recordMicroDirtyPatchSent(
        frameId: UInt32,
        bytes: Int,
        accepted: Bool,
        queuedInPendingCrisp: Bool = false,
        overwrotePendingCrisp: Bool = false,
        encodeMs: Double?
    ) -> UInt64? {
        lock.withLock { state in
            if !accepted {
                state.inFlightDynamic.removeAll { $0.id == frameId }
                if state.pendingMicroDirtyFrameId == frameId {
                    state.pendingMicroDirtyFrameId = nil
                }
                state.genuineSendDrops += 1
                state.needsFullCrispRecovery = true
                state.needsCrisp = true
                state.crispScheduledToken &+= 1
                return state.crispScheduledToken
            }
            if overwrotePendingCrisp, let evictedId = state.pendingMicroDirtyFrameId {
                state.inFlightDynamic.removeAll { $0.id == evictedId }
                state.pendingMicroDirtyFrameId = nil
            }
            if queuedInPendingCrisp || overwrotePendingCrisp {
                state.pendingMicroDirtyFrameId = frameId
            }
            state.hasSentInitialBaseFrame = true
            state.hasActiveCrispScreen = true
            state.lastFrameBytes = bytes
            if let encodeMs {
                if let prev = state.lastEncodeMs {
                    state.lastEncodeMs = ((prev * 0.7 + encodeMs * 0.3) * 10.0).rounded() / 10.0
                } else {
                    state.lastEncodeMs = (encodeMs * 10.0).rounded() / 10.0
                }
            }
            state.windowFrameCount += 1
            state.windowByteCount += bytes
            if overwrotePendingCrisp {
                state.needsFullCrispRecovery = true
                state.needsCrisp = true
                state.crispScheduledToken &+= 1
                return state.crispScheduledToken
            }
            // Keep `needsCrisp` armed if a prior overwritten micro-patch is still waiting for full crisp recovery!
            if state.needsFullCrispRecovery {
                state.needsCrisp = true
                state.crispScheduledToken &+= 1
                return state.crispScheduledToken
            }
            state.needsCrisp = false
            return nil
        }
    }

    func recordCrispSent(
        bytes: Int,
        crispMs: Double?,
        clearedFullRecovery: Bool = true,
        overwrotePendingCrisp: Bool = false
    ) {
        lock.withLock { state in
            if overwrotePendingCrisp, let evictedId = state.pendingMicroDirtyFrameId {
                state.inFlightDynamic.removeAll { $0.id == evictedId }
                state.pendingMicroDirtyFrameId = nil
            } else if clearedFullRecovery {
                state.pendingMicroDirtyFrameId = nil
            }
            state.lastCrispBytes = bytes
            if let crispMs {
                state.lastCrispMs = (crispMs * 10.0).rounded() / 10.0
            }
            state.windowFrameCount += 1
            state.windowByteCount += bytes
            state.hasActiveCrispScreen = true
            if clearedFullRecovery {
                state.needsFullCrispRecovery = false
                state.needsCrisp = false
            } else {
                state.needsFullCrispRecovery = true
                state.needsCrisp = true
            }
        }
    }

    func handleAck(frameId: UInt32) {
        let now = Date()
        lock.withLock { state in
            if state.pendingMicroDirtyFrameId == frameId {
                state.pendingMicroDirtyFrameId = nil
            }
            if let idx = state.inFlightDynamic.firstIndex(where: { $0.id == frameId }) {
                let sentAt = state.inFlightDynamic.remove(at: idx).sentAt
                let rtt = max(0.5, now.timeIntervalSince(sentAt) * 1000.0)
                if let prev = state.lastMeasuredRTTMs {
                    state.lastMeasuredRTTMs = prev * 0.7 + rtt * 0.3
                } else {
                    state.lastMeasuredRTTMs = rtt
                }
                session.recordRTT(ms: state.lastMeasuredRTTMs ?? rtt)
            }
        }
    }

    func recordPingRTT(ms: Double) {
        lock.withLock { state in
            if let prev = state.lastMeasuredRTTMs {
                state.lastMeasuredRTTMs = prev * 0.7 + ms * 0.3
            } else {
                state.lastMeasuredRTTMs = ms
            }
        }
        session.recordRTT(ms: ms)
    }

    func sampleStats() -> MetricsSnapshot {
        let now = Date()
        let droppedSocket = session.droppedDynamicFrames
        let queueSaturated = session.isOutboundQueueSaturated
        let sessionRTT = session.lastRTTMs
        return lock.withLock { state in
            let elapsed = now.timeIntervalSince(state.windowStartedAt)
            if elapsed >= 0.5 && state.windowFrameCount > 0 {
                let fps = (Double(state.windowFrameCount) / elapsed * 10.0).rounded() / 10.0
                let kbps = Int((Double(state.windowByteCount * 8) / elapsed / 1000.0).rounded())
                state.lastMeasuredFPS = fps
                state.lastMeasuredBitrateKbps = kbps
                state.hasMeasuredWindow = true
                state.windowStartedAt = now
                state.windowFrameCount = 0
                state.windowByteCount = 0
            } else if elapsed >= 2.0 && state.hasMeasuredWindow {
                // Static screen with 0 new frames in the window
                state.lastMeasuredFPS = 0.0
                state.lastMeasuredBitrateKbps = 0
                state.windowStartedAt = now
                state.windowFrameCount = 0
                state.windowByteCount = 0
            }

            let bestRTT = state.lastMeasuredRTTMs ?? sessionRTT
            // Feed ONLY genuine outbound congestion drops (never window-full pacing skips!) into AIMD bitrate control.
            let totalGenuineDrops = state.genuineSendDrops + droppedSocket
            let adaptiveElapsed = now.timeIntervalSince(state.lastAdaptiveUpdateAt)
            if adaptiveElapsed >= 0.5 {
                let deltaDrops = (totalGenuineDrops >= state.lastAdaptiveDropSnapshot)
                    ? (totalGenuineDrops - state.lastAdaptiveDropSnapshot)
                    : 0
                state.lastAdaptiveDropSnapshot = totalGenuineDrops
                state.lastAdaptiveUpdateAt = now
                state.adaptiveLink.update(
                    droppedFrames: deltaDrops,
                    queueSaturated: queueSaturated,
                    rttMs: bestRTT,
                    elapsedSeconds: adaptiveElapsed
                )
            }
            return MetricsSnapshot(
                fps: state.lastMeasuredFPS,
                rttMs: bestRTT.map { Int($0.rounded()) },
                bitrateKbps: state.lastMeasuredBitrateKbps,
                lastFrameBytes: state.lastFrameBytes,
                lastCrispBytes: state.lastCrispBytes,
                droppedFrames: totalGenuineDrops,
                transport: session.wireTransport,
                qualityMode: state.qualityMode,
                codec: state.activeCodec,
                encodeMs: state.lastEncodeMs,
                crispMs: state.lastCrispMs
            )
        }
    }
}

/// Public `@MainActor` ObservableObject facade powering both the macOS Menu Bar UI and headless CLI mode.
@MainActor
public final class RemoteEngine: ObservableObject {
    // MARK: - Published UI State

    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var statusMessage: String = HostLanguage.text("未启动", "Stopped")
    @Published public private(set) var lastError: String? = nil
    @Published public private(set) var port: UInt16
    @Published public private(set) var pairingToken: String
    @Published public private(set) var network: NetworkSnapshot
    @Published public private(set) var permissions: PermissionsSnapshot
    @Published public private(set) var displays: [DisplayInfo] = []
    @Published public private(set) var windows: [WindowInfo] = []
    @Published public private(set) var activeTarget: ActiveTarget = ActiveTarget(type: .display, id: 1)
    @Published public private(set) var connectedClients: [ConnectedClientInfo] = []
    @Published public private(set) var isKeepAwakeEnabled: Bool = true
    @Published public private(set) var isSleepPreventionActive: Bool = false
    @Published public private(set) var qualityMode: QualityMode = .auto
    @Published public private(set) var activeStreamEngine: String = "VideoToolbox HEVC + Retina PNG"
    @Published public private(set) var lastEncodeMs: Double? = nil
    @Published public private(set) var lastCrispMs: Double? = nil
    @Published public private(set) var isVirtualDisplayActive: Bool = false
    @Published public private(set) var isPiPModeActive: Bool = false
    @Published public private(set) var isAudioEnabled: Bool = false
    @Published public private(set) var isPrivacyModeEnabled: Bool = false

    public let isMockMode: Bool
    public let authStore: AuthStore

    // MARK: - Modular Components

    private let server: WebSocketServer
    private let captureSource: any CaptureSource
    private let frameEncoder: any FrameEncoder
    private let inputHandler: any InputHandler
    private let sleepPreventer: SleepPreventer
    private let virtualDisplayManager = VirtualDisplayManager()
    private let audioEncoder = AudioEncoder()
    private let audioMuter: MacAudioMuter
    private let privacyCurtain: PrivacyCurtainController
    private let fileDropReceiver: FileDropReceiver
    private let audioFrameCounter = OSAllocatedUnfairLock<UInt32>(initialState: 0)
    private let clipboardImageCounter = OSAllocatedUnfairLock<UInt32>(initialState: 0)

    private let encodeQueue = DispatchQueue(label: "com.sunwujie.justremote.encode", qos: .userInteractive)
    /// Dedicated crisp-tile queue decoupled from 60fps video encoding and network ping/pong so LAN RTT stays <10ms!
    private let crispQueue = DispatchQueue(label: "com.sunwujie.justremote.crisp", qos: .userInitiated)
    private let trackersLock = OSAllocatedUnfairLock(initialState: [UUID: ClientStreamTracker]())
    private let snapshotLock: OSAllocatedUnfairLock<SharedEngineSnapshot>
    private let lastBoundsSyncLock = OSAllocatedUnfairLock(initialState: Date.distantPast)
    private let lastCursorNormLock = OSAllocatedUnfairLock(initialState: CGPoint(x: 0.5, y: 0.5))
    private var statsTask: Task<Void, Never>?
    private var networkRefreshTask: Task<Void, Never>?
    private var cursorSyncTask: Task<Void, Never>?
    private var clipboardWatcherTask: Task<Void, Never>?
    private var clipboardSyncEvaluator = ClipboardSyncEvaluator()
    private struct OfferedClipboardFile: Sendable {
        let id: String
        let url: URL
        let fileName: String
        let totalBytes: Int
    }
    private var offeredClipboardFiles: [String: OfferedClipboardFile] = [:]
    private var offeredClipboardFileOrder: [String] = []
    private var activeFileFetchTasks: [UUID: Task<Void, Never>] = [:]
    private var screenLockObservers: [NSObjectProtocol] = []
    private var wakeObserver: NSObjectProtocol?
    private var listenerRecoveryTask: Task<Void, Never>?
    private var lastBroadcastScreenLocked: Bool? = nil
    /// Monotonic actor-reentrancy guards ensuring stale disconnect/resize tasks never stomp a live reconnect or stopped host.
    private var lifecycleGeneration: UInt64 = 0
    private var virtualDisplayGeneration: UInt64 = 0

    private struct SharedEngineSnapshot: Sendable {
        var hostName: String
        var lanUrl: String?
        var bonjourUrl: String?
        var tsUrl: String?
        var macAddress: String?
        var tailscaleIP: String?
        var tailscaleRelay: String
        var tailscaleRelayRegion: String
        var peerRelays: [String: TailscalePeerLink]
        var mockMode: Bool
        var keepAwake: Bool
        var audioEnabled: Bool
        var privacyModeEnabled: Bool
        var displays: [DisplayInfo]
        var windows: [WindowInfo]
        var activeTarget: ActiveTarget
        var qualityMode: QualityMode
        var permissions: PermissionsSnapshot
    }

    public init(
        port: UInt16 = JustRemoteProtocol.defaultPort,
        mockMode: Bool = false,
        tokenOverride: String? = nil,
        authStore: AuthStore? = nil,
        captureSource: (any CaptureSource)? = nil,
        frameEncoder: (any FrameEncoder)? = nil,
        inputHandler: (any InputHandler)? = nil,
        pingIntervalSeconds: TimeInterval = 8.0,
        idleTimeoutSeconds: TimeInterval = 22.0,
        authTimeoutSeconds: TimeInterval = 5.0,
        allowLegacyPlaintextAuth: Bool = false,
        fileDropDestination: URL? = nil,
        rateLimiter: AuthRateLimiter = AuthRateLimiter()
    ) {
        self.isMockMode = mockMode
        self.port = port

        let resolvedAuth: AuthStore
        if let authStore {
            resolvedAuth = authStore
        } else if mockMode {
            resolvedAuth = AuthStore.ephemeral(token: tokenOverride)
        } else {
            resolvedAuth = AuthStore()
        }
        if let tokenOverride, !tokenOverride.isEmpty {
            resolvedAuth.setOverrideToken(tokenOverride)
        }
        self.authStore = resolvedAuth
        self.pairingToken = resolvedAuth.currentToken

        let hostName = mockMode
            ? "MacBook Pro"
            : (Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
        let initialNetwork = NetworkSnapshot(hostName: hostName, port: port, lanIP: nil, tailscaleIP: nil)
        self.network = initialNetwork

        let initialPerms = Self.checkSystemPermissions()
        self.permissions = initialPerms

        self.server = WebSocketServer(
            configuration: WebSocketServer.Configuration(
                port: port,
                hostName: hostName,
                appVersion: JustRemoteProtocol.appVersion,
                pingIntervalSeconds: pingIntervalSeconds,
                idleTimeoutSeconds: idleTimeoutSeconds,
                authTimeoutSeconds: authTimeoutSeconds,
                advertiseBonjour: !mockMode,
                allowLegacyPlaintextAuth: allowLegacyPlaintextAuth
            ),
            authStore: resolvedAuth,
            rateLimiter: rateLimiter
        )

        if let captureSource {
            self.captureSource = captureSource
        } else if mockMode {
            self.captureSource = MockCaptureProvider()
        } else {
            self.captureSource = ScreenCaptureKitProvider()
        }

        self.frameEncoder = frameEncoder ?? ImageIOFrameEncoder()
        self.inputHandler = inputHandler ?? InputInjector(isDryRun: mockMode)
        self.sleepPreventer = SleepPreventer()
        self.audioMuter = MacAudioMuter(isDryRun: mockMode)
        self.privacyCurtain = PrivacyCurtainController(isDryRun: mockMode)
        self.fileDropReceiver = FileDropReceiver(
            destinationDirectory: fileDropDestination ?? FileDropReceiver.defaultDownloadsDirectory(),
            isDryRun: mockMode
        )

        let effectivePerms = mockMode ? PermissionsSnapshot(screenRecording: true, accessibility: true) : initialPerms
        self.snapshotLock = OSAllocatedUnfairLock(initialState: SharedEngineSnapshot(
            hostName: hostName,
            lanUrl: nil,
            bonjourUrl: mockMode ? nil : NetworkDiscovery.resolveBonjourHostName().map { "http://\($0):\(port)" },
            tsUrl: nil,
            macAddress: nil,
            tailscaleIP: nil,
            tailscaleRelay: "unavailable",
            tailscaleRelayRegion: "",
            peerRelays: [:],
            mockMode: mockMode,
            keepAwake: true,
            audioEnabled: false,
            privacyModeEnabled: false,
            displays: [],
            windows: [],
            activeTarget: ActiveTarget(type: .display, id: 1),
            qualityMode: .auto,
            permissions: effectivePerms
        ))

        wireCallbacks()
    }

    // MARK: - Computed Properties for SwiftUI

    public var statusSummary: String {
        if !isRunning {
            return isPaused ? HostLanguage.text("已暂停", "Paused") : HostLanguage.text("未启动", "Stopped")
        }
        if connectedClients.isEmpty {
            return HostLanguage.text("等待连接", "Ready")
        }
        return HostLanguage.text("已连接 \(connectedClients.count) 台", "\(connectedClients.count) Connected")
    }

    public var activeTargetLabel: String {
        switch activeTarget.type {
        case .display:
            if let display = displays.first(where: { $0.id == activeTarget.id }) {
                return HostNotice.displayName(display.name, isChinese: HostLanguage.isChinese())
            }
            return HostLanguage.text("显示器 #\(activeTarget.id)", "Display #\(activeTarget.id)")
        case .window:
            if let win = windows.first(where: { $0.id == activeTarget.id }) {
                if win.title.lowercased().hasPrefix(win.appName.lowercased()) {
                    return win.title
                }
                return "\(win.appName) · \(win.title)"
            }
            return HostLanguage.text("窗口 #\(activeTarget.id)", "Window #\(activeTarget.id)")
        }
    }

    public func pairingURL(mode: PairingURLMode) -> URL? {
        let activePort = port > 0 ? port : JustRemoteProtocol.defaultPort
        let tsActive = !network.tailscaleStatus.installed || network.tailscaleStatus.running
        let tsAddr = tsActive ? (network.tailscaleIP ?? network.tailscaleStatus.selfIPv4) : nil
        return authStore.pairingURL(
            mode: mode,
            port: activePort,
            lanIP: network.lanIP,
            tailscaleAddress: tsAddr,
            bonjourOrigin: network.bonjourURLString,
            macAddress: network.lanMACAddress,
            hostName: network.hostName
        )
    }

    // MARK: - Lifecycle

    public func start() async throws {
        guard !isRunning else { return }
        lastError = nil
        refreshPermissions()

        do {
            let boundPort = try await server.start()
            self.port = boundPort
            self.isRunning = true
            self.isPaused = false
            self.statusMessage = HostLanguage.text("等待连接", "Ready")

            await refreshNetwork()

            // Refresh display/window catalog immediately (even before a client connects).
            await refreshTargets()

            startBackgroundLoops()
            startScreenLockObservers()
            startWakeObserver()
        } catch {
            self.lastError = error.localizedDescription
            self.isRunning = false
            self.statusMessage = HostLanguage.text("启动失败", "Failed to start")
            throw error
        }
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        virtualDisplayGeneration &+= 1
        statsTask?.cancel()
        statsTask = nil
        networkRefreshTask?.cancel()
        networkRefreshTask = nil
        cursorSyncTask?.cancel()
        cursorSyncTask = nil
        stopClipboardWatcher()
        stopScreenLockObservers()
        stopWakeObserver()
        listenerRecoveryTask?.cancel()
        listenerRecoveryTask = nil
        fileDropReceiver.cancelAll()

        await disablePrivacyAndAudioSafely()
        await captureSource.stop()
        disableVirtualDisplayIfActive()
        server.stop()
        let oldTrackers = trackersLock.withLock { state -> [ClientStreamTracker] in
            let list = Array(state.values)
            state.removeAll()
            return list
        }
        for t in oldTrackers { t.shutdown() }
        inputHandler.releaseAllInputs()
        sleepPreventer.deactivate()

        self.isSleepPreventionActive = false
        self.isPiPModeActive = false
        self.connectedClients = []
        self.lastEncodeMs = nil
        self.lastCrispMs = nil
        self.isRunning = false
        self.isPaused = true
        self.statusMessage = HostLanguage.text("已暂停", "Paused")
    }

    public func pause() async {
        await stop()
    }

    public func resume() async throws {
        try await start()
    }

    public func toggleRunning() async {
        if isRunning {
            await stop()
        } else {
            do {
                try await start()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    // MARK: - Auth & Permissions

    @discardableResult
    public func regenerateToken() -> String {
        let fresh = authStore.regenerate()
        self.pairingToken = fresh
        server.disconnectAllClients(reason: "Pairing token regenerated")
        return fresh
    }

    public static func checkSystemPermissions() -> PermissionsSnapshot {
        let screen = CGPreflightScreenCaptureAccess()
        let ax = AXIsProcessTrusted()
        return PermissionsSnapshot(screenRecording: screen, accessibility: ax)
    }

    public func refreshPermissions() {
        let current = Self.checkSystemPermissions()
        self.permissions = current
        syncSharedSnapshot()
    }

    public func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
        refreshPermissions()
    }

    public func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Network, Targets & Keep-Awake

    public func refreshNetwork() async {
        let activePort = port > 0 ? port : JustRemoteProtocol.defaultPort
        let discovered = await NetworkDiscovery.discover(port: activePort, includeTailscaleCLI: !isMockMode)
        if isMockMode {
            // In --mock mode, never expose personal Mac hostnames or Bonjour .local domains.
            self.network = NetworkSnapshot(
                hostName: "MacBook Pro",
                bonjourHostName: nil,
                port: discovered.port,
                lanIP: discovered.lanIP,
                lanMACAddress: discovered.lanMACAddress,
                allLANIPs: discovered.allLANIPs,
                tailscaleIP: discovered.tailscaleIP,
                tailscaleStatus: discovered.tailscaleStatus
            )
        } else {
            self.network = discovered
        }
        syncSharedSnapshot()
    }

    public func refreshTargets() async {
        do {
            let catalog = try await captureSource.refreshTargets()
            applyCatalog(catalog, broadcast: !connectedClients.isEmpty)
        } catch {
            if !isMockMode {
                // Screen Recording permission might not yet be granted; fail gracefully without crashing UI.
                self.lastError = HostNotice.waitingForPermission.rawValue
            }
        }
    }

    public func selectTarget(_ target: ActiveTarget) async {
        do {
            let catalog = try await captureSource.selectTarget(target)
            let trackers = trackersLock.withLock { Array($0.values) }
            for tracker in trackers { tracker.resetForTargetSwitch() }
            applyCatalog(catalog, broadcast: true)
            if let latest = captureSource.latestFrame() {
                emitImmediateFrameAndCrisp(latest)
            }
        } catch {
            self.lastError = HostNotice.switchFailed.rawValue + "：\(error.localizedDescription)"
        }
    }

    public func setKeepAwakeEnabled(_ enabled: Bool) {
        self.isKeepAwakeEnabled = enabled
        updateSleepPreventionState()
        syncSharedSnapshot()
    }

    /// Cleanly disconnects a single connected remote client by ID (used by macOS MenuBar UI).
    @discardableResult
    public func disconnectClient(id: UUID) -> Bool {
        server.disconnectClient(id: id, reason: "Disconnected by host")
    }

    /// Public host-side toggle for System Audio forwarding + optional Mac speaker mute (strictly restores prior mute state on disable).
    public func setAudioEnabled(_ enabled: Bool, muteMac: Bool = true) async {
        self.isAudioEnabled = enabled
        if enabled {
            audioEncoder.reset()
            if muteMac {
                audioMuter.muteIfNeeded()
            } else {
                audioMuter.restoreIfNeeded()
            }
            await captureSource.setAudioEnabled(true)
        } else {
            await captureSource.setAudioEnabled(false)
            audioMuter.restoreIfNeeded()
            audioEncoder.reset()
        }
        syncSharedSnapshot()
    }

    /// Public host-side toggle for Fail-Safe Privacy Curtain Mode (also wired to `@macos-ui`'s 1-click `关闭隐私模式` button).
    /// Broadcasts `{"type":"privacyState","enabled":...,"reason":"remote"|"localOverride"}` to all connected clients.
    public func setPrivacyModeEnabled(_ enabled: Bool, reason: String = "localOverride") async {
        if enabled {
            let ids = privacyCurtain.enable()
            await captureSource.setExcludedWindowIDs(Set(ids))
            self.isPrivacyModeEnabled = true
        } else {
            privacyCurtain.disable()
            await captureSource.setExcludedWindowIDs([])
            self.isPrivacyModeEnabled = false
        }
        syncSharedSnapshot()
        broadcastPrivacyState(enabled: isPrivacyModeEnabled, reason: reason)
    }

    /// Triggers a simulated local Mac emergency unlock (for automated tests in `--mock` mode).
    public func triggerLocalPrivacyEmergencyUnlock() {
        privacyCurtain.simulateLocalEmergencyUnlock()
    }

    private func broadcastPrivacyState(enabled: Bool, reason: String) {
        let stateMsg = PrivacyStateMessage(enabled: enabled, reason: reason)
        if let text = encodeJSONString(stateMsg) {
            server.broadcastText(text)
        }
    }

    private func disablePrivacyAndAudioSafely() async {
        if isPrivacyModeEnabled || privacyCurtain.isEnabled {
            privacyCurtain.disable()
            await captureSource.setExcludedWindowIDs([])
            self.isPrivacyModeEnabled = false
        }
        if isAudioEnabled || audioMuter.isMutedByEngine {
            await captureSource.setAudioEnabled(false)
            audioMuter.restoreIfNeeded()
            audioEncoder.reset()
            self.isAudioEnabled = false
        }
        syncSharedSnapshot()
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        server.onInfoRequest = { [weak self] clientIP in
            guard let self else { return Data("{}".utf8) }
            let transport = NetworkDiscovery.classifyClientAddress(clientIP) == .tailscale ? "tailscale" : "lan"
            return self.makeHelloJSONData(transport: transport, includeType: false)
        }

        server.onClientConnected = { [weak self] session in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleClientConnected(session)
            }
        }

        server.onClientDisconnected = { [weak self] clientID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleClientDisconnected(clientID)
            }
        }

        server.onTextMessage = { [weak self] session, text in
            guard let self else { return }
            self.handleIncomingText(session: session, text: text)
        }

        server.onListenerFailed = { [weak self] errorDescription in
            Task { @MainActor [weak self] in
                self?.scheduleListenerRecovery(reason: errorDescription)
            }
        }

        captureSource.onFrame = { [weak self] frame in
            guard let self else { return }
            self.handleCapturedFrame(frame)
        }

        captureSource.onAudio = { [weak self] sampleBuffer in
            guard let self else { return }
            self.handleCapturedAudio(sampleBuffer)
        }

        captureSource.onStreamInterrupted = { [weak self] interruptedTarget, _ in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.handleStreamInterrupted(target: interruptedTarget)
            }
        }

        privacyCurtain.onCurtainWindowIDsChanged = { [weak self] newIDs in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isPrivacyModeEnabled else { return }
                await self.captureSource.setExcludedWindowIDs(Set(newIDs))
            }
        }

        privacyCurtain.onEmergencyUnlock = { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.captureSource.setExcludedWindowIDs([])
                self.isPrivacyModeEnabled = false
                self.syncSharedSnapshot()
                self.broadcastPrivacyState(enabled: false, reason: "localOverride")
                let notice = ActionResultMessage(
                    name: "setPrivacyMode",
                    ok: true,
                    message: HostNotice.privacyDisabled.rawValue,
                    keepAwake: self.isSleepPreventionActive,
                    audioEnabled: self.isAudioEnabled,
                    privacyModeEnabled: false
                )
                if let text = self.encodeJSONString(notice) {
                    self.server.broadcastText(text)
                }
            }
        }
    }

    /// Gracefully recovers when a captured window closes or an external display unplugs/sleeps.
    private func handleStreamInterrupted(target: ActiveTarget) async {
        guard isRunning, !connectedClients.isEmpty else { return }
        do {
            let catalog = try await captureSource.refreshTargets()
            let fallback: ActiveTarget
            if let mainDisplay = catalog.displays.first(where: \.isMain) ?? catalog.displays.first {
                fallback = ActiveTarget(type: .display, id: mainDisplay.id)
            } else {
                return
            }
            let recovered = try await captureSource.start(target: fallback)
            let trackers = trackersLock.withLock { Array($0.values) }
            for tracker in trackers { tracker.resetForTargetSwitch() }
            applyCatalog(recovered, broadcast: true)
            if let latest = captureSource.latestFrame() {
                emitImmediateFrameAndCrisp(latest)
            }
        } catch {
            self.lastError = HostNotice.streamInterrupted.rawValue + "：\(error.localizedDescription)"
        }
    }

    private func startBackgroundLoops() {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard !Task.isCancelled, let self else { break }
                self.publishPeriodicStats()
            }
        }

        networkRefreshTask?.cancel()
        networkRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard !Task.isCancelled, let self else { break }
                await self.refreshNetwork()
                self.refreshPermissions()
            }
        }

        cursorSyncTask?.cancel()
        cursorSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 65_000_000)
                guard !Task.isCancelled, let self else { break }
                self.pollAndPushSystemCursorIfNeeded()
            }
        }
    }

    private func pollAndPushSystemCursorIfNeeded() {
        let decoupledTrackers = trackersLock.withLock {
            Array($0.values).filter { $0.capabilities.decoupledCursor }
        }
        guard !decoupledTrackers.isEmpty else { return }

        let normPos = lastCursorNormLock.withLock { $0 }
        let shape: CursorShape
        if let mock = captureSource as? MockCaptureProvider {
            shape = mock.mockCursorShape(at: Double(normPos.x), ny: Double(normPos.y))
        } else {
            shape = SystemCursorDetector.currentShape()
        }

        let msg = CursorUpdateMessage(x: Double(normPos.x), y: Double(normPos.y), shape: shape, visible: true)
        for tracker in decoupledTrackers where tracker.shouldSendCursor(msg) {
            sendEncodable(msg, to: tracker.session)
        }
    }

    private func updateStreamCursorAndEngineSummary() async {
        let trackers = trackersLock.withLock { Array($0.values) }
        // Only toggle OS cursor visibility while clients are connected so `showsCursor = false`
        // persists across reconnects for decoupled-120Hz native iOS clients!
        if !trackers.isEmpty {
            let hideOSCursor = trackers.allSatisfy { $0.capabilities.decoupledCursor }
            await captureSource.setShowsCursor(!hideOSCursor)
        }

        if trackers.isEmpty || trackers.contains(where: { $0.capabilities.hevc }) {
            activeStreamEngine = "VideoToolbox HEVC + Retina PNG"
        } else {
            activeStreamEngine = "VideoToolbox H.264 + Retina PNG"
        }
    }

    private func handleClientConnected(_ session: WebSocketClientSession) async {
        lifecycleGeneration &+= 1
        let connectGen = lifecycleGeneration
        let snap = snapshotLock.withLock { $0 }
        let peerRelay = Self.resolvePeerTailscaleRelay(remoteIP: session.remoteIP, snapshot: snap)
        let tracker = ClientStreamTracker(session: session, initialQuality: qualityMode, tailscaleRelay: peerRelay.relay)
        trackersLock.withLock { $0[session.id] = tracker }

        let wasEmpty = connectedClients.isEmpty
        syncConnectedClientsList()
        updateSleepPreventionState()

        // Zero-UI Apple Magic: automatically wake an idle / screen-off Mac display when iPhone connects!
        if !isMockMode {
            _ = SleepPreventer.wakeDisplay()
        }

        // Ensure capture is started when the first client connects.
        if wasEmpty {
            startClipboardWatcherIfNeeded()
            do {
                let catalog = try await captureSource.start(target: activeTarget.id > 0 ? activeTarget : nil)
                guard lifecycleGeneration == connectGen else { return }
                applyCatalog(catalog, broadcast: false)
            } catch {
                let errMsg = ErrorMessage(code: "capture_failed", message: HostNotice.captureFailed.rawValue)
                sendEncodable(errMsg, to: session)
            }
        }

        // Send immediate `hello` handshake with full metadata & capabilities.
        let helloData = makeHelloJSONData(transport: session.wireTransport, remoteIP: session.remoteIP, includeType: true)
        if let helloStr = String(data: helloData, encoding: .utf8) {
            session.sendText(helloStr)
        }

        // Only push cached latest frame when joining an ALREADY-active live session (!wasEmpty).
        // When `wasEmpty`, wait for the freshly started capture stream to emit its first live frame
        // so reconnects NEVER flash a stale frame from a previous session.
        if !wasEmpty, let latest = captureSource.latestFrame() {
            sendDynamicFrame(latest, to: tracker)
            scheduleCrispTile(for: tracker, delayMs: 90, forced: true)
        }
    }

    private func handleClientDisconnected(_ clientID: UUID) async {
        let removed = trackersLock.withLock { $0.removeValue(forKey: clientID) }
        removed?.shutdown()
        fileDropReceiver.cancelTransfers(for: clientID)
        activeFileFetchTasks.removeValue(forKey: clientID)?.cancel()
        // Always release any held mouse buttons / modifier keys on disconnect so macOS never gets stuck!
        inputHandler.releaseAllInputs()
        syncConnectedClientsList()
        syncPiPModeState()
        updateSleepPreventionState()

        let disconnectGen = lifecycleGeneration
        if connectedClients.isEmpty {
            // Invalidate any in-flight virtual-display resize retry loops immediately!
            virtualDisplayGeneration &+= 1
        }
        await updateStreamCursorAndEngineSummary()

        // TRIPLE FAIL-SAFE with actor-reentrancy guard: Stop capture, tear down Privacy Curtain, restore Mac audio mute,
        // and destroy any adaptive virtual display when last client leaves — NEVER stomping a fast reconnect!
        guard lifecycleGeneration == disconnectGen, connectedClients.isEmpty else { return }
        lastEncodeMs = nil
        lastCrispMs = nil
        stopClipboardWatcher()
        await disablePrivacyAndAudioSafely()
        guard lifecycleGeneration == disconnectGen, connectedClients.isEmpty else { return }
        await captureSource.stop()
        guard lifecycleGeneration == disconnectGen, connectedClients.isEmpty else { return }
        disableVirtualDisplayIfActive()
    }

    private func disableVirtualDisplayIfActive() {
        if isMockMode {
            if let mock = captureSource as? MockCaptureProvider {
                _ = mock.setMockVirtualDisplay(enabled: false, logicalWidth: 0, logicalHeight: 0)
            }
        } else {
            virtualDisplayManager.disable()
        }
        isVirtualDisplayActive = false
    }

    private func syncConnectedClientsList() {
        let trackers = trackersLock.withLock { Array($0.values) }
        self.connectedClients = trackers
            .map { t in
                ConnectedClientInfo(
                    id: t.session.id,
                    remoteIP: t.session.remoteIP,
                    transport: t.session.transport,
                    connectedAt: t.session.connectedAt,
                    rttMs: t.session.lastRTTMs,
                    isEncrypted: t.session.isEncrypted
                )
            }
            .sorted { $0.connectedAt < $1.connectedAt }
        if isRunning {
            statusMessage = statusSummary
        }
    }

    private func syncPiPModeState() {
        let anyPiP = trackersLock.withLock { $0.values.contains(where: \.isPiPModeActive) }
        if isPiPModeActive != anyPiP {
            isPiPModeActive = anyPiP
        }
    }

    private func updateSleepPreventionState() {
        let shouldBeActive = isRunning && isKeepAwakeEnabled && !connectedClients.isEmpty
        if shouldBeActive {
            if !isMockMode {
                _ = sleepPreventer.activate()
            }
            self.isSleepPreventionActive = isMockMode ? true : sleepPreventer.isActive
        } else {
            sleepPreventer.deactivate()
            self.isSleepPreventionActive = false
        }
        syncSharedSnapshot()
    }

    private func applyCatalog(_ catalog: TargetCatalog, broadcast: Bool) {
        self.displays = catalog.displays
        self.windows = catalog.windows
        self.activeTarget = catalog.activeTarget
        self.inputHandler.updateTargetBounds(catalog.activeLogicalBounds)
        syncSharedSnapshot()

        if broadcast {
            let msg = TargetsUpdateMessage(
                displays: catalog.displays,
                windows: catalog.windows,
                activeTarget: catalog.activeTarget
            )
            if let text = encodeJSONString(msg) {
                server.broadcastText(text)
            }
        }
    }

    private func syncSharedSnapshot() {
        let relay: String
        let region: String
        if network.tailscaleStatus.running {
            switch network.tailscaleStatus.relayState {
            case .direct:
                relay = "direct"
                region = ""
            case .derp:
                relay = "derp"
                region = network.tailscaleStatus.homeDERP ?? ""
            case .unknown:
                relay = "unknown"
                region = network.tailscaleStatus.homeDERP ?? ""
            }
        } else if network.tailscaleIP != nil {
            relay = "unknown"
            region = ""
        } else {
            relay = "unavailable"
            region = ""
        }

        let effectivePerms = isMockMode ? PermissionsSnapshot(screenRecording: true, accessibility: true) : permissions
        let snap = SharedEngineSnapshot(
            hostName: network.hostName,
            lanUrl: network.lanURLString,
            bonjourUrl: network.bonjourURLString,
            tsUrl: network.tailscaleURLString,
            macAddress: network.lanMACAddress,
            tailscaleIP: network.tailscaleIP ?? (network.tailscaleStatus.running ? network.tailscaleStatus.selfIPv4 : nil),
            tailscaleRelay: relay,
            tailscaleRelayRegion: region,
            peerRelays: network.tailscaleStatus.peerRelays,
            mockMode: isMockMode,
            keepAwake: isKeepAwakeEnabled && (isSleepPreventionActive || connectedClients.isEmpty),
            audioEnabled: isAudioEnabled,
            privacyModeEnabled: isPrivacyModeEnabled,
            displays: displays,
            windows: windows,
            activeTarget: activeTarget,
            qualityMode: qualityMode,
            permissions: effectivePerms
        )
        snapshotLock.withLock { $0 = snap }
    }

    /// Reads live macOS screen lock state via public `CGSessionCopyCurrentDictionary()` (`CGSSessionScreenIsLocked`).
    public nonisolated static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
            return locked
        }
        if let num = dict["CGSSessionScreenIsLocked"] as? NSNumber {
            return num.boolValue
        }
        return false
    }

    private func startScreenLockObservers() {
        stopScreenLockObservers()
        guard !isMockMode else { return }
        lastBroadcastScreenLocked = Self.isScreenLocked()
        let center = DistributedNotificationCenter.default()
        let lockedObserver = center.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenLockStateChanged(locked: true)
            }
        }
        let unlockedObserver = center.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenLockStateChanged(locked: false)
            }
        }
        screenLockObservers = [lockedObserver, unlockedObserver]
    }

    private func stopScreenLockObservers() {
        guard !screenLockObservers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        for observer in screenLockObservers {
            center.removeObserver(observer)
        }
        screenLockObservers.removeAll()
        lastBroadcastScreenLocked = nil
    }

    private func handleScreenLockStateChanged(locked: Bool) {
        guard isRunning, lastBroadcastScreenLocked != locked else { return }
        lastBroadcastScreenLocked = locked
        if let text = encodeJSONString(ScreenLockStateMessage(locked: locked)) {
            server.broadcastText(text)
        }
    }

    private func startWakeObserver() {
        stopWakeObserver()
        guard !isMockMode else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleSystemDidWake()
            }
        }
    }

    private func stopWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    private func handleSystemDidWake() async {
        guard isRunning else { return }
        if !server.isRunning {
            scheduleListenerRecovery(reason: "macOS wake")
        }
        await refreshNetwork()
        handleScreenLockStateChanged(locked: Self.isScreenLocked())
    }

    private func scheduleListenerRecovery(reason: String) {
        guard isRunning, listenerRecoveryTask == nil else { return }
        let generation = lifecycleGeneration
        listenerRecoveryTask = Task { @MainActor [weak self] in
            defer { self?.listenerRecoveryTask = nil }
            let delaysMs: [UInt64] = [300, 1000, 2500, 5000]
            for delay in delaysMs {
                guard !Task.isCancelled,
                      let self,
                      self.isRunning,
                      self.lifecycleGeneration == generation else {
                    return
                }
                if self.server.isRunning { return }
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled,
                      self.isRunning,
                      self.lifecycleGeneration == generation,
                      !self.server.isRunning else {
                    return
                }
                do {
                    let boundPort = try await self.server.start()
                    self.port = boundPort
                    self.lastError = nil
                    await self.refreshNetwork()
                    return
                } catch {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    /// Reads live macOS global trackpad preferences (`com.apple.swipescrolldirection` & `TrackpadThreeFingerDrag`)
    /// so iPhone Duo automatically mirrors the Mac's exact scrolling & trackpad behavior with zero manual setup.
    public nonisolated static func readMacSystemTrackpadPreferences() -> (naturalScroll: Bool, threeFingerDrag: Bool) {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let naturalScroll: Bool
        if let raw = CFPreferencesCopyAppValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication) as? Bool {
            naturalScroll = raw
        } else if let domain = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain),
                  let raw = domain["com.apple.swipescrolldirection"] as? Bool {
            naturalScroll = raw
        } else {
            naturalScroll = true
        }

        let btDomain = "com.apple.driver.AppleBluetoothMultitouch.trackpad" as CFString
        let builtInDomain = "com.apple.AppleMultitouchTrackpad" as CFString
        CFPreferencesAppSynchronize(builtInDomain)
        CFPreferencesAppSynchronize(btDomain)
        let builtInDrag = (CFPreferencesCopyAppValue("TrackpadThreeFingerDrag" as CFString, builtInDomain) as? Bool) ?? false
        let btDrag = (CFPreferencesCopyAppValue("TrackpadThreeFingerDrag" as CFString, btDomain) as? Bool) ?? false
        return (naturalScroll, builtInDrag || btDrag)
    }

    private nonisolated static func resolvePeerTailscaleRelay(
        remoteIP: String?,
        snapshot: SharedEngineSnapshot
    ) -> (relay: String, region: String) {
        if let remoteIP, !remoteIP.isEmpty {
            let normalized = NetworkDiscovery.normalizeIPAddress(remoteIP)
            if let peer = snapshot.peerRelays[normalized] {
                if peer.isDirect {
                    return ("direct", "")
                }
                return ("derp", peer.relay ?? snapshot.tailscaleRelayRegion)
            }
        }
        return (snapshot.tailscaleRelay, snapshot.tailscaleRelayRegion)
    }

    nonisolated private func makeHelloJSONData(transport: String, remoteIP: String? = nil, includeType: Bool) -> Data {
        let snap = snapshotLock.withLock { $0 }
        let peerRelay = Self.resolvePeerTailscaleRelay(remoteIP: remoteIP, snapshot: snap)
        let sysPrefs = Self.readMacSystemTrackpadPreferences()
        let payload = HelloPayload(
            includeType: includeType,
            protocolVersion: JustRemoteProtocol.version,
            hostName: snap.hostName,
            lanUrl: snap.lanUrl,
            bonjourUrl: snap.bonjourUrl,
            tsUrl: snap.tsUrl,
            macAddress: snap.macAddress,
            tailscaleIP: snap.tailscaleIP,
            tailscaleRelay: peerRelay.relay,
            tailscaleRelayRegion: peerRelay.region,
            transport: transport,
            mockMode: snap.mockMode,
            displays: snap.displays,
            windows: snap.windows,
            activeTarget: snap.activeTarget,
            qualityMode: snap.qualityMode,
            permissions: snap.permissions,
            capabilities: ServerCapabilities(),
            keepAwake: snap.keepAwake,
            audioEnabled: snap.audioEnabled,
            privacyModeEnabled: snap.privacyModeEnabled,
            macNaturalScroll: sysPrefs.naturalScroll,
            macThreeFingerDrag: sysPrefs.threeFingerDrag,
            screenLocked: snap.mockMode ? false : Self.isScreenLocked()
        )
        return (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
    }

    // MARK: - Frame Streaming & Viewport Crisp-Up Pipeline

    nonisolated private func handleCapturedAudio(_ sampleBuffer: CMSampleBuffer) {
        let trackers = trackersLock.withLock { Array($0.values) }
        guard !trackers.isEmpty else { return }

        let adtsPackets = audioEncoder.encode(sampleBuffer: sampleBuffer)
        guard !adtsPackets.isEmpty else { return }
        let tsMs = UInt64(Date().timeIntervalSince1970 * 1000)

        for adts in adtsPackets {
            let fid = audioFrameCounter.withLock { val -> UInt32 in
                val &+= 1
                if val == 0 { val = 1 }
                return val
            }
            let jrPacket = AudioEncoder.packAudioFrame(adtsData: adts, frameId: fid, timestampMs: tsMs)
            for tracker in trackers {
                tracker.session.sendBinary(jrPacket, priority: .audio)
            }
        }
    }

    nonisolated private func handleCapturedFrame(_ frame: CapturedFrame) {
        if frame.logicalBounds.width > 0 && frame.logicalBounds.height > 0 {
            inputHandler.updateTargetBounds(frame.logicalBounds)
        }
        let trackers = trackersLock.withLock { Array($0.values) }
        guard !trackers.isEmpty else { return }

        for tracker in trackers {
            sendDynamicFrame(frame, to: tracker)
        }
    }

    nonisolated private func syncWindowBoundsIfNeeded(throttled: Bool) {
        let target = snapshotLock.withLock { $0.activeTarget }
        guard target.type == .window else { return }
        if throttled {
            let shouldSync = lastBoundsSyncLock.withLock { last -> Bool in
                let now = Date()
                guard now.timeIntervalSince(last) >= 0.12 else { return false }
                last = now
                return true
            }
            guard shouldSync else { return }
        }
        if let liveBounds = captureSource.syncLiveBounds(for: target) {
            inputHandler.updateTargetBounds(liveBounds)
        }
    }

    nonisolated private func emitImmediateFrameAndCrisp(_ frame: CapturedFrame) {
        let trackers = trackersLock.withLock { Array($0.values) }
        for tracker in trackers {
            sendDynamicFrame(frame, to: tracker)
            scheduleCrispTile(for: tracker, delayMs: 80, forced: true)
        }
    }

    /// Selects orientation-agnostic hardware video resolution, bitrate, and quality across LAN, Tailscale Direct P2P, and Tailscale DERP.
    /// `maxLongEdge = 2880` on LAN preserves exact 1:1 native 2× Retina pixels in BOTH Landscape (`2880×2028`) and Portrait (`2028×2880`)!
    public nonisolated static func videoEncodingProfile(
        quality: QualityMode,
        isTailscale: Bool,
        tailscaleRelay: String
    ) -> (maxLongEdge: Int, bitrateBps: Int, quality: Double) {
        if !isTailscale {
            switch quality {
            case .crisp: return (2880, 20_000_000, 0.88)
            case .auto: return (2880, 16_000_000, 0.85)
            }
        }
        if tailscaleRelay == "direct" {
            switch quality {
            case .crisp: return (1920, 10_000_000, 0.82)
            case .auto: return (1920, 8_000_000, 0.78)
            }
        }
        switch quality {
        case .crisp: return (1440, 3_500_000, 0.72)
        case .auto: return (1440, 2_500_000, 0.68)
        }
    }

    /// Selects orientation-agnostic crisp Retina PNG maxLongEdge & byte budget so Portrait and Landscape are identically razor-sharp!
    public nonisolated static func crispEncodingProfile(
        isTailscale: Bool,
        tailscaleRelay: String
    ) -> (maxLongEdge: Int, pngByteBudget: Int) {
        if !isTailscale {
            return (2880, 2_400_000)
        }
        if tailscaleRelay == "direct" {
            return (2200, 1_100_000)
        }
        return (1600, 500_000)
    }

    nonisolated private func sendDynamicFrame(_ frame: CapturedFrame, to tracker: ClientStreamTracker) {
        guard let frameId = tracker.tryReserveDynamicFrame() else {
            return
        }

        let quality = tracker.qualityMode
        let caps = tracker.capabilities
        let liveProfile = tracker.currentEncodingProfile(quality: quality)

        let encoder = frameEncoder
        encodeQueue.async { [weak self, weak tracker] in
            guard let self, let tracker else { return }

            // Path 0: Zero-Blur Micro-Dirty Lossless Retina PNG Patch (`frameType = 4, encoding = 2`)
            // When the client ALREADY displays a lossless crisp Retina screen and only a small UI area changed
            // (<= 15% of display — e.g. button hover, caret blink, typing in Codex), NEVER drop to lossy 4:2:0 video!
            // Bypassed during iOS Picture-in-Picture (`isPiPModeActive`) so EVERY Mac change streams live
            // into `AVSampleBufferDisplayLayer` via Hardware HEVC/H.264!
            if !tracker.isPiPModeActive && caps.webcodecs && caps.dirtyRects && tracker.hasActiveCrispScreen && !tracker.hasPendingForceKeyframe,
               let microDirty = ImageIOFrameEncoder.unionMicroDirtyRect(
                   frame.dirtyRects,
                   displayW: frame.nativeWidth,
                   displayH: frame.nativeHeight,
                   maxAreaRatio: 0.15,
                   padding: 2.0
               ) {
                let t0 = CFAbsoluteTimeGetCurrent()
                let maxPatchBytes = liveProfile.microPatchMaxBytes
                if let patchPacket = encoder.encodeLosslessDirtyRectPatch(
                    frame: frame,
                    frameId: frameId,
                    dirtyRect: microDirty,
                    maxBytes: maxPatchBytes
                ) {
                    let encodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    if !tracker.isPiPModeActive {
                        let outcome = tracker.session.sendBinaryWithOutcome(patchPacket, priority: .crisp)
                        if let recoveryToken = tracker.recordMicroDirtyPatchSent(
                            frameId: frameId,
                            bytes: patchPacket.count,
                            accepted: outcome.accepted,
                            queuedInPendingCrisp: outcome.queuedInPendingCrisp,
                            overwrotePendingCrisp: outcome.overwrotePendingCrisp,
                            encodeMs: encodeMs
                        ) {
                            // Weak-network micro-dirty patch overwrote an unsent pendingCrisp slot:
                            // schedule a full current-viewport crisp PNG tile once the burst settles so zero stale text remains!
                            self.scheduleCrispTile(for: tracker, delayMs: 140, expectedToken: recoveryToken, forced: false)
                        }
                        return
                    }
                }
            }

            // Path 1: Zero-copy Apple Silicon VideoToolbox Hardware HEVC / H.264 (frameType = 3, encoding = 5 / 4)
            guard let pixelBuffer = frame.pixelBuffer else {
                _ = tracker.recordDynamicSent(
                    frameId: frameId,
                    bytes: 0,
                    accepted: false,
                    codec: "videotoolbox",
                    encodeMs: nil,
                    markBaseInitialized: false
                )
                return
            }
            let forceKey = tracker.shouldForceKeyframe()
            let preferredCodec: HardwareVideoCodec = caps.hevc ? .hevc : .h264
            let vt = tracker.getOrCreateVideoEncoder()
            guard let unit = vt.encode(
                pixelBuffer: pixelBuffer,
                preferredCodec: preferredCodec,
                maxLongEdge: liveProfile.videoMaxLongEdge,
                bitrateBps: liveProfile.bitrateBps,
                quality: liveProfile.videoQuality,
                forceKeyframe: forceKey
            ) else {
                // Re-arm keyframe on any encoder failure/drop so the next frame recovers cleanly without 4s GOP freeze!
                tracker.forceKeyframeAfterDrop()
                _ = tracker.recordDynamicSent(
                    frameId: frameId,
                    bytes: 0,
                    accepted: false,
                    codec: preferredCodec.statsCodecName,
                    encodeMs: nil,
                    markBaseInitialized: false
                )
                return
            }
            let packet = ImageIOFrameEncoder.packVideoFrame(
                unit: unit,
                frameId: frameId,
                displayW: frame.nativeWidth,
                displayH: frame.nativeHeight,
                timestampMs: frame.timestampMs
            )
            let accepted = tracker.session.sendBinary(packet, priority: .video)
            if accepted {
                if unit.isKeyframe {
                    tracker.markKeyframeDelivered()
                }
            } else {
                // CRITICAL: Never let a subsequent P-frame reference a dropped frame (prevents physical A20 Pro black flash!).
                tracker.forceKeyframeAfterDrop()
                tracker.noteImmediateVideoDrop()
            }
            let isFirstFrame = !tracker.hasSentInitialBaseFrame
            let token = tracker.recordDynamicSent(
                frameId: frameId,
                bytes: packet.count,
                accepted: accepted,
                codec: unit.codec.statsCodecName,
                encodeMs: unit.encodeMs
            )
            if accepted && !tracker.isPiPModeActive {
                let settleMs = isFirstFrame ? 80 : ((quality == .crisp) ? 90 : 140)
                self.scheduleCrispTile(for: tracker, delayMs: settleMs, expectedToken: token, forced: isFirstFrame)
            }
        }
    }

    /// Scales in-flight dynamic frame window from measured RTT so high-RTT 5G / Tailscale DERP links
    /// aren't artificially capped at 2 frames / 80ms (~25fps): `< 25ms` -> `2`, `25...65ms` -> `3`, `> 65ms` -> `4` (~50fps at 80ms RTT!).
    public nonisolated static func maxInFlightDynamic(forRTTMs rttMs: Double?) -> Int {
        guard let rtt = rttMs, rtt.isFinite, rtt >= 0 else { return 2 }
        if rtt > 65.0 { return 4 }
        if rtt >= 25.0 { return 3 }
        return 2
    }

    /// Computes crisp-tile resolution & lossless PNG byte limits for a given viewport and adaptive link profile.
    /// When the user pinches in (`viewport.isZoomed`), preserves 100% 1:1 native 2× Retina crop resolution
    /// (up to 3200px long edge) even over a 5G / Tailscale DERP `.compact` link, since zoomed crops cover only
    /// a small fraction of the screen (~40–180 KB lossless PNG) and deliver 2×–3× sharper text than full-screen video!
    public nonisolated static func resolvedCrispLimits(
        viewport: ViewportRect,
        profile: AdaptiveLinkController.EncodingProfile
    ) -> (maxLongEdge: Int, pngBudget: Int) {
        if viewport.isZoomed {
            return (
                maxLongEdge: max(profile.crispMaxLongEdge, 3200),
                pngBudget: max(profile.crispPNGBudget, 1_200_000)
            )
        }
        return (profile.crispMaxLongEdge, profile.crispPNGBudget)
    }

    nonisolated private func scheduleCrispTile(
        for tracker: ClientStreamTracker,
        delayMs: Int,
        expectedToken: UInt64? = nil,
        overrideViewport: ViewportRect? = nil,
        forced: Bool = false
    ) {
        guard !tracker.isPiPModeActive else { return }
        let token = expectedToken ?? tracker.bumpCrispToken(markNeedsCrisp: true)
        let delayNs = UInt64(max(0, delayMs)) * 1_000_000

        // Run Retina PNG crisp encoding on dedicated `crispQueue` — never blocks 60fps video or ping/pong RTT!
        crispQueue.asyncAfter(deadline: .now() + .nanoseconds(Int(delayNs))) { [weak self, weak tracker] in
            guard let self, let tracker else { return }
            guard !tracker.isPiPModeActive else { return }
            if !forced && !tracker.shouldEmitCrisp(forToken: token) {
                return
            }
            guard let latest = self.captureSource.latestFrame() else { return }

            let viewport = (overrideViewport ?? tracker.viewport).clamped()
            let liveProfile = tracker.currentEncodingProfile()
            let limits = Self.resolvedCrispLimits(viewport: viewport, profile: liveProfile)
            let frameId = tracker.allocateCrispFrameId()

            let t0 = CFAbsoluteTimeGetCurrent()
            guard let packet = self.frameEncoder.encodeViewportCrisp(
                frame: latest,
                frameId: frameId,
                viewport: viewport,
                maxLongEdge: limits.maxLongEdge,
                pngByteBudget: limits.pngBudget,
                jpegFallbackQuality: 0.92,
                forced: forced
            ) else {
                return
            }
            let crispMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            guard !tracker.isPiPModeActive else { return }

            let outcome = tracker.session.sendBinaryWithOutcome(packet, priority: .crisp)
            if outcome.accepted {
                // Full current-viewport crisp tile supersedes any older pending patch and clears recovery!
                tracker.recordCrispSent(
                    bytes: packet.count,
                    crispMs: crispMs,
                    clearedFullRecovery: true,
                    overwrotePendingCrisp: outcome.overwrotePendingCrisp
                )
            }
        }
    }

    private func publishPeriodicStats() {
        let trackers = trackersLock.withLock { Array($0.values) }
        guard !trackers.isEmpty else { return }
        let snap = snapshotLock.withLock { $0 }

        var latestEnc: Double?
        var latestCrisp: Double?
        for tracker in trackers {
            let m = tracker.sampleStats()
            if latestEnc == nil { latestEnc = m.encodeMs }
            if latestCrisp == nil { latestCrisp = m.crispMs }
            let peerRelay = Self.resolvePeerTailscaleRelay(remoteIP: tracker.session.remoteIP, snapshot: snap)
            let msg = StatsMessage(
                fps: m.fps,
                rttMs: m.rttMs,
                bitrateKbps: m.bitrateKbps,
                lastFrameBytes: m.lastFrameBytes,
                lastCrispBytes: m.lastCrispBytes,
                droppedFrames: m.droppedFrames,
                transport: m.transport,
                tailscaleRelay: peerRelay.relay,
                qualityMode: m.qualityMode,
                keepAwake: isSleepPreventionActive,
                codec: m.codec,
                encodeMs: m.encodeMs,
                crispMs: m.crispMs
            )
            sendEncodable(msg, to: tracker.session)
        }
        self.lastEncodeMs = latestEnc
        self.lastCrispMs = latestCrisp
        syncConnectedClientsList()
    }

    // MARK: - Incoming Control Message Dispatch

    nonisolated private func handleIncomingText(session: WebSocketClientSession, text: String) {
        guard let message = ClientControlMessage.parse(jsonText: text) else {
            sendEncodable(ErrorMessage(code: "invalid_message", message: HostNotice.invalidMessage.rawValue), to: session)
            return
        }

        let tracker = trackersLock.withLock { $0[session.id] }

        switch message {
        case .clientHello(let caps):
            if let tracker {
                tracker.applyClientCapabilities(caps)
                Task { @MainActor [weak self] in
                    await self?.updateStreamCursorAndEngineSummary()
                    self?.pollAndPushSystemCursorIfNeeded()
                }
                if let latest = captureSource.latestFrame() {
                    sendDynamicFrame(latest, to: tracker)
                    scheduleCrispTile(for: tracker, delayMs: 90, forced: true)
                }
            }

        case .ack(let frameId, _, _, _):
            tracker?.handleAck(frameId: frameId)

        case .ping(let ts):
            sendEncodable(PongMessage(ts: ts), to: session)

        case .viewport(let rect):
            if let tracker {
                let token = tracker.setViewport(rect)
                scheduleCrispTile(for: tracker, delayMs: 140, expectedToken: token, forced: false)
            }

        case .mouseMove(let x, let y):
            lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            syncWindowBoundsIfNeeded(throttled: true)
            inputHandler.moveMouse(nx: x, ny: y, dx: nil, dy: nil)
            if let mock = captureSource as? MockCaptureProvider {
                mock.updateMockCursor(nx: x, ny: y)
                if let tracker, tracker.capabilities.decoupledCursor {
                    let msg = CursorUpdateMessage(x: x, y: y, shape: mock.mockCursorShape(at: x, ny: y), visible: true)
                    if tracker.shouldSendCursor(msg) {
                        sendEncodable(msg, to: session)
                    }
                }
            }

        case .mouseDown(let x, let y, let button):
            lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            syncWindowBoundsIfNeeded(throttled: false)
            inputHandler.mouseDown(button: button, nx: x, ny: y)
            if let mock = captureSource as? MockCaptureProvider {
                mock.updateMockCursor(nx: x, ny: y)
            }

        case .mouseUp(let x, let y, let button):
            lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            syncWindowBoundsIfNeeded(throttled: false)
            inputHandler.mouseUp(button: button, nx: x, ny: y)

        case .click(let x, let y, let button, let clickCount):
            lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            syncWindowBoundsIfNeeded(throttled: false)
            inputHandler.click(button: button, nx: x, ny: y, clickCount: clickCount)
            if let mock = captureSource as? MockCaptureProvider {
                mock.updateMockCursor(nx: x, ny: y)
            }

        case .rightClick(let x, let y):
            lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            syncWindowBoundsIfNeeded(throttled: false)
            inputHandler.click(button: .right, nx: x, ny: y, clickCount: 1)
            if let mock = captureSource as? MockCaptureProvider {
                mock.updateMockCursor(nx: x, ny: y)
            }

        case .scroll(let x, let y, let dx, let dy, let phase, let momentumPhase):
            lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            syncWindowBoundsIfNeeded(throttled: true)
            inputHandler.scroll(dx: dx, dy: dy, nx: x, ny: y, phase: phase, momentumPhase: momentumPhase)

        case .keyDown(let key, let code, let modifiers):
            if let resolved = code ?? key {
                inputHandler.keyDown(code: resolved, modifiers: KeyModifiers.from(names: modifiers))
            }

        case .keyUp(let key, let code, let modifiers):
            if let resolved = code ?? key {
                inputHandler.keyUp(code: resolved, modifiers: KeyModifiers.from(names: modifiers))
            }

        case .keyCombo(let key, let code, let modifiers):
            if let resolved = code ?? key {
                inputHandler.keyCombo(code: resolved, modifiers: KeyModifiers.from(names: modifiers))
            }

        case .promptInject(let promptText, let submit, let deleteCount):
            if !isMockMode && !AXIsProcessTrusted() {
                sendEncodable(
                    ErrorMessage(code: "permission_denied", message: HostNotice.keyboardPermission.rawValue),
                    to: session
                )
                sendEncodable(PromptAckMessage(ok: false, length: promptText.count, submitted: false), to: session)
                return
            }
            inputHandler.injectPrompt(text: promptText, submit: submit, deleteCount: deleteCount)
            if !promptText.isEmpty, let mock = captureSource as? MockCaptureProvider {
                mock.recordMockPrompt(promptText)
            }
            if submit {
                sendEncodable(PromptAckMessage(ok: true, length: promptText.count, submitted: true), to: session)
            }
            // If client already displays a crisp Retina backing with micro-dirty PNG patching, SCStream's
            // dirtyRect updates the typed glyph in <1ms without needing a redundant full-screen crisp tile!
            // Otherwise (e.g. typing immediately after fast HEVC scrolling), schedule a prompt crisp settle.
            if let tracker,
               !(tracker.hasActiveCrispScreen && tracker.capabilities.webcodecs && tracker.capabilities.dirtyRects) {
                scheduleCrispTile(for: tracker, delayMs: 120, forced: true)
            }

        case .typePassword(let password, let submit):
            if !isMockMode && !AXIsProcessTrusted() {
                sendEncodable(
                    ErrorMessage(code: "permission_denied", message: HostNotice.passwordPermission.rawValue),
                    to: session
                )
                return
            }
            inputHandler.typePassword(password, submit: submit)

        case .selectTarget(let target):
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let catalog = try await self.captureSource.selectTarget(target)
                    let trackers = self.trackersLock.withLock { Array($0.values) }
                    for t in trackers { t.resetForTargetSwitch() }
                    self.applyCatalog(catalog, broadcast: true)
                    if let latest = self.captureSource.latestFrame() {
                        self.emitImmediateFrameAndCrisp(latest)
                    }
                } catch {
                    self.sendEncodable(
                        ErrorMessage(code: "target_not_found", message: HostNotice.targetNotFound.rawValue),
                        to: session
                    )
                }
            }

        case .setQuality(let mode):
            if let tracker {
                let token = tracker.setQualityMode(mode)
                scheduleCrispTile(for: tracker, delayMs: 60, expectedToken: token, forced: true)
            }
            Task { @MainActor [weak self] in
                self?.qualityMode = mode
                self?.syncSharedSnapshot()
            }

        case .requestCrisp(let vp):
            if let tracker {
                // Persist zoomed viewport on the tracker so subsequent motion/typing settles refresh
                // the zoomed native-Retina crop instead of overwriting it with a lower-res full-screen tile!
                let token: UInt64? = vp.map { tracker.setViewport($0) }
                scheduleCrispTile(for: tracker, delayMs: 0, expectedToken: token, overrideViewport: vp, forced: true)
            }

        case .clipboardSet(let text, let paste):
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.clipboardSyncEvaluator.noteRemoteWrite(text: text)
                let canPaste = paste && (self.isMockMode || AXIsProcessTrusted())
                await self.inputHandler.writeClipboard(text, paste: canPaste)
                self.sendEncodable(ClipboardAckMessage(ok: true, length: text.count), to: session)
            }

        case .clipboardImageSet(let dataBase64, let paste):
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Reject oversized base64 payloads (> 6 MB decoded) before allocating large buffers.
                guard dataBase64.utf8.count <= 8_500_000,
                      let pngData = Data(base64Encoded: dataBase64),
                      !pngData.isEmpty,
                      pngData.count <= ClipboardSyncEvaluator.maxImageBytes else {
                    self.sendEncodable(ClipboardAckMessage(ok: false, length: 0), to: session)
                    return
                }
                self.clipboardSyncEvaluator.noteRemoteImageWrite(pngData: pngData)
                let canPaste = paste && (self.isMockMode || AXIsProcessTrusted())
                let ok = await self.inputHandler.writeClipboardImage(pngData, paste: canPaste)
                self.sendEncodable(ClipboardAckMessage(ok: ok, length: ok ? pngData.count : 0), to: session)
            }

        case .fileDropStart(let id, let fileName, let totalBytes):
            do {
                try fileDropReceiver.start(sessionID: session.id, id: id, fileName: fileName, totalBytes: totalBytes)
            } catch let err as FileDropReceiver.FileDropError {
                sendEncodable(FileDropResultMessage(id: id, ok: false, message: err.userMessage), to: session)
            } catch {
                sendEncodable(FileDropResultMessage(id: id, ok: false, message: HostNotice.saveFailed.rawValue), to: session)
            }

        case .fileDropChunk(let id, let index, let dataBase64):
            do {
                try fileDropReceiver.appendChunk(sessionID: session.id, id: id, index: index, dataBase64: dataBase64)
            } catch let err as FileDropReceiver.FileDropError {
                sendEncodable(FileDropResultMessage(id: id, ok: false, message: err.userMessage), to: session)
            } catch {
                sendEncodable(FileDropResultMessage(id: id, ok: false, message: HostNotice.saveFailed.rawValue), to: session)
            }

        case .fileDropFinish(let id, let revealInFinder, let sha256):
            do {
                let saved = try fileDropReceiver.finish(
                    sessionID: session.id,
                    id: id,
                    revealInFinder: revealInFinder,
                    expectedSHA256: sha256
                )
                sendEncodable(FileDropResultMessage(id: id, ok: true, savedName: saved.savedName, message: ""), to: session)
            } catch let err as FileDropReceiver.FileDropError {
                sendEncodable(FileDropResultMessage(id: id, ok: false, message: err.userMessage), to: session)
            } catch {
                sendEncodable(FileDropResultMessage(id: id, ok: false, message: HostNotice.saveFailed.rawValue), to: session)
            }

        case .fileFetchRequest(let id):
            Task { @MainActor [weak self] in
                self?.handleFileFetchRequest(id: id, session: session)
            }

        case .action(let name, let params):
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.handleHostAction(name: name, params: params, session: session)
            }
        }
    }

    private func handleHostAction(name: String, params: [String: String], session: WebSocketClientSession) async {
        switch name {
        case "wakeDisplay":
            let ok = isMockMode ? true : SleepPreventer.wakeDisplay()
            sendEncodable(
                ActionResultMessage(
                    name: name,
                    ok: ok,
                    message: ok ? "" : HostNotice.wakeFailed.rawValue,
                    keepAwake: isSleepPreventionActive
                ),
                to: session
            )

        case "refreshTargets":
            await refreshTargets()
            sendEncodable(
                ActionResultMessage(
                    name: name,
                    ok: true,
                    message: "",
                    keepAwake: isSleepPreventionActive
                ),
                to: session
            )

        case "setKeepAwake":
            let enabled = (params["enabled"]?.lowercased() != "false")
            setKeepAwakeEnabled(enabled)
            sendEncodable(
                ActionResultMessage(
                    name: name,
                    ok: true,
                    message: "",
                    keepAwake: isSleepPreventionActive
                ),
                to: session
            )

        case "missionControl":
            if isMockMode {
                inputHandler.keyCombo(code: "ArrowUp", modifiers: [.control])
            } else if !Self.sendCoreDockNotification("com.apple.expose.awake"),
                      !Self.launchMissionControl(argument: nil) {
                inputHandler.keyCombo(code: "ArrowUp", modifiers: [.control])
            }
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "appExpose":
            if isMockMode {
                inputHandler.keyCombo(code: "ArrowDown", modifiers: [.control])
            } else if !Self.sendCoreDockNotification("com.apple.expose.front.awake"),
                      !Self.launchMissionControl(argument: "2") {
                inputHandler.keyCombo(code: "ArrowDown", modifiers: [.control])
            }
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "spaceLeft":
            guard isMockMode || AXIsProcessTrusted() else {
                sendEncodable(
                    ActionResultMessage(name: name, ok: false, message: HostNotice.accessibilityPermission.rawValue, keepAwake: isSleepPreventionActive),
                    to: session
                )
                return
            }
            inputHandler.keyCombo(code: "ArrowLeft", modifiers: [.control])
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "spaceRight":
            guard isMockMode || AXIsProcessTrusted() else {
                sendEncodable(
                    ActionResultMessage(name: name, ok: false, message: HostNotice.accessibilityPermission.rawValue, keepAwake: isSleepPreventionActive),
                    to: session
                )
                return
            }
            inputHandler.keyCombo(code: "ArrowRight", modifiers: [.control])
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "showDesktop":
            if isMockMode {
                inputHandler.keyCombo(code: "F11", modifiers: [])
            } else if !Self.sendCoreDockNotification("com.apple.showdesktop.awake"),
                      !Self.launchMissionControl(argument: "1") {
                inputHandler.keyCombo(code: "F11", modifiers: [])
            }
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "launchpad":
            if isMockMode {
                inputHandler.keyCombo(code: "Space", modifiers: [.command])
            } else {
                let candidates = [
                    "/System/Applications/Apps.app",
                    "/System/Applications/Launchpad.app"
                ]
                if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                } else {
                    inputHandler.keyCombo(code: "Space", modifiers: [.command])
                }
            }
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "zoomIn":
            guard isMockMode || AXIsProcessTrusted() else {
                sendEncodable(
                    ActionResultMessage(name: name, ok: false, message: HostNotice.accessibilityPermission.rawValue, keepAwake: isSleepPreventionActive),
                    to: session
                )
                return
            }
            inputHandler.keyCombo(code: "Equal", modifiers: [.command])
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "zoomOut":
            guard isMockMode || AXIsProcessTrusted() else {
                sendEncodable(
                    ActionResultMessage(name: name, ok: false, message: HostNotice.accessibilityPermission.rawValue, keepAwake: isSleepPreventionActive),
                    to: session
                )
                return
            }
            inputHandler.keyCombo(code: "Minus", modifiers: [.command])
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "lockScreen":
            guard isMockMode || AXIsProcessTrusted() else {
                sendEncodable(
                    ActionResultMessage(name: name, ok: false, message: HostNotice.accessibilityPermission.rawValue, keepAwake: isSleepPreventionActive),
                    to: session
                )
                return
            }
            inputHandler.keyCombo(code: "KeyQ", modifiers: [.control, .command])
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "requestKeyframe":
            if let tracker = trackersLock.withLock({ $0[session.id] }) {
                tracker.resetForTargetSwitch()
                if let latest = captureSource.latestFrame() {
                    sendDynamicFrame(latest, to: tracker)
                    scheduleCrispTile(for: tracker, delayMs: 80, forced: true)
                }
            }
            sendEncodable(
                ActionResultMessage(name: name, ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )

        case "setVirtualDisplay":
            await handleSetVirtualDisplay(params: params, session: session)

        case "setPiPMode":
            let enabled = (params["enabled"]?.lowercased() == "true")
            if let tracker = trackersLock.withLock({ $0[session.id] }) {
                tracker.setPiPMode(enabled)
                syncPiPModeState()
                if enabled {
                    // Push an immediate IDR Hardware HEVC/H.264 frame even if the Mac screen is static,
                    // so iOS's AVSampleBufferDisplayLayer inside PiP is 100% fresh right away!
                    if let latest = captureSource.latestFrame() {
                        sendDynamicFrame(latest, to: tracker)
                    }
                } else {
                    // Exiting PiP back to full-screen: immediately restore a razor-sharp Retina crisp tile!
                    scheduleCrispTile(for: tracker, delayMs: 0, forced: true)
                }
            }
            sendEncodable(
                ActionResultMessage(
                    name: name,
                    ok: true,
                    message: "",
                    keepAwake: isSleepPreventionActive,
                    audioEnabled: isAudioEnabled,
                    privacyModeEnabled: isPrivacyModeEnabled
                ),
                to: session
            )

        case "setAudio":
            let enabled = (params["enabled"]?.lowercased() == "true")
            let muteMac = (params["muteMac"]?.lowercased() != "false")
            await setAudioEnabled(enabled, muteMac: muteMac)
            sendEncodable(
                ActionResultMessage(
                    name: name,
                    ok: true,
                    message: "",
                    keepAwake: isSleepPreventionActive,
                    audioEnabled: isAudioEnabled,
                    privacyModeEnabled: isPrivacyModeEnabled
                ),
                to: session
            )

        case "setPrivacyMode":
            let enabled = (params["enabled"]?.lowercased() == "true")
            await setPrivacyModeEnabled(enabled, reason: "remote")
            sendEncodable(
                ActionResultMessage(
                    name: name,
                    ok: true,
                    message: "",
                    keepAwake: isSleepPreventionActive,
                    audioEnabled: isAudioEnabled,
                    privacyModeEnabled: isPrivacyModeEnabled
                ),
                to: session
            )

        default:
            sendEncodable(
                ActionResultMessage(
                    name: name,
                    ok: false,
                    message: HostNotice.unsupportedAction.rawValue + "：\(name)",
                    keepAwake: isSleepPreventionActive
                ),
                to: session
            )
        }
    }

    /// Creates, dynamically resizes, or destroys the 2× Retina HiDPI adaptive virtual display matching iPhone Duo's aspect ratio.
    private func handleSetVirtualDisplay(params: [String: String], session: WebSocketClientSession) async {
        virtualDisplayGeneration &+= 1
        let vdGen = virtualDisplayGeneration
        let enabled = (params["enabled"]?.lowercased() != "false")
        let reqW = Int(Double(params["width"] ?? "") ?? 1336)
        let reqH = Int(Double(params["height"] ?? "") ?? 940)

        if !enabled {
            let wasMirrored = virtualDisplayManager.mirroredPhysicalDisplayID != nil
            disableVirtualDisplayIfActive()
            if wasMirrored {
                // Give macOS WindowServer a brief moment to restore the un-mirrored physical monitor catalog.
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            do {
                let catalog = try await captureSource.refreshTargets()
                if let main = catalog.displays.first(where: \.isMain) ?? catalog.displays.first {
                    let target = ActiveTarget(type: .display, id: main.id)
                    let switched = try await captureSource.selectTarget(target)
                    let trackers = trackersLock.withLock { Array($0.values) }
                    for t in trackers { t.resetForTargetSwitch() }
                    applyCatalog(switched, broadcast: true)
                    if let liveBounds = captureSource.syncLiveBounds(for: switched.activeTarget) {
                        inputHandler.updateTargetBounds(liveBounds)
                    }
                    if let latest = captureSource.latestFrame() {
                        emitImmediateFrameAndCrisp(latest)
                    }
                }
            } catch {
                // Best-effort switch back to main display.
            }
            sendEncodable(
                ActionResultMessage(name: "setVirtualDisplay", ok: true, message: "", keepAwake: isSleepPreventionActive),
                to: session
            )
            return
        }

        if isMockMode {
            guard let mock = captureSource as? MockCaptureProvider,
                  let vd = mock.setMockVirtualDisplay(enabled: true, logicalWidth: reqW, logicalHeight: reqH) else {
                sendEncodable(
                    ActionResultMessage(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayFailed.rawValue, keepAwake: isSleepPreventionActive),
                    to: session
                )
                return
            }
            isVirtualDisplayActive = true
            let target = ActiveTarget(type: .display, id: vd.id)
            if let catalog = try? await captureSource.selectTarget(target) {
                let trackers = trackersLock.withLock { Array($0.values) }
                for t in trackers { t.resetForTargetSwitch() }
                applyCatalog(catalog, broadcast: true)
                if let latest = captureSource.latestFrame() {
                    emitImmediateFrameAndCrisp(latest)
                }
            }
            sendEncodable(
                ActionResultMessage(
                    name: "setVirtualDisplay",
                    ok: true,
                    message: "",
                    keepAwake: isSleepPreventionActive
                ),
                to: session
            )
            return
        }

        // Real macOS CGVirtualDisplay + Mirror Master path (brings real Menu Bar, Dock & all open windows!)
        let sourcePhysicalDisplayID: CGDirectDisplayID = {
            if let existingMirrored = virtualDisplayManager.mirroredPhysicalDisplayID, existingMirrored != 0 {
                return existingMirrored
            }
            let currentVDID = virtualDisplayManager.activeSpec?.displayID
            if activeTarget.type == .display,
               activeTarget.id != 0,
               activeTarget.id != currentVDID {
                return CGDirectDisplayID(activeTarget.id)
            }
            if activeTarget.type == .window,
               let win = windows.first(where: { $0.id == activeTarget.id }),
               win.displayId != 0,
               win.displayId != currentVDID {
                return CGDirectDisplayID(win.displayId)
            }
            return CGMainDisplayID()
        }()

        // Idempotent no-op guard: only skip if exact clamped logical size AND true 2× HiDPI pixels are already live!
        let clampedReq = VirtualDisplayManager.clampLogicalSize(width: reqW, height: reqH)
        if let existingSpec = virtualDisplayManager.activeSpec,
           virtualDisplayManager.isActive,
           virtualDisplayManager.mirroredPhysicalDisplayID != nil,
           existingSpec.logicalWidth == clampedReq.width,
           existingSpec.logicalHeight == clampedReq.height,
           activeTarget.type == .display,
           activeTarget.id == existingSpec.displayID,
           let live = virtualDisplayManager.liveDimensions(),
           live.pixelWidth >= clampedReq.width * 2 - 4,
           live.pixelHeight >= clampedReq.height * 2 - 4 {
            sendEncodable(
                ActionResultMessage(
                    name: "setVirtualDisplay",
                    ok: true,
                    message: "",
                    keepAwake: isSleepPreventionActive
                ),
                to: session
            )
            return
        }

        guard let result = virtualDisplayManager.enableOrResize(logicalWidth: reqW, logicalHeight: reqH) else {
            // Graceful fallback: keep streaming the normal physical display without interrupting the user.
            sendEncodable(
                ActionResultMessage(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayUnavailable.rawValue, keepAwake: isSleepPreventionActive),
                to: session
            )
            return
        }
        isVirtualDisplayActive = true
        let vdID = result.spec.displayID

        // Wait for WindowServer to publish the exact 2× HiDPI Portrait/Landscape mode, then atomically pin
        // 2× HiDPI AND mirror `sourcePhysicalDisplayID` onto `vdID` (requiring true HiDPI on early attempts!).
        var mirrorAttached = false
        let maxMirrorAttempts = result.created ? 8 : 5
        for mirrorAttempt in 0..<maxMirrorAttempts {
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard virtualDisplayGeneration == vdGen, !connectedClients.isEmpty else {
                if connectedClients.isEmpty { disableVirtualDisplayIfActive() }
                return
            }
            let requireHiDPI = (mirrorAttempt < maxMirrorAttempts - 1)
            if virtualDisplayManager.attachMirrorAndPinHiDPIMode(
                physicalDisplayID: sourcePhysicalDisplayID,
                requireHiDPI: requireHiDPI
            ) {
                mirrorAttached = true
                break
            }
        }
        if mirrorAttached {
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard virtualDisplayGeneration == vdGen, !connectedClients.isEmpty else {
                if connectedClients.isEmpty { disableVirtualDisplayIfActive() }
                return
            }
        }

        // Resolve the capturable display ID from SCShareableContent (prefer virtual master `vdID`,
        // falling back to `CGDisplayPrimaryDisplay(vdID)` if macOS reports the mirror set under primary ID).
        let primaryAfterMirror = CGDisplayPrimaryDisplay(vdID)
        let candidateIDs: [UInt32] = {
            var list: [UInt32] = [vdID]
            if primaryAfterMirror != 0 && primaryAfterMirror != vdID {
                list.append(primaryAfterMirror)
            }
            if sourcePhysicalDisplayID != 0 && !list.contains(sourcePhysicalDisplayID) {
                list.append(sourcePhysicalDisplayID)
            }
            return list
        }()

        let attempts = result.created ? 10 : 6
        var switchedCatalog: TargetCatalog?
        for attempt in 0..<attempts {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            guard virtualDisplayGeneration == vdGen, !connectedClients.isEmpty else {
                if connectedClients.isEmpty { disableVirtualDisplayIfActive() }
                return
            }
            let isFinalAttempt = (attempt == attempts - 1)
            for candID in candidateIDs {
                if let cat = try? await captureSource.selectTarget(ActiveTarget(type: .display, id: candID)) {
                    guard virtualDisplayGeneration == vdGen, !connectedClients.isEmpty else {
                        if connectedClients.isEmpty { disableVirtualDisplayIfActive() }
                        return
                    }
                    let matchedDisplay = cat.displays.first(where: { $0.id == candID })
                    let sizeReady = matchedDisplay.map { d in
                        abs(d.logicalWidth - clampedReq.width) <= 4
                            && abs(d.logicalHeight - clampedReq.height) <= 4
                            && d.width >= clampedReq.width * 2 - 4
                            && d.height >= clampedReq.height * 2 - 4
                    } ?? false
                    if sizeReady || isFinalAttempt {
                        switchedCatalog = cat
                        break
                    }
                }
            }
            if switchedCatalog != nil { break }
        }

        guard virtualDisplayGeneration == vdGen, !connectedClients.isEmpty else {
            if connectedClients.isEmpty { disableVirtualDisplayIfActive() }
            return
        }

        if let switchedCatalog {
            let trackers = trackersLock.withLock { Array($0.values) }
            for t in trackers { t.resetForTargetSwitch() }
            applyCatalog(switchedCatalog, broadcast: true)
            // Keep physical monitors 100% pitch-black and excluded from SCContentFilter after virtual-display resize/mirror!
            if isPrivacyModeEnabled {
                let refreshedIDs = privacyCurtain.refreshCurtainsForScreenChange()
                await captureSource.setExcludedWindowIDs(Set(refreshedIDs))
            }
            // Always sync live CoreGraphics bounds immediately after mirroring/resizing so Dock & Menu Bar clicks land pixel-perfect!
            if let liveBounds = captureSource.syncLiveBounds(for: switchedCatalog.activeTarget) {
                inputHandler.updateTargetBounds(liveBounds)
            }
            if let latest = captureSource.latestFrame() {
                emitImmediateFrameAndCrisp(latest)
            }
            sendEncodable(
                ActionResultMessage(
                    name: "setVirtualDisplay",
                    ok: true,
                    message: "",
                    keepAwake: isSleepPreventionActive
                ),
                to: session
            )
        } else {
            // Graceful fallback: tear down un-capturable virtual display so user keeps their normal display cleanly.
            disableVirtualDisplayIfActive()
            sendEncodable(
                ActionResultMessage(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayTimeout.rawValue, keepAwake: isSleepPreventionActive),
                to: session
            )
        }
    }

    private typealias CoreDockSendNotificationFn = @convention(c) (CFString, Int32) -> Int32

    private nonisolated static let coreDockSendNotificationSymbol: CoreDockSendNotificationFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sym = dlsym(handle, "CoreDockSendNotification") else {
            return nil
        }
        return unsafeBitCast(sym, to: CoreDockSendNotificationFn.self)
    }()

    /// Sends a direct in-process Dock Mach notification (`com.apple.expose.awake`, `com.apple.showdesktop.awake`,
    /// `com.apple.expose.front.awake`) — the exact IPC called by `/System/Applications/Mission Control.app`,
    /// with 0ms latency and zero child-process spawning overhead on macOS 14–27.
    public nonisolated static func sendCoreDockNotification(_ notification: String) -> Bool {
        guard let fn = coreDockSendNotificationSymbol else { return false }
        return fn(notification as CFString, 0) == 0
    }

    /// Invokes macOS native Mission Control binary (`nil` = Mission Control, `"1"` = Show Desktop, `"2"` = App Exposé).
    /// Fallback if `CoreDockSendNotification` is ever unavailable.
    private static func launchMissionControl(argument: String?) -> Bool {
        let appPath = "/System/Applications/Mission Control.app"
        let binPath = "\(appPath)/Contents/MacOS/Mission Control"
        if argument == nil, FileManager.default.fileExists(atPath: appPath) {
            return NSWorkspace.shared.open(URL(fileURLWithPath: appPath))
        }
        guard FileManager.default.isExecutableFile(atPath: binPath) else {
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binPath)
        if let argument {
            process.arguments = [argument]
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Universal-Clipboard-Grade Silent Mac -> iPhone Auto-Sync

    private func startClipboardWatcherIfNeeded() {
        guard !isMockMode else { return }
        stopClipboardWatcher()
        clipboardSyncEvaluator.seed(changeCount: NSPasteboard.general.changeCount)

        clipboardWatcherTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, let self, self.isRunning, !self.connectedClients.isEmpty else { break }
                let pb = NSPasteboard.general
                let count = pb.changeCount
                guard count != self.clipboardSyncEvaluator.lastObservedChangeCount else { continue }
                let isInternal = self.inputHandler.isInternalClipboardChangeCount(count)
                let types = (pb.types ?? []).map(\.rawValue)
                if !isInternal, types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) {
                    // Finder file copy (`⌘C`): inspect file URL BEFORE `.string` (Finder also writes plain filename into `.string`).
                    self.clipboardSyncEvaluator.seed(changeCount: count)
                    if let fileURL = Self.extractPasteboardFileURL(from: pb) {
                        self.registerAndBroadcastFileOffer(url: fileURL)
                    }
                    continue
                }
                let text = isInternal ? nil : pb.string(forType: .string)
                if let text, !text.isEmpty {
                    if let synced = self.clipboardSyncEvaluator.evaluate(
                        changeCount: count,
                        isInternalWrite: isInternal,
                        types: types,
                        text: text
                    ) {
                        if let payload = self.encodeJSONString(ClipboardSyncMessage(text: synced)) {
                            self.server.broadcastText(payload)
                        }
                    }
                } else if !isInternal,
                          let (pngData, width, height) = Self.extractPasteboardPNGImage(from: pb) {
                    if let syncedPNG = self.clipboardSyncEvaluator.evaluateImage(
                        changeCount: count,
                        isInternalWrite: false,
                        types: types,
                        pngData: pngData
                    ) {
                        self.broadcastClipboardImage(syncedPNG, width: width, height: height)
                    }
                } else {
                    self.clipboardSyncEvaluator.seed(changeCount: count)
                }
            }
        }
    }

    private static func extractPasteboardPNGImage(from pb: NSPasteboard) -> (data: Data, width: Int, height: Int)? {
        let pngData: Data?
        if let direct = pb.data(forType: .png), !direct.isEmpty {
            pngData = direct
        } else if let tiff = pb.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: tiff),
                  let converted = rep.representation(using: .png, properties: [:]) {
            pngData = converted
        } else {
            pngData = nil
        }
        guard let pngData, !pngData.isEmpty, pngData.count <= ClipboardSyncEvaluator.maxImageBytes else {
            return nil
        }
        if let rep = NSBitmapImageRep(data: pngData) {
            return (pngData, max(1, rep.pixelsWide), max(1, rep.pixelsHigh))
        }
        return (pngData, 1, 1)
    }

    private func broadcastClipboardImage(_ pngData: Data, width: Int, height: Int) {
        let fid = clipboardImageCounter.withLock { val -> UInt32 in
            val &+= 1
            if val == 0 { val = 1 }
            return val
        }
        let packet = FrameCodec.packClipboardImage(pngData: pngData, frameId: fid, width: width, height: height)
        server.broadcastBinary(packet, priority: .reliable)
    }

    private func stopClipboardWatcher() {
        clipboardWatcherTask?.cancel()
        clipboardWatcherTask = nil
        clipboardSyncEvaluator.reset()
        offeredClipboardFiles.removeAll()
        offeredClipboardFileOrder.removeAll()
        for task in activeFileFetchTasks.values {
            task.cancel()
        }
        activeFileFetchTasks.removeAll()
    }

    private static let maxOfferedFileBytes: Int = 50 * 1024 * 1024
    private static let fileFetchChunkBytes: Int = 512 * 1024

    private static func extractPasteboardFileURL(from pb: NSPasteboard) -> URL? {
        guard let urls = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL],
              urls.count == 1,
              let url = urls.first,
              url.isFileURL else {
            return nil
        }
        return url
    }

    @discardableResult
    public func offerClipboardFileForTesting(url: URL) -> ClipboardFileOfferMessage? {
        registerAndBroadcastFileOffer(url: url)
    }

    @discardableResult
    private func registerAndBroadcastFileOffer(url: URL) -> ClipboardFileOfferMessage? {
        let resolvedURL = url.standardizedFileURL
        guard let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]),
              values.isRegularFile == true,
              values.isDirectory != true,
              let fileSize = values.fileSize,
              fileSize > 0,
              fileSize <= Self.maxOfferedFileBytes,
              FileManager.default.isReadableFile(atPath: resolvedURL.path) else {
            return nil
        }

        let offerID = UUID().uuidString
        let fileName = resolvedURL.lastPathComponent
        let entry = OfferedClipboardFile(id: offerID, url: resolvedURL, fileName: fileName, totalBytes: fileSize)
        offeredClipboardFiles[offerID] = entry
        offeredClipboardFileOrder.append(offerID)
        while offeredClipboardFileOrder.count > 4 {
            let oldest = offeredClipboardFileOrder.removeFirst()
            offeredClipboardFiles.removeValue(forKey: oldest)
        }

        let offer = ClipboardFileOfferMessage(id: offerID, fileName: fileName, totalBytes: fileSize)
        if let payload = encodeJSONString(offer) {
            server.broadcastText(payload)
        }
        return offer
    }

    private func handleFileFetchRequest(id: String, session: WebSocketClientSession) {
        guard let offered = offeredClipboardFiles[id] else {
            sendEncodable(
                FileFetchResultMessage(id: id, ok: false, message: HostNotice.expiredOffer.rawValue),
                to: session
            )
            return
        }

        activeFileFetchTasks[session.id]?.cancel()
        let sessionID = session.id
        let chunkBytes = Self.fileFetchChunkBytes
        let maxBytes = Self.maxOfferedFileBytes

        activeFileFetchTasks[sessionID] = Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.activeFileFetchTasks.removeValue(forKey: sessionID)
                }
            }
            do {
                let values = try offered.url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
                guard values.isRegularFile == true,
                      values.isDirectory != true,
                      let size = values.fileSize,
                      size > 0,
                      size <= maxBytes else {
                    self?.sendEncodable(
                        FileFetchResultMessage(id: id, ok: false, message: HostNotice.unavailableFile.rawValue),
                        to: session
                    )
                    return
                }
                guard size == offered.totalBytes else {
                    self?.sendEncodable(
                        FileFetchResultMessage(id: id, ok: false, message: HostNotice.changedAfterCopy.rawValue),
                        to: session
                    )
                    return
                }

                let handle = try FileHandle(forReadingFrom: offered.url)
                defer { try? handle.close() }

                let totalChunks = max(1, (size + chunkBytes - 1) / chunkBytes)
                let pacingNs: UInt64 = (session.wireTransport == "tailscale") ? 10_000_000 : 4_000_000
                var hasher = SHA256()
                var sentBytes = 0
                var index = 0
                while index < totalChunks {
                    guard !Task.isCancelled, let self else { return }

                    // Backpressure for slow 5G / congested DERP links: wait up to 15s for outbound queue to drain.
                    var waitedMs = 0
                    while session.isOutboundQueueSaturated {
                        guard !Task.isCancelled else { return }
                        if waitedMs >= 15_000 {
                            self.sendEncodable(
                                FileFetchResultMessage(id: id, ok: false, message: HostNotice.sendTimeout.rawValue),
                                to: session
                            )
                            return
                        }
                        try? await Task.sleep(nanoseconds: 25_000_000)
                        waitedMs += 25
                    }

                    let remaining = size - sentBytes
                    let toRead = min(chunkBytes, remaining)
                    guard toRead > 0 else { break }
                    let chunkData = try handle.read(upToCount: toRead) ?? Data()
                    if chunkData.isEmpty { break }

                    hasher.update(data: chunkData)
                    sentBytes += chunkData.count
                    let msg = FileFetchChunkMessage(
                        id: id,
                        index: index,
                        totalChunks: totalChunks,
                        dataBase64: chunkData.base64EncodedString()
                    )
                    self.sendEncodable(msg, to: session)
                    index += 1
                    if index < totalChunks {
                        try? await Task.sleep(nanoseconds: pacingNs)
                    }
                }
                guard !Task.isCancelled, let self else { return }
                guard sentBytes == size && index == totalChunks else {
                    self.sendEncodable(
                        FileFetchResultMessage(id: id, ok: false, message: HostNotice.changedDuringTransfer.rawValue),
                        to: session
                    )
                    return
                }
                let digestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                self.sendEncodable(FileFetchResultMessage(id: id, ok: true, message: "", sha256: digestHex), to: session)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.sendEncodable(
                    FileFetchResultMessage(id: id, ok: false, message: HostNotice.readFailed.rawValue),
                    to: session
                )
            }
        }
    }

    /// Evaluates a simulated Mac pasteboard change (used by unit tests without touching real `NSPasteboard.general`).
    public func processClipboardSnapshotForTesting(
        changeCount: Int,
        types: [String],
        text: String?,
        isInternalWrite: Bool = false
    ) {
        if let synced = clipboardSyncEvaluator.evaluate(
            changeCount: changeCount,
            isInternalWrite: isInternalWrite,
            types: types,
            text: text
        ) {
            if let payload = encodeJSONString(ClipboardSyncMessage(text: synced)) {
                server.broadcastText(payload)
            }
        }
    }

    /// Evaluates a simulated Mac pasteboard PNG screenshot copy (for unit tests without touching real `NSPasteboard.general`).
    public func processClipboardImageSnapshotForTesting(
        changeCount: Int,
        types: [String],
        pngData: Data?,
        width: Int,
        height: Int,
        isInternalWrite: Bool = false
    ) {
        if let syncedPNG = clipboardSyncEvaluator.evaluateImage(
            changeCount: changeCount,
            isInternalWrite: isInternalWrite,
            types: types,
            pngData: pngData
        ) {
            broadcastClipboardImage(syncedPNG, width: width, height: height)
        }
    }

    nonisolated private func encodeJSONString<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    nonisolated private func sendEncodable<T: Encodable>(_ value: T, to session: WebSocketClientSession) {
        if let text = encodeJSONString(value) {
            session.sendText(text)
        }
    }
}
