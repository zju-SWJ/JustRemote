import CoreGraphics
@preconcurrency import CoreMedia
import Foundation
import ImageIO
import os

// MARK: - Decoded Frame Output

public enum DecodedVideoEvent: @unchecked Sendable {
    case videoSample(CMSampleBuffer, header: BinaryFrameHeader, decodeMs: Double)
    case crispTile(CGImage, header: BinaryFrameHeader, normalizedRect: CGRect, decodeMs: Double)
    case crispPatch(CGImage, header: BinaryFrameHeader, normalizedRect: CGRect, decodeMs: Double)
    case awaitingKeyframe(header: BinaryFrameHeader)
}

// MARK: - Zero-Allocation Single-Pass Hardware H.264 & HEVC Annex-B -> AVCC/HVCC Decoder

/// Converts incoming Annex-B H.264 (`encoding == .h264AnnexB`) and HEVC (`encoding == .hevcAnnexB`)
/// access units into length-prefixed `CMSampleBuffer`s in a **single zero-allocation pass** directly
/// into `CMBlockBufferGetDataPointer`, ready for `AVSampleBufferDisplayLayer.sampleBufferRenderer`.
/// Also decodes Retina lossless PNG crisp tiles (`frameType == .crispTile`) and JPEG/dirty-rect
/// fallback frames via hardware-backed `ImageIO`.
public final class HardwareVideoDecoder: @unchecked Sendable {
    private enum ActiveCodec: Equatable {
        case none
        case h264
        case hevc
    }

    private struct State: @unchecked Sendable {
        var activeCodec: ActiveCodec = .none
        var lastParameterSets: [Data] = []
        var formatDescription: CMVideoFormatDescription?
        var waitingForKeyframe: Bool = true
        var lastPresentationTime: CMTime = .invalid
        var activeCrispNormalizedRect: CGRect?
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Clears the tracked crisp tile rect (call when full-motion video replaces the crisp layer).
    public func invalidateCrispBacking() {
        stateLock.withLock { state in
            state.activeCrispNormalizedRect = nil
        }
    }

    /// Resets parameter sets (optionally) and requires a clean IDR/IRAP keyframe before emitting further samples.
    /// Call on reconnect, target switch, or `AVSampleBufferVideoRenderer.requiresFlushToResumeDecoding`.
    public func reset(clearParameterSets: Bool = false) {
        stateLock.withLock { state in
            state.waitingForKeyframe = true
            if clearParameterSets {
                state.activeCodec = .none
                state.lastParameterSets = []
                state.formatDescription = nil
                state.lastPresentationTime = .invalid
                state.activeCrispNormalizedRect = nil
            }
        }
    }

    /// Indicates whether the decoder is currently waiting for a clean keyframe.
    public var isWaitingForKeyframe: Bool {
        stateLock.withLock { $0.waitingForKeyframe }
    }

    /// Decodes any `ParsedBinaryFrame` (`frameType` 2/3/4, H.264/HEVC/PNG) into a render-ready `DecodedVideoEvent`.
    public func decode(frame: ParsedBinaryFrame) -> DecodedVideoEvent? {
        let start = CFAbsoluteTimeGetCurrent()
        let header = frame.header

        switch header.frameType {
        case .h264Video:
            let sampleBuffer: CMSampleBuffer?
            if header.encoding == .hevcAnnexB {
                sampleBuffer = createHEVCSampleBuffer(
                    fromAnnexB: frame.payload,
                    isKeyframeHint: header.isKeyframe
                )
            } else {
                sampleBuffer = createSampleBuffer(
                    fromAnnexB: frame.payload,
                    isKeyframeHint: header.isKeyframe
                )
            }
            guard let sampleBuffer else {
                return isWaitingForKeyframe ? .awaitingKeyframe(header: header) : nil
            }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return .videoSample(sampleBuffer, header: header, decodeMs: ms)

        case .crispTile:
            guard let image = Self.decodeImage(from: frame.payload) else { return nil }
            let normRect = header.normalizedTileRect
            stateLock.withLock { $0.activeCrispNormalizedRect = normRect }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return .crispTile(image, header: header, normalizedRect: normRect, decodeMs: ms)

        case .dirtyRectPatch:
            guard header.encoding == .png else { return nil }
            let patchNorm = header.normalizedTileRect
            let intersectsActiveCrisp = stateLock.withLock { state -> Bool in
                guard let crispNorm = state.activeCrispNormalizedRect,
                      crispNorm.width > 0, crispNorm.height > 0 else {
                    return false
                }
                return patchNorm.intersects(crispNorm)
            }
            guard intersectsActiveCrisp,
                  let patchImage = Self.decodeImage(from: frame.payload) else {
                return nil
            }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return .crispPatch(
                patchImage,
                header: header,
                normalizedRect: patchNorm,
                decodeMs: ms
            )

        case .audioFrame, .clipboardImage:
            return nil
        }
    }

