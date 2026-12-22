import CoreGraphics
@preconcurrency import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import VideoToolbox
import os

public enum HardwareVideoCodec: String, Sendable, Equatable {
    case h264
    case hevc
    case hevc422
    case hevc444

    public var cmCodecType: CMVideoCodecType {
        switch self {
        case .h264: return kCMVideoCodecType_H264
        case .hevc, .hevc422, .hevc444: return kCMVideoCodecType_HEVC
        }
    }

    public var binaryEncoding: BinaryFrameEncoding {
        switch self {
        case .h264: return .h264
        case .hevc, .hevc422, .hevc444: return .hevc
        }
    }

    public var statsCodecName: String {
        switch self {
        case .h264: return "videotoolbox-h264"
        case .hevc: return "videotoolbox-hevc"
        case .hevc422: return "videotoolbox-hevc-422"
        case .hevc444: return "videotoolbox-hevc-444"
        }
    }

    public var isHEVCFamily: Bool {
        self != .h264
    }

    public var pixelFormat: OSType {
        switch self {
        case .hevc444: return kCVPixelFormatType_444YpCbCr8BiPlanarFullRange
        case .hevc422: return kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
        case .hevc, .h264: return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
    }

    public var vtProfileLevel: CFString {
        switch self {
        case .h264: return kVTProfileLevel_H264_High_AutoLevel
        case .hevc: return kVTProfileLevel_HEVC_Main_AutoLevel
        case .hevc422: return kVTProfileLevel_HEVC_Main42210_AutoLevel
        case .hevc444: return "HEVC_Main444_AutoLevel" as CFString
        }
    }
}

public struct EncodedVideoUnit: Sendable {
    /// Complete Annex-B H.264/HEVC access unit (0x00000001 start codes; parameter sets prepended on IDR keyframes).
    public let annexBData: Data
    public let codec: HardwareVideoCodec
    public let isKeyframe: Bool
    public let isHardwareAccelerated: Bool
    public let width: Int
    public let height: Int
    public let encodeMs: Double

    public init(
        annexBData: Data,
        codec: HardwareVideoCodec,
        isKeyframe: Bool,
        isHardwareAccelerated: Bool,
        width: Int,
        height: Int,
        encodeMs: Double
    ) {
        self.annexBData = annexBData
        self.codec = codec
        self.isKeyframe = isKeyframe
        self.isHardwareAccelerated = isHardwareAccelerated
        self.width = width
        self.height = height
        self.encodeMs = encodeMs
    }
}

/// Zero-copy Apple Silicon VideoToolbox HEVC & H.264 Annex-B real-time hardware encoder.
///
/// Pipeline: `CVPixelBuffer` -> optional GPU `VTPixelTransferSession` scale -> `VTCompressionSession` -> Annex-B NALUs.
/// Zero B-frames, inline VPS+SPS+PPS (HEVC) or SPS+PPS (H.264) before every IDR keyframe.
public final class HardwareVideoEncoder: @unchecked Sendable {
    private static let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

    /// Session geometry key — only changes to `(codec, width, height)` recreate `VTCompressionSession`.
    /// Bitrate and quality changes are applied LIVE via `VTSessionSetProperty` with zero teardown or IDR stutter!
    private struct SessionGeometry: Equatable {
        let codec: HardwareVideoCodec
        let width: Int
        let height: Int
    }

    private struct RateConfig: Equatable {
        let bitrateBps: Int
        let quality: Double
    }

    private final class EncodeContext: @unchecked Sendable {
        let startTime: CFAbsoluteTime
        let codec: HardwareVideoCodec
        let width: Int
        let height: Int
        let isHardware: Bool
        let semaphore = DispatchSemaphore(value: 0)
        var result: EncodedVideoUnit?

        init(startTime: CFAbsoluteTime, codec: HardwareVideoCodec, width: Int, height: Int, isHardware: Bool) {
            self.startTime = startTime
            self.codec = codec
            self.width = width
            self.height = height
            self.isHardware = isHardware
        }
    }

