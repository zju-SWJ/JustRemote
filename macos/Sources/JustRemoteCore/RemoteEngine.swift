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
    public enum LinkHint: String, Sendable, Equatable { case lan, tailscaleDirect, tailscaleDERP }
    public static let maxBitrateBps: Int = 60_000_000

    public static func minBitrateBps(for tier: ResolutionTier) -> Int {
        let w = tier.videoMaxLongEdge
        return HardwareVideoEncoder.minLegibleBitrateBps(width: w, height: (w * 10) / 16)
    }

    public static func owdThresholdMs(forBaselineRTTMs baselineRTTMs: Double?, owdJitterMs: Double = 0) -> Double {
        let rtt = (baselineRTTMs?.isFinite == true && (baselineRTTMs ?? 0) > 0) ? (baselineRTTMs ?? 0) : 0
        let jitter = (owdJitterMs.isFinite && owdJitterMs > 0) ? owdJitterMs : 0
        return max(25.0, rtt * 0.15, jitter * 3.5)
    }

    public enum ResolutionTier: Int, Comparable, Sendable, Equatable {
        case compact = 0, high = 1, ultra = 2, native = 3
        public static func < (lhs: ResolutionTier, rhs: ResolutionTier) -> Bool { lhs.rawValue < rhs.rawValue }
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
        public let videoMaxLongEdge, bitrateBps, crispMaxLongEdge, crispPNGBudget, microPatchMaxBytes: Int
        public let videoQuality, crispJPEGQuality: Double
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
        switch hint {
        case .lan: bitrateBps = 24_000_000; resolutionTier = .native
        case .tailscaleDirect: bitrateBps = 24_000_000; resolutionTier = .ultra
        case .tailscaleDERP: bitrateBps = 6_000_000; resolutionTier = .compact
        }
    }

    public init(isTailscale: Bool, tailscaleRelay: String) {
        self.init(hint: !isTailscale ? .lan : (tailscaleRelay == "direct" ? .tailscaleDirect : .tailscaleDERP))
    }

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
            if let prev = lastVideoRTTMs { risingDelay = rtt > 120 && rtt - prev > 1000.0 / 60.0 }
            lastVideoRTTMs = rtt
            if let base = baselineRTTMs {
                severeRTTSpike = rtt > max(120.0, base * 2.5)
                baselineRTTMs = base + (rtt - base) * (severeRTTSpike ? 1.0 : (rtt < base ? 0.3 : 0.04))
            } else {
                baselineRTTMs = rtt
            }
        }
        let qDelay = queueDelayMs ?? 0
        let owdThreshold = Self.owdThresholdMs(forBaselineRTTMs: baselineRTTMs ?? rttMs, owdJitterMs: owdJitterMs)
        let owdLoadActive = deliveryLimited || deliveredVideoBps >= min(bitrateBps / 2, Self.minBitrateBps(for: .compact) / 2)
        let owdQueueBuildup = owdLoadActive && owdConsecutiveElevated && qDelay > owdThreshold
        if qDelay > max(15.0, owdThreshold * 0.6) { risingDelay = true }

        let deliveryDeficit = deliveryLimited && deliveredVideoBps > 0 && deliveredVideoBps < bitrateBps * 4 / 5
        let consumingBudget = !deliveryDeficit && deliveredVideoBps >= bitrateBps * 3 / 5
        let recovering = smoothDelivery && bitrateBps < recoveryTargetBps
        if backedOffThisInterval || droppedFrames > 0 || queueSaturated || severeRTTSpike || owdQueueBuildup {
            recordImmediateDrop()
        } else if deliveredVideoBps > 0 && !risingDelay && (consumingBudget || recovering) {
            secondsSinceLastBackoff += dt
            healthyStreakSeconds += dt
            if healthyStreakSeconds >= 2 {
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
            if deliveryDeficit { backOff(deliveredVideoBps: deliveredVideoBps) } else { secondsSinceLastBackoff += dt }
            healthyStreakSeconds = 0
        }
        backedOffThisInterval = false

        let desiredTier: ResolutionTier =
            (bitrateBps >= 20_000_000 && (rttMs ?? 0) < 45.0) ? .native :
            (bitrateBps >= 10_000_000 && (rttMs ?? 0) < 80.0) ? .ultra :
            (bitrateBps >= 5_000_000 ? .high : .compact)
        if desiredTier == resolutionTier {
            pendingTier = nil; pendingTierDuration = 0
        } else {
            pendingTierDuration = desiredTier == pendingTier ? pendingTierDuration + dt : dt
            pendingTier = desiredTier
            if pendingTierDuration >= 4.0 { resolutionTier = desiredTier; pendingTier = nil; pendingTierDuration = 0 }
        }
    }

    public mutating func recordImmediateDrop() {
        guard !backedOffThisInterval else { return }
        backedOffThisInterval = true
        backOff()
    }

    private mutating func backOff(deliveredVideoBps: Int = 0) {
        if healthyStreakSeconds > 0 || bitrateBps >= recoveryTargetBps { recoveryTargetBps = bitrateBps }
        let prevBps = bitrateBps
        bitrateBps = max(Self.minBitrateBps(for: resolutionTier), deliveredVideoBps, bitrateBps * 3 / 4)
        healthyStreakSeconds = 0
        if bitrateBps < prevBps { secondsSinceLastBackoff = 0 }
    }

    public mutating func recordMeasuredTransfer(bps: Int, rttMs: Double) {
        guard bps > 0, rttMs.isFinite, rttMs > 0 else { return }
        let clamped = min(Self.maxBitrateBps, bps)
        if clamped > bitrateBps {
            if secondsSinceLastBackoff.isInfinite {
                bitrateBps = min(Self.maxBitrateBps, bitrateBps + max(1, (clamped - bitrateBps) / 2))
                recoveryTargetBps = max(recoveryTargetBps, bitrateBps)
            } else if secondsSinceLastBackoff >= 2.0 {
                let step = bitrateBps < recoveryTargetBps
                    ? min(recoveryTargetBps, bitrateBps + max(1, bitrateBps / 2))
                    : bitrateBps + max(1, bitrateBps / 5)
                bitrateBps = min(Self.maxBitrateBps, min(clamped, step))
                secondsSinceLastBackoff = 0
            }
            return
        }
        if rttMs >= max(250.0, (baselineRTTMs ?? 0.0) * 2.5) && clamped < bitrateBps * 3 / 4 {
            backOff(deliveredVideoBps: clamped)
        }
    }

    public func encodingProfile(quality: QualityMode) -> EncodingProfile {
        let targetBitrate = quality == .crisp ? min(Self.maxBitrateBps, bitrateBps + bitrateBps * 15 / 100) : bitrateBps
        let unitT: (Int, Double, Double) -> Double = { v, lo, span in min(1.0, max(0.0, (Double(v) - lo) / span)) }
        let vtQuality = min(0.97, 0.72 + unitT(targetBitrate, 4_000_000, 32_000_000) * 0.24 + (quality == .crisp ? 0.02 : 0.0))
        let budgetSec = 0.35 + 1.15 * unitT(bitrateBps, 1_500_000, 8_500_000)
        let pngBudget = max(120_000, min(8_000_000, Int((Double(bitrateBps) / 8.0 * budgetSec).rounded())))
        let crispLongEdge = (Int((1600.0 + 2240.0 * unitT(bitrateBps, 1_500_000, 4_500_000)).rounded()) / 16) * 16
        return EncodingProfile(
            videoMaxLongEdge: resolutionTier.videoMaxLongEdge,
            bitrateBps: targetBitrate,
            crispMaxLongEdge: crispLongEdge,
            crispPNGBudget: pngBudget,
            microPatchMaxBytes: min(600_000, max(110_000, bitrateBps / 48)),
            videoQuality: vtQuality,
            crispJPEGQuality: 0.86 + 0.10 * unitT(bitrateBps, 1_500_000, 10_500_000)
        )
    }
}

/// Per-session streaming, backpressure, viewport crisp-up, and telemetry state.
final class ClientStreamTracker: @unchecked Sendable {
    struct MetricsSnapshot: Sendable {
        let fps, encodeMs, crispMs: Double?
        let rttMs, bitrateKbps, targetBitrateKbps, lastFrameBytes, lastCrispBytes: Int?
        let droppedFrames: UInt64
        let transport, codec: String
        let qualityMode: QualityMode
    }

    enum SkippedFrameState: Sendable, Equatable {
        case none, rects(CGRect), fullFrame
        mutating func merge(dirtyRects: [CGRect]) {
            if case .fullFrame = self { return }
            if dirtyRects.isEmpty { self = .fullFrame; return }
            var u: CGRect = if case .rects(let e) = self { e } else { .null }
            for r in dirtyRects where r.width > 0 && r.height > 0 { u = u.union(r) }
            self = (u.isNull || u.isEmpty) ? .fullFrame : .rects(u)
        }
    }

    enum CodecFallbackLevel: Int, Comparable, Sendable, Equatable {
        case none = 0, standardHEVC = 1, h264 = 2
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct State {
        var nextFrameId: UInt32 = 1
        var inFlightDynamic: [(id: UInt32, sentAt: Date, sentTimeUs: UInt64, videoBytes: Int)] = []
        var inFlightCrisp: [(id: UInt32, sentAt: Date, bytes: Int)] = []
        var skippedFrame: SkippedFrameState = .none
        var acknowledgedVideoBytes = 0, acknowledgedVideoFrames = 0, burstVideoBytes = 0
        var burstStartAt: Date?, burstLastAckAt: Date?
        var minOWDOffsetUs: Int64?, minOWDUpdatedAt: Date?, nextWindowMinOWDOffsetUs: Int64?, lastVideoOWDOffsetUs: Int64?
        var owdJitterMs: Double = 0, intervalMaxQueueDelayMs: Double?
        var lastCrispTransferEndedAt: Date?, elevatedOWDFirstAckAt: Date?
        var intervalOWDConsecutiveElevated = false
        var lastEncodedVideoCodec: HardwareVideoCodec?
        var consecutiveEncodeFailures = 0
        var codecFallbackLevel: CodecFallbackLevel = .none
        var lastVideoSkipSnapshot: UInt64 = 0, windowFullSkips: UInt64 = 0, videoWindowFullSkips: UInt64 = 0
        var genuineSendDrops: UInt64 = 0, lastAdaptiveDropSnapshot: UInt64 = 0
        var videoStalled = false, stalledLastInterval = false
        var viewport: ViewportRect = .full
        var qualityMode: QualityMode = .auto
        var capabilities = ClientHelloCapabilities(webcodecs: true, hevc: false, h264Profiles: [], decoupledCursor: true, dirtyRects: true)
        var hasSentInitialBaseFrame = false, hasActiveCrispScreen = false, isPiPModeActive = false, forceNextKeyframe = true
        var activeCodec = "videotoolbox-h264"
        var lastEncodeMs: Double?, lastCrispMs: Double?, lastMeasuredFPS: Double?, lastMeasuredRTTMs: Double?
        var lastMeasuredBitrateKbps: Int?, lastFrameBytes: Int?, lastCrispBytes: Int?
        var lastCursorMessage: CursorUpdateMessage?, requestedCursorVisible: Bool?
        var needsCrisp = true, pendingForcedCrisp = false
        var pendingMicroDirtyFrameId: UInt32?, pendingCrispTileFrameId: UInt32?
        var crispScheduledToken: UInt64 = 0
        var firstUnflushedInputAt: Date?
        var patchesSinceSnapshot: CGRect = .null
        var lastAdaptiveUpdateAt = Date(), windowStartedAt = Date()
        var adaptiveLink = AdaptiveLinkController(hint: .lan)
        var windowFrameCount = 0, windowByteCount = 0, hasMeasuredWindow = false
        var lastLoggedCodec: String?, lastLoggedTier: AdaptiveLinkController.ResolutionTier?

        mutating func nextID() -> UInt32 {
            let id = nextFrameId
            nextFrameId = nextFrameId &+ 1 == 0 ? 1 : nextFrameId &+ 1
            return id
        }
        mutating func requestCrisp() -> UInt64 { needsCrisp = true; crispScheduledToken &+= 1; return crispScheduledToken }
        mutating func evictPendingCrisp() {
            if let id = pendingMicroDirtyFrameId { inFlightDynamic.removeAll { $0.id == id }; pendingMicroDirtyFrameId = nil }
            if let id = pendingCrispTileFrameId { inFlightCrisp.removeAll { $0.id == id }; pendingCrispTileFrameId = nil }
        }
        static func emaBlend(_ prev: Double?, sample: Double, alpha: Double = 0.3) -> Double {
            prev.map { $0 * (1.0 - alpha) + sample * alpha } ?? sample
        }
        static func round1(_ value: Double) -> Double { (value * 10.0).rounded() / 10.0 }

        mutating func recordEncodeEMA(_ ms: Double?) {
            guard let ms else { return }
            lastEncodeMs = Self.round1(Self.emaBlend(lastEncodeMs, sample: ms))
        }
        mutating func resetOWDWindow(_ rawOWD: Int64, now: Date, reanchor: Bool = false) {
            minOWDOffsetUs = rawOWD; minOWDUpdatedAt = now; nextWindowMinOWDOffsetUs = nil; elevatedOWDFirstAckAt = nil
            if reanchor { lastVideoOWDOffsetUs = rawOWD }
            if !intervalOWDConsecutiveElevated { intervalMaxQueueDelayMs = nil }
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
        let isTS = (session.wireTransport == "tailscale")
        lock.withLock { s in
            s.qualityMode = initialQuality
            s.adaptiveLink = AdaptiveLinkController(isTailscale: isTS, tailscaleRelay: tailscaleRelay)
            s.lastLoggedTier = s.adaptiveLink.resolutionTier
        }
    }

    deinit { videoEncoderLock.withLock { $0?.reset(); $0 = nil } }

    func currentDiagnosticSummary() -> String {
        lock.withLock { s in
            let fps = s.lastMeasuredFPS.map { String(format: "%.1f", $0) } ?? "-"
            let rtt = s.lastMeasuredRTTMs.map { "\(Int($0.rounded()))ms" } ?? "-"
            let mbps = String(format: "%.1f", Double(s.adaptiveLink.bitrateBps) / 1_000_000.0)
            return "codec=\(s.activeCodec) tier=\(s.adaptiveLink.resolutionTier.videoMaxLongEdge)p target=\(mbps)Mbps fps=\(fps) rtt=\(rtt) drops=\(s.genuineSendDrops) skips=\(s.windowFullSkips)"
        }
    }

    func currentEncodingProfile(quality: QualityMode? = nil) -> AdaptiveLinkController.EncodingProfile {
        lock.withLock { $0.adaptiveLink.encodingProfile(quality: quality ?? $0.qualityMode) }
    }

    var viewport: ViewportRect { lock.withLock { $0.viewport } }
    var qualityMode: QualityMode { lock.withLock { $0.qualityMode } }
    var capabilities: ClientHelloCapabilities { lock.withLock { $0.capabilities } }
    var activeCodec: String { lock.withLock { $0.activeCodec } }
    var lastEncodedVideoCodec: HardwareVideoCodec? { lock.withLock { $0.lastEncodedVideoCodec } }
    var isStandardHEVCFallbackActive: Bool { lock.withLock { $0.codecFallbackLevel >= .standardHEVC } }
    var isH264FallbackActive: Bool { lock.withLock { $0.codecFallbackLevel == .h264 } }
    var hasSentInitialBaseFrame: Bool { lock.withLock { $0.hasSentInitialBaseFrame } }
    var hasActiveCrispScreen: Bool { lock.withLock { $0.hasActiveCrispScreen } }
    var isPiPModeActive: Bool { lock.withLock { $0.isPiPModeActive } }
    var hasPendingForceKeyframe: Bool { lock.withLock { $0.forceNextKeyframe } }
    var requestedCursorVisible: Bool? { lock.withLock { $0.requestedCursorVisible } }
    var hasPendingForcedCrisp: Bool { lock.withLock { $0.pendingForcedCrisp } }
    var currentBitrateBps: Int { lock.withLock { $0.adaptiveLink.bitrateBps } }
    var currentRTTMs: Double? { lock.withLock { $0.lastMeasuredRTTMs } ?? session.lastRTTMs }
    var inFlightDynamicCount: Int { lock.withLock { $0.inFlightDynamic.count } }
    var windowFullSkipCount: UInt64 { lock.withLock { $0.windowFullSkips } }

    func applyClientCapabilities(_ caps: ClientHelloCapabilities) {
        lock.withLock { s in
            s.capabilities = caps; s.hasSentInitialBaseFrame = false; s.hasActiveCrispScreen = false; s.forceNextKeyframe = true
            s.inFlightDynamic.removeAll(); s.skippedFrame = .none
            if caps.webcodecs { s.activeCodec = RemoteEngine.preferredVideoCodec(for: caps).statsCodecName }
        }
        if caps.webcodecs { _ = getOrCreateVideoEncoder() } else { videoEncoderLock.withLock { $0?.reset(); $0 = nil } }
    }

    func getOrCreateVideoEncoder() -> HardwareVideoEncoder {
        videoEncoderLock.withLock { if let e = $0 { return e }; let e = HardwareVideoEncoder(); $0 = e; return e }
    }

    func resetForTargetSwitch() {
        lock.withLock { s in
            s.hasSentInitialBaseFrame = false; s.hasActiveCrispScreen = false; s.forceNextKeyframe = true
            s.inFlightDynamic.removeAll(); s.inFlightCrisp.removeAll(); s.skippedFrame = .none
            s.pendingMicroDirtyFrameId = nil; s.pendingCrispTileFrameId = nil; s.lastCursorMessage = nil
            s.burstVideoBytes = 0; s.burstStartAt = nil; s.burstLastAckAt = nil
            s.intervalMaxQueueDelayMs = nil; s.lastVideoOWDOffsetUs = nil; s.lastCrispTransferEndedAt = nil
            s.elevatedOWDFirstAckAt = nil; s.intervalOWDConsecutiveElevated = false
            s.lastEncodedVideoCodec = nil; s.consecutiveEncodeFailures = 0; s.pendingForcedCrisp = false; s.firstUnflushedInputAt = nil
        }
        videoEncoderLock.withLock { $0?.requestKeyframe() }
    }

    @discardableResult
    func recordEncodeFailure(currentCodec: HardwareVideoCodec = .hevc444) -> HardwareVideoCodec? {
        lock.withLock { s in
            s.consecutiveEncodeFailures += 1
            guard s.consecutiveEncodeFailures >= 3 else { return nil }
            s.consecutiveEncodeFailures = 0
            if (currentCodec == .hevc444 || currentCodec == .hevc422), s.codecFallbackLevel < .standardHEVC {
                s.codecFallbackLevel = .standardHEVC; return .hevc
            }
            if currentCodec == .hevc, s.codecFallbackLevel < .h264 {
                s.codecFallbackLevel = .h264; return .h264
            }
            return nil
        }
    }

    func recordEncodeSuccess(bitrateBps: Int) {
        lock.withLock { s in
            s.consecutiveEncodeFailures = 0
            if s.codecFallbackLevel != .none && bitrateBps >= 4_000_000 { s.codecFallbackLevel = .none }
        }
    }

    func forceKeyframeAfterDrop() { lock.withLock { $0.forceNextKeyframe = true }; videoEncoderLock.withLock { $0?.requestKeyframe() } }
    func takeVideoFrameOptions() -> (forceKeyframe: Bool, paced: Bool) { lock.withLock { defer { $0.videoStalled = false }; return ($0.forceNextKeyframe, $0.videoStalled || $0.stalledLastInterval) } }
    func markKeyframeDelivered() { lock.withLock { $0.forceNextKeyframe = false } }
    func markForcedCrispPending() { lock.withLock { $0.pendingForcedCrisp = true } }
    func bumpCrispToken() -> UInt64 { lock.withLock { $0.requestCrisp() } }
    func setViewport(_ rect: ViewportRect) -> UInt64 { lock.withLock { $0.viewport = rect.clamped(); return $0.requestCrisp() } }
    func setQualityMode(_ mode: QualityMode) -> UInt64 { lock.withLock { $0.qualityMode = mode; return $0.requestCrisp() } }
    func setRequestedCursorVisible(_ visible: Bool) { lock.withLock { $0.requestedCursorVisible = visible; if !visible { $0.lastCursorMessage = nil } } }
    func shouldEmitCrisp(forToken token: UInt64) -> Bool { lock.withLock { $0.crispScheduledToken == token && $0.needsCrisp } }
    func beginCrispSnapshot() -> UInt32 { lock.withLock { $0.patchesSinceSnapshot = .null; return $0.nextID() } }
    func unregisterCrispInFlight(frameId: UInt32) { lock.withLock { $0.inFlightCrisp.removeAll { $0.id == frameId } } }
    func shutdown() { crispTimer.cancel(); videoEncoderLock.withLock { $0?.resetAsync(); $0 = nil } }

    func setPiPMode(_ enabled: Bool) {
        lock.withLock { s in
            s.isPiPModeActive = enabled; s.crispScheduledToken &+= 1
            if enabled {
                s.hasActiveCrispScreen = false; s.forceNextKeyframe = true; s.needsCrisp = false
                s.inFlightDynamic.removeAll(); s.skippedFrame = .none
                s.elevatedOWDFirstAckAt = nil; s.intervalOWDConsecutiveElevated = false; s.intervalMaxQueueDelayMs = nil
            } else {
                s.needsCrisp = true
            }
        }
        if enabled { videoEncoderLock.withLock { $0?.requestKeyframe() } }
    }

    func shouldSendCursor(_ msg: CursorUpdateMessage) -> Bool {
        lock.withLock { s in
            guard s.capabilities.decoupledCursor, s.requestedCursorVisible != false else { return false }
            if let p = s.lastCursorMessage, p.shape == msg.shape, p.visible == msg.visible,
               abs(p.x - msg.x) < 0.002, abs(p.y - msg.y) < 0.002 { return false }
            s.lastCursorMessage = msg
            return true
        }
    }

    func recordInputCrispDelayMs(baseDelayMs: Int, now: Date = Date(), maxCoalesceMs: Int = 180) -> Int {
        lock.withLock { s in
            if let first = s.firstUnflushedInputAt {
                if now.timeIntervalSince(first) * 1000.0 >= Double(maxCoalesceMs) {
                    s.firstUnflushedInputAt = now
                    return min(baseDelayMs, 35)
                }
                return baseDelayMs
            }
            s.firstUnflushedInputAt = now
            return baseDelayMs
        }
    }

    func scheduleCrisp(token: UInt64, delayMs: Int, send: @escaping @Sendable () -> Void) {
        lock.withLock { s in
            guard token == s.crispScheduledToken, !s.isPiPModeActive else { return }
            crispTimer.setEventHandler(handler: send)
            crispTimer.schedule(deadline: .now() + .milliseconds(delayMs))
        }
    }

    func reserveDynamicFrameWithSkipped(
        dirtyRects: [CGRect],
        now: Date = Date(),
        sentTimeUs: UInt64 = DispatchTime.now().uptimeNanoseconds / 1_000,
        microDirtyDisplaySize: CGSize? = nil,
        microDirtyPadding: CGFloat = 2
    ) -> (frameId: UInt32, priorSkipped: SkippedFrameState)? {
        let videoQueued = session.hasPendingVideo, crispQueued = session.hasPendingCrisp, sessionRTT = session.lastRTTMs
        return lock.withLock { s in
            let rtt = s.lastMeasuredRTTMs ?? sessionRTT
            let expiry = RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: rtt)
            let reserved = s.inFlightDynamic.count
            s.inFlightDynamic.removeAll { now.timeIntervalSince($0.sentAt) > expiry }
            let wantsCrispPatch: Bool = {
                guard let sz = microDirtyDisplaySize, s.skippedFrame != .fullFrame else { return false }
                var combined = dirtyRects
                if case .rects(let prior) = s.skippedFrame, !combined.isEmpty { combined.append(prior) }
                return ImageIOFrameEncoder.unionMicroDirtyRect(combined, displayW: Int(sz.width), displayH: Int(sz.height), maxAreaRatio: 0.15, padding: microDirtyPadding) != nil
            }()
            if (!wantsCrispPatch && videoQueued) || s.inFlightDynamic.count < reserved { s.videoStalled = true }
            if (wantsCrispPatch ? crispQueued : videoQueued) || s.inFlightDynamic.count >= RemoteEngine.maxInFlightDynamic(forRTTMs: rtt) {
                s.windowFullSkips += 1
                if !wantsCrispPatch { s.videoWindowFullSkips += 1 }
                s.skippedFrame.merge(dirtyRects: dirtyRects)
                return nil
            }
            let prior = s.skippedFrame; s.skippedFrame = .none
            let id = s.nextID()
            s.inFlightDynamic.append((id: id, sentAt: now, sentTimeUs: sentTimeUs, videoBytes: 0))
            return (id, prior)
        }
    }

