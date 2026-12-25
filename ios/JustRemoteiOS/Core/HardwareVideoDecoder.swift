import Compression
import CoreGraphics
@preconcurrency import CoreMedia
import Foundation
import ImageIO
import VideoToolbox
import os

public struct HEVCHardwareDecodeCapabilities: Sendable, Equatable {
    public let supports444: Bool
    public let supports42210: Bool
    public init(supports444: Bool, supports42210: Bool) { self.supports444 = supports444; self.supports42210 = supports42210 }
}

public enum DecodedVideoEvent: @unchecked Sendable {
    case videoSample(CMSampleBuffer, header: BinaryFrameHeader, decodeMs: Double)
    case crispTile(CGImage, header: BinaryFrameHeader, normalizedRect: CGRect, decodeMs: Double)
    case crispPatch(CGImage, header: BinaryFrameHeader, normalizedRect: CGRect, decodeMs: Double)
    case awaitingKeyframe(header: BinaryFrameHeader)
}

public final class HardwareVideoDecoder: @unchecked Sendable {
    private enum ActiveCodec: Equatable { case none, h264, hevc }

    private struct State: @unchecked Sendable {
        var activeCodec: ActiveCodec = .none
        var lastParameterSets: [Data] = []
        var formatDescription: CMVideoFormatDescription?
        var waitingForKeyframe = true
        var lastPresentationTime: CMTime = .invalid
        var activeCrispNormalizedRect: CGRect?
        var activeCrispFrameId: UInt32 = 0
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func invalidateCrispBacking(upToFrameId: UInt32? = nil) {
        stateLock.withLock { state in
            if let upToFrameId, state.activeCrispFrameId > upToFrameId { return }
            state.activeCrispNormalizedRect = nil
            state.activeCrispFrameId = 0
        }
    }

    public var hasActiveCrispBacking: Bool { stateLock.withLock { $0.activeCrispNormalizedRect != nil } }
    public var isWaitingForKeyframe: Bool { stateLock.withLock { $0.waitingForKeyframe } }

    public func reset(clearParameterSets: Bool = false) {
        stateLock.withLock { state in
            state.waitingForKeyframe = true
            guard clearParameterSets else { return }
            state.activeCodec = .none
            state.lastParameterSets = []
            state.formatDescription = nil
            state.lastPresentationTime = .invalid
            state.activeCrispNormalizedRect = nil
            state.activeCrispFrameId = 0
        }
    }

    public func decode(frame: ParsedBinaryFrame) -> DecodedVideoEvent? {
        let start = CFAbsoluteTimeGetCurrent()
        let header = frame.header
        switch header.frameType {
        case .h264Video:
            guard let sb = createSampleBuffer(fromAnnexB: frame.payload, encoding: header.encoding, isKeyframeHint: header.isKeyframe) else {
                return isWaitingForKeyframe ? .awaitingKeyframe(header: header) : nil
            }
            return .videoSample(sb, header: header, decodeMs: (CFAbsoluteTimeGetCurrent() - start) * 1000.0)

        case .crispTile:
            guard let image = Self.decodeCrispImage(from: frame.payload, encoding: header.encoding) else { return nil }
            let normRect = header.normalizedTileRect
            stateLock.withLock { $0.activeCrispNormalizedRect = normRect; $0.activeCrispFrameId = header.frameId }
            return .crispTile(image, header: header, normalizedRect: normRect, decodeMs: (CFAbsoluteTimeGetCurrent() - start) * 1000.0)

        case .dirtyRectPatch:
            guard header.encoding == .png || header.encoding == .qoiLzfse else { return nil }
            let patchNorm = header.normalizedTileRect
            let intersects = stateLock.withLock { s -> Bool in
                guard let c = s.activeCrispNormalizedRect, c.width > 0, c.height > 0 else { return false }
                return patchNorm.intersects(c)
            }
            guard intersects, let img = Self.decodeCrispImage(from: frame.payload, encoding: header.encoding) else { return nil }
            return .crispPatch(img, header: header, normalizedRect: patchNorm, decodeMs: (CFAbsoluteTimeGetCurrent() - start) * 1000.0)

        case .audioFrame, .clipboardImage, .micAudio:
            return nil
        }
    }

    // MARK: - Annex-B Scanner & Single-Pass SampleBuffer Builder