    // MARK: - Zero-Allocation Annex-B Start-Code Scanner

    /// Scans an Annex-B byte buffer and returns exact byte `Range<Int>` slices for each NALU payload
    /// (zero `Data` copies; supports both 4-byte `00 00 00 01` and 3-byte `00 00 01` start codes).
    public static func scanAnnexBNALURanges(
        baseAddress ptr: UnsafePointer<UInt8>,
        count: Int
    ) -> [Range<Int>] {
        guard count >= 4 else { return [] }

        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(6)

        var currentPayloadStart: Int? = nil
        var i = 0
        while i + 2 < count {
            if ptr[i] == 0x00 && ptr[i + 1] == 0x00 {
                if i + 3 < count && ptr[i + 2] == 0x00 && ptr[i + 3] == 0x01 {
                    if let start = currentPayloadStart, i > start {
                        ranges.append(start..<i)
                    }
                    currentPayloadStart = i + 4
                    i += 4
                    continue
                } else if ptr[i + 2] == 0x01 {
                    if let start = currentPayloadStart, i > start {
                        ranges.append(start..<i)
                    }
                    currentPayloadStart = i + 3
                    i += 3
                    continue
                }
            }
            i += 1
        }

        if let start = currentPayloadStart, count > start {
            ranges.append(start..<count)
        }
        return ranges
    }

    /// Convenience helper returning NALU slices (primarily for inspection & unit tests).
    public static func extractAnnexBNALUs(from data: Data) -> [Data] {
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            let ranges = scanAnnexBNALURanges(baseAddress: ptr, count: data.count)
            return ranges.map { range in
                Data(bytes: ptr.advanced(by: range.lowerBound), count: range.count)
            }
        }
    }

    // MARK: - Single-Pass H.264 Annex-B -> AVCC SampleBuffer

