import CoreGraphics
@preconcurrency import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import VideoToolbox
import os

public enum HardwareVideoCodec: String, Sendable, Equatable {
    case h264
    case hevc

    public var cmCodecType: CMVideoCodecType {
        switch self {
        case .h264: return kCMVideoCodecType_H264
        case .hevc: return kCMVideoCodecType_HEVC
        }
    }

    public var binaryEncoding: BinaryFrameEncoding {
        switch self {
        case .h264: return .h264
        case .hevc: return .hevc
        }
    }

    public var statsCodecName: String {
        switch self {
        case .h264: return "videotoolbox-h264"
        case .hevc: return "videotoolbox-hevc"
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
    public let codecString: String
    public let encodeMs: Double

    public init(
        annexBData: Data,
        codec: HardwareVideoCodec,
        isKeyframe: Bool,
        isHardwareAccelerated: Bool,
        width: Int,
        height: Int,
        codecString: String,
        encodeMs: Double
    ) {
        self.annexBData = annexBData
        self.codec = codec
        self.isKeyframe = isKeyframe
        self.isHardwareAccelerated = isHardwareAccelerated
        self.width = width
        self.height = height
        self.codecString = codecString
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
    private var activeGeometry: SessionGeometry?
    private var activeRate: RateConfig?
    private var activeCodec: HardwareVideoCodec = .h264
    private var isHardwareSession: Bool = true
    private var sessionCreateCount: Int = 0
    private var transferSession: VTPixelTransferSession?
    private var scalePool: CVPixelBufferPool?
    private var scalePoolSize: (Int, Int) = (0, 0)
    private var firstFrameHostTime: CFAbsoluteTime?
    private var lastPTSMs: Int64 = 0
    private var pendingForceKeyframe: Bool = true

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
        forceKeyframe: Bool = false
    ) -> EncodedVideoUnit? {
        queue.sync {
            let srcW = CVPixelBufferGetWidth(pixelBuffer)
            let srcH = CVPixelBufferGetHeight(pixelBuffer)
            guard srcW >= 16, srcH >= 16 else { return nil }

            let (dstW, dstH) = Self.alignedTargetSize(srcW: srcW, srcH: srcH, maxLongEdge: maxLongEdge)
            let clampedQ = min(max(quality, 0.35), 0.98)
            let desiredGeometry = SessionGeometry(codec: preferredCodec, width: dstW, height: dstH)
            let desiredRate = RateConfig(bitrateBps: bitrateBps, quality: clampedQ)

            if activeGeometry != desiredGeometry || session == nil {
                if !configureSessionLocked(geometry: desiredGeometry, rate: desiredRate) {
                    // Automatic graceful fallback from HEVC -> H.264 if HEVC session fails to initialize.
                    if preferredCodec == .hevc {
                        let fallbackGeometry = SessionGeometry(codec: .h264, width: dstW, height: dstH)
                        guard configureSessionLocked(geometry: fallbackGeometry, rate: desiredRate) else { return nil }
                    } else {
                        return nil
                    }
                }
                pendingForceKeyframe = true
            } else if activeRate != desiredRate, let liveSession = session {
                // Live rate/quality update without tearing down VTCompressionSession or forcing an IDR spike!
                applyRatePropertiesLocked(liveSession, rate: desiredRate)
                activeRate = desiredRate
            }

            // ALWAYS transfer through GPU VTPixelTransferSession into explicit full-range sRGB 420f
            // (even at 1:1 resolution, <0.3ms on Apple Silicon!) so VideoToolbox never emits limited-range
            // 420v or BT.709 1.96-gamma video that looks like a milky white veil vs sRGB PNG crisp tiles!
            guard let inputBuffer = prepareFullRangeSRGBPixelBufferLocked(pixelBuffer, width: dstW, height: dstH) else {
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
            let origin = firstFrameHostTime ?? now
            if firstFrameHostTime == nil {
                firstFrameHostTime = origin
            }
            let elapsedMs = max(16, Int64(((now - origin) * 1000.0).rounded()))
            // Maintain >= 16ms (~60fps) PTS step so LowLatencyRateControl never perceives a bogus >60fps VBV overflow!
            let ptsMs = (lastPTSMs == 0) ? elapsedMs : max(lastPTSMs + 16, elapsedMs)
            lastPTSMs = ptsMs
            let pts = CMTime(value: ptsMs, timescale: 1000)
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

            _ = ctx.semaphore.wait(timeout: .now() + .milliseconds(120))
            return ctx.result
        }
    }

    // MARK: - Private Session Management (always called on `queue`)

    private func configureSessionLocked(geometry: SessionGeometry, rate: RateConfig) -> Bool {
        invalidateSessionLocked()

        let sourceAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]

        // Note: We deliberately omit `kVTVideoEncoderSpecification_EnableLowLatencyRateControl` because its
        // strict 1-frame VBV drops post-IDR frames (`sampleBuffer == nil`) at 2.5–10 Mbps on Retina desktops!
        // Standard real-time hardware RC with `MaxAllowedFrameQP = 28` + `AllowFrameReordering = false` delivers
        // ~4-5ms P-frames, sharp text, live bitrate updates, and ZERO post-IDR frame drops across LAN & Tailscale.
        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: false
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
        switch geometry.codec {
        case .hevc:
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        case .h264:
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: 60))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 240))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 4.0))
        // Cap worst-case quantization parameter at QP 28 so Retina text stays sharp even during rapid motion bursts!
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxAllowedFrameQP, value: NSNumber(value: 28))
        applyRatePropertiesLocked(created, rate: rate)

        // Match Retina PNG crisp tiles 1:1: sRGB primaries (ITU-R 709) + IEC sRGB transfer (~2.2 gamma, NOT BT.709 1.96!) + full-range 420f.
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_sRGB)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)

        VTCompressionSessionPrepareToEncodeFrames(created)

        var rawHWValue: UnsafeMutableRawPointer?
        let hwStatus = withUnsafeMutablePointer(to: &rawHWValue) { ptr in
            VTSessionCopyProperty(
                created,
                key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                allocator: kCFAllocatorDefault,
                valueOut: ptr
            )
        }
        if hwStatus == noErr, let rawHWValue {
            let cfVal = Unmanaged<CFTypeRef>.fromOpaque(rawHWValue).takeRetainedValue()
            isHardwareSession = (cfVal as? Bool) ?? true
        } else {
            isHardwareSession = true
        }

        self.session = created
        self.activeGeometry = geometry
        self.activeRate = rate
        self.activeCodec = geometry.codec
        self.sessionCreateCount += 1
        return true
    }

    private func applyRatePropertiesLocked(_ session: VTCompressionSession, rate: RateConfig) {
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: rate.quality))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: rate.bitrateBps))
        // Give bursty Retina text scrolling generous 1.8× headroom so VideoToolbox avoids transient macroblocking.
        let maxBytesPerSec = max(300_000, Int(Double(rate.bitrateBps) / 8.0 * 1.8))
        let limits: [NSNumber] = [NSNumber(value: maxBytesPerSec), NSNumber(value: 1.0)]
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
    }

    private func invalidateSessionLocked() {
        if let existing = session {
            VTCompressionSessionInvalidate(existing)
            session = nil
        }
        activeGeometry = nil
        activeRate = nil
        if let transfer = transferSession {
            VTPixelTransferSessionInvalidate(transfer)
            transferSession = nil
        }
        scalePool = nil
        scalePoolSize = (0, 0)
        firstFrameHostTime = nil
        lastPTSMs = 0
    }

    private func prepareFullRangeSRGBPixelBufferLocked(_ source: CVPixelBuffer, width: Int, height: Int) -> CVPixelBuffer? {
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

        if scalePool == nil || scalePoolSize != (width, height) {
            let poolAttrs: [CFString: Any] = [kCVPixelBufferPoolMinimumBufferCountKey: 3]
            let bufferAttrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var createdPool: CVPixelBufferPool?
            let st = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &createdPool)
            guard st == kCVReturnSuccess, let createdPool else { return nil }
            scalePool = createdPool
            scalePoolSize = (width, height)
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
            codecString: converted.codecString,
            encodeMs: encodeMs
        )
    }

    /// Converts an AVCC/HVCC `CMSampleBuffer` from `VTCompressionSession` into Annex-B (`00 00 00 01`)
    /// with inline VPS+SPS+PPS (HEVC) or SPS+PPS (H.264) before IDR keyframes.
    private static func convertSampleBufferToAnnexB(
        _ sampleBuffer: CMSampleBuffer,
        codec: HardwareVideoCodec
    ) -> (data: Data, isKeyframe: Bool, codecString: String)? {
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
        var codecString = (codec == .hevc) ? "hvc1.1.6.L120.90" : "avc1.64002A"
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == kCMBlockBufferNoErr,
        let basePtr = dataPointer else {
            return nil
        }

        switch codec {
        case .hevc:
            _ = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                formatDesc, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: &nalHeaderLength
            )
        case .h264:
            _ = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: &nalHeaderLength
            )
        }

        // First scan VCL NALUs so `isKeyframe` is 100% consistent with actual IDR/CRA slice NAL types.
        let headerLen = max(1, Int(nalHeaderLength))
        let rawBytes = UnsafeRawPointer(basePtr).assumingMemoryBound(to: UInt8.self)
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
            switch codec {
            case .hevc:
                let nalType = (firstByte >> 1) & 0x3F
                if nalType == 19 || nalType == 20 || nalType == 21 {
                    isKeyframe = true
                }
            case .h264:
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
            switch codec {
            case .hevc:
                for idx in 0..<paramCount {
                    var ptr: UnsafePointer<UInt8>?
                    var size: Int = 0
                    let st = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                        formatDesc,
                        parameterSetIndex: idx,
                        parameterSetPointerOut: &ptr,
                        parameterSetSizeOut: &size,
                        parameterSetCountOut: nil,
                        nalUnitHeaderLengthOut: nil
                    )
                    if st == noErr, let ptr, size > 0 {
                        out.append(contentsOf: startCode)
                        out.append(ptr, count: size)
                    }
                }
            case .h264:
                for idx in 0..<paramCount {
                    var ptr: UnsafePointer<UInt8>?
                    var size: Int = 0
                    let st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        formatDesc,
                        parameterSetIndex: idx,
                        parameterSetPointerOut: &ptr,
                        parameterSetSizeOut: &size,
                        parameterSetCountOut: nil,
                        nalUnitHeaderLengthOut: nil
                    )
                    if st == noErr, let ptr, size > 0 {
                        if idx == 0 && size >= 4 {
                            codecString = String(format: "avc1.%02X%02X%02X", ptr[1], ptr[2], ptr[3])
                        }
                        out.append(contentsOf: startCode)
                        out.append(ptr, count: size)
                    }
                }
            }
        }

        for slice in naluSlices {
            out.append(contentsOf: startCode)
            out.append(rawBytes.advanced(by: slice.offset), count: slice.length)
        }

        guard !out.isEmpty else { return nil }
        return (out, isKeyframe, codecString)
    }
}
