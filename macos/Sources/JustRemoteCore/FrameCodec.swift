import Compression
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum BinaryFrameType: UInt8, Sendable, Equatable {
    case viewportCrisp = 2
    case hardwareH264 = 3
    case dirtyRectPatch = 4
    case audioFrame = 5
    case clipboardImage = 6
    case micAudio = 7
}

public enum BinaryFrameEncoding: UInt8, Sendable, Equatable {
    case jpeg = 1
    case png = 2
    case h264 = 4
    case hevc = 5
    case aacADTS = 6
    case qoiLzfse = 7
    case pcmS16LE = 8
}

public struct BinaryFrameFlags: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let retinaNativeCrop = BinaryFrameFlags(rawValue: 0x01)
    public static let forcedCrisp = BinaryFrameFlags(rawValue: 0x02)
    public static let h264Keyframe = BinaryFrameFlags(rawValue: 0x01)
    public static let h264HardwareEncoded = BinaryFrameFlags(rawValue: 0x02)
}

public struct BinaryFrameHeader: Sendable, Equatable {
    public let version: UInt8
    public let frameType: BinaryFrameType
    public let encoding: BinaryFrameEncoding
    public let flags: BinaryFrameFlags
    public let frameId: UInt32
    public let displayW: UInt16
    public let displayH: UInt16
    public let tileX: UInt16
    public let tileY: UInt16
    public let tileW: UInt16
    public let tileH: UInt16
    public let timestampMs: UInt64

    public init(
        version: UInt8 = UInt8(JustRemoteProtocol.version),
        frameType: BinaryFrameType,
        encoding: BinaryFrameEncoding,
        flags: BinaryFrameFlags = [],
        frameId: UInt32,
        displayW: UInt16,
        displayH: UInt16,
        tileX: UInt16,
        tileY: UInt16,
        tileW: UInt16,
        tileH: UInt16,
        timestampMs: UInt64
    ) {
        self.version = version; self.frameType = frameType; self.encoding = encoding; self.flags = flags
        self.frameId = frameId; self.displayW = displayW; self.displayH = displayH
        self.tileX = tileX; self.tileY = tileY; self.tileW = tileW; self.tileH = tileH
        self.timestampMs = timestampMs
    }
}

public struct DecodedBinaryFrame: Sendable, Equatable {
    public let header: BinaryFrameHeader
    public let payload: Data
    public init(header: BinaryFrameHeader, payload: Data) { self.header = header; self.payload = payload }
}

public enum FrameCodecError: Error, Equatable, Sendable {
    case tooShort, invalidMagic, unsupportedVersion(UInt8), invalidFrameType(UInt8), invalidEncoding(UInt8)
}

/// Packs and unpacks the 32-byte Big-Endian binary frame format defined in `docs/PROTOCOL.md`.
public enum FrameCodec {
    public static func pack(header: BinaryFrameHeader, payload: Data) -> Data {
        var out = Data()
        out.reserveCapacity(JustRemoteProtocol.binaryHeaderSize + payload.count)
        out.append(contentsOf: [
            JustRemoteProtocol.magicBytes.0, JustRemoteProtocol.magicBytes.1,
            header.version, header.frameType.rawValue, header.encoding.rawValue, header.flags.rawValue
        ])
        appendBigEndian(UInt16(0), to: &out)
        appendBigEndian(header.frameId, to: &out)
        appendBigEndian(header.displayW, to: &out)
        appendBigEndian(header.displayH, to: &out)
        appendBigEndian(header.tileX, to: &out)
        appendBigEndian(header.tileY, to: &out)
        appendBigEndian(header.tileW, to: &out)
        appendBigEndian(header.tileH, to: &out)
        appendBigEndian(header.timestampMs, to: &out)
        out.append(payload)
        return out
    }