    /// Converts an Annex-B H.264 access unit into an AVCC `CMSampleBuffer` with a single direct write
    /// into `CMBlockBufferGetDataPointer` (zero intermediate NALU or AVCC heap copies).
    public func createSampleBuffer(
        fromAnnexB annexBData: Data,
        isKeyframeHint: Bool = false
    ) -> CMSampleBuffer? {
        let count = annexBData.count
        guard count >= 4 else { return nil }

        return annexBData.withUnsafeBytes { raw -> CMSampleBuffer? in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let ranges = Self.scanAnnexBNALURanges(baseAddress: ptr, count: count)
            guard !ranges.isEmpty else { return nil }

            var spsRanges: [Range<Int>] = []
            var ppsRanges: [Range<Int>] = []
            var hasIDR = false
            var vclCount = 0
            var sampleRanges: [Range<Int>] = []
            sampleRanges.reserveCapacity(ranges.count)
            var totalAVCCBytes = 0

            for range in ranges {
                let nalType = ptr[range.lowerBound] & 0x1F
                switch nalType {
                case 7: // SPS
                    spsRanges.append(range)
                case 8: // PPS
                    ppsRanges.append(range)
                case 9, 10, 11, 12: // AUD / End-of-Seq / End-of-Stream / Filler — skip
                    continue
                case 5: // IDR slice (VCL)
                    hasIDR = true
                    vclCount += 1
                    sampleRanges.append(range)
                    totalAVCCBytes += 4 + range.count
                case 1...4: // Non-IDR VCL slices
                    vclCount += 1
                    sampleRanges.append(range)
                    totalAVCCBytes += 4 + range.count
                default:
                    // SEI (6), etc.
                    sampleRanges.append(range)
                    totalAVCCBytes += 4 + range.count
                }
            }

            guard vclCount > 0, !sampleRanges.isEmpty, totalAVCCBytes > 0 else { return nil }

            let isKeyframe = hasIDR || (isKeyframeHint && !spsRanges.isEmpty && !ppsRanges.isEmpty)
            let paramRanges = spsRanges + ppsRanges
            let hasCompleteParamSets = !spsRanges.isEmpty && !ppsRanges.isEmpty

            let (formatDesc, pts, allowed): (CMVideoFormatDescription?, CMTime, Bool) = stateLock.withLockUnchecked { state in
                if hasCompleteParamSets {
                    let changed = state.activeCodec != .h264
                        || !Self.parameterSetsEqual(state.lastParameterSets, ptr: ptr, ranges: paramRanges)

                    if changed || state.formatDescription == nil {
                        if let created = Self.makeH264FormatDescription(ptr: ptr, parameterRanges: paramRanges) {
                            state.activeCodec = .h264
                            state.lastParameterSets = paramRanges.map {
                                Data(bytes: ptr.advanced(by: $0.lowerBound), count: $0.count)
                            }
                            state.formatDescription = created
                        }
                    }
                }

                guard state.activeCodec == .h264, let desc = state.formatDescription else {
                    return (nil, .invalid, false)
                }

                if state.waitingForKeyframe {
                    guard isKeyframe else { return (nil, .invalid, false) }
                    state.waitingForKeyframe = false
                }

                let presentationTime = Self.nextHostPresentationTime(last: &state.lastPresentationTime)
                return (desc, presentationTime, true)
            }

            guard allowed, let formatDesc else { return nil }

            return Self.buildSinglePassSampleBuffer(
                sourcePointer: ptr,
                sampleRanges: sampleRanges,
                totalPayloadBytes: totalAVCCBytes,
                formatDescription: formatDesc,
                pts: pts,
                isKeyframe: isKeyframe
            )
        }
    }

    // MARK: - Single-Pass HEVC Annex-B -> HVCC SampleBuffer