    public static func scanAnnexBNALURanges(baseAddress ptr: UnsafePointer<UInt8>, count: Int) -> [Range<Int>] {
        guard count >= 4 else { return [] }
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(6)
        var payloadStart: Int?
        var i = 0
        while i + 2 < count {
            if ptr[i] == 0 && ptr[i + 1] == 0 {
                let step = (i + 3 < count && ptr[i + 2] == 0 && ptr[i + 3] == 1) ? 4 : (ptr[i + 2] == 1 ? 3 : 0)
                if step > 0 {
                    if let s = payloadStart, i > s { ranges.append(s..<i) }
                    payloadStart = i + step
                    i += step
                    continue
                }
            }
            i += 1
        }
        if let s = payloadStart, count > s { ranges.append(s..<count) }
        return ranges
    }

    public static func extractAnnexBNALUs(from data: Data) -> [Data] {
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            return scanAnnexBNALURanges(baseAddress: ptr, count: data.count).map {
                Data(bytes: ptr.advanced(by: $0.lowerBound), count: $0.count)
            }
        }
    }

    private static func decodeCrispImage(from payload: Data, encoding: BinaryFrameEncoding) -> CGImage? {
        encoding == .qoiLzfse ? decodeQOILZFSE(from: payload) : decodeImage(from: payload)
    }

    public func createSampleBuffer(
        fromAnnexB annexBData: Data,
        encoding: BinaryFrameEncoding = .h264AnnexB,
        isKeyframeHint: Bool = false
    ) -> CMSampleBuffer? {
        let isHEVC = encoding == .hevcAnnexB
        let targetCodec: ActiveCodec = isHEVC ? .hevc : .h264
        guard annexBData.count >= (isHEVC ? 5 : 4) else { return nil }

        return annexBData.withUnsafeBytes { raw -> CMSampleBuffer? in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let ranges = Self.scanAnnexBNALURanges(baseAddress: ptr, count: annexBData.count)
            guard !ranges.isEmpty else { return nil }

            var vps: [Range<Int>] = [], sps: [Range<Int>] = [], pps: [Range<Int>] = []
            var sampleRanges: [Range<Int>] = []
            sampleRanges.reserveCapacity(ranges.count)
            var hasRandomAccess = false, vclCount = 0, totalPayloadBytes = 0

            for range in ranges {
                if isHEVC {
                    guard range.count >= 2 else { continue }
                    switch (ptr[range.lowerBound] >> 1) & 0x3F {
                    case 32: vps.append(range); continue
                    case 33: sps.append(range); continue
                    case 34: pps.append(range); continue
                    case 35...38: continue
                    case 16...21: hasRandomAccess = true; vclCount += 1
                    case 0...15, 22...31: vclCount += 1
                    default: break
                    }
                } else {
                    switch ptr[range.lowerBound] & 0x1F {
                    case 7: sps.append(range); continue
                    case 8: pps.append(range); continue
                    case 9...12: continue
                    case 5: hasRandomAccess = true; vclCount += 1
                    case 1...4: vclCount += 1
                    default: break
                    }
                }
                sampleRanges.append(range)
                totalPayloadBytes += 4 + range.count
            }

            guard vclCount > 0, !sampleRanges.isEmpty, totalPayloadBytes > 0 else { return nil }
            let hasCompleteParamSets = isHEVC ? (!vps.isEmpty && !sps.isEmpty && !pps.isEmpty) : (!sps.isEmpty && !pps.isEmpty)
            let isKeyframe = hasRandomAccess || (isKeyframeHint && hasCompleteParamSets)
            let paramRanges = isHEVC ? (vps + sps + pps) : (sps + pps)

            let (formatDesc, pts, allowed): (CMVideoFormatDescription?, CMTime, Bool) = stateLock.withLockUnchecked { state in
                if hasCompleteParamSets {
                    let changed = state.activeCodec != targetCodec || !Self.parameterSetsEqual(state.lastParameterSets, ptr: ptr, ranges: paramRanges)
                    if changed || state.formatDescription == nil,
                       let created = isHEVC ? Self.makeHEVCFormatDescription(ptr: ptr, parameterRanges: paramRanges)
                                            : Self.makeH264FormatDescription(ptr: ptr, parameterRanges: paramRanges) {
                        state.activeCodec = targetCodec
                        state.lastParameterSets = paramRanges.map { Data(bytes: ptr.advanced(by: $0.lowerBound), count: $0.count) }
                        state.formatDescription = created
                    }
                }
                guard state.activeCodec == targetCodec, let desc = state.formatDescription else { return (nil, .invalid, false) }
                if state.waitingForKeyframe {
                    guard isKeyframe else { return (nil, .invalid, false) }
                    state.waitingForKeyframe = false
                }
                return (desc, Self.nextHostPresentationTime(last: &state.lastPresentationTime), true)
            }

            guard allowed, let formatDesc else { return nil }
            return Self.buildSinglePassSampleBuffer(
                sourcePointer: ptr, sampleRanges: sampleRanges, totalPayloadBytes: totalPayloadBytes,
                formatDescription: formatDesc, pts: pts, isKeyframe: isKeyframe
            )
        }
    }

