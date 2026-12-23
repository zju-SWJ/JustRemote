import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import CoreGraphics
@preconcurrency import CoreMedia
import CryptoKit
import Darwin
import Foundation
import os

/// The route selects a starting profile. Subsequent changes follow delivery and congestion.
public struct AdaptiveLinkController: Sendable, Equatable {
    public enum LinkHint: String, Sendable, Equatable {
        case lan
        case tailscaleDirect
        case tailscaleDERP
    }

    public static let maxBitrateBps: Int = 60_000_000

    /// Pixel-area-derived minimum legible bitrate for a `ResolutionTier` (nominal 16:10 frame,
    /// reusing `HardwareVideoEncoder.minLegibleBitrateBps` `0.80 bps/px` invariant with zero duplicate constants).
    public static func minBitrateBps(for tier: ResolutionTier) -> Int {
        let w = tier.videoMaxLongEdge
        let h = (w * 10) / 16
        return HardwareVideoEncoder.minLegibleBitrateBps(width: w, height: h)
    }

    /// Scales OWD queuing thresholds with baseline RTT and RFC 3550 inter-frame OWD jitter so
    /// normal cellular/DERP jitter never triggers false backoff while smooth bufferbloat and LANs stay tight.
    public static func owdThresholdsMs(
        forBaselineRTTMs baselineRTTMs: Double?,
        owdJitterMs: Double = 0
    ) -> (consecutive: Double, singleFrame: Double) {
        let rtt = (baselineRTTMs?.isFinite == true && (baselineRTTMs ?? 0) > 0) ? (baselineRTTMs ?? 0) : 0
        let jitter = (owdJitterMs.isFinite && owdJitterMs > 0) ? owdJitterMs : 0
        return (
            consecutive: max(25.0, rtt * 0.15, jitter * 3.5),
            singleFrame: max(35.0, rtt * 0.25, jitter * 5.0)
        )
    }

    public enum ResolutionTier: Int, Comparable, Sendable, Equatable {
        case compact = 0 // 1440px video
        case high = 1    // 1920px video
        case ultra = 2   // 2880px video
        case native = 3  // 3840px video

