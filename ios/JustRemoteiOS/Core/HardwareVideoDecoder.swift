import Compression
import CoreGraphics
@preconcurrency import CoreMedia
import Foundation
import ImageIO
import VideoToolbox
import os

// MARK: - Runtime Hardware HEVC RExt Capabilities

public struct HEVCHardwareDecodeCapabilities: Sendable, Equatable {
    public let supports444: Bool
    public let supports42210: Bool

    public init(supports444: Bool, supports42210: Bool) {
        self.supports444 = supports444
        self.supports42210 = supports42210
    }
}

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
        var activeCrispFrameId: UInt32 = 0
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Clears the tracked crisp tile rect (call when full-motion video replaces the crisp layer).
    /// When `upToFrameId` is provided, preserves any newer crisp tile already decoded on `decodeQueue`.
    public func invalidateCrispBacking(upToFrameId: UInt32? = nil) {
        stateLock.withLock { state in
            if let upToFrameId, state.activeCrispFrameId > upToFrameId {
                return
            }
            state.activeCrispNormalizedRect = nil
            state.activeCrispFrameId = 0
        }
    }

    public var hasActiveCrispBacking: Bool {
        stateLock.withLock { $0.activeCrispNormalizedRect != nil }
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
                state.activeCrispFrameId = 0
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
            let sampleBuffer = createSampleBuffer(
                fromAnnexB: frame.payload,
                encoding: header.encoding,
                isKeyframeHint: header.isKeyframe
            )
            guard let sampleBuffer else {
                return isWaitingForKeyframe ? .awaitingKeyframe(header: header) : nil
            }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return .videoSample(sampleBuffer, header: header, decodeMs: ms)

        case .crispTile:
            guard let image = Self.decodeCrispImage(from: frame.payload, encoding: header.encoding) else {
                return nil
            }
            let normRect = header.normalizedTileRect
            stateLock.withLock { state in
                state.activeCrispNormalizedRect = normRect
                state.activeCrispFrameId = header.frameId
            }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return .crispTile(image, header: header, normalizedRect: normRect, decodeMs: ms)

        case .dirtyRectPatch:
            guard header.encoding == .png || header.encoding == .qoiLzfse else { return nil }
            let patchNorm = header.normalizedTileRect
            let intersectsActiveCrisp = stateLock.withLock { state -> Bool in
                guard let crispNorm = state.activeCrispNormalizedRect,
                      crispNorm.width > 0, crispNorm.height > 0 else {
                    return false
                }
                return patchNorm.intersects(crispNorm)
            }
            guard intersectsActiveCrisp,
                  let patchImage = Self.decodeCrispImage(from: frame.payload, encoding: header.encoding) else {
                return nil
            }
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            return .crispPatch(
                patchImage,
                header: header,
                normalizedRect: patchNorm,
                decodeMs: ms
            )

        case .audioFrame, .clipboardImage, .micAudio:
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

    // MARK: - Single-Pass H.264 & HEVC Annex-B -> AVCC/HVCC SampleBuffer

    private static func decodeCrispImage(from payload: Data, encoding: BinaryFrameEncoding) -> CGImage? {
        encoding == .qoiLzfse ? decodeQOILZFSE(from: payload) : decodeImage(from: payload)
    }

    /// Converts an Annex-B H.264 or HEVC access unit into an AVCC/HVCC `CMSampleBuffer` in a single
    /// direct write into `CMBlockBufferGetDataPointer` (zero intermediate NALU or AVCC/HVCC heap copies).
    public func createSampleBuffer(
        fromAnnexB annexBData: Data,
        encoding: BinaryFrameEncoding = .h264AnnexB,
        isKeyframeHint: Bool = false
    ) -> CMSampleBuffer? {
        let isHEVC = (encoding == .hevcAnnexB)
        let targetCodec: ActiveCodec = isHEVC ? .hevc : .h264
        let count = annexBData.count
        guard count >= (isHEVC ? 5 : 4) else { return nil }

        return annexBData.withUnsafeBytes { raw -> CMSampleBuffer? in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let ranges = Self.scanAnnexBNALURanges(baseAddress: ptr, count: count)
            guard !ranges.isEmpty else { return nil }

            var vpsRanges: [Range<Int>] = []
            var spsRanges: [Range<Int>] = []
            var ppsRanges: [Range<Int>] = []
            var hasRandomAccess = false
            var vclCount = 0
            var sampleRanges: [Range<Int>] = []
            sampleRanges.reserveCapacity(ranges.count)
            var totalPayloadBytes = 0

            for range in ranges {
                if isHEVC {
                    guard range.count >= 2 else { continue }
                    let nalType = (ptr[range.lowerBound] >> 1) & 0x3F
                    switch nalType {
                    case 32: vpsRanges.append(range); continue
                    case 33: spsRanges.append(range); continue
                    case 34: ppsRanges.append(range); continue
                    case 35, 36, 37, 38: continue
                    case 16...21: hasRandomAccess = true; vclCount += 1
                    case 0...15, 22...31: vclCount += 1
                    default: break
                    }
                } else {
                    let nalType = ptr[range.lowerBound] & 0x1F
                    switch nalType {
                    case 7: spsRanges.append(range); continue
                    case 8: ppsRanges.append(range); continue
                    case 9, 10, 11, 12: continue
                    case 5: hasRandomAccess = true; vclCount += 1
                    case 1...4: vclCount += 1
                    default: break
                    }
                }
                sampleRanges.append(range)
                totalPayloadBytes += 4 + range.count
            }

            guard vclCount > 0, !sampleRanges.isEmpty, totalPayloadBytes > 0 else { return nil }

            let hasCompleteParamSets = isHEVC
                ? (!vpsRanges.isEmpty && !spsRanges.isEmpty && !ppsRanges.isEmpty)
                : (!spsRanges.isEmpty && !ppsRanges.isEmpty)
            let isKeyframe = hasRandomAccess || (isKeyframeHint && hasCompleteParamSets)
            let paramRanges = isHEVC ? (vpsRanges + spsRanges + ppsRanges) : (spsRanges + ppsRanges)

            let (formatDesc, pts, allowed): (CMVideoFormatDescription?, CMTime, Bool) = stateLock.withLockUnchecked { state in
                if hasCompleteParamSets {
                    let changed = state.activeCodec != targetCodec
                        || !Self.parameterSetsEqual(state.lastParameterSets, ptr: ptr, ranges: paramRanges)

                    if changed || state.formatDescription == nil {
                        let created = isHEVC
                            ? Self.makeHEVCFormatDescription(ptr: ptr, parameterRanges: paramRanges)
                            : Self.makeH264FormatDescription(ptr: ptr, parameterRanges: paramRanges)
                        if let created {
                            state.activeCodec = targetCodec
                            state.lastParameterSets = paramRanges.map {
                                Data(bytes: ptr.advanced(by: $0.lowerBound), count: $0.count)
                            }
                            state.formatDescription = created
                        }
                    }
                }

                guard state.activeCodec == targetCodec, let desc = state.formatDescription else {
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
                totalPayloadBytes: totalPayloadBytes,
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

    // MARK: - Runtime Hardware HEVC 4:4:4 & 4:2:2-10 Decode Probe (100% Public VideoToolbox API)

    // Verified 16×16 Apple Silicon HW VideoToolbox Annex-B IDR probes (inline VPS+SPS+PPS+IDR, full-range sRGB).
    private static let hevc444ProbeBase64 =
        "AAAAAUABDAH//wQIAAADAL4IAAADAAAeFwJAAAAAAUIBAQQIAAADAL4IAAADAAAekAKECDgJGDHEC9yLIpf+XP4n9TcBDQEAgAAAAAFEAcBy8FMkAAAAAU4BBTJHVkrcXExDP5TvxRE80UOoAQAAAwABAwAAAwABAgAAhwALAAADAAADAACt8gwDkT8BDf////+AAAAAASgBrxCJkPTxC0wMnN2RCCAAATuRuB1v9NlYgA=="
    private static let hevc42210ProbeBase64 =
        "AAAAAUABDAH//wQIAAADAL0IAAADAAAeFwJAAAAAAUIBAQQIAAADAL0IAAADAAAesBQgQcCTBi2IF7kWRS/8ufxP6m4CGgIBAAAAAUQBwHLwUyQAAAABTgEFMkdWStxcTEM/lO/FETzRQ6gBAAADAAEDAAADAAECAACHAAsAAAMAAAMAAK38DAORPwEN/////4AAAAABKAGvEIsI9JEZ7ezI9pm7JUNWBaAAAZmQGFOODz095/Q="

    private static let hwCapsLock = OSAllocatedUnfairLock<HEVCHardwareDecodeCapabilities?>(initialState: nil)

    /// Warms up the cached hardware HEVC RExt probe off the main thread so `ClientHello` is instant.
    public static func warmUpHardwareDecodeCapabilities() {
        if hwCapsLock.withLock({ $0 != nil }) { return }
        DispatchQueue.global(qos: .utility).async {
            _ = hardwareDecodeCapabilities()
        }
    }

    /// Returns cached hardware-accelerated HEVC 4:4:4 and 4:2:2-10 decode capabilities on this device.
    public static func hardwareDecodeCapabilities() -> HEVCHardwareDecodeCapabilities {
        if let cached = hwCapsLock.withLock({ $0 }) {
            return cached
        }
        let supports444 = probeHEVCHardwareDecode(annexBBase64: hevc444ProbeBase64)
        let supports42210 = probeHEVCHardwareDecode(annexBBase64: hevc42210ProbeBase64)
        let result = HEVCHardwareDecodeCapabilities(supports444: supports444, supports42210: supports42210)
        hwCapsLock.withLock { cached in
            if cached == nil {
                cached = result
            }
        }
        return result
    }

    /// Strictly requires hardware-accelerated decoding via `VTDecompressionSessionCreate` and confirms
    /// `kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder == true` on an actual decoded frame.
    public static func probeHEVCHardwareDecode(annexBBase64: String) -> Bool {
        guard let annexB = Data(base64Encoded: annexBBase64), !annexB.isEmpty else { return false }
        let probeDecoder = HardwareVideoDecoder()
        guard let sampleBuffer = probeDecoder.createSampleBuffer(fromAnnexB: annexB, encoding: .hevcAnnexB, isKeyframeHint: true),
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return false
        }

        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: kCFBooleanTrue as Any
        ]
        var sessionOut: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            outputCallback: nil,
            decompressionSessionOut: &sessionOut
        )
        guard createStatus == noErr, let session = sessionOut else {
            return false
        }
        defer { VTDecompressionSessionInvalidate(session) }

        let decodedState = OSAllocatedUnfairLock(initialState: false)
        var infoFlags = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: &infoFlags
        ) { status, _, imageBuffer, _, _ in
            if status == noErr, imageBuffer != nil {
                decodedState.withLock { $0 = true }
            }
        }
        guard decodeStatus == noErr else { return false }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard decodedState.withLock({ $0 }) else { return false }

        let outPtr = UnsafeMutablePointer<Unmanaged<CFTypeRef>?>.allocate(capacity: 1)
        outPtr.initialize(to: nil)
        defer { outPtr.deallocate() }
        let propStatus = VTSessionCopyProperty(
            session,
            key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
            allocator: kCFAllocatorDefault,
            valueOut: UnsafeMutableRawPointer(outPtr)
        )
        let usingHWRef = outPtr.pointee?.takeRetainedValue()
        return propStatus == noErr && (usingHWRef as? Bool) == true
    }

    // MARK: - Zero-Dep Fast Lossless QOI + LZFSE Crisp Decoder

    private static let maxQOIUncompressedBytes = 64_000_000
    private static let maxQOIDecodedRGBABytes = 64_000_000
    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Decodes a `BinaryFrameEncoding.qoiLzfse` payload (`[4B BE uncompressedQoiLen] + LZFSE(qoiData)`)
    /// into an sRGB `CGImage`, with strict header/size/bounds validation on untrusted input.
    public static func decodeQOILZFSE(from data: Data) -> CGImage? {
        guard data.count > 4 else { return nil }
        let uncompressedLen: Int = data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            let val = (UInt32(ptr[0]) << 24)
                | (UInt32(ptr[1]) << 16)
                | (UInt32(ptr[2]) << 8)
                | UInt32(ptr[3])
            return Int(val)
        }
        guard uncompressedLen >= 22, uncompressedLen <= maxQOIUncompressedBytes else { return nil }

        var qoiBytes = [UInt8](repeating: 0, count: uncompressedLen)
        let decodedLen: Int = data.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            let srcPtr = srcBase.advanced(by: 4)
            let srcCount = data.count - 4
            return qoiBytes.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstPtr = dstBuf.baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstPtr,
                    uncompressedLen,
                    srcPtr,
                    srcCount,
                    nil,
                    COMPRESSION_LZFSE
                )
            }
        }
        guard decodedLen == uncompressedLen else { return nil }

        return qoiBytes.withUnsafeBufferPointer { decodeQOI($0) }
    }

    private static func decodeQOI(_ qoi: UnsafeBufferPointer<UInt8>) -> CGImage? {
        let count = qoi.count
        guard count >= 22,
              qoi[0] == 0x71, qoi[1] == 0x6F, qoi[2] == 0x69, qoi[3] == 0x66 else { // "qoif"
            return nil
        }

        let width = Int(
            (UInt32(qoi[4]) << 24) | (UInt32(qoi[5]) << 16) | (UInt32(qoi[6]) << 8) | UInt32(qoi[7])
        )
        let height = Int(
            (UInt32(qoi[8]) << 24) | (UInt32(qoi[9]) << 16) | (UInt32(qoi[10]) << 8) | UInt32(qoi[11])
        )
        let channels = qoi[12]
        let colorspace = qoi[13]
        guard width > 0, height > 0, width <= 16384, height <= 16384,
              (channels == 3 || channels == 4),
              (colorspace == 0 || colorspace == 1) else {
            return nil
        }
        let (pixelCount, overflowPixels) = width.multipliedReportingOverflow(by: height)
        guard !overflowPixels else { return nil }
        let (byteCount, overflowBytes) = pixelCount.multipliedReportingOverflow(by: 4)
        guard !overflowBytes, byteCount > 0, byteCount <= maxQOIDecodedRGBABytes else { return nil }

        let chunksEnd = count - 8
        // Verify 8-byte QOI end marker: 00 00 00 00 00 00 00 01
        guard qoi[chunksEnd] == 0, qoi[chunksEnd + 1] == 0, qoi[chunksEnd + 2] == 0, qoi[chunksEnd + 3] == 0,
              qoi[chunksEnd + 4] == 0, qoi[chunksEnd + 5] == 0, qoi[chunksEnd + 6] == 0, qoi[chunksEnd + 7] == 1 else {
            return nil
        }

        var rgbaData = Data(count: byteCount)
        let ok: Bool = rgbaData.withUnsafeMutableBytes { outRaw in
            guard let out = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            var index = [UInt8](repeating: 0, count: 64 * 4)
            var r: UInt8 = 0
            var g: UInt8 = 0
            var b: UInt8 = 0
            var a: UInt8 = 255
            var run = 0
            var pos = 14
            var dst = 0

            while dst < byteCount {
                if run > 0 {
                    run -= 1
                } else {
                    guard pos < chunksEnd else { return false }
                    let b1 = qoi[pos]
                    pos += 1
                    if b1 == 0xFE { // QOI_OP_RGB
                        guard pos + 3 <= chunksEnd else { return false }
                        r = qoi[pos]
                        g = qoi[pos + 1]
                        b = qoi[pos + 2]
                        pos += 3
                    } else if b1 == 0xFF { // QOI_OP_RGBA
                        guard pos + 4 <= chunksEnd else { return false }
                        r = qoi[pos]
                        g = qoi[pos + 1]
                        b = qoi[pos + 2]
                        a = qoi[pos + 3]
                        pos += 4
                    } else {
                        switch b1 & 0xC0 {
                        case 0x00: // QOI_OP_INDEX
                            let idx = Int(b1 & 0x3F) * 4
                            r = index[idx]
                            g = index[idx + 1]
                            b = index[idx + 2]
                            a = index[idx + 3]
                        case 0x40: // QOI_OP_DIFF
                            r = r &+ UInt8(bitPattern: Int8((b1 >> 4) & 0x03) &- 2)
                            g = g &+ UInt8(bitPattern: Int8((b1 >> 2) & 0x03) &- 2)
                            b = b &+ UInt8(bitPattern: Int8(b1 & 0x03) &- 2)
                        case 0x80: // QOI_OP_LUMA
                            guard pos < chunksEnd else { return false }
                            let b2 = qoi[pos]
                            pos += 1
                            let vg = Int8(b1 & 0x3F) &- 32
                            let dr = vg &+ (Int8((b2 >> 4) & 0x0F) &- 8)
                            let db = vg &+ (Int8(b2 & 0x0F) &- 8)
                            r = r &+ UInt8(bitPattern: dr)
                            g = g &+ UInt8(bitPattern: vg)
                            b = b &+ UInt8(bitPattern: db)
                        default: // 0xC0: QOI_OP_RUN
                            run = Int(b1 & 0x3F)
                        }
                    }
                    let hashIdx = ((Int(r) * 3 + Int(g) * 5 + Int(b) * 7 + Int(a) * 11) & 63) * 4
                    index[hashIdx] = r
                    index[hashIdx + 1] = g
                    index[hashIdx + 2] = b
                    index[hashIdx + 3] = a
                }
                out[dst] = r
                out[dst + 1] = g
                out[dst + 2] = b
                out[dst + 3] = a
                dst += 4
            }
            return true
        }
        guard ok, let provider = CGDataProvider(data: rgbaData as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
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
