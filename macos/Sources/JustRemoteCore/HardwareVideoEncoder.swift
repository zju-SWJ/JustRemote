import CoreGraphics
@preconcurrency import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import VideoToolbox
import os

public enum HardwareVideoCodec: String, Sendable, Equatable {
    case h264, hevc, hevc422, hevc444

    public var cmCodecType: CMVideoCodecType { self == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC }
    public var binaryEncoding: BinaryFrameEncoding { self == .h264 ? .h264 : .hevc }
    public var isHEVCFamily: Bool { self != .h264 }

    public var statsCodecName: String {
        switch self {
        case .h264: "videotoolbox-h264"
        case .hevc: "videotoolbox-hevc"
        case .hevc422: "videotoolbox-hevc-422"
        case .hevc444: "videotoolbox-hevc-444"
        }
    }

    public var pixelFormat: OSType {
        switch self {
        case .hevc444: kCVPixelFormatType_444YpCbCr8BiPlanarFullRange
        case .hevc422: kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
        case .hevc, .h264: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
    }

    public var vtProfileLevel: CFString {
        switch self {
        case .h264: kVTProfileLevel_H264_High_AutoLevel
        case .hevc: kVTProfileLevel_HEVC_Main_AutoLevel
        case .hevc422: kVTProfileLevel_HEVC_Main42210_AutoLevel
        case .hevc444: "HEVC_Main444_AutoLevel" as CFString
        }
    }
}

public struct EncodedVideoUnit: Sendable {
    public let annexBData: Data
    public let codec: HardwareVideoCodec
    public let isKeyframe: Bool
    public let isHardwareAccelerated: Bool
    public let width: Int
    public let height: Int
    public let encodeMs: Double

    public init(annexBData: Data, codec: HardwareVideoCodec, isKeyframe: Bool,
                isHardwareAccelerated: Bool, width: Int, height: Int, encodeMs: Double) {
        self.annexBData = annexBData; self.codec = codec; self.isKeyframe = isKeyframe
        self.isHardwareAccelerated = isHardwareAccelerated; self.width = width; self.height = height; self.encodeMs = encodeMs
    }
}

public final class HardwareVideoEncoder: @unchecked Sendable {
    private static let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
    private struct SessionGeometry: Equatable { let codec: HardwareVideoCodec; let width, height: Int }
    private struct RateConfig: Equatable { let bitrateBps: Int; let quality: Double }

    private final class EncodeContext: @unchecked Sendable {
        let startTime: CFAbsoluteTime
        let codec: HardwareVideoCodec
        let width, height: Int
        let isHardware: Bool
        let semaphore = DispatchSemaphore(value: 0)
        var result: EncodedVideoUnit?

        init(startTime: CFAbsoluteTime, codec: HardwareVideoCodec, width: Int, height: Int, isHardware: Bool) {
            self.startTime = startTime; self.codec = codec; self.width = width; self.height = height; self.isHardware = isHardware
        }
    }

    private let queue = DispatchQueue(label: "com.sunwujie.justremote.vt-encoder", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var requestedGeometry: SessionGeometry?
    private var activeRate: RateConfig?
    private var activeCodec: HardwareVideoCodec = .h264
    private var isHardwareSession = true
    private var sessionCreateCount = 0
    private var transferSession: VTPixelTransferSession?
    private var scalePool: CVPixelBufferPool?
    private var scalePoolKey: (Int, Int, OSType) = (0, 0, 0)
    private var lastFrameHostTime: CFAbsoluteTime?
    private var lastPTSMs: Int64 = 0
    private let pendingForceKeyframeLock = OSAllocatedUnfairLock(initialState: true)

    public static func minLegibleBitrateBps(width: Int, height: Int) -> Int {
        min(2_500_000, max(400_000, Int((Double(max(1, width * height)) * 0.80).rounded())))
    }

    public static func dataRateLimitBytesPerSecond(forBitrateBps bitrateBps: Int, width: Int, height: Int) -> Int {
        let effective = max(minLegibleBitrateBps(width: width, height: height), bitrateBps)
        let idrBurst = Int(ceil(Double(max(1, width * height)) * 0.30))
        return max(idrBurst, Int(ceil(Double(effective) / 8.0 * 2.5)))
    }

    public static let supportsHardwareHEVC444: Bool = probeHardwareHEVCProfile(.hevc444)
    public static let supportsHardwareHEVC42210: Bool = probeHardwareHEVCProfile(.hevc422)

    private static func probeHardwareHEVCProfile(_ codec: HardwareVideoCodec) -> Bool {
        let srcAttrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: codec.pixelFormat, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
        ]
        var created: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: 64, height: 64, codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: spec as CFDictionary, imageBufferAttributes: srcAttrs as CFDictionary,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created
        ) == noErr, let created else { return false }
        defer { VTCompressionSessionInvalidate(created) }

