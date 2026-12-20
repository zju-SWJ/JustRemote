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
}

public enum BinaryFrameEncoding: UInt8, Sendable, Equatable {
    case jpeg = 1
    case png = 2
    case webp = 3
    case h264 = 4
    case hevc = 5
    case aacADTS = 6
}

public struct BinaryFrameFlags: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    // Flags for frameType 1/2/4
    public static let retinaNativeCrop = BinaryFrameFlags(rawValue: 0x01)
    public static let forcedCrisp = BinaryFrameFlags(rawValue: 0x02)

    // Flags for frameType 3 (H.264 Annex-B)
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
        self.version = version
        self.frameType = frameType
        self.encoding = encoding
        self.flags = flags
        self.frameId = frameId
        self.displayW = displayW
        self.displayH = displayH
        self.tileX = tileX
        self.tileY = tileY
        self.tileW = tileW
        self.tileH = tileH
        self.timestampMs = timestampMs
    }
}

public struct DecodedBinaryFrame: Sendable, Equatable {
    public let header: BinaryFrameHeader
    public let payload: Data

    public init(header: BinaryFrameHeader, payload: Data) {
        self.header = header
        self.payload = payload
    }
}

public enum FrameCodecError: Error, Equatable, Sendable {
    case tooShort
    case invalidMagic
    case unsupportedVersion(UInt8)
    case invalidFrameType(UInt8)
    case invalidEncoding(UInt8)
}

/// Packs and unpacks the 32-byte Big-Endian binary frame format defined in docs/PROTOCOL.md.
public enum FrameCodec {
    public static func pack(header: BinaryFrameHeader, payload: Data) -> Data {
        var out = Data()
        out.reserveCapacity(JustRemoteProtocol.binaryHeaderSize + payload.count)

        out.append(JustRemoteProtocol.magicBytes.0) // 0: 'J'
        out.append(JustRemoteProtocol.magicBytes.1) // 1: 'R'
        out.append(header.version)                  // 2
        out.append(header.frameType.rawValue)       // 3
        out.append(header.encoding.rawValue)        // 4
        out.append(header.flags.rawValue)           // 5
        appendBigEndian(UInt16(0), to: &out)        // 6..7 reserved
        appendBigEndian(header.frameId, to: &out)   // 8..11
        appendBigEndian(header.displayW, to: &out)  // 12..13
        appendBigEndian(header.displayH, to: &out)  // 14..15
        appendBigEndian(header.tileX, to: &out)     // 16..17
        appendBigEndian(header.tileY, to: &out)     // 18..19
        appendBigEndian(header.tileW, to: &out)     // 20..21
        appendBigEndian(header.tileH, to: &out)     // 22..23
        appendBigEndian(header.timestampMs, to: &out) // 24..31
        out.append(payload)                         // 32..N
        return out
    }

    public static func unpack(_ data: Data) throws -> DecodedBinaryFrame {
        guard data.count > JustRemoteProtocol.binaryHeaderSize else {
            throw FrameCodecError.tooShort
        }

        let header: BinaryFrameHeader = try data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                throw FrameCodecError.tooShort
            }
            guard ptr[0] == JustRemoteProtocol.magicBytes.0 && ptr[1] == JustRemoteProtocol.magicBytes.1 else {
                throw FrameCodecError.invalidMagic
            }
            let version = ptr[2]
            guard version == UInt8(JustRemoteProtocol.version) else {
                throw FrameCodecError.unsupportedVersion(version)
            }
            guard let frameType = BinaryFrameType(rawValue: ptr[3]) else {
                throw FrameCodecError.invalidFrameType(ptr[3])
            }
            guard let encoding = BinaryFrameEncoding(rawValue: ptr[4]) else {
                throw FrameCodecError.invalidEncoding(ptr[4])
            }
            let flags = BinaryFrameFlags(rawValue: ptr[5])

            let frameId = readUInt32BE(ptr, offset: 8)
            let displayW = readUInt16BE(ptr, offset: 12)
            let displayH = readUInt16BE(ptr, offset: 14)
            let tileX = readUInt16BE(ptr, offset: 16)
            let tileY = readUInt16BE(ptr, offset: 18)
            let tileW = readUInt16BE(ptr, offset: 20)
            let tileH = readUInt16BE(ptr, offset: 22)
            let timestampMs = readUInt64BE(ptr, offset: 24)