    private let queue = DispatchQueue(label: "com.sunwujie.justremote.vt-encoder", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var requestedGeometry: SessionGeometry?
    private var activeRate: RateConfig?
    private var activeCodec: HardwareVideoCodec = .h264
    private var isHardwareSession: Bool = true
    private var sessionCreateCount: Int = 0
    private var transferSession: VTPixelTransferSession?
    private var scalePool: CVPixelBufferPool?
    private var scalePoolKey: (Int, Int, OSType) = (0, 0, 0)
    private var lastFrameHostTime: CFAbsoluteTime?
    private var lastPTSMs: Int64 = 0
    private var pendingForceKeyframe: Bool = true

    /// Minimum legible desktop bitrate scaled by encoded pixel area (`0.80 bps/px`, clamped to `[400 kbps, 2.5 Mbps]`):
    /// e.g. `800×600` -> `400 kbps`, `1440×1012` -> `~1.17 Mbps`, `1920×1350` -> `~2.07 Mbps`.
    public static func minLegibleBitrateBps(width: Int, height: Int) -> Int {
        let pixels = max(1, width * height)
        return min(2_500_000, max(400_000, Int((Double(pixels) * 0.80).rounded())))
    }

    /// VideoToolbox `DataRateLimits` byte budget per second guaranteeing >= `0.30 B/px` IDR burst headroom
    /// (typical crisp desktop keyframe compressed size) so low-bitrate sessions never trip encoder rejection.
    public static func dataRateLimitBytesPerSecond(forBitrateBps bitrateBps: Int, width: Int, height: Int) -> Int {
        let effectiveBitrate = max(minLegibleBitrateBps(width: width, height: height), bitrateBps)
        let idrBurstBytes = Int(ceil(Double(max(1, width * height)) * 0.30))
        return max(idrBurstBytes, Int(ceil(Double(effectiveBitrate) / 8.0 * 2.5)))
    }

    /// Dynamically probed once per process via `VTSessionCopySupportedPropertyDictionary` + HW verification.
    public static let supportsHardwareHEVC444: Bool = probeHardwareHEVCProfile(.hevc444)
    public static let supportsHardwareHEVC42210: Bool = probeHardwareHEVCProfile(.hevc422)

    private static func probeHardwareHEVCProfile(_ codec: HardwareVideoCodec) -> Bool {
        let srcAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: codec.pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
        ]
        var created: VTCompressionSession?
        let st = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: 64,
            height: 64,
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: srcAttrs as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard st == noErr, let created else { return false }
        defer { VTCompressionSessionInvalidate(created) }

        var supportedDict: CFDictionary?
        if VTSessionCopySupportedPropertyDictionary(created, supportedPropertyDictionaryOut: &supportedDict) == noErr,
           let dict = supportedDict as? [String: Any],
           let profileSpec = dict[kVTCompressionPropertyKey_ProfileLevel as String] as? [String: Any],
           let supportedProfiles = profileSpec[kVTPropertySupportedValueListKey as String] as? [String],
           !supportedProfiles.contains(codec.vtProfileLevel as String) {
            return false
        }

        guard VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: codec.vtProfileLevel) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(created) == noErr else {
            return false
        }
        return queryUsingHardwareEncoder(created)
    }

    private static func queryUsingHardwareEncoder(_ session: VTCompressionSession) -> Bool {
        var rawHWValue: UnsafeMutableRawPointer?
        let hwStatus = withUnsafeMutablePointer(to: &rawHWValue) { ptr in
            VTSessionCopyProperty(
                session,
                key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                allocator: kCFAllocatorDefault,
                valueOut: ptr
            )
        }
        guard hwStatus == noErr, let rawHWValue else { return false }
        let cfVal = Unmanaged<CFTypeRef>.fromOpaque(rawHWValue).takeRetainedValue()
        return (cfVal as? Bool) ?? false
    }