    public static func unpack(_ data: Data) throws -> DecodedBinaryFrame {
        guard data.count > JustRemoteProtocol.binaryHeaderSize else { throw FrameCodecError.tooShort }
        let header: BinaryFrameHeader = try data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { throw FrameCodecError.tooShort }
            guard ptr[0] == JustRemoteProtocol.magicBytes.0 && ptr[1] == JustRemoteProtocol.magicBytes.1 else { throw FrameCodecError.invalidMagic }
            let version = ptr[2]
            guard version == UInt8(JustRemoteProtocol.version) else { throw FrameCodecError.unsupportedVersion(version) }
            guard let frameType = BinaryFrameType(rawValue: ptr[3]) else { throw FrameCodecError.invalidFrameType(ptr[3]) }
            guard let encoding = BinaryFrameEncoding(rawValue: ptr[4]) else { throw FrameCodecError.invalidEncoding(ptr[4]) }
            return BinaryFrameHeader(
                version: version, frameType: frameType, encoding: encoding, flags: BinaryFrameFlags(rawValue: ptr[5]),
                frameId: readBE(ptr, offset: 8), displayW: readBE(ptr, offset: 12), displayH: readBE(ptr, offset: 14),
                tileX: readBE(ptr, offset: 16), tileY: readBE(ptr, offset: 18),
                tileW: readBE(ptr, offset: 20), tileH: readBE(ptr, offset: 22), timestampMs: readBE(ptr, offset: 24)
            )
        }
        return DecodedBinaryFrame(header: header, payload: Data(data.dropFirst(JustRemoteProtocol.binaryHeaderSize)))
    }

    public static func computeTilePixelRect(viewport: ViewportRect, displayW: Int, displayH: Int) -> (x: Int, y: Int, w: Int, h: Int) {
        let c = viewport.clamped()
        let x0 = max(0, min(displayW - 1, Int(floor(c.x * Double(displayW)))))
        let y0 = max(0, min(displayH - 1, Int(floor(c.y * Double(displayH)))))
        let x1 = max(x0 + 1, min(displayW, Int(ceil((c.x + c.w) * Double(displayW)))))
        let y1 = max(y0 + 1, min(displayH, Int(ceil((c.y + c.h) * Double(displayH)))))
        return (x0, y0, x1 - x0, y1 - y0)
    }

    private static func appendBigEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readBE<T: FixedWidthInteger>(_ ptr: UnsafePointer<UInt8>, offset: Int) -> T {
        var out: T = 0
        for i in 0..<MemoryLayout<T>.size {
            out = (out << 8) | T(ptr[offset + i])
        }
        return out
    }
}

/// Deterministic 24×24 grid FNV-1a content hasher for zero-CPU idle duplicate frame detection.
public enum FrameContentHasher {
    private static let fnvOffset: UInt64 = 14_695_981_039_346_656_037
    private static let fnvPrime: UInt64 = 1_099_511_628_211
    private static let sampleGrid: Int = 24

    public static func hash(pixelBuffer: CVPixelBuffer) -> UInt64 {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, bytesPerRow >= width * 4,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        return sampleGridHash(base: base, width: width, height: height, bytesPerRow: bytesPerRow, bytesPerPixel: 4)
    }

    public static func hash(cgImage: CGImage) -> UInt64 {
        guard let data = cgImage.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return 0 }
        let bpp = max(1, cgImage.bitsPerPixel / 8)
        guard cgImage.width > 0, cgImage.height > 0, cgImage.bytesPerRow > 0,
              CFDataGetLength(data) >= cgImage.height * cgImage.bytesPerRow else { return 0 }
        return sampleGridHash(base: ptr, width: cgImage.width, height: cgImage.height, bytesPerRow: cgImage.bytesPerRow, bytesPerPixel: bpp)
    }

    private static func sampleGridHash(base: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int, bytesPerPixel: Int) -> UInt64 {
        var h = fnvOffset
        mix(&h, UInt64(width)); mix(&h, UInt64(height))
        let stepX = max(1, width / min(sampleGrid, width))
        let stepY = max(1, height / min(sampleGrid, height))
        var y = 0
        while y < height {
            let row = base.advanced(by: y * bytesPerRow)
            var x = 0
            while x < width {
                let off = x * bytesPerPixel
                let word: UInt64 = bytesPerPixel >= 4
                    ? UInt64(row[off]) | (UInt64(row[off + 1]) << 8) | (UInt64(row[off + 2]) << 16) | (UInt64(row[off + 3]) << 24)
                    : UInt64(row[off])
                mix(&h, word)
                x += stepX
            }
            y += stepY
        }
        return h
    }

    @inline(__always)
    private static func mix(_ h: inout UInt64, _ value: UInt64) { h ^= value; h &*= fnvPrime }
}