    /// Converts an Annex-B HEVC (`encoding == .hevcAnnexB`) access unit with inline VPS (`32`),
    /// SPS (`33`), and PPS (`34`) into an HVCC `CMSampleBuffer` in a single zero-allocation pass.
    public func createHEVCSampleBuffer(
        fromAnnexB annexBData: Data,
        isKeyframeHint: Bool = false
    ) -> CMSampleBuffer? {
        let count = annexBData.count
        guard count >= 5 else { return nil }

        return annexBData.withUnsafeBytes { raw -> CMSampleBuffer? in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let ranges = Self.scanAnnexBNALURanges(baseAddress: ptr, count: count)
            guard !ranges.isEmpty else { return nil }

            var vpsRanges: [Range<Int>] = []
            var spsRanges: [Range<Int>] = []
            var ppsRanges: [Range<Int>] = []
            var hasIRAP = false
            var vclCount = 0
            var sampleRanges: [Range<Int>] = []
            sampleRanges.reserveCapacity(ranges.count)
            var totalHVCCBytes = 0

            for range in ranges {
                guard range.count >= 2 else { continue }
                let nalType = (ptr[range.lowerBound] >> 1) & 0x3F
                switch nalType {
                case 32: // VPS
                    vpsRanges.append(range)
                case 33: // SPS
                    spsRanges.append(range)
                case 34: // PPS
                    ppsRanges.append(range)
                case 35, 36, 37, 38: // AUD / EOS / EOB / FD — skip
                    continue
                case 16...21: // BLA / IDR / CRA IRAP keyframe slices (VCL)
                    hasIRAP = true
                    vclCount += 1
                    sampleRanges.append(range)
                    totalHVCCBytes += 4 + range.count
                case 0...15, 22...31: // Other VCL slices
                    vclCount += 1
                    sampleRanges.append(range)
                    totalHVCCBytes += 4 + range.count
                default:
                    // SEI (39/40), etc.
                    sampleRanges.append(range)
                    totalHVCCBytes += 4 + range.count
                }
            }

            guard vclCount > 0, !sampleRanges.isEmpty, totalHVCCBytes > 0 else { return nil }

            let hasCompleteParamSets = !vpsRanges.isEmpty && !spsRanges.isEmpty && !ppsRanges.isEmpty
            let isKeyframe = hasIRAP || (isKeyframeHint && hasCompleteParamSets)
            let paramRanges = vpsRanges + spsRanges + ppsRanges

            let (formatDesc, pts, allowed): (CMVideoFormatDescription?, CMTime, Bool) = stateLock.withLockUnchecked { state in
                if hasCompleteParamSets {
                    let changed = state.activeCodec != .hevc
                        || !Self.parameterSetsEqual(state.lastParameterSets, ptr: ptr, ranges: paramRanges)

                    if changed || state.formatDescription == nil {
                        if let created = Self.makeHEVCFormatDescription(ptr: ptr, parameterRanges: paramRanges) {
                            state.activeCodec = .hevc
                            state.lastParameterSets = paramRanges.map {
                                Data(bytes: ptr.advanced(by: $0.lowerBound), count: $0.count)
                            }
                            state.formatDescription = created
                        }
                    }
                }

                guard state.activeCodec == .hevc, let desc = state.formatDescription else {
                    return (nil, .invalid, false)
                }

                if state.waitingForKeyframe {
                    guard isKeyframe else { return (nil, .invalid, false) }
                    state.waitingForKeyframe = false
                }

                let presentationTime = Self.nextHostPresentationTime(last: &state.lastPresentationTime)
                return (desc, presentationTime, true)
            }

            guard allowed, let formatDesc else { return nil }

            return Self.buildSinglePassSampleBuffer(
                sourcePointer: ptr,
                sampleRanges: sampleRanges,
                totalPayloadBytes: totalHVCCBytes,
                formatDescription: formatDesc,
                pts: pts,
                isKeyframe: isKeyframe
            )
        }
    }

    // MARK: - Shared Single-Pass Direct `CMBlockBuffer` Writer

    private static func buildSinglePassSampleBuffer(
        sourcePointer ptr: UnsafePointer<UInt8>,
        sampleRanges: [Range<Int>],
        totalPayloadBytes: Int,
        formatDescription: CMVideoFormatDescription,
        pts: CMTime,
        isKeyframe: Bool
    ) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalPayloadBytes,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalPayloadBytes,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else {
            return nil
        }