    public init() {}

    deinit {
        invalidateSessionLocked()
    }

    public func requestKeyframe() {
        queue.sync {
            pendingForceKeyframe = true
        }
    }

    public func reset() {
        queue.sync {
            invalidateSessionLocked()
            pendingForceKeyframe = true
        }
    }

    /// Number of `VTCompressionSession` creations performed (exposed for verifying live bitrate updates avoid teardown).
    public var sessionCreationCount: Int {
        queue.sync { sessionCreateCount }
    }

    /// Encodes a `CVPixelBuffer` directly through Apple Silicon `VTCompressionSession` into an Annex-B HEVC or H.264 access unit.
    public func encode(
        pixelBuffer: CVPixelBuffer,
        preferredCodec: HardwareVideoCodec = .h264,
        maxLongEdge: Int = 2400,
        bitrateBps: Int = 16_000_000,
        quality: Double = 0.85,
        forceKeyframe: Bool = false,
        paced: Bool = false
    ) -> EncodedVideoUnit? {
        queue.sync {
            let srcW = CVPixelBufferGetWidth(pixelBuffer)
            let srcH = CVPixelBufferGetHeight(pixelBuffer)
            guard srcW >= 16, srcH >= 16 else { return nil }

            let (dstW, dstH) = Self.alignedTargetSize(srcW: srcW, srcH: srcH, maxLongEdge: maxLongEdge)
            let clampedQ = min(max(quality, 0.35), 0.98)
            let safeBitrateBps = max(Self.minLegibleBitrateBps(width: dstW, height: dstH), bitrateBps)
            let desiredGeometry = SessionGeometry(codec: preferredCodec, width: dstW, height: dstH)
            let desiredRate = RateConfig(bitrateBps: safeBitrateBps, quality: clampedQ)

            if requestedGeometry != desiredGeometry || session == nil {
                var fallbackChain = [preferredCodec]
                if preferredCodec == .hevc444 || preferredCodec == .hevc422 {
                    fallbackChain.append(.hevc)
                }
                if preferredCodec.isHEVCFamily {
                    fallbackChain.append(.h264)
                }
                let configured = fallbackChain.contains { candidate in
                    configureSessionLocked(
                        geometry: SessionGeometry(codec: candidate, width: dstW, height: dstH),
                        rate: desiredRate
                    )
                }
                guard configured else { return nil }
                requestedGeometry = desiredGeometry
                pendingForceKeyframe = true
            } else if activeRate != desiredRate, let liveSession = session {
                // Live rate/quality update without tearing down VTCompressionSession or forcing an IDR spike!
                applyRatePropertiesLocked(liveSession, width: dstW, height: dstH, rate: desiredRate)
                activeRate = desiredRate
            }

            // ALWAYS transfer through GPU VTPixelTransferSession into explicit full-range sRGB
            // (444f / xf22 / 420f, <0.3ms on Apple Silicon!) so VideoToolbox never emits limited-range
            // 420v or BT.709 1.96-gamma video that looks like a milky white veil vs sRGB crisp tiles!
            guard let inputBuffer = prepareFullRangeSRGBPixelBufferLocked(
                pixelBuffer,
                width: dstW,
                height: dstH,
                pixelFormat: activeCodec.pixelFormat
            ) else {
                return nil
            }

            guard let session else { return nil }

            let shouldForceKey = forceKeyframe || pendingForceKeyframe
            pendingForceKeyframe = false

            var frameProps: CFDictionary?
            if shouldForceKey {
                let dict: [CFString: Any] = [kVTEncodeFrameOptionKey_ForceKeyFrame: true]
                frameProps = dict as CFDictionary
            }

            let now = CFAbsoluteTimeGetCurrent()
            // Clamp post-idle PTS jump to [16, 200]ms so a long static reading pause never bursts VBV budget.
            let elapsedMs = Int64(((now - (lastFrameHostTime ?? now)) * 1000).rounded())
            lastFrameHostTime = now
            lastPTSMs += paced ? 16 : min(200, max(16, elapsedMs))
            let pts = CMTime(value: lastPTSMs, timescale: 1000)
            let duration = CMTime(value: 16, timescale: 1000)

            let ctx = EncodeContext(
                startTime: CFAbsoluteTimeGetCurrent(),
                codec: activeCodec,
                width: dstW,
                height: dstH,
                isHardware: isHardwareSession
            )
            let unmanaged = Unmanaged.passRetained(ctx)

            let status = VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: inputBuffer,
                presentationTimeStamp: pts,
                duration: duration,
                frameProperties: frameProps,
                sourceFrameRefcon: unmanaged.toOpaque(),
                infoFlagsOut: nil
            )

            if status != noErr {
                unmanaged.release()
                if status == kVTInvalidSessionErr {
                    invalidateSessionLocked()
                    pendingForceKeyframe = true
                }
                return nil
            }

            guard ctx.semaphore.wait(timeout: .now() + .milliseconds(120)) == .success else {
                return nil
            }
            return ctx.result
        }
    }

    // MARK: - Private Session Management (always called on `queue`)

    private func configureSessionLocked(geometry: SessionGeometry, rate: RateConfig) -> Bool {
        invalidateSessionLocked()

        let requireHW = (geometry.codec == .hevc444 || geometry.codec == .hevc422)
        if geometry.codec == .hevc444 && !Self.supportsHardwareHEVC444 { return false }
        if geometry.codec == .hevc422 && !Self.supportsHardwareHEVC42210 { return false }

        let sourceAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: geometry.codec.pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]

        // Note: We deliberately omit `kVTVideoEncoderSpecification_EnableLowLatencyRateControl` because its
        // strict 1-frame VBV drops post-IDR frames (`sampleBuffer == nil`) at 2.5–10 Mbps on Retina desktops!
        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: requireHW
        ]
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(geometry.width),
            height: Int32(geometry.height),
            codecType: geometry.codec.cmCodecType,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: sourceAttrs as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: Self.compressionOutputCallback,
            refcon: nil,
            compressionSessionOut: &created
        )

        guard status == noErr, let created else {
            return false
        }

        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowOpenGOP, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))

        let profileStatus = VTSessionSetProperty(
            created,
            key: kVTCompressionPropertyKey_ProfileLevel,
            value: geometry.codec.vtProfileLevel
        )
        if requireHW && profileStatus != noErr {
            VTCompressionSessionInvalidate(created)
            return false
        }
        if geometry.codec == .h264 {
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: 60))
        // Avoid VideoToolbox's default periodic refresh. Force keyframes on demand for recovery.
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: Int32.max))
        applyRatePropertiesLocked(created, width: geometry.width, height: geometry.height, rate: rate)

        // Match Retina crisp tiles 1:1: sRGB primaries (ITU-R 709) + IEC sRGB transfer (~2.2 gamma) + full-range YCbCr.
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_sRGB)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)

        let prepStatus = VTCompressionSessionPrepareToEncodeFrames(created)
        if requireHW && prepStatus != noErr {
            VTCompressionSessionInvalidate(created)
            return false
        }

        let isHW = Self.queryUsingHardwareEncoder(created)
        if requireHW && !isHW {
            VTCompressionSessionInvalidate(created)
            return false
        }
        isHardwareSession = isHW

        self.session = created
        self.activeRate = rate
        self.activeCodec = geometry.codec
        self.sessionCreateCount += 1
        return true
    }

    private func applyRatePropertiesLocked(_ session: VTCompressionSession, width: Int, height: Int, rate: RateConfig) {
        // On Apple Silicon VideoToolbox, setting `AverageBitRate` overrides `Quality`.
        // Use true Quality-driven VBR + `DataRateLimits` cap at >= 10 Mbps so `rate.quality` actively
        // sharpens text, and engage `AverageBitRate` below 10 Mbps for strict low-bandwidth pacing.
        let effectiveBitrate = max(Self.minLegibleBitrateBps(width: width, height: height), rate.bitrateBps)
        let maxBytesPerSec = Self.dataRateLimitBytesPerSecond(forBitrateBps: effectiveBitrate, width: width, height: height)
        let limits: [NSNumber] = [NSNumber(value: maxBytesPerSec), NSNumber(value: 1.0)]
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: rate.quality))
        if effectiveBitrate < 10_000_000 {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: effectiveBitrate))
        } else {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: 0))
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
    }

    private func invalidateSessionLocked() {
        if let existing = session {
            VTCompressionSessionInvalidate(existing)
            session = nil
        }
        requestedGeometry = nil
        activeRate = nil
        if let transfer = transferSession {
            VTPixelTransferSessionInvalidate(transfer)
            transferSession = nil
        }
        scalePool = nil
        scalePoolKey = (0, 0, 0)
        lastFrameHostTime = nil
        lastPTSMs = 0
    }

    private func prepareFullRangeSRGBPixelBufferLocked(
        _ source: CVPixelBuffer,
        width: Int,
        height: Int,
        pixelFormat: OSType
    ) -> CVPixelBuffer? {
        if transferSession == nil {
            var created: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &created) == noErr,
                  let created else {
                return nil
            }
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Trim)
            // Use box-averaged GPU downsampling instead of default point decimation to eliminate Retina text shimmer!
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_sRGB)
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
            transferSession = created
        }

        if scalePool == nil || scalePoolKey != (width, height, pixelFormat) {
            let poolAttrs: [CFString: Any] = [kCVPixelBufferPoolMinimumBufferCountKey: 3]
            let bufferAttrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: pixelFormat,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var createdPool: CVPixelBufferPool?
            let st = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &createdPool)
            guard st == kCVReturnSuccess, let createdPool else { return nil }
            scalePool = createdPool
            scalePoolKey = (width, height, pixelFormat)
        }

        guard let transfer = transferSession, let pool = scalePool else { return nil }
        var dstBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dstBuffer) == kCVReturnSuccess,
              let dstBuffer else {
            return nil
        }

        CVBufferSetAttachment(dstBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(dstBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(dstBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

        guard VTPixelTransferSessionTransferImage(transfer, from: source, to: dstBuffer) == noErr else {
            return nil
        }
        return dstBuffer
    }

    private static func alignedTargetSize(srcW: Int, srcH: Int, maxLongEdge: Int) -> (Int, Int) {
        let longEdge = max(srcW, srcH)
        var w = srcW
        var h = srcH
        if maxLongEdge > 0 && longEdge > maxLongEdge {
            let ratio = Double(maxLongEdge) / Double(longEdge)
            w = Int((Double(srcW) * ratio).rounded())
            h = Int((Double(srcH) * ratio).rounded())
        }
        // Multiple-of-4 alignment satisfies HEVC CTU & H.264 4:2:0 macroblock constraints cleanly on Apple Silicon.
        w = max(16, w & ~3)
        h = max(16, h & ~3)
        return (w, h)
    }

    // MARK: - VTCompressionSession Output Callback -> Annex-B Converter (HEVC & H.264)

    private static let compressionOutputCallback: VTCompressionOutputCallback = {
        _, sourceFrameRefCon, status, _, sampleBuffer in
        guard let sourceFrameRefCon else { return }
        let ctx = Unmanaged<EncodeContext>.fromOpaque(sourceFrameRefCon).takeRetainedValue()
        defer { ctx.semaphore.signal() }

        guard status == noErr, let sampleBuffer else { return }

        let encodeMs = max(0.05, (CFAbsoluteTimeGetCurrent() - ctx.startTime) * 1000.0)
        guard let converted = convertSampleBufferToAnnexB(sampleBuffer, codec: ctx.codec) else { return }

        ctx.result = EncodedVideoUnit(
            annexBData: converted.data,
            codec: ctx.codec,
            isKeyframe: converted.isKeyframe,
            isHardwareAccelerated: ctx.isHardware,
            width: ctx.width,
            height: ctx.height,
            encodeMs: encodeMs
        )
    }

    /// Converts an AVCC/HVCC `CMSampleBuffer` from `VTCompressionSession` into Annex-B (`00 00 00 01`)
    /// with inline VPS+SPS+PPS (HEVC) or SPS+PPS (H.264) before IDR keyframes.
    private static func convertSampleBufferToAnnexB(
        _ sampleBuffer: CMSampleBuffer,
        codec: HardwareVideoCodec
    ) -> (data: Data, isKeyframe: Bool)? {
        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }

        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            return nil
        }

        var nalHeaderLength: Int32 = 4
        var paramCount: Int = 0
        var lengthAtOffset: Int = 0
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == kCMBlockBufferNoErr,
        totalLength > 0,
        let basePtr = dataPointer else {
            return nil
        }

        var contiguousCopy: [UInt8]?
        if lengthAtOffset < totalLength {
            var copy = [UInt8](repeating: 0, count: totalLength)
            let copyStatus = copy.withUnsafeMutableBytes { dst -> OSStatus in
                guard let dstBase = dst.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
                return CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: totalLength, destination: dstBase)
            }
            guard copyStatus == kCMBlockBufferNoErr else { return nil }
            contiguousCopy = copy
        }

        if codec.isHEVCFamily {
            _ = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                formatDesc, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: &nalHeaderLength
            )
        } else {
            _ = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: &nalHeaderLength
            )
        }

        let headerLen = max(1, Int(nalHeaderLength))
        func parseAndBuild(_ rawBytes: UnsafePointer<UInt8>) -> (data: Data, isKeyframe: Bool)? {
            var naluSlices: [(offset: Int, length: Int)] = []
            var scan = 0
            while scan + headerLen <= totalLength {
                var naluLen = 0
                for i in 0..<headerLen {
                    naluLen = (naluLen << 8) | Int(rawBytes[scan + i])
                }
                scan += headerLen
                guard naluLen > 0, scan + naluLen <= totalLength else { break }
                let firstByte = rawBytes[scan]
                if codec.isHEVCFamily {
                    let nalType = (firstByte >> 1) & 0x3F
                    if nalType == 19 || nalType == 20 || nalType == 21 {
                        isKeyframe = true
                    }
                } else {
                    let nalType = firstByte & 0x1F
                    if nalType == 5 {
                        isKeyframe = true
                    }
                }
                naluSlices.append((scan, naluLen))
                scan += naluLen
            }
            guard !naluSlices.isEmpty else { return nil }

            var out = Data()
            out.reserveCapacity(totalLength + 192)

            if isKeyframe && paramCount > 0 {
                for idx in 0..<paramCount {
                    var ptr: UnsafePointer<UInt8>?
                    var size: Int = 0
                    let st = codec.isHEVCFamily
                        ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                            formatDesc, parameterSetIndex: idx,
                            parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                            parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                        )
                        : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                            formatDesc, parameterSetIndex: idx,
                            parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                            parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                        )
                    if st == noErr, let ptr, size > 0 {
                        out.append(contentsOf: startCode)
                        out.append(ptr, count: size)
                    }
                }
            }

            for slice in naluSlices {
                out.append(contentsOf: startCode)
                out.append(rawBytes.advanced(by: slice.offset), count: slice.length)
            }

            guard !out.isEmpty else { return nil }
            return (out, isKeyframe)
        }

        if let copy = contiguousCopy {
            return copy.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                return parseAndBuild(base)
            }
        }
        return parseAndBuild(UnsafeRawPointer(basePtr).assumingMemoryBound(to: UInt8.self))
    }
}