/// ImageIO / QOI+LZFSE encoder for Retina crisp tiles & micro-dirty patches.
public final class ImageIOFrameEncoder: FrameEncoder, @unchecked Sendable {
    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public init() {}

    public func encodeViewportCrisp(
        frame: CapturedFrame,
        frameId: UInt32,
        viewport: ViewportRect,
        maxLongEdge: Int = 1800,
        minLongEdge: Int = 0,
        pngByteBudget: Int = 900_000,
        jpegFallbackQuality: Double = 0.92,
        forced: Bool = false,
        preferQOILZFSE: Bool = false
    ) -> Data? {
        guard let (canonicalW, canonicalH) = Self.canonicalDimensions(for: frame) else { return nil }
        let tile = FrameCodec.computeTilePixelRect(viewport: viewport, displayW: canonicalW, displayH: canonicalH)
        let needsDownscale = maxLongEdge > 0 && max(tile.w, tile.h) > maxLongEdge

        var directOverBudgetQOI: Data?
        if preferQOILZFSE, !needsDownscale,
           let qoi = Self.encodeDirectBGRA32QOI(frame: frame, canonicalW: canonicalW, canonicalH: canonicalH, x: tile.x, y: tile.y, w: tile.w, h: tile.h) {
            if qoi.count <= pngByteBudget {
                let flags: BinaryFrameFlags = forced ? [.retinaNativeCrop, .forcedCrisp] : [.retinaNativeCrop]
                return Self.packTileFrame(.viewportCrisp, .qoiLzfse, flags, frameId, canonicalW, canonicalH, tile.x, tile.y, tile.w, tile.h, frame.timestampMs, qoi)
            }
            directOverBudgetQOI = qoi
        }

        guard let cropped = Self.cropFrameRegion(frame, canonicalRect: CGRect(x: tile.x, y: tile.y, width: tile.w, height: tile.h), canonicalW: canonicalW, canonicalH: canonicalH, minDimension: 1) else {
            return nil
        }
        var isNativeRetina = !needsDownscale
        let finalTile: CGImage
        if needsDownscale {
            let ratio = Double(maxLongEdge) / Double(max(cropped.width, cropped.height))
            finalTile = Self.resize(cropped, toWidth: max(2, Int((Double(cropped.width) * ratio).rounded())), height: max(2, Int((Double(cropped.height) * ratio).rounded()))) ?? cropped
        } else {
            finalTile = cropped
        }

        let lossless: (BinaryFrameEncoding, Data)? = directOverBudgetQOI.map { (.qoiLzfse, $0) }
            ?? (preferQOILZFSE ? QOICodec.encodeCGImageToQOILZFSE(finalTile).map { (.qoiLzfse, $0) } : nil)
            ?? Self.encodePNG(finalTile).map { (.png, $0) }

        let encoding: BinaryFrameEncoding
        let payload: Data
        if let (enc, data) = lossless, data.count <= pngByteBudget {
            encoding = enc; payload = data
        } else if var jpeg = Self.encodeJPEG(finalTile, quality: jpegFallbackQuality) {
            let curLong = max(finalTile.width, finalTile.height)
            let floorEdge = max(minLongEdge, curLong > 1440 ? 1440 : 0)
            if jpeg.count > pngByteBudget && curLong > max(floorEdge, 2) {
                let scale = max(Double(floorEdge) / Double(curLong), min(0.85, sqrt(Double(pngByteBudget) / Double(jpeg.count))))
                let tw = max(2, Int((Double(finalTile.width) * scale).rounded()))
                let th = max(2, Int((Double(finalTile.height) * scale).rounded()))
                if max(tw, th) < curLong, let smaller = Self.resize(finalTile, toWidth: tw, height: th),
                   let smallerJPEG = Self.encodeJPEG(smaller, quality: jpegFallbackQuality) {
                    jpeg = smallerJPEG
                    isNativeRetina = false
                }
            }
            if let (enc, data) = lossless, jpeg.count >= data.count * 3 / 4 {
                encoding = enc; payload = data; isNativeRetina = !needsDownscale
            } else {
                encoding = .jpeg; payload = jpeg
            }
        } else if let (enc, data) = lossless {
            encoding = enc; payload = data
        } else {
            return nil
        }

        var flags: BinaryFrameFlags = []
        if isNativeRetina { flags.insert(.retinaNativeCrop) }
        if forced { flags.insert(.forcedCrisp) }
        return Self.packTileFrame(.viewportCrisp, encoding, flags, frameId, canonicalW, canonicalH, tile.x, tile.y, tile.w, tile.h, frame.timestampMs, payload)
    }