    private static func buildSinglePassSampleBuffer(
        sourcePointer ptr: UnsafePointer<UInt8>,
        sampleRanges: [Range<Int>],
        totalPayloadBytes: Int,
        formatDescription: CMVideoFormatDescription,
        pts: CMTime,
        isKeyframe: Bool
    ) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: totalPayloadBytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: totalPayloadBytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &blockBuffer
        ) == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        var rawDstPtr: UnsafeMutablePointer<CChar>?
        var lengthAtOffset = 0, totalLength = 0
        guard CMBlockBufferGetDataPointer(
            blockBuffer, atOffset: 0, lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength, dataPointerOut: &rawDstPtr
        ) == kCMBlockBufferNoErr, let dstChar = rawDstPtr, lengthAtOffset >= totalPayloadBytes else { return nil }

        let dst = UnsafeMutableRawPointer(dstChar).assumingMemoryBound(to: UInt8.self)
        var cursor = 0
        for range in sampleRanges {
            var naluLenBE = UInt32(range.count).bigEndian
            memcpy(dst.advanced(by: cursor), &naluLenBE, 4)
            cursor += 4
            memcpy(dst.advanced(by: cursor), ptr.advanced(by: range.lowerBound), range.count)
            cursor += range.count
        }

        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sampleSize = totalPayloadBytes
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, formatDescription: formatDescription,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(isKeyframe ? kCFBooleanFalse : kCFBooleanTrue).toOpaque()
            )
        }
        return sampleBuffer
    }

    private static func nextHostPresentationTime(last: inout CMTime) -> CMTime {
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        let pts = (last.isValid && CMTimeCompare(hostNow, last) <= 0)
            ? CMTimeAdd(last, CMTime(value: 1, timescale: 1_000_000))
            : hostNow
        last = pts
        return pts
    }

    private static func makeSRGBFullRangeColorExtensions() -> [CFString: Any] {
        [
            kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
            kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_sRGB,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
            kCMFormatDescriptionExtension_FullRangeVideo: kCFBooleanTrue as Any
        ]
    }

    private static func makeH264FormatDescription(ptr: UnsafePointer<UInt8>, parameterRanges: [Range<Int>]) -> CMVideoFormatDescription? {
        guard parameterRanges.count >= 2 else { return nil }
        var rawDesc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault, parameterSetCount: parameterRanges.count,
            parameterSetPointers: parameterRanges.map { ptr.advanced(by: $0.lowerBound) },
            parameterSetSizes: parameterRanges.map(\.count), nalUnitHeaderLength: 4, formatDescriptionOut: &rawDesc
        )
        guard status == noErr, let baseDesc = rawDesc else { return nil }
        let dims = CMVideoFormatDescriptionGetDimensions(baseDesc)
        var merged = makeSRGBFullRangeColorExtensions()
        if let existing = CMFormatDescriptionGetExtensions(baseDesc) as? [CFString: Any] {
            for (k, v) in existing where merged[k] == nil { merged[k] = v }
        }
        var colorMatched: CMVideoFormatDescription?
        let st = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_H264,
            width: dims.width, height: dims.height, extensions: merged as CFDictionary, formatDescriptionOut: &colorMatched
        )
        return (st == noErr ? colorMatched : nil) ?? baseDesc
    }

    private static func makeHEVCFormatDescription(ptr: UnsafePointer<UInt8>, parameterRanges: [Range<Int>]) -> CMVideoFormatDescription? {
        guard parameterRanges.count >= 3 else { return nil }
        var formatDesc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            allocator: kCFAllocatorDefault, parameterSetCount: parameterRanges.count,
            parameterSetPointers: parameterRanges.map { ptr.advanced(by: $0.lowerBound) },
            parameterSetSizes: parameterRanges.map(\.count), nalUnitHeaderLength: 4,
            extensions: makeSRGBFullRangeColorExtensions() as CFDictionary, formatDescriptionOut: &formatDesc
        )
        return status == noErr ? formatDesc : nil
    }

    private static func parameterSetsEqual(_ cached: [Data], ptr: UnsafePointer<UInt8>, ranges: [Range<Int>]) -> Bool {
        guard cached.count == ranges.count else { return false }
        return zip(cached, ranges).allSatisfy { data, range in
            data.count == range.count && data.withUnsafeBytes { raw in
                raw.baseAddress.map { memcmp($0, ptr.advanced(by: range.lowerBound), range.count) == 0 } ?? false
            }
        }
    }

    // MARK: - Hardware HEVC RExt Probe

    private static let hevc444ProbeBase64 =
        "AAAAAUABDAH//wQIAAADAL4IAAADAAAeFwJAAAAAAUIBAQQIAAADAL4IAAADAAAekAKECDgJGDHEC9yLIpf+XP4n9TcBDQEAgAAAAAFEAcBy8FMkAAAAAU4BBTJHVkrcXExDP5TvxRE80UOoAQAAAwABAwAAAwABAgAAhwALAAADAAADAACt8gwDkT8BDf////+AAAAAASgBrxCJkPTxC0wMnN2RCCAAATuRuB1v9NlYgA=="
    private static let hevc42210ProbeBase64 =
        "AAAAAUABDAH//wQIAAADAL0IAAADAAAeFwJAAAAAAUIBAQQIAAADAL0IAAADAAAesBQgQcCTBi2IF7kWRS/8ufxP6m4CGgIBAAAAAUQBwHLwUyQAAAABTgEFMkdWStxcTEM/lO/FETzRQ6gBAAADAAEDAAADAAECAACHAAsAAAMAAAMAAK38DAORPwEN/////4AAAAABKAGvEIsI9JEZ7ezI9pm7JUNWBaAAAZmQGFOODz095/Q="

    private static let hwCapsLock = OSAllocatedUnfairLock<HEVCHardwareDecodeCapabilities?>(initialState: nil)

    public static func warmUpHardwareDecodeCapabilities() {
        if hwCapsLock.withLock({ $0 != nil }) { return }
        DispatchQueue.global(qos: .utility).async { _ = hardwareDecodeCapabilities() }
    }

    public static func hardwareDecodeCapabilities() -> HEVCHardwareDecodeCapabilities {
        if let cached = hwCapsLock.withLock({ $0 }) { return cached }
        let result = HEVCHardwareDecodeCapabilities(
            supports444: probeHEVCHardwareDecode(annexBBase64: hevc444ProbeBase64),
            supports42210: probeHEVCHardwareDecode(annexBBase64: hevc42210ProbeBase64)
        )
        hwCapsLock.withLock { if $0 == nil { $0 = result } }
        return result
    }

    public static func probeHEVCHardwareDecode(annexBBase64: String) -> Bool {
        guard let annexB = Data(base64Encoded: annexBBase64), !annexB.isEmpty,
              let sampleBuffer = HardwareVideoDecoder().createSampleBuffer(fromAnnexB: annexB, encoding: .hevcAnnexB, isKeyframeHint: true),
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else { return false }

        let spec: [CFString: Any] = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: kCFBooleanTrue as Any]
        var sessionOut: VTDecompressionSession?
        guard VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: formatDesc,
            decoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
            outputCallback: nil, decompressionSessionOut: &sessionOut
        ) == noErr, let session = sessionOut else { return false }
        defer { VTDecompressionSessionInvalidate(session) }

        let decodedState = OSAllocatedUnfairLock(initialState: false)
        var infoFlags = VTDecodeInfoFlags()
        guard VTDecompressionSessionDecodeFrame(session, sampleBuffer: sampleBuffer, flags: [], infoFlagsOut: &infoFlags, outputHandler: { status, _, imageBuffer, _, _ in
            if status == noErr, imageBuffer != nil { decodedState.withLock { $0 = true } }
        }) == noErr else { return false }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard decodedState.withLock({ $0 }) else { return false }

        var rawVal: Unmanaged<CFTypeRef>?
        let propStatus = withUnsafeMutablePointer(to: &rawVal) { ptr in
            VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                  allocator: kCFAllocatorDefault, valueOut: UnsafeMutableRawPointer(ptr))
        }
        return propStatus == noErr && (rawVal?.takeRetainedValue() as? Bool) == true
    }

    // MARK: - Lossless QOI + LZFSE & ImageIO Decoding

    private static let maxQOIBytes = 64_000_000
    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private static func readBE32(_ ptr: UnsafePointer<UInt8>, at offset: Int) -> Int {
        Int((UInt32(ptr[offset]) << 24) | (UInt32(ptr[offset + 1]) << 16) | (UInt32(ptr[offset + 2]) << 8) | UInt32(ptr[offset + 3]))
    }

    public static func decodeQOILZFSE(from data: Data) -> CGImage? {
        guard data.count > 4 else { return nil }
        let uncompressedLen = data.withUnsafeBytes { raw in
            raw.baseAddress.map { readBE32($0.assumingMemoryBound(to: UInt8.self), at: 0) } ?? 0
        }
        guard uncompressedLen >= 22, uncompressedLen <= maxQOIBytes else { return nil }

        var qoiBytes = [UInt8](repeating: 0, count: uncompressedLen)
        let decodedLen = data.withUnsafeBytes { srcRaw -> Int in
            guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return qoiBytes.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstPtr = dstBuf.baseAddress else { return 0 }
                return compression_decode_buffer(dstPtr, uncompressedLen, srcBase.advanced(by: 4), data.count - 4, nil, COMPRESSION_LZFSE)
            }
        }
        guard decodedLen == uncompressedLen else { return nil }
        return qoiBytes.withUnsafeBufferPointer { decodeQOI($0) }
    }

    private static func decodeQOI(_ qoi: UnsafeBufferPointer<UInt8>) -> CGImage? {
        let count = qoi.count
        guard count >= 22, let base = qoi.baseAddress,
              qoi[0] == 0x71, qoi[1] == 0x6F, qoi[2] == 0x69, qoi[3] == 0x66 else { return nil }

        let width = readBE32(base, at: 4), height = readBE32(base, at: 8)
        let channels = qoi[12], colorspace = qoi[13]
        guard width > 0, height > 0, width <= 16384, height <= 16384,
              (channels == 3 || channels == 4), (colorspace == 0 || colorspace == 1) else { return nil }
        let (pixelCount, ovP) = width.multipliedReportingOverflow(by: height)
        let (byteCount, ovB) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !ovP, !ovB, byteCount > 0, byteCount <= maxQOIBytes else { return nil }

        let chunksEnd = count - 8
        guard qoi[chunksEnd..<(count - 1)].allSatisfy({ $0 == 0 }) && qoi[count - 1] == 1 else { return nil }

        var rgbaData = Data(count: byteCount)
        let ok = rgbaData.withUnsafeMutableBytes { outRaw -> Bool in
            guard let out = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            var index = [UInt8](repeating: 0, count: 64 * 4)
            var r: UInt8 = 0, g: UInt8 = 0, b: UInt8 = 0, a: UInt8 = 255
            var run = 0, pos = 14, dst = 0

            while dst < byteCount {
                if run > 0 {
                    run -= 1
                } else {
                    guard pos < chunksEnd else { return false }
                    let b1 = qoi[pos]; pos += 1
                    if b1 == 0xFE {
                        guard pos + 3 <= chunksEnd else { return false }
                        r = qoi[pos]; g = qoi[pos + 1]; b = qoi[pos + 2]; pos += 3
                    } else if b1 == 0xFF {
                        guard pos + 4 <= chunksEnd else { return false }
                        r = qoi[pos]; g = qoi[pos + 1]; b = qoi[pos + 2]; a = qoi[pos + 3]; pos += 4
                    } else {
                        switch b1 & 0xC0 {
                        case 0x00:
                            let idx = Int(b1 & 0x3F) * 4
                            r = index[idx]; g = index[idx + 1]; b = index[idx + 2]; a = index[idx + 3]
                        case 0x40:
                            r = r &+ UInt8(bitPattern: Int8((b1 >> 4) & 0x03) &- 2)
                            g = g &+ UInt8(bitPattern: Int8((b1 >> 2) & 0x03) &- 2)
                            b = b &+ UInt8(bitPattern: Int8(b1 & 0x03) &- 2)
                        case 0x80:
                            guard pos < chunksEnd else { return false }
                            let b2 = qoi[pos]; pos += 1
                            let vg = Int8(b1 & 0x3F) &- 32
                            r = r &+ UInt8(bitPattern: vg &+ (Int8((b2 >> 4) & 0x0F) &- 8))
                            g = g &+ UInt8(bitPattern: vg)
                            b = b &+ UInt8(bitPattern: vg &+ (Int8(b2 & 0x0F) &- 8))
                        default:
                            run = Int(b1 & 0x3F)
                        }
                    }
                    let h = ((Int(r) * 3 + Int(g) * 5 + Int(b) * 7 + Int(a) * 11) & 63) * 4
                    index[h] = r; index[h + 1] = g; index[h + 2] = b; index[h + 3] = a
                }
                out[dst] = r; out[dst + 1] = g; out[dst + 2] = b; out[dst + 3] = a; dst += 4
            }
            return true
        }
        guard ok, let provider = CGDataProvider(data: rgbaData as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: sRGBColorSpace, bitmapInfo: bitmapInfo, provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    public static func decodeImage(from data: Data) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