            return BinaryFrameHeader(
                version: version,
                frameType: frameType,
                encoding: encoding,
                flags: flags,
                frameId: frameId,
                displayW: displayW,
                displayH: displayH,
                tileX: tileX,
                tileY: tileY,
                tileW: tileW,
                tileH: tileH,
                timestampMs: timestampMs
            )
        }

        let payload = Data(data.dropFirst(JustRemoteProtocol.binaryHeaderSize))
        return DecodedBinaryFrame(header: header, payload: payload)
    }

    /// Packs a clipboard PNG image (`frameType = 6`, `encoding = 2`) for Mac → iPhone bidirectional image clipboard sync.
    public static func packClipboardImage(
        pngData: Data,
        frameId: UInt32,
        width: Int,
        height: Int,
        timestampMs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)
    ) -> Data {
        let w = UInt16(clamping: max(1, width))
        let h = UInt16(clamping: max(1, height))
        let header = BinaryFrameHeader(
            frameType: .clipboardImage,
            encoding: .png,
            flags: [],
            frameId: frameId,
            displayW: w,
            displayH: h,
            tileX: 0,
            tileY: 0,
            tileW: w,
            tileH: h,
            timestampMs: timestampMs
        )
        return pack(header: header, payload: pngData)
    }

    /// Computes exact clamped integer pixel rectangle in `[0, displayW] x [0, displayH]`.
    public static func computeTilePixelRect(
        viewport: ViewportRect,
        displayW: Int,
        displayH: Int
    ) -> (x: Int, y: Int, w: Int, h: Int) {
        let clamped = viewport.clamped()
        let x0 = max(0, min(displayW - 1, Int(floor(clamped.x * Double(displayW)))))
        let y0 = max(0, min(displayH - 1, Int(floor(clamped.y * Double(displayH)))))
        let x1 = max(x0 + 1, min(displayW, Int(ceil((clamped.x + clamped.w) * Double(displayW)))))
        let y1 = max(y0 + 1, min(displayH, Int(ceil((clamped.y + clamped.h) * Double(displayH)))))
        return (x0, y0, x1 - x0, y1 - y0)
    }

    private static func appendBigEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readUInt16BE(_ ptr: UnsafePointer<UInt8>, offset: Int) -> UInt16 {
        (UInt16(ptr[offset]) << 8) | UInt16(ptr[offset + 1])
    }

    private static func readUInt32BE(_ ptr: UnsafePointer<UInt8>, offset: Int) -> UInt32 {
        (UInt32(ptr[offset]) << 24)
            | (UInt32(ptr[offset + 1]) << 16)
            | (UInt32(ptr[offset + 2]) << 8)
            | UInt32(ptr[offset + 3])
    }

    private static func readUInt64BE(_ ptr: UnsafePointer<UInt8>, offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for i in 0..<8 {
            result = (result << 8) | UInt64(ptr[offset + i])
        }
        return result
    }
}

/// Ultra-fast deterministic pixel-sampling content hasher for zero-CPU idle duplicate frame detection.
public enum FrameContentHasher {
    private static let fnvOffset: UInt64 = 14_695_981_039_346_656_037
    private static let fnvPrime: UInt64 = 1_099_511_628_211

    /// Computes a lightweight 64-bit FNV-1a sample hash across a 24x24 grid of BGRA/RGBA pixels in a CVPixelBuffer.
    public static func hash(pixelBuffer: CVPixelBuffer) -> UInt64 {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 0, height > 0, bytesPerRow >= width * 4,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else {
            return 0
        }

        return sampleGridHash(base: base, width: width, height: height, bytesPerRow: bytesPerRow, bytesPerPixel: 4)
    }

    /// Computes a lightweight 64-bit sample hash from a CGImage's backing pixel data.
    public static func hash(cgImage: CGImage) -> UInt64 {
        guard let provider = cgImage.dataProvider,
              let data = provider.data,
              let ptr = CFDataGetBytePtr(data) else {
            return 0
        }
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = cgImage.bytesPerRow
        let bpp = max(1, cgImage.bitsPerPixel / 8)
        let length = CFDataGetLength(data)
        guard width > 0, height > 0, bytesPerRow > 0, length >= height * bytesPerRow else {
            return 0
        }
        return sampleGridHash(base: ptr, width: width, height: height, bytesPerRow: bytesPerRow, bytesPerPixel: bpp)
    }