    @discardableResult
    func deferMicroDirtyPatch(frameId: UInt32, dirtyRects: [CGRect]) -> Bool {
        lock.withLock { s in
            s.inFlightDynamic.removeAll { $0.id == frameId }
            if s.pendingMicroDirtyFrameId == frameId { s.pendingMicroDirtyFrameId = nil }
            s.windowFullSkips += 1; s.skippedFrame.merge(dirtyRects: dirtyRects)
            return s.inFlightDynamic.isEmpty && s.inFlightCrisp.isEmpty
        }
    }

    func markDynamicDispatchTime(frameId: UInt32, videoBytes: Int? = nil, now: Date = Date(),
                                 sentTimeUs: UInt64 = DispatchTime.now().uptimeNanoseconds / 1_000) {
        lock.withLock { s in
            guard let i = s.inFlightDynamic.firstIndex(where: { $0.id == frameId }) else { return }
            s.inFlightDynamic[i].sentAt = now; s.inFlightDynamic[i].sentTimeUs = sentTimeUs
            if let videoBytes {
                s.inFlightDynamic[i].videoBytes = videoBytes
                if s.burstStartAt == nil && videoBytes > 0 { s.burstStartAt = now }
            }
        }
    }

    func registerCrispInFlight(frameId: UInt32, bytes: Int, now: Date = Date()) {
        guard bytes >= 64_000 else { return }
        lock.withLock { s in
            s.inFlightCrisp.removeAll { now.timeIntervalSince($0.sentAt) > 10.0 }
            if s.inFlightCrisp.count >= 8 { s.inFlightCrisp.removeFirst() }
            s.inFlightCrisp.append((id: frameId, sentAt: now, bytes: bytes))
        }
    }

    func recordDynamicSent(frameId: UInt32, bytes: Int, accepted: Bool, codec: String, encodeMs: Double?,
                           videoCodec: HardwareVideoCodec? = nil, discardedPendingCrisp: Bool = false) -> UInt64 {
        lock.withLock { s in
            if discardedPendingCrisp { s.evictPendingCrisp() }
            if !accepted {
                s.inFlightDynamic.removeAll { $0.id == frameId }
                if bytes > 0 { s.genuineSendDrops += 1; s.adaptiveLink.recordImmediateDrop() }
                return s.crispScheduledToken
            }
            if s.lastLoggedCodec != codec {
                s.lastLoggedCodec = codec
                diagnosticLog?.recordMilestone("video", "codec=\(codec) target=\(s.adaptiveLink.bitrateBps / 1000)kbps")
            }
            s.hasSentInitialBaseFrame = true; s.hasActiveCrispScreen = false; s.activeCodec = codec
            if let videoCodec { s.lastEncodedVideoCodec = videoCodec }
            s.recordEncodeEMA(encodeMs)
            s.lastFrameBytes = bytes; s.windowFrameCount += 1; s.windowByteCount += bytes
            return s.requestCrisp()
        }
    }

    @discardableResult
    func recordMicroDirtyPatchSent(frameId: UInt32, bytes: Int, accepted: Bool, dirtyRect: CGRect,
                                   queuedInPendingCrisp: Bool = false, overwrotePendingCrisp: Bool = false,
                                   encodeMs: Double?) -> UInt64? {
        lock.withLock { s in
            if !accepted {
                s.inFlightDynamic.removeAll { $0.id == frameId }
                if s.pendingMicroDirtyFrameId == frameId { s.pendingMicroDirtyFrameId = nil }
                s.genuineSendDrops += 1
                return s.requestCrisp()
            }
            if overwrotePendingCrisp, let id = s.pendingMicroDirtyFrameId {
                s.inFlightDynamic.removeAll { $0.id == id }; s.pendingMicroDirtyFrameId = nil
            }
            if queuedInPendingCrisp || overwrotePendingCrisp { s.pendingMicroDirtyFrameId = frameId }
            s.hasSentInitialBaseFrame = true; s.hasActiveCrispScreen = true; s.lastFrameBytes = bytes
            s.recordEncodeEMA(encodeMs)
            s.windowFrameCount += 1; s.windowByteCount += bytes
            if s.needsCrisp { s.patchesSinceSnapshot = s.patchesSinceSnapshot.union(dirtyRect) }
            return overwrotePendingCrisp ? s.requestCrisp() : nil
        }
    }

    @discardableResult
    func recordCrispSent(frameId: UInt32 = 0, bytes: Int, crispMs: Double?, token: UInt64,
                         queuedInPendingCrisp: Bool = false, overwrotePendingCrisp: Bool = false) -> CGRect? {
        lock.withLock { s in
            if overwrotePendingCrisp { s.evictPendingCrisp() }
            s.pendingMicroDirtyFrameId = nil
            s.pendingCrispTileFrameId = (queuedInPendingCrisp && frameId != 0) ? frameId : nil
            s.lastCrispBytes = bytes
            if let crispMs { s.lastCrispMs = State.round1(crispMs) }
            s.windowFrameCount += 1; s.windowByteCount += bytes
            guard token == s.crispScheduledToken else { return nil }
            s.hasActiveCrispScreen = true; s.needsCrisp = false; s.pendingForcedCrisp = false; s.firstUnflushedInputAt = nil
            let prior = s.skippedFrame; s.skippedFrame = .none
            var catchUp = s.patchesSinceSnapshot
            switch prior {
            case .none: break
            case .rects(let r): catchUp = catchUp.isNull ? r : catchUp.union(r)
            case .fullFrame: catchUp = .infinite
            }
            return catchUp.isNull ? nil : catchUp
        }
    }

    @discardableResult
    func handleAck(frameId: UInt32, recvTimeUs: UInt64? = nil, now: Date = Date()) -> SkippedFrameState? {
        let videoQueued = session.hasPendingVideo, crispQueued = session.hasPendingCrisp, sessionRTT = session.lastRTTMs
        return lock.withLock { s in
            if s.pendingMicroDirtyFrameId == frameId { s.pendingMicroDirtyFrameId = nil }
            if s.pendingCrispTileFrameId == frameId { s.pendingCrispTileFrameId = nil }
            let crispExpiry = RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: s.lastMeasuredRTTMs ?? sessionRTT)
            s.inFlightCrisp.removeAll { now.timeIntervalSince($0.sentAt) > crispExpiry }
            if let i = s.inFlightCrisp.firstIndex(where: { $0.id == frameId }) {
                let crisp = s.inFlightCrisp.remove(at: i)
                s.lastCrispTransferEndedAt = now; s.elevatedOWDFirstAckAt = nil
                let sec = max(0.015, now.timeIntervalSince(crisp.sentAt))
                if crisp.bytes >= 64_000 {
                    let prev = s.adaptiveLink.bitrateBps
                    let est = Int(Double(crisp.bytes * 8) / sec)
                    s.adaptiveLink.recordMeasuredTransfer(bps: est, rttMs: sec * 1000.0)
                    if s.adaptiveLink.bitrateBps != prev {
                        diagnosticLog?.record("link", "crispAck bytes=\(crisp.bytes) est=\(est / 1000)kbps target=\(prev / 1000)->\(s.adaptiveLink.bitrateBps / 1000)kbps")
                    }
                }
            }
            if let i = s.inFlightDynamic.firstIndex(where: { $0.id == frameId }) {
                let f = s.inFlightDynamic.remove(at: i)
                if f.videoBytes > 0 {
                    s.acknowledgedVideoBytes += f.videoBytes; s.acknowledgedVideoFrames += 1; s.burstVideoBytes += f.videoBytes
                    if s.burstStartAt == nil { s.burstStartAt = f.sentAt }
                    s.burstLastAckAt = now
                }
                let rtt = max(0.5, now.timeIntervalSince(f.sentAt) * 1000.0)
                let crispOverlapped = !s.inFlightCrisp.isEmpty || (s.lastCrispTransferEndedAt.map { $0 >= f.sentAt } ?? false)
                if f.videoBytes > 0, !crispOverlapped, let recvUs = recvTimeUs, f.sentTimeUs > 0 {
                    let rawOWD = Int64(bitPattern: recvUs) &- Int64(bitPattern: f.sentTimeUs)
                    var reanchored = false
                    if let minOWD = s.minOWDOffsetUs {
                        let age = s.minOWDUpdatedAt.map { now.timeIntervalSince($0) } ?? 0
                        if age >= 10.0 {
                            s.resetOWDWindow(min(s.nextWindowMinOWDOffsetUs ?? rawOWD, rawOWD), now: now, reanchor: true)
                            reanchored = true
                        } else if rawOWD <= minOWD {
                            s.resetOWDWindow(rawOWD, now: now)
                        } else {
                            if age >= 5.0 { s.nextWindowMinOWDOffsetUs = s.nextWindowMinOWDOffsetUs.map { min($0, rawOWD) } ?? rawOWD }
                            let qMs = Double(rawOWD &- minOWD) / 1000.0
                            if qMs <= 2.0 {
                                s.minOWDUpdatedAt = now; s.nextWindowMinOWDOffsetUs = nil; s.elevatedOWDFirstAckAt = nil
                                if !s.intervalOWDConsecutiveElevated { s.intervalMaxQueueDelayMs = nil }
                            } else if qMs > rtt + 5.0 {
                                s.resetOWDWindow(rawOWD, now: now, reanchor: true); reanchored = true
                            } else if qMs.isFinite && qMs < 5000.0 {
                                let baseRTT = s.adaptiveLink.baselineRTTMs ?? s.lastMeasuredRTTMs ?? rtt
                                let thresh = AdaptiveLinkController.owdThresholdMs(forBaselineRTTMs: baseRTT, owdJitterMs: s.owdJitterMs)
                                if qMs > thresh {
                                    s.intervalMaxQueueDelayMs = max(s.intervalMaxQueueDelayMs ?? 0.0, qMs)
                                    if let first = s.elevatedOWDFirstAckAt {
                                        let gap = f.sentAt.timeIntervalSince(first)
                                        if gap > max(0.25, (baseRTT / 1000.0) * 2.0) { s.elevatedOWDFirstAckAt = now }
                                        else if gap >= 0 { s.intervalOWDConsecutiveElevated = true }
                                    } else { s.elevatedOWDFirstAckAt = now }
                                } else {
                                    s.elevatedOWDFirstAckAt = nil
                                    if !s.intervalOWDConsecutiveElevated { s.intervalMaxQueueDelayMs = qMs > max(15.0, thresh * 0.6) ? qMs : nil }
                                }
                            }
                        }
                    } else {
                        s.minOWDOffsetUs = rawOWD; s.minOWDUpdatedAt = now; s.nextWindowMinOWDOffsetUs = nil
                    }
                    if !reanchored {
                        if let prev = s.lastVideoOWDOffsetUs {
                            let d = abs(Double(rawOWD &- prev)) / 1000.0
                            if d.isFinite && d < 5000.0 { s.owdJitterMs += (d - s.owdJitterMs) / 16.0 }
                        }
                        s.lastVideoOWDOffsetUs = rawOWD
                    }
                }
                s.lastMeasuredRTTMs = State.emaBlend(s.lastMeasuredRTTMs, sample: rtt)
                session.recordRTT(ms: s.lastMeasuredRTTMs ?? rtt)
            }
            guard s.skippedFrame != .none else { return nil }
            let isPatch = s.hasActiveCrispScreen && s.skippedFrame != .fullFrame
            if isPatch ? crispQueued : videoQueued { return nil }
            guard s.inFlightDynamic.count < RemoteEngine.maxInFlightDynamic(forRTTMs: s.lastMeasuredRTTMs ?? sessionRTT) else { return nil }
            let pending = s.skippedFrame; s.skippedFrame = .none
            return pending
        }
    }

    func recordPingRTT(ms: Double) {
        lock.withLock { $0.lastMeasuredRTTMs = State.emaBlend($0.lastMeasuredRTTMs, sample: ms) }
        session.recordRTT(ms: ms)
    }

    func sampleStats(now: Date = Date()) -> MetricsSnapshot {
        let queueSat = session.isOutboundQueueSaturated, videoQueued = session.hasPendingVideo, sessionRTT = session.lastRTTMs
        return lock.withLock { s in
            let elapsed = now.timeIntervalSince(s.windowStartedAt)
            if elapsed >= 0.5 && s.windowFrameCount > 0 {
                s.lastMeasuredFPS = State.round1(Double(s.windowFrameCount) / elapsed)
                s.lastMeasuredBitrateKbps = Int((Double(s.windowByteCount * 8) / elapsed / 1000.0).rounded())
                s.hasMeasuredWindow = true; s.windowStartedAt = now; s.windowFrameCount = 0; s.windowByteCount = 0
            } else if elapsed >= 2.0 && s.hasMeasuredWindow {
                s.lastMeasuredFPS = 0.0; s.lastMeasuredBitrateKbps = 0
                s.windowStartedAt = now; s.windowFrameCount = 0; s.windowByteCount = 0
            }

            let bestRTT = s.lastMeasuredRTTMs ?? sessionRTT
            let dt = now.timeIntervalSince(s.lastAdaptiveUpdateAt)
            if dt >= 0.5 {
                let drops = s.genuineSendDrops - s.lastAdaptiveDropSnapshot
                s.lastAdaptiveDropSnapshot = s.genuineSendDrops; s.lastAdaptiveUpdateAt = now
                let frames = s.acknowledgedVideoFrames
                let wallBps = Int(Double(s.acknowledgedVideoBytes) * 8 / dt)
                let burstBps: Int = (frames >= 2 && s.burstVideoBytes > 0 && s.burstStartAt != nil && s.burstLastAckAt != nil)
                    ? min(AdaptiveLinkController.maxBitrateBps, Int(Double(s.burstVideoBytes) * 8 / max(0.05, s.burstLastAckAt!.timeIntervalSince(s.burstStartAt!))))
                    : 0
                let skips = s.videoWindowFullSkips - s.lastVideoSkipSnapshot
                let window = RemoteEngine.maxInFlightDynamic(forRTTMs: bestRTT)
                let stalled = frames == 0 && skips > 0 && (videoQueued || (s.inFlightDynamic.contains { $0.videoBytes > 0 } && skips >= UInt64(window)))
                let prevBps = s.adaptiveLink.bitrateBps, prevTier = s.lastLoggedTier
                let owdQ = s.intervalMaxQueueDelayMs, owdC = s.intervalOWDConsecutiveElevated, owdJ = s.owdJitterMs
                s.adaptiveLink.update(
                    droppedFrames: drops,
                    queueSaturated: (queueSat && frames > 0) || (stalled && !s.stalledLastInterval),
                    rttMs: bestRTT, elapsedSeconds: dt, deliveredVideoBps: max(wallBps, burstBps),
                    deliveryLimited: frames >= 2 && skips >= UInt64(frames),
                    smoothDelivery: frames >= window && skips < UInt64(window),
                    queueDelayMs: owdQ, owdConsecutiveElevated: owdC, owdJitterMs: owdJ
                )
                let newBps = s.adaptiveLink.bitrateBps, newTier = s.adaptiveLink.resolutionTier
                if let q = owdQ, owdC, q > AdaptiveLinkController.owdThresholdMs(forBaselineRTTMs: s.adaptiveLink.baselineRTTMs ?? bestRTT, owdJitterMs: owdJ), newBps < prevBps {
                    diagnosticLog?.record("link", String(format: "owdBackoff queue=%.1fms consec=true target=%d->%dkbps", q, prevBps / 1000, newBps / 1000))
                }
                if prevTier != newTier {
                    s.lastLoggedTier = newTier
                    diagnosticLog?.record("link", "tier=\(newTier.videoMaxLongEdge)p target=\(newBps / 1000)kbps")
                }
                s.stalledLastInterval = stalled; s.lastVideoSkipSnapshot = s.videoWindowFullSkips
                s.acknowledgedVideoFrames = 0; s.acknowledgedVideoBytes = 0; s.burstVideoBytes = 0
                s.burstStartAt = nil; s.burstLastAckAt = nil; s.intervalMaxQueueDelayMs = nil
                if s.intervalOWDConsecutiveElevated || frames == 0 { s.elevatedOWDFirstAckAt = nil }
                s.intervalOWDConsecutiveElevated = false
            }
            return MetricsSnapshot(
                fps: s.lastMeasuredFPS, encodeMs: s.lastEncodeMs, crispMs: s.lastCrispMs,
                rttMs: bestRTT.map { Int($0.rounded()) }, bitrateKbps: s.lastMeasuredBitrateKbps,
                targetBitrateKbps: s.adaptiveLink.bitrateBps / 1_000,
                lastFrameBytes: s.lastFrameBytes, lastCrispBytes: s.lastCrispBytes,
                droppedFrames: s.genuineSendDrops, transport: session.wireTransport,
                codec: s.activeCodec, qualityMode: s.qualityMode
            )
        }
    }
}

/// Public `@MainActor` ObservableObject facade powering both the macOS Menu Bar UI and headless CLI mode.
@MainActor
public final class RemoteEngine: ObservableObject {
    @Published public private(set) var isRunning = false
    @Published public private(set) var isPaused = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var port: UInt16
    @Published public private(set) var pairingToken: String
    @Published public private(set) var network: NetworkSnapshot
    @Published public private(set) var permissions: PermissionsSnapshot
    @Published public private(set) var displays: [DisplayInfo] = []
    @Published public private(set) var windows: [WindowInfo] = []
    @Published public private(set) var activeTarget = ActiveTarget(type: .display, id: 1) {
        didSet { let v = activeTarget; activeTargetLock.withLock { $0 = v } }
    }
    @Published public private(set) var connectedClients: [ConnectedClientInfo] = []
    @Published public private(set) var isKeepAwakeEnabled = true
    @Published public private(set) var isSleepPreventionActive = false
    @Published public private(set) var qualityMode: QualityMode = .auto
    @Published public private(set) var activeStreamEngine = "VideoToolbox HEVC + Retina PNG"
    @Published public private(set) var lastEncodeMs: Double?
    @Published public private(set) var isVirtualDisplayActive = false
    @Published public private(set) var isWindowFocusModeEnabled = false {
        didSet { let v = isWindowFocusModeEnabled; focusOverlayLock.withLock { $0.focusMode = v } }
    }
    @Published public private(set) var isShowingFocusOverlay = false {
        didSet { let v = isShowingFocusOverlay; focusOverlayLock.withLock { $0.showingOverlay = v } }
    }
    @Published public private(set) var isPiPModeActive = false
    @Published public private(set) var isAudioEnabled = false
    @Published public private(set) var isPrivacyModeEnabled = false
    @Published public private(set) var isAutoLockOnDisconnectEnabled = false
    @Published public private(set) var isMicDriverInstalled = false
    @Published public private(set) var isMicEnabled = false
    @Published public private(set) var isUpdatingMicDriver = false
    @Published public private(set) var micDriverActionError: String?

    public let isMockMode: Bool
    public let authStore: AuthStore
    public let diagnosticLog: DiagnosticLog
    public let diagnosticStore: DiagnosticRecordStore?
    private var diagnosticSessionID = DiagnosticRecordStore.makeSessionID()
    private var hasSeenClientDiagnosticSession = false
    private var activeQUICPort: UInt16?

    private let server: WebSocketServer
    private let quicServer: QUICServer
    private let appSwitcher: AppSwitcher
    private let captureSource: any CaptureSource
    private let frameEncoder: any FrameEncoder
    private let inputHandler: any InputHandler
    private let inputFocusProbe: InputFocusProbe
    private let sleepPreventer = SleepPreventer()
    private let virtualDisplayManager = VirtualDisplayManager()
    private let windowFocusManager: WindowFocusManager
    private let audioEncoder = AudioEncoder()
    private let audioMuter: MacAudioMuter
    private let virtualMicBridge: VirtualMicBridge
    private let privacyCurtain: PrivacyCurtainController
    private let fileDropReceiver: FileDropReceiver
    private let audioFrameCounter = OSAllocatedUnfairLock<UInt32>(initialState: 0)

    private let encodeQueue = DispatchQueue(label: "com.sunwujie.justremote.encode", qos: .userInteractive)
    private let crispQueue = DispatchQueue(label: "com.sunwujie.justremote.crisp", qos: .userInitiated)
    private let trackerLock = OSAllocatedUnfairLock<ClientStreamTracker?>(initialState: nil)
    private let earlyClientStateLock = OSAllocatedUnfairLock<[UUID: (caps: ClientHelloCapabilities?, viewport: ViewportRect?)]>(initialState: [:])
    private let activeTargetLock = OSAllocatedUnfairLock(initialState: ActiveTarget(type: .display, id: 1))
    private let lastBoundsSyncLock = OSAllocatedUnfairLock(initialState: Date.distantPast)
    private let lastCursorNormLock = OSAllocatedUnfairLock(initialState: CGPoint(x: 0.5, y: 0.5))
    private let lastLeftMouseDownNormLock = OSAllocatedUnfairLock<CGPoint?>(initialState: nil)
    private let focusOverlayLock = OSAllocatedUnfairLock<(focusMode: Bool, showingOverlay: Bool)>(initialState: (false, false))