        public static func < (lhs: ResolutionTier, rhs: ResolutionTier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        public var videoMaxLongEdge: Int {
            switch self {
            case .compact: return 1440
            case .high: return 1920
            case .ultra: return 2880
            case .native: return 3840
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
        public let crispJPEGQuality: Double
    }

    public let hint: LinkHint
    public private(set) var bitrateBps: Int
    public private(set) var resolutionTier: ResolutionTier
    public private(set) var baselineRTTMs: Double?

    private var lastVideoRTTMs: Double?
    private var backedOffThisInterval = false
    private var healthyStreakSeconds: TimeInterval = 0
    private var secondsSinceLastBackoff: TimeInterval = .infinity
    private var recoveryTargetBps = 0
    private var pendingTier: ResolutionTier?
    private var pendingTierDuration: TimeInterval = 0

    public init(hint: LinkHint) {
        self.hint = hint
        // Transport only seeds cold-start bitrate before the first ACK arrives; steady-state quality,
        // crisp budgets, and resolution are driven purely by real measured throughput.
        switch hint {
        case .lan:
            self.bitrateBps = 24_000_000
            self.resolutionTier = .native
        case .tailscaleDirect:
            self.bitrateBps = 24_000_000
            self.resolutionTier = .ultra
        case .tailscaleDERP:
            self.bitrateBps = 6_000_000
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

    /// Use acknowledged video throughput + OWD queue delay for probing and early bufferbloat backoff.
    public mutating func update(
        droppedFrames: UInt64,
        queueSaturated: Bool,
        rttMs: Double?,
        elapsedSeconds: TimeInterval,
        deliveredVideoBps: Int = 0,
        deliveryLimited: Bool = false,
        smoothDelivery: Bool = false,
        queueDelayMs: Double? = nil,
        owdConsecutiveElevated: Bool = false,
        owdJitterMs: Double = 0
    ) {
        let dt = max(0.0, elapsedSeconds)

        var severeRTTSpike = false
        var risingDelay = false
        if let rtt = rttMs, rtt > 0, deliveredVideoBps > 0 {
            // Ignore jitter smaller than a frame at the capture rate.
            if let previous = lastVideoRTTMs {
                risingDelay = rtt > 120 && rtt - previous > 1000.0 / 60
            }
            lastVideoRTTMs = rtt
            if let base = baselineRTTMs {
                severeRTTSpike = rtt > max(120.0, base * 2.5)
                // Treat a step to a different path as one spike, not a loss every interval.
                let weight = severeRTTSpike ? 1.0 : (rtt < base ? 0.3 : 0.04)
                baselineRTTMs = base + (rtt - base) * weight
            } else {
                baselineRTTMs = rtt
            }
        }
        let qDelay = queueDelayMs ?? 0
        let owdThresholds = Self.owdThresholdsMs(forBaselineRTTMs: baselineRTTMs ?? rttMs, owdJitterMs: owdJitterMs)
        // Require non-trivial video load (application-limited idle/cursor-hover frames cannot cause
        // self-inflicted congestion, so slashing target bitrate only starves crisp budgets).
        let owdLoadActive = deliveryLimited
            || deliveredVideoBps >= min(bitrateBps / 2, Self.minBitrateBps(for: .compact) / 2)
        // Require either a single spike above singleFrame threshold or 2 consecutive frames above consecutive threshold.
        let owdQueueBuildup = owdLoadActive && (
            qDelay > owdThresholds.singleFrame
            || (owdConsecutiveElevated && qDelay > owdThresholds.consecutive)
        )
        if qDelay > max(15.0, owdThresholds.consecutive * 0.6) {
            risingDelay = true
        }

        // Back off if the ACK window constrains delivery below 80% of target; otherwise probe above 60% utilization.
        let deliveryDeficit = deliveryLimited && deliveredVideoBps > 0 && deliveredVideoBps < bitrateBps * 4 / 5
        let consumingBudget = !deliveryDeficit && deliveredVideoBps >= bitrateBps * 3 / 5
        // A lower resolution may no longer consume the budget, even on a recovered link.
        let recovering = smoothDelivery && bitrateBps < recoveryTargetBps
        if backedOffThisInterval || droppedFrames > 0 || queueSaturated || severeRTTSpike || owdQueueBuildup {
            recordImmediateDrop()
        } else if deliveredVideoBps > 0 && !risingDelay && (consumingBudget || recovering) {
            secondsSinceLastBackoff += dt
            healthyStreakSeconds += dt
            if healthyStreakSeconds >= 2 {
                // Retrace a recent reduction faster than we probe unknown capacity.
                // High RTT alone can fill the ACK window even at the target rate.
                let keepingUp = !deliveryLimited || deliveredVideoBps >= bitrateBps
                if keepingUp && bitrateBps < recoveryTargetBps {
                    bitrateBps = min(Self.maxBitrateBps, min(recoveryTargetBps, bitrateBps + max(1, bitrateBps / 2)))
                    if bitrateBps == recoveryTargetBps || bitrateBps == Self.maxBitrateBps { healthyStreakSeconds = 0 }
                } else {
                    bitrateBps = min(Self.maxBitrateBps, bitrateBps + max(1, bitrateBps / 5))
                    healthyStreakSeconds = 0
                }
            }
        } else {
            // Only follow lower delivery if the ACK window also constrained the stream.
            if deliveryDeficit {
                backOff(deliveredVideoBps: deliveredVideoBps)
            } else {
                secondsSinceLastBackoff += dt
            }
            healthyStreakSeconds = 0
        }
        backedOffThisInterval = false

        // Require a sustained change before resizing the encoder.
        let desiredTier: ResolutionTier
        if bitrateBps >= 20_000_000 && (rttMs ?? 0) < 45.0 {
            desiredTier = .native
        } else if bitrateBps >= 10_000_000 && (rttMs ?? 0) < 80.0 {
            desiredTier = .ultra
        } else if bitrateBps >= 5_000_000 {
            desiredTier = .high
        } else {
            desiredTier = .compact
        }

        if desiredTier == resolutionTier {
            pendingTier = nil
            pendingTierDuration = 0
        } else {
            pendingTierDuration = desiredTier == pendingTier ? pendingTierDuration + dt : dt
            pendingTier = desiredTier
            if pendingTierDuration >= 4.0 {
                resolutionTier = desiredTier
                pendingTier = nil
                pendingTierDuration = 0
            }
        }
    }

    /// Immediate multiplicative backoff when a video frame drop occurs mid-interval.
    public mutating func recordImmediateDrop() {
        guard !backedOffThisInterval else { return }
        backedOffThisInterval = true
        backOff()
    }

    private mutating func backOff(deliveredVideoBps: Int = 0) {
        if healthyStreakSeconds > 0 || bitrateBps >= recoveryTargetBps {
            recoveryTargetBps = bitrateBps
        }
        let prevBps = bitrateBps
        let floorBps = Self.minBitrateBps(for: resolutionTier)
        bitrateBps = max(floorBps, deliveredVideoBps, bitrateBps * 3 / 4)
        healthyStreakSeconds = 0
        // Only re-arm the crispAck ramp-up cooldown when bitrate actually decreased;
        // avoids deadlocking at the 1.0 Mbps floor when fast crisp ACKs prove spare capacity.
        if bitrateBps < prevBps {
            secondsSinceLastBackoff = 0
        }
    }

    /// Incorporates real end-to-end throughput measured from large crisp-tile ACKs (`>= 64 KB`)
    /// so static reading screens also discover true link capacity instead of stalling at cold-start defaults.
    public mutating func recordMeasuredTransfer(bps: Int, rttMs: Double) {
        guard bps > 0, rttMs.isFinite, rttMs > 0 else { return }
        let clamped = min(Self.maxBitrateBps, bps)
        if clamped > bitrateBps {
            if secondsSinceLastBackoff.isInfinite {
                // Cold-start capacity discovery before any congestion backoff has occurred.
                let stepped = bitrateBps + max(1, (clamped - bitrateBps) / 2)
                bitrateBps = min(Self.maxBitrateBps, stepped)
                if bitrateBps > recoveryTargetBps {
                    recoveryTargetBps = bitrateBps
                }
            } else if secondsSinceLastBackoff >= 2.0 {
                // Post-congestion: honor the same 2s cooldown and +20% AIMD step to avoid sawtooth with owdBackoff.
                let stepped = min(clamped, bitrateBps + max(1, bitrateBps / 5))
                bitrateBps = min(Self.maxBitrateBps, stepped)
                secondsSinceLastBackoff = 0
            }
            return
        }
        // Only treat a slower crisp ACK as bandwidth-limited when transfer duration clearly exceeds RTT
        // (avoids mistaking a small RTT-dominated tile on a fast link for low bandwidth).
        let baseRTT = baselineRTTMs ?? 0.0
        if rttMs >= max(250.0, baseRTT * 2.5) && clamped < bitrateBps * 3 / 4 {
            backOff(deliveredVideoBps: clamped)
        }
    }

    public func encodingProfile(quality: QualityMode) -> EncodingProfile {
        let targetBitrate: Int
        switch quality {
        case .crisp:
            targetBitrate = min(Self.maxBitrateBps, bitrateBps + bitrateBps * 15 / 100)
        case .auto:
            targetBitrate = bitrateBps
        }
        // Smooth continuous video quality purely from live target bitrate:
        // 0.72 at <= 4 Mbps -> 0.96 at >= 36 Mbps (+0.02 in .crisp, clamped <= 0.97).
        let rateT = min(1.0, max(0.0, Double(targetBitrate - 4_000_000) / 32_000_000.0))
        let vtQuality = min(0.97, 0.72 + rateT * 0.24 + (quality == .crisp ? 0.02 : 0.0))

        // Smooth continuous crisp PNG/QOI budget, resolution, and JPEG fallback quality driven purely by
        // live bitrate (zero transport or 6 Mbps cliff jumps).
        let budgetT = min(1.0, max(0.0, Double(bitrateBps - 1_500_000) / 8_500_000.0))
        let budgetSec = 0.35 + 1.15 * budgetT
        let pngBudget = max(120_000, min(8_000_000, Int((Double(bitrateBps) / 8.0 * budgetSec).rounded())))
        let patchMaxBytes = min(600_000, max(110_000, bitrateBps / 48))

        let crispEdgeT = min(1.0, max(0.0, Double(bitrateBps - 1_500_000) / 4_500_000.0))
        let crispLongEdge = (Int((1600.0 + (3840.0 - 1600.0) * crispEdgeT).rounded()) / 16) * 16

        let jpegT = min(1.0, max(0.0, Double(bitrateBps - 1_500_000) / 10_500_000.0))
        let jpegQuality = 0.86 + 0.10 * jpegT

        return EncodingProfile(
            videoMaxLongEdge: resolutionTier.videoMaxLongEdge,
            bitrateBps: targetBitrate,
            videoQuality: vtQuality,
            crispMaxLongEdge: crispLongEdge,
            crispPNGBudget: pngBudget,
            microPatchMaxBytes: patchMaxBytes,
            crispJPEGQuality: jpegQuality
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

    enum SkippedFrameState: Sendable, Equatable {
        case none
        case rects(CGRect)
        case fullFrame

        mutating func merge(dirtyRects: [CGRect]) {
            if case .fullFrame = self { return }
            if dirtyRects.isEmpty {
                self = .fullFrame
                return
            }
            var union: CGRect = {
                if case .rects(let existing) = self { return existing }
                return .null
            }()
            for r in dirtyRects where r.width > 0 && r.height > 0 {
                union = union.union(r)
            }
            if union.isNull || union.isEmpty {
                self = .fullFrame
            } else {
                self = .rects(union)
            }
        }
    }

    struct State {
        var nextFrameId: UInt32 = 1
        var inFlightDynamic: [(id: UInt32, sentAt: Date, sentTimeUs: UInt64, videoBytes: Int)] = []
        var inFlightCrisp: [(id: UInt32, sentAt: Date, bytes: Int)] = []
        var skippedFrame: SkippedFrameState = .none
        var acknowledgedVideoBytes = 0
        var acknowledgedVideoFrames = 0
        var burstVideoBytes = 0
        var burstStartAt: Date? = nil
        var burstLastAckAt: Date? = nil
        var minOWDOffsetUs: Int64? = nil
        var minOWDUpdatedAt: Date? = nil
        var nextWindowMinOWDOffsetUs: Int64? = nil
        var lastVideoOWDOffsetUs: Int64? = nil
        var owdJitterMs: Double = 0
        var lastCrispTransferEndedAt: Date? = nil
        var intervalMaxQueueDelayMs: Double? = nil
        var consecutiveElevatedOWDFrames: Int = 0
        var intervalOWDConsecutiveElevated: Bool = false
        var lastEncodedVideoCodec: HardwareVideoCodec? = nil
        enum CodecFallbackLevel: Int, Comparable, Sendable, Equatable {
            case none = 0
            case standardHEVC = 1
            case h264 = 2

            static func < (lhs: Self, rhs: Self) -> Bool {
                lhs.rawValue < rhs.rawValue
            }
        }

        var consecutiveEncodeFailures: Int = 0
        var codecFallbackLevel: CodecFallbackLevel = .none
        var lastVideoSkipSnapshot: UInt64 = 0
        var videoStalled = false
        var stalledLastInterval = false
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
        var requestedCursorVisible: Bool? = nil
        var needsCrisp: Bool = true
        /// Tracks the `frameId` of a micro-dirty patch currently parked unsent in `session.pendingCrisp`
        /// so an overwrite evicts it from `inFlightDynamic` immediately instead of stalling for 1.5s.
        var pendingMicroDirtyFrameId: UInt32? = nil
        /// Tracks the `frameId` of a full crisp tile currently parked unsent in `session.pendingCrisp`
        /// so eviction/discard removes it from `inFlightCrisp` immediately without blinding OWD control.
        var pendingCrispTileFrameId: UInt32? = nil
        var crispScheduledToken: UInt64 = 0
        var pendingForcedCrisp: Bool = false
        var firstUnflushedInputAt: Date? = nil
        var patchesSinceSnapshot: CGRect = .null
        /// Frames skipped before encoding due to the ACK window or a queued packet.
        var windowFullSkips: UInt64 = 0
        /// Video-only subset of `windowFullSkips` (excludes micro-dirty patch pacing so patch skips
        /// never mark low-rate video as `deliveryLimited` and trigger silent `deliveryDeficit` backoff).
        var videoWindowFullSkips: UInt64 = 0
        /// Genuine outbound send rejections (distinct from high-RTT window pacing).
        var genuineSendDrops: UInt64 = 0
        var lastAdaptiveDropSnapshot: UInt64 = 0
        var lastAdaptiveUpdateAt: Date = Date()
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
        var lastLoggedCodec: String?
        var lastLoggedTier: AdaptiveLinkController.ResolutionTier?

        mutating func requestCrisp() -> UInt64 {
            needsCrisp = true
            crispScheduledToken &+= 1
            return crispScheduledToken
        }
    }

    let session: any ClientSession
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let crispTimer: DispatchSourceTimer
    private let videoEncoderLock = OSAllocatedUnfairLock<HardwareVideoEncoder?>(initialState: nil)
    private let diagnosticLog: DiagnosticLog?

    init(session: any ClientSession, initialQuality: QualityMode, tailscaleRelay: String = "unavailable",
         crispQueue: DispatchQueue = .global(), diagnosticLog: DiagnosticLog? = nil) {
        self.session = session
        self.diagnosticLog = diagnosticLog
        crispTimer = DispatchSource.makeTimerSource(queue: crispQueue)
        crispTimer.activate()
        let isTailscale = (session.wireTransport == "tailscale")
        self.lock.withLock { state in
            state.qualityMode = initialQuality
            state.adaptiveLink = AdaptiveLinkController(isTailscale: isTailscale, tailscaleRelay: tailscaleRelay)
            state.lastLoggedTier = state.adaptiveLink.resolutionTier
        }
    }

    func currentDiagnosticSummary() -> String {
        lock.withLock { state in
            let fpsStr = state.lastMeasuredFPS.map { String(format: "%.1f", $0) } ?? "-"
            let rttStr = state.lastMeasuredRTTMs.map { "\(Int($0.rounded()))ms" } ?? "-"
            let targetMbps = String(format: "%.1f", Double(state.adaptiveLink.bitrateBps) / 1_000_000.0)
            return "codec=\(state.activeCodec) tier=\(state.adaptiveLink.resolutionTier.videoMaxLongEdge)p target=\(targetMbps)Mbps fps=\(fpsStr) rtt=\(rttStr) drops=\(state.genuineSendDrops) skips=\(state.windowFullSkips)"
        }
    }

    func currentEncodingProfile(quality: QualityMode? = nil) -> AdaptiveLinkController.EncodingProfile {
        lock.withLock { state in
            state.adaptiveLink.encodingProfile(quality: quality ?? state.qualityMode)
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

    var lastEncodedVideoCodec: HardwareVideoCodec? {
        lock.withLock { $0.lastEncodedVideoCodec }
    }

    func applyClientCapabilities(_ caps: ClientHelloCapabilities) {
        lock.withLock { state in
            state.capabilities = caps
            state.hasSentInitialBaseFrame = false
            state.hasActiveCrispScreen = false
            state.forceNextKeyframe = true
            // Clear stale pre-negotiation in-flight entries so the negotiated IDR keyframe is never dropped.
            state.inFlightDynamic.removeAll()
            state.skippedFrame = .none
            if caps.webcodecs {
                state.activeCodec = RemoteEngine.preferredVideoCodec(for: caps).statsCodecName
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
            state.inFlightCrisp.removeAll()
            state.skippedFrame = .none
            state.pendingMicroDirtyFrameId = nil
            state.pendingCrispTileFrameId = nil
            state.lastCursorMessage = nil
            state.burstVideoBytes = 0
            state.burstStartAt = nil
            state.burstLastAckAt = nil
            state.intervalMaxQueueDelayMs = nil
            state.lastVideoOWDOffsetUs = nil
            // Keep learned link `owdJitterMs` across display/window switches on the same transport.
            state.lastCrispTransferEndedAt = nil
            state.consecutiveElevatedOWDFrames = 0
            state.intervalOWDConsecutiveElevated = false
            state.lastEncodedVideoCodec = nil
            state.consecutiveEncodeFailures = 0
            state.pendingForcedCrisp = false
            state.firstUnflushedInputAt = nil
        }
        videoEncoderLock.withLock { $0?.requestKeyframe() }
    }

    var isStandardHEVCFallbackActive: Bool {
        lock.withLock { $0.codecFallbackLevel >= .standardHEVC }
    }

    var isH264FallbackActive: Bool {
        lock.withLock { $0.codecFallbackLevel == .h264 }
    }

    /// Records a VideoToolbox encode failure and escalates codec fallback at most once per rung
    /// (`.hevc444`/`.hevc422` -> `.hevc` -> `.h264`) after 3 consecutive failures, returning the newly
    /// entered fallback codec when an encoder reset is warranted, or `nil` to prevent infinite reset loops.
    @discardableResult
    func recordEncodeFailure(currentCodec: HardwareVideoCodec = .hevc444) -> HardwareVideoCodec? {
        lock.withLock { state in
            state.consecutiveEncodeFailures += 1
            guard state.consecutiveEncodeFailures >= 3 else { return nil }
            state.consecutiveEncodeFailures = 0

            if (currentCodec == .hevc444 || currentCodec == .hevc422), state.codecFallbackLevel < .standardHEVC {
                state.codecFallbackLevel = .standardHEVC
                return .hevc
            }
            if currentCodec == .hevc, state.codecFallbackLevel < .h264 {
                state.codecFallbackLevel = .h264
                return .h264
            }
            return nil
        }
    }

    func recordEncodeSuccess(bitrateBps: Int) {
        lock.withLock { state in
            state.consecutiveEncodeFailures = 0
            if state.codecFallbackLevel != .none && bitrateBps >= 4_000_000 {
                state.codecFallbackLevel = .none
            }
        }
    }

    func forceKeyframeAfterDrop() {
        lock.withLock { $0.forceNextKeyframe = true }
        videoEncoderLock.withLock { $0?.requestKeyframe() }
    }

    func takeVideoFrameOptions() -> (forceKeyframe: Bool, paced: Bool) {
        lock.withLock { state in
            defer { state.videoStalled = false }
            return (state.forceNextKeyframe, state.videoStalled || state.stalledLastInterval)
        }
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
                state.skippedFrame = .none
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

    func setRequestedCursorVisible(_ visible: Bool) {
        lock.withLock { state in
            state.requestedCursorVisible = visible
            if !visible {
                state.lastCursorMessage = nil
            }
        }
    }

    var requestedCursorVisible: Bool? {
        lock.withLock { $0.requestedCursorVisible }
    }

    func shouldSendCursor(_ msg: CursorUpdateMessage) -> Bool {
        lock.withLock { state in
            guard state.capabilities.decoupledCursor else { return false }
            if state.requestedCursorVisible == false { return false }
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
        crispTimer.cancel()
        videoEncoderLock.withLock { enc in
            enc?.reset()
            enc = nil
        }
    }

    func setViewport(_ rect: ViewportRect) -> UInt64 {
        lock.withLock { state in
            state.viewport = rect.clamped()
            return state.requestCrisp()
        }
    }

    func setQualityMode(_ mode: QualityMode) -> UInt64 {
        lock.withLock { state in
            state.qualityMode = mode
            return state.requestCrisp()
        }
    }

    func markForcedCrispPending() {
        lock.withLock { $0.pendingForcedCrisp = true }
    }

    var hasPendingForcedCrisp: Bool {
        lock.withLock { $0.pendingForcedCrisp }
    }

    func bumpCrispToken() -> UInt64 {
        lock.withLock { $0.requestCrisp() }
    }

    /// Computes a bounded crisp-settle delay after keyboard/prompt/paste input:
    /// coalesces rapid typing bursts using `baseDelayMs`, while capping continuous key-repeat wait
    /// at `maxCoalesceMs` (default 180 ms) so repeated Backspace presses always produce visible progress.
    func recordInputCrispDelayMs(
        baseDelayMs: Int,
        now: Date = Date(),
        maxCoalesceMs: Int = 180
    ) -> Int {
        lock.withLock { state in
            if let first = state.firstUnflushedInputAt {
                let elapsedMs = now.timeIntervalSince(first) * 1000.0
                if elapsedMs >= Double(maxCoalesceMs) {
                    state.firstUnflushedInputAt = now
                    return min(baseDelayMs, 35)
                }
                return baseDelayMs
            }
            state.firstUnflushedInputAt = now
            return baseDelayMs
        }
    }

    // Rearm one deadline per session. A late caller must not replace a newer request.
    func scheduleCrisp(token: UInt64, delayMs: Int, send: @escaping @Sendable () -> Void) {
        lock.withLock { state in
            guard token == state.crispScheduledToken, !state.isPiPModeActive else { return }
            crispTimer.setEventHandler(handler: send)
            crispTimer.schedule(deadline: .now() + .milliseconds(delayMs))
        }
    }

    func shouldEmitCrisp(forToken token: UInt64) -> Bool {
        lock.withLock { state in
            state.crispScheduledToken == token && state.needsCrisp
        }
    }

    var currentBitrateBps: Int {
        lock.withLock { $0.adaptiveLink.bitrateBps }
    }

    var currentRTTMs: Double? {
        lock.withLock { $0.lastMeasuredRTTMs } ?? session.lastRTTMs
    }

    var inFlightDynamicCount: Int {
        lock.withLock { $0.inFlightDynamic.count }
    }

    var windowFullSkipCount: UInt64 {
        lock.withLock { $0.windowFullSkips }
    }

    /// Reserves an in-flight dynamic frame slot, coalescing skipped dirty regions when paced so the
    /// trailing frame can be flushed immediately on the next ACK instead of stalling until crisp settle.
    /// Deliberately does NOT count window-full pacing skips as congestion drops in `AdaptiveLinkController`!
    func reserveDynamicFrameWithSkipped(
        dirtyRects: [CGRect],
        now: Date = Date(),
        sentTimeUs: UInt64 = DispatchTime.now().uptimeNanoseconds / 1_000,
        microDirtyDisplaySize: CGSize? = nil,
        microDirtyPadding: CGFloat = 2
    ) -> (frameId: UInt32, priorSkipped: SkippedFrameState)? {
        let videoQueued = session.hasPendingVideo
        let crispQueued = session.hasPendingCrisp
        let sessionRTT = session.lastRTTMs
        return lock.withLock { state in
            let rtt = state.lastMeasuredRTTMs ?? sessionRTT
            let expirySeconds = RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: rtt)
            let reserved = state.inFlightDynamic.count
            state.inFlightDynamic.removeAll { now.timeIntervalSince($0.sentAt) > expirySeconds }
            let wantsCrispPatch: Bool = {
                guard let displaySize = microDirtyDisplaySize,
                      state.skippedFrame != .fullFrame else { return false }
                var combined = dirtyRects
                if case .rects(let prior) = state.skippedFrame, !combined.isEmpty {
                    combined.append(prior)
                }
                return ImageIOFrameEncoder.unionMicroDirtyRect(
                    combined,
                    displayW: Int(displaySize.width),
                    displayH: Int(displaySize.height),
                    maxAreaRatio: 0.15,
                    padding: microDirtyPadding
                ) != nil
            }()
            // Ordinary ACK pacing on a long path still earns its full frame budget.
            if (!wantsCrispPatch && videoQueued) || state.inFlightDynamic.count < reserved {
                state.videoStalled = true
            }
            let maxInFlight = RemoteEngine.maxInFlightDynamic(forRTTMs: rtt)
            let queueBlocked = wantsCrispPatch ? crispQueued : videoQueued
            // Skip before encoding. Discarding an encoded reference would force another keyframe,
            // and pacing micro-dirty patches avoids overwriting pending crisp tiles or spinning at 60fps.
            if queueBlocked || state.inFlightDynamic.count >= maxInFlight {
                state.windowFullSkips += 1
                if !wantsCrispPatch {
                    state.videoWindowFullSkips += 1
                }
                state.skippedFrame.merge(dirtyRects: dirtyRects)
                return nil
            }
            let prior = state.skippedFrame
            state.skippedFrame = .none
            let id = state.nextFrameId
            state.nextFrameId &+= 1
            if state.nextFrameId == 0 { state.nextFrameId = 1 }
            state.inFlightDynamic.append((id: id, sentAt: now, sentTimeUs: sentTimeUs, videoBytes: 0))
            return (id, prior)
        }
    }

    @discardableResult
    func deferMicroDirtyPatch(frameId: UInt32, dirtyRects: [CGRect]) -> Bool {
        lock.withLock { state in
            state.inFlightDynamic.removeAll { $0.id == frameId }
            if state.pendingMicroDirtyFrameId == frameId {
                state.pendingMicroDirtyFrameId = nil
            }
            state.windowFullSkips += 1
            state.skippedFrame.merge(dirtyRects: dirtyRects)
            return state.inFlightDynamic.isEmpty && state.inFlightCrisp.isEmpty
        }
    }

    /// Stamps the exact post-encode wire dispatch moment (`sentAt` / `sentTimeUs`) right before `session.sendBinary`,
    /// keeping Mac VideoToolbox/QOI encode duration completely out of network RTT and OWD queuing delay!
    func markDynamicDispatchTime(
        frameId: UInt32,
        videoBytes: Int? = nil,
        now: Date = Date(),
        sentTimeUs: UInt64 = DispatchTime.now().uptimeNanoseconds / 1_000
    ) {
        lock.withLock { state in
            if let index = state.inFlightDynamic.firstIndex(where: { $0.id == frameId }) {
                state.inFlightDynamic[index].sentAt = now
                state.inFlightDynamic[index].sentTimeUs = sentTimeUs
                if let videoBytes {
                    state.inFlightDynamic[index].videoBytes = videoBytes
                    if state.burstStartAt == nil && videoBytes > 0 {
                        state.burstStartAt = now
                    }
                }
            }
        }
    }

    func beginCrispSnapshot() -> UInt32 {
        lock.withLock { state in
            state.patchesSinceSnapshot = .null
            let id = state.nextFrameId
            state.nextFrameId &+= 1
            if state.nextFrameId == 0 { state.nextFrameId = 1 }
            return id
        }
    }

    func registerCrispInFlight(frameId: UInt32, bytes: Int, now: Date = Date()) {
        guard bytes >= 64_000 else { return }
        lock.withLock { state in
            state.inFlightCrisp.removeAll { now.timeIntervalSince($0.sentAt) > 10.0 }
            if state.inFlightCrisp.count >= 8 {
                state.inFlightCrisp.removeFirst()
            }
            state.inFlightCrisp.append((id: frameId, sentAt: now, bytes: bytes))
        }
    }

    func unregisterCrispInFlight(frameId: UInt32) {
        lock.withLock { state in
            state.inFlightCrisp.removeAll { $0.id == frameId }
        }
    }

    func recordDynamicSent(
        frameId: UInt32,
        bytes: Int,
        accepted: Bool,
        codec: String,
        encodeMs: Double?,
        videoCodec: HardwareVideoCodec? = nil,
        discardedPendingCrisp: Bool = false
    ) -> UInt64 {
        lock.withLock { state in
            if discardedPendingCrisp {
                if let evictedPatchId = state.pendingMicroDirtyFrameId {
                    state.inFlightDynamic.removeAll { $0.id == evictedPatchId }
                    state.pendingMicroDirtyFrameId = nil
                }
                if let evictedTileId = state.pendingCrispTileFrameId {
                    state.inFlightCrisp.removeAll { $0.id == evictedTileId }
                    state.pendingCrispTileFrameId = nil
                }
            }
            if !accepted {
                state.inFlightDynamic.removeAll { $0.id == frameId }
                if bytes > 0 {
                    state.genuineSendDrops += 1
                    state.adaptiveLink.recordImmediateDrop()
                }
                return state.crispScheduledToken
            }
            let codecChanged = (state.lastLoggedCodec != codec)
            if codecChanged {
                state.lastLoggedCodec = codec
            }
            state.hasSentInitialBaseFrame = true
            // Full-screen video or full-screen JPEG replaces the crisp Retina layer until motion settles.
            state.hasActiveCrispScreen = false
            state.activeCodec = codec
            if let videoCodec {
                state.lastEncodedVideoCodec = videoCodec
            }
            if codecChanged {
                let targetKbps = state.adaptiveLink.bitrateBps / 1000
                diagnosticLog?.recordMilestone("video", "codec=\(codec) target=\(targetKbps)kbps")
            }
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
            return state.requestCrisp()
        }
    }

    /// Only a missed patch requires a new refresh. Clean patches leave the current deadline intact.
    @discardableResult
    func recordMicroDirtyPatchSent(
        frameId: UInt32,
        bytes: Int,
        accepted: Bool,
        dirtyRect: CGRect,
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
                return state.requestCrisp()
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
            // Keep patches flowing during PNG encoding. Reapply their combined
            // area once if the new tile would otherwise cover more recent pixels.
            if state.needsCrisp {
                state.patchesSinceSnapshot = state.patchesSinceSnapshot.union(dirtyRect)
            }
            return overwrotePendingCrisp ? state.requestCrisp() : nil
        }
    }

    @discardableResult
    func recordCrispSent(
        frameId: UInt32 = 0,
        bytes: Int,
        crispMs: Double?,
        token: UInt64,
        queuedInPendingCrisp: Bool = false,
        overwrotePendingCrisp: Bool = false
    ) -> CGRect? {
        lock.withLock { state in
            if overwrotePendingCrisp {
                if let evictedPatchId = state.pendingMicroDirtyFrameId {
                    state.inFlightDynamic.removeAll { $0.id == evictedPatchId }
                }
                if let evictedTileId = state.pendingCrispTileFrameId {
                    state.inFlightCrisp.removeAll { $0.id == evictedTileId }
                }
            }
            state.pendingMicroDirtyFrameId = nil
            state.pendingCrispTileFrameId = (queuedInPendingCrisp && frameId != 0) ? frameId : nil
            state.lastCrispBytes = bytes
            if let crispMs {
                state.lastCrispMs = (crispMs * 10.0).rounded() / 10.0
            }
            state.windowFrameCount += 1
            state.windowByteCount += bytes
            guard token == state.crispScheduledToken else { return nil }
            state.hasActiveCrispScreen = true
            state.needsCrisp = false
            state.pendingForcedCrisp = false
            let priorSkipped = state.skippedFrame
            state.skippedFrame = .none
            state.firstUnflushedInputAt = nil
            var catchUp = state.patchesSinceSnapshot
            switch priorSkipped {
            case .none:
                break
            case .rects(let r):
                catchUp = catchUp.isNull ? r : catchUp.union(r)
            case .fullFrame:
                // A full-frame skip happened while this crisp snapshot was encoding; returning `.infinite`
                // exceeds Path 0's 15% area limit and cleanly triggers a follow-up crisp refresh.
                catchUp = .infinite
            }
            return catchUp.isNull ? nil : catchUp
        }
    }

    @discardableResult
    func handleAck(frameId: UInt32, recvTimeUs: UInt64? = nil, now: Date = Date()) -> SkippedFrameState? {
        let videoQueued = session.hasPendingVideo
        let crispQueued = session.hasPendingCrisp
        let sessionRTT = session.lastRTTMs
        return lock.withLock { state in
            if state.pendingMicroDirtyFrameId == frameId {
                state.pendingMicroDirtyFrameId = nil
            }
            if state.pendingCrispTileFrameId == frameId {
                state.pendingCrispTileFrameId = nil
            }
            let crispExpiry = RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: state.lastMeasuredRTTMs ?? sessionRTT)
            state.inFlightCrisp.removeAll { now.timeIntervalSince($0.sentAt) > crispExpiry }
            if let crispIdx = state.inFlightCrisp.firstIndex(where: { $0.id == frameId }) {
                let crisp = state.inFlightCrisp.remove(at: crispIdx)
                state.lastCrispTransferEndedAt = now
                let elapsedSec = max(0.015, now.timeIntervalSince(crisp.sentAt))
                if crisp.bytes >= 64_000 {
                    let prevBps = state.adaptiveLink.bitrateBps
                    let transferBps = Int(Double(crisp.bytes * 8) / elapsedSec)
                    state.adaptiveLink.recordMeasuredTransfer(bps: transferBps, rttMs: elapsedSec * 1000.0)
                    let newBps = state.adaptiveLink.bitrateBps
                    if newBps != prevBps {
                        diagnosticLog?.record("link", "crispAck bytes=\(crisp.bytes) est=\(transferBps / 1000)kbps target=\(prevBps / 1000)->\(newBps / 1000)kbps")
                    }
                }
            }
            if let idx = state.inFlightDynamic.firstIndex(where: { $0.id == frameId }) {
                let frame = state.inFlightDynamic.remove(at: idx)
                if frame.videoBytes > 0 {
                    state.acknowledgedVideoBytes += frame.videoBytes
                    state.acknowledgedVideoFrames += 1
                    state.burstVideoBytes += frame.videoBytes
                    if state.burstStartAt == nil { state.burstStartAt = frame.sentAt }
                    state.burstLastAckAt = now
                }
                let rtt = max(0.5, now.timeIntervalSince(frame.sentAt) * 1000.0)
                // Only measure OWD queuing delay on clean video frames not overlapping large crisp transfers
                // (avoids mistaking 277KB crisp serialization or micro-dirty patch queuing for video congestion).
                let crispOverlapped = !state.inFlightCrisp.isEmpty
                    || (state.lastCrispTransferEndedAt.map { $0 >= frame.sentAt } ?? false)
                if frame.videoBytes > 0, !crispOverlapped, let recvUs = recvTimeUs, frame.sentTimeUs > 0 {
                    let rawOWD = Int64(bitPattern: recvUs) &- Int64(bitPattern: frame.sentTimeUs)
                    var clockReanchored = false
                    if let minOWD = state.minOWDOffsetUs {
                        let baselineAge = state.minOWDUpdatedAt.map { now.timeIntervalSince($0) } ?? 0
                        if baselineAge >= 10.0 {
                            let promoted = min(state.nextWindowMinOWDOffsetUs ?? rawOWD, rawOWD)
                            state.minOWDOffsetUs = promoted
                            state.minOWDUpdatedAt = now
                            state.nextWindowMinOWDOffsetUs = nil
                            state.consecutiveElevatedOWDFrames = 0
                            state.lastVideoOWDOffsetUs = rawOWD
                            clockReanchored = true
                            if !state.intervalOWDConsecutiveElevated {
                                state.intervalMaxQueueDelayMs = nil
                            }
                        } else if rawOWD <= minOWD {
                            state.minOWDOffsetUs = rawOWD
                            state.minOWDUpdatedAt = now
                            state.nextWindowMinOWDOffsetUs = nil
                            state.consecutiveElevatedOWDFrames = 0
                            if !state.intervalOWDConsecutiveElevated {
                                state.intervalMaxQueueDelayMs = nil
                            }
                        } else {
                            if baselineAge >= 5.0 {
                                if let cand = state.nextWindowMinOWDOffsetUs {
                                    if rawOWD < cand { state.nextWindowMinOWDOffsetUs = rawOWD }
                                } else {
                                    state.nextWindowMinOWDOffsetUs = rawOWD
                                }
                            }
                            let queueMs = Double(rawOWD &- minOWD) / 1000.0
                            if queueMs <= 2.0 {
                                state.minOWDUpdatedAt = now
                                state.nextWindowMinOWDOffsetUs = nil
                                state.consecutiveElevatedOWDFrames = 0
                                if !state.intervalOWDConsecutiveElevated {
                                    state.intervalMaxQueueDelayMs = nil
                                }
                            } else if queueMs > rtt + 5.0 {
                                // Physical invariant: forward queuing delay cannot exceed the frame's own single-clock RTT.
                                // Re-anchor immediately to absorb cross-device clock skew/sleep jumps on healthy links.
                                state.minOWDOffsetUs = rawOWD
                                state.minOWDUpdatedAt = now
                                state.nextWindowMinOWDOffsetUs = nil
                                state.consecutiveElevatedOWDFrames = 0
                                state.lastVideoOWDOffsetUs = rawOWD
                                clockReanchored = true
                                if !state.intervalOWDConsecutiveElevated {
                                    state.intervalMaxQueueDelayMs = nil
                                }
                            } else if queueMs.isFinite && queueMs < 5000.0 {
                                let owdThresholds = AdaptiveLinkController.owdThresholdsMs(
                                    forBaselineRTTMs: state.adaptiveLink.baselineRTTMs ?? state.lastMeasuredRTTMs ?? rtt,
                                    owdJitterMs: state.owdJitterMs
                                )
                                if queueMs > owdThresholds.consecutive {
                                    state.intervalMaxQueueDelayMs = max(state.intervalMaxQueueDelayMs ?? 0.0, queueMs)
                                    state.consecutiveElevatedOWDFrames += 1
                                    if state.consecutiveElevatedOWDFrames >= 2 {
                                        state.intervalOWDConsecutiveElevated = true
                                    }
                                } else {
                                    state.consecutiveElevatedOWDFrames = 0
                                    if !state.intervalOWDConsecutiveElevated {
                                        // Preserve moderate rising-delay guard band ([0.6x, 1.0x]) to pause upward probing,
                                        // while clearing drained single-frame spikes so they cannot fire false owdBackoff.
                                        let risingFloor = max(15.0, owdThresholds.consecutive * 0.6)
                                        state.intervalMaxQueueDelayMs = queueMs > risingFloor ? queueMs : nil
                                    }
                                }
                            }
                        }
                    } else {
                        state.minOWDOffsetUs = rawOWD
                        state.minOWDUpdatedAt = now
                        state.nextWindowMinOWDOffsetUs = nil
                    }
                    if !clockReanchored {
                        if let prevOWD = state.lastVideoOWDOffsetUs {
                            let deltaMs = abs(Double(rawOWD &- prevOWD)) / 1000.0
                            if deltaMs.isFinite && deltaMs < 5000.0 {
                                state.owdJitterMs += (deltaMs - state.owdJitterMs) / 16.0
                            }
                        }
                        state.lastVideoOWDOffsetUs = rawOWD
                    }
                }
                if let prev = state.lastMeasuredRTTMs {
                    state.lastMeasuredRTTMs = prev * 0.7 + rtt * 0.3
                } else {
                    state.lastMeasuredRTTMs = rtt
                }
                session.recordRTT(ms: state.lastMeasuredRTTMs ?? rtt)
            }
            guard state.skippedFrame != .none else { return nil }
            let pendingIsPatch = state.hasActiveCrispScreen && state.skippedFrame != .fullFrame
            if pendingIsPatch ? crispQueued : videoQueued { return nil }
            let rtt = state.lastMeasuredRTTMs ?? sessionRTT
            let maxInFlight = RemoteEngine.maxInFlightDynamic(forRTTMs: rtt)
            guard state.inFlightDynamic.count < maxInFlight else { return nil }
            let pending = state.skippedFrame
            state.skippedFrame = .none
            return pending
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

    func sampleStats(now: Date = Date()) -> MetricsSnapshot {
        let queueSaturated = session.isOutboundQueueSaturated
        let videoQueued = session.hasPendingVideo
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
            // Count pacing separately from actual drops.
            let adaptiveElapsed = now.timeIntervalSince(state.lastAdaptiveUpdateAt)
            if adaptiveElapsed >= 0.5 {
                let deltaDrops = state.genuineSendDrops - state.lastAdaptiveDropSnapshot
                state.lastAdaptiveDropSnapshot = state.genuineSendDrops
                state.lastAdaptiveUpdateAt = now
                let wallDelivered = Int(Double(state.acknowledgedVideoBytes) * 8 / adaptiveElapsed)
                let frames = state.acknowledgedVideoFrames
                let burstDelivered: Int = {
                    guard frames >= 2,
                          state.burstVideoBytes > 0,
                          let start = state.burstStartAt,
                          let end = state.burstLastAckAt else {
                        return 0
                    }
                    let span = max(0.05, end.timeIntervalSince(start))
                    return min(AdaptiveLinkController.maxBitrateBps, Int(Double(state.burstVideoBytes) * 8 / span))
                }()
                let delivered = max(wallDelivered, burstDelivered)
                let skips = state.videoWindowFullSkips - state.lastVideoSkipSnapshot
                // Patches share the window, but only outstanding video can stall video delivery.
                let window = RemoteEngine.maxInFlightDynamic(forRTTMs: bestRTT)
                let waitingForVideo = state.inFlightDynamic.contains { $0.videoBytes > 0 }
                let stalled = frames == 0 && skips > 0 && (videoQueued || (waitingForVideo && skips >= UInt64(window)))
                let prevBps = state.adaptiveLink.bitrateBps
                let prevTier = state.lastLoggedTier
                let owdQueueMs = state.intervalMaxQueueDelayMs
                let owdConsecutive = state.intervalOWDConsecutiveElevated
                let owdJitter = state.owdJitterMs
                state.adaptiveLink.update(
                    droppedFrames: deltaDrops,
                    queueSaturated: (queueSaturated && frames > 0) || (stalled && !state.stalledLastInterval),
                    rttMs: bestRTT,
                    elapsedSeconds: adaptiveElapsed,
                    deliveredVideoBps: delivered,
                    deliveryLimited: frames >= 2 && skips >= UInt64(frames),
                    smoothDelivery: frames >= window && skips < UInt64(window),
                    queueDelayMs: owdQueueMs,
                    owdConsecutiveElevated: owdConsecutive,
                    owdJitterMs: owdJitter
                )
                let newBps = state.adaptiveLink.bitrateBps
                let newTier = state.adaptiveLink.resolutionTier
                let owdThresholds = AdaptiveLinkController.owdThresholdsMs(
                    forBaselineRTTMs: state.adaptiveLink.baselineRTTMs ?? bestRTT,
                    owdJitterMs: owdJitter
                )
                if let q = owdQueueMs, (q > owdThresholds.singleFrame || (owdConsecutive && q > owdThresholds.consecutive)), newBps < prevBps {
                    diagnosticLog?.record("link", String(format: "owdBackoff queue=%.1fms consec=%@ target=%d->%dkbps", q, owdConsecutive ? "true" : "false", prevBps / 1000, newBps / 1000))
                }
                if prevTier != newTier {
                    state.lastLoggedTier = newTier
                    diagnosticLog?.record("link", "tier=\(newTier.videoMaxLongEdge)p target=\(newBps / 1000)kbps")
                }
                state.stalledLastInterval = stalled
                state.lastVideoSkipSnapshot = state.videoWindowFullSkips
                state.acknowledgedVideoFrames = 0
                state.acknowledgedVideoBytes = 0
                state.burstVideoBytes = 0
                state.burstStartAt = nil
                state.burstLastAckAt = nil
                state.intervalMaxQueueDelayMs = nil
                state.intervalOWDConsecutiveElevated = false
            }
            return MetricsSnapshot(
                fps: state.lastMeasuredFPS,
                rttMs: bestRTT.map { Int($0.rounded()) },
                bitrateKbps: state.lastMeasuredBitrateKbps,
                lastFrameBytes: state.lastFrameBytes,
                lastCrispBytes: state.lastCrispBytes,
                droppedFrames: state.genuineSendDrops,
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
    @Published public private(set) var isVirtualDisplayActive: Bool = false
    @Published public private(set) var isWindowFocusModeEnabled: Bool = false {
        didSet {
            let enabled = isWindowFocusModeEnabled
            focusOverlayLock.withLock { $0.focusMode = enabled }
        }
    }
    @Published public private(set) var isShowingFocusOverlay: Bool = false {
        didSet {
            let showing = isShowingFocusOverlay
            focusOverlayLock.withLock { $0.showingOverlay = showing }
        }
    }
    @Published public private(set) var isPiPModeActive: Bool = false
    @Published public private(set) var isAudioEnabled: Bool = false
    @Published public private(set) var isPrivacyModeEnabled: Bool = false
    @Published public private(set) var isAutoLockOnDisconnectEnabled: Bool = false
    @Published public private(set) var isMicDriverInstalled: Bool = false
    @Published public private(set) var isMicEnabled: Bool = false
    @Published public private(set) var isUpdatingMicDriver: Bool = false
    @Published public private(set) var micDriverActionError: String? = nil

    public let isMockMode: Bool
    public let authStore: AuthStore
    public let diagnosticLog: DiagnosticLog
    public let diagnosticStore: DiagnosticRecordStore?
    private var diagnosticSessionID: String = DiagnosticRecordStore.makeSessionID()
    private var hasSeenClientDiagnosticSession: Bool = false
    private var activeQUICPort: UInt16?

    // MARK: - Modular Components

    private let server: WebSocketServer
    private let quicServer: QUICServer
    private let appSwitcher: AppSwitcher
    private let captureSource: any CaptureSource
    private let frameEncoder: any FrameEncoder
    private let inputHandler: any InputHandler
    private let inputFocusProbe: InputFocusProbe
    private let sleepPreventer: SleepPreventer
    private let virtualDisplayManager = VirtualDisplayManager()
    private let windowFocusManager: WindowFocusManager
    private let audioEncoder = AudioEncoder()
    private let audioMuter: MacAudioMuter
    private let virtualMicBridge: VirtualMicBridge
    private let privacyCurtain: PrivacyCurtainController
    private let fileDropReceiver: FileDropReceiver
    private let audioFrameCounter = OSAllocatedUnfairLock<UInt32>(initialState: 0)

    private let encodeQueue = DispatchQueue(label: "com.sunwujie.justremote.encode", qos: .userInteractive)
    /// Dedicated crisp-tile queue decoupled from 60fps video encoding and network ping/pong so LAN RTT stays <10ms!
    private let crispQueue = DispatchQueue(label: "com.sunwujie.justremote.crisp", qos: .userInitiated)
    /// Strictly single active client session tracker (avoids per-frame dictionary/array heap allocations at 60fps/47Hz).
    private let trackerLock = OSAllocatedUnfairLock<ClientStreamTracker?>(initialState: nil)
    private let snapshotLock: OSAllocatedUnfairLock<SharedEngineSnapshot>
    private let lastBoundsSyncLock = OSAllocatedUnfairLock(initialState: Date.distantPast)
    private let lastCursorNormLock = OSAllocatedUnfairLock(initialState: CGPoint(x: 0.5, y: 0.5))
    private let lastLeftMouseDownNormLock = OSAllocatedUnfairLock<CGPoint?>(initialState: nil)
    private var statsTask: Task<Void, Never>?
    private var networkRefreshTask: Task<Void, Never>?
    private var cursorSyncTask: Task<Void, Never>?
    private static let autoLockOnDisconnectDefaultsKey = "JustRemote.autoLockOnDisconnect"
    private let autoLockGraceSeconds: TimeInterval
    private let lockScreenAction: (@MainActor () -> Void)?
    private var autoLockGraceTask: Task<Void, Never>?
    private var inputFocusPollTask: Task<Void, Never>?
    private var clipboardWatcherTask: Task<Void, Never>?
    private var lastPasteboardChangeCount: Int?
    private struct OfferedClipboardFile: Sendable {
        let id: String
        let url: URL
        let fileName: String
        let totalBytes: Int
    }
    private var offeredClipboardFiles: [String: OfferedClipboardFile] = [:]
    private var offeredClipboardFileOrder: [String] = []
    private var activeFileFetchTasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Thread-safe observer token bag that automatically unregisters on `deinit`, avoiding `@MainActor` `deinit` hazards.
    private final class ObserverBag: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[(center: NotificationCenter, token: NSObjectProtocol)]>(uncheckedState: [])

        var isEmpty: Bool {
            lock.withLockUnchecked { $0.isEmpty }
        }

        func add(center: NotificationCenter, token: NSObjectProtocol) {
            lock.withLockUnchecked { $0.append((center, token)) }
        }

        func removeAll() {
            let entries = lock.withLockUnchecked { list -> [(center: NotificationCenter, token: NSObjectProtocol)] in
                let copy = list
                list.removeAll()
                return copy
            }
            for entry in entries {
                entry.center.removeObserver(entry.token)
            }
        }

        deinit {
            removeAll()
        }
    }

    private let systemObservers = ObserverBag()
    private let frontmostAppObservers = ObserverBag()
    private var autoFollowFocusTask: Task<Void, Never>?
    private var preOverlayFocusedWindowID: UInt32?
    private var overlayDismissCheckTask: Task<Void, Never>?
    private let focusOverlayLock = OSAllocatedUnfairLock<(focusMode: Bool, showingOverlay: Bool)>(
        initialState: (false, false)
    )
    private nonisolated static let focusOverlayBundleIDs: Set<String> = [
        "com.apple.apps.launcher",
        "com.apple.launchpad.launcher",
        "com.apple.Spotlight",
        "com.apple.dock"
    ]
    private var lastWindowFocusViewport: (width: Int, height: Int)?
    private var preFocusExpandedVirtualDisplaySize: (width: Int, height: Int)?
    private var audioMutesMac: Bool = false
    private var audioGeneration: UInt64 = 0
    private var privacyGeneration: UInt64 = 0
    private var mirrorHealthCheckTask: Task<Void, Never>?
    private var isApplyingVirtualDisplay: Bool = false
    private var listenerRecoveryTask: Task<Void, Never>?
    private var quicRecoveryTask: Task<Void, Never>?
    private var lastBroadcastScreenLocked: Bool? = nil
    private var captureStartup: Task<TargetCatalog, Error>?
    /// Ignore stale disconnect/resize/focus work after reconnect, target switch, or stop.
    private var lifecycleGeneration: UInt64 = 0
    private var virtualDisplayGeneration: UInt64 = 0
    private var focusGeneration: UInt64 = 0

    /// Exposes the active QUIC UDP port and ephemeral TLS 1.3 leaf certificate SHA-256 fingerprint (for discovery & tests).
    public var quicDiscoveryInfo: (port: UInt16, certSHA256: String)? {
        quicServer.discoveryInfo
    }

    /// Exposes whether any focused window currently has saved pre-focus bounds awaiting restoration.
    public var hasSavedFocusWindowFrames: Bool {
        windowFocusManager.hasSavedFrames
    }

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
        var autoLockOnDisconnect: Bool
        var micDriverInstalled: Bool
        var micEnabled: Bool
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
        inputFocusProbe: InputFocusProbe? = nil,
        virtualMicBridge: VirtualMicBridge? = nil,
        autoLockGraceSeconds: TimeInterval = 5.0,
        lockScreenAction: (@MainActor () -> Void)? = nil,
        pingIntervalSeconds: TimeInterval = 8.0,
        idleTimeoutSeconds: TimeInterval = 22.0,
        authTimeoutSeconds: TimeInterval = 5.0,
        fileDropDestination: URL? = nil,
        rateLimiter: AuthRateLimiter = AuthRateLimiter(),
        diagnosticStore: DiagnosticRecordStore? = nil
    ) {
        self.isMockMode = mockMode
        self.autoLockGraceSeconds = max(0, autoLockGraceSeconds)
        self.lockScreenAction = lockScreenAction
        let persistedAutoLock = mockMode ? false : UserDefaults.standard.bool(forKey: Self.autoLockOnDisconnectDefaultsKey)
        self.isAutoLockOnDisconnectEnabled = persistedAutoLock
        let diagLog = DiagnosticLog()
        self.diagnosticLog = diagLog
        if let diagnosticStore {
            self.diagnosticStore = diagnosticStore
        } else if mockMode {
            self.diagnosticStore = nil
        } else {
            self.diagnosticStore = DiagnosticRecordStore.defaultStore()
        }
        self.inputFocusProbe = inputFocusProbe ?? InputFocusProbe(
            isMock: mockMode,
            onDiagnostic: { [weak diagLog] detail in
                diagLog?.record("inputFocus", detail)
            }
        )
        let resolvedMicBridge = virtualMicBridge ?? VirtualMicBridge()
        self.virtualMicBridge = resolvedMicBridge
        let initialMicInstalled = resolvedMicBridge.isDriverInstalled
        self.isMicDriverInstalled = initialMicInstalled
        self.appSwitcher = AppSwitcher(mock: mockMode)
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
                advertiseBonjour: !mockMode
            ),
            authStore: resolvedAuth,
            rateLimiter: rateLimiter
        )
        self.quicServer = QUICServer(
            authStore: resolvedAuth,
            rateLimiter: rateLimiter,
            authTimeoutSeconds: authTimeoutSeconds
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
        self.windowFocusManager = WindowFocusManager(isDryRun: mockMode)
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
            autoLockOnDisconnect: persistedAutoLock,
            micDriverInstalled: initialMicInstalled,
            micEnabled: false,
            displays: [],
            windows: [],
            activeTarget: ActiveTarget(type: .display, id: 1),
            qualityMode: .auto,
            permissions: effectivePerms
        ))

        wireCallbacks()
    }

    deinit {
        quicServer.stop()
    }

    // MARK: - Computed Properties for SwiftUI

    public nonisolated static func formatStatusSummary(
        isRunning: Bool,
        isPaused: Bool,
        clientCount: Int,
        isChinese: Bool
    ) -> String {
        if !isRunning {
            return isPaused
                ? (isChinese ? "已暂停" : "Paused")
                : (isChinese ? "未启动" : "Stopped")
        }
        if clientCount == 0 {
            return isChinese ? "等待连接" : "Ready"
        }
        return isChinese ? "已连接 \(clientCount) 台" : "\(clientCount) Connected"
    }

    public var statusSummary: String {
        Self.formatStatusSummary(
            isRunning: isRunning,
            isPaused: isPaused,
            clientCount: connectedClients.count,
            isChinese: HostLanguage.isChinese()
        )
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
            do {
                let quicInfo = try await quicServer.start(preferredPort: boundPort)
                self.activeQUICPort = quicInfo.port
                diagnosticLog.recordMilestone("quic", "ready port=\(quicInfo.port)")
            } catch {
                self.activeQUICPort = nil
                diagnosticLog.recordMilestone("quic", "startFailed fallback=ws")
            }
            self.isRunning = true
            self.isPaused = false

            await refreshNetwork()

            // Refresh display/window catalog immediately (even before a client connects).
            await refreshTargets()

            startBackgroundLoops()
            startSystemObservers()
        } catch {
            self.lastError = error.localizedDescription
            self.isRunning = false
            throw error
        }
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        let stopGen = lifecycleGeneration
        virtualDisplayGeneration &+= 1
        focusGeneration &+= 1
        audioGeneration &+= 1
        privacyGeneration &+= 1
        isApplyingVirtualDisplay = false
        preFocusExpandedVirtualDisplaySize = nil
        statsTask?.cancel()
        statsTask = nil
        networkRefreshTask?.cancel()
        networkRefreshTask = nil
        cursorSyncTask?.cancel()
        cursorSyncTask = nil
        cancelAutoLockGraceTask()
        stopInputFocusPolling()
        stopClipboardWatcher()
        stopSystemObservers()
        disableWindowFocusMode()
        lastWindowFocusViewport = nil
        listenerRecoveryTask?.cancel()
        listenerRecoveryTask = nil
        quicRecoveryTask?.cancel()
        quicRecoveryTask = nil
        fileDropReceiver.cancelAll()

        appSwitcher.onChange = nil
        quicServer.stop()
        server.stop()
        let oldTracker = trackerLock.withLock { current -> ClientStreamTracker? in
            let prev = current
            current = nil
            return prev
        }
        persistDiagnosticsSnapshot(tracker: oldTracker)
        oldTracker?.shutdown()
        inputHandler.releaseAllInputs()
        sleepPreventer.deactivate()

        self.isSleepPreventionActive = false
        self.isPiPModeActive = false
        self.connectedClients = []
        _ = await captureStartup?.result
        captureStartup = nil
        await disablePrivacyAndAudioSafely(expectedLifecycleGen: stopGen)
        await captureSource.stop()
        disableVirtualDisplayIfActive()
        windowFocusManager.restoreAll()
        resetActiveTargetToMainDisplayIfWindow()
        self.lastEncodeMs = nil
        self.isRunning = false
        self.isPaused = true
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

    private func performTargetSwitch(_ target: ActiveTarget) async throws {
        if target.type == .display || target != activeTarget {
            focusGeneration &+= 1
            if target.type == .display {
                disableWindowFocusMode()
            } else {
                clearFocusOverlayState()
            }
            windowFocusManager.restoreAll()
        }
        let catalog = try await captureSource.selectTarget(target)
        publishSwitchedTargetCatalog(catalog, syncLiveBounds: false)
    }

    public func selectTarget(_ target: ActiveTarget) async {
        do {
            try await performTargetSwitch(target)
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
        audioGeneration &+= 1
        let expectedGen = audioGeneration
        self.isAudioEnabled = enabled
        self.audioMutesMac = enabled && muteMac
        diagnosticLog.recordMilestone("audio", "enabled=\(enabled) muteMac=\(muteMac)")
        syncMacSpeakerMuteState()
        if enabled {
            audioEncoder.reset()
            await captureSource.setAudioEnabled(true)
        } else {
            await captureSource.setAudioEnabled(false)
            audioEncoder.reset()
        }
        guard audioGeneration == expectedGen else { return }
        syncMacSpeakerMuteState()
        syncSharedSnapshot()
    }

    /// Public host-side toggle for Fail-Safe Privacy Curtain Mode (also wired to `@macos-ui`'s 1-click `关闭隐私模式` button).
    /// Also mutes Mac speakers while Privacy Mode is active so remote control never emits audio on the Mac desk,
    /// restoring the prior mute state immediately when unlocked or disconnected.
    /// Broadcasts `{"type":"privacyState","enabled":...,"reason":"remote"|"localOverride"}` to all connected clients.
    public func setPrivacyModeEnabled(_ enabled: Bool, reason: String = "localOverride") async {
        privacyGeneration &+= 1
        let expectedGen = privacyGeneration
        diagnosticLog.recordMilestone("privacy", "enabled=\(enabled) reason=\(reason)")
        if enabled {
            let ids = privacyCurtain.enable()
            self.isPrivacyModeEnabled = true
            syncMacSpeakerMuteState()
            await captureSource.setExcludedWindowIDs(Set(ids))
            guard privacyGeneration == expectedGen, isRunning, !connectedClients.isEmpty else {
                if !isRunning || connectedClients.isEmpty {
                    privacyCurtain.disable()
                    self.isPrivacyModeEnabled = false
                    syncMacSpeakerMuteState()
                }
                return
            }
        } else {
            privacyCurtain.disable()
            self.isPrivacyModeEnabled = false
            syncMacSpeakerMuteState()
            await captureSource.setExcludedWindowIDs([])
            guard privacyGeneration == expectedGen else { return }
        }
        syncMacSpeakerMuteState()
        syncSharedSnapshot()
        broadcastPrivacyState(enabled: isPrivacyModeEnabled, reason: reason)
    }

    private func syncMacSpeakerMuteState() {
        let shouldMute = isRunning && !connectedClients.isEmpty && (isPrivacyModeEnabled || (isAudioEnabled && audioMutesMac))
        if shouldMute {
            audioMuter.muteIfNeeded()
        } else {
            audioMuter.restoreIfNeeded()
        }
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

    private func disablePrivacyAndAudioSafely(expectedLifecycleGen: UInt64) async {
        guard lifecycleGeneration == expectedLifecycleGen else { return }
        audioGeneration &+= 1
        privacyGeneration &+= 1
        if isPrivacyModeEnabled || privacyCurtain.isEnabled {
            privacyCurtain.disable()
            self.isPrivacyModeEnabled = false
            await captureSource.setExcludedWindowIDs([])
            guard lifecycleGeneration == expectedLifecycleGen else { return }
        }
        if isAudioEnabled || audioMuter.isMutedByEngine || audioMutesMac {
            if isAudioEnabled {
                await captureSource.setAudioEnabled(false)
                guard lifecycleGeneration == expectedLifecycleGen else { return }
                audioEncoder.reset()
                self.isAudioEnabled = false
            }
            self.audioMutesMac = false
            audioMuter.restoreIfNeeded()
        }
        if isMicEnabled || virtualMicBridge.isEnabled {
            virtualMicBridge.disable()
            self.isMicEnabled = false
        }
        syncSharedSnapshot()
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        server.quicDiscoveryInfo = { [weak self] in
            self?.quicServer.discoveryInfo
        }

        quicServer.onSessionAuthenticated = { [weak self] session in
            self?.server.activateExternalSession(session)
        }

        quicServer.onSessionClosed = { [weak self] closedID in
            self?.server.removeExternalSession(id: closedID)
        }

        quicServer.onTextMessage = { [weak self] session, text in
            guard let self else { return }
            self.handleIncomingText(session: session, text: text)
        }

        quicServer.onBinaryMessage = { [weak self] session, data in
            guard let self else { return }
            self.handleIncomingBinary(session: session, data: data)
        }

        quicServer.onListenerFailed = { [weak self] errorDescription in
            Task { @MainActor [weak self] in
                self?.scheduleQUICRecovery(reason: errorDescription)
            }
        }

        server.onActiveSessionChanged = { [weak self] in
            Task { @MainActor in await self?.syncActiveClient() }
        }

        server.onTextMessage = { [weak self] session, text in
            guard let self else { return }
            self.handleIncomingText(session: session, text: text)
        }

        server.onBinaryMessage = { [weak self] session, data in
            guard let self else { return }
            self.handleIncomingBinary(session: session, data: data)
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

        captureSource.onDiagnosticEvent = { [weak self] category, detail in
            self?.diagnosticLog.recordMilestone(category, detail)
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
                self.privacyGeneration &+= 1
                await self.captureSource.setExcludedWindowIDs([])
                self.isPrivacyModeEnabled = false
                self.syncMacSpeakerMuteState()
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
        guard isRunning, !connectedClients.isEmpty, !isApplyingVirtualDisplay else { return }
        if target.type == .window {
            focusGeneration &+= 1
            windowFocusManager.restoreAll()
            if isWindowFocusModeEnabled {
                // In peer Window Focus Mode, closing the active window auto-follows the next frontmost window if available.
                do {
                    let catalog = try await captureSource.refreshTargets()
                    guard isRunning, !connectedClients.isEmpty, !isApplyingVirtualDisplay, isWindowFocusModeEnabled else { return }
                    let frontPID = currentFrontmostRegularAppPID()
                    if let nextWin = selectPreferredFocusWindow(in: catalog.windows, preferredPID: frontPID),
                       let session = server.activeSession {
                        let vp = lastWindowFocusViewport ?? (0, 0)
                        await focusWindowInternal(
                            windowID: nextWin.id,
                            reqW: vp.width,
                            reqH: vp.height,
                            actionName: "setWindowFocusMode",
                            session: session,
                            sendActionResult: false
                        )
                        return
                    }
                } catch {
                    // Fall through to display recovery below.
                }
                disableWindowFocusMode()
            }
        }
        let expectedVDGen = virtualDisplayGeneration
        if !isMockMode && isVirtualDisplayActive && !virtualDisplayManager.isMirrorConfirmed {
            disableVirtualDisplayIfActive()
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard isRunning, !connectedClients.isEmpty, !isApplyingVirtualDisplay,
                  virtualDisplayGeneration == expectedVDGen else { return }
        }
        do {
            let catalog = try await captureSource.refreshTargets()
            guard isRunning, !connectedClients.isEmpty, !isApplyingVirtualDisplay,
                  virtualDisplayGeneration == expectedVDGen else { return }
            guard let fallbackID = preferredFallbackDisplayID(in: catalog) else {
                return
            }
            let fallback = ActiveTarget(type: .display, id: fallbackID)
            let recovered = try await captureSource.start(target: fallback)
            guard isRunning, !connectedClients.isEmpty, !isApplyingVirtualDisplay,
                  virtualDisplayGeneration == expectedVDGen else { return }
            publishSwitchedTargetCatalog(recovered, syncLiveBounds: false)
        } catch {
            self.lastError = HostNotice.streamInterrupted.rawValue + "：\(error.localizedDescription)"
        }
    }

    private func startBackgroundLoops() {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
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
        guard let tracker = trackerLock.withLock({ $0 }), tracker.capabilities.decoupledCursor else { return }

        let normPos = lastCursorNormLock.withLock { $0 }
        let shape: CursorShape
        if let mock = captureSource as? MockCaptureProvider {
            shape = mock.mockCursorShape(at: Double(normPos.x), ny: Double(normPos.y))
        } else {
            shape = SystemCursorDetector.currentShape()
        }

        let msg = CursorUpdateMessage(x: Double(normPos.x), y: Double(normPos.y), shape: shape, visible: true)
        if tracker.shouldSendCursor(msg) {
            sendEncodable(msg, to: tracker.session)
        }
    }

    private func updateStreamCursorAndEngineSummary() async {
        let active = trackerLock.withLock { $0 }
        // Restore OS cursor visibility automatically whenever all clients disconnect; while connected,
        // hide OS cursor if explicitly requested via `setCursorVisible(false)` OR when the client draws a local decoupled cursor.
        if let active {
            let showOSCursor = (active.requestedCursorVisible ?? true) && !active.capabilities.decoupledCursor
            await captureSource.setShowsCursor(showOSCursor)
            let videoLabel: String
            switch Self.preferredVideoCodec(for: active.capabilities) {
            case .hevc444: videoLabel = "VideoToolbox HEVC 4:4:4"
            case .hevc422: videoLabel = "VideoToolbox HEVC 4:2:2"
            case .hevc: videoLabel = "VideoToolbox HEVC"
            case .h264: videoLabel = "VideoToolbox H.264"
            }
            let crispLabel = active.capabilities.crispQoiLzfse ? "Retina QOI+LZFSE" : "Retina PNG"
            activeStreamEngine = "\(videoLabel) + \(crispLabel)"
        } else {
            await captureSource.setShowsCursor(true)
            activeStreamEngine = "VideoToolbox HEVC + Retina PNG"
        }
    }

    // Keep capture alive during takeover while releasing the previous client's inputs.
    private func syncActiveClient() async {
        let session = server.activeSession
        let previousID = connectedClients.first?.id
        guard previousID != session?.id else { return }
        appSwitcher.onChange = nil
        var previousWasCleanClose = false
        var disconnectedTracker: ClientStreamTracker? = nil
        if let previousID {
            if isMicEnabled || virtualMicBridge.isEnabled {
                virtualMicBridge.disable()
                isMicEnabled = false
                syncSharedSnapshot()
            }
            if session != nil {
                focusGeneration &+= 1
                clearFocusOverlayState()
            }
            let removedTracker = trackerLock.withLock { current -> ClientStreamTracker? in
                guard current?.session.id == previousID else { return nil }
                let prev = current
                current = nil
                return prev
            }
            if let removedTracker {
                previousWasCleanClose = removedTracker.session.didCloseCleanly
                disconnectedTracker = removedTracker
                removedTracker.shutdown()
            }
            fileDropReceiver.cancelTransfers(for: previousID)
            activeFileFetchTasks.removeValue(forKey: previousID)?.task.cancel()
            inputHandler.releaseAllInputs()
            syncPiPModeState()
        }
        if let session {
            await handleClientConnected(session)
        } else {
            await handleClientDisconnected(wasCleanClose: previousWasCleanClose, previousTracker: disconnectedTracker)
        }
    }

    private func handleClientConnected(_ session: any ClientSession) async {
        cancelAutoLockGraceTask()
        lifecycleGeneration &+= 1
        let connectGen = lifecycleGeneration
        let snap = snapshotLock.withLock { $0 }
        let peerRelay = Self.resolvePeerTailscaleRelay(remoteIP: session.remoteIP, snapshot: snap)
        let tracker = ClientStreamTracker(session: session, initialQuality: qualityMode,
                                          tailscaleRelay: peerRelay.relay, crispQueue: crispQueue,
                                          diagnosticLog: diagnosticLog)
        let wasEmpty = connectedClients.isEmpty
        if wasEmpty {
            if hasSeenClientDiagnosticSession {
                if !diagnosticLog.isEmpty {
                    persistDiagnosticsSnapshot(tracker: nil)
                }
                diagnosticSessionID = DiagnosticRecordStore.makeSessionID()
                diagnosticLog.clear()
            } else {
                hasSeenClientDiagnosticSession = true
                diagnosticSessionID = DiagnosticRecordStore.makeSessionID()
            }
        }
        trackerLock.withLock { $0 = tracker }
        diagnosticLog.recordMilestone("net", "connect proto=\(session.wireProtocol) transport=\(session.wireTransport) relay=\(peerRelay.relay)")

        syncConnectedClientsList()
        updateSleepPreventionState()

        // Zero-UI Apple Magic: automatically wake an idle / screen-off Mac display when iPhone connects!
        if !isMockMode {
            _ = SleepPreventer.wakeDisplay()
        }

        if wasEmpty {
            if windowFocusManager.hasSavedFrames {
                windowFocusManager.restoreAll()
            }
            resetActiveTargetToMainDisplayIfWindow()
            startClipboardWatcherIfNeeded()
        }
        inputFocusProbe.reset()
        startInputFocusPollingIfNeeded()
        if wasEmpty && captureStartup == nil {
            let target = activeTarget.id > 0 ? activeTarget : nil
            captureStartup = Task { [captureSource] in try await captureSource.start(target: target) }
        }
        // A second device can authenticate before the first capture is ready.
        if let startup = captureStartup {
            let result = await startup.result
            guard lifecycleGeneration == connectGen, server.activeSession === session else { return }
            captureStartup = nil
            switch result {
            case .success(let catalog):
                applyCatalog(catalog, broadcast: false)
            case .failure:
                sendEncodable(ErrorMessage(code: "capture_failed", message: HostNotice.captureFailed.rawValue), to: session)
            }
        }

        // Send immediate `hello` handshake with full metadata & capabilities.
        refreshMicDriverStatus(notifyClient: false)
        let helloData = makeHelloJSONData(
            transport: session.wireTransport,
            remoteIP: session.remoteIP,
            wireProtocol: session.wireProtocol,
            includeType: true
        )
        if let helloStr = String(data: helloData, encoding: .utf8) {
            session.sendText(helloStr)
        }

        // Only a takeover can reuse a frame from an ongoing capture.
        if !wasEmpty, let latest = captureSource.latestFrame() {
            sendDynamicFrame(latest, to: tracker)
        }
    }

    private func handleClientDisconnected(
        wasCleanClose: Bool = false,
        previousTracker: ClientStreamTracker? = nil
    ) async {
        diagnosticLog.recordMilestone("net", "disconnect clean=\(wasCleanClose)")
        persistDiagnosticsSnapshot(tracker: previousTracker ?? trackerLock.withLock { $0 })
        syncConnectedClientsList()
        updateSleepPreventionState()
        scheduleAutoLockOnDisconnectIfNeeded(wasCleanClose: wasCleanClose)

        let disconnectGen = lifecycleGeneration
        virtualDisplayGeneration &+= 1
        focusGeneration &+= 1
        isApplyingVirtualDisplay = false
        preFocusExpandedVirtualDisplaySize = nil
        disableWindowFocusMode()
        lastWindowFocusViewport = nil
        await updateStreamCursorAndEngineSummary()
        // Wait for an in-flight start before stopping capture. A reconnect can
        // reuse that start and takes ownership of its result.
        _ = await captureStartup?.result
        guard lifecycleGeneration == disconnectGen else { return }
        captureStartup = nil
        lastEncodeMs = nil
        stopInputFocusPolling()
        stopClipboardWatcher()
        await disablePrivacyAndAudioSafely(expectedLifecycleGen: disconnectGen)
        guard lifecycleGeneration == disconnectGen else { return }
        await captureSource.stop()
        guard lifecycleGeneration == disconnectGen else { return }
        let hadRealVirtualDisplay = isVirtualDisplayActive && !isMockMode
        disableVirtualDisplayIfActive()
        if hadRealVirtualDisplay && windowFocusManager.hasSavedFrames {
            // Let macOS restore the physical display resolution before restoring pre-focus window bounds.
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard lifecycleGeneration == disconnectGen else { return }
        }
        windowFocusManager.restoreAll()
        resetActiveTargetToMainDisplayIfWindow()
    }

    private func preferredFallbackDisplayID(in catalog: TargetCatalog) -> UInt32? {
        if isVirtualDisplayActive {
            if isMockMode,
               catalog.displays.contains(where: { $0.id == MockCaptureProvider.mockVirtualDisplayID }) {
                return MockCaptureProvider.mockVirtualDisplayID
            }
            if !isMockMode,
               virtualDisplayManager.isMirrorConfirmed,
               let vdID = virtualDisplayManager.activeSpec?.displayID,
               catalog.displays.contains(where: { $0.id == vdID }) {
                return vdID
            }
        }
        return catalog.displays.first(where: \.isMain)?.id ?? catalog.displays.first?.id
    }

    private func resetActiveTargetToMainDisplayIfWindow() {
        guard activeTarget.type == .window else { return }
        let fallbackID = displays.first(where: \.isMain)?.id ?? displays.first?.id ?? 1
        activeTarget = ActiveTarget(type: .display, id: fallbackID)
        syncSharedSnapshot()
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
        if let t = trackerLock.withLock({ $0 }) {
            self.connectedClients = [ConnectedClientInfo(
                id: t.session.id,
                remoteIP: t.session.remoteIP,
                transport: t.session.transport,
                connectedAt: t.session.connectedAt,
                rttMs: t.session.lastRTTMs,
                isEncrypted: t.session.isEncrypted
            )]
        } else {
            self.connectedClients = []
        }
    }

    private func syncPiPModeState() {
        let pip = trackerLock.withLock { $0?.isPiPModeActive ?? false }
        if isPiPModeActive != pip {
            isPiPModeActive = pip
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

    public func setAutoLockOnDisconnectEnabled(_ enabled: Bool) {
        isAutoLockOnDisconnectEnabled = enabled
        if !isMockMode {
            UserDefaults.standard.set(enabled, forKey: Self.autoLockOnDisconnectDefaultsKey)
        }
        if !enabled {
            cancelAutoLockGraceTask()
        }
        syncSharedSnapshot()
    }

    private func cancelAutoLockGraceTask() {
        autoLockGraceTask?.cancel()
        autoLockGraceTask = nil
    }

    private func scheduleAutoLockOnDisconnectIfNeeded(wasCleanClose: Bool) {
        cancelAutoLockGraceTask()
        guard isRunning,
              isAutoLockOnDisconnectEnabled,
              connectedClients.isEmpty,
              (isMockMode || !Self.isScreenLocked()) else {
            return
        }
        if wasCleanClose || autoLockGraceSeconds <= 0 {
            performAutoLockIfEligible()
            return
        }
        let delayNs = UInt64((autoLockGraceSeconds * 1_000_000_000).rounded())
        autoLockGraceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self else { return }
            self.autoLockGraceTask = nil
            self.performAutoLockIfEligible()
        }
    }

    private func performAutoLockIfEligible() {
        guard isRunning,
              isAutoLockOnDisconnectEnabled,
              connectedClients.isEmpty,
              (isMockMode || !Self.isScreenLocked()) else {
            return
        }
        if let lockScreenAction {
            lockScreenAction()
            return
        }
        guard !isMockMode, AXIsProcessTrusted() else { return }
        inputHandler.keyCombo(code: "KeyQ", modifiers: [.control, .command])
    }

    public func refreshMicDriverStatus(notifyClient: Bool = true) {
        let installed = virtualMicBridge.isDriverInstalled
        var changed = false
        if isMicDriverInstalled != installed {
            isMicDriverInstalled = installed
            changed = true
        }
        if !installed && isMicEnabled {
            virtualMicBridge.disable()
            isMicEnabled = false
            changed = true
        }
        syncSharedSnapshot()
        if notifyClient && changed, let session = server.activeSession {
            sendActionResult(
                name: "setMic",
                ok: true,
                to: session,
                micDriverInstalled: isMicDriverInstalled,
                micEnabled: isMicEnabled
            )
        }
    }

    /// Polls `virtualMicBridge.isDriverInstalled` up to 3.0 s (every 200 ms) while `coreaudiod` restarts
    /// and reloads HAL plug-ins, so UI never falsely reports "Not Installed" if restart exceeds 0.9 s.
    private func waitForMicDriverInstallState(expectedInstalled: Bool) async {
        for attempt in 0..<15 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if virtualMicBridge.isDriverInstalled == expectedInstalled {
                break
            }
        }
        refreshMicDriverStatus()
    }

    public func installVirtualMicDriver() async {
        await updateVirtualMicDriver(install: true)
    }

    public func uninstallVirtualMicDriver() async {
        await updateVirtualMicDriver(install: false)
    }

    private func updateVirtualMicDriver(install: Bool) async {
        guard !isUpdatingMicDriver else { return }
        isUpdatingMicDriver = true
        micDriverActionError = nil
        if isMicEnabled || virtualMicBridge.isEnabled {
            virtualMicBridge.disable()
            isMicEnabled = false
        }
        defer { isUpdatingMicDriver = false }
        let tag = install ? "driverInstall" : "driverUninstall"
        do {
            try await Task.detached(priority: .userInitiated) {
                if install {
                    try VirtualMicBridge.installBundledDriver()
                } else {
                    try VirtualMicBridge.uninstallSystemDriver()
                }
            }.value
            await waitForMicDriverInstallState(expectedInstalled: install)
            if isMicDriverInstalled != install {
                diagnosticLog.recordMilestone("mic", "\(tag)PendingReload")
                micDriverActionError = install
                    ? HostLanguage.text("驱动已写入，但音频服务尚未完成重载，请稍后重试", "Driver copied, waiting for audio service reload")
                    : HostLanguage.text("驱动已移除，但音频服务尚未完成重载", "Driver removed, waiting for audio service reload")
            } else {
                diagnosticLog.recordMilestone("mic", install ? "driverInstalled" : "driverUninstalled")
            }
        } catch {
            if VirtualMicBridge.isUserAuthorizationCanceledError(error) {
                diagnosticLog.recordMilestone("mic", "\(tag)Canceled")
                micDriverActionError = HostLanguage.text("已取消管理员授权", "Administrator authorization canceled")
            } else {
                let reason = Self.sanitizedMicDriverErrorSummary(error)
                diagnosticLog.recordMilestone("mic", "\(tag)Failed reason=\(reason)")
                micDriverActionError = install
                    ? HostLanguage.text("安装虚拟麦克风失败，请重试", "Failed to install virtual microphone driver")
                    : HostLanguage.text("卸载虚拟麦克风失败，请重试", "Failed to uninstall virtual microphone driver")
            }
            refreshMicDriverStatus()
        }
    }

    private nonisolated static func sanitizedMicDriverErrorSummary(_ error: Error) -> String {
        switch error {
        case VirtualMicError.bundledDriverMissing:
            return "bundledDriverMissing"
        case VirtualMicError.installFailed(let msg):
            if let range = msg.range(of: #"\(-?\d+\)"#, options: .regularExpression) {
                return "osascript\(msg[range])"
            }
            if msg.contains("osascript exit ") {
                return String(msg.prefix(32))
            }
            return "osascriptFailed"
        default:
            return "error"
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
            autoLockOnDisconnect: isAutoLockOnDisconnectEnabled,
            micDriverInstalled: isMicDriverInstalled,
            micEnabled: isMicEnabled,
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
        return (dict["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    private func startSystemObservers() {
        stopSystemObservers()
        guard !isMockMode else { return }
        lastBroadcastScreenLocked = Self.isScreenLocked()

        let distCenter = DistributedNotificationCenter.default()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let appCenter = NotificationCenter.default

        func register(
            _ center: NotificationCenter,
            name: Notification.Name,
            handler: @escaping @MainActor (RemoteEngine) -> Void
        ) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    handler(self)
                }
            }
            systemObservers.add(center: center, token: token)
        }

        register(distCenter, name: Notification.Name("com.apple.screenIsLocked")) { $0.handleScreenLockStateChanged(locked: true) }
        register(distCenter, name: Notification.Name("com.apple.screenIsUnlocked")) { $0.handleScreenLockStateChanged(locked: false) }
        register(workspaceCenter, name: NSWorkspace.didWakeNotification) { engine in
            Task { @MainActor in await engine.handleSystemDidWake() }
        }
        register(appCenter, name: NSApplication.didChangeScreenParametersNotification) { $0.scheduleVirtualDisplayMirrorHealthCheck() }
    }

    private func stopSystemObservers() {
        mirrorHealthCheckTask?.cancel()
        mirrorHealthCheckTask = nil
        systemObservers.removeAll()
        lastBroadcastScreenLocked = nil
    }

    private nonisolated func makeInputFocusProbeCallbacks(
        for session: any ClientSession,
        mockMode: Bool
    ) -> (shouldContinue: @Sendable () -> Bool, onEmit: @Sendable (InputFocusMessage) -> Void) {
        let shouldContinue: @Sendable () -> Bool = { [weak self, weak session] in
            guard let self, let session else { return false }
            let isCurrent = self.trackerLock.withLock { $0?.session.id == session.id }
            guard isCurrent else { return false }
            return mockMode || !Self.isScreenLocked()
        }
        let onEmit: @Sendable (InputFocusMessage) -> Void = { [weak self, weak session] msg in
            guard let self, let session else { return }
            self.sendEncodable(msg, to: session)
        }
        return (shouldContinue, onEmit)
    }

    private func startInputFocusPollingIfNeeded() {
        stopInputFocusPolling()
        inputFocusPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard !Task.isCancelled, let self else { break }
                guard self.isRunning, let session = self.server.activeSession else { continue }
                if !self.isMockMode && Self.isScreenLocked() { continue }
                let cb = self.makeInputFocusProbeCallbacks(for: session, mockMode: self.isMockMode)
                self.inputFocusProbe.runPollProbe(shouldContinue: cb.shouldContinue, onEmit: cb.onEmit)
            }
        }
    }

    private func stopInputFocusPolling() {
        inputFocusPollTask?.cancel()
        inputFocusPollTask = nil
        inputFocusProbe.reset()
        lastLeftMouseDownNormLock.withLock { $0 = nil }
    }

    private nonisolated func scheduleClickInputFocusProbe(
        atX x: Double,
        y: Double,
        session: any ClientSession
    ) {
        let mockMode = snapshotLock.withLock { $0.mockMode }
        if !mockMode && Self.isScreenLocked() { return }
        let bounds: CGRect = (inputHandler as? InputInjector)?.targetBounds
            ?? captureSource.latestFrame()?.logicalBounds
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let clickPoint = InputInjector.mapNormalizedToGlobal(nx: x, ny: y, bounds: bounds)
        let cb = makeInputFocusProbeCallbacks(for: session, mockMode: mockMode)
        inputFocusProbe.scheduleClickProbe(
            delayMs: 90,
            clickPoint: clickPoint,
            shouldContinue: cb.shouldContinue,
            onEmit: cb.onEmit
        )
    }

    private func handleScreenLockStateChanged(locked: Bool) {
        guard isRunning, lastBroadcastScreenLocked != locked else { return }
        lastBroadcastScreenLocked = locked
        if let text = encodeJSONString(ScreenLockStateMessage(locked: locked)) {
            server.broadcastText(text)
        }
    }

    /// Detects if macOS externally detached virtual-display mirroring (e.g. display sleep/wake or monitor plug/unplug)
    /// so clients never get stranded on an empty extended virtual desktop.
    private func scheduleVirtualDisplayMirrorHealthCheck() {
        guard isRunning, !connectedClients.isEmpty, isVirtualDisplayActive, !isApplyingVirtualDisplay else {
            return
        }
        let expectedVDGen = virtualDisplayGeneration
        mirrorHealthCheckTask?.cancel()
        mirrorHealthCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.isRunning,
                  !self.connectedClients.isEmpty,
                  self.isVirtualDisplayActive,
                  !self.isApplyingVirtualDisplay,
                  self.virtualDisplayGeneration == expectedVDGen else {
                return
            }
            guard !self.virtualDisplayManager.isMirrorConfirmed else { return }
            if let physicalID = VirtualDisplayManager.resolvePhysicalDisplayID(
                preferred: self.virtualDisplayManager.mirroredPhysicalDisplayID
            ),
               self.virtualDisplayManager.attachMirrorAndPinHiDPIMode(physicalDisplayID: physicalID, requireHiDPI: false),
               self.virtualDisplayManager.isMirrorConfirmed {
                return
            }
            await self.teardownVirtualDisplayAndRestorePhysicalDisplay(
                fallbackDisplayID: nil,
                expectedVDGen: expectedVDGen
            )
        }
    }

    private func handleSystemDidWake() async {
        guard isRunning else { return }
        if !server.isRunning {
            scheduleListenerRecovery(reason: "macOS wake")
        } else if quicServer.discoveryInfo == nil {
            scheduleQUICRecovery(reason: "macOS wake")
        }
        await refreshNetwork()
        handleScreenLockStateChanged(locked: Self.isScreenLocked())
    }

    private func scheduleQUICRecovery(reason: String) {
        guard isRunning, server.isRunning, quicRecoveryTask == nil else { return }
        let generation = lifecycleGeneration
        diagnosticLog.recordMilestone("quic", "recover reason=\(reason)")
        quicRecoveryTask = Task { @MainActor [weak self] in
            defer { self?.quicRecoveryTask = nil }
            let delaysMs: [UInt64] = [300, 1000, 2500]
            for delay in delaysMs {
                guard !Task.isCancelled,
                      let self,
                      self.isRunning,
                      self.server.isRunning,
                      self.lifecycleGeneration == generation,
                      self.quicServer.discoveryInfo == nil else {
                    return
                }
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled,
                      self.isRunning,
                      self.server.isRunning,
                      self.lifecycleGeneration == generation,
                      self.quicServer.discoveryInfo == nil else {
                    return
                }
                if let info = try? await self.quicServer.start(preferredPort: self.port) {
                    self.activeQUICPort = info.port
                    self.diagnosticLog.recordMilestone("quic", "recovered port=\(info.port)")
                    return
                }
            }
        }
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
                    _ = try? await self.quicServer.start(preferredPort: boundPort)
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

    nonisolated private func makeHelloJSONData(
        transport: String,
        remoteIP: String? = nil,
        wireProtocol: String? = nil,
        includeType: Bool
    ) -> Data {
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
            screenLocked: snap.mockMode ? false : Self.isScreenLocked(),
            wireProtocol: wireProtocol,
            autoLockOnDisconnect: snap.autoLockOnDisconnect,
            micDriverInstalled: snap.micDriverInstalled,
            micEnabled: snap.micEnabled
        )
        return (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
    }

    // MARK: - Frame Streaming & Viewport Crisp-Up Pipeline

    nonisolated private func handleCapturedAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let tracker = trackerLock.withLock({ $0 }) else { return }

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
            tracker.session.sendBinary(jrPacket, priority: .audio)
        }
    }

    nonisolated private func handleCapturedFrame(_ frame: CapturedFrame) {
        if frame.logicalBounds.width > 0 && frame.logicalBounds.height > 0 {
            inputHandler.updateTargetBounds(frame.logicalBounds)
        }
        guard let tracker = trackerLock.withLock({ $0 }) else { return }
        sendDynamicFrame(frame, to: tracker)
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
        if let tracker = trackerLock.withLock({ $0 }) {
            sendDynamicFrame(frame, to: tracker)
        }
    }

    nonisolated private func sendDynamicFrame(
        _ frame: CapturedFrame,
        to tracker: ClientStreamTracker,
        catchUpRect: CGRect? = nil,
        replaySkipped: ClientStreamTracker.SkippedFrameState? = nil
    ) {
        let viewport = tracker.viewport
        let effectiveSourceDirtyRects: [CGRect] = {
            guard let replaySkipped else { return frame.dirtyRects }
            switch replaySkipped {
            case .none: return frame.dirtyRects
            case .fullFrame: return []
            case .rects(let r): return [r]
            }
        }()
        let clippedDirtyRects: [CGRect]?
        if catchUpRect == nil && !tracker.isPiPModeActive && tracker.hasActiveCrispScreen && !tracker.hasPendingForceKeyframe {
            clippedDirtyRects = ImageIOFrameEncoder.clipDirtyRectsToViewport(
                effectiveSourceDirtyRects,
                viewport: viewport,
                displayW: frame.nativeWidth,
                displayH: frame.nativeHeight
            )
            // When zoomed in and displaying a crisp Retina viewport, updates strictly outside the
            // visible viewport (e.g. menu bar clock, Dock, background window) must NOT emit a full-screen
            // lossy video frame that clears `zoomedCrispLayer` and causes sharp/blurry oscillation.
            if let clipped = clippedDirtyRects, clipped.isEmpty {
                return
            }
        } else {
            clippedDirtyRects = nil
        }

        let caps = tracker.capabilities
        let microDirtyDisplaySize: CGSize? = (
            !tracker.isPiPModeActive && caps.webcodecs && caps.dirtyRects
            && tracker.hasActiveCrispScreen && !tracker.hasPendingForceKeyframe
            && frame.nativeWidth > 0 && frame.nativeHeight > 0
        ) ? CGSize(width: frame.nativeWidth, height: frame.nativeHeight) : nil
        let microDirtyPadding: CGFloat = catchUpRect == nil ? 2 : 0
        let dirtyForSkipTracking = catchUpRect.map { [$0] } ?? clippedDirtyRects ?? effectiveSourceDirtyRects
        guard let reserved = tracker.reserveDynamicFrameWithSkipped(
            dirtyRects: dirtyForSkipTracking,
            microDirtyDisplaySize: microDirtyDisplaySize,
            microDirtyPadding: microDirtyPadding
        ) else {
            // The capture source may stop producing frames immediately after this change.
            // When video is active, coalesce into a crisp tile on settle; when crisp is already
            // active, the in-flight crisp/patch ACK flushes skippedFrame as one coalesced patch.
            if !tracker.hasActiveCrispScreen {
                scheduleAdaptiveCrispTile(for: tracker)
            }
            return
        }
        let frameId = reserved.frameId
        let mergedDirtyRects: [CGRect] = {
            var base = catchUpRect.map { [$0] } ?? clippedDirtyRects ?? effectiveSourceDirtyRects
            switch reserved.priorSkipped {
            case .none:
                return base
            case .fullFrame:
                return []
            case .rects(let r):
                if !base.isEmpty {
                    base.append(r)
                }
                return base
            }
        }()

        let quality = tracker.qualityMode
        let liveProfile = tracker.currentEncodingProfile(quality: quality)

        let encoder = frameEncoder
        encodeQueue.async { [weak self, weak tracker] in
            guard let self, let tracker else { return }

            // Path 0: Zero-Blur Micro-Dirty Lossless Retina PNG Patch (`frameType = 4, encoding = 2`)
            // When the client ALREADY displays a lossless crisp Retina screen and only a small UI area changed
            // (<= 15% of display — e.g. button hover, caret blink, typing in Codex), NEVER drop to lossy 4:2:0 video!
            // Bypassed during iOS Picture-in-Picture (`isPiPModeActive`) so EVERY Mac change streams live
            // into `AVSampleBufferDisplayLayer` via Hardware HEVC/H.264!
            let candidateDirtyRects = mergedDirtyRects
            if !tracker.isPiPModeActive && caps.webcodecs && caps.dirtyRects && tracker.hasActiveCrispScreen && !tracker.hasPendingForceKeyframe,
               let microDirty = ImageIOFrameEncoder.unionMicroDirtyRect(
                   candidateDirtyRects,
                   displayW: frame.nativeWidth,
                   displayH: frame.nativeHeight,
                   maxAreaRatio: 0.15,
                   padding: catchUpRect == nil ? 2 : 0
               ) {
                if tracker.session.hasPendingCrisp {
                    let noInFlight = tracker.deferMicroDirtyPatch(frameId: frameId, dirtyRects: candidateDirtyRects)
                    if noInFlight && !tracker.session.hasPendingCrisp {
                        self.scheduleAdaptiveCrispTile(for: tracker)
                    }
                    return
                }
                let t0 = CFAbsoluteTimeGetCurrent()
                let maxPatchBytes = viewport.isZoomed
                    ? max(liveProfile.microPatchMaxBytes, 320_000)
                    : liveProfile.microPatchMaxBytes
                if let patchPacket = encoder.encodeLosslessDirtyRectPatch(
                    frame: frame,
                    frameId: frameId,
                    dirtyRect: microDirty,
                    maxBytes: maxPatchBytes,
                    preferQOILZFSE: caps.crispQoiLzfse
                ) {
                    let encodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    if !tracker.isPiPModeActive {
                        tracker.markDynamicDispatchTime(frameId: frameId)
                        let outcome = tracker.session.sendBinaryWithOutcome(patchPacket, priority: .crispPatch)
                        if !outcome.accepted {
                            let noInFlight = tracker.deferMicroDirtyPatch(frameId: frameId, dirtyRects: candidateDirtyRects)
                            if noInFlight && !tracker.session.hasPendingCrisp {
                                self.scheduleAdaptiveCrispTile(for: tracker)
                            }
                            return
                        }
                        if let recoveryToken = tracker.recordMicroDirtyPatchSent(
                            frameId: frameId,
                            bytes: patchPacket.count,
                            accepted: outcome.accepted,
                            dirtyRect: microDirty,
                            queuedInPendingCrisp: outcome.queuedInPendingCrisp,
                            overwrotePendingCrisp: outcome.overwrotePendingCrisp,
                            encodeMs: encodeMs
                        ) {
                            let recoveryMs = Self.resolvedCrispSettleDelayMs(
                                isFirstFrame: false,
                                rttMs: tracker.currentRTTMs,
                                quality: quality
                            )
                            self.diagnosticLog.record("crisp", "overwrotePendingCrisp recoveryMs=\(recoveryMs)")
                            self.scheduleCrispTile(for: tracker, delayMs: recoveryMs, expectedToken: recoveryToken)
                        }
                        return
                    }
                }
            }

            // A crisp-tile catch-up that exceeded micro-patch limits must refresh via crisp tile,
            // never downgrade an already-settled crisp viewport back to blurry video.
            if catchUpRect != nil {
                _ = tracker.recordDynamicSent(
                    frameId: frameId,
                    bytes: 0,
                    accepted: false,
                    codec: tracker.activeCodec,
                    encodeMs: nil
                )
                self.scheduleCrispTile(for: tracker, delayMs: 60)
                return
            }

            // Path 1: Zero-copy Apple Silicon VideoToolbox Hardware HEVC / H.264 (frameType = 3, encoding = 5 / 4)
            guard let pixelBuffer = frame.pixelBuffer else {
                _ = tracker.recordDynamicSent(
                    frameId: frameId,
                    bytes: 0,
                    accepted: false,
                    codec: "videotoolbox",
                    encodeMs: nil
                )
                self.scheduleAdaptiveCrispTile(for: tracker)
                return
            }
            let options = tracker.takeVideoFrameOptions()
            let preferredCodec = Self.resolvedVideoCodec(
                for: caps,
                bitrateBps: liveProfile.bitrateBps,
                forceStandardHEVCFallback: tracker.isStandardHEVCFallbackActive,
                forceH264Fallback: tracker.isH264FallbackActive,
                currentCodec: tracker.lastEncodedVideoCodec
            )
            let vt = tracker.getOrCreateVideoEncoder()
            let videoMaxLongEdge = Self.resolvedVideoMaxLongEdge(
                sourceLongEdge: max(frame.nativeWidth, frame.nativeHeight),
                viewport: viewport,
                profile: liveProfile
            )
            guard let unit = vt.encode(
                pixelBuffer: pixelBuffer,
                preferredCodec: preferredCodec,
                maxLongEdge: videoMaxLongEdge,
                bitrateBps: liveProfile.bitrateBps,
                quality: liveProfile.videoQuality,
                forceKeyframe: options.forceKeyframe,
                paced: options.paced
            ) else {
                // A failed encode can break the reference chain. Escalate HEVC 4:4:4 -> HEVC 4:2:0 -> H.264 once per rung without infinite reset loops.
                let fallbackCodec = tracker.recordEncodeFailure(currentCodec: preferredCodec)
                if fallbackCodec != nil {
                    vt.reset()
                }
                self.diagnosticLog.recordMilestone("video", "encodeFailed codec=\(preferredCodec.statsCodecName)\(fallbackCodec.map { " fallback=\($0.rawValue)" } ?? "")")
                tracker.forceKeyframeAfterDrop()
                _ = tracker.recordDynamicSent(
                    frameId: frameId,
                    bytes: 0,
                    accepted: false,
                    codec: preferredCodec.statsCodecName,
                    encodeMs: nil
                )
                self.scheduleAdaptiveCrispTile(for: tracker)
                return
            }
            tracker.recordEncodeSuccess(bitrateBps: liveProfile.bitrateBps)
            let packet = ImageIOFrameEncoder.packVideoFrame(
                unit: unit,
                frameId: frameId,
                displayW: frame.nativeWidth,
                displayH: frame.nativeHeight,
                timestampMs: frame.timestampMs
            )
            tracker.markDynamicDispatchTime(frameId: frameId, videoBytes: packet.count)
            let accepted = tracker.session.sendBinary(packet, priority: .video)
            let discardedPendingCrisp: Bool
            if accepted {
                discardedPendingCrisp = tracker.session.discardPendingCrisp()
                if unit.isKeyframe {
                    tracker.markKeyframeDelivered()
                }
            } else {
                discardedPendingCrisp = false
                // CRITICAL: Never let a subsequent P-frame reference a dropped frame (prevents physical A20 Pro black flash!).
                tracker.forceKeyframeAfterDrop()
            }
            let isFirstFrame = !tracker.hasSentInitialBaseFrame
            let token = tracker.recordDynamicSent(
                frameId: frameId,
                bytes: packet.count,
                accepted: accepted,
                codec: unit.codec.statsCodecName,
                encodeMs: unit.encodeMs,
                videoCodec: unit.codec,
                discardedPendingCrisp: discardedPendingCrisp
            )
            if !accepted {
                self.scheduleAdaptiveCrispTile(for: tracker)
            } else if !tracker.isPiPModeActive {
                self.scheduleAdaptiveCrispTile(for: tracker, isFirstFrame: isFirstFrame, expectedToken: token)
            }
        }
    }

    private nonisolated func scheduleAdaptiveCrispTile(
        for tracker: ClientStreamTracker,
        isFirstFrame: Bool = false,
        expectedToken: UInt64? = nil
    ) {
        let delayMs = Self.resolvedCrispSettleDelayMs(
            isFirstFrame: isFirstFrame,
            rttMs: tracker.currentRTTMs,
            quality: tracker.qualityMode
        )
        scheduleCrispTile(for: tracker, delayMs: delayMs, expectedToken: expectedToken)
    }

    /// Continuous RTT-driven crisp settle delay (`60 ms` first frame, else `60–160 ms` scaling smoothly
    /// with live RTT, `-20 ms` down to `55 ms` in `.crisp` mode — zero hardcoded transport cliffs).
    public nonisolated static func resolvedCrispSettleDelayMs(
        isFirstFrame: Bool,
        rttMs: Double?,
        quality: QualityMode
    ) -> Int {
        if isFirstFrame { return 60 }
        let rtt = (rttMs?.isFinite == true && (rttMs ?? -1) >= 0) ? (rttMs ?? 35.0) : 35.0
        let base = min(160, max(60, Int((60.0 + rtt * 1.2).rounded())))
        return quality == .crisp ? max(55, base - 20) : base
    }

    /// Transport-agnostic per-chunk file-transfer pacing derived purely from live RTT and outbound queue state.
    public nonisolated static func fileFetchChunkPacingNs(
        rttMs: Double?,
        queueSaturated: Bool
    ) -> UInt64 {
        if queueSaturated { return 15_000_000 }
        let rtt = (rttMs?.isFinite == true && (rttMs ?? -1) >= 0) ? (rttMs ?? 10.0) : 10.0
        let pacingMs = min(12, max(2, Int((rtt * 0.12).rounded())))
        return UInt64(pacingMs) * 1_000_000
    }

    /// Selects the highest hardware-supported video codec negotiated by the client (`HEVC 4:4:4 -> 4:2:2-10 -> 4:2:0 -> H.264`).
    public nonisolated static func preferredVideoCodec(for caps: ClientHelloCapabilities) -> HardwareVideoCodec {
        if caps.hevc444 && HardwareVideoEncoder.supportsHardwareHEVC444 {
            return .hevc444
        }
        if caps.hevc42210 && HardwareVideoEncoder.supportsHardwareHEVC42210 {
            return .hevc422
        }
        return caps.hevc ? .hevc : .h264
    }

    /// Resolves the active video codec for the current bitrate & encoder health, automatically stepping
    /// HEVC 4:4:4 / 4:2:2 down to standard HEVC 4:2:0 below 2.5 Mbps (and holding until 4.0 Mbps hysteresis
    /// so a single 25% backoff never flaps the VideoToolbox session).
    public nonisolated static func resolvedVideoCodec(
        for caps: ClientHelloCapabilities,
        bitrateBps: Int,
        forceStandardHEVCFallback: Bool,
        forceH264Fallback: Bool = false,
        currentCodec: HardwareVideoCodec? = nil
    ) -> HardwareVideoCodec {
        if forceH264Fallback {
            return .h264
        }
        let preferred = preferredVideoCodec(for: caps)
        if (preferred == .hevc444 || preferred == .hevc422) {
            if forceStandardHEVCFallback || bitrateBps < 2_500_000 {
                return .hevc
            }
            if currentCodec == .hevc && bitrateBps < 4_000_000 {
                return .hevc
            }
        }
        return preferred
    }

    /// Continuous BDP in-flight dynamic frame window (`min(8, max(3, ceil(60 * rtt / 1000) + 1))`):
    /// `5ms -> 3`, `39ms -> 4`, `80ms -> 6`, `120ms -> 8` so 60fps streams saturate the link without ACK starvation.
    public nonisolated static func maxInFlightDynamic(forRTTMs rttMs: Double?) -> Int {
        guard let rtt = rttMs, rtt.isFinite, rtt >= 0 else { return 3 }
        return min(8, max(3, Int(ceil(60.0 * rtt / 1000.0)) + 1))
    }

    /// RTT-anchored expiry for in-flight dynamic frame slots (`min(6.0, max(1.5, rttSec * 3.0))`),
    /// preventing false stall evictions on high-RTT DERP links while ensuring lost ACKs never deadlock.
    public nonisolated static func inFlightDynamicExpirySeconds(forRTTMs rttMs: Double?) -> TimeInterval {
        let rttSec = (rttMs?.isFinite == true && (rttMs ?? 0) > 0) ? (rttMs! / 1000.0) : 0.0
        return min(6.0, max(1.5, rttSec * 3.0))
    }

    /// Resolves the 60fps hardware video long-edge limit from the adaptive tier and client OLED pixel size.
    /// Avoids double-resampling when source pixels are within 1.35× of the client OLED (keeping 1:1 native),
    /// while capping unzoomed ultra-high-res desktops (>1.35× OLED) so video bitrate stays razor-sharp.
    public nonisolated static func resolvedVideoMaxLongEdge(
        sourceLongEdge: Int,
        viewport: ViewportRect,
        profile: AdaptiveLinkController.EncodingProfile
    ) -> Int {
        let tierMax = profile.videoMaxLongEdge
        guard !viewport.isZoomed,
              let cssW = viewport.cssW, cssW > 0,
              let cssH = viewport.cssH, cssH > 0,
              let dpr = viewport.dpr, dpr > 0 else {
            return tierMax
        }
        let clientPx = Int(ceil(max(cssW, cssH) * max(dpr, 1.0)))
        if sourceLongEdge > Int(ceil(Double(clientPx) * 1.35)) {
            let clientCap = max(2880, Int(ceil(Double(clientPx) * 1.25)))
            return min(tierMax, clientCap)
        }
        return tierMax
    }

    /// Computes crisp-tile resolution & lossless PNG byte limits for a given viewport and adaptive link profile.
    /// When the user pinches in (`viewport.isZoomed`), preserves 100% 1:1 native 2× Retina crop resolution
    /// (up to 3840px long edge) even over a 5G / Tailscale DERP `.compact` link, since zoomed crops cover only
    /// a small fraction of the screen (~40–180 KB lossless PNG) and deliver 2×–3× sharper text than full-screen video!
    public nonisolated static func resolvedCrispLimits(
        viewport: ViewportRect,
        profile: AdaptiveLinkController.EncodingProfile
    ) -> (maxLongEdge: Int, pngBudget: Int) {
        if viewport.isZoomed {
            return (
                maxLongEdge: max(profile.crispMaxLongEdge, 3840),
                pngBudget: profile.crispPNGBudget
            )
        }
        return (profile.crispMaxLongEdge, profile.crispPNGBudget)
    }

    /// Schedules a bounded, RTT-aware forced crisp settle after keyboard/prompt/paste input so
    /// tiny 1-glyph edits (e.g. Backspace) and multi-chunk pastes in Electron/Chromium windows always
    /// reconcile to exact Mac pixels even if `SCStreamFrameInfo.dirtyRects` is incomplete or offset.
    nonisolated private func scheduleInputCrispSettle(
        for tracker: ClientStreamTracker?,
        noteCaptureInput: Bool = true
    ) {
        if noteCaptureInput {
            captureSource.noteUserInput()
        }
        guard let tracker, !tracker.isPiPModeActive else { return }
        let baseMs = Self.resolvedCrispSettleDelayMs(
            isFirstFrame: false,
            rttMs: tracker.currentRTTMs,
            quality: tracker.qualityMode
        )
        let delayMs = tracker.recordInputCrispDelayMs(baseDelayMs: baseMs)
        scheduleCrispTile(for: tracker, delayMs: delayMs, forced: true)
    }

    nonisolated private func scheduleCrispTile(
        for tracker: ClientStreamTracker,
        delayMs: Int,
        expectedToken: UInt64? = nil,
        forced: Bool = false
    ) {
        guard !tracker.isPiPModeActive else { return }
        if forced {
            tracker.markForcedCrispPending()
        }
        let effectiveForced = forced || tracker.hasPendingForcedCrisp
        let token = expectedToken ?? tracker.bumpCrispToken()
        tracker.scheduleCrisp(token: token, delayMs: delayMs) { [weak self, weak tracker] in
            guard let self, let tracker else { return }
            guard !tracker.isPiPModeActive else { return }
            guard tracker.shouldEmitCrisp(forToken: token) else { return }
            let frameId = tracker.beginCrispSnapshot()
            guard let latest = self.captureSource.latestFrame() else { return }

            let viewport = tracker.viewport
            let liveProfile = tracker.currentEncodingProfile()
            let limits = Self.resolvedCrispLimits(viewport: viewport, profile: liveProfile)

            let t0 = CFAbsoluteTimeGetCurrent()
            let preferQOI = tracker.capabilities.crispQoiLzfse
            guard let packet = self.frameEncoder.encodeViewportCrisp(
                frame: latest,
                frameId: frameId,
                viewport: viewport,
                maxLongEdge: limits.maxLongEdge,
                pngByteBudget: limits.pngBudget,
                jpegFallbackQuality: liveProfile.crispJPEGQuality,
                forced: effectiveForced,
                preferQOILZFSE: preferQOI
            ) else {
                self.diagnosticLog.recordMilestone("crisp", "encodeFailed forced=\(forced)")
                return
            }
            let crispMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            if packet.count > 4 && packet[4] == BinaryFrameEncoding.jpeg.rawValue {
                self.diagnosticLog.record("crisp", "jpegFallback bytes=\(packet.count) ms=\(Int(crispMs.rounded()))")
            }
            // Serialize publication with patch sends, without making them wait for PNG encoding.
            self.encodeQueue.async {
                guard !tracker.isPiPModeActive else { return }
                guard tracker.shouldEmitCrisp(forToken: token) else { return }
                tracker.registerCrispInFlight(frameId: frameId, bytes: packet.count)
                let outcome = tracker.session.sendBinaryWithOutcome(packet, priority: .crisp)
                if outcome.overwrotePendingCrisp {
                    self.diagnosticLog.record("crisp", "tileOverwrotePending bytes=\(packet.count)")
                }
                if outcome.accepted {
                    let changed = tracker.recordCrispSent(
                        frameId: frameId,
                        bytes: packet.count,
                        crispMs: crispMs,
                        token: token,
                        queuedInPendingCrisp: outcome.queuedInPendingCrisp,
                        overwrotePendingCrisp: outcome.overwrotePendingCrisp
                    )
                    if let changed, let current = self.captureSource.latestFrame() {
                        self.sendDynamicFrame(current, to: tracker, catchUpRect: changed)
                    }
                } else {
                    tracker.unregisterCrispInFlight(frameId: frameId)
                }
            }
        }
    }

    private func publishPeriodicStats() {
        guard let tracker = trackerLock.withLock({ $0 }) else { return }
        let snap = snapshotLock.withLock { $0 }
        let m = tracker.sampleStats()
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
            crispMs: m.crispMs,
            wireProtocol: tracker.session.wireProtocol
        )
        sendEncodable(msg, to: tracker.session)
        self.lastEncodeMs = m.encodeMs
        syncConnectedClientsList()
    }

    // MARK: - Incoming Control & Uplink Binary Dispatch

    private nonisolated func activeTracker(for session: any ClientSession) -> ClientStreamTracker? {
        trackerLock.withLock { current in
            current?.session.id == session.id ? current : nil
        }
    }

    private nonisolated func handleIncomingBinary(session: any ClientSession, data: Data) {
        guard activeTracker(for: session) != nil, virtualMicBridge.isEnabled else { return }
        guard let decoded = try? FrameCodec.unpack(data),
              decoded.header.frameType == .micAudio,
              decoded.header.encoding == .pcmS16LE else {
            return
        }
        virtualMicBridge.enqueuePCMS16LE(decoded.payload)
    }

    nonisolated private func handleIncomingText(session: any ClientSession, text: String) {
        guard let message = ClientControlMessage.parse(jsonText: text) else {
            sendEncodable(ErrorMessage(code: "invalid_message", message: HostNotice.invalidMessage.rawValue), to: session)
            return
        }

        let tracker = activeTracker(for: session)

        switch message {
        case .clientHello(let caps):
            if let tracker {
                tracker.applyClientCapabilities(caps)
                diagnosticLog.recordMilestone(
                    "caps",
                    "hevc=\(caps.hevc) hevc444=\(caps.hevc444) hevc42210=\(caps.hevc42210) qoi=\(caps.crispQoiLzfse) dirty=\(caps.dirtyRects) pref=\(Self.preferredVideoCodec(for: caps).statsCodecName)"
                )
                Task { @MainActor [weak self] in
                    await self?.updateStreamCursorAndEngineSummary()
                    self?.pollAndPushSystemCursorIfNeeded()
                }
                if let latest = captureSource.latestFrame() {
                    sendDynamicFrame(latest, to: tracker)
                }
            }

        case .ack(let frameId, _, _, _, let recvTimeUs):
            if let tracker,
               let skipped = tracker.handleAck(frameId: frameId, recvTimeUs: recvTimeUs),
               let latest = captureSource.latestFrame() {
                sendDynamicFrame(latest, to: tracker, replaySkipped: skipped)
            }

        case .ping(let ts):
            sendEncodable(PongMessage(ts: ts), to: session)

        case .viewport(let rect):
            if let tracker {
                let token = tracker.setViewport(rect)
                scheduleAdaptiveCrispTile(for: tracker, expectedToken: token)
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
            if button == .left {
                lastLeftMouseDownNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            }
            syncWindowBoundsIfNeeded(throttled: false)
            inputHandler.mouseDown(button: button, nx: x, ny: y)
            if let mock = captureSource as? MockCaptureProvider {
                mock.updateMockCursor(nx: x, ny: y)
            }

        case .mouseUp(let x, let y, let button):
            lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            let isNonDragLeftClick: Bool = {
                guard button == .left else { return false }
                let down = lastLeftMouseDownNormLock.withLock { pt -> CGPoint? in
                    let prev = pt
                    pt = nil
                    return prev
                }
                guard let down else { return false }
                return hypot(x - Double(down.x), y - Double(down.y)) <= 0.015
            }()
            syncWindowBoundsIfNeeded(throttled: false)
            captureSource.noteUserInput()
            inputHandler.mouseUp(button: button, nx: x, ny: y)
            if isNonDragLeftClick {
                scheduleClickInputFocusProbe(atX: x, y: y, session: session)
            }
            if focusOverlayLock.withLock({ $0.showingOverlay }) {
                Task { @MainActor [weak self] in
                    self?.scheduleFocusOverlayDismissCheck(delayMs: 550, preferPreOverlayWindow: false, session: session)
                }
            }

        case .click(let x, let y, let button, let clickCount):
            lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
            syncWindowBoundsIfNeeded(throttled: false)
            captureSource.noteUserInput()
            inputHandler.click(button: button, nx: x, ny: y, clickCount: clickCount)
            if let mock = captureSource as? MockCaptureProvider {
                mock.updateMockCursor(nx: x, ny: y)
            }
            if button == .left {
                scheduleClickInputFocusProbe(atX: x, y: y, session: session)
            }
            if focusOverlayLock.withLock({ $0.showingOverlay }) {
                Task { @MainActor [weak self] in
                    self?.scheduleFocusOverlayDismissCheck(delayMs: 550, preferPreOverlayWindow: false, session: session)
                }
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
                captureSource.noteUserInput()
                dispatchKeyInFocusMode(
                    resolved: resolved,
                    modifiers: KeyModifiers.from(names: modifiers),
                    isCombo: false,
                    session: session
                )
            }

        case .keyUp(let key, let code, let modifiers):
            if let resolved = code ?? key {
                inputHandler.keyUp(code: resolved, modifiers: KeyModifiers.from(names: modifiers))
            }

        case .keyCombo(let key, let code, let modifiers):
            if let resolved = code ?? key {
                captureSource.noteUserInput()
                dispatchKeyInFocusMode(
                    resolved: resolved,
                    modifiers: KeyModifiers.from(names: modifiers),
                    isCombo: true,
                    session: session
                )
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
            captureSource.noteUserInput()
            inputHandler.injectPrompt(text: promptText, submit: submit, deleteCount: deleteCount) { [weak self, weak tracker] in
                guard let self else { return }
                self.scheduleInputCrispSettle(for: tracker, noteCaptureInput: true)
            }
            if !promptText.isEmpty, let mock = captureSource as? MockCaptureProvider {
                mock.recordMockPrompt(promptText)
            }
            if submit {
                sendEncodable(PromptAckMessage(ok: true, length: promptText.count, submitted: true), to: session)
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
                    try await self.performTargetSwitch(target)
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
                scheduleCrispTile(for: tracker, delayMs: 0, expectedToken: token, forced: true)
            }

        case .clipboardSet(let text, let paste):
            let capturedTracker = tracker
            Task { @MainActor [weak self] in
                guard let self else { return }
                let canPaste = paste && (self.isMockMode || AXIsProcessTrusted())
                if canPaste {
                    self.captureSource.noteUserInput()
                }
                await self.inputHandler.writeClipboard(text, paste: canPaste)
                if canPaste {
                    self.scheduleInputCrispSettle(for: capturedTracker, noteCaptureInput: true)
                }
                self.sendEncodable(ClipboardAckMessage(ok: true, length: text.count), to: session)
            }

        case .clipboardImageSet(let dataBase64, let paste):
            let capturedTracker = tracker
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Reject oversized base64 payloads (> 6 MB decoded) before allocating large buffers.
                guard dataBase64.utf8.count <= 8_500_000,
                      let pngData = Data(base64Encoded: dataBase64),
                      !pngData.isEmpty,
                      pngData.count <= JustRemoteProtocol.maxClipboardImageBytes else {
                    self.sendEncodable(ClipboardAckMessage(ok: false, length: 0), to: session)
                    return
                }
                let canPaste = paste && (self.isMockMode || AXIsProcessTrusted())
                if canPaste {
                    self.captureSource.noteUserInput()
                }
                let ok = await self.inputHandler.writeClipboardImage(pngData, paste: canPaste)
                if ok && canPaste {
                    self.scheduleInputCrispSettle(for: capturedTracker, noteCaptureInput: true)
                }
                self.sendEncodable(ClipboardAckMessage(ok: ok, length: ok ? pngData.count : 0), to: session)
            }

        case .fileDropStart(let id, let fileName, let totalBytes):
            runFileDrop(id: id, session: session) {
                try fileDropReceiver.start(sessionID: session.id, id: id, fileName: fileName, totalBytes: totalBytes)
            }

        case .fileDropChunk(let id, let index, let dataBase64):
            runFileDrop(id: id, session: session) {
                try fileDropReceiver.appendChunk(sessionID: session.id, id: id, index: index, dataBase64: dataBase64)
            }

        case .fileDropFinish(let id, let revealInFinder, let sha256):
            runFileDrop(id: id, session: session) {
                let saved = try fileDropReceiver.finish(
                    sessionID: session.id,
                    id: id,
                    revealInFinder: revealInFinder,
                    expectedSHA256: sha256
                )
                sendEncodable(FileDropResultMessage(id: id, ok: true, savedName: saved.savedName, message: ""), to: session)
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

    private nonisolated func runFileDrop(id: String, session: any ClientSession, body: () throws -> Void) {
        do {
            try body()
        } catch let err as FileDropReceiver.FileDropError {
            sendEncodable(FileDropResultMessage(id: id, ok: false, message: err.userMessage), to: session)
        } catch {
            sendEncodable(FileDropResultMessage(id: id, ok: false, message: HostNotice.saveFailed.rawValue), to: session)
        }
    }

    private func invokeDockOverlayAction(
        name: String,
        dockNotification: String,
        missionControlArg: String?,
        fallbackCode: String,
        fallbackModifiers: KeyModifiers,
        session: any ClientSession
    ) async {
        await handleSystemOverlayAction(name: name, session: session) { [self] in
            if isMockMode {
                inputHandler.keyCombo(code: fallbackCode, modifiers: fallbackModifiers)
            } else if !Self.sendCoreDockNotification(dockNotification),
                      !Self.launchMissionControl(argument: missionControlArg) {
                inputHandler.keyCombo(code: fallbackCode, modifiers: fallbackModifiers)
            }
        }
    }

    private func sendActionResult(
        name: String,
        ok: Bool,
        message: String = "",
        to session: any ClientSession,
        audioEnabled: Bool? = nil,
        privacyModeEnabled: Bool? = nil,
        autoLockOnDisconnect: Bool? = nil,
        micDriverInstalled: Bool? = nil,
        micEnabled: Bool? = nil
    ) {
        sendEncodable(
            ActionResultMessage(
                name: name,
                ok: ok,
                message: message,
                keepAwake: isSleepPreventionActive,
                audioEnabled: audioEnabled,
                privacyModeEnabled: privacyModeEnabled,
                autoLockOnDisconnect: autoLockOnDisconnect,
                micDriverInstalled: micDriverInstalled,
                micEnabled: micEnabled
            ),
            to: session
        )
    }

    private func performKeyComboAction(
        name: String,
        session: any ClientSession,
        run: () -> Void
    ) {
        guard isMockMode || AXIsProcessTrusted() else {
            sendActionResult(name: name, ok: false, message: HostNotice.accessibilityPermission.rawValue, to: session)
            return
        }
        run()
        sendActionResult(name: name, ok: true, to: session)
    }

    private func handleHostAction(name: String, params: [String: String], session: any ClientSession) async {
        guard isRunning, server.activeSession === session else { return }
        switch name {
        case "wakeDisplay":
            let ok = isMockMode ? true : SleepPreventer.wakeDisplay()
            sendActionResult(name: name, ok: ok, message: ok ? "" : HostNotice.wakeFailed.rawValue, to: session)

        case "watchApps":
            var sentIcons = Set<Int32>()
            appSwitcher.onChange = { [weak self, weak session] in
                guard let self, let session, self.server.activeSession === session else { return }
                let apps = self.appSwitcher.list(knownIcons: sentIcons)
                for app in apps where app.icon != nil { sentIcons.insert(app.id) }
                self.sendEncodable(AppsUpdateMessage(apps: apps), to: session)
            }
            appSwitcher.onChange?()

        case "activateApp":
            let targetID = Int32(params["id"] ?? "")
            let ok = targetID.map { id in
                appSwitcher.activate(id) { [weak self] launchedPID in
                    guard let self, self.isWindowFocusModeEnabled else { return }
                    self.scheduleAutoFollowFrontmostWindow(preferredPID: launchedPID)
                }
            } ?? false
            diagnosticLog.recordMilestone("app", "activate id=\(targetID.map(String.init) ?? "nil") ok=\(ok)")
            sendActionResult(name: name, ok: ok, message: ok ? "" : HostNotice.appSwitchFailed.rawValue, to: session)
            if ok, let targetID, targetID > 0, isWindowFocusModeEnabled {
                scheduleAutoFollowFrontmostWindow(preferredPID: targetID)
            }

        case "refreshTargets":
            await refreshTargets()
            sendActionResult(name: name, ok: true, to: session)

        case "setKeepAwake":
            let enabled = (params["enabled"]?.lowercased() != "false")
            setKeepAwakeEnabled(enabled)
            sendActionResult(name: name, ok: true, to: session)

        case "missionControl":
            await invokeDockOverlayAction(
                name: name, dockNotification: "com.apple.expose.awake",
                missionControlArg: nil, fallbackCode: "ArrowUp", fallbackModifiers: [.control], session: session
            )

        case "appExpose":
            await invokeDockOverlayAction(
                name: name, dockNotification: "com.apple.expose.front.awake",
                missionControlArg: "2", fallbackCode: "ArrowDown", fallbackModifiers: [.control], session: session
            )

        case "spaceLeft":
            performKeyComboAction(name: name, session: session) {
                inputHandler.keyCombo(code: "ArrowLeft", modifiers: [.control])
            }

        case "spaceRight":
            performKeyComboAction(name: name, session: session) {
                inputHandler.keyCombo(code: "ArrowRight", modifiers: [.control])
            }

        case "showDesktop":
            await invokeDockOverlayAction(
                name: name, dockNotification: "com.apple.showdesktop.awake",
                missionControlArg: "1", fallbackCode: "F11", fallbackModifiers: [], session: session
            )

        case "launchpad":
            await handleSystemOverlayAction(
                name: name,
                session: session,
                invoke: { [self] in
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
                },
                dismiss: { [self] in
                    if isMockMode {
                        inputHandler.keyCombo(code: "Space", modifiers: [.command])
                    } else if AXIsProcessTrusted() {
                        inputHandler.keyCombo(code: "Escape", modifiers: [])
                    }
                }
            )

        case "zoomIn":
            performKeyComboAction(name: name, session: session) {
                inputHandler.keyCombo(code: "Equal", modifiers: [.command])
            }

        case "zoomOut":
            performKeyComboAction(name: name, session: session) {
                inputHandler.keyCombo(code: "Minus", modifiers: [.command])
            }

        case "lockScreen":
            performKeyComboAction(name: name, session: session) {
                if let lockScreenAction {
                    lockScreenAction()
                } else {
                    inputHandler.keyCombo(code: "KeyQ", modifiers: [.control, .command])
                }
            }

        case "setAutoLockOnDisconnect":
            let enabled = (params["enabled"]?.lowercased() == "true")
            setAutoLockOnDisconnectEnabled(enabled)
            sendActionResult(name: name, ok: true, to: session, autoLockOnDisconnect: enabled)

        case "setCursorVisible":
            let visible = (params["visible"]?.lowercased() != "false")
            activeTracker(for: session)?.setRequestedCursorVisible(visible)
            await updateStreamCursorAndEngineSummary()
            sendActionResult(name: name, ok: true, to: session)

        case "setMic":
            let enabled = (params["enabled"]?.lowercased() == "true")
            let switchDefault = (params["switchDefault"]?.lowercased() != "false")
            refreshMicDriverStatus(notifyClient: false)
            if enabled {
                guard isMicDriverInstalled else {
                    sendActionResult(
                        name: name, ok: false, message: HostNotice.micDriverNotInstalled.rawValue,
                        to: session, micDriverInstalled: false, micEnabled: false
                    )
                    return
                }
                do {
                    try virtualMicBridge.enable(switchDefaultInput: switchDefault)
                    self.isMicEnabled = true
                    syncSharedSnapshot()
                    sendActionResult(name: name, ok: true, to: session, micDriverInstalled: true, micEnabled: true)
                } catch {
                    virtualMicBridge.disable()
                    self.isMicEnabled = false
                    syncSharedSnapshot()
                    sendActionResult(
                        name: name, ok: false, message: HostNotice.micStartFailed.rawValue,
                        to: session, micDriverInstalled: isMicDriverInstalled, micEnabled: false
                    )
                }
            } else {
                virtualMicBridge.disable()
                self.isMicEnabled = false
                syncSharedSnapshot()
                sendActionResult(
                    name: name, ok: true, to: session,
                    micDriverInstalled: isMicDriverInstalled, micEnabled: false
                )
            }

        case "requestKeyframe":
            if let tracker = activeTracker(for: session) {
                tracker.resetForTargetSwitch()
                if let latest = captureSource.latestFrame() {
                    sendDynamicFrame(latest, to: tracker)
                }
            }
            sendActionResult(name: name, ok: true, to: session)

        case "setVirtualDisplay":
            await handleSetVirtualDisplay(params: params, session: session)

        case "focusWindow":
            await handleFocusWindow(params: params, session: session)

        case "exitFocusWindow":
            await handleExitFocusWindow(session: session)

        case "setWindowFocusMode":
            await handleSetWindowFocusMode(params: params, session: session)

        case "setPiPMode":
            let enabled = (params["enabled"]?.lowercased() == "true")
            if let tracker = activeTracker(for: session) {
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
            sendActionResult(name: name, ok: true, to: session, audioEnabled: isAudioEnabled, privacyModeEnabled: isPrivacyModeEnabled)

        case "setAudio":
            let enabled = (params["enabled"]?.lowercased() == "true")
            let muteMac = (params["muteMac"]?.lowercased() != "false")
            await setAudioEnabled(enabled, muteMac: muteMac)
            sendActionResult(name: name, ok: true, to: session, audioEnabled: isAudioEnabled, privacyModeEnabled: isPrivacyModeEnabled)

        case "setPrivacyMode":
            let enabled = (params["enabled"]?.lowercased() == "true")
            await setPrivacyModeEnabled(enabled, reason: "remote")
            sendActionResult(name: name, ok: true, to: session, audioEnabled: isAudioEnabled, privacyModeEnabled: isPrivacyModeEnabled)

        case "getDiagnostics":
            let tracker = activeTracker(for: session)
            let summary = buildDiagnosticSummary(for: tracker)
            let snapshot = diagnosticLog.formattedSnapshot(summary: summary)
            persistDiagnosticsSnapshot(tracker: tracker, preformatted: snapshot)
            sendActionResult(name: name, ok: true, message: snapshot, to: session)

        default:
            sendActionResult(name: name, ok: false, message: HostNotice.unsupportedAction.rawValue + "：\(name)", to: session)
        }
    }

    private func buildDiagnosticSummary(for tracker: ClientStreamTracker? = nil) -> String {
        let streamSummary = tracker?.currentDiagnosticSummary() ?? "idle"
        let vdInfo: String
        if let vd = virtualDisplayManager.lastPinnedModeSummary {
            vdInfo = "\(vd.logicalW)x\(vd.logicalH) (\(vd.pixelW)x\(vd.pixelH) \(vd.isHiDPI ? "2xHiDPI" : "1xFallback"))"
        } else {
            vdInfo = isVirtualDisplayActive ? "active" : "off"
        }
        let quicInfo = activeQUICPort.map { " quic=\($0)" } ?? ""
        let micInfo = isMicEnabled
            ? " mic=on(samples=\(virtualMicBridge.totalEnqueuedSamples),maxPeak=\(String(format: "%.2f", virtualMicBridge.maxPeak)),lastPeak=\(String(format: "%.2f", virtualMicBridge.recentPeak)))"
            : ""
        return "macOS Host v\(JustRemoteProtocol.appVersion)\(quicInfo) | target=\(activeTarget.type.rawValue)#\(activeTarget.id) | vd=\(vdInfo) | focus=\(isWindowFocusModeEnabled) overlay=\(isShowingFocusOverlay) | audio=\(isAudioEnabled) privacy=\(isPrivacyModeEnabled)\(micInfo) | \(streamSummary)"
    }

    private func persistDiagnosticsSnapshot(tracker: ClientStreamTracker?, preformatted: String? = nil) {
        guard let diagnosticStore, !diagnosticLog.isEmpty else { return }
        let content = preformatted ?? diagnosticLog.formattedSnapshot(summary: buildDiagnosticSummary(for: tracker))
        diagnosticStore.save(sessionID: diagnosticSessionID, content: content)
    }

    /// Creates, dynamically resizes, or destroys the 2× Retina HiDPI adaptive virtual display matching iPhone Duo's aspect ratio.
    private func handleSetVirtualDisplay(params: [String: String], session: any ClientSession) async {
        virtualDisplayGeneration &+= 1
        let vdGen = virtualDisplayGeneration
        let enabled = (params["enabled"]?.lowercased() != "false")
        let reqW = Int(Double(params["width"] ?? "") ?? 1336)
        let reqH = Int(Double(params["height"] ?? "") ?? 940)

        if !enabled {
            isApplyingVirtualDisplay = false
            preFocusExpandedVirtualDisplaySize = nil
            let wasMirrored = virtualDisplayManager.mirroredPhysicalDisplayID != nil
            await teardownVirtualDisplayAndRestorePhysicalDisplay(
                fallbackDisplayID: nil,
                expectedVDGen: vdGen,
                sleepBeforeRestore: wasMirrored
            )
            guard virtualDisplayGeneration == vdGen else { return }
            sendActionResult(name: "setVirtualDisplay", ok: true, to: session)
            return
        }

        if reqW > 0 && reqH > 0 {
            lastWindowFocusViewport = (reqW, reqH)
        }
        if isMockMode {
            preFocusExpandedVirtualDisplaySize = nil
            guard let mock = captureSource as? MockCaptureProvider,
                  let vd = mock.setMockVirtualDisplay(enabled: true, logicalWidth: reqW, logicalHeight: reqH) else {
                sendActionResult(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayFailed.rawValue, to: session)
                return
            }
            isVirtualDisplayActive = true
            let desiredTarget: ActiveTarget
            if activeTarget.type == .window,
               let win = windows.first(where: { $0.id == activeTarget.id }) {
                _ = windowFocusManager.focusAndFit(
                    window: win,
                    requestedWidth: reqW,
                    requestedHeight: reqH,
                    visibleDisplayBounds: vd.logicalBounds
                )
                desiredTarget = ActiveTarget(type: .window, id: win.id)
            } else if isWindowFocusModeEnabled && isShowingFocusOverlay {
                desiredTarget = ActiveTarget(type: .display, id: vd.id)
            } else {
                if windowFocusManager.hasSavedFrames {
                    windowFocusManager.restoreAll()
                }
                if isWindowFocusModeEnabled {
                    disableWindowFocusMode()
                }
                desiredTarget = ActiveTarget(type: .display, id: vd.id)
            }
            if let catalog = try? await captureSource.selectTarget(desiredTarget) {
                guard virtualDisplayGeneration == vdGen, isRunning, !connectedClients.isEmpty else { return }
                if catalog.activeTarget.type == .display && !(isWindowFocusModeEnabled && isShowingFocusOverlay) {
                    if windowFocusManager.hasSavedFrames {
                        windowFocusManager.restoreAll()
                    }
                    if isWindowFocusModeEnabled {
                        disableWindowFocusMode()
                    }
                }
                publishSwitchedTargetCatalog(catalog, syncLiveBounds: false)
            } else if windowFocusManager.hasSavedFrames && !(isWindowFocusModeEnabled && isShowingFocusOverlay) {
                windowFocusManager.restoreAll()
            }
            guard virtualDisplayGeneration == vdGen, isRunning, server.activeSession === session else { return }
            sendActionResult(name: "setVirtualDisplay", ok: true, to: session)
            return
        }

        // Real macOS CGVirtualDisplay + Mirror Master path (brings real Menu Bar, Dock & all open windows!)
        isApplyingVirtualDisplay = true
        defer {
            if virtualDisplayGeneration == vdGen {
                isApplyingVirtualDisplay = false
            }
        }

        let preferredPhysicalDisplayID: CGDirectDisplayID? = {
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
            return nil
        }()
        guard let sourcePhysicalDisplayID = VirtualDisplayManager.resolvePhysicalDisplayID(
            preferred: preferredPhysicalDisplayID
        ) else {
            sendActionResult(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayUnavailable.rawValue, to: session)
            return
        }

        // In Single-Window Focus Mode, only the window below the macOS Menu Bar is streamed to the client,
        // so include the live vertical system chrome inset (Menu Bar + visible Dock) in the virtual display height
        // up front: e.g. 1018×(716+30) = 1018×746 -> usable workspace is natively 1018×716 (0px black bars!).
        let clampedRawReq = VirtualDisplayManager.clampLogicalSize(width: reqW, height: reqH)
        let effectiveVDTarget: (width: Int, height: Int)
        if isWindowFocusModeEnabled {
            let referenceDisplayID = virtualDisplayManager.activeSpec?.displayID ?? sourcePhysicalDisplayID
            let referenceIsVirtual = virtualDisplayManager.activeSpec != nil
            let chromeInset = WindowFocusManager.verticalChromeInset(
                for: referenceDisplayID,
                isVirtualDisplay: referenceIsVirtual
            )
            effectiveVDTarget = WindowFocusManager.focusModeVirtualDisplaySize(
                requestedWidth: clampedRawReq.width,
                requestedHeight: clampedRawReq.height,
                verticalChromeInset: chromeInset
            )
            preFocusExpandedVirtualDisplaySize = (effectiveVDTarget != clampedRawReq)
                ? (clampedRawReq.width, clampedRawReq.height)
                : nil
        } else {
            effectiveVDTarget = clampedRawReq
            preFocusExpandedVirtualDisplaySize = nil
        }

        // Idempotent no-op guard: skip teardown/recreation if exact target logical size, confirmed mirror,
        // and true 2× HiDPI pixels are already live (including while streaming a focused window).
        if let existingSpec = virtualDisplayManager.activeSpec,
           virtualDisplayManager.isActive,
           virtualDisplayManager.isMirrorConfirmed,
           existingSpec.logicalWidth == effectiveVDTarget.width,
           existingSpec.logicalHeight == effectiveVDTarget.height,
           (activeTarget.type == .window || (activeTarget.type == .display && activeTarget.id == existingSpec.displayID)),
           let live = virtualDisplayManager.liveDimensions(),
           live.pixelWidth >= effectiveVDTarget.width * 2 - 4,
           live.pixelHeight >= effectiveVDTarget.height * 2 - 4 {
            sendActionResult(name: "setVirtualDisplay", ok: true, to: session)
            return
        }

        guard let appliedVD = await applyVirtualDisplayAndAttachMirror(
            logicalWidth: effectiveVDTarget.width,
            logicalHeight: effectiveVDTarget.height,
            physicalDisplayID: sourcePhysicalDisplayID,
            expectedVDGen: vdGen,
            expectedFocusGen: nil,
            session: session,
            logTag: "vd"
        ) else {
            guard virtualDisplayGeneration == vdGen else { return }
            sendActionResult(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayUnavailable.rawValue, to: session)
            return
        }
        let vdID = appliedVD.spec.displayID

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

        let attempts = appliedVD.created ? 10 : 6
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
                        abs(d.logicalWidth - effectiveVDTarget.width) <= 4
                            && abs(d.logicalHeight - effectiveVDTarget.height) <= 4
                            && d.width >= effectiveVDTarget.width * 2 - 4
                            && d.height >= effectiveVDTarget.height * 2 - 4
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

        if let switchedCatalog, virtualDisplayManager.isMirrorConfirmed {
            var finalCatalog = switchedCatalog
            if activeTarget.type == .window {
                let liveWindowID = activeTarget.id
                let expectedFocusGen = focusGeneration
                if let win = switchedCatalog.windows.first(where: { $0.id == liveWindowID }) {
                    let visBounds = WindowFocusManager.visibleDisplayBounds(for: CGDirectDisplayID(vdID))
                    let fitOutcome = await fitWindowWithScreenSettleRetry(
                        window: win,
                        reqW: clampedRawReq.width,
                        reqH: clampedRawReq.height,
                        displayID: CGDirectDisplayID(vdID),
                        expectedFocusGen: expectedFocusGen,
                        expectedVDGen: vdGen,
                        session: session
                    )
                    guard virtualDisplayGeneration == vdGen, isRunning, !connectedClients.isEmpty else {
                        return
                    }
                    if fitOutcome.applied && focusGeneration == expectedFocusGen {
                        let shouldContinue = await applyPostSettleFocusAdjustment(
                            window: win,
                            outcome: fitOutcome,
                            reqW: clampedRawReq.width,
                            reqH: clampedRawReq.height,
                            visBounds: visBounds,
                            expectedFocusGen: expectedFocusGen,
                            expectedVDGen: vdGen,
                            session: session
                        )
                        guard shouldContinue, virtualDisplayGeneration == vdGen, isRunning, !connectedClients.isEmpty else {
                            return
                        }
                    }
                    if focusGeneration == expectedFocusGen,
                       activeTarget == ActiveTarget(type: .window, id: liveWindowID),
                       let winCatalog = try? await captureSource.selectTarget(ActiveTarget(type: .window, id: liveWindowID)) {
                        guard virtualDisplayGeneration == vdGen, isRunning, !connectedClients.isEmpty else {
                            return
                        }
                        finalCatalog = winCatalog
                    } else if focusGeneration == expectedFocusGen {
                        // Re-attaching focused window failed; restore pre-focus bounds & exit focus mode cleanly.
                        windowFocusManager.restoreAll()
                        disableWindowFocusMode()
                    }
                } else {
                    windowFocusManager.restoreAll()
                    disableWindowFocusMode()
                }
            } else if isWindowFocusModeEnabled && isShowingFocusOverlay {
                // Preserve focus-overlay pass-through on the resized virtual display without restoring saved frames.
            } else {
                if windowFocusManager.hasSavedFrames {
                    windowFocusManager.restoreAll()
                }
                if isWindowFocusModeEnabled {
                    disableWindowFocusMode()
                }
            }
            if isPrivacyModeEnabled {
                let refreshedIDs = privacyCurtain.refreshCurtainsForScreenChange()
                await captureSource.setExcludedWindowIDs(Set(refreshedIDs))
            }
            publishSwitchedTargetCatalog(finalCatalog)
            guard virtualDisplayGeneration == vdGen, isRunning, server.activeSession === session else { return }
            sendActionResult(name: "setVirtualDisplay", ok: true, to: session)
        } else {
            // Graceful fallback: tear down un-capturable or un-mirrored virtual display so user keeps their real display cleanly.
            let errNotice = virtualDisplayManager.isMirrorConfirmed
                ? HostNotice.virtualDisplayTimeout.rawValue
                : HostNotice.virtualDisplayUnavailable.rawValue
            await teardownVirtualDisplayAndRestorePhysicalDisplay(
                fallbackDisplayID: sourcePhysicalDisplayID,
                expectedVDGen: vdGen
            )
            guard virtualDisplayGeneration == vdGen else { return }
            sendActionResult(name: "setVirtualDisplay", ok: false, message: errNotice, to: session)
        }
    }

    private func teardownVirtualDisplayAndRestorePhysicalDisplay(
        fallbackDisplayID: CGDirectDisplayID?,
        expectedVDGen: UInt64,
        sleepBeforeRestore: Bool = true
    ) async {
        focusGeneration &+= 1
        disableWindowFocusMode()
        disableVirtualDisplayIfActive()
        if sleepBeforeRestore {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard isActiveContext(vdGen: expectedVDGen) else { return }
        }
        windowFocusManager.restoreAll()
        do {
            let catalog = try await captureSource.refreshTargets()
            guard isActiveContext(vdGen: expectedVDGen) else { return }
            let targetDisplay: DisplayInfo? = {
                if let fallbackDisplayID,
                   let match = catalog.displays.first(where: { $0.id == fallbackDisplayID }) {
                    return match
                }
                return catalog.displays.first(where: \.isMain) ?? catalog.displays.first
            }()
            guard let targetDisplay else { return }
            let switched = try await captureSource.selectTarget(ActiveTarget(type: .display, id: targetDisplay.id))
            guard isActiveContext(vdGen: expectedVDGen) else { return }
            if isPrivacyModeEnabled {
                let refreshedIDs = privacyCurtain.refreshCurtainsForScreenChange()
                await captureSource.setExcludedWindowIDs(Set(refreshedIDs))
            }
            publishSwitchedTargetCatalog(switched)
        } catch {
            // Best-effort restore back to physical display.
        }
    }

    private func isActiveContext(
        vdGen: UInt64? = nil,
        focusGen: UInt64? = nil,
        session: (any ClientSession)? = nil,
        requireFocusMode: Bool = false,
        requireOverlay: Bool = false
    ) -> Bool {
        guard isRunning, !connectedClients.isEmpty else { return false }
        if let vdGen, virtualDisplayGeneration != vdGen { return false }
        if let focusGen, focusGeneration != focusGen { return false }
        if let session, server.activeSession !== session { return false }
        if requireFocusMode && !isWindowFocusModeEnabled { return false }
        if requireOverlay && !isShowingFocusOverlay { return false }
        return true
    }

    /// Single-Window Focus Mode (legacy per-window entry): snapshots original bounds, fits window, and streams it.
    private func handleFocusWindow(params: [String: String], session: any ClientSession) async {
        guard let rawID = params["id"], let windowID = UInt32(rawID) else {
            sendActionResult(name: "focusWindow", ok: false, message: HostNotice.targetNotFound.rawValue, to: session)
            return
        }
        let reqW = Int(Double(params["width"] ?? "") ?? 0)
        let reqH = Int(Double(params["height"] ?? "") ?? 0)
        if reqW > 0 && reqH > 0 {
            lastWindowFocusViewport = (reqW, reqH)
        }
        await focusWindowInternal(
            windowID: windowID,
            reqW: reqW,
            reqH: reqH,
            actionName: "focusWindow",
            session: session,
            sendActionResult: true
        )
    }

    /// Peer View Mode toggle (`完整桌面` ↔ `单窗专注`): focuses the active Mac frontmost window and
    /// automatically follows app switches (via Edge Capsule App Switcher or ⌘Tab), restoring all window frames on exit.
    private func handleSetWindowFocusMode(params: [String: String], session: any ClientSession) async {
        let enabled = (params["enabled"]?.lowercased() == "true")
        let reqW = Int(Double(params["width"] ?? "") ?? 0)
        let reqH = Int(Double(params["height"] ?? "") ?? 0)
        if reqW > 0 && reqH > 0 {
            lastWindowFocusViewport = (reqW, reqH)
        }

        if !enabled {
            disableWindowFocusMode()
            await exitWindowFocusInternal(actionName: "setWindowFocusMode", session: session)
            return
        }

        isWindowFocusModeEnabled = true
        startFrontmostAppObserverIfNeeded()
        do {
            let refreshed = try await captureSource.refreshTargets()
            guard isRunning, server.activeSession === session, isWindowFocusModeEnabled else { return }
            let frontPID = currentFrontmostRegularAppPID()
            guard let targetWindow = selectPreferredFocusWindow(in: refreshed.windows, preferredPID: frontPID) else {
                disableWindowFocusMode()
                sendActionResult(name: "setWindowFocusMode", ok: false, message: HostNotice.targetNotFound.rawValue, to: session)
                return
            }
            let vp = lastWindowFocusViewport ?? (reqW, reqH)
            await focusWindowInternal(
                windowID: targetWindow.id,
                reqW: vp.width,
                reqH: vp.height,
                actionName: "setWindowFocusMode",
                session: session,
                sendActionResult: true
            )
        } catch {
            disableWindowFocusMode()
            sendActionResult(name: "setWindowFocusMode", ok: false, message: HostNotice.switchFailed.rawValue, to: session)
        }
    }

    private func clearFocusOverlayState() {
        let wasShowing = isShowingFocusOverlay
        overlayDismissCheckTask?.cancel()
        overlayDismissCheckTask = nil
        isShowingFocusOverlay = false
        preOverlayFocusedWindowID = nil
        if wasShowing {
            diagnosticLog.recordMilestone("focus", "overlayExit target=\(activeTarget.type.rawValue)#\(activeTarget.id)")
        }
    }

    private func disableWindowFocusMode() {
        stopFrontmostAppObserver()
        clearFocusOverlayState()
        isWindowFocusModeEnabled = false
    }

    private func publishSwitchedTargetCatalog(
        _ catalog: TargetCatalog,
        syncLiveBounds: Bool = true
    ) {
        trackerLock.withLock { $0 }?.resetForTargetSwitch()
        applyCatalog(catalog, broadcast: true)
        if syncLiveBounds, let liveBounds = captureSource.syncLiveBounds(for: catalog.activeTarget) {
            inputHandler.updateTargetBounds(liveBounds)
        }
        if let latest = captureSource.latestFrame() {
            emitImmediateFrameAndCrisp(latest)
        }
    }

    private func currentFrontmostRegularAppPID() -> pid_t? {
        guard !isMockMode, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        if let bundleID = app.bundleIdentifier, Self.focusOverlayBundleIDs.contains(bundleID) {
            return nil
        }
        return app.processIdentifier
    }

    private func isSystemFocusOverlayActive() -> Bool {
        guard !isMockMode, let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
            return false
        }
        return Self.focusOverlayBundleIDs.contains(bundleID)
    }

    private nonisolated func dispatchKeyInFocusMode(
        resolved: String,
        modifiers: KeyModifiers,
        isCombo: Bool,
        session: any ClientSession
    ) {
        let overlayState = focusOverlayLock.withLock { $0 }
        let keyCode = KeyCodeMapper.virtualKeyCode(for: resolved)
        if overlayState.focusMode && keyCode == UInt16(kVK_Space) && modifiers == .command {
            Task { @MainActor [weak self] in
                await self?.handleSpotlightKeyInFocusMode(
                    code: resolved,
                    modifiers: modifiers,
                    isCombo: isCombo,
                    session: session
                )
            }
            return
        }
        if isCombo {
            inputHandler.keyCombo(code: resolved, modifiers: modifiers)
        } else {
            inputHandler.keyDown(code: resolved, modifiers: modifiers)
        }
        if overlayState.showingOverlay && modifiers.isEmpty {
            if keyCode == UInt16(kVK_Escape) {
                Task { @MainActor [weak self] in
                    self?.scheduleFocusOverlayDismissCheck(delayMs: 220, preferPreOverlayWindow: true, session: session)
                }
            } else if keyCode == UInt16(kVK_Return) || keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                Task { @MainActor [weak self] in
                    self?.scheduleFocusOverlayDismissCheck(delayMs: 350, preferPreOverlayWindow: false, session: session)
                }
            }
        }
    }

    private func enterFocusOverlayAndSwitchToDisplay(session: any ClientSession) async -> Bool {
        preOverlayFocusedWindowID = (activeTarget.type == .window) ? activeTarget.id : preOverlayFocusedWindowID
        isShowingFocusOverlay = true
        diagnosticLog.recordMilestone("focus", "overlayEnter prevWin=\(preOverlayFocusedWindowID.map(String.init) ?? "none")")
        overlayDismissCheckTask?.cancel()
        overlayDismissCheckTask = nil
        autoFollowFocusTask?.cancel()
        autoFollowFocusTask = nil

        let switched = await switchCaptureToDisplayForOverlay(session: session)
        if !switched && isShowingFocusOverlay && activeTarget.type == .window {
            clearFocusOverlayState()
        }
        return switched
    }

    private func handleSystemOverlayAction(
        name: String,
        session: any ClientSession,
        invoke: @escaping @MainActor () -> Void,
        dismiss: (@MainActor () -> Void)? = nil
    ) async {
        guard isWindowFocusModeEnabled else {
            invoke()
            sendActionResult(name: name, ok: true, to: session)
            return
        }

        if isShowingFocusOverlay {
            overlayDismissCheckTask?.cancel()
            overlayDismissCheckTask = nil
            (dismiss ?? invoke)()
            if !isMockMode {
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard isRunning, server.activeSession === session, isWindowFocusModeEnabled, isShowingFocusOverlay else {
                    sendActionResult(name: name, ok: true, to: session)
                    return
                }
            }
            await restoreFocusAfterOverlay(session: session, preferPreOverlayWindow: true)
            sendActionResult(name: name, ok: true, to: session)
            return
        }

        let switched = await enterFocusOverlayAndSwitchToDisplay(session: session)
        if switched {
            invoke()
        }
        sendActionResult(name: name, ok: switched, message: switched ? "" : HostNotice.switchFailed.rawValue, to: session)
    }

    private func handleSpotlightKeyInFocusMode(
        code: String,
        modifiers: KeyModifiers,
        isCombo: Bool,
        session: any ClientSession
    ) async {
        let inject: () -> Void = {
            if isCombo {
                self.inputHandler.keyCombo(code: code, modifiers: modifiers)
            } else {
                self.inputHandler.keyDown(code: code, modifiers: modifiers)
            }
        }
        guard isWindowFocusModeEnabled, isRunning, server.activeSession === session else {
            inject()
            return
        }
        if isShowingFocusOverlay {
            inject()
            scheduleFocusOverlayDismissCheck(delayMs: 220, preferPreOverlayWindow: true, session: session)
            return
        }
        if await enterFocusOverlayAndSwitchToDisplay(session: session) {
            inject()
        }
    }

    private func switchCaptureToDisplayForOverlay(session: any ClientSession) async -> Bool {
        focusGeneration &+= 1
        let expectedFocusGen = focusGeneration
        do {
            let catalog = try await captureSource.refreshTargets()
            guard isActiveContext(focusGen: expectedFocusGen, session: session, requireFocusMode: true, requireOverlay: true) else {
                return false
            }
            guard let displayID = preferredFallbackDisplayID(in: catalog) else {
                return false
            }
            let switched = try await captureSource.selectTarget(ActiveTarget(type: .display, id: displayID))
            guard isActiveContext(focusGen: expectedFocusGen, requireFocusMode: true, requireOverlay: true) else {
                return false
            }
            publishSwitchedTargetCatalog(switched)
            return true
        } catch {
            return false
        }
    }

    private func scheduleFocusOverlayDismissCheck(
        delayMs: Int,
        preferPreOverlayWindow: Bool,
        session: any ClientSession
    ) {
        guard isWindowFocusModeEnabled, isShowingFocusOverlay, isRunning, !isApplyingVirtualDisplay else { return }
        overlayDismissCheckTask?.cancel()
        overlayDismissCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delayMs)) * 1_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.isWindowFocusModeEnabled,
                  self.isShowingFocusOverlay,
                  self.isRunning,
                  !self.isApplyingVirtualDisplay,
                  self.server.activeSession === session else {
                return
            }
            if self.isSystemFocusOverlayActive() {
                return
            }
            await self.restoreFocusAfterOverlay(
                session: session,
                preferPreOverlayWindow: preferPreOverlayWindow
            )
        }
    }

    private func restoreFocusAfterOverlay(
        session: any ClientSession,
        preferPreOverlayWindow: Bool
    ) async {
        guard isActiveContext(session: session, requireFocusMode: true, requireOverlay: true) else { return }
        do {
            let refreshed = try await captureSource.refreshTargets()
            guard isActiveContext(session: session, requireFocusMode: true, requireOverlay: true) else { return }
            let targetWindow = selectPreferredFocusWindow(
                in: refreshed.windows,
                preferredPID: currentFrontmostRegularAppPID(),
                preferWindowID: preferPreOverlayWindow ? preOverlayFocusedWindowID : nil,
                fallbackWindowID: preOverlayFocusedWindowID
            )
            guard let targetWindow else {
                disableWindowFocusMode()
                return
            }
            let vp = lastWindowFocusViewport ?? (0, 0)
            await focusWindowInternal(
                windowID: targetWindow.id,
                reqW: vp.width,
                reqH: vp.height,
                actionName: "setWindowFocusMode",
                session: session,
                sendActionResult: false
            )
            if isShowingFocusOverlay && activeTarget.type != .window {
                clearFocusOverlayState()
            }
        } catch {
            clearFocusOverlayState()
        }
    }

    private func selectPreferredFocusWindow(
        in candidates: [WindowInfo],
        preferredPID: pid_t?,
        preferWindowID: UInt32? = nil,
        fallbackWindowID: UInt32? = nil
    ) -> WindowInfo? {
        if let preferWindowID, let exact = candidates.first(where: { $0.id == preferWindowID }) {
            return exact
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let filtered = candidates.filter {
            $0.ownerPID != ownPID && !Self.focusOverlayBundleIDs.contains($0.bundleId)
        }
        if let preferredPID, preferredPID != ownPID {
            if let best = filtered
                .filter({ $0.ownerPID == preferredPID })
                .max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
                return best
            }
        }
        if let fallbackWindowID, let fallback = candidates.first(where: { $0.id == fallbackWindowID }) {
            return fallback
        }
        return filtered.first ?? candidates.first
    }

    private func startFrontmostAppObserverIfNeeded() {
        guard !isMockMode, frontmostAppObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if let bundleID = app.bundleIdentifier, Self.focusOverlayBundleIDs.contains(bundleID) {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.scheduleAutoFollowFrontmostWindow(preferredPID: pid)
            }
        }
        frontmostAppObservers.add(center: center, token: token)
    }

    private func stopFrontmostAppObserver() {
        autoFollowFocusTask?.cancel()
        autoFollowFocusTask = nil
        frontmostAppObservers.removeAll()
    }

    private func scheduleAutoFollowFrontmostWindow(preferredPID: pid_t?) {
        guard isWindowFocusModeEnabled, isRunning, !connectedClients.isEmpty, !isApplyingVirtualDisplay else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let preferredPID, preferredPID == ownPID { return }

        overlayDismissCheckTask?.cancel()
        overlayDismissCheckTask = nil
        autoFollowFocusTask?.cancel()
        autoFollowFocusTask = Task { @MainActor [weak self] in
            // Cold-launched apps (e.g. opened from Dock pins in Edge Capsule or Launchpad) can activate before
            // their first on-screen window finishes materializing. Poll briefly until the target PID's window appears.
            let retryDelaysNs: [UInt64] = preferredPID == nil
                ? [160_000_000]
                : [160_000_000, 220_000_000, 280_000_000, 340_000_000, 400_000_000]

            for (attemptIndex, delayNs) in retryDelaysNs.enumerated() {
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled,
                      let self,
                      self.isWindowFocusModeEnabled,
                      self.isRunning,
                      !self.isApplyingVirtualDisplay,
                      let session = self.server.activeSession else {
                    return
                }
                guard let refreshed = try? await self.captureSource.refreshTargets() else { return }
                guard !Task.isCancelled,
                      self.isWindowFocusModeEnabled,
                      self.isRunning,
                      self.server.activeSession === session else {
                    return
                }
                let pid = preferredPID ?? self.currentFrontmostRegularAppPID()
                // If we are already focused on a live window of this exact app (e.g. `focusAndFit` just activated it
                // and shrank it smaller than a sibling window), stay on the chosen window instead of jumping to a sibling.
                if let pid,
                   self.activeTarget.type == .window,
                   refreshed.windows.first(where: { $0.id == self.activeTarget.id })?.ownerPID == pid {
                    return
                }
                let targetWindow: WindowInfo?
                if let pid {
                    targetWindow = refreshed.windows
                        .filter { $0.ownerPID == pid }
                        .max(by: { ($0.width * $0.height) < ($1.width * $1.height) })
                    if targetWindow == nil {
                        if attemptIndex + 1 < retryDelaysNs.count { continue }
                        if self.isShowingFocusOverlay {
                            await self.restoreFocusAfterOverlay(session: session, preferPreOverlayWindow: true)
                        }
                        return
                    }
                } else {
                    targetWindow = self.selectPreferredFocusWindow(in: refreshed.windows, preferredPID: nil)
                }
                guard let targetWindow, self.activeTarget != ActiveTarget(type: .window, id: targetWindow.id) else {
                    return
                }
                let vp = self.lastWindowFocusViewport ?? (0, 0)
                await self.focusWindowInternal(
                    windowID: targetWindow.id,
                    reqW: vp.width,
                    reqH: vp.height,
                    actionName: "setWindowFocusMode",
                    session: session,
                    sendActionResult: false
                )
                return
            }
        }
    }

    private func focusWindowInternal(
        windowID: UInt32,
        reqW: Int,
        reqH: Int,
        actionName: String,
        session: any ClientSession,
        sendActionResult shouldSendResult: Bool
    ) async {
        focusGeneration &+= 1
        let expectedFocusGen = focusGeneration
        overlayDismissCheckTask?.cancel()
        overlayDismissCheckTask = nil

        do {
            let refreshed = try await captureSource.refreshTargets()
            guard focusGeneration == expectedFocusGen, isRunning, server.activeSession === session else { return }
            guard let targetWindow = refreshed.windows.first(where: { $0.id == windowID }) else {
                if isShowingFocusOverlay && activeTarget.type != .window {
                    clearFocusOverlayState()
                }
                if shouldSendResult {
                    sendActionResult(name: actionName, ok: false, message: HostNotice.targetNotFound.rawValue, to: session)
                }
                return
            }

            if reqW > 0 && reqH > 0 {
                if !isMockMode && isWindowFocusModeEnabled && isVirtualDisplayActive && !isApplyingVirtualDisplay,
                   let currentSpec = virtualDisplayManager.activeSpec {
                    let chromeInset = WindowFocusManager.verticalChromeInset(
                        for: currentSpec.displayID,
                        isVirtualDisplay: true
                    )
                    let desiredVD = WindowFocusManager.focusModeVirtualDisplaySize(
                        requestedWidth: reqW,
                        requestedHeight: reqH,
                        verticalChromeInset: chromeInset
                    )
                    if currentSpec.logicalWidth < desiredVD.width - 4 || currentSpec.logicalHeight < desiredVD.height - 4 {
                        if preFocusExpandedVirtualDisplaySize == nil {
                            preFocusExpandedVirtualDisplaySize = (currentSpec.logicalWidth, currentSpec.logicalHeight)
                        }
                        _ = await resizeVirtualDisplayForFocusMode(
                            targetWidth: max(currentSpec.logicalWidth, desiredVD.width),
                            targetHeight: max(currentSpec.logicalHeight, desiredVD.height),
                            expectedFocusGen: expectedFocusGen,
                            expectedVDGen: nil,
                            session: session,
                            logTag: "vdFocusChrome"
                        )
                        guard focusGeneration == expectedFocusGen, isRunning, server.activeSession === session else {
                            return
                        }
                    }
                }

                let visBounds: CGRect
                let hostDisplayID: CGDirectDisplayID
                if isMockMode {
                    hostDisplayID = CGDirectDisplayID(targetWindow.displayId)
                    visBounds = refreshed.displays.first(where: { $0.id == targetWindow.displayId })?.logicalBounds
                        ?? refreshed.displays.first?.logicalBounds
                        ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
                } else {
                    hostDisplayID = virtualDisplayManager.activeSpec?.displayID
                        ?? CGDirectDisplayID(targetWindow.displayId)
                    visBounds = WindowFocusManager.visibleDisplayBounds(for: hostDisplayID)
                }

                let outcome: WindowFocusManager.FocusFitOutcome
                if isMockMode {
                    outcome = windowFocusManager.focusAndFit(
                        window: targetWindow,
                        requestedWidth: reqW,
                        requestedHeight: reqH,
                        visibleDisplayBounds: visBounds
                    )
                } else {
                    outcome = await fitWindowWithScreenSettleRetry(
                        window: targetWindow,
                        reqW: reqW,
                        reqH: reqH,
                        displayID: hostDisplayID,
                        expectedFocusGen: expectedFocusGen,
                        expectedVDGen: nil,
                        session: session
                    )
                }
                let bundleID = targetWindow.ownerPID.flatMap {
                    NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
                } ?? "pid:\(targetWindow.ownerPID ?? 0)"
                diagnosticLog.recordMilestone(
                    "focus",
                    "fit bundle=\(bundleID) applied=\(outcome.applied) vis=\(Int(visBounds.width))x\(Int(visBounds.height)) target=\(Int(outcome.targetFrame.width))x\(Int(outcome.targetFrame.height)) actual=\(Int(outcome.actualFrame.width))x\(Int(outcome.actualFrame.height)) req=\(reqW)x\(reqH)"
                )
                if outcome.applied && !isMockMode {
                    guard focusGeneration == expectedFocusGen, isRunning, server.activeSession === session else {
                        // On client takeover (not disconnect/stop/re-focus), restore any window resized before selectTarget ran.
                        if isRunning,
                           !connectedClients.isEmpty,
                           server.activeSession !== session,
                           activeTarget != ActiveTarget(type: .window, id: windowID) {
                            windowFocusManager.restore(windowID: windowID)
                        }
                        return
                    }

                    let shouldContinue = await applyPostSettleFocusAdjustment(
                        window: targetWindow,
                        outcome: outcome,
                        reqW: reqW,
                        reqH: reqH,
                        visBounds: WindowFocusManager.visibleDisplayBounds(for: hostDisplayID),
                        expectedFocusGen: expectedFocusGen,
                        expectedVDGen: nil,
                        session: session
                    )
                    guard shouldContinue else { return }
                }
            }

            let catalog = try await captureSource.selectTarget(ActiveTarget(type: .window, id: windowID))
            guard focusGeneration == expectedFocusGen, isRunning, !connectedClients.isEmpty else { return }
            clearFocusOverlayState()
            publishSwitchedTargetCatalog(catalog)
            guard shouldSendResult, server.activeSession === session else { return }
            sendActionResult(name: actionName, ok: true, to: session)
        } catch {
            if focusGeneration == expectedFocusGen {
                if isShowingFocusOverlay && activeTarget.type != .window {
                    clearFocusOverlayState()
                }
                windowFocusManager.restore(windowID: windowID)
                if shouldSendResult {
                    sendActionResult(name: actionName, ok: false, message: HostNotice.switchFailed.rawValue, to: session)
                }
            }
        }
    }

    /// Waits briefly for both CoreGraphics (`CGDisplayBounds`) and AppKit (`NSScreen`) to publish
    /// a newly resized virtual display so subsequent AX window sizing isn't clamped to stale pre-resize bounds.
    private func waitForDisplayBoundsSettle(
        displayID: CGDirectDisplayID,
        expectedWidth: Int,
        expectedHeight: Int,
        expectedFocusGen: UInt64?,
        expectedVDGen: UInt64
    ) async -> Bool {
        for attempt in 0..<8 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            guard virtualDisplayGeneration == expectedVDGen, isRunning, !connectedClients.isEmpty else {
                return false
            }
            if let expectedFocusGen, focusGeneration != expectedFocusGen {
                return false
            }
            let cgBounds = CGDisplayBounds(displayID)
            let cgReady = abs(Int(cgBounds.width.rounded()) - expectedWidth) <= 4
                && abs(Int(cgBounds.height.rounded()) - expectedHeight) <= 4
            let screenReady = WindowFocusManager.matchedNSScreen(for: displayID).map { screen in
                abs(Int(screen.frame.width.rounded()) - expectedWidth) <= 4
                    && abs(Int(screen.frame.height.rounded()) - expectedHeight) <= 4
            } ?? false
            if cgReady && screenReady {
                return true
            }
        }
        return true
    }

    /// Unified virtual display create/resize + 2× HiDPI mirror attachment + bounds settle helper
    /// shared by `handleSetVirtualDisplay` and `resizeVirtualDisplayForFocusMode`.
    private func applyVirtualDisplayAndAttachMirror(
        logicalWidth: Int,
        logicalHeight: Int,
        physicalDisplayID: CGDirectDisplayID,
        expectedVDGen: UInt64,
        expectedFocusGen: UInt64?,
        session: any ClientSession,
        logTag: String
    ) async -> (spec: VirtualDisplayManager.ActiveSpec, created: Bool)? {
        let prevSpec = virtualDisplayManager.activeSpec
        guard let result = virtualDisplayManager.enableOrResize(
            logicalWidth: logicalWidth,
            logicalHeight: logicalHeight
        ) else {
            diagnosticLog.recordMilestone("vd", "\(logTag)EnableFailed target=\(logicalWidth)x\(logicalHeight)")
            if isVirtualDisplayActive || !virtualDisplayManager.isActive {
                await teardownVirtualDisplayAndRestorePhysicalDisplay(
                    fallbackDisplayID: physicalDisplayID,
                    expectedVDGen: expectedVDGen
                )
            }
            return nil
        }
        isVirtualDisplayActive = true
        if let prevSpec, logTag != "vd" {
            diagnosticLog.recordMilestone("focus", "\(logTag) \(prevSpec.logicalWidth)x\(prevSpec.logicalHeight)->\(result.spec.logicalWidth)x\(result.spec.logicalHeight)")
        }

        // Wait for WindowServer to publish the exact 2× HiDPI Portrait/Landscape mode, then atomically pin
        // 2× HiDPI AND mirror `physicalDisplayID` onto `vdID` (requiring true HiDPI on early attempts!).
        var mirrorAttached = false
        let maxAttempts = result.created ? 8 : 5
        for attempt in 0..<maxAttempts {
            try? await Task.sleep(nanoseconds: 135_000_000)
            guard virtualDisplayGeneration == expectedVDGen, !connectedClients.isEmpty else {
                if connectedClients.isEmpty { disableVirtualDisplayIfActive() }
                return nil
            }
            if let expectedFocusGen, (focusGeneration != expectedFocusGen || !isRunning || server.activeSession !== session) {
                return nil
            }
            if virtualDisplayManager.attachMirrorAndPinHiDPIMode(
                physicalDisplayID: physicalDisplayID,
                requireHiDPI: attempt < maxAttempts - 1
            ) && virtualDisplayManager.isMirrorConfirmed {
                mirrorAttached = true
                break
            }
        }

        // CRITICAL: Never capture an unmirrored extended CGVirtualDisplay (shows blank desktop with no windows/icons!).
        guard mirrorAttached && virtualDisplayManager.isMirrorConfirmed else {
            diagnosticLog.recordMilestone("vd", "\(logTag)MirrorFailed target=\(result.spec.logicalWidth)x\(result.spec.logicalHeight)")
            preFocusExpandedVirtualDisplaySize = nil
            await teardownVirtualDisplayAndRestorePhysicalDisplay(
                fallbackDisplayID: physicalDisplayID,
                expectedVDGen: expectedVDGen
            )
            return nil
        }

        if let mode = virtualDisplayManager.lastPinnedModeSummary {
            diagnosticLog.recordMilestone(
                "vd",
                "mirror target=\(logicalWidth)x\(logicalHeight) actual=\(mode.logicalW)x\(mode.logicalH) px=\(mode.pixelW)x\(mode.pixelH) \(mode.isHiDPI ? "2xHiDPI" : "1xFallback")"
            )
        }

        guard await waitForDisplayBoundsSettle(
            displayID: result.spec.displayID,
            expectedWidth: result.spec.logicalWidth,
            expectedHeight: result.spec.logicalHeight,
            expectedFocusGen: expectedFocusGen,
            expectedVDGen: expectedVDGen
        ) else {
            return nil
        }
        if let expectedFocusGen, (focusGeneration != expectedFocusGen || !isRunning || server.activeSession !== session) {
            return nil
        }
        return result
    }

    private func resizeVirtualDisplayForFocusMode(
        targetWidth: Int,
        targetHeight: Int,
        expectedFocusGen: UInt64,
        expectedVDGen: UInt64?,
        session: any ClientSession,
        logTag: String
    ) async -> CGDirectDisplayID? {
        guard let mirroredPhysicalID = virtualDisplayManager.mirroredPhysicalDisplayID else {
            return nil
        }
        let expandGen: UInt64
        let ownsVDLock: Bool
        if let existingGen = expectedVDGen {
            expandGen = existingGen
            ownsVDLock = false
        } else {
            virtualDisplayGeneration &+= 1
            expandGen = virtualDisplayGeneration
            isApplyingVirtualDisplay = true
            ownsVDLock = true
        }
        defer {
            if ownsVDLock && virtualDisplayGeneration == expandGen {
                isApplyingVirtualDisplay = false
            }
        }
        return await applyVirtualDisplayAndAttachMirror(
            logicalWidth: targetWidth,
            logicalHeight: targetHeight,
            physicalDisplayID: mirroredPhysicalID,
            expectedVDGen: expandGen,
            expectedFocusGen: expectedFocusGen,
            session: session,
            logTag: logTag
        )?.spec.displayID
    }

    /// Applies `focusAndFit` and waits for the target app (e.g. Electron/Chromium) to settle,
    /// retrying once if AppKit hadn't finished refreshing `NSScreen.visibleFrame` after a display resize.
    private func isCurrentFocusContext(
        expectedFocusGen: UInt64,
        expectedVDGen: UInt64? = nil,
        session: any ClientSession
    ) -> Bool {
        isActiveContext(vdGen: expectedVDGen, focusGen: expectedFocusGen, session: session)
    }

    private func fitWindowWithScreenSettleRetry(
        window: WindowInfo,
        reqW: Int,
        reqH: Int,
        displayID: CGDirectDisplayID,
        expectedFocusGen: UInt64,
        expectedVDGen: UInt64?,
        session: any ClientSession
    ) async -> WindowFocusManager.FocusFitOutcome {
        var lastOutcome = WindowFocusManager.FocusFitOutcome(
            applied: false,
            targetFrame: window.logicalBounds,
            actualFrame: window.logicalBounds
        )
        for attempt in 0..<2 {
            let visBounds = WindowFocusManager.visibleDisplayBounds(for: displayID)
            let outcome = windowFocusManager.focusAndFit(
                window: window,
                requestedWidth: reqW,
                requestedHeight: reqH,
                visibleDisplayBounds: visBounds
            )
            lastOutcome = outcome
            guard outcome.applied else { return outcome }
            try? await Task.sleep(nanoseconds: attempt == 0 ? 120_000_000 : 150_000_000)
            guard isCurrentFocusContext(expectedFocusGen: expectedFocusGen, expectedVDGen: expectedVDGen, session: session) else {
                return outcome
            }
            let liveFrame = MacOSWindowing.queryWindowBounds(windowID: CGWindowID(window.id))
                ?? outcome.actualFrame
            lastOutcome = WindowFocusManager.FocusFitOutcome(
                applied: outcome.applied,
                targetFrame: outcome.targetFrame,
                actualFrame: liveFrame
            )
            if liveFrame.height + 6.0 >= outcome.targetFrame.height && liveFrame.width + 6.0 >= outcome.targetFrame.width {
                return lastOutcome
            }
            if attempt == 0 {
                diagnosticLog.recordMilestone(
                    "focus",
                    "fitRetry vis=\(Int(visBounds.width))x\(Int(visBounds.height)) target=\(Int(outcome.targetFrame.width))x\(Int(outcome.targetFrame.height)) live=\(Int(liveFrame.width))x\(Int(liveFrame.height))"
                )
            }
        }
        return lastOutcome
    }

    /// Evaluates settled post-resize bounds and either refits vertically or proportionally expands
    /// the active virtual display so wide-minWidth apps fill the phone edge-to-edge.
    private func applyPostSettleFocusAdjustment(
        window: WindowInfo,
        outcome: WindowFocusManager.FocusFitOutcome,
        reqW: Int,
        reqH: Int,
        visBounds: CGRect,
        expectedFocusGen: UInt64,
        expectedVDGen: UInt64?,
        session: any ClientSession
    ) async -> Bool {
        let canExpandVD = isVirtualDisplayActive && (expectedVDGen != nil || !isApplyingVirtualDisplay)
        let activeVDSize: (width: Int, height: Int)? = canExpandVD
            ? virtualDisplayManager.activeSpec.map { ($0.logicalWidth, $0.logicalHeight) }
            : nil
        switch WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: outcome.actualFrame,
            targetFrame: outcome.targetFrame,
            requestedWidth: reqW,
            requestedHeight: reqH,
            visibleDisplayBounds: visBounds,
            currentVirtualDisplaySize: activeVDSize
        ) {
        case .none:
            return true

        case .refitWindow(let refitW, let refitH):
            _ = windowFocusManager.focusAndFit(
                window: window,
                requestedWidth: refitW,
                requestedHeight: refitH,
                visibleDisplayBounds: visBounds
            )
            try? await Task.sleep(nanoseconds: 100_000_000)
            return focusGeneration == expectedFocusGen && isRunning && server.activeSession === session

        case .expandVirtualDisplay(let expandedW, let expandedH):
            guard let currentSpec = virtualDisplayManager.activeSpec else {
                return true
            }
            if preFocusExpandedVirtualDisplaySize == nil {
                preFocusExpandedVirtualDisplaySize = (currentSpec.logicalWidth, currentSpec.logicalHeight)
            }
            guard let resizedDisplayID = await resizeVirtualDisplayForFocusMode(
                targetWidth: expandedW,
                targetHeight: expandedH,
                expectedFocusGen: expectedFocusGen,
                expectedVDGen: expectedVDGen,
                session: session,
                logTag: "vdExpand"
            ) else {
                return false
            }
            let expandedOutcome = await fitWindowWithScreenSettleRetry(
                window: window,
                reqW: reqW,
                reqH: reqH,
                displayID: resizedDisplayID,
                expectedFocusGen: expectedFocusGen,
                expectedVDGen: expectedVDGen,
                session: session
            )
            let expandedVis = WindowFocusManager.visibleDisplayBounds(for: resizedDisplayID)
            diagnosticLog.recordMilestone(
                "focus",
                "vdExpandFit vis=\(Int(expandedVis.width))x\(Int(expandedVis.height)) target=\(Int(expandedOutcome.targetFrame.width))x\(Int(expandedOutcome.targetFrame.height)) actual=\(Int(expandedOutcome.actualFrame.width))x\(Int(expandedOutcome.actualFrame.height))"
            )
            return isCurrentFocusContext(expectedFocusGen: expectedFocusGen, expectedVDGen: expectedVDGen, session: session)
        }
    }

    /// Exits Single-Window Focus Mode, restoring all resized windows to their pre-focus bounds and returning to display streaming.
    private func handleExitFocusWindow(session: any ClientSession) async {
        disableWindowFocusMode()
        await exitWindowFocusInternal(actionName: "exitFocusWindow", session: session)
    }

    private func exitWindowFocusInternal(actionName: String, session: any ClientSession) async {
        focusGeneration &+= 1
        let expectedFocusGen = focusGeneration
        clearFocusOverlayState()
        windowFocusManager.restoreAll()

        // If Window Focus Mode temporarily widened the virtual display for a wide-minWidth app,
        // restore the user's original virtual display dimensions before returning to Full Desktop.
        if let restoreVD = preFocusExpandedVirtualDisplaySize {
            preFocusExpandedVirtualDisplaySize = nil
            if !isMockMode && isVirtualDisplayActive {
                resetActiveTargetToMainDisplayIfWindow()
                await handleSetVirtualDisplay(
                    params: [
                        "enabled": "true",
                        "width": "\(restoreVD.width)",
                        "height": "\(restoreVD.height)"
                    ],
                    session: session
                )
                guard focusGeneration == expectedFocusGen, isRunning, server.activeSession === session else { return }
                sendActionResult(name: actionName, ok: true, to: session)
                return
            }
        }

        do {
            let catalog = try await captureSource.refreshTargets()
            guard focusGeneration == expectedFocusGen, isRunning, server.activeSession === session else { return }
            guard let displayID = preferredFallbackDisplayID(in: catalog) else {
                sendActionResult(name: actionName, ok: false, message: HostNotice.targetNotFound.rawValue, to: session)
                return
            }
            let switched = try await captureSource.selectTarget(ActiveTarget(type: .display, id: displayID))
            guard focusGeneration == expectedFocusGen, isRunning, !connectedClients.isEmpty else { return }
            publishSwitchedTargetCatalog(switched)
            guard server.activeSession === session else { return }
            sendActionResult(name: actionName, ok: true, to: session)
        } catch {
            if focusGeneration == expectedFocusGen {
                sendActionResult(name: actionName, ok: false, message: HostNotice.switchFailed.rawValue, to: session)
            }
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

    // MARK: - Mac Pasteboard Watcher (Finder File Offers Only — Never Overwrites iPhone Clipboard)

    private func startClipboardWatcherIfNeeded() {
        guard !isMockMode else { return }
        stopClipboardWatcher()
        lastPasteboardChangeCount = NSPasteboard.general.changeCount

        clipboardWatcherTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, let self, self.isRunning, !self.connectedClients.isEmpty else { break }
                let pb = NSPasteboard.general
                let count = pb.changeCount
                guard count != self.lastPasteboardChangeCount else { continue }
                self.lastPasteboardChangeCount = count
                let isInternal = self.inputHandler.isInternalClipboardChangeCount(count)
                let types = (pb.types ?? []).map(\.rawValue)
                if !isInternal, types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) {
                    // Finder file copy (`⌘C`): advertise on-demand file offer (never touches iPhone UIPasteboard).
                    if let fileURL = Self.extractPasteboardFileURL(from: pb) {
                        self.registerAndBroadcastFileOffer(url: fileURL)
                    }
                }
            }
        }
    }

    private func stopClipboardWatcher() {
        clipboardWatcherTask?.cancel()
        clipboardWatcherTask = nil
        lastPasteboardChangeCount = nil
        offeredClipboardFiles.removeAll()
        offeredClipboardFileOrder.removeAll()
        for entry in activeFileFetchTasks.values {
            entry.task.cancel()
        }
        activeFileFetchTasks.removeAll()
    }

    private static let maxOfferedFileBytes: Int = JustRemoteProtocol.maxFileTransferBytes
    private static let fileFetchChunkBytes: Int = JustRemoteProtocol.fileTransferChunkBytes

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

    private func handleFileFetchRequest(id: String, session: any ClientSession) {
        guard let offered = offeredClipboardFiles[id] else {
            sendEncodable(
                FileFetchResultMessage(id: id, ok: false, message: HostNotice.expiredOffer.rawValue),
                to: session
            )
            return
        }

        activeFileFetchTasks[session.id]?.task.cancel()
        let sessionID = session.id
        let fetchToken = UUID()
        let chunkBytes = Self.fileFetchChunkBytes
        let maxBytes = Self.maxOfferedFileBytes

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    if self?.activeFileFetchTasks[sessionID]?.token == fetchToken {
                        self?.activeFileFetchTasks.removeValue(forKey: sessionID)
                    }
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
                        let pacingNs = Self.fileFetchChunkPacingNs(
                            rttMs: session.lastRTTMs,
                            queueSaturated: session.isOutboundQueueSaturated
                        )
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
                let digestHex = QUICFraming.hexEncode(hasher.finalize())
                self.sendEncodable(FileFetchResultMessage(id: id, ok: true, message: "", sha256: digestHex), to: session)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.sendEncodable(
                    FileFetchResultMessage(id: id, ok: false, message: HostNotice.readFailed.rawValue),
                    to: session
                )
            }
        }
        activeFileFetchTasks[sessionID] = (token: fetchToken, task: task)
    }

    nonisolated private func encodeJSONString<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    nonisolated private func sendEncodable<T: Encodable>(_ value: T, to session: any ClientSession) {
        if let text = encodeJSONString(value) {
            session.sendText(text)
        }
    }
}