    private static func sampleGridHash(
        base: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        bytesPerPixel: Int
    ) -> UInt64 {
        var h = fnvOffset
        mix(&h, UInt64(width))
        mix(&h, UInt64(height))

        let gridX = min(24, width)
        let gridY = min(24, height)
        let stepX = max(1, width / gridX)
        let stepY = max(1, height / gridY)

        var y = 0
        while y < height {
            let rowPtr = base.advanced(by: y * bytesPerRow)
            var x = 0
            while x < width {
                let offset = x * bytesPerPixel
                if bytesPerPixel >= 4 {
                    let word = UInt64(rowPtr[offset])
                        | (UInt64(rowPtr[offset + 1]) << 8)
                        | (UInt64(rowPtr[offset + 2]) << 16)
                        | (UInt64(rowPtr[offset + 3]) << 24)
                    mix(&h, word)
                } else {
                    mix(&h, UInt64(rowPtr[offset]))
                }
                x += stepX
            }
            y += stepY
        }
        return h
    }

    @inline(__always)
    private static func mix(_ h: inout UInt64, _ value: UInt64) {
        h ^= value
        h &*= fnvPrime
    }
}

/// Hardware-friendly ImageIO / CoreGraphics encoder for Retina lossless PNG crisp tiles & micro-dirty patches.
public final class ImageIOFrameEncoder: FrameEncoder, @unchecked Sendable {
    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public init() {}

    public func encodeViewportCrisp(
        frame: CapturedFrame,
        frameId: UInt32,
        viewport: ViewportRect,
        maxLongEdge: Int = 1800,
        pngByteBudget: Int = 900_000,
        jpegFallbackQuality: Double = 0.92,
        forced: Bool = false
    ) -> Data? {
        let canonicalW: Int
        let canonicalH: Int
        if frame.nativeWidth > 0 && frame.nativeHeight > 0 {
            canonicalW = frame.nativeWidth
            canonicalH = frame.nativeHeight
        } else if let pb = frame.pixelBuffer {
            canonicalW = max(1, CVPixelBufferGetWidth(pb))
            canonicalH = max(1, CVPixelBufferGetHeight(pb))
        } else if let cgImage = frame.image {
            canonicalW = max(1, cgImage.width)
            canonicalH = max(1, cgImage.height)
        } else {
            return nil
        }

        // Compute tile coordinates in canonical display pixel space
        let canonicalTile = FrameCodec.computeTilePixelRect(
            viewport: viewport,
            displayW: canonicalW,
            displayH: canonicalH
        )

        // Direct CVPixelBuffer crop avoids materializing a full-screen 2880×2028 CGImage before cropping!
        let cropped: CGImage?
        if let pb = frame.pixelBuffer,
           CVPixelBufferGetWidth(pb) == canonicalW,
           CVPixelBufferGetHeight(pb) == canonicalH,
           let directCrop = Self.cropBGRA32PixelBuffer(
               pb,
               rect: CGRect(x: canonicalTile.x, y: canonicalTile.y, width: canonicalTile.w, height: canonicalTile.h)
           ) {
            cropped = directCrop
        } else if let cgImage = frame.image {
            let srcW = max(1, cgImage.width)
            let srcH = max(1, cgImage.height)
            let scaleX = Double(srcW) / Double(canonicalW)
            let scaleY = Double(srcH) / Double(canonicalH)
            let cropRect = CGRect(
                x: floor(Double(canonicalTile.x) * scaleX),
                y: floor(Double(canonicalTile.y) * scaleY),
                width: max(1.0, ceil(Double(canonicalTile.w) * scaleX)),
                height: max(1.0, ceil(Double(canonicalTile.h) * scaleY))
            ).intersection(CGRect(x: 0, y: 0, width: srcW, height: srcH))
            cropped = (cropRect.width >= 1 && cropRect.height >= 1) ? cgImage.cropping(to: cropRect) : nil
        } else {
            cropped = nil
        }

        guard let cropped else { return nil }

        let cropLongEdge = max(cropped.width, cropped.height)
        let finalTileImage: CGImage
        let isNativeRetina: Bool
        if maxLongEdge > 0 && cropLongEdge > maxLongEdge {
            let ratio = Double(maxLongEdge) / Double(cropLongEdge)
            let dstW = max(2, Int((Double(cropped.width) * ratio).rounded()))
            let dstH = max(2, Int((Double(cropped.height) * ratio).rounded()))
            finalTileImage = Self.resize(cropped, toWidth: dstW, height: dstH) ?? cropped
            isNativeRetina = false
        } else {
            finalTileImage = cropped
            isNativeRetina = true
        }

        var encoding: BinaryFrameEncoding = .png
        var encodedBytes: Data?

        if let pngData = Self.encodePNG(finalTileImage) {
            if pngData.count <= pngByteBudget {
                encodedBytes = pngData
                encoding = .png
            } else if let highQJpeg = Self.encodeJPEG(finalTileImage, quality: jpegFallbackQuality) {
                encodedBytes = highQJpeg
                encoding = .jpeg
            } else {
                encodedBytes = pngData
                encoding = .png
            }
        } else if let highQJpeg = Self.encodeJPEG(finalTileImage, quality: jpegFallbackQuality) {
            encodedBytes = highQJpeg
            encoding = .jpeg
        }

        guard let payload = encodedBytes else { return nil }

        var flags: BinaryFrameFlags = []
        if isNativeRetina { flags.insert(.retinaNativeCrop) }
        if forced { flags.insert(.forcedCrisp) }

        let header = BinaryFrameHeader(
            frameType: .viewportCrisp,
            encoding: encoding,
            flags: flags,
            frameId: frameId,
            displayW: UInt16(clamping: canonicalW),
            displayH: UInt16(clamping: canonicalH),
            tileX: UInt16(clamping: canonicalTile.x),
            tileY: UInt16(clamping: canonicalTile.y),
            tileW: UInt16(clamping: canonicalTile.w),
            tileH: UInt16(clamping: canonicalTile.h),
            timestampMs: frame.timestampMs
        )
        return FrameCodec.pack(header: header, payload: payload)
    }