    public static func clipDirtyRectsToViewport(_ dirtyRects: [CGRect], viewport: ViewportRect, displayW: Int, displayH: Int) -> [CGRect]? {
        guard viewport.isZoomed, !dirtyRects.isEmpty, displayW > 0, displayH > 0 else { return nil }
        let tile = FrameCodec.computeTilePixelRect(viewport: viewport, displayW: displayW, displayH: displayH)
        let vp = CGRect(x: tile.x, y: tile.y, width: tile.w, height: tile.h)
        return dirtyRects.compactMap { let c = $0.intersection(vp); return (!c.isNull && c.width >= 1 && c.height >= 1) ? c : nil }
    }

    public static func unionMicroDirtyRect(_ dirtyRects: [CGRect], displayW: Int, displayH: Int, maxAreaRatio: Double = 0.15, padding: CGFloat = 2.0) -> CGRect? {
        guard !dirtyRects.isEmpty, displayW > 0, displayH > 0 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: displayW, height: displayH)
        var union = CGRect.null
        for r in dirtyRects {
            let c = r.intersection(bounds)
            if !c.isNull && c.width >= 1 && c.height >= 1 { union = union.isNull ? c : union.union(c) }
        }
        guard !union.isNull else { return nil }
        let padded = union.insetBy(dx: -padding, dy: -padding).integral.intersection(bounds)
        guard padded.width >= 2, padded.height >= 2,
              (padded.width * padded.height) / (Double(displayW) * Double(displayH)) <= maxAreaRatio else { return nil }
        return padded
    }

    public func encodeLosslessDirtyRectPatch(
        frame: CapturedFrame,
        frameId: UInt32,
        dirtyRect: CGRect,
        maxBytes: Int = 220_000,
        preferQOILZFSE: Bool = false
    ) -> Data? {
        let canonicalW = max(1, frame.nativeWidth)
        let canonicalH = max(1, frame.nativeHeight)
        let clamped = dirtyRect.integral.intersection(CGRect(x: 0, y: 0, width: canonicalW, height: canonicalH))
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }
        let x = Int(clamped.origin.x), y = Int(clamped.origin.y), w = Int(clamped.width), h = Int(clamped.height)

        if preferQOILZFSE,
           let qoi = Self.encodeDirectBGRA32QOI(frame: frame, canonicalW: canonicalW, canonicalH: canonicalH, x: x, y: y, w: w, h: h) {
            guard qoi.count <= maxBytes else { return nil }
            return Self.packTileFrame(.dirtyRectPatch, .qoiLzfse, [.retinaNativeCrop], frameId, canonicalW, canonicalH, x, y, w, h, frame.timestampMs, qoi)
        }
        guard let patch = Self.cropFrameRegion(frame, canonicalRect: clamped, canonicalW: canonicalW, canonicalH: canonicalH, minDimension: 2) else { return nil }
        let encoded: (BinaryFrameEncoding, Data)? = preferQOILZFSE
            ? QOICodec.encodeCGImageToQOILZFSE(patch).map { (.qoiLzfse, $0) }
            : Self.encodePNG(patch, fastFilter: true).map { (.png, $0) }
        guard let (enc, payload) = encoded, payload.count <= maxBytes else { return nil }
        return Self.packTileFrame(.dirtyRectPatch, enc, [.retinaNativeCrop], frameId, canonicalW, canonicalH, x, y, w, h, frame.timestampMs, payload)
    }

    public static func packVideoFrame(unit: EncodedVideoUnit, frameId: UInt32, displayW: Int, displayH: Int, timestampMs: UInt64) -> Data {
        var flags: BinaryFrameFlags = []
        if unit.isKeyframe { flags.insert(.h264Keyframe) }
        if unit.isHardwareAccelerated { flags.insert(.h264HardwareEncoded) }
        let w = max(1, displayW), h = max(1, displayH)
        return packTileFrame(.hardwareH264, unit.codec.binaryEncoding, flags, frameId, w, h, 0, 0, w, h, timestampMs, unit.annexBData)
    }

    public static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        encodeImageIO(image, type: UTType.jpeg.identifier, options: [kCGImageDestinationLossyCompressionQuality: min(max(quality, 0.1), 1.0)])
    }

    public static func encodePNG(_ image: CGImage, fastFilter: Bool = true) -> Data? {
        let opts: [CFString: Any]? = fastFilter ? [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_SUB]] : nil
        return encodeImageIO(image, type: UTType.png.identifier, options: opts)
    }

    public static func resize(_ image: CGImage, toWidth width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGBColorSpace, bitmapInfo: info) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func canonicalDimensions(for frame: CapturedFrame) -> (Int, Int)? {
        if frame.nativeWidth > 0 && frame.nativeHeight > 0 { return (frame.nativeWidth, frame.nativeHeight) }
        if let pb = frame.pixelBuffer { return (max(1, CVPixelBufferGetWidth(pb)), max(1, CVPixelBufferGetHeight(pb))) }
        if let img = frame.image { return (max(1, img.width), max(1, img.height)) }
        return nil
    }

    private static func encodeDirectBGRA32QOI(frame: CapturedFrame, canonicalW: Int, canonicalH: Int, x: Int, y: Int, w: Int, h: Int) -> Data? {
        guard let pb = frame.pixelBuffer,
              CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(pb) == canonicalW, CVPixelBufferGetHeight(pb) == canonicalH else { return nil }
        return QOICodec.encodePixelBufferBGRA32ToQOILZFSE(pb, cropX: x, cropY: y, cropW: w, cropH: h)
    }

    private static func packTileFrame(
        _ frameType: BinaryFrameType, _ encoding: BinaryFrameEncoding, _ flags: BinaryFrameFlags,
        _ frameId: UInt32, _ displayW: Int, _ displayH: Int,
        _ tileX: Int, _ tileY: Int, _ tileW: Int, _ tileH: Int,
        _ timestampMs: UInt64, _ payload: Data
    ) -> Data {
        FrameCodec.pack(
            header: BinaryFrameHeader(
                frameType: frameType, encoding: encoding, flags: flags, frameId: frameId,
                displayW: UInt16(clamping: displayW), displayH: UInt16(clamping: displayH),
                tileX: UInt16(clamping: tileX), tileY: UInt16(clamping: tileY),
                tileW: UInt16(clamping: tileW), tileH: UInt16(clamping: tileH), timestampMs: timestampMs
            ),
            payload: payload
        )
    }

    private static func encodeImageIO(_ image: CGImage, type: String, options: [CFString: Any]?) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, options as CFDictionary?)
        return CGImageDestinationFinalize(dest) ? (data as Data) : nil
    }

    private static func cropBGRA32PixelBuffer(_ pb: CVPixelBuffer, rect: CGRect) -> CGImage? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        let pbW = CVPixelBufferGetWidth(pb), pbH = CVPixelBufferGetHeight(pb)
        let x0 = max(0, min(pbW - 1, Int(rect.origin.x))), y0 = max(0, min(pbH - 1, Int(rect.origin.y)))
        let w = min(pbW - x0, Int(rect.width)), h = min(pbH - y0, Int(rect.height))
        guard w >= 2, h >= 2, CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let srcBase = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let srcBPR = CVPixelBufferGetBytesPerRow(pb), dstBPR = w * 4
        var copied = Data(count: dstBPR * h)
        copied.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else { return }
            for row in 0..<h { memcpy(dstBase.advanced(by: row * dstBPR), srcBase.advanced(by: (y0 + row) * srcBPR + x0 * 4), dstBPR) }
        }
        guard let provider = CGDataProvider(data: copied as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: dstBPR, space: sRGBColorSpace, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func cropFrameRegion(_ frame: CapturedFrame, canonicalRect: CGRect, canonicalW: Int, canonicalH: Int, minDimension: CGFloat) -> CGImage? {
        if let pb = frame.pixelBuffer, CVPixelBufferGetWidth(pb) == canonicalW, CVPixelBufferGetHeight(pb) == canonicalH,
           let direct = cropBGRA32PixelBuffer(pb, rect: canonicalRect) { return direct }
        guard let cg = frame.image else { return nil }
        let sx = Double(max(1, cg.width)) / Double(canonicalW), sy = Double(max(1, cg.height)) / Double(canonicalH)
        let r = CGRect(
            x: floor(canonicalRect.origin.x * sx), y: floor(canonicalRect.origin.y * sy),
            width: max(minDimension, ceil(canonicalRect.width * sx)), height: max(minDimension, ceil(canonicalRect.height * sy))
        ).intersection(CGRect(x: 0, y: 0, width: max(1, cg.width), height: max(1, cg.height)))
        return (r.width >= minDimension && r.height >= minDimension) ? cg.cropping(to: r) : nil
    }
}