        // Write 4-byte Big-Endian NALU lengths + NALU payloads directly into CMBlockBuffer memory!
        var rawDstPtr: UnsafeMutablePointer<CChar>?
        var lengthAtOffset: Int = 0
        var totalLength: Int = 0
        let ptrStatus = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: &lengthAtOffset,
            totalLengthOut: &totalLength,
            dataPointerOut: &rawDstPtr
        )
        guard ptrStatus == kCMBlockBufferNoErr,
              let dstChar = rawDstPtr,
              lengthAtOffset >= totalPayloadBytes else {
            return nil
        }

        let dst = UnsafeMutableRawPointer(dstChar).assumingMemoryBound(to: UInt8.self)
        var cursor = 0
        for range in sampleRanges {
            let naluLen = UInt32(range.count)
            dst[cursor] = UInt8((naluLen >> 24) & 0xFF)
            dst[cursor + 1] = UInt8((naluLen >> 16) & 0xFF)
            dst[cursor + 2] = UInt8((naluLen >> 8) & 0xFF)
            dst[cursor + 3] = UInt8(naluLen & 0xFF)
            cursor += 4

            memcpy(dst.advanced(by: cursor), ptr.advanced(by: range.lowerBound), range.count)
            cursor += range.count
        }

        // Strictly monotonic host-clock PTS aligned with `AVSampleBufferDisplayLayer.controlTimebase`
        // (`CMClockGetHostTimeClock()`, rate 1.0) so inline PiP renders live frames with zero
        // `DisplayImmediately` conflict (Apple AVSampleBufferVideoRenderer.h:124).
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleSize = totalPayloadBytes
        var sampleBuffer: CMSampleBuffer?

        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            return nil
        }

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
        let pts: CMTime
        if last.isValid && CMTimeCompare(hostNow, last) <= 0 {
            pts = CMTimeAdd(last, CMTime(value: 1, timescale: 1_000_000))
        } else {
            pts = hostNow
        }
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

    private static func makeH264FormatDescription(
        ptr: UnsafePointer<UInt8>,
        parameterRanges: [Range<Int>]
    ) -> CMVideoFormatDescription? {
        guard parameterRanges.count >= 2 else { return nil }
        var rawDesc: CMVideoFormatDescription?
        let pointers: [UnsafePointer<UInt8>] = parameterRanges.map { ptr.advanced(by: $0.lowerBound) }
        let sizes: [Int] = parameterRanges.map(\.count)
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: parameterRanges.count,
            parameterSetPointers: pointers,
            parameterSetSizes: sizes,
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &rawDesc
        )
        guard status == noErr, let baseDesc = rawDesc else { return nil }

        // Merge the avcC atom with full-range sRGB extensions so H.264 fallback matches
        // macOS 420f sRGB & crisp PNG tiles 1:1 with zero gamma/range shift.
        let dims = CMVideoFormatDescriptionGetDimensions(baseDesc)
        var mergedExtensions: [CFString: Any] = Self.makeSRGBFullRangeColorExtensions()
        if let existing = CMFormatDescriptionGetExtensions(baseDesc) as? [CFString: Any] {
            for (k, v) in existing where mergedExtensions[k] == nil {
                mergedExtensions[k] = v
            }
        }
        var colorMatchedDesc: CMVideoFormatDescription?
        let createStatus = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_H264,
            width: dims.width,
            height: dims.height,
            extensions: mergedExtensions as CFDictionary,
            formatDescriptionOut: &colorMatchedDesc
        )
        if createStatus == noErr, let colorMatchedDesc {
            return colorMatchedDesc
        }
        return baseDesc
    }

    private static func makeHEVCFormatDescription(
        ptr: UnsafePointer<UInt8>,
        parameterRanges: [Range<Int>]
    ) -> CMVideoFormatDescription? {
        guard parameterRanges.count >= 3 else { return nil }
        var formatDesc: CMVideoFormatDescription?
        let pointers: [UnsafePointer<UInt8>] = parameterRanges.map { ptr.advanced(by: $0.lowerBound) }
        let sizes: [Int] = parameterRanges.map(\.count)

        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: parameterRanges.count,
            parameterSetPointers: pointers,
            parameterSetSizes: sizes,
            nalUnitHeaderLength: 4,
            extensions: Self.makeSRGBFullRangeColorExtensions() as CFDictionary,
            formatDescriptionOut: &formatDesc
        )
        guard status == noErr else { return nil }
        return formatDesc
    }

    private static func parameterSetsEqual(
        _ cached: [Data],
        ptr: UnsafePointer<UInt8>,
        ranges: [Range<Int>]
    ) -> Bool {
        guard cached.count == ranges.count else { return false }
        for (data, range) in zip(cached, ranges) {
            guard data.count == range.count else { return false }
            let equal = data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                return memcmp(base, ptr.advanced(by: range.lowerBound), range.count) == 0
            }
            if !equal { return false }
        }
        return true
    }

    // MARK: - ImageIO Fast PNG / JPEG Decoding & Dirty-Rect Composition

    public static func decodeImage(from data: Data) -> CGImage? {
        guard !data.isEmpty else { return nil }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let imageOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, imageOptions as CFDictionary)
    }
}