    /// Computes a clamped union bounding box for micro-dirty UI updates (e.g. button hovers, carets, typing)
    /// whose combined area stays within `maxAreaRatio` (default `15%`), padded by `padding` pixels to protect subpixel text edges.
    public static func unionMicroDirtyRect(
        _ dirtyRects: [CGRect],
        displayW: Int,
        displayH: Int,
        maxAreaRatio: Double = 0.15,
        padding: CGFloat = 2.0
    ) -> CGRect? {
        guard !dirtyRects.isEmpty, displayW > 0, displayH > 0 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: displayW, height: displayH)
        var union = CGRect.null
        for rect in dirtyRects {
            let clamped = rect.intersection(bounds)
            if !clamped.isNull && clamped.width >= 1 && clamped.height >= 1 {
                union = union.isNull ? clamped : union.union(clamped)
            }
        }
        guard !union.isNull else { return nil }
        let padded = union.insetBy(dx: -padding, dy: -padding).integral.intersection(bounds)
        guard padded.width >= 2, padded.height >= 2 else { return nil }
        let ratio = (padded.width * padded.height) / (Double(displayW) * Double(displayH))
        guard ratio <= maxAreaRatio else { return nil }
        return padded
    }

    /// Crops a micro-dirty sub-region directly from the native Retina `CVPixelBuffer` (avoiding full-screen CGImage allocation)
    /// and encodes it as a tiny lossless PNG patch (`frameType = 4, encoding = 2`) so hovers & typing NEVER blur the screen.
    public func encodeLosslessDirtyRectPatch(
        frame: CapturedFrame,
        frameId: UInt32,
        dirtyRect: CGRect,
        maxBytes: Int = 220_000
    ) -> Data? {
        let canonicalW = max(1, frame.nativeWidth)
        let canonicalH = max(1, frame.nativeHeight)
        let clamped = dirtyRect.integral.intersection(CGRect(x: 0, y: 0, width: canonicalW, height: canonicalH))
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }

        let cropped: CGImage?
        if let pb = frame.pixelBuffer,
           CVPixelBufferGetWidth(pb) == canonicalW,
           CVPixelBufferGetHeight(pb) == canonicalH,
           let fastCropped = Self.cropBGRA32PixelBuffer(pb, rect: clamped) {
            cropped = fastCropped
        } else if let cgImage = frame.image {
            let srcW = max(1, cgImage.width)
            let srcH = max(1, cgImage.height)
            let scaleX = Double(srcW) / Double(canonicalW)
            let scaleY = Double(srcH) / Double(canonicalH)
            let cropRect = CGRect(
                x: floor(clamped.origin.x * scaleX),
                y: floor(clamped.origin.y * scaleY),
                width: max(2.0, ceil(clamped.width * scaleX)),
                height: max(2.0, ceil(clamped.height * scaleY))
            ).intersection(CGRect(x: 0, y: 0, width: srcW, height: srcH))
            cropped = (cropRect.width >= 2 && cropRect.height >= 2) ? cgImage.cropping(to: cropRect) : nil
        } else {
            cropped = nil
        }

        guard let patchImage = cropped,
              let pngData = Self.encodePNG(patchImage, fastFilter: true),
              pngData.count <= maxBytes else {
            return nil
        }

        let header = BinaryFrameHeader(
            frameType: .dirtyRectPatch,
            encoding: .png,
            flags: [.retinaNativeCrop],
            frameId: frameId,
            displayW: UInt16(clamping: canonicalW),
            displayH: UInt16(clamping: canonicalH),
            tileX: UInt16(clamping: Int(clamped.origin.x)),
            tileY: UInt16(clamping: Int(clamped.origin.y)),
            tileW: UInt16(clamping: Int(clamped.width)),
            tileH: UInt16(clamping: Int(clamped.height)),
            timestampMs: frame.timestampMs
        )
        return FrameCodec.pack(header: header, payload: pngData)
    }

    private static func cropBGRA32PixelBuffer(_ pixelBuffer: CVPixelBuffer, rect: CGRect) -> CGImage? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }
        let pbW = CVPixelBufferGetWidth(pixelBuffer)
        let pbH = CVPixelBufferGetHeight(pixelBuffer)
        let cropX = max(0, min(pbW - 1, Int(rect.origin.x)))
        let cropY = max(0, min(pbH - 1, Int(rect.origin.y)))
        let cropW = min(pbW - cropX, Int(rect.width))
        let cropH = min(pbH - cropY, Int(rect.height))
        guard cropW >= 2, cropH >= 2 else { return nil }

        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let srcBase = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let dstBytesPerRow = cropW * 4
        var copied = Data(count: dstBytesPerRow * cropH)
        copied.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else { return }
            for row in 0..<cropH {
                let srcPtr = srcBase.advanced(by: (cropY + row) * srcBytesPerRow + cropX * 4)
                let dstPtr = dstBase.advanced(by: row * dstBytesPerRow)
                memcpy(dstPtr, srcPtr, dstBytesPerRow)
            }
        }

        guard let provider = CGDataProvider(data: copied as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(
            width: cropW,
            height: cropH,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: dstBytesPerRow,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Packs a hardware-encoded H.264 (`encoding = 4`) or HEVC (`encoding = 5`) Annex-B access unit (`frameType = 3`).
    public static func packVideoFrame(
        unit: EncodedVideoUnit,
        frameId: UInt32,
        displayW: Int,
        displayH: Int,
        timestampMs: UInt64
    ) -> Data {
        var flags: BinaryFrameFlags = []
        if unit.isKeyframe { flags.insert(.h264Keyframe) }
        if unit.isHardwareAccelerated { flags.insert(.h264HardwareEncoded) }

        let w = UInt16(clamping: max(1, displayW))
        let h = UInt16(clamping: max(1, displayH))
        let header = BinaryFrameHeader(
            frameType: .hardwareH264,
            encoding: unit.codec.binaryEncoding,
            flags: flags,
            frameId: frameId,
            displayW: w,
            displayH: h,
            tileX: 0,
            tileY: 0,
            tileW: w,
            tileH: h,
            timestampMs: timestampMs
        )
        return FrameCodec.pack(header: header, payload: unit.annexBData)
    }

    public static func packH264Frame(
        unit: EncodedVideoUnit,
        frameId: UInt32,
        displayW: Int,
        displayH: Int,
        timestampMs: UInt64
    ) -> Data {
        packVideoFrame(unit: unit, frameId: frameId, displayW: displayW, displayH: displayH, timestampMs: timestampMs)
    }

    public static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: min(max(quality, 0.1), 1.0)
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func encodePNG(_ image: CGImage, fastFilter: Bool = true) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        if fastFilter {
            // Single-pass PNG SUB filter skips 5-filter exhaustive search per scanline:
            // 3-5x faster encoding on Retina UI/text while keeping lossless byte size compact.
            let pngOptions: [CFString: Any] = [
                kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_SUB
            ]
            let options: [CFString: Any] = [
                kCGImagePropertyPNGDictionary: pngOptions
            ]
            CGImageDestinationAddImage(dest, image, options as CFDictionary)
        } else {
            CGImageDestinationAddImage(dest, image, nil)
        }
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func resize(_ image: CGImage, toWidth width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        // Standardize on sRGB via ColorSync so Display P3 Macs render accurately without washout in Safari/Web.
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
