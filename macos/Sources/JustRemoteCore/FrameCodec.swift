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
    // Reserved: 3 (legacy webp — never reuse wire ID)
    case h264 = 4
    case hevc = 5
    case aacADTS = 6
    case qoiLzfse = 7
    case pcmS16LE = 8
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
        forced: Bool = false,
        preferQOILZFSE: Bool = false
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

        let cropLongEdge = max(canonicalTile.w, canonicalTile.h)
        let needsDownscale = (maxLongEdge > 0 && cropLongEdge > maxLongEdge)

        // Fast zero-copy path: encode native 1:1 Retina crop directly from CVPixelBuffer 32BGRA -> QOI + LZFSE
        // without allocating an intermediate CGImage or copying pixels!
        var directOverBudgetQOI: Data? = nil
        if preferQOILZFSE,
           !needsDownscale,
           let pb = frame.pixelBuffer,
           CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA,
           CVPixelBufferGetWidth(pb) == canonicalW,
           CVPixelBufferGetHeight(pb) == canonicalH,
           let qoiPayload = QOICodec.encodePixelBufferBGRA32ToQOILZFSE(
               pb,
               cropX: canonicalTile.x,
               cropY: canonicalTile.y,
               cropW: canonicalTile.w,
               cropH: canonicalTile.h
           ) {
            if qoiPayload.count <= pngByteBudget {
                var flags: BinaryFrameFlags = [.retinaNativeCrop]
                if forced { flags.insert(.forcedCrisp) }
                return Self.packTileFrame(
                    frameType: .viewportCrisp,
                    encoding: .qoiLzfse,
                    flags: flags,
                    frameId: frameId,
                    displayW: canonicalW,
                    displayH: canonicalH,
                    tileX: canonicalTile.x,
                    tileY: canonicalTile.y,
                    tileW: canonicalTile.w,
                    tileH: canonicalTile.h,
                    timestampMs: frame.timestampMs,
                    payload: qoiPayload
                )
            }
            // Reuse the already-encoded QOI result below so over-budget frames fall straight through to JPEG without a 2nd QOI pass!
            directOverBudgetQOI = qoiPayload
        }

        // Direct CVPixelBuffer crop avoids materializing a full-screen 2880×2028 CGImage before cropping!
        guard let cropped = Self.cropFrameRegion(
            frame,
            canonicalRect: CGRect(x: canonicalTile.x, y: canonicalTile.y, width: canonicalTile.w, height: canonicalTile.h),
            canonicalW: canonicalW,
            canonicalH: canonicalH,
            minDimension: 1
        ) else {
            return nil
        }

        let finalTileImage: CGImage
        let isNativeRetina: Bool
        if maxLongEdge > 0 && max(cropped.width, cropped.height) > maxLongEdge {
            let ratio = Double(maxLongEdge) / Double(max(cropped.width, cropped.height))
            let dstW = max(2, Int((Double(cropped.width) * ratio).rounded()))
            let dstH = max(2, Int((Double(cropped.height) * ratio).rounded()))
            finalTileImage = Self.resize(cropped, toWidth: dstW, height: dstH) ?? cropped
            isNativeRetina = false
        } else {
            finalTileImage = cropped
            isNativeRetina = true
        }

        let losslessCandidate: (BinaryFrameEncoding, Data)? = {
            if let overBudgetQOI = directOverBudgetQOI {
                return (.qoiLzfse, overBudgetQOI)
            }
            if preferQOILZFSE, let qoi = QOICodec.encodeCGImageToQOILZFSE(finalTileImage) {
                return (.qoiLzfse, qoi)
            }
            if let png = Self.encodePNG(finalTileImage) {
                return (.png, png)
            }
            return nil
        }()

        let encoding: BinaryFrameEncoding
        let payload: Data
        var tileIsNativeRetina = isNativeRetina
        if let (losslessEnc, losslessData) = losslessCandidate, losslessData.count <= pngByteBudget {
            encoding = losslessEnc
            payload = losslessData
        } else if var jpeg = Self.encodeJPEG(finalTileImage, quality: jpegFallbackQuality) {
            var jpegDownscaled = false
            if pngByteBudget <= 400_000, jpeg.count > pngByteBudget {
                let lowerQ = max(0.55, jpegFallbackQuality - 0.22)
                if let qJpeg = Self.encodeJPEG(finalTileImage, quality: lowerQ) {
                    jpeg = qJpeg
                }
                if jpeg.count > pngByteBudget {
                    let scale = max(0.45, min(0.85, sqrt(Double(pngByteBudget) / Double(jpeg.count)) * 0.92))
                    let dstW = max(320, Int((Double(finalTileImage.width) * scale).rounded()))
                    let dstH = max(240, Int((Double(finalTileImage.height) * scale).rounded()))
                    if let smaller = Self.resize(finalTileImage, toWidth: dstW, height: dstH),
                       let sJpeg = Self.encodeJPEG(smaller, quality: lowerQ) {
                        jpeg = sJpeg
                        jpegDownscaled = true
                    }
                }
            }
            // Only fall back to lossy JPEG when it meaningfully saves bandwidth (>= 25%) over
            // the already-encoded lossless frame; otherwise ship exact lossless pixels.
            if let (losslessEnc, losslessData) = losslessCandidate,
               jpeg.count >= losslessData.count * 3 / 4 {
                encoding = losslessEnc
                payload = losslessData
            } else {
                encoding = .jpeg
                payload = jpeg
                if jpegDownscaled {
                    tileIsNativeRetina = false
                }
            }
        } else if let (losslessEnc, losslessData) = losslessCandidate {
            encoding = losslessEnc
            payload = losslessData
        } else {
            return nil
        }

        var flags: BinaryFrameFlags = []
        if tileIsNativeRetina { flags.insert(.retinaNativeCrop) }
        if forced { flags.insert(.forcedCrisp) }

        return Self.packTileFrame(
            frameType: .viewportCrisp,
            encoding: encoding,
            flags: flags,
            frameId: frameId,
            displayW: canonicalW,
            displayH: canonicalH,
            tileX: canonicalTile.x,
            tileY: canonicalTile.y,
            tileW: canonicalTile.w,
            tileH: canonicalTile.h,
            timestampMs: frame.timestampMs,
            payload: payload
        )
    }

    /// Clips compositor dirty rects to the active zoomed viewport pixel rect so updates strictly outside
    /// a zoomed reading area never force a full-screen video frame or bloat the micro-dirty union past 15%.
    /// Returns `nil` when full-screen or when `dirtyRects` is empty (caller uses normal full-frame path).
    public static func clipDirtyRectsToViewport(
        _ dirtyRects: [CGRect],
        viewport: ViewportRect,
        displayW: Int,
        displayH: Int
    ) -> [CGRect]? {
        guard viewport.isZoomed, !dirtyRects.isEmpty, displayW > 0, displayH > 0 else {
            return nil
        }
        let tile = FrameCodec.computeTilePixelRect(viewport: viewport, displayW: displayW, displayH: displayH)
        let vpBounds = CGRect(x: tile.x, y: tile.y, width: tile.w, height: tile.h)
        return dirtyRects.compactMap { rect in
            let clipped = rect.intersection(vpBounds)
            guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
            return clipped
        }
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
    /// and encodes it as a tiny lossless QOI+LZFSE (`encoding = 7`) or PNG (`encoding = 2`) patch (`frameType = 4`).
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

        let cropX = Int(clamped.origin.x)
        let cropY = Int(clamped.origin.y)
        let cropW = Int(clamped.width)
        let cropH = Int(clamped.height)

        if preferQOILZFSE,
           let pb = frame.pixelBuffer,
           CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA,
           CVPixelBufferGetWidth(pb) == canonicalW,
           CVPixelBufferGetHeight(pb) == canonicalH {
            guard let qoiData = QOICodec.encodePixelBufferBGRA32ToQOILZFSE(
                pb,
                cropX: cropX,
                cropY: cropY,
                cropW: cropW,
                cropH: cropH
            ), qoiData.count <= maxBytes else {
                return nil
            }
            return Self.packTileFrame(
                frameType: .dirtyRectPatch,
                encoding: .qoiLzfse,
                flags: [.retinaNativeCrop],
                frameId: frameId,
                displayW: canonicalW,
                displayH: canonicalH,
                tileX: cropX,
                tileY: cropY,
                tileW: cropW,
                tileH: cropH,
                timestampMs: frame.timestampMs,
                payload: qoiData
            )
        }

        guard let patchImage = Self.cropFrameRegion(
            frame,
            canonicalRect: clamped,
            canonicalW: canonicalW,
            canonicalH: canonicalH,
            minDimension: 2
        ) else {
            return nil
        }
        let encoding: BinaryFrameEncoding
        let payload: Data
        if preferQOILZFSE,
           let qoiData = QOICodec.encodeCGImageToQOILZFSE(patchImage),
           qoiData.count <= maxBytes {
            encoding = .qoiLzfse
            payload = qoiData
        } else if !preferQOILZFSE,
                  let pngData = Self.encodePNG(patchImage, fastFilter: true),
                  pngData.count <= maxBytes {
            encoding = .png
            payload = pngData
        } else {
            return nil
        }

        return Self.packTileFrame(
            frameType: .dirtyRectPatch,
            encoding: encoding,
            flags: [.retinaNativeCrop],
            frameId: frameId,
            displayW: canonicalW,
            displayH: canonicalH,
            tileX: cropX,
            tileY: cropY,
            tileW: cropW,
            tileH: cropH,
            timestampMs: frame.timestampMs,
            payload: payload
        )
    }

    private static func packTileFrame(
        frameType: BinaryFrameType,
        encoding: BinaryFrameEncoding,
        flags: BinaryFrameFlags,
        frameId: UInt32,
        displayW: Int,
        displayH: Int,
        tileX: Int,
        tileY: Int,
        tileW: Int,
        tileH: Int,
        timestampMs: UInt64,
        payload: Data
    ) -> Data {
        let header = BinaryFrameHeader(
            frameType: frameType,
            encoding: encoding,
            flags: flags,
            frameId: frameId,
            displayW: UInt16(clamping: displayW),
            displayH: UInt16(clamping: displayH),
            tileX: UInt16(clamping: tileX),
            tileY: UInt16(clamping: tileY),
            tileW: UInt16(clamping: tileW),
            tileH: UInt16(clamping: tileH),
            timestampMs: timestampMs
        )
        return FrameCodec.pack(header: header, payload: payload)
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

    private static func cropFrameRegion(
        _ frame: CapturedFrame,
        canonicalRect: CGRect,
        canonicalW: Int,
        canonicalH: Int,
        minDimension: CGFloat
    ) -> CGImage? {
        if let pb = frame.pixelBuffer,
           CVPixelBufferGetWidth(pb) == canonicalW,
           CVPixelBufferGetHeight(pb) == canonicalH,
           let direct = Self.cropBGRA32PixelBuffer(pb, rect: canonicalRect) {
            return direct
        }
        guard let cgImage = frame.image else { return nil }
        let srcW = max(1, cgImage.width)
        let srcH = max(1, cgImage.height)
        let scaleX = Double(srcW) / Double(canonicalW)
        let scaleY = Double(srcH) / Double(canonicalH)
        let cropRect = CGRect(
            x: floor(canonicalRect.origin.x * scaleX),
            y: floor(canonicalRect.origin.y * scaleY),
            width: max(minDimension, ceil(canonicalRect.width * scaleX)),
            height: max(minDimension, ceil(canonicalRect.height * scaleY))
        ).intersection(CGRect(x: 0, y: 0, width: srcW, height: srcH))
        return (cropRect.width >= minDimension && cropRect.height >= minDimension) ? cgImage.cropping(to: cropRect) : nil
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

/// Zero-dependency pure-Swift QOI + Apple `COMPRESSION_LZFSE` lossless codec (`BinaryFrameEncoding.qoiLzfse = 7`).
/// Wire payload: `[4B BE UInt32 uncompressedQoiLength][LZFSE(qoiData)]`, where `qoiData` is standard QOI
/// (`"qoif"` + BE width + BE height + `channels = 4` RGBA + `colorspace = 0` sRGB + ops + 8B end marker).
public enum QOICodec {
    private static let maxDecodedBytes = 64_000_000

    public static func encodePixelBufferBGRA32ToQOILZFSE(
        _ pixelBuffer: CVPixelBuffer,
        cropX: Int,
        cropY: Int,
        cropW: Int,
        cropH: Int
    ) -> Data? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }
        let pbW = CVPixelBufferGetWidth(pixelBuffer)
        let pbH = CVPixelBufferGetHeight(pixelBuffer)
        let x0 = max(0, min(pbW - 1, cropX))
        let y0 = max(0, min(pbH - 1, cropY))
        let w = min(pbW - x0, cropW)
        let h = min(pbH - y0, cropH)
        guard w >= 1, h >= 1 else { return nil }

        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else {
            return nil
        }
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard bpr >= (x0 + w) * 4 else { return nil }
        return encodeBGRA32ToQOILZFSE(base: base, bytesPerRow: bpr, cropX: x0, cropY: y0, width: w, height: h)
    }

    public static func encodeCGImageToQOILZFSE(_ image: CGImage) -> Data? {
        let w = image.width
        let h = image.height
        guard w >= 1, h >= 1, w * h <= maxDecodedBytes / 4 else { return nil }
        let bpr = w * 4
        var bgra = [UInt8](repeating: 0, count: bpr * h)
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let drawn: Bool = bgra.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: bpr,
                      space: sRGB,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return bgra.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            return encodeBGRA32ToQOILZFSE(base: base, bytesPerRow: bpr, cropX: 0, cropY: 0, width: w, height: h)
        }
    }

    public static func encodeBGRA32ToQOILZFSE(
        base: UnsafePointer<UInt8>,
        bytesPerRow: Int,
        cropX: Int,
        cropY: Int,
        width: Int,
        height: Int
    ) -> Data? {
        guard width >= 1, height >= 1, width * height <= maxDecodedBytes / 4 else { return nil }
        let maxQoiSize = 14 + width * height * 5 + 8
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: maxQoiSize)
        defer { out.deallocate() }

        // Standard 14-byte QOI header: "qoif", width (BE), height (BE), channels=4, colorspace=0 (sRGB)
        out[0] = 0x71; out[1] = 0x6F; out[2] = 0x69; out[3] = 0x66
        let w32 = UInt32(width)
        let h32 = UInt32(height)
        out[4] = UInt8((w32 >> 24) & 0xFF)
        out[5] = UInt8((w32 >> 16) & 0xFF)
        out[6] = UInt8((w32 >> 8) & 0xFF)
        out[7] = UInt8(w32 & 0xFF)
        out[8] = UInt8((h32 >> 24) & 0xFF)
        out[9] = UInt8((h32 >> 16) & 0xFF)
        out[10] = UInt8((h32 >> 8) & 0xFF)
        out[11] = UInt8(h32 & 0xFF)
        out[12] = 4
        out[13] = 0
        var outIdx = 14

        // Packed BGRA32 (little-endian: 0xFF_RR_GG_BB) lookup table; zero-init represents (0,0,0,0) which never collides with a=0xFF.
        let table = UnsafeMutablePointer<UInt32>.allocate(capacity: 64)
        table.initialize(repeating: 0, count: 64)
        defer { table.deallocate() }

        var pr: UInt8 = 0
        var pg: UInt8 = 0
        var pb: UInt8 = 0
        var prevBGRA: UInt32 = 0xFF00_0000 // (r=0, g=0, b=0, a=255)
        var run = 0

        for y in 0..<height {
            let rowBytes = base.advanced(by: (cropY + y) * bytesPerRow + cropX * 4)
            let rowPixels = UnsafeRawPointer(rowBytes).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width {
                let packedBGRA = rowPixels[x] | 0xFF00_0000
                if packedBGRA == prevBGRA {
                    run &+= 1
                    if run == 62 {
                        out[outIdx] = 0xFD // 0xC0 | 61
                        outIdx &+= 1
                        run = 0
                    }
                } else {
                    if run > 0 {
                        out[outIdx] = UInt8(0xC0 | (run &- 1))
                        outIdx &+= 1
                        run = 0
                    }
                    let b = UInt8(truncatingIfNeeded: packedBGRA)
                    let g = UInt8(truncatingIfNeeded: packedBGRA >> 8)
                    let r = UInt8(truncatingIfNeeded: packedBGRA >> 16)
                    let hash = (Int(r) &* 3 &+ Int(g) &* 5 &+ Int(b) &* 7 &+ 2805) & 63
                    if table[hash] == packedBGRA {
                        out[outIdx] = UInt8(hash)
                        outIdx &+= 1
                    } else {
                        table[hash] = packedBGRA
                        let vr = Int(Int8(bitPattern: r &- pr))
                        let vg = Int(Int8(bitPattern: g &- pg))
                        let vb = Int(Int8(bitPattern: b &- pb))
                        if vr >= -2 && vr <= 1 && vg >= -2 && vg <= 1 && vb >= -2 && vb <= 1 {
                            out[outIdx] = UInt8(0x40 | ((vr &+ 2) << 4) | ((vg &+ 2) << 2) | (vb &+ 2))
                            outIdx &+= 1
                        } else {
                            let vgR = vr &- vg
                            let vgB = vb &- vg
                            if vg >= -32 && vg <= 31 && vgR >= -8 && vgR <= 7 && vgB >= -8 && vgB <= 7 {
                                out[outIdx] = UInt8(0x80 | (vg &+ 32))
                                out[outIdx &+ 1] = UInt8(((vgR &+ 8) << 4) | (vgB &+ 8))
                                outIdx &+= 2
                            } else {
                                out[outIdx] = 0xFE
                                out[outIdx &+ 1] = r
                                out[outIdx &+ 2] = g
                                out[outIdx &+ 3] = b
                                outIdx &+= 4
                            }
                        }
                    }
                    pr = r
                    pg = g
                    pb = b
                    prevBGRA = packedBGRA
                }
            }
        }
        if run > 0 {
            out[outIdx] = UInt8(0xC0 | (run &- 1))
            outIdx &+= 1
        }
        // 8-byte standard QOI end marker
        out[outIdx] = 0; out[outIdx &+ 1] = 0; out[outIdx &+ 2] = 0; out[outIdx &+ 3] = 0
        out[outIdx &+ 4] = 0; out[outIdx &+ 5] = 0; out[outIdx &+ 6] = 0; out[outIdx &+ 7] = 1
        outIdx &+= 8

        let qoiLength = outIdx
        guard qoiLength <= maxDecodedBytes else { return nil }

        // Compress QOI bytes via Apple native LZFSE and prefix 4-byte Big-Endian uncompressed QOI length.
        let dstCap = qoiLength + max(4096, qoiLength / 8)
        var payload = Data(count: 4 + dstCap)
        let written: Int = payload.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            let lenBE = UInt32(qoiLength)
            dstBase[0] = UInt8((lenBE >> 24) & 0xFF)
            dstBase[1] = UInt8((lenBE >> 16) & 0xFF)
            dstBase[2] = UInt8((lenBE >> 8) & 0xFF)
            dstBase[3] = UInt8(lenBE & 0xFF)
            return compression_encode_buffer(
                dstBase.advanced(by: 4),
                dstCap,
                out,
                qoiLength,
                nil,
                COMPRESSION_LZFSE
            )
        }
        guard written > 0 else { return nil }
        payload.count = 4 + written
        return payload
    }
}