/// Zero-dependency pure-Swift QOI + Apple `COMPRESSION_LZFSE` lossless codec (`BinaryFrameEncoding.qoiLzfse = 7`).
public enum QOICodec {
    private static let maxDecodedBytes = 64_000_000

    public static func encodePixelBufferBGRA32ToQOILZFSE(_ pb: CVPixelBuffer, cropX: Int, cropY: Int, cropW: Int, cropH: Int) -> Data? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        let pbW = CVPixelBufferGetWidth(pb), pbH = CVPixelBufferGetHeight(pb)
        let x0 = max(0, min(pbW - 1, cropX)), y0 = max(0, min(pbH - 1, cropY))
        let w = min(pbW - x0, cropW), h = min(pbH - y0, cropH)
        guard w >= 1, h >= 1, CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        guard bpr >= (x0 + w) * 4 else { return nil }
        return encodeBGRA32ToQOILZFSE(base: base, bytesPerRow: bpr, cropX: x0, cropY: y0, width: w, height: h)
    }

    public static func encodeCGImageToQOILZFSE(_ image: CGImage) -> Data? {
        let w = image.width, h = image.height
        guard w >= 1, h >= 1, w * h <= maxDecodedBytes / 4 else { return nil }
        let bpr = w * 4
        var bgra = [UInt8](repeating: 0, count: bpr * h)
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let drawn = bgra.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(data: ptr, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: sRGB, bitmapInfo: info) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return bgra.withUnsafeBufferPointer { buf in
            buf.baseAddress.flatMap { encodeBGRA32ToQOILZFSE(base: $0, bytesPerRow: bpr, cropX: 0, cropY: 0, width: w, height: h) }
        }
    }

    public static func encodeBGRA32ToQOILZFSE(base: UnsafePointer<UInt8>, bytesPerRow: Int, cropX: Int, cropY: Int, width: Int, height: Int) -> Data? {
        guard width >= 1, height >= 1, width * height <= maxDecodedBytes / 4 else { return nil }
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: 14 + width * height * 5 + 8)
        defer { out.deallocate() }

        let w32 = UInt32(width), h32 = UInt32(height)
        out[0] = 0x71; out[1] = 0x6F; out[2] = 0x69; out[3] = 0x66
        out[4] = UInt8((w32 >> 24) & 0xFF); out[5] = UInt8((w32 >> 16) & 0xFF); out[6] = UInt8((w32 >> 8) & 0xFF); out[7] = UInt8(w32 & 0xFF)
        out[8] = UInt8((h32 >> 24) & 0xFF); out[9] = UInt8((h32 >> 16) & 0xFF); out[10] = UInt8((h32 >> 8) & 0xFF); out[11] = UInt8(h32 & 0xFF)
        out[12] = 4; out[13] = 0
        var outIdx = 14

        let table = UnsafeMutablePointer<UInt32>.allocate(capacity: 64)
        table.initialize(repeating: 0, count: 64)
        defer { table.deallocate() }

        var pr: UInt8 = 0, pg: UInt8 = 0, pb: UInt8 = 0
        var prevBGRA: UInt32 = 0xFF00_0000
        var run = 0

        for y in 0..<height {
            let rowPixels = UnsafeRawPointer(base.advanced(by: (cropY + y) * bytesPerRow + cropX * 4)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width {
                let px = rowPixels[x] | 0xFF00_0000
                if px == prevBGRA {
                    run &+= 1
                    if run == 62 { out[outIdx] = 0xFD; outIdx &+= 1; run = 0 }
                } else {
                    if run > 0 { out[outIdx] = UInt8(0xC0 | (run &- 1)); outIdx &+= 1; run = 0 }
                    let b = UInt8(truncatingIfNeeded: px), g = UInt8(truncatingIfNeeded: px >> 8), r = UInt8(truncatingIfNeeded: px >> 16)
                    let hash = (Int(r) &* 3 &+ Int(g) &* 5 &+ Int(b) &* 7 &+ 2805) & 63
                    if table[hash] == px {
                        out[outIdx] = UInt8(hash); outIdx &+= 1
                    } else {
                        table[hash] = px
                        let vr = Int(Int8(bitPattern: r &- pr)), vg = Int(Int8(bitPattern: g &- pg)), vb = Int(Int8(bitPattern: b &- pb))
                        if (-2...1).contains(vr) && (-2...1).contains(vg) && (-2...1).contains(vb) {
                            out[outIdx] = UInt8(0x40 | ((vr &+ 2) << 4) | ((vg &+ 2) << 2) | (vb &+ 2)); outIdx &+= 1
                        } else {
                            let vgR = vr &- vg, vgB = vb &- vg
                            if (-32...31).contains(vg) && (-8...7).contains(vgR) && (-8...7).contains(vgB) {
                                out[outIdx] = UInt8(0x80 | (vg &+ 32)); out[outIdx &+ 1] = UInt8(((vgR &+ 8) << 4) | (vgB &+ 8)); outIdx &+= 2
                            } else {
                                out[outIdx] = 0xFE; out[outIdx &+ 1] = r; out[outIdx &+ 2] = g; out[outIdx &+ 3] = b; outIdx &+= 4
                            }
                        }
                    }
                    pr = r; pg = g; pb = b; prevBGRA = px
                }
            }
        }
        if run > 0 { out[outIdx] = UInt8(0xC0 | (run &- 1)); outIdx &+= 1 }
        for i in 0..<7 { out[outIdx &+ i] = 0 }
        out[outIdx &+ 7] = 1
        outIdx &+= 8

        let qoiLen = outIdx
        guard qoiLen <= maxDecodedBytes else { return nil }
        let dstCap = qoiLen + max(4096, qoiLen / 8)
        var payload = Data(count: 4 + dstCap)
        let written = payload.withUnsafeMutableBytes { dstRaw -> Int in
            guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            let lenBE = UInt32(qoiLen)
            dst[0] = UInt8((lenBE >> 24) & 0xFF); dst[1] = UInt8((lenBE >> 16) & 0xFF)
            dst[2] = UInt8((lenBE >> 8) & 0xFF); dst[3] = UInt8(lenBE & 0xFF)
            return compression_encode_buffer(dst.advanced(by: 4), dstCap, out, qoiLen, nil, COMPRESSION_LZFSE)
        }
        guard written > 0 else { return nil }
        payload.count = 4 + written
        return payload
    }
}