        var supportedDict: CFDictionary?
        if VTSessionCopySupportedPropertyDictionary(created, supportedPropertyDictionaryOut: &supportedDict) == noErr,
           let dict = supportedDict as? [String: Any],
           let profileSpec = dict[kVTCompressionPropertyKey_ProfileLevel as String] as? [String: Any],
           let supported = profileSpec[kVTPropertySupportedValueListKey as String] as? [String],
           !supported.contains(codec.vtProfileLevel as String) { return false }

        guard VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: codec.vtProfileLevel) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(created) == noErr else { return false }
        return queryUsingHardwareEncoder(created)
    }

    private static func queryUsingHardwareEncoder(_ session: VTCompressionSession) -> Bool {
        var rawHWValue: UnsafeMutableRawPointer?
        let status = withUnsafeMutablePointer(to: &rawHWValue) {
            VTSessionCopyProperty(session, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                  allocator: kCFAllocatorDefault, valueOut: $0)
        }
        guard status == noErr, let rawHWValue else { return false }
        return (Unmanaged<CFTypeRef>.fromOpaque(rawHWValue).takeRetainedValue() as? Bool) ?? false
    }

    public init() {}
    deinit { invalidateSessionLocked() }

    public func requestKeyframe() { pendingForceKeyframeLock.withLock { $0 = true } }
    public func reset() { queue.sync { invalidateSessionLocked(); pendingForceKeyframeLock.withLock { $0 = true } } }
    public func resetAsync() {
        pendingForceKeyframeLock.withLock { $0 = true }
        queue.async { [self] in invalidateSessionLocked() }
    }
    public var sessionCreationCount: Int { queue.sync { sessionCreateCount } }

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
            let srcW = CVPixelBufferGetWidth(pixelBuffer), srcH = CVPixelBufferGetHeight(pixelBuffer)
            guard srcW >= 16, srcH >= 16 else { return nil }

            let (dstW, dstH) = Self.alignedTargetSize(srcW: srcW, srcH: srcH, maxLongEdge: maxLongEdge)
            let desiredGeometry = SessionGeometry(codec: preferredCodec, width: dstW, height: dstH)
            let desiredRate = RateConfig(bitrateBps: max(Self.minLegibleBitrateBps(width: dstW, height: dstH), bitrateBps),
                                         quality: min(max(quality, 0.35), 0.98))

            if requestedGeometry != desiredGeometry || session == nil {
                var chain = [preferredCodec]
                if preferredCodec == .hevc444 || preferredCodec == .hevc422 { chain.append(.hevc) }
                if preferredCodec.isHEVCFamily { chain.append(.h264) }
                guard chain.contains(where: { configureSessionLocked(geometry: SessionGeometry(codec: $0, width: dstW, height: dstH), rate: desiredRate) }) else {
                    return nil
                }
                requestedGeometry = desiredGeometry
                pendingForceKeyframeLock.withLock { $0 = true }
            } else if activeRate != desiredRate, let liveSession = session {
                applyRatePropertiesLocked(liveSession, width: dstW, height: dstH, rate: desiredRate)
                activeRate = desiredRate
            }

            guard let inputBuffer = prepareFullRangeSRGBPixelBufferLocked(pixelBuffer, width: dstW, height: dstH, pixelFormat: activeCodec.pixelFormat),
                  let session else { return nil }

            let pending = pendingForceKeyframeLock.withLock { let v = $0; $0 = false; return v }
            let shouldForceKey = forceKeyframe || pending
            let frameProps: CFDictionary? = shouldForceKey ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as [CFString: Any] as CFDictionary) : nil

            let now = CFAbsoluteTimeGetCurrent()
            let elapsedMs = Int64(((now - (lastFrameHostTime ?? now)) * 1000).rounded())
            lastFrameHostTime = now
            lastPTSMs += paced ? 16 : min(200, max(16, elapsedMs))

            let ctx = EncodeContext(startTime: CFAbsoluteTimeGetCurrent(), codec: activeCodec, width: dstW, height: dstH, isHardware: isHardwareSession)
            let unmanaged = Unmanaged.passRetained(ctx)
            let status = VTCompressionSessionEncodeFrame(
                session, imageBuffer: inputBuffer,
                presentationTimeStamp: CMTime(value: lastPTSMs, timescale: 1000),
                duration: CMTime(value: 16, timescale: 1000),
                frameProperties: frameProps, sourceFrameRefcon: unmanaged.toOpaque(), infoFlagsOut: nil
            )
            if status != noErr {
                unmanaged.release()
                if status == kVTInvalidSessionErr { invalidateSessionLocked(); pendingForceKeyframeLock.withLock { $0 = true } }
                return nil
            }
            guard ctx.semaphore.wait(timeout: .now() + .milliseconds(120)) == .success else { return nil }
            return ctx.result
        }
    }

    private func configureSessionLocked(geometry: SessionGeometry, rate: RateConfig) -> Bool {
        invalidateSessionLocked()
        let requireHW = geometry.codec == .hevc444 || geometry.codec == .hevc422
        if geometry.codec == .hevc444 && !Self.supportsHardwareHEVC444 { return false }
        if geometry.codec == .hevc422 && !Self.supportsHardwareHEVC42210 { return false }

        let srcAttrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: geometry.codec.pixelFormat, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: requireHW
        ]
        var created: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(geometry.width), height: Int32(geometry.height),
            codecType: geometry.codec.cmCodecType, encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: srcAttrs as CFDictionary, compressedDataAllocator: nil,
            outputCallback: Self.compressionOutputCallback, refcon: nil, compressionSessionOut: &created
        ) == noErr, let created else { return false }

        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowOpenGOP, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))
        if requireHW && VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: geometry.codec.vtProfileLevel) != noErr {
            VTCompressionSessionInvalidate(created); return false
        } else if !requireHW {
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: geometry.codec.vtProfileLevel)
        }
        if geometry.codec == .h264 {
            VTSessionSetProperty(created, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        }
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: 60))
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: Int32.max))
        applyRatePropertiesLocked(created, width: geometry.width, height: geometry.height, rate: rate)

        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_sRGB)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)

        let prepOK = VTCompressionSessionPrepareToEncodeFrames(created) == noErr
        let isHW = Self.queryUsingHardwareEncoder(created)
        if requireHW && (!prepOK || !isHW) { VTCompressionSessionInvalidate(created); return false }

        isHardwareSession = isHW; session = created; activeRate = rate; activeCodec = geometry.codec; sessionCreateCount += 1
        return true
    }

    private func applyRatePropertiesLocked(_ session: VTCompressionSession, width: Int, height: Int, rate: RateConfig) {
        let effective = max(Self.minLegibleBitrateBps(width: width, height: height), rate.bitrateBps)
        let maxBytesPerSec = Self.dataRateLimitBytesPerSecond(forBitrateBps: effective, width: width, height: height)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: rate.quality))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: effective < 10_000_000 ? effective : 0))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [NSNumber(value: maxBytesPerSec), NSNumber(value: 1.0)] as CFArray)
    }

    private func invalidateSessionLocked() {
        if let existing = session { VTCompressionSessionInvalidate(existing); session = nil }
        if let transfer = transferSession { VTPixelTransferSessionInvalidate(transfer); transferSession = nil }
        requestedGeometry = nil; activeRate = nil; scalePool = nil; scalePoolKey = (0, 0, 0); lastFrameHostTime = nil; lastPTSMs = 0
    }

    private func prepareFullRangeSRGBPixelBufferLocked(_ source: CVPixelBuffer, width: Int, height: Int, pixelFormat: OSType) -> CVPixelBuffer? {
        if transferSession == nil {
            var created: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &created) == noErr, let created else { return nil }
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Trim)
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_sRGB)
            VTSessionSetProperty(created, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
            transferSession = created
        }
        if scalePool == nil || scalePoolKey != (width, height, pixelFormat) {
            let bufferAttrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: pixelFormat, kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var createdPool: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey: 3] as CFDictionary,
                                          bufferAttrs as CFDictionary, &createdPool) == kCVReturnSuccess, let createdPool else { return nil }
            scalePool = createdPool; scalePoolKey = (width, height, pixelFormat)
        }
        guard let transfer = transferSession, let pool = scalePool else { return nil }
        var dstBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dstBuffer) == kCVReturnSuccess, let dstBuffer else { return nil }
        CVBufferSetAttachment(dstBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(dstBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(dstBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return VTPixelTransferSessionTransferImage(transfer, from: source, to: dstBuffer) == noErr ? dstBuffer : nil
    }

    private static func alignedTargetSize(srcW: Int, srcH: Int, maxLongEdge: Int) -> (Int, Int) {
        let longEdge = max(srcW, srcH)
        var w = srcW, h = srcH
        if maxLongEdge > 0 && longEdge > maxLongEdge {
            let ratio = Double(maxLongEdge) / Double(longEdge)
            w = Int((Double(srcW) * ratio).rounded()); h = Int((Double(srcH) * ratio).rounded())
        }
        return (max(16, w & ~3), max(16, h & ~3))
    }

    private static let compressionOutputCallback: VTCompressionOutputCallback = { _, refCon, status, _, sampleBuffer in
        guard let refCon else { return }
        let ctx = Unmanaged<EncodeContext>.fromOpaque(refCon).takeRetainedValue()
        defer { ctx.semaphore.signal() }
        guard status == noErr, let sampleBuffer,
              let converted = convertSampleBufferToAnnexB(sampleBuffer, codec: ctx.codec) else { return }
        ctx.result = EncodedVideoUnit(
            annexBData: converted.data, codec: ctx.codec, isKeyframe: converted.isKeyframe,
            isHardwareAccelerated: ctx.isHardware, width: ctx.width, height: ctx.height,
            encodeMs: max(0.05, (CFAbsoluteTimeGetCurrent() - ctx.startTime) * 1000.0)
        )
    }

    private static func convertSampleBufferToAnnexB(_ sampleBuffer: CMSampleBuffer, codec: HardwareVideoCodec) -> (data: Data, isKeyframe: Bool)? {
        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let notSync = attachments.first?[kCMSampleAttachmentKey_NotSync] as? Bool { isKeyframe = !notSync }

        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }

        var nalHeaderLength: Int32 = 4, paramCount = 0, lengthAtOffset = 0, totalLength = 0
        var dataPointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer, atOffset: 0, lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength, dataPointerOut: &dataPointer
        ) == kCMBlockBufferNoErr, totalLength > 0, let basePtr = dataPointer else { return nil }

        var contiguousCopy: [UInt8]?
        if lengthAtOffset < totalLength {
            var copy = [UInt8](repeating: 0, count: totalLength)
            let st = copy.withUnsafeMutableBytes { dst -> OSStatus in
                guard let b = dst.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
                return CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: totalLength, destination: b)
            }
            guard st == kCMBlockBufferNoErr else { return nil }
            contiguousCopy = copy
        }

        if codec.isHEVCFamily {
            _ = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                   parameterSetSizeOut: nil, parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: &nalHeaderLength)
        } else {
            _ = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                   parameterSetSizeOut: nil, parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: &nalHeaderLength)
        }

        let headerLen = max(1, Int(nalHeaderLength))
        func parseAndBuild(_ rawBytes: UnsafePointer<UInt8>) -> (data: Data, isKeyframe: Bool)? {
            var naluSlices: [(offset: Int, length: Int)] = []
            var scan = 0
            while scan + headerLen <= totalLength {
                var naluLen = 0
                for i in 0..<headerLen { naluLen = (naluLen << 8) | Int(rawBytes[scan + i]) }
                scan += headerLen
                guard naluLen > 0, scan + naluLen <= totalLength else { break }
                if codec.isHEVCFamily {
                    let nalType = (rawBytes[scan] >> 1) & 0x3F
                    if nalType == 19 || nalType == 20 || nalType == 21 { isKeyframe = true }
                } else if (rawBytes[scan] & 0x1F) == 5 { isKeyframe = true }
                naluSlices.append((scan, naluLen))
                scan += naluLen
            }
            guard !naluSlices.isEmpty else { return nil }

            var out = Data()
            out.reserveCapacity(totalLength + 192)
            if isKeyframe && paramCount > 0 {
                for idx in 0..<paramCount {
                    var ptr: UnsafePointer<UInt8>?; var size = 0
                    let st = codec.isHEVCFamily
                        ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(formatDesc, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                        : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    if st == noErr, let ptr, size > 0 { out.append(contentsOf: startCode); out.append(ptr, count: size) }
                }
            }
            for slice in naluSlices { out.append(contentsOf: startCode); out.append(rawBytes.advanced(by: slice.offset), count: slice.length) }
            return out.isEmpty ? nil : (out, isKeyframe)
        }

        if let copy = contiguousCopy {
            return copy.withUnsafeBufferPointer { $0.baseAddress.flatMap(parseAndBuild) }
        }
        return parseAndBuild(UnsafeRawPointer(basePtr).assumingMemoryBound(to: UInt8.self))
    }
}