    private var statsTask, networkRefreshTask, cursorSyncTask, autoLockGraceTask: Task<Void, Never>?
    private var inputFocusPollTask, clipboardWatcherTask, autoFollowFocusTask, overlayDismissCheckTask: Task<Void, Never>?
    private var mirrorHealthCheckTask, displayFocusQueueTail, listenerRecoveryTask, quicRecoveryTask: Task<Void, Never>?
    private var captureStartup: Task<TargetCatalog, Error>?
    private static let autoLockOnDisconnectDefaultsKey = "JustRemote.autoLockOnDisconnect"
    private let autoLockGraceSeconds: TimeInterval
    private let lockScreenAction: (@MainActor () -> Void)?
    private var lastPasteboardChangeCount: Int?
    private struct OfferedClipboardFile: Sendable { let id: String; let url: URL; let fileName: String; let totalBytes: Int }
    private var offeredClipboardFiles: [String: OfferedClipboardFile] = [:]
    private var offeredClipboardFileOrder: [String] = []
    private var activeFileFetchTasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]

    private final class ObserverBag: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[(center: NotificationCenter, token: NSObjectProtocol)]>(uncheckedState: [])
        var isEmpty: Bool { lock.withLockUnchecked { $0.isEmpty } }
        func add(center: NotificationCenter, token: NSObjectProtocol) { lock.withLockUnchecked { $0.append((center, token)) } }
        func removeAll() {
            let list = lock.withLockUnchecked { let c = $0; $0.removeAll(); return c }
            list.forEach { $0.center.removeObserver($0.token) }
        }
        deinit { removeAll() }
    }

    private let systemObservers = ObserverBag()
    private let frontmostAppObservers = ObserverBag()
    private var preOverlayFocusedWindowID: UInt32?
    private nonisolated static let focusOverlayBundleIDs: Set<String> = [
        "com.apple.apps.launcher", "com.apple.launchpad.launcher", "com.apple.Spotlight", "com.apple.dock"
    ]
    private var lastWindowFocusViewport: (width: Int, height: Int)?
    private var preFocusExpandedVirtualDisplaySize: (width: Int, height: Int)?
    private var audioMutesMac = false
    private var isApplyingVirtualDisplay = false
    private var lastBroadcastScreenLocked: Bool?
    private var lifecycleGeneration: UInt64 = 0, virtualDisplayGeneration: UInt64 = 0
    private var focusGeneration: UInt64 = 0, focusRequestGeneration: UInt64 = 0
    private var audioGeneration: UInt64 = 0, privacyGeneration: UInt64 = 0

    public var quicDiscoveryInfo: (port: UInt16, certSHA256: String)? { quicServer.discoveryInfo }
    public var hasSavedFocusWindowFrames: Bool { windowFocusManager.hasSavedFrames }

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
        self.isAutoLockOnDisconnectEnabled = mockMode ? false : UserDefaults.standard.bool(forKey: Self.autoLockOnDisconnectDefaultsKey)
        let diagLog = DiagnosticLog()
        self.diagnosticLog = diagLog
        self.diagnosticStore = diagnosticStore ?? (mockMode ? nil : DiagnosticRecordStore.defaultStore())
        self.inputFocusProbe = inputFocusProbe ?? InputFocusProbe(isMock: mockMode, onDiagnostic: { [weak diagLog] in diagLog?.record("inputFocus", $0) })
        let micBridge = virtualMicBridge ?? VirtualMicBridge()
        self.virtualMicBridge = micBridge
        self.isMicDriverInstalled = micBridge.isDriverInstalled
        self.appSwitcher = AppSwitcher(mock: mockMode)
        self.port = port

        let resolvedAuth = authStore ?? (mockMode ? AuthStore.ephemeral(token: tokenOverride) : AuthStore())
        if let tokenOverride, !tokenOverride.isEmpty { resolvedAuth.setOverrideToken(tokenOverride) }
        self.authStore = resolvedAuth
        self.pairingToken = resolvedAuth.currentToken

        let hostName = mockMode ? "MacBook Pro" : (Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
        self.network = NetworkSnapshot(hostName: hostName, port: port, lanIP: nil, tailscaleIP: nil)
        self.permissions = Self.checkSystemPermissions()

        self.server = WebSocketServer(
            configuration: WebSocketServer.Configuration(
                port: port, hostName: hostName, appVersion: JustRemoteProtocol.appVersion,
                pingIntervalSeconds: pingIntervalSeconds, idleTimeoutSeconds: idleTimeoutSeconds,
                authTimeoutSeconds: authTimeoutSeconds, advertiseBonjour: !mockMode
            ),
            authStore: resolvedAuth, rateLimiter: rateLimiter
        )
        self.quicServer = QUICServer(authStore: resolvedAuth, rateLimiter: rateLimiter, authTimeoutSeconds: authTimeoutSeconds)
        self.captureSource = captureSource ?? (mockMode ? MockCaptureProvider() : ScreenCaptureKitProvider())
        self.frameEncoder = frameEncoder ?? ImageIOFrameEncoder()
        self.inputHandler = inputHandler ?? InputInjector(isDryRun: mockMode)
        self.windowFocusManager = WindowFocusManager(isDryRun: mockMode)
        self.audioMuter = MacAudioMuter(isDryRun: mockMode)
        self.privacyCurtain = PrivacyCurtainController(isDryRun: mockMode)
        self.fileDropReceiver = FileDropReceiver(
            destinationDirectory: fileDropDestination ?? FileDropReceiver.defaultDownloadsDirectory(),
            isDryRun: mockMode
        )
        wireCallbacks()
    }

    deinit { quicServer.stop() }

    // MARK: - Computed Properties & Lifecycle

    public nonisolated static func formatStatusSummary(isRunning: Bool, isPaused: Bool, clientCount: Int, isChinese: Bool) -> String {
        if !isRunning { return isPaused ? (isChinese ? "已暂停" : "Paused") : (isChinese ? "未启动" : "Stopped") }
        if clientCount == 0 { return isChinese ? "等待连接" : "Ready" }
        return isChinese ? "已连接 \(clientCount) 台" : "\(clientCount) Connected"
    }

    public var statusSummary: String {
        Self.formatStatusSummary(isRunning: isRunning, isPaused: isPaused, clientCount: connectedClients.count, isChinese: HostLanguage.isChinese())
    }

    public func pairingURL(mode: PairingURLMode) -> URL? {
        let activePort = port > 0 ? port : JustRemoteProtocol.defaultPort
        let tsAddr = (!network.tailscaleStatus.installed || network.tailscaleStatus.running)
            ? (network.tailscaleIP ?? network.tailscaleStatus.selfIPv4) : nil
        return authStore.pairingURL(
            mode: mode, port: activePort, lanIP: network.lanIP, tailscaleAddress: tsAddr,
            bonjourOrigin: network.bonjourURLString, macAddress: network.lanMACAddress, hostName: network.hostName
        )
    }

    public func start() async throws {
        guard !isRunning else { return }
        lastError = nil; refreshPermissions()
        do {
            let boundPort = try await server.start()
            port = boundPort
            if let quicInfo = try? await quicServer.start(preferredPort: boundPort) {
                activeQUICPort = quicInfo.port
                diagnosticLog.recordMilestone("quic", "ready port=\(quicInfo.port)")
            } else {
                activeQUICPort = nil
                diagnosticLog.recordMilestone("quic", "startFailed fallback=ws")
            }
            isRunning = true; isPaused = false
            await refreshNetwork(); await refreshTargets()
            startBackgroundLoops(); startSystemObservers()
        } catch {
            lastError = error.localizedDescription; isRunning = false; throw error
        }
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        let stopGen = lifecycleGeneration
        virtualDisplayGeneration &+= 1; focusGeneration &+= 1; focusRequestGeneration &+= 1
        audioGeneration &+= 1; privacyGeneration &+= 1
        isApplyingVirtualDisplay = false; displayFocusQueueTail = nil; preFocusExpandedVirtualDisplaySize = nil
        [statsTask, networkRefreshTask, cursorSyncTask, listenerRecoveryTask, quicRecoveryTask].forEach { $0?.cancel() }
        statsTask = nil; networkRefreshTask = nil; cursorSyncTask = nil; listenerRecoveryTask = nil; quicRecoveryTask = nil
        cancelAutoLockGraceTask(); stopInputFocusPolling(); stopClipboardWatcher(); stopSystemObservers()
        disableWindowFocusMode(); lastWindowFocusViewport = nil
        fileDropReceiver.cancelAll(); appSwitcher.onChange = nil
        quicServer.stop(); server.stop()
        let oldTracker = trackerLock.withLock { let p = $0; $0 = nil; return p }
        earlyClientStateLock.withLock { $0.removeAll() }
        persistDiagnosticsSnapshot(tracker: oldTracker)
        oldTracker?.shutdown()
        inputHandler.releaseAllInputs(); sleepPreventer.deactivate()
        isSleepPreventionActive = false; isPiPModeActive = false; connectedClients = []
        _ = await captureStartup?.result; captureStartup = nil
        await disablePrivacyAndAudioSafely(expectedLifecycleGen: stopGen)
        await captureSource.stop()
        disableVirtualDisplayIfActive(); windowFocusManager.restoreAll(); resetActiveTargetToMainDisplayIfWindow()
        lastEncodeMs = nil; isRunning = false; isPaused = true
    }

    public func toggleRunning() async {
        if isRunning { await stop() } else { do { try await start() } catch { lastError = error.localizedDescription } }
    }

    // MARK: - Auth, Permissions, Network & Toggles

    @discardableResult
    public func regenerateToken() -> String {
        let fresh = authStore.regenerate()
        pairingToken = fresh
        server.disconnectAllClients(reason: "Pairing token regenerated")
        return fresh
    }

    public static func checkSystemPermissions() -> PermissionsSnapshot {
        PermissionsSnapshot(screenRecording: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
    }

    public func refreshPermissions() { permissions = Self.checkSystemPermissions() }
    public func requestScreenRecordingPermission() { _ = CGRequestScreenCaptureAccess(); refreshPermissions() }
    public func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
    }
    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }

    public func refreshNetwork() async {
        let activePort = port > 0 ? port : JustRemoteProtocol.defaultPort
        let d = await NetworkDiscovery.discover(port: activePort, includeTailscaleCLI: !isMockMode)
        network = isMockMode
            ? NetworkSnapshot(hostName: "MacBook Pro", bonjourHostName: nil, port: d.port, lanIP: d.lanIP,
                              lanMACAddress: d.lanMACAddress, allLANIPs: d.allLANIPs, tailscaleIP: d.tailscaleIP, tailscaleStatus: d.tailscaleStatus)
            : d
    }

    public func refreshTargets() async {
        do { applyCatalog(try await captureSource.refreshTargets(), broadcast: !connectedClients.isEmpty) }
        catch { if !isMockMode { lastError = HostNotice.waitingForPermission.rawValue } }
    }

    private func performTargetSwitch(_ target: ActiveTarget) async throws {
        if target.type == .display || target != activeTarget {
            focusGeneration &+= 1; focusRequestGeneration &+= 1
            if target.type == .display { disableWindowFocusMode() } else { clearFocusOverlayState() }
            windowFocusManager.restoreAll()
        }
        publishSwitchedTargetCatalog(try await captureSource.selectTarget(target), syncLiveBounds: false)
    }

    public func selectTarget(_ target: ActiveTarget) async {
        do { try await performTargetSwitch(target) }
        catch { lastError = HostNotice.switchFailed.rawValue + "：\(error.localizedDescription)" }
    }

    public func setKeepAwakeEnabled(_ enabled: Bool) { isKeepAwakeEnabled = enabled; updateSleepPreventionState() }

    @discardableResult
    public func disconnectClient(id: UUID) -> Bool { server.disconnectClient(id: id, reason: "Disconnected by host") }

    public func setAudioEnabled(_ enabled: Bool, muteMac: Bool = true) async {
        audioGeneration &+= 1; let gen = audioGeneration
        isAudioEnabled = enabled; audioMutesMac = enabled && muteMac
        diagnosticLog.recordMilestone("audio", "enabled=\(enabled) muteMac=\(muteMac)")
        syncMacSpeakerMuteState()
        if enabled { audioEncoder.reset() }
        await captureSource.setAudioEnabled(enabled)
        if !enabled { audioEncoder.reset() }
        guard audioGeneration == gen else { return }
        syncMacSpeakerMuteState()
    }

    public func setPrivacyModeEnabled(_ enabled: Bool, reason: String = "localOverride") async {
        privacyGeneration &+= 1; let gen = privacyGeneration
        diagnosticLog.recordMilestone("privacy", "enabled=\(enabled) reason=\(reason)")
        if enabled {
            let ids = privacyCurtain.enable()
            isPrivacyModeEnabled = true; syncMacSpeakerMuteState()
            await captureSource.setExcludedWindowIDs(Set(ids))
            guard privacyGeneration == gen, isRunning, !connectedClients.isEmpty else {
                if !isRunning || connectedClients.isEmpty {
                    privacyCurtain.disable(); isPrivacyModeEnabled = false; syncMacSpeakerMuteState()
                }
                return
            }
        } else {
            privacyCurtain.disable(); isPrivacyModeEnabled = false; syncMacSpeakerMuteState()
            await captureSource.setExcludedWindowIDs([])
            guard privacyGeneration == gen else { return }
        }
        syncMacSpeakerMuteState()
        broadcastPrivacyState(enabled: isPrivacyModeEnabled, reason: reason)
    }

    private nonisolated func logAudioMuteOutcome(_ outcome: MacAudioMuter.MuteOutcome) {
        switch outcome {
        case .direct(let transport):
            diagnosticLog.recordMilestone("audio", "mute=direct transport=\(transport)")
        case .redirected(let fromTransport, let toTransport):
            diagnosticLog.recordMilestone("audio", "mute=redirect from=\(fromTransport) to=\(toTransport)")
        case .unavailable(let transport):
            diagnosticLog.recordMilestone("audio", "mute=unavailable transport=\(transport)")
        case .alreadyMuted, .dryRun:
            break
        }
    }

    private func syncMacSpeakerMuteState() {
        let shouldMute = isRunning && !connectedClients.isEmpty && (isPrivacyModeEnabled || (isAudioEnabled && audioMutesMac))
        if shouldMute {
            logAudioMuteOutcome(audioMuter.muteIfNeeded())
        } else {
            audioMuter.restoreIfNeeded()
        }
    }

    public func triggerLocalPrivacyEmergencyUnlock() { privacyCurtain.simulateLocalEmergencyUnlock() }

    private func broadcastPrivacyState(enabled: Bool, reason: String) {
        if let text = encodeJSONString(PrivacyStateMessage(enabled: enabled, reason: reason)) { server.broadcastText(text) }
    }

    private func disablePrivacyAndAudioSafely(expectedLifecycleGen: UInt64) async {
        guard lifecycleGeneration == expectedLifecycleGen else { return }
        audioGeneration &+= 1; privacyGeneration &+= 1
        if isPrivacyModeEnabled || privacyCurtain.isEnabled {
            privacyCurtain.disable(); isPrivacyModeEnabled = false
            await captureSource.setExcludedWindowIDs([])
            guard lifecycleGeneration == expectedLifecycleGen else { return }
        }
        if isAudioEnabled || audioMuter.isMutedByEngine || audioMutesMac {
            if isAudioEnabled {
                await captureSource.setAudioEnabled(false)
                guard lifecycleGeneration == expectedLifecycleGen else { return }
                audioEncoder.reset(); isAudioEnabled = false
            }
            audioMutesMac = false; audioMuter.restoreIfNeeded()
        }
        if isMicEnabled || virtualMicBridge.isEnabled { virtualMicBridge.disable(); isMicEnabled = false }
    }

    // MARK: - Internal Wiring & Background Loops

    private func wireCallbacks() {
        server.quicDiscoveryInfo = { [weak self] in self?.quicServer.discoveryInfo }
        quicServer.onSessionAuthenticated = { [weak self] in self?.server.activateExternalSession($0) }
        quicServer.onSessionClosed = { [weak self] id in
            self?.earlyClientStateLock.withLock { _ = $0.removeValue(forKey: id) }
            self?.server.removeExternalSession(id: id)
        }
        quicServer.onTextMessage = { [weak self] s, t in self?.handleIncomingText(session: s, text: t) }
        quicServer.onBinaryMessage = { [weak self] s, d in self?.handleIncomingBinary(session: s, data: d) }
        quicServer.onListenerFailed = { [weak self] r in Task { @MainActor [weak self] in self?.scheduleQUICRecovery(reason: r) } }
        server.onActiveSessionChanged = { [weak self] in Task { @MainActor in await self?.syncActiveClient() } }
        server.onTextMessage = { [weak self] s, t in self?.handleIncomingText(session: s, text: t) }
        server.onBinaryMessage = { [weak self] s, d in self?.handleIncomingBinary(session: s, data: d) }
        server.onListenerFailed = { [weak self] r in Task { @MainActor [weak self] in self?.scheduleListenerRecovery(reason: r) } }
        captureSource.onFrame = { [weak self] in self?.handleCapturedFrame($0) }
        captureSource.onAudio = { [weak self] in self?.handleCapturedAudio($0) }
        captureSource.onStreamInterrupted = { [weak self] t, _ in Task { @MainActor [weak self] in await self?.handleStreamInterrupted(target: t) } }
        captureSource.onDiagnosticEvent = { [weak self] c, d in self?.diagnosticLog.recordMilestone(c, d) }
        audioMuter.onOutcome = { [weak self] outcome in self?.logAudioMuteOutcome(outcome) }
        privacyCurtain.onCurtainWindowIDsChanged = { [weak self] ids in
            Task { @MainActor [weak self] in
                guard let self, self.isPrivacyModeEnabled else { return }
                await self.captureSource.setExcludedWindowIDs(Set(ids))
            }
        }
        privacyCurtain.onEmergencyUnlock = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.privacyGeneration &+= 1
                await self.captureSource.setExcludedWindowIDs([])
                self.isPrivacyModeEnabled = false; self.syncMacSpeakerMuteState()
                self.broadcastPrivacyState(enabled: false, reason: "localOverride")
                let notice = ActionResultMessage(name: "setPrivacyMode", ok: true, message: HostNotice.privacyDisabled.rawValue,
                                                 keepAwake: self.isSleepPreventionActive, audioEnabled: self.isAudioEnabled, privacyModeEnabled: false)
                if let text = self.encodeJSONString(notice) { self.server.broadcastText(text) }
            }
        }
    }

    private func handleStreamInterrupted(target: ActiveTarget) async {
        guard isRunning, !connectedClients.isEmpty, !isApplyingVirtualDisplay else { return }
        if target.type == .window {
            focusGeneration &+= 1; windowFocusManager.restoreAll()
            if isWindowFocusModeEnabled {
                if let catalog = try? await captureSource.refreshTargets(),
                   isActiveContext(requireFocusMode: true), !isApplyingVirtualDisplay,
                   let nextWin = selectPreferredFocusWindow(in: catalog.windows, preferredPID: currentFrontmostRegularAppPID()),
                   let session = server.activeSession {
                    let vp = lastWindowFocusViewport ?? (0, 0)
                    await focusWindowInternal(windowID: nextWin.id, reqW: vp.width, reqH: vp.height,
                                              actionName: "setWindowFocusMode", session: session, sendActionResult: false, requireFocusMode: true)
                    return
                }
                disableWindowFocusMode()
            }
        }
        let vdGen = virtualDisplayGeneration
        if !isMockMode && isVirtualDisplayActive && !virtualDisplayManager.isMirrorConfirmed {
            disableVirtualDisplayIfActive()
            try? await Task.sleep(for: .milliseconds(140))
            guard isActiveContext(vdGen: vdGen), !isApplyingVirtualDisplay else { return }
        }
        do {
            let catalog = try await captureSource.refreshTargets()
            guard isActiveContext(vdGen: vdGen), !isApplyingVirtualDisplay,
                  let fallbackID = preferredFallbackDisplayID(in: catalog) else { return }
            let recovered = try await captureSource.start(target: ActiveTarget(type: .display, id: fallbackID))
            guard isActiveContext(vdGen: vdGen), !isApplyingVirtualDisplay else { return }
            publishSwitchedTargetCatalog(recovered, syncLiveBounds: false)
        } catch {
            lastError = HostNotice.streamInterrupted.rawValue + "：\(error.localizedDescription)"
        }
    }

    private func startRepeatingTask(intervalNs: UInt64, action: @escaping @MainActor (RemoteEngine) async -> Bool) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                guard !Task.isCancelled, let self, await action(self) else { break }
            }
        }
    }

    private func startBackgroundLoops() {
        statsTask?.cancel(); networkRefreshTask?.cancel(); cursorSyncTask?.cancel()
        statsTask = startRepeatingTask(intervalNs: 1_000_000_000) { $0.publishPeriodicStats(); return true }
        networkRefreshTask = startRepeatingTask(intervalNs: 12_000_000_000) { await $0.refreshNetwork(); $0.refreshPermissions(); return true }
        cursorSyncTask = startRepeatingTask(intervalNs: 65_000_000) { $0.pollAndPushSystemCursorIfNeeded(); return true }
    }

    private func pollAndPushSystemCursorIfNeeded() {
        guard let tracker = trackerLock.withLock({ $0 }), tracker.capabilities.decoupledCursor else { return }
        let p = lastCursorNormLock.withLock { $0 }
        let shape = (captureSource as? MockCaptureProvider)?.mockCursorShape(at: Double(p.x), ny: Double(p.y)) ?? SystemCursorDetector.currentShape()
        let msg = CursorUpdateMessage(x: Double(p.x), y: Double(p.y), shape: shape, visible: true)
        if tracker.shouldSendCursor(msg) { sendEncodable(msg, to: tracker.session) }
    }

    private func updateStreamCursorAndEngineSummary() async {
        if let active = trackerLock.withLock({ $0 }) {
            await captureSource.setShowsCursor((active.requestedCursorVisible ?? true) && !active.capabilities.decoupledCursor)
            let vLabel: String = switch Self.preferredVideoCodec(for: active.capabilities) {
            case .hevc444: "VideoToolbox HEVC 4:4:4"
            case .hevc422: "VideoToolbox HEVC 4:2:2"
            case .hevc: "VideoToolbox HEVC"
            case .h264: "VideoToolbox H.264"
            }
            activeStreamEngine = "\(vLabel) + \(active.capabilities.crispQoiLzfse ? "Retina QOI+LZFSE" : "Retina PNG")"
        } else {
            await captureSource.setShowsCursor(true)
            activeStreamEngine = "VideoToolbox HEVC + Retina PNG"
        }
    }

    // MARK: - Client Session Lifecycle

    private func syncActiveClient() async {
        let session = server.activeSession
        let previousID = connectedClients.first?.id
        guard previousID != session?.id else { return }
        appSwitcher.onChange = nil
        var previousWasCleanClose = false
        var disconnectedTracker: ClientStreamTracker?
        if let previousID {
            if isMicEnabled || virtualMicBridge.isEnabled { virtualMicBridge.disable(); isMicEnabled = false }
            if session != nil { virtualDisplayGeneration &+= 1; focusGeneration &+= 1; focusRequestGeneration &+= 1; clearFocusOverlayState() }
            if let removed = trackerLock.withLock({ cur -> ClientStreamTracker? in
                guard cur?.session.id == previousID else { return nil }
                let prev = cur; cur = nil; return prev
            }) {
                previousWasCleanClose = removed.session.didCloseCleanly
                disconnectedTracker = removed
                removed.shutdown()
            }
            fileDropReceiver.cancelTransfers(for: previousID)
            activeFileFetchTasks.removeValue(forKey: previousID)?.task.cancel()
            earlyClientStateLock.withLock { _ = $0.removeValue(forKey: previousID) }
            inputHandler.releaseAllInputs()
            syncPiPModeState()
        }
        if let session { await handleClientConnected(session) }
        else { await handleClientDisconnected(wasCleanClose: previousWasCleanClose, previousTracker: disconnectedTracker) }
    }

    private func handleClientConnected(_ session: any ClientSession) async {
        cancelAutoLockGraceTask()
        lifecycleGeneration &+= 1; let connectGen = lifecycleGeneration
        let peerRelay = resolvePeerTailscaleRelay(remoteIP: session.remoteIP)
        let tracker = ClientStreamTracker(session: session, initialQuality: qualityMode, tailscaleRelay: peerRelay.relay,
                                          crispQueue: crispQueue, diagnosticLog: diagnosticLog)
        let wasEmpty = connectedClients.isEmpty
        if wasEmpty {
            if hasSeenClientDiagnosticSession {
                if !diagnosticLog.isEmpty { persistDiagnosticsSnapshot(tracker: nil) }
                diagnosticSessionID = DiagnosticRecordStore.makeSessionID(); diagnosticLog.clear()
            } else {
                hasSeenClientDiagnosticSession = true; diagnosticSessionID = DiagnosticRecordStore.makeSessionID()
            }
        }
        trackerLock.withLock { $0 = tracker }
        var sentFrameFromEarlyCaps = false
        if let early = earlyClientStateLock.withLock({ $0.removeValue(forKey: session.id) }) {
            if let rect = early.viewport {
                _ = tracker.setViewport(rect)
            }
            if let caps = early.caps {
                applyClientCapabilities(caps, to: tracker)
                sentFrameFromEarlyCaps = captureSource.latestFrame() != nil
            }
        }
        diagnosticLog.recordMilestone("net", "connect proto=\(session.wireProtocol) transport=\(session.wireTransport) relay=\(peerRelay.relay)")
        syncConnectedClientsList(); updateSleepPreventionState()
        if !isMockMode { _ = SleepPreventer.wakeDisplay() }
        if wasEmpty {
            if windowFocusManager.hasSavedFrames { windowFocusManager.restoreAll() }
            resetActiveTargetToMainDisplayIfWindow(); startClipboardWatcherIfNeeded()
        }
        inputFocusProbe.reset(); startInputFocusPollingIfNeeded()
        if wasEmpty && captureStartup == nil {
            let target = activeTarget.id > 0 ? activeTarget : nil
            captureStartup = Task { [captureSource] in try await captureSource.start(target: target) }
        }
        if let startup = captureStartup {
            let result = await startup.result
            guard lifecycleGeneration == connectGen, server.activeSession === session else { return }
            captureStartup = nil
            switch result {
            case .success(let catalog): applyCatalog(catalog, broadcast: false)
            case .failure: sendEncodable(ErrorMessage(code: "capture_failed", message: HostNotice.captureFailed.rawValue), to: session)
            }
        }
        refreshMicDriverStatus(notifyClient: false)
        if let helloStr = String(data: makeHelloJSONData(transport: session.wireTransport, remoteIP: session.remoteIP, wireProtocol: session.wireProtocol), encoding: .utf8) {
            session.sendText(helloStr)
        }
        if !wasEmpty, !sentFrameFromEarlyCaps, let latest = captureSource.latestFrame() { sendDynamicFrame(latest, to: tracker) }
    }

    private func handleClientDisconnected(wasCleanClose: Bool = false, previousTracker: ClientStreamTracker? = nil) async {
        diagnosticLog.recordMilestone("net", "disconnect clean=\(wasCleanClose)")
        persistDiagnosticsSnapshot(tracker: previousTracker ?? trackerLock.withLock { $0 })
        syncConnectedClientsList(); updateSleepPreventionState()
        scheduleAutoLockOnDisconnectIfNeeded(wasCleanClose: wasCleanClose)

        let disconnectGen = lifecycleGeneration
        virtualDisplayGeneration &+= 1; focusGeneration &+= 1; focusRequestGeneration &+= 1
        isApplyingVirtualDisplay = false; displayFocusQueueTail = nil; preFocusExpandedVirtualDisplaySize = nil
        disableWindowFocusMode(); lastWindowFocusViewport = nil
        await updateStreamCursorAndEngineSummary()
        _ = await captureStartup?.result
        guard lifecycleGeneration == disconnectGen else { return }
        captureStartup = nil; lastEncodeMs = nil
        stopInputFocusPolling(); stopClipboardWatcher()
        await disablePrivacyAndAudioSafely(expectedLifecycleGen: disconnectGen)
        guard lifecycleGeneration == disconnectGen else { return }
        await captureSource.stop()
        guard lifecycleGeneration == disconnectGen else { return }
        let hadRealVD = isVirtualDisplayActive && !isMockMode
        disableVirtualDisplayIfActive()
        if hadRealVD && windowFocusManager.hasSavedFrames {
            try? await Task.sleep(for: .milliseconds(180))
            guard lifecycleGeneration == disconnectGen else { return }
        }
        windowFocusManager.restoreAll(); resetActiveTargetToMainDisplayIfWindow()
    }

    private func preferredFallbackDisplayID(in catalog: TargetCatalog) -> UInt32? {
        if isVirtualDisplayActive {
            if isMockMode, catalog.displays.contains(where: { $0.id == MockCaptureProvider.mockVirtualDisplayID }) {
                return MockCaptureProvider.mockVirtualDisplayID
            }
            if !isMockMode, virtualDisplayManager.isMirrorConfirmed,
               let vdID = virtualDisplayManager.activeSpec?.displayID, catalog.displays.contains(where: { $0.id == vdID }) {
                return vdID
            }
        }
        return catalog.displays.first(where: \.isMain)?.id ?? catalog.displays.first?.id
    }

    private func resetActiveTargetToMainDisplayIfWindow() {
        guard activeTarget.type == .window else { return }
        activeTarget = ActiveTarget(type: .display, id: displays.first(where: \.isMain)?.id ?? displays.first?.id ?? 1)
    }

    private func disableVirtualDisplayIfActive() {
        if isMockMode { _ = (captureSource as? MockCaptureProvider)?.setMockVirtualDisplay(enabled: false, logicalWidth: 0, logicalHeight: 0) }
        else { virtualDisplayManager.disable() }
        isVirtualDisplayActive = false
    }

    private func syncConnectedClientsList() {
        connectedClients = trackerLock.withLock { $0 }.map { t in
            [ConnectedClientInfo(id: t.session.id, remoteIP: t.session.remoteIP, transport: t.session.transport,
                                 connectedAt: t.session.connectedAt, rttMs: t.session.lastRTTMs, isEncrypted: t.session.isEncrypted)]
        } ?? []
    }

    private func syncPiPModeState() {
        let pip = trackerLock.withLock { $0?.isPiPModeActive ?? false }
        if isPiPModeActive != pip { isPiPModeActive = pip }
    }

    private func updateSleepPreventionState() {
        if isRunning && isKeepAwakeEnabled && !connectedClients.isEmpty {
            if !isMockMode { _ = sleepPreventer.activate() }
            isSleepPreventionActive = isMockMode ? true : sleepPreventer.isActive
        } else {
            sleepPreventer.deactivate(); isSleepPreventionActive = false
        }
    }

    private func applyCatalog(_ catalog: TargetCatalog, broadcast: Bool) {
        displays = catalog.displays; windows = catalog.windows; activeTarget = catalog.activeTarget
        inputHandler.updateTargetBounds(catalog.activeLogicalBounds)
        if broadcast, let text = encodeJSONString(TargetsUpdateMessage(displays: catalog.displays, windows: catalog.windows, activeTarget: catalog.activeTarget)) {
            server.broadcastText(text)
        }
    }

    // MARK: - Auto-Lock & Virtual Mic Driver

    public func setAutoLockOnDisconnectEnabled(_ enabled: Bool) {
        isAutoLockOnDisconnectEnabled = enabled
        if !isMockMode { UserDefaults.standard.set(enabled, forKey: Self.autoLockOnDisconnectDefaultsKey) }
        if !enabled { cancelAutoLockGraceTask() }
    }

    private func cancelAutoLockGraceTask() { autoLockGraceTask?.cancel(); autoLockGraceTask = nil }

    private var canAutoLockNow: Bool {
        isRunning && isAutoLockOnDisconnectEnabled && connectedClients.isEmpty && (isMockMode || !Self.isScreenLocked())
    }

    private func scheduleAutoLockOnDisconnectIfNeeded(wasCleanClose: Bool) {
        cancelAutoLockGraceTask()
        guard canAutoLockNow else { return }
        if wasCleanClose || autoLockGraceSeconds <= 0 { performAutoLockIfEligible(); return }
        let ns = UInt64((autoLockGraceSeconds * 1_000_000_000).rounded())
        autoLockGraceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self else { return }
            self.autoLockGraceTask = nil; self.performAutoLockIfEligible()
        }
    }

    private func performAutoLockIfEligible() {
        guard canAutoLockNow else { return }
        if let lockScreenAction { lockScreenAction(); return }
        guard !isMockMode, AXIsProcessTrusted() else { return }
        inputHandler.keyCombo(code: "KeyQ", modifiers: [.control, .command])
    }

    public func refreshMicDriverStatus(notifyClient: Bool = true) {
        let installed = virtualMicBridge.isDriverInstalled
        var changed = false
        if isMicDriverInstalled != installed { isMicDriverInstalled = installed; changed = true }
        if !installed && isMicEnabled { virtualMicBridge.disable(); isMicEnabled = false; changed = true }
        if notifyClient && changed, let session = server.activeSession {
            sendActionResult(name: "setMic", ok: true, to: session, micDriverInstalled: isMicDriverInstalled, micEnabled: isMicEnabled)
        }
    }

    public func installVirtualMicDriver() async { await updateVirtualMicDriver(install: true) }
    public func uninstallVirtualMicDriver() async { await updateVirtualMicDriver(install: false) }

    private func updateVirtualMicDriver(install: Bool) async {
        guard !isUpdatingMicDriver else { return }
        isUpdatingMicDriver = true; micDriverActionError = nil
        if isMicEnabled || virtualMicBridge.isEnabled { virtualMicBridge.disable(); isMicEnabled = false }
        defer { isUpdatingMicDriver = false }
        let tag = install ? "driverInstall" : "driverUninstall"
        do {
            try await Task.detached(priority: .userInitiated) {
                if install { try VirtualMicBridge.installBundledDriver() } else { try VirtualMicBridge.uninstallSystemDriver() }
            }.value
            for attempt in 0..<15 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(200)) }
                if virtualMicBridge.isDriverInstalled == install { break }
            }
            refreshMicDriverStatus()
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
                diagnosticLog.recordMilestone("mic", "\(tag)Failed reason=\(Self.sanitizedMicDriverErrorSummary(error))")
                micDriverActionError = install
                    ? HostLanguage.text("安装虚拟麦克风失败，请重试", "Failed to install virtual microphone driver")
                    : HostLanguage.text("卸载虚拟麦克风失败，请重试", "Failed to uninstall virtual microphone driver")
            }
            refreshMicDriverStatus()
        }
    }

    private nonisolated static func sanitizedMicDriverErrorSummary(_ error: Error) -> String {
        switch error {
        case VirtualMicError.bundledDriverMissing: return "bundledDriverMissing"
        case VirtualMicError.installFailed(let msg):
            if let r = msg.range(of: #"\(-?\d+\)"#, options: .regularExpression) { return "osascript\(msg[r])" }
            return msg.contains("osascript exit ") ? String(msg.prefix(32)) : "osascriptFailed"
        default: return "error"
        }
    }

    // MARK: - System Observers, Input Focus Probe & Recovery

    public nonisolated static func isScreenLocked() -> Bool {
        ((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    private func startSystemObservers() {
        stopSystemObservers()
        guard !isMockMode else { return }
        lastBroadcastScreenLocked = Self.isScreenLocked()
        func reg(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor (RemoteEngine) -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in if let self { body(self) } }
            }
            systemObservers.add(center: center, token: token)
        }
        reg(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) { $0.handleScreenLockStateChanged(locked: true) }
        reg(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")) { $0.handleScreenLockStateChanged(locked: false) }
        reg(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { e in Task { @MainActor in await e.handleSystemDidWake() } }
        reg(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { $0.scheduleVirtualDisplayMirrorHealthCheck() }
    }

    private func stopSystemObservers() {
        mirrorHealthCheckTask?.cancel(); mirrorHealthCheckTask = nil
        systemObservers.removeAll(); lastBroadcastScreenLocked = nil
    }

    private nonisolated func makeInputFocusProbeCallbacks(for session: any ClientSession)
        -> (shouldContinue: @Sendable () -> Bool, onEmit: @Sendable (InputFocusMessage) -> Void) {
        let mockMode = isMockMode
        return (
            { [weak self, weak session] in
                guard let self, let session, self.trackerLock.withLock({ $0?.session.id == session.id }) else { return false }
                return mockMode || !Self.isScreenLocked()
            },
            { [weak self, weak session] msg in if let self, let session { self.sendEncodable(msg, to: session) } }
        )
    }

    private func startInputFocusPollingIfNeeded() {
        stopInputFocusPolling()
        inputFocusPollTask = startRepeatingTask(intervalNs: 750_000_000) { eng in
            guard eng.isRunning, let session = eng.server.activeSession else { return true }
            if !eng.isMockMode && Self.isScreenLocked() { return true }
            let cb = eng.makeInputFocusProbeCallbacks(for: session)
            eng.inputFocusProbe.runPollProbe(shouldContinue: cb.shouldContinue, onEmit: cb.onEmit)
            return true
        }
    }

    private func stopInputFocusPolling() {
        inputFocusPollTask?.cancel(); inputFocusPollTask = nil
        inputFocusProbe.reset(); lastLeftMouseDownNormLock.withLock { $0 = nil }
    }

    private nonisolated func scheduleClickInputFocusProbe(atX x: Double, y: Double, session: any ClientSession) {
        if !isMockMode && Self.isScreenLocked() { return }
        let bounds = (inputHandler as? InputInjector)?.targetBounds
            ?? captureSource.latestFrame()?.logicalBounds ?? JustRemoteProtocol.fallbackDisplayBounds
        let cb = makeInputFocusProbeCallbacks(for: session)
        inputFocusProbe.scheduleClickProbe(delayMs: 90, clickPoint: InputInjector.mapNormalizedToGlobal(nx: x, ny: y, bounds: bounds),
                                           shouldContinue: cb.shouldContinue, onEmit: cb.onEmit)
    }

    private func handleScreenLockStateChanged(locked: Bool) {
        guard isRunning, lastBroadcastScreenLocked != locked else { return }
        lastBroadcastScreenLocked = locked
        if let text = encodeJSONString(ScreenLockStateMessage(locked: locked)) { server.broadcastText(text) }
    }

    private func scheduleVirtualDisplayMirrorHealthCheck() {
        guard isRunning, !connectedClients.isEmpty, isVirtualDisplayActive, !isApplyingVirtualDisplay else { return }
        let vdGen = virtualDisplayGeneration
        mirrorHealthCheckTask?.cancel()
        mirrorHealthCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, self.isActiveContext(vdGen: vdGen),
                  self.isVirtualDisplayActive, !self.isApplyingVirtualDisplay,
                  !self.virtualDisplayManager.isMirrorConfirmed else { return }
            if let phys = VirtualDisplayManager.resolvePhysicalDisplayID(preferred: self.virtualDisplayManager.mirroredPhysicalDisplayID),
               self.virtualDisplayManager.attachMirrorAndPinHiDPIMode(physicalDisplayID: phys, requireHiDPI: false),
               self.virtualDisplayManager.isMirrorConfirmed { return }
            await self.teardownVirtualDisplayAndRestorePhysicalDisplay(fallbackDisplayID: nil, expectedVDGen: vdGen)
        }
    }

    private func handleSystemDidWake() async {
        guard isRunning else { return }
        if !server.isRunning { scheduleListenerRecovery(reason: "macOS wake") }
        else if quicServer.discoveryInfo == nil { scheduleQUICRecovery(reason: "macOS wake") }
        await refreshNetwork()
        handleScreenLockStateChanged(locked: Self.isScreenLocked())
    }

    private func scheduleRecovery(
        maxAttempts: Int,
        baseDelayMs: Int = 300,
        shouldContinue: @escaping @MainActor (RemoteEngine) -> Bool,
        attempt: @escaping @MainActor (RemoteEngine) async -> Bool,
        clearSlot: @escaping @MainActor (RemoteEngine) -> Void
    ) -> Task<Void, Never> {
        let gen = lifecycleGeneration
        return Task { @MainActor [weak self] in
            defer { if let self { clearSlot(self) } }
            for idx in 0..<maxAttempts {
                guard !Task.isCancelled, let self, self.isRunning, self.lifecycleGeneration == gen, shouldContinue(self) else { return }
                let delayMs = min(5_000, baseDelayMs * (1 << idx))
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, self.isRunning, self.lifecycleGeneration == gen, shouldContinue(self) else { return }
                if await attempt(self) { return }
            }
        }
    }

    private func scheduleQUICRecovery(reason: String) {
        guard isRunning, server.isRunning, quicRecoveryTask == nil else { return }
        diagnosticLog.recordMilestone("quic", "recover reason=\(reason)")
        quicRecoveryTask = scheduleRecovery(
            maxAttempts: 3,
            shouldContinue: { $0.server.isRunning && $0.quicServer.discoveryInfo == nil },
            attempt: { eng in
                guard let info = try? await eng.quicServer.start(preferredPort: eng.port) else { return false }
                eng.activeQUICPort = info.port
                eng.diagnosticLog.recordMilestone("quic", "recovered port=\(info.port)")
                return true
            },
            clearSlot: { $0.quicRecoveryTask = nil }
        )
    }

    private func scheduleListenerRecovery(reason: String) {
        guard isRunning, listenerRecoveryTask == nil else { return }
        listenerRecoveryTask = scheduleRecovery(
            maxAttempts: 4,
            shouldContinue: { !$0.server.isRunning },
            attempt: { eng in
                do {
                    let p = try await eng.server.start()
                    eng.port = p
                    _ = try? await eng.quicServer.start(preferredPort: p)
                    eng.lastError = nil
                    await eng.refreshNetwork()
                    return true
                } catch { eng.lastError = error.localizedDescription; return false }
            },
            clearSlot: { $0.listenerRecoveryTask = nil }
        )
    }

    public nonisolated static func readMacSystemTrackpadPreferences() -> (naturalScroll: Bool, threeFingerDrag: Bool) {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let natural = (CFPreferencesCopyAppValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication) as? Bool)
            ?? (UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["com.apple.swipescrolldirection"] as? Bool)
            ?? true
        let domains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"] as [CFString]
        let drag = domains.contains { d in
            CFPreferencesAppSynchronize(d)
            return (CFPreferencesCopyAppValue("TrackpadThreeFingerDrag" as CFString, d) as? Bool) ?? false
        }
        return (natural, drag)
    }

    private func resolvePeerTailscaleRelay(remoteIP: String?) -> (relay: String, region: String) {
        let base: (String, String) = {
            if network.tailscaleStatus.running {
                switch network.tailscaleStatus.relayState {
                case .direct: return ("direct", "")
                case .derp: return ("derp", network.tailscaleStatus.homeDERP ?? "")
                case .unknown: return ("unknown", network.tailscaleStatus.homeDERP ?? "")
                }
            }
            return (network.tailscaleIP != nil ? "unknown" : "unavailable", "")
        }()
        if let remoteIP, !remoteIP.isEmpty,
           let peer = network.tailscaleStatus.peerRelays[NetworkDiscovery.normalizeIPAddress(remoteIP)] {
            return peer.isDirect ? ("direct", "") : ("derp", peer.relay ?? base.1)
        }
        return base
    }

    private func makeHelloJSONData(transport: String, remoteIP: String? = nil, wireProtocol: String? = nil) -> Data {
        let peerRelay = resolvePeerTailscaleRelay(remoteIP: remoteIP)
        let sysPrefs = Self.readMacSystemTrackpadPreferences()
        let perms = isMockMode ? PermissionsSnapshot(screenRecording: true, accessibility: true) : permissions
        let payload = HelloPayload(
            protocolVersion: JustRemoteProtocol.version, hostName: network.hostName,
            lanUrl: network.lanURLString, bonjourUrl: network.bonjourURLString, tsUrl: network.tailscaleURLString,
            macAddress: network.lanMACAddress,
            tailscaleIP: network.tailscaleIP ?? (network.tailscaleStatus.running ? network.tailscaleStatus.selfIPv4 : nil),
            tailscaleRelay: peerRelay.relay, tailscaleRelayRegion: peerRelay.region,
            transport: transport, mockMode: isMockMode, displays: displays, windows: windows, activeTarget: activeTarget,
            qualityMode: qualityMode, permissions: perms, capabilities: ServerCapabilities(),
            keepAwake: isKeepAwakeEnabled && (isSleepPreventionActive || connectedClients.isEmpty),
            audioEnabled: isAudioEnabled, privacyModeEnabled: isPrivacyModeEnabled,
            macNaturalScroll: sysPrefs.naturalScroll, macThreeFingerDrag: sysPrefs.threeFingerDrag,
            screenLocked: isMockMode ? false : Self.isScreenLocked(), wireProtocol: wireProtocol,
            autoLockOnDisconnect: isAutoLockOnDisconnectEnabled,
            micDriverInstalled: isMicDriverInstalled, micEnabled: isMicEnabled
        )
        return (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
    }

    // MARK: - Frame Streaming & Viewport Crisp-Up Pipeline

    nonisolated private func handleCapturedAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let tracker = trackerLock.withLock({ $0 }) else { return }
        let packets = audioEncoder.encode(sampleBuffer: sampleBuffer)
        guard !packets.isEmpty else { return }
        let tsMs = UInt64(Date().timeIntervalSince1970 * 1000)
        for adts in packets {
            let fid = audioFrameCounter.withLock { $0 = $0 &+ 1 == 0 ? 1 : $0 &+ 1; return $0 }
            tracker.session.sendBinary(AudioEncoder.packAudioFrame(adtsData: adts, frameId: fid, timestampMs: tsMs), priority: .audio)
        }
    }

    nonisolated private func handleCapturedFrame(_ frame: CapturedFrame) {
        if frame.logicalBounds.width > 0 && frame.logicalBounds.height > 0 { inputHandler.updateTargetBounds(frame.logicalBounds) }
        if let tracker = trackerLock.withLock({ $0 }) { sendDynamicFrame(frame, to: tracker) }
    }

    nonisolated private func syncWindowBoundsIfNeeded(throttled: Bool) {
        let target = activeTargetLock.withLock { $0 }
        guard target.type == .window else { return }
        if throttled {
            let ok = lastBoundsSyncLock.withLock { last -> Bool in
                let now = Date(); guard now.timeIntervalSince(last) >= 0.12 else { return false }; last = now; return true
            }
            guard ok else { return }
        }
        if let bounds = captureSource.syncLiveBounds(for: target) { inputHandler.updateTargetBounds(bounds) }
    }

    nonisolated private func sendDynamicFrame(_ frame: CapturedFrame, to tracker: ClientStreamTracker,
                                              catchUpRect: CGRect? = nil, replaySkipped: ClientStreamTracker.SkippedFrameState? = nil) {
        let viewport = tracker.viewport
        let srcDirty: [CGRect] = switch replaySkipped ?? .none {
        case .none: frame.dirtyRects
        case .fullFrame: []
        case .rects(let r): [r]
        }
        var clippedDirty: [CGRect]?
        if catchUpRect == nil && !tracker.isPiPModeActive && tracker.hasActiveCrispScreen && !tracker.hasPendingForceKeyframe {
            clippedDirty = ImageIOFrameEncoder.clipDirtyRectsToViewport(srcDirty, viewport: viewport, displayW: frame.nativeWidth, displayH: frame.nativeHeight)
            if let c = clippedDirty, c.isEmpty { return }
        }

        let caps = tracker.capabilities
        let microSize: CGSize? = (!tracker.isPiPModeActive && caps.webcodecs && caps.dirtyRects && tracker.hasActiveCrispScreen
            && !tracker.hasPendingForceKeyframe && frame.nativeWidth > 0 && frame.nativeHeight > 0)
            ? CGSize(width: frame.nativeWidth, height: frame.nativeHeight) : nil
        let pad: CGFloat = catchUpRect == nil ? 2 : 0
        let baseDirty = catchUpRect.map { [$0] } ?? clippedDirty ?? srcDirty
        guard let reserved = tracker.reserveDynamicFrameWithSkipped(dirtyRects: baseDirty, microDirtyDisplaySize: microSize, microDirtyPadding: pad) else {
            if !tracker.hasActiveCrispScreen { scheduleAdaptiveCrispTile(for: tracker) }
            return
        }
        let frameId = reserved.frameId
        let mergedDirty: [CGRect] = switch reserved.priorSkipped {
        case .none: baseDirty
        case .fullFrame: []
        case .rects(let r): baseDirty.isEmpty ? [] : baseDirty + [r]
        }
        let quality = tracker.qualityMode
        let profile = tracker.currentEncodingProfile(quality: quality)
        let encoder = frameEncoder

        encodeQueue.async { [weak self, weak tracker] in
            guard let self, let tracker else { return }

            // Path 0: Zero-Blur Micro-Dirty Lossless Patch
            if !tracker.isPiPModeActive && caps.webcodecs && caps.dirtyRects && tracker.hasActiveCrispScreen && !tracker.hasPendingForceKeyframe,
               let microDirty = ImageIOFrameEncoder.unionMicroDirtyRect(mergedDirty, displayW: frame.nativeWidth, displayH: frame.nativeHeight, maxAreaRatio: 0.15, padding: pad) {
                if tracker.session.hasPendingCrisp {
                    if tracker.deferMicroDirtyPatch(frameId: frameId, dirtyRects: mergedDirty) && !tracker.session.hasPendingCrisp {
                        self.scheduleAdaptiveCrispTile(for: tracker)
                    }
                    return
                }
                let t0 = CFAbsoluteTimeGetCurrent()
                let maxBytes = viewport.isZoomed ? max(profile.microPatchMaxBytes, 320_000) : profile.microPatchMaxBytes
                if let packet = encoder.encodeLosslessDirtyRectPatch(frame: frame, frameId: frameId, dirtyRect: microDirty,
                                                                     maxBytes: maxBytes, preferQOILZFSE: caps.crispQoiLzfse),
                   !tracker.isPiPModeActive {
                    let encodeMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    tracker.markDynamicDispatchTime(frameId: frameId)
                    let out = tracker.session.sendBinaryWithOutcome(packet, priority: .crispPatch)
                    if !out.accepted {
                        if tracker.deferMicroDirtyPatch(frameId: frameId, dirtyRects: mergedDirty) && !tracker.session.hasPendingCrisp {
                            self.scheduleAdaptiveCrispTile(for: tracker)
                        }
                        return
                    }
                    if let recoveryToken = tracker.recordMicroDirtyPatchSent(
                        frameId: frameId, bytes: packet.count, accepted: out.accepted, dirtyRect: microDirty,
                        queuedInPendingCrisp: out.queuedInPendingCrisp, overwrotePendingCrisp: out.overwrotePendingCrisp, encodeMs: encodeMs
                    ) {
                        let ms = Self.resolvedCrispSettleDelayMs(isFirstFrame: false, rttMs: tracker.currentRTTMs, quality: quality)
                        self.diagnosticLog.record("crisp", "overwrotePendingCrisp recoveryMs=\(ms)")
                        self.scheduleCrispTile(for: tracker, delayMs: ms, expectedToken: recoveryToken)
                    }
                    return
                }
            }

            if catchUpRect != nil {
                _ = tracker.recordDynamicSent(frameId: frameId, bytes: 0, accepted: false, codec: tracker.activeCodec, encodeMs: nil)
                self.scheduleCrispTile(for: tracker, delayMs: 60)
                return
            }

            // Path 1: VideoToolbox Hardware HEVC / H.264
            guard let pixelBuffer = frame.pixelBuffer else {
                _ = tracker.recordDynamicSent(frameId: frameId, bytes: 0, accepted: false, codec: "videotoolbox", encodeMs: nil)
                self.scheduleAdaptiveCrispTile(for: tracker)
                return
            }
            let opts = tracker.takeVideoFrameOptions()
            let preferredCodec = Self.resolvedVideoCodec(
                for: caps, bitrateBps: profile.bitrateBps,
                forceStandardHEVCFallback: tracker.isStandardHEVCFallbackActive,
                forceH264Fallback: tracker.isH264FallbackActive, currentCodec: tracker.lastEncodedVideoCodec
            )
            let vt = tracker.getOrCreateVideoEncoder()
            let longEdge = Self.resolvedVideoMaxLongEdge(sourceLongEdge: max(frame.nativeWidth, frame.nativeHeight), viewport: viewport, profile: profile)
            guard let unit = vt.encode(pixelBuffer: pixelBuffer, preferredCodec: preferredCodec, maxLongEdge: longEdge,
                                       bitrateBps: profile.bitrateBps, quality: profile.videoQuality,
                                       forceKeyframe: opts.forceKeyframe, paced: opts.paced) else {
                let fallback = tracker.recordEncodeFailure(currentCodec: preferredCodec)
                if fallback != nil { vt.reset() }
                self.diagnosticLog.recordMilestone("video", "encodeFailed codec=\(preferredCodec.statsCodecName)\(fallback.map { " fallback=\($0.rawValue)" } ?? "")")
                tracker.forceKeyframeAfterDrop()
                _ = tracker.recordDynamicSent(frameId: frameId, bytes: 0, accepted: false, codec: preferredCodec.statsCodecName, encodeMs: nil)
                self.scheduleAdaptiveCrispTile(for: tracker)
                return
            }
            tracker.recordEncodeSuccess(bitrateBps: profile.bitrateBps)
            let packet = ImageIOFrameEncoder.packVideoFrame(unit: unit, frameId: frameId, displayW: frame.nativeWidth, displayH: frame.nativeHeight, timestampMs: frame.timestampMs)
            tracker.markDynamicDispatchTime(frameId: frameId, videoBytes: packet.count)
            let accepted = tracker.session.sendBinary(packet, priority: .video)
            let discardedPendingCrisp: Bool
            if accepted {
                discardedPendingCrisp = tracker.session.discardPendingCrisp()
                if unit.isKeyframe { tracker.markKeyframeDelivered() }
            } else {
                discardedPendingCrisp = false
                tracker.forceKeyframeAfterDrop()
            }
            let isFirst = !tracker.hasSentInitialBaseFrame
            let token = tracker.recordDynamicSent(frameId: frameId, bytes: packet.count, accepted: accepted,
                                                  codec: unit.codec.statsCodecName, encodeMs: unit.encodeMs,
                                                  videoCodec: unit.codec, discardedPendingCrisp: discardedPendingCrisp)
            if !accepted { self.scheduleAdaptiveCrispTile(for: tracker) }
            else if !tracker.isPiPModeActive { self.scheduleAdaptiveCrispTile(for: tracker, isFirstFrame: isFirst, expectedToken: token) }
        }
    }

    private nonisolated func scheduleAdaptiveCrispTile(for tracker: ClientStreamTracker, isFirstFrame: Bool = false, expectedToken: UInt64? = nil) {
        let ms = Self.resolvedCrispSettleDelayMs(isFirstFrame: isFirstFrame, rttMs: tracker.currentRTTMs, quality: tracker.qualityMode)
        scheduleCrispTile(for: tracker, delayMs: ms, expectedToken: expectedToken)
    }

    public nonisolated static func resolvedCrispSettleDelayMs(isFirstFrame: Bool, rttMs: Double?, quality: QualityMode) -> Int {
        if isFirstFrame { return 60 }
        let rtt = (rttMs?.isFinite == true && (rttMs ?? -1) >= 0) ? (rttMs ?? 35.0) : 35.0
        let base = min(160, max(60, Int((60.0 + rtt * 1.2).rounded())))
        return quality == .crisp ? max(55, base - 20) : base
    }

    public nonisolated static func fileFetchChunkPacingNs(rttMs: Double?, queueSaturated: Bool) -> UInt64 {
        QUICFraming.fileChunkPacingNanoseconds(rttMs: rttMs, queueSaturated: queueSaturated)
    }

    public nonisolated static func preferredVideoCodec(for caps: ClientHelloCapabilities) -> HardwareVideoCodec {
        if caps.hevc444 && HardwareVideoEncoder.supportsHardwareHEVC444 { return .hevc444 }
        if caps.hevc42210 && HardwareVideoEncoder.supportsHardwareHEVC42210 { return .hevc422 }
        return caps.hevc ? .hevc : .h264
    }

    public nonisolated static func resolvedVideoCodec(for caps: ClientHelloCapabilities, bitrateBps: Int,
                                                      forceStandardHEVCFallback: Bool, forceH264Fallback: Bool = false,
                                                      currentCodec: HardwareVideoCodec? = nil) -> HardwareVideoCodec {
        if forceH264Fallback { return .h264 }
        let preferred = preferredVideoCodec(for: caps)
        if (preferred == .hevc444 || preferred == .hevc422),
           (forceStandardHEVCFallback || bitrateBps < 2_500_000 || (currentCodec == .hevc && bitrateBps < 4_000_000)) {
            return .hevc
        }
        return preferred
    }

    public nonisolated static func maxInFlightDynamic(forRTTMs rttMs: Double?) -> Int {
        guard let rtt = rttMs, rtt.isFinite, rtt >= 0 else { return 4 }
        return min(8, max(4, Int(ceil(60.0 * rtt / 1000.0)) + 2))
    }

    public nonisolated static func inFlightDynamicExpirySeconds(forRTTMs rttMs: Double?) -> TimeInterval {
        let rttSec = (rttMs?.isFinite == true && (rttMs ?? 0) > 0) ? (rttMs! / 1000.0) : 0.0
        return min(6.0, max(1.5, rttSec * 3.0))
    }

    public nonisolated static func resolvedVideoMaxLongEdge(sourceLongEdge: Int, viewport: ViewportRect,
                                                            profile: AdaptiveLinkController.EncodingProfile) -> Int {
        guard !viewport.isZoomed, let cssW = viewport.cssW, cssW > 0, let cssH = viewport.cssH, cssH > 0, let dpr = viewport.dpr, dpr > 0 else {
            return profile.videoMaxLongEdge
        }
        let clientPx = Int(ceil(max(cssW, cssH) * max(dpr, 1.0)))
        guard sourceLongEdge > Int(ceil(Double(clientPx) * 1.35)) else { return profile.videoMaxLongEdge }
        return min(profile.videoMaxLongEdge, max(2880, Int(ceil(Double(clientPx) * 1.25))))
    }

    public nonisolated static func resolvedCrispLimits(viewport: ViewportRect, profile: AdaptiveLinkController.EncodingProfile)
        -> (maxLongEdge: Int, pngBudget: Int) {
        (viewport.isZoomed ? max(profile.crispMaxLongEdge, 3840) : profile.crispMaxLongEdge, profile.crispPNGBudget)
    }

    nonisolated private func scheduleInputCrispSettle(for tracker: ClientStreamTracker?, noteCaptureInput: Bool = true) {
        if noteCaptureInput { captureSource.noteUserInput() }
        guard let tracker, !tracker.isPiPModeActive else { return }
        let baseMs = Self.resolvedCrispSettleDelayMs(isFirstFrame: false, rttMs: tracker.currentRTTMs, quality: tracker.qualityMode)
        scheduleCrispTile(for: tracker, delayMs: tracker.recordInputCrispDelayMs(baseDelayMs: baseMs), forced: true)
    }

    nonisolated private func scheduleCrispTile(for tracker: ClientStreamTracker, delayMs: Int, expectedToken: UInt64? = nil, forced: Bool = false) {
        guard !tracker.isPiPModeActive else { return }
        if forced { tracker.markForcedCrispPending() }
        let effectiveForced = forced || tracker.hasPendingForcedCrisp
        let token = expectedToken ?? tracker.bumpCrispToken()
        tracker.scheduleCrisp(token: token, delayMs: delayMs) { [weak self, weak tracker] in
            guard let self, let tracker, !tracker.isPiPModeActive, tracker.shouldEmitCrisp(forToken: token) else { return }
            let frameId = tracker.beginCrispSnapshot()
            guard let latest = self.captureSource.latestFrame() else { return }
            let viewport = tracker.viewport, profile = tracker.currentEncodingProfile()
            let limits = Self.resolvedCrispLimits(viewport: viewport, profile: profile)
            let t0 = CFAbsoluteTimeGetCurrent()
            guard let packet = self.frameEncoder.encodeViewportCrisp(
                frame: latest, frameId: frameId, viewport: viewport, maxLongEdge: limits.maxLongEdge,
                minLongEdge: profile.videoMaxLongEdge, pngByteBudget: limits.pngBudget,
                jpegFallbackQuality: profile.crispJPEGQuality, forced: effectiveForced, preferQOILZFSE: tracker.capabilities.crispQoiLzfse
            ) else {
                self.diagnosticLog.recordMilestone("crisp", "encodeFailed forced=\(forced)")
                return
            }
            let crispMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            if packet.count > 4 && packet[4] == BinaryFrameEncoding.jpeg.rawValue {
                self.diagnosticLog.record("crisp", "jpegFallback bytes=\(packet.count) ms=\(Int(crispMs.rounded()))")
            }
            self.encodeQueue.async {
                guard !tracker.isPiPModeActive, tracker.shouldEmitCrisp(forToken: token) else { return }
                tracker.registerCrispInFlight(frameId: frameId, bytes: packet.count)
                let out = tracker.session.sendBinaryWithOutcome(packet, priority: .crisp)
                if out.overwrotePendingCrisp { self.diagnosticLog.record("crisp", "tileOverwrotePending bytes=\(packet.count)") }
                if out.accepted {
                    if let changed = tracker.recordCrispSent(frameId: frameId, bytes: packet.count, crispMs: crispMs, token: token,
                                                             queuedInPendingCrisp: out.queuedInPendingCrisp, overwrotePendingCrisp: out.overwrotePendingCrisp),
                       let current = self.captureSource.latestFrame() {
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
        let m = tracker.sampleStats()
        let peerRelay = resolvePeerTailscaleRelay(remoteIP: tracker.session.remoteIP)
        sendEncodable(StatsMessage(
            fps: m.fps, rttMs: m.rttMs, bitrateKbps: m.bitrateKbps, targetBitrateKbps: m.targetBitrateKbps,
            lastFrameBytes: m.lastFrameBytes,
            lastCrispBytes: m.lastCrispBytes, droppedFrames: m.droppedFrames, transport: m.transport,
            tailscaleRelay: peerRelay.relay, qualityMode: m.qualityMode, keepAwake: isSleepPreventionActive,
            codec: m.codec, encodeMs: m.encodeMs, crispMs: m.crispMs, wireProtocol: tracker.session.wireProtocol
        ), to: tracker.session)
        lastEncodeMs = m.encodeMs
        syncConnectedClientsList()
    }

    // MARK: - Incoming Control & Uplink Binary Dispatch

    private nonisolated func activeTracker(for session: any ClientSession) -> ClientStreamTracker? {
        trackerLock.withLock { $0?.session.id == session.id ? $0 : nil }
    }

    private nonisolated func handleIncomingBinary(session: any ClientSession, data: Data) {
        guard activeTracker(for: session) != nil, virtualMicBridge.isEnabled,
              let decoded = try? FrameCodec.unpack(data),
              decoded.header.frameType == .micAudio, decoded.header.encoding == .pcmS16LE else { return }
        virtualMicBridge.enqueuePCMS16LE(decoded.payload)
    }

    private nonisolated func updateCursor(x: Double, y: Double, throttledSync: Bool, updateMock: Bool = true,
                                          pushMockCursorTo tracker: ClientStreamTracker? = nil) {
        lastCursorNormLock.withLock { $0 = CGPoint(x: x, y: y) }
        syncWindowBoundsIfNeeded(throttled: throttledSync)
        if updateMock, let mock = captureSource as? MockCaptureProvider {
            mock.updateMockCursor(nx: x, ny: y)
            if let tracker, tracker.capabilities.decoupledCursor {
                let msg = CursorUpdateMessage(x: x, y: y, shape: mock.mockCursorShape(at: x, ny: y), visible: true)
                if tracker.shouldSendCursor(msg) { sendEncodable(msg, to: tracker.session) }
            }
        }
    }

    private nonisolated func scheduleOverlayDismissOnClick(session: any ClientSession) {
        if focusOverlayLock.withLock({ $0.showingOverlay }) {
            Task { @MainActor [weak self] in self?.scheduleFocusOverlayDismissCheck(delayMs: 550, preferPreOverlayWindow: false, session: session) }
        }
    }

    private nonisolated func applyClientCapabilities(_ caps: ClientHelloCapabilities, to tracker: ClientStreamTracker) {
        tracker.applyClientCapabilities(caps)
        diagnosticLog.recordMilestone("caps", "hevc=\(caps.hevc) hevc444=\(caps.hevc444) hevc42210=\(caps.hevc42210) qoi=\(caps.crispQoiLzfse) dirty=\(caps.dirtyRects) pref=\(Self.preferredVideoCodec(for: caps).statsCodecName)")
        Task { @MainActor [weak self] in await self?.updateStreamCursorAndEngineSummary(); self?.pollAndPushSystemCursorIfNeeded() }
        if let latest = captureSource.latestFrame() { sendDynamicFrame(latest, to: tracker) }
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
                applyClientCapabilities(caps, to: tracker)
            } else {
                earlyClientStateLock.withLock {
                    var entry = $0[session.id] ?? (nil, nil)
                    entry.caps = caps
                    $0[session.id] = entry
                }
                if let liveTracker = activeTracker(for: session),
                   let early = earlyClientStateLock.withLock({ $0.removeValue(forKey: session.id) }) {
                    if let c = early.caps { applyClientCapabilities(c, to: liveTracker) }
                    if let v = early.viewport { scheduleAdaptiveCrispTile(for: liveTracker, expectedToken: liveTracker.setViewport(v)) }
                }
            }

        case .ack(let frameId, _, _, _, let recvTimeUs):
            if let tracker, let skipped = tracker.handleAck(frameId: frameId, recvTimeUs: recvTimeUs), let latest = captureSource.latestFrame() {
                sendDynamicFrame(latest, to: tracker, replaySkipped: skipped)
            }

        case .ping(let ts):
            sendEncodable(PongMessage(ts: ts), to: session)

        case .viewport(let rect):
            if let tracker {
                scheduleAdaptiveCrispTile(for: tracker, expectedToken: tracker.setViewport(rect))
            } else {
                earlyClientStateLock.withLock {
                    var entry = $0[session.id] ?? (nil, nil)
                    entry.viewport = rect
                    $0[session.id] = entry
                }
                if let liveTracker = activeTracker(for: session),
                   let early = earlyClientStateLock.withLock({ $0.removeValue(forKey: session.id) }) {
                    if let c = early.caps { applyClientCapabilities(c, to: liveTracker) }
                    if let v = early.viewport { scheduleAdaptiveCrispTile(for: liveTracker, expectedToken: liveTracker.setViewport(v)) }
                }
            }

        case .mouseMove(let x, let y):
            updateCursor(x: x, y: y, throttledSync: true, pushMockCursorTo: tracker)
            inputHandler.moveMouse(nx: x, ny: y, dx: nil, dy: nil)

        case .mouseDown(let x, let y, let button):
            if button == .left { lastLeftMouseDownNormLock.withLock { $0 = CGPoint(x: x, y: y) } }
            updateCursor(x: x, y: y, throttledSync: false)
            inputHandler.mouseDown(button: button, nx: x, ny: y)

        case .mouseUp(let x, let y, let button):
            let isNonDragLeft: Bool = button == .left && (lastLeftMouseDownNormLock.withLock { let p = $0; $0 = nil; return p }
                .map { hypot(x - Double($0.x), y - Double($0.y)) <= 0.015 } ?? false)
            updateCursor(x: x, y: y, throttledSync: false, updateMock: false)
            captureSource.noteUserInput()
            inputHandler.mouseUp(button: button, nx: x, ny: y)
            if isNonDragLeft { scheduleClickInputFocusProbe(atX: x, y: y, session: session) }
            scheduleOverlayDismissOnClick(session: session)

        case .click(let x, let y, let button, let clickCount):
            updateCursor(x: x, y: y, throttledSync: false)
            captureSource.noteUserInput()
            inputHandler.click(button: button, nx: x, ny: y, clickCount: clickCount)
            if button == .left { scheduleClickInputFocusProbe(atX: x, y: y, session: session) }
            scheduleOverlayDismissOnClick(session: session)

        case .rightClick(let x, let y):
            updateCursor(x: x, y: y, throttledSync: false)
            inputHandler.click(button: .right, nx: x, ny: y, clickCount: 1)

        case .scroll(let x, let y, let dx, let dy, let phase, let momentumPhase):
            updateCursor(x: x, y: y, throttledSync: true, updateMock: false)
            inputHandler.scroll(dx: dx, dy: dy, nx: x, ny: y, phase: phase, momentumPhase: momentumPhase)

        case .keyDown(let key, let code, let modifiers):
            if let resolved = code ?? key {
                captureSource.noteUserInput()
                dispatchKeyInFocusMode(resolved: resolved, modifiers: KeyModifiers.from(names: modifiers), isCombo: false, session: session)
            }

        case .keyUp(let key, let code, let modifiers):
            if let resolved = code ?? key { inputHandler.keyUp(code: resolved, modifiers: KeyModifiers.from(names: modifiers)) }

        case .keyCombo(let key, let code, let modifiers):
            if let resolved = code ?? key {
                captureSource.noteUserInput()
                dispatchKeyInFocusMode(resolved: resolved, modifiers: KeyModifiers.from(names: modifiers), isCombo: true, session: session)
            }

        case .promptInject(let promptText, let submit, let deleteCount):
            guard isMockMode || AXIsProcessTrusted() else {
                sendEncodable(ErrorMessage(code: "permission_denied", message: HostNotice.keyboardPermission.rawValue), to: session)
                sendEncodable(PromptAckMessage(ok: false, length: promptText.count, submitted: false), to: session)
                return
            }
            captureSource.noteUserInput()
            inputHandler.injectPrompt(text: promptText, submit: submit, deleteCount: deleteCount) { [weak self, weak tracker] in
                self?.scheduleInputCrispSettle(for: tracker)
            }
            if !promptText.isEmpty, let mock = captureSource as? MockCaptureProvider { mock.recordMockPrompt(promptText) }
            if submit { sendEncodable(PromptAckMessage(ok: true, length: promptText.count, submitted: true), to: session) }

        case .typePassword(let password, let submit):
            guard isMockMode || AXIsProcessTrusted() else {
                sendEncodable(ErrorMessage(code: "permission_denied", message: HostNotice.passwordPermission.rawValue), to: session)
                return
            }
            inputHandler.typePassword(password, submit: submit)

        case .selectTarget(let target):
            Task { @MainActor [weak self] in
                guard let self else { return }
                do { try await self.performTargetSwitch(target) }
                catch { self.sendEncodable(ErrorMessage(code: "target_not_found", message: HostNotice.targetNotFound.rawValue), to: session) }
            }

        case .setQuality(let mode):
            if let tracker { scheduleCrispTile(for: tracker, delayMs: 60, expectedToken: tracker.setQualityMode(mode), forced: true) }
            Task { @MainActor [weak self] in self?.qualityMode = mode }

        case .requestCrisp(let vp):
            if let tracker { scheduleCrispTile(for: tracker, delayMs: 0, expectedToken: vp.map { tracker.setViewport($0) }, forced: true) }

        case .clipboardSet(let text, let paste):
            Task { @MainActor [weak self] in
                guard let self else { return }
                let canPaste = paste && (self.isMockMode || AXIsProcessTrusted())
                if canPaste { self.captureSource.noteUserInput() }
                await self.inputHandler.writeClipboard(text, paste: canPaste)
                if canPaste { self.scheduleInputCrispSettle(for: tracker) }
                self.sendEncodable(ClipboardAckMessage(ok: true, length: text.count), to: session)
            }

        case .clipboardImageSet(let dataBase64, let paste):
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard dataBase64.utf8.count <= 8_500_000, let png = Data(base64Encoded: dataBase64),
                      !png.isEmpty, png.count <= JustRemoteProtocol.maxClipboardImageBytes else {
                    self.sendEncodable(ClipboardAckMessage(ok: false, length: 0), to: session); return
                }
                let canPaste = paste && (self.isMockMode || AXIsProcessTrusted())
                if canPaste { self.captureSource.noteUserInput() }
                let ok = await self.inputHandler.writeClipboardImage(png, paste: canPaste)
                if ok && canPaste { self.scheduleInputCrispSettle(for: tracker) }
                self.sendEncodable(ClipboardAckMessage(ok: ok, length: ok ? png.count : 0), to: session)
            }

        case .fileDropStart(let id, let fileName, let totalBytes):
            runFileDrop(id: id, session: session) { try fileDropReceiver.start(sessionID: session.id, id: id, fileName: fileName, totalBytes: totalBytes) }
        case .fileDropChunk(let id, let index, let dataBase64):
            runFileDrop(id: id, session: session) { try fileDropReceiver.appendChunk(sessionID: session.id, id: id, index: index, dataBase64: dataBase64) }
        case .fileDropFinish(let id, let revealInFinder, let sha256):
            runFileDrop(id: id, session: session) {
                let saved = try fileDropReceiver.finish(sessionID: session.id, id: id, revealInFinder: revealInFinder, expectedSHA256: sha256)
                sendEncodable(FileDropResultMessage(id: id, ok: true, savedName: saved.savedName, message: ""), to: session)
            }
        case .fileFetchRequest(let id):
            Task { @MainActor [weak self] in self?.handleFileFetchRequest(id: id, session: session) }
        case .action(let name, let params):
            Task { @MainActor [weak self] in await self?.handleHostAction(name: name, params: params, session: session) }
        }
    }

    private nonisolated func runFileDrop(id: String, session: any ClientSession, body: () throws -> Void) {
        do { try body() }
        catch let err as FileDropReceiver.FileDropError { sendEncodable(FileDropResultMessage(id: id, ok: false, message: err.userMessage), to: session) }
        catch { sendEncodable(FileDropResultMessage(id: id, ok: false, message: HostNotice.saveFailed.rawValue), to: session) }
    }

    // MARK: - Host Actions

    private func sendActionResult(
        name: String, ok: Bool, message: String = "", to session: any ClientSession,
        audioEnabled: Bool? = nil, privacyModeEnabled: Bool? = nil, autoLockOnDisconnect: Bool? = nil,
        micDriverInstalled: Bool? = nil, micEnabled: Bool? = nil
    ) {
        sendEncodable(ActionResultMessage(
            name: name, ok: ok, message: message, keepAwake: isSleepPreventionActive,
            audioEnabled: audioEnabled, privacyModeEnabled: privacyModeEnabled,
            autoLockOnDisconnect: autoLockOnDisconnect, micDriverInstalled: micDriverInstalled, micEnabled: micEnabled
        ), to: session)
    }

    private func invokeDockOverlayAction(name: String, dockNotification: String, fallbackCode: String, fallbackModifiers: KeyModifiers, session: any ClientSession) async {
        await handleSystemOverlayAction(name: name, session: session) { [self] in
            if isMockMode || !Self.sendCoreDockNotification(dockNotification) { inputHandler.keyCombo(code: fallbackCode, modifiers: fallbackModifiers) }
        }
    }

    private func performKeyComboAction(name: String, session: any ClientSession, run: () -> Void) {
        guard isMockMode || AXIsProcessTrusted() else {
            sendActionResult(name: name, ok: false, message: HostNotice.accessibilityPermission.rawValue, to: session); return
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
                appSwitcher.activate(id) { [weak self] pid in
                    if let self, self.isWindowFocusModeEnabled { self.scheduleAutoFollowFrontmostWindow(preferredPID: pid) }
                }
            } ?? false
            diagnosticLog.recordMilestone("app", "activate id=\(targetID.map(String.init) ?? "nil") ok=\(ok)")
            sendActionResult(name: name, ok: ok, message: ok ? "" : HostNotice.appSwitchFailed.rawValue, to: session)
            if ok, let targetID, targetID > 0, isWindowFocusModeEnabled { scheduleAutoFollowFrontmostWindow(preferredPID: targetID) }

        case "refreshTargets":
            await refreshTargets(); sendActionResult(name: name, ok: true, to: session)

        case "setKeepAwake":
            setKeepAwakeEnabled(params["enabled"]?.lowercased() != "false")
            sendActionResult(name: name, ok: true, to: session)

        case "missionControl":
            await invokeDockOverlayAction(name: name, dockNotification: "com.apple.expose.awake", fallbackCode: "ArrowUp", fallbackModifiers: [.control], session: session)
        case "appExpose":
            await invokeDockOverlayAction(name: name, dockNotification: "com.apple.expose.front.awake", fallbackCode: "ArrowDown", fallbackModifiers: [.control], session: session)
        case "showDesktop":
            await invokeDockOverlayAction(name: name, dockNotification: "com.apple.showdesktop.awake", fallbackCode: "F11", fallbackModifiers: [], session: session)

        case "launchpad":
            await handleSystemOverlayAction(
                name: name, session: session,
                invoke: { [self] in
                    if !isMockMode, let path = ["/System/Applications/Apps.app", "/System/Applications/Launchpad.app"].first(where: { FileManager.default.fileExists(atPath: $0) }) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: path))
                    } else {
                        inputHandler.keyCombo(code: "Space", modifiers: [.command])
                    }
                },
                dismiss: { [self] in
                    if isMockMode { inputHandler.keyCombo(code: "Space", modifiers: [.command]) }
                    else if AXIsProcessTrusted() { inputHandler.keyCombo(code: "Escape", modifiers: []) }
                }
            )

        case "spaceLeft": performKeyComboAction(name: name, session: session) { inputHandler.keyCombo(code: "ArrowLeft", modifiers: [.control]) }
        case "spaceRight": performKeyComboAction(name: name, session: session) { inputHandler.keyCombo(code: "ArrowRight", modifiers: [.control]) }
        case "zoomIn": performKeyComboAction(name: name, session: session) { inputHandler.keyCombo(code: "Equal", modifiers: [.command]) }
        case "zoomOut": performKeyComboAction(name: name, session: session) { inputHandler.keyCombo(code: "Minus", modifiers: [.command]) }
        case "lockScreen":
            performKeyComboAction(name: name, session: session) {
                if let lockScreenAction { lockScreenAction() } else { inputHandler.keyCombo(code: "KeyQ", modifiers: [.control, .command]) }
            }

        case "setAutoLockOnDisconnect":
            let enabled = params["enabled"]?.lowercased() == "true"
            setAutoLockOnDisconnectEnabled(enabled)
            sendActionResult(name: name, ok: true, to: session, autoLockOnDisconnect: enabled)

        case "setCursorVisible":
            activeTracker(for: session)?.setRequestedCursorVisible(params["visible"]?.lowercased() != "false")
            await updateStreamCursorAndEngineSummary()
            sendActionResult(name: name, ok: true, to: session)

        case "setMic":
            let enabled = params["enabled"]?.lowercased() == "true"
            let switchDefault = params["switchDefault"]?.lowercased() != "false"
            refreshMicDriverStatus(notifyClient: false)
            if enabled {
                guard isMicDriverInstalled else {
                    sendActionResult(name: name, ok: false, message: HostNotice.micDriverNotInstalled.rawValue, to: session, micDriverInstalled: false, micEnabled: false); return
                }
                do {
                    try virtualMicBridge.enable(switchDefaultInput: switchDefault)
                    isMicEnabled = true
                    sendActionResult(name: name, ok: true, to: session, micDriverInstalled: true, micEnabled: true)
                } catch {
                    virtualMicBridge.disable(); isMicEnabled = false
                    sendActionResult(name: name, ok: false, message: HostNotice.micStartFailed.rawValue, to: session, micDriverInstalled: isMicDriverInstalled, micEnabled: false)
                }
            } else {
                virtualMicBridge.disable(); isMicEnabled = false
                sendActionResult(name: name, ok: true, to: session, micDriverInstalled: isMicDriverInstalled, micEnabled: false)
            }

        case "requestKeyframe":
            if let tracker = activeTracker(for: session) {
                tracker.resetForTargetSwitch()
                if let latest = captureSource.latestFrame() { sendDynamicFrame(latest, to: tracker) }
            }
            sendActionResult(name: name, ok: true, to: session)

        case "setVirtualDisplay":
            await enqueueSetVirtualDisplay(params: params, session: session)

        case "setWindowFocusMode":
            await enqueueFocusAction { [weak self] reqGen in
                guard let self, self.isRunning, self.server.activeSession === session, self.focusRequestGeneration == reqGen else { return }
                await self.handleSetWindowFocusMode(params: params, session: session)
            }

        case "setPiPMode":
            let enabled = params["enabled"]?.lowercased() == "true"
            if let tracker = activeTracker(for: session) {
                tracker.setPiPMode(enabled); syncPiPModeState()
                if enabled, let latest = captureSource.latestFrame() { sendDynamicFrame(latest, to: tracker) }
                else if !enabled { scheduleCrispTile(for: tracker, delayMs: 0, forced: true) }
            }
            sendActionResult(name: name, ok: true, to: session, audioEnabled: isAudioEnabled, privacyModeEnabled: isPrivacyModeEnabled)

        case "setAudio":
            await setAudioEnabled(params["enabled"]?.lowercased() == "true", muteMac: params["muteMac"]?.lowercased() != "false")
            sendActionResult(name: name, ok: true, to: session, audioEnabled: isAudioEnabled, privacyModeEnabled: isPrivacyModeEnabled)

        case "setPrivacyMode":
            await setPrivacyModeEnabled(params["enabled"]?.lowercased() == "true", reason: "remote")
            sendActionResult(name: name, ok: true, to: session, audioEnabled: isAudioEnabled, privacyModeEnabled: isPrivacyModeEnabled)

        case "getDiagnostics":
            let tracker = activeTracker(for: session)
            let snapshot = diagnosticLog.formattedSnapshot(summary: buildDiagnosticSummary(for: tracker))
            persistDiagnosticsSnapshot(tracker: tracker, preformatted: snapshot)
            sendActionResult(name: name, ok: true, message: snapshot, to: session)

        default:
            sendActionResult(name: name, ok: false, message: HostNotice.unsupportedAction.rawValue + "：\(name)", to: session)
        }
    }

    private func buildDiagnosticSummary(for tracker: ClientStreamTracker? = nil) -> String {
        let vdInfo: String = virtualDisplayManager.liveDimensions().map { vd in
            let hi = vd.pixelWidth > vd.logicalWidth && vd.pixelHeight > vd.logicalHeight
            return "\(vd.logicalWidth)x\(vd.logicalHeight) (\(vd.pixelWidth)x\(vd.pixelHeight) \(hi ? "2xHiDPI" : "1xFallback"))"
        } ?? (isVirtualDisplayActive ? "active" : "off")
        let quic = activeQUICPort.map { " quic=\($0)" } ?? ""
        let mic = isMicEnabled ? " mic=on(samples=\(virtualMicBridge.totalEnqueuedSamples),maxPeak=\(String(format: "%.2f", virtualMicBridge.maxPeak)),lastPeak=\(String(format: "%.2f", virtualMicBridge.recentPeak)))" : ""
        return "macOS Host v\(JustRemoteProtocol.appVersion)\(quic) | target=\(activeTarget.type.rawValue)#\(activeTarget.id) | vd=\(vdInfo) | focus=\(isWindowFocusModeEnabled) overlay=\(isShowingFocusOverlay) | audio=\(isAudioEnabled) privacy=\(isPrivacyModeEnabled)\(mic) | \(tracker?.currentDiagnosticSummary() ?? "idle")"
    }

    private func persistDiagnosticsSnapshot(tracker: ClientStreamTracker?, preformatted: String? = nil) {
        guard let diagnosticStore, !diagnosticLog.isEmpty else { return }
        diagnosticStore.save(sessionID: diagnosticSessionID, content: preformatted ?? diagnosticLog.formattedSnapshot(summary: buildDiagnosticSummary(for: tracker)))
    }

    // MARK: - Virtual Display & Window Focus Coordination

    private func enqueueSetVirtualDisplay(params: [String: String], session: any ClientSession) async {
        virtualDisplayGeneration &+= 1; let vdGen = virtualDisplayGeneration
        let prev = displayFocusQueueTail
        let task = Task { @MainActor [weak self] in
            await prev?.value
            guard let self, self.isActiveContext(vdGen: vdGen, session: session) else { return }
            await self.handleSetVirtualDisplay(params: params, session: session, assignedVDGen: vdGen)
        }
        displayFocusQueueTail = task
        await task.value
    }

    private func enqueueFocusAction(_ body: @escaping @MainActor (UInt64) async -> Void) async {
        focusRequestGeneration &+= 1; focusGeneration &+= 1
        let reqGen = focusRequestGeneration
        let prev = displayFocusQueueTail
        let task = Task { @MainActor in await prev?.value; await body(reqGen) }
        displayFocusQueueTail = task
        await task.value
    }

    private func handleSetVirtualDisplay(params: [String: String], session: any ClientSession, assignedVDGen: UInt64? = nil) async {
        let vdGen: UInt64
        if let assignedVDGen { vdGen = assignedVDGen } else { virtualDisplayGeneration &+= 1; vdGen = virtualDisplayGeneration }
        let enabled = params["enabled"]?.lowercased() != "false"
        let fb = JustRemoteProtocol.fallbackDisplayBounds
        let reqW = Int(Double(params["width"] ?? "") ?? Double(fb.width))
        let reqH = Int(Double(params["height"] ?? "") ?? Double(fb.height))

        if !enabled {
            isApplyingVirtualDisplay = false; preFocusExpandedVirtualDisplaySize = nil
            await teardownVirtualDisplayAndRestorePhysicalDisplay(fallbackDisplayID: nil, expectedVDGen: vdGen, sleepBeforeRestore: virtualDisplayManager.mirroredPhysicalDisplayID != nil)
            guard isActiveContext(vdGen: vdGen, session: session) else { return }
            sendActionResult(name: "setVirtualDisplay", ok: true, to: session)
            return
        }
        if reqW > 0 && reqH > 0 { lastWindowFocusViewport = (reqW, reqH) }

        if isMockMode {
            preFocusExpandedVirtualDisplaySize = nil
            guard let mock = captureSource as? MockCaptureProvider,
                  let vd = mock.setMockVirtualDisplay(enabled: true, logicalWidth: reqW, logicalHeight: reqH) else {
                sendActionResult(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayFailed.rawValue, to: session); return
            }
            isVirtualDisplayActive = true
            let refocusWin: WindowInfo? = activeTarget.type == .window ? windows.first(where: { $0.id == activeTarget.id })
                : (isWindowFocusModeEnabled && !isShowingFocusOverlay ? selectPreferredFocusWindow(in: windows, preferredPID: nil) : nil)
            let desired: ActiveTarget
            if let win = refocusWin {
                _ = windowFocusManager.focusAndFit(window: win, requestedWidth: reqW, requestedHeight: reqH, visibleDisplayBounds: vd.logicalBounds)
                desired = ActiveTarget(type: .window, id: win.id)
            } else {
                if !(isWindowFocusModeEnabled && isShowingFocusOverlay) {
                    if windowFocusManager.hasSavedFrames { windowFocusManager.restoreAll() }
                    if isWindowFocusModeEnabled { disableWindowFocusMode() }
                }
                desired = ActiveTarget(type: .display, id: vd.id)
            }
            if let catalog = try? await captureSource.selectTarget(desired) {
                guard isActiveContext(vdGen: vdGen, session: session) else { return }
                if catalog.activeTarget.type == .display && !(isWindowFocusModeEnabled && isShowingFocusOverlay) {
                    if windowFocusManager.hasSavedFrames { windowFocusManager.restoreAll() }
                    if isWindowFocusModeEnabled { disableWindowFocusMode() }
                }
                publishSwitchedTargetCatalog(catalog, syncLiveBounds: false)
            } else if isActiveContext(vdGen: vdGen, session: session), windowFocusManager.hasSavedFrames && !(isWindowFocusModeEnabled && isShowingFocusOverlay) {
                windowFocusManager.restoreAll()
            }
            guard isActiveContext(vdGen: vdGen, session: session) else { return }
            sendActionResult(name: "setVirtualDisplay", ok: true, to: session)
            return
        }

        isApplyingVirtualDisplay = true
        defer { if virtualDisplayGeneration == vdGen { isApplyingVirtualDisplay = false } }

        let currentVDID = virtualDisplayManager.activeSpec?.displayID
        let preferredPhysID: CGDirectDisplayID? = virtualDisplayManager.mirroredPhysicalDisplayID.flatMap { $0 != 0 ? $0 : nil }
            ?? (activeTarget.type == .display && activeTarget.id != 0 && activeTarget.id != currentVDID ? CGDirectDisplayID(activeTarget.id) : nil)
            ?? (activeTarget.type == .window ? windows.first(where: { $0.id == activeTarget.id }).flatMap { $0.displayId != 0 && $0.displayId != currentVDID ? CGDirectDisplayID($0.displayId) : nil } : nil)
        guard let physID = VirtualDisplayManager.resolvePhysicalDisplayID(preferred: preferredPhysID) else {
            sendActionResult(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayUnavailable.rawValue, to: session); return
        }

        let clampedReq = VirtualDisplayManager.clampLogicalSize(width: reqW, height: reqH)
        let effectiveTarget: (width: Int, height: Int)
        if isWindowFocusModeEnabled {
            let refID = currentVDID ?? physID
            let chrome = WindowFocusManager.verticalChromeInset(for: refID, isVirtualDisplay: currentVDID != nil)
            effectiveTarget = WindowFocusManager.focusModeVirtualDisplaySize(requestedWidth: clampedReq.width, requestedHeight: clampedReq.height, verticalChromeInset: chrome)
            preFocusExpandedVirtualDisplaySize = effectiveTarget != clampedReq ? clampedReq : nil
        } else {
            effectiveTarget = clampedReq; preFocusExpandedVirtualDisplaySize = nil
        }

        let targetMatches = activeTarget.type == .window
            || (activeTarget.type == .display && activeTarget.id == currentVDID && (!isWindowFocusModeEnabled || isShowingFocusOverlay))
        if let spec = virtualDisplayManager.activeSpec, virtualDisplayManager.isActive, virtualDisplayManager.isMirrorConfirmed,
           spec.logicalWidth == effectiveTarget.width, spec.logicalHeight == effectiveTarget.height, targetMatches,
           let live = virtualDisplayManager.liveDimensions(),
           live.pixelWidth >= effectiveTarget.width * 2 - 4, live.pixelHeight >= effectiveTarget.height * 2 - 4 {
            sendActionResult(name: "setVirtualDisplay", ok: true, to: session); return
        }

        guard let applied = await applyVirtualDisplayAndAttachMirror(
            logicalWidth: effectiveTarget.width, logicalHeight: effectiveTarget.height, physicalDisplayID: physID,
            expectedVDGen: vdGen, expectedFocusGen: nil, session: session, logTag: "vd"
        ) else {
            if virtualDisplayGeneration == vdGen { sendActionResult(name: "setVirtualDisplay", ok: false, message: HostNotice.virtualDisplayUnavailable.rawValue, to: session) }
            return
        }
        let vdID = applied.spec.displayID
        let primary = CGDisplayPrimaryDisplay(vdID)
        var candidates: [UInt32] = [vdID]
        if primary != 0 && primary != vdID { candidates.append(primary) }
        if physID != 0 && !candidates.contains(physID) { candidates.append(physID) }

        let attempts = applied.created ? 10 : 6
        var switchedCatalog: TargetCatalog?
        for attempt in 0..<attempts {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(120)) }
            guard virtualDisplayGeneration == vdGen, !connectedClients.isEmpty else {
                if connectedClients.isEmpty { disableVirtualDisplayIfActive() }; return
            }
            for candID in candidates {
                if let cat = try? await captureSource.selectTarget(ActiveTarget(type: .display, id: candID)) {
                    guard virtualDisplayGeneration == vdGen, !connectedClients.isEmpty else {
                        if connectedClients.isEmpty { disableVirtualDisplayIfActive() }; return
                    }
                    let ready = cat.displays.first(where: { $0.id == candID }).map {
                        abs($0.logicalWidth - effectiveTarget.width) <= 4 && abs($0.logicalHeight - effectiveTarget.height) <= 4
                            && $0.width >= effectiveTarget.width * 2 - 4 && $0.height >= effectiveTarget.height * 2 - 4
                    } ?? false
                    if ready || attempt == attempts - 1 { switchedCatalog = cat; break }
                }
            }
            if switchedCatalog != nil { break }
        }
        guard virtualDisplayGeneration == vdGen, !connectedClients.isEmpty else {
            if connectedClients.isEmpty { disableVirtualDisplayIfActive() }; return
        }

        if let switchedCatalog, virtualDisplayManager.isMirrorConfirmed {
            var finalCatalog = switchedCatalog
            if activeTarget.type == .window || (isWindowFocusModeEnabled && !isShowingFocusOverlay) {
                let focusGen = focusGeneration
                let targetWin = activeTarget.type == .window
                    ? switchedCatalog.windows.first(where: { $0.id == activeTarget.id })
                    : selectPreferredFocusWindow(in: switchedCatalog.windows, preferredPID: currentFrontmostRegularAppPID())
                if let win = targetWin {
                    let fit = await fitWindowWithScreenSettleRetry(window: win, reqW: clampedReq.width, reqH: clampedReq.height, displayID: CGDirectDisplayID(vdID), expectedFocusGen: focusGen, expectedVDGen: vdGen, session: session)
                    guard isActiveContext(vdGen: vdGen) else { return }
                    if fit.applied && focusGeneration == focusGen {
                        let ok = await applyPostSettleFocusAdjustment(
                            window: win, outcome: fit, reqW: clampedReq.width, reqH: clampedReq.height, displayID: CGDirectDisplayID(vdID),
                            visBounds: WindowFocusManager.visibleDisplayBounds(for: CGDirectDisplayID(vdID)),
                            expectedFocusGen: focusGen, expectedVDGen: vdGen, session: session
                        )
                        guard ok, isActiveContext(vdGen: vdGen) else { return }
                    }
                    let stillWants = activeTarget == ActiveTarget(type: .window, id: win.id) || (isWindowFocusModeEnabled && !isShowingFocusOverlay)
                    if focusGeneration == focusGen, stillWants,
                       let winCat = try? await captureSource.selectTarget(ActiveTarget(type: .window, id: win.id)) {
                        guard isActiveContext(vdGen: vdGen) else { return }
                        finalCatalog = winCat
                    } else if focusGeneration == focusGen {
                        windowFocusManager.restoreAll(); disableWindowFocusMode()
                    }
                } else {
                    windowFocusManager.restoreAll(); disableWindowFocusMode()
                }
            } else if !(isWindowFocusModeEnabled && isShowingFocusOverlay) {
                if windowFocusManager.hasSavedFrames { windowFocusManager.restoreAll() }
                if isWindowFocusModeEnabled { disableWindowFocusMode() }
            }
            if isPrivacyModeEnabled { await captureSource.setExcludedWindowIDs(Set(privacyCurtain.refreshCurtainsForScreenChange())) }
            guard isActiveContext(vdGen: vdGen, session: session) else { return }
            publishSwitchedTargetCatalog(finalCatalog)
            sendActionResult(name: "setVirtualDisplay", ok: true, to: session)
        } else {
            let notice = virtualDisplayManager.isMirrorConfirmed ? HostNotice.virtualDisplayTimeout.rawValue : HostNotice.virtualDisplayUnavailable.rawValue
            await teardownVirtualDisplayAndRestorePhysicalDisplay(fallbackDisplayID: physID, expectedVDGen: vdGen)
            guard isActiveContext(vdGen: vdGen, session: session) else { return }
            sendActionResult(name: "setVirtualDisplay", ok: false, message: notice, to: session)
        }
    }

    private func teardownVirtualDisplayAndRestorePhysicalDisplay(fallbackDisplayID: CGDirectDisplayID?, expectedVDGen: UInt64, sleepBeforeRestore: Bool = true) async {
        focusGeneration &+= 1; disableWindowFocusMode(); disableVirtualDisplayIfActive()
        if sleepBeforeRestore {
            try? await Task.sleep(for: .milliseconds(180))
            guard isActiveContext(vdGen: expectedVDGen) else { return }
        }
        windowFocusManager.restoreAll()
        guard let catalog = try? await captureSource.refreshTargets(), isActiveContext(vdGen: expectedVDGen) else { return }
        let target = fallbackDisplayID.flatMap { id in catalog.displays.first(where: { $0.id == id }) }
            ?? catalog.displays.first(where: \.isMain) ?? catalog.displays.first
        guard let target, let switched = try? await captureSource.selectTarget(ActiveTarget(type: .display, id: target.id)),
              isActiveContext(vdGen: expectedVDGen) else { return }
        if isPrivacyModeEnabled {
            await captureSource.setExcludedWindowIDs(Set(privacyCurtain.refreshCurtainsForScreenChange()))
            guard isActiveContext(vdGen: expectedVDGen) else { return }
        }
        publishSwitchedTargetCatalog(switched)
    }

    private func isActiveContext(vdGen: UInt64? = nil, focusGen: UInt64? = nil, session: (any ClientSession)? = nil,
                                 requireFocusMode: Bool = false, requireOverlay: Bool = false) -> Bool {
        guard isRunning, !connectedClients.isEmpty else { return false }
        if let vdGen, virtualDisplayGeneration != vdGen { return false }
        if let focusGen, focusGeneration != focusGen { return false }
        if let session, server.activeSession !== session { return false }
        if requireFocusMode && !isWindowFocusModeEnabled { return false }
        if requireOverlay && !isShowingFocusOverlay { return false }
        return true
    }

    private func handleSetWindowFocusMode(params: [String: String], session: any ClientSession) async {
        let enabled = params["enabled"]?.lowercased() == "true"
        let reqW = Int(Double(params["width"] ?? "") ?? 0), reqH = Int(Double(params["height"] ?? "") ?? 0)
        if reqW > 0 && reqH > 0 { lastWindowFocusViewport = (reqW, reqH) }
        if !enabled {
            disableWindowFocusMode()
            await exitWindowFocusInternal(actionName: "setWindowFocusMode", session: session)
            return
        }
        let expectedFocusGen = focusGeneration
        isWindowFocusModeEnabled = true; startFrontmostAppObserverIfNeeded()
        do {
            let refreshed = try await captureSource.refreshTargets()
            guard isActiveContext(focusGen: expectedFocusGen, session: session, requireFocusMode: true) else { return }
            guard let targetWindow = selectPreferredFocusWindow(in: refreshed.windows, preferredPID: currentFrontmostRegularAppPID()) else {
                disableWindowFocusMode()
                sendActionResult(name: "setWindowFocusMode", ok: false, message: HostNotice.targetNotFound.rawValue, to: session); return
            }
            let vp = lastWindowFocusViewport ?? (reqW, reqH)
            await focusWindowInternal(windowID: targetWindow.id, reqW: vp.width, reqH: vp.height,
                                      actionName: "setWindowFocusMode", session: session, sendActionResult: true, requireFocusMode: true)
        } catch {
            if focusGeneration == expectedFocusGen {
                disableWindowFocusMode(); sendActionResult(name: "setWindowFocusMode", ok: false, message: HostNotice.switchFailed.rawValue, to: session)
            }
        }
    }

    private func clearFocusOverlayState() {
        let was = isShowingFocusOverlay
        overlayDismissCheckTask?.cancel(); overlayDismissCheckTask = nil
        isShowingFocusOverlay = false; preOverlayFocusedWindowID = nil
        if was { diagnosticLog.recordMilestone("focus", "overlayExit target=\(activeTarget.type.rawValue)#\(activeTarget.id)") }
    }

    private func disableWindowFocusMode() { stopFrontmostAppObserver(); clearFocusOverlayState(); isWindowFocusModeEnabled = false }

    private func publishSwitchedTargetCatalog(_ catalog: TargetCatalog, syncLiveBounds: Bool = true) {
        trackerLock.withLock { $0 }?.resetForTargetSwitch()
        applyCatalog(catalog, broadcast: true)
        if syncLiveBounds, let b = captureSource.syncLiveBounds(for: catalog.activeTarget) { inputHandler.updateTargetBounds(b) }
        if let latest = captureSource.latestFrame(), let tracker = trackerLock.withLock({ $0 }) { sendDynamicFrame(latest, to: tracker) }
    }

    private func currentFrontmostRegularAppPID() -> pid_t? {
        guard !isMockMode, let app = NSWorkspace.shared.frontmostApplication,
              !Self.focusOverlayBundleIDs.contains(app.bundleIdentifier ?? "") else { return nil }
        return app.processIdentifier
    }

    private func isSystemFocusOverlayActive() -> Bool {
        !isMockMode && Self.focusOverlayBundleIDs.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }

    private nonisolated func dispatchKeyInFocusMode(resolved: String, modifiers: KeyModifiers, isCombo: Bool, session: any ClientSession) {
        let state = focusOverlayLock.withLock { $0 }
        let code = KeyCodeMapper.virtualKeyCode(for: resolved)
        if state.focusMode && code == UInt16(kVK_Space) && modifiers == .command {
            Task { @MainActor [weak self] in await self?.handleSpotlightKeyInFocusMode(code: resolved, modifiers: modifiers, isCombo: isCombo, session: session) }
            return
        }
        if isCombo { inputHandler.keyCombo(code: resolved, modifiers: modifiers) } else { inputHandler.keyDown(code: resolved, modifiers: modifiers) }
        if state.showingOverlay && modifiers.isEmpty {
            if code == UInt16(kVK_Escape) {
                Task { @MainActor [weak self] in self?.scheduleFocusOverlayDismissCheck(delayMs: 220, preferPreOverlayWindow: true, session: session) }
            } else if code == UInt16(kVK_Return) || code == UInt16(kVK_ANSI_KeypadEnter) {
                Task { @MainActor [weak self] in self?.scheduleFocusOverlayDismissCheck(delayMs: 350, preferPreOverlayWindow: false, session: session) }
            }
        }
    }

    private func enterFocusOverlayAndSwitchToDisplay(session: any ClientSession) async -> Bool {
        preOverlayFocusedWindowID = activeTarget.type == .window ? activeTarget.id : preOverlayFocusedWindowID
        isShowingFocusOverlay = true
        diagnosticLog.recordMilestone("focus", "overlayEnter prevWin=\(preOverlayFocusedWindowID.map(String.init) ?? "none")")
        overlayDismissCheckTask?.cancel(); overlayDismissCheckTask = nil; autoFollowFocusTask?.cancel(); autoFollowFocusTask = nil
        let switched = await switchCaptureToDisplayForOverlay(session: session)
        if !switched && isShowingFocusOverlay && activeTarget.type == .window { clearFocusOverlayState() }
        return switched
    }

    private func handleSystemOverlayAction(name: String, session: any ClientSession, invoke: @escaping @MainActor () -> Void, dismiss: (@MainActor () -> Void)? = nil) async {
        guard isWindowFocusModeEnabled else { invoke(); sendActionResult(name: name, ok: true, to: session); return }
        if isShowingFocusOverlay {
            overlayDismissCheckTask?.cancel(); overlayDismissCheckTask = nil
            (dismiss ?? invoke)()
            if !isMockMode {
                try? await Task.sleep(for: .milliseconds(60))
                guard isActiveContext(session: session, requireFocusMode: true, requireOverlay: true) else {
                    sendActionResult(name: name, ok: true, to: session); return
                }
            }
            await restoreFocusAfterOverlay(session: session, preferPreOverlayWindow: true)
            sendActionResult(name: name, ok: true, to: session); return
        }
        let switched = await enterFocusOverlayAndSwitchToDisplay(session: session)
        if switched { invoke() }
        sendActionResult(name: name, ok: switched, message: switched ? "" : HostNotice.switchFailed.rawValue, to: session)
    }

    private func handleSpotlightKeyInFocusMode(code: String, modifiers: KeyModifiers, isCombo: Bool, session: any ClientSession) async {
        let inject: () -> Void = { if isCombo { self.inputHandler.keyCombo(code: code, modifiers: modifiers) } else { self.inputHandler.keyDown(code: code, modifiers: modifiers) } }
        guard isWindowFocusModeEnabled, isRunning, server.activeSession === session else { inject(); return }
        if isShowingFocusOverlay { inject(); scheduleFocusOverlayDismissCheck(delayMs: 220, preferPreOverlayWindow: true, session: session); return }
        if await enterFocusOverlayAndSwitchToDisplay(session: session) { inject() }
    }

    private func switchCaptureToDisplayForOverlay(session: any ClientSession) async -> Bool {
        focusGeneration &+= 1; let gen = focusGeneration
        guard let catalog = try? await captureSource.refreshTargets(),
              isActiveContext(focusGen: gen, session: session, requireFocusMode: true, requireOverlay: true),
              let displayID = preferredFallbackDisplayID(in: catalog),
              let switched = try? await captureSource.selectTarget(ActiveTarget(type: .display, id: displayID)),
              isActiveContext(focusGen: gen, requireFocusMode: true, requireOverlay: true) else { return false }
        publishSwitchedTargetCatalog(switched)
        return true
    }

    private func scheduleFocusOverlayDismissCheck(delayMs: Int, preferPreOverlayWindow: Bool, session: any ClientSession) {
        guard isWindowFocusModeEnabled, isShowingFocusOverlay, isRunning, !isApplyingVirtualDisplay else { return }
        overlayDismissCheckTask?.cancel()
        overlayDismissCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(max(0, delayMs)))
            guard !Task.isCancelled, let self, self.isActiveContext(session: session, requireFocusMode: true, requireOverlay: true),
                  !self.isApplyingVirtualDisplay, !self.isSystemFocusOverlayActive() else { return }
            await self.restoreFocusAfterOverlay(session: session, preferPreOverlayWindow: preferPreOverlayWindow)
        }
    }

    private func restoreFocusAfterOverlay(session: any ClientSession, preferPreOverlayWindow: Bool) async {
        guard isActiveContext(session: session, requireFocusMode: true, requireOverlay: true) else { return }
        guard let refreshed = try? await captureSource.refreshTargets(),
              isActiveContext(session: session, requireFocusMode: true, requireOverlay: true) else { clearFocusOverlayState(); return }
        guard let target = selectPreferredFocusWindow(in: refreshed.windows, preferredPID: currentFrontmostRegularAppPID(),
                                                      preferWindowID: preferPreOverlayWindow ? preOverlayFocusedWindowID : nil,
                                                      fallbackWindowID: preOverlayFocusedWindowID) else {
            disableWindowFocusMode(); return
        }
        let vp = lastWindowFocusViewport ?? (0, 0)
        await focusWindowInternal(windowID: target.id, reqW: vp.width, reqH: vp.height, actionName: "setWindowFocusMode",
                                  session: session, sendActionResult: false, requireFocusMode: true)
        if isShowingFocusOverlay && activeTarget.type != .window { clearFocusOverlayState() }
    }

    private func selectPreferredFocusWindow(in candidates: [WindowInfo], preferredPID: pid_t?,
                                            preferWindowID: UInt32? = nil, fallbackWindowID: UInt32? = nil) -> WindowInfo? {
        if let id = preferWindowID, let exact = candidates.first(where: { $0.id == id }) { return exact }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let filtered = candidates.filter { $0.ownerPID != ownPID && !Self.focusOverlayBundleIDs.contains($0.bundleId) }
        if let pid = preferredPID, pid != ownPID,
           let best = filtered.filter({ $0.ownerPID == pid }).max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) { return best }
        if let id = fallbackWindowID, let fb = candidates.first(where: { $0.id == id }) { return fb }
        return filtered.first ?? candidates.first
    }

    private func startFrontmostAppObserverIfNeeded() {
        guard !isMockMode, frontmostAppObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  !Self.focusOverlayBundleIDs.contains(app.bundleIdentifier ?? "") else { return }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in self?.scheduleAutoFollowFrontmostWindow(preferredPID: pid) }
        }
        frontmostAppObservers.add(center: center, token: token)
    }

    private func stopFrontmostAppObserver() { autoFollowFocusTask?.cancel(); autoFollowFocusTask = nil; frontmostAppObservers.removeAll() }

    private func scheduleAutoFollowFrontmostWindow(preferredPID: pid_t?) {
        guard isActiveContext(requireFocusMode: true), !isApplyingVirtualDisplay,
              preferredPID != ProcessInfo.processInfo.processIdentifier else { return }
        overlayDismissCheckTask?.cancel(); overlayDismissCheckTask = nil; autoFollowFocusTask?.cancel()
        autoFollowFocusTask = Task { @MainActor [weak self] in
            let maxAttempts = preferredPID == nil ? 1 : 5
            for i in 0..<maxAttempts {
                try? await Task.sleep(for: .milliseconds(160 + i * 60))
                guard !Task.isCancelled, let self, self.isActiveContext(requireFocusMode: true),
                      !self.isApplyingVirtualDisplay, let session = self.server.activeSession,
                      let refreshed = try? await self.captureSource.refreshTargets(),
                      !Task.isCancelled, self.isActiveContext(session: session, requireFocusMode: true) else { return }
                let pid = preferredPID ?? self.currentFrontmostRegularAppPID()
                if let pid, self.activeTarget.type == .window, refreshed.windows.first(where: { $0.id == self.activeTarget.id })?.ownerPID == pid { return }
                let targetWin: WindowInfo? = if let pid {
                    refreshed.windows.filter { $0.ownerPID == pid }.max(by: { ($0.width * $0.height) < ($1.width * $1.height) })
                } else {
                    self.selectPreferredFocusWindow(in: refreshed.windows, preferredPID: nil)
                }
                if targetWin == nil && pid != nil {
                    if i + 1 < maxAttempts { continue }
                    if self.isShowingFocusOverlay { await self.restoreFocusAfterOverlay(session: session, preferPreOverlayWindow: true) }
                    return
                }
                guard let targetWin, self.activeTarget != ActiveTarget(type: .window, id: targetWin.id) else { return }
                let vp = self.lastWindowFocusViewport ?? (0, 0)
                await self.focusWindowInternal(windowID: targetWin.id, reqW: vp.width, reqH: vp.height,
                                               actionName: "setWindowFocusMode", session: session, sendActionResult: false, requireFocusMode: true)
                return
            }
        }
    }

    private func focusWindowInternal(windowID: UInt32, reqW: Int, reqH: Int, actionName: String,
                                     session: any ClientSession, sendActionResult shouldSend: Bool, requireFocusMode: Bool = false) async {
        focusGeneration &+= 1; let gen = focusGeneration
        overlayDismissCheckTask?.cancel(); overlayDismissCheckTask = nil
        do {
            let refreshed = try await captureSource.refreshTargets()
            guard isActiveContext(focusGen: gen, session: session) else { return }
            guard let targetWindow = refreshed.windows.first(where: { $0.id == windowID }) else {
                if isShowingFocusOverlay && activeTarget.type != .window { clearFocusOverlayState() }
                if shouldSend { sendActionResult(name: actionName, ok: false, message: HostNotice.targetNotFound.rawValue, to: session) }
                return
            }

            if reqW > 0 && reqH > 0 {
                if !isMockMode && isWindowFocusModeEnabled && isVirtualDisplayActive && !isApplyingVirtualDisplay,
                   let spec = virtualDisplayManager.activeSpec {
                    let chrome = WindowFocusManager.verticalChromeInset(for: spec.displayID, isVirtualDisplay: true)
                    let desired = WindowFocusManager.focusModeVirtualDisplaySize(requestedWidth: reqW, requestedHeight: reqH, verticalChromeInset: chrome)
                    let sameOrient = (spec.logicalWidth >= spec.logicalHeight) == (desired.width >= desired.height)
                    if !sameOrient || spec.logicalWidth < desired.width - 4 || spec.logicalHeight < desired.height - 4 {
                        if preFocusExpandedVirtualDisplaySize == nil { preFocusExpandedVirtualDisplaySize = (spec.logicalWidth, spec.logicalHeight) }
                        _ = await resizeVirtualDisplayForFocusMode(
                            targetWidth: sameOrient ? max(spec.logicalWidth, desired.width) : desired.width,
                            targetHeight: sameOrient ? max(spec.logicalHeight, desired.height) : desired.height,
                            expectedFocusGen: gen, expectedVDGen: nil, session: session, logTag: "vdFocusChrome"
                        )
                        guard isActiveContext(focusGen: gen, session: session) else { return }
                    }
                }

                let hostDisplayID = isMockMode ? CGDirectDisplayID(targetWindow.displayId) : (virtualDisplayManager.activeSpec?.displayID ?? CGDirectDisplayID(targetWindow.displayId))
                let visBounds = isMockMode
                    ? (refreshed.displays.first(where: { $0.id == targetWindow.displayId })?.logicalBounds ?? refreshed.displays.first?.logicalBounds ?? JustRemoteProtocol.fallbackDisplayBounds)
                    : WindowFocusManager.visibleDisplayBounds(for: hostDisplayID)
                let outcome = isMockMode
                    ? windowFocusManager.focusAndFit(window: targetWindow, requestedWidth: reqW, requestedHeight: reqH, visibleDisplayBounds: visBounds)
                    : await fitWindowWithScreenSettleRetry(window: targetWindow, reqW: reqW, reqH: reqH, displayID: hostDisplayID, expectedFocusGen: gen, expectedVDGen: nil, session: session)
                let bundle = targetWindow.ownerPID.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier } ?? "pid:\(targetWindow.ownerPID ?? 0)"
                diagnosticLog.recordMilestone("focus", "fit bundle=\(bundle) applied=\(outcome.applied) vis=\(Int(visBounds.width))x\(Int(visBounds.height)) target=\(Int(outcome.targetFrame.width))x\(Int(outcome.targetFrame.height)) actual=\(Int(outcome.actualFrame.width))x\(Int(outcome.actualFrame.height)) req=\(reqW)x\(reqH)")
                if outcome.applied && !isMockMode {
                    guard isActiveContext(focusGen: gen, session: session) else {
                        if isRunning, !connectedClients.isEmpty, server.activeSession !== session, activeTarget != ActiveTarget(type: .window, id: windowID) {
                            windowFocusManager.restore(windowID: windowID)
                        }
                        return
                    }
                    guard await applyPostSettleFocusAdjustment(
                        window: targetWindow, outcome: outcome, reqW: reqW, reqH: reqH, displayID: hostDisplayID,
                        visBounds: WindowFocusManager.visibleDisplayBounds(for: hostDisplayID),
                        expectedFocusGen: gen, expectedVDGen: nil, session: session
                    ) else { return }
                }
            }

            guard isActiveContext(focusGen: gen, session: session, requireFocusMode: requireFocusMode) else {
                if requireFocusMode && !isWindowFocusModeEnabled && activeTarget != ActiveTarget(type: .window, id: windowID) { windowFocusManager.restore(windowID: windowID) }
                return
            }
            let catalog = try await captureSource.selectTarget(ActiveTarget(type: .window, id: windowID))
            guard isActiveContext(focusGen: gen, requireFocusMode: requireFocusMode) else {
                if requireFocusMode && !isWindowFocusModeEnabled && activeTarget != ActiveTarget(type: .window, id: windowID) { windowFocusManager.restore(windowID: windowID) }
                return
            }
            clearFocusOverlayState(); publishSwitchedTargetCatalog(catalog)
            if shouldSend, server.activeSession === session { sendActionResult(name: actionName, ok: true, to: session) }
        } catch {
            if focusGeneration == gen {
                if isShowingFocusOverlay && activeTarget.type != .window { clearFocusOverlayState() }
                windowFocusManager.restore(windowID: windowID)
                if shouldSend { sendActionResult(name: actionName, ok: false, message: HostNotice.switchFailed.rawValue, to: session) }
            }
        }
    }

    private func waitForDisplayBoundsSettle(displayID: CGDirectDisplayID, expectedWidth: Int, expectedHeight: Int,
                                            expectedFocusGen: UInt64?, expectedVDGen: UInt64) async -> Bool {
        for attempt in 0..<8 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(60)) }
            guard isActiveContext(vdGen: expectedVDGen, focusGen: expectedFocusGen) else { return false }
            let cg = CGDisplayBounds(displayID)
            let cgOK = abs(Int(cg.width.rounded()) - expectedWidth) <= 4 && abs(Int(cg.height.rounded()) - expectedHeight) <= 4
            let nsOK = MacOSWindowing.matchedNSScreen(for: displayID).map {
                abs(Int($0.frame.width.rounded()) - expectedWidth) <= 4 && abs(Int($0.frame.height.rounded()) - expectedHeight) <= 4
            } ?? false
            if cgOK && nsOK { return true }
        }
        return true
    }

    private func applyVirtualDisplayAndAttachMirror(logicalWidth: Int, logicalHeight: Int, physicalDisplayID: CGDirectDisplayID,
                                                    expectedVDGen: UInt64, expectedFocusGen: UInt64?, session: any ClientSession,
                                                    logTag: String) async -> (spec: VirtualDisplayManager.ActiveSpec, created: Bool)? {
        let prevSpec = virtualDisplayManager.activeSpec
        guard let result = virtualDisplayManager.enableOrResize(logicalWidth: logicalWidth, logicalHeight: logicalHeight) else {
            diagnosticLog.recordMilestone("vd", "\(logTag)EnableFailed target=\(logicalWidth)x\(logicalHeight)")
            if isVirtualDisplayActive || !virtualDisplayManager.isActive {
                await teardownVirtualDisplayAndRestorePhysicalDisplay(fallbackDisplayID: physicalDisplayID, expectedVDGen: expectedVDGen)
            }
            return nil
        }
        isVirtualDisplayActive = true
        if let prevSpec, logTag != "vd" {
            diagnosticLog.recordMilestone("focus", "\(logTag) \(prevSpec.logicalWidth)x\(prevSpec.logicalHeight)->\(result.spec.logicalWidth)x\(result.spec.logicalHeight)")
        }

        var mirrored = false
        let maxAttempts = result.created ? 8 : 5
        for attempt in 0..<maxAttempts {
            try? await Task.sleep(for: .milliseconds(135))
            guard virtualDisplayGeneration == expectedVDGen, !connectedClients.isEmpty else {
                if connectedClients.isEmpty { disableVirtualDisplayIfActive() }; return nil
            }
            if let fg = expectedFocusGen, !isActiveContext(focusGen: fg, session: session) { return nil }
            if virtualDisplayManager.attachMirrorAndPinHiDPIMode(physicalDisplayID: physicalDisplayID, requireHiDPI: attempt < maxAttempts - 1)
                && virtualDisplayManager.isMirrorConfirmed { mirrored = true; break }
        }
        guard mirrored && virtualDisplayManager.isMirrorConfirmed else {
            diagnosticLog.recordMilestone("vd", "\(logTag)MirrorFailed target=\(result.spec.logicalWidth)x\(result.spec.logicalHeight)")
            preFocusExpandedVirtualDisplaySize = nil
            await teardownVirtualDisplayAndRestorePhysicalDisplay(fallbackDisplayID: physicalDisplayID, expectedVDGen: expectedVDGen)
            return nil
        }
        if let m = virtualDisplayManager.liveDimensions() {
            let hi = m.pixelWidth > m.logicalWidth && m.pixelHeight > m.logicalHeight
            diagnosticLog.recordMilestone("vd", "mirror target=\(logicalWidth)x\(logicalHeight) actual=\(m.logicalWidth)x\(m.logicalHeight) px=\(m.pixelWidth)x\(m.pixelHeight) \(hi ? "2xHiDPI" : "1xFallback")")
        }
        guard await waitForDisplayBoundsSettle(displayID: result.spec.displayID, expectedWidth: result.spec.logicalWidth,
                                               expectedHeight: result.spec.logicalHeight, expectedFocusGen: expectedFocusGen, expectedVDGen: expectedVDGen),
              expectedFocusGen == nil || isActiveContext(focusGen: expectedFocusGen, session: session) else { return nil }
        return result
    }

    private func resizeVirtualDisplayForFocusMode(targetWidth: Int, targetHeight: Int, expectedFocusGen: UInt64,
                                                  expectedVDGen: UInt64?, session: any ClientSession, logTag: String) async -> CGDirectDisplayID? {
        guard let physID = virtualDisplayManager.mirroredPhysicalDisplayID else { return nil }
        let expandGen: UInt64
        let ownsLock: Bool
        if let g = expectedVDGen { expandGen = g; ownsLock = false }
        else { virtualDisplayGeneration &+= 1; expandGen = virtualDisplayGeneration; isApplyingVirtualDisplay = true; ownsLock = true }
        defer { if ownsLock && virtualDisplayGeneration == expandGen { isApplyingVirtualDisplay = false } }
        return await applyVirtualDisplayAndAttachMirror(
            logicalWidth: targetWidth, logicalHeight: targetHeight, physicalDisplayID: physID,
            expectedVDGen: expandGen, expectedFocusGen: expectedFocusGen, session: session, logTag: logTag
        )?.spec.displayID
    }

    private func fitWindowWithScreenSettleRetry(window: WindowInfo, reqW: Int, reqH: Int, displayID: CGDirectDisplayID,
                                                maxVisibleHeight: CGFloat? = nil, expectedFocusGen: UInt64,
                                                expectedVDGen: UInt64?, session: any ClientSession) async -> WindowFocusManager.FocusFitOutcome {
        var lastOutcome = WindowFocusManager.FocusFitOutcome(applied: false, targetFrame: window.logicalBounds, actualFrame: window.logicalBounds)
        let physH = virtualDisplayManager.mirroredPhysicalLogicalSize?.height
        let initVis = WindowFocusManager.visibleDisplayBounds(for: displayID)
        let maxAttempts = (physH == nil || Int(initVis.height.rounded()) <= (physH ?? Int.max)) ? 4 : 2
        let tol = WindowFocusManager.frameSettleTolerance
        let minDim = WindowFocusManager.minWindowDimension
        var previousLive: CGRect?

        for attempt in 0..<maxAttempts {
            var vis = WindowFocusManager.visibleDisplayBounds(for: displayID)
            if let maxH = maxVisibleHeight, maxH >= minDim, vis.height > maxH { vis.size.height = maxH }
            let outcome = windowFocusManager.focusAndFit(window: window, requestedWidth: reqW, requestedHeight: reqH, visibleDisplayBounds: vis)
            lastOutcome = outcome
            guard outcome.applied else { return outcome }
            try? await Task.sleep(for: .milliseconds(120 + attempt * 60))
            guard isActiveContext(vdGen: expectedVDGen, focusGen: expectedFocusGen, session: session) else { return outcome }
            let live = windowFocusManager.clampOriginInsideDisplayIfNeeded(
                window: window, liveFrame: MacOSWindowing.queryWindowBounds(windowID: CGWindowID(window.id)) ?? outcome.actualFrame, visibleDisplayBounds: vis
            )
            lastOutcome = WindowFocusManager.FocusFitOutcome(applied: outcome.applied, targetFrame: outcome.targetFrame, actualFrame: live)
            if abs(live.height - outcome.targetFrame.height) <= tol && abs(live.width - outcome.targetFrame.width) <= tol { return lastOutcome }
            if let prev = previousLive, abs(live.width - prev.width) <= 1.0 && abs(live.height - prev.height) <= 1.0 { return lastOutcome }
            previousLive = live
            if attempt + 1 < maxAttempts {
                diagnosticLog.recordMilestone("focus", "fitRetry#\(attempt + 1) vis=\(Int(vis.width))x\(Int(vis.height)) target=\(Int(outcome.targetFrame.width))x\(Int(outcome.targetFrame.height)) live=\(Int(live.width))x\(Int(live.height))")
            }
        }
        return lastOutcome
    }

    private func applyPostSettleFocusAdjustment(window: WindowInfo, outcome: WindowFocusManager.FocusFitOutcome, reqW: Int, reqH: Int,
                                                displayID: CGDirectDisplayID, visBounds: CGRect, expectedFocusGen: UInt64,
                                                expectedVDGen: UInt64?, session: any ClientSession) async -> Bool {
        var curDisplay = displayID, curOutcome = outcome, curVis = visBounds
        let physH = virtualDisplayManager.mirroredPhysicalLogicalSize?.height
        for pass in 0..<2 {
            let canResizeVD = isVirtualDisplayActive && (expectedVDGen != nil || !isApplyingVirtualDisplay)
            let activeVD = canResizeVD ? virtualDisplayManager.activeSpec.map { ($0.logicalWidth, $0.logicalHeight) } : nil
            switch WindowFocusManager.evaluatePostSettleAdjustment(
                settledFrame: curOutcome.actualFrame, targetFrame: curOutcome.targetFrame, requestedWidth: reqW, requestedHeight: reqH,
                visibleDisplayBounds: curVis, currentVirtualDisplaySize: activeVD, physicalDisplayLogicalHeight: physH, allowVerticalRefit: pass == 0
            ) {
            case .none: return true
            case .refitWindow(let rw, let rh, let maxH):
                curOutcome = await fitWindowWithScreenSettleRetry(window: window, reqW: rw, reqH: rh, displayID: curDisplay,
                                                                  maxVisibleHeight: maxH.map(CGFloat.init), expectedFocusGen: expectedFocusGen, expectedVDGen: expectedVDGen, session: session)
                diagnosticLog.recordMilestone("focus", "refit#\(pass + 1) cap=\(rw)x\(rh) target=\(Int(curOutcome.targetFrame.width))x\(Int(curOutcome.targetFrame.height)) actual=\(Int(curOutcome.actualFrame.width))x\(Int(curOutcome.actualFrame.height))")
                guard isActiveContext(vdGen: expectedVDGen, focusGen: expectedFocusGen, session: session) else { return false }
                curVis = WindowFocusManager.visibleDisplayBounds(for: curDisplay)
            case .resizeVirtualDisplay(let nextW, let nextH):
                guard let spec = virtualDisplayManager.activeSpec else { return true }
                if preFocusExpandedVirtualDisplaySize == nil { preFocusExpandedVirtualDisplaySize = (spec.logicalWidth, spec.logicalHeight) }
                guard let resizedID = await resizeVirtualDisplayForFocusMode(
                    targetWidth: nextW, targetHeight: nextH, expectedFocusGen: expectedFocusGen, expectedVDGen: expectedVDGen, session: session, logTag: "vdAdjust#\(pass + 1)"
                ) else { return false }
                curDisplay = resizedID
                let minDimInt = Int(WindowFocusManager.minWindowDimension)
                let fitW = pass == 0 ? reqW : max(minDimInt, Int(ceil(curOutcome.actualFrame.width)))
                let fitH = pass == 0 ? reqH : max(minDimInt, Int(ceil(curOutcome.actualFrame.height)))
                curOutcome = await fitWindowWithScreenSettleRetry(window: window, reqW: fitW, reqH: fitH, displayID: resizedID,
                                                                  maxVisibleHeight: pass == 0 ? nil : CGFloat(fitH), expectedFocusGen: expectedFocusGen, expectedVDGen: expectedVDGen, session: session)
                curVis = WindowFocusManager.visibleDisplayBounds(for: resizedID)
                diagnosticLog.recordMilestone("focus", "vdAdjustFit#\(pass + 1) vis=\(Int(curVis.width))x\(Int(curVis.height)) target=\(Int(curOutcome.targetFrame.width))x\(Int(curOutcome.targetFrame.height)) actual=\(Int(curOutcome.actualFrame.width))x\(Int(curOutcome.actualFrame.height))")
                guard isActiveContext(vdGen: expectedVDGen, focusGen: expectedFocusGen, session: session) else { return false }
            }
        }
        return isActiveContext(vdGen: expectedVDGen, focusGen: expectedFocusGen, session: session)
    }

    private func exitWindowFocusInternal(actionName: String, session: any ClientSession) async {
        focusGeneration &+= 1; let gen = focusGeneration
        clearFocusOverlayState(); windowFocusManager.restoreAll()
        if let restoreVD = preFocusExpandedVirtualDisplaySize {
            preFocusExpandedVirtualDisplaySize = nil
            if !isMockMode && isVirtualDisplayActive {
                resetActiveTargetToMainDisplayIfWindow()
                await handleSetVirtualDisplay(params: ["enabled": "true", "width": "\(restoreVD.width)", "height": "\(restoreVD.height)"], session: session)
                guard isActiveContext(focusGen: gen, session: session) else { return }
                sendActionResult(name: actionName, ok: true, to: session); return
            }
        }
        do {
            let catalog = try await captureSource.refreshTargets()
            guard isActiveContext(focusGen: gen, session: session) else { return }
            guard let displayID = preferredFallbackDisplayID(in: catalog) else {
                sendActionResult(name: actionName, ok: false, message: HostNotice.targetNotFound.rawValue, to: session); return
            }
            let switched = try await captureSource.selectTarget(ActiveTarget(type: .display, id: displayID))
            guard isActiveContext(focusGen: gen) else { return }
            publishSwitchedTargetCatalog(switched)
            if server.activeSession === session { sendActionResult(name: actionName, ok: true, to: session) }
        } catch {
            if focusGeneration == gen { sendActionResult(name: actionName, ok: false, message: HostNotice.switchFailed.rawValue, to: session) }
        }
    }

    private typealias CoreDockSendNotificationFn = @convention(c) (CFString, Int32) -> Int32
    private nonisolated static let coreDockSendNotificationSymbol: CoreDockSendNotificationFn? = {
        guard let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sym = dlsym(h, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(sym, to: CoreDockSendNotificationFn.self)
    }()

    public nonisolated static func sendCoreDockNotification(_ notification: String) -> Bool {
        coreDockSendNotificationSymbol.map { $0(notification as CFString, 0) == 0 } ?? false
    }

    // MARK: - Mac Pasteboard File Offers & File Fetch

    private func startClipboardWatcherIfNeeded() {
        guard !isMockMode else { return }
        stopClipboardWatcher()
        lastPasteboardChangeCount = NSPasteboard.general.changeCount
        clipboardWatcherTask = startRepeatingTask(intervalNs: 700_000_000) { eng in
            guard eng.isRunning, !eng.connectedClients.isEmpty else { return false }
            let pb = NSPasteboard.general, count = pb.changeCount
            guard count != eng.lastPasteboardChangeCount else { return true }
            eng.lastPasteboardChangeCount = count
            if !eng.inputHandler.isInternalClipboardChangeCount(count),
               (pb.types ?? []).contains(.fileURL),
               let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               urls.count == 1, let url = urls.first, url.isFileURL {
                eng.registerAndBroadcastFileOffer(url: url)
            }
            return true
        }
    }

    private func stopClipboardWatcher() {
        clipboardWatcherTask?.cancel(); clipboardWatcherTask = nil; lastPasteboardChangeCount = nil
        offeredClipboardFiles.removeAll(); offeredClipboardFileOrder.removeAll()
        activeFileFetchTasks.values.forEach { $0.task.cancel() }; activeFileFetchTasks.removeAll()
    }

    @discardableResult
    public func offerClipboardFileForTesting(url: URL) -> ClipboardFileOfferMessage? { registerAndBroadcastFileOffer(url: url) }

    @discardableResult
    private func registerAndBroadcastFileOffer(url: URL) -> ClipboardFileOfferMessage? {
        let resolved = url.standardizedFileURL
        guard let v = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]),
              v.isRegularFile == true, v.isDirectory != true, let size = v.fileSize,
              size > 0, size <= JustRemoteProtocol.maxFileTransferBytes,
              FileManager.default.isReadableFile(atPath: resolved.path) else { return nil }
        let id = UUID().uuidString, name = resolved.lastPathComponent
        offeredClipboardFiles[id] = OfferedClipboardFile(id: id, url: resolved, fileName: name, totalBytes: size)
        offeredClipboardFileOrder.append(id)
        while offeredClipboardFileOrder.count > 4 { offeredClipboardFiles.removeValue(forKey: offeredClipboardFileOrder.removeFirst()) }
        let offer = ClipboardFileOfferMessage(id: id, fileName: name, totalBytes: size)
        if let payload = encodeJSONString(offer) { server.broadcastText(payload) }
        return offer
    }

    private func handleFileFetchRequest(id: String, session: any ClientSession) {
        guard let offered = offeredClipboardFiles[id] else {
            sendEncodable(FileFetchResultMessage(id: id, ok: false, message: HostNotice.expiredOffer.rawValue), to: session); return
        }
        activeFileFetchTasks[session.id]?.task.cancel()
        let sessionID = session.id, token = UUID()
        let chunkBytes = JustRemoteProtocol.fileTransferChunkBytes, maxBytes = JustRemoteProtocol.maxFileTransferBytes
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            defer { Task { @MainActor [weak self] in if self?.activeFileFetchTasks[sessionID]?.token == token { self?.activeFileFetchTasks.removeValue(forKey: sessionID) } } }
            do {
                let v = try offered.url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
                guard v.isRegularFile == true, v.isDirectory != true, let size = v.fileSize, size > 0, size <= maxBytes else {
                    self?.sendEncodable(FileFetchResultMessage(id: id, ok: false, message: HostNotice.unavailableFile.rawValue), to: session); return
                }
                guard size == offered.totalBytes else {
                    self?.sendEncodable(FileFetchResultMessage(id: id, ok: false, message: HostNotice.changedAfterCopy.rawValue), to: session); return
                }
                let handle = try FileHandle(forReadingFrom: offered.url); defer { try? handle.close() }
                let totalChunks = max(1, (size + chunkBytes - 1) / chunkBytes)
                var hasher = SHA256(), sentBytes = 0, index = 0
                while index < totalChunks {
                    guard !Task.isCancelled, let self else { return }
                    var waitedMs = 0
                    while session.isOutboundQueueSaturated {
                        guard !Task.isCancelled else { return }
                        if waitedMs >= 15_000 {
                            self.sendEncodable(FileFetchResultMessage(id: id, ok: false, message: HostNotice.sendTimeout.rawValue), to: session); return
                        }
                        try? await Task.sleep(for: .milliseconds(25)); waitedMs += 25
                    }
                    let toRead = min(chunkBytes, size - sentBytes)
                    guard toRead > 0, let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else { break }
                    hasher.update(data: chunk); sentBytes += chunk.count
                    self.sendEncodable(FileFetchChunkMessage(id: id, index: index, totalChunks: totalChunks, dataBase64: chunk.base64EncodedString()), to: session)
                    index += 1
                    if index < totalChunks {
                        try? await Task.sleep(nanoseconds: Self.fileFetchChunkPacingNs(rttMs: session.lastRTTMs, queueSaturated: session.isOutboundQueueSaturated))
                    }
                }
                guard !Task.isCancelled, let self else { return }
                guard sentBytes == size && index == totalChunks else {
                    self.sendEncodable(FileFetchResultMessage(id: id, ok: false, message: HostNotice.changedDuringTransfer.rawValue), to: session); return
                }
                self.sendEncodable(FileFetchResultMessage(id: id, ok: true, message: "", sha256: QUICFraming.hexEncode(hasher.finalize())), to: session)
            } catch {
                if !Task.isCancelled { self?.sendEncodable(FileFetchResultMessage(id: id, ok: false, message: HostNotice.readFailed.rawValue), to: session) }
            }
        }
        activeFileFetchTasks[sessionID] = (token: token, task: task)
    }

    nonisolated private func encodeJSONString<T: Encodable>(_ value: T) -> String? {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    nonisolated private func sendEncodable<T: Encodable>(_ value: T, to session: any ClientSession) {
        if let text = encodeJSONString(value) { session.sendText(text) }
    }
}
