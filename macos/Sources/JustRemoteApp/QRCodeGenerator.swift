import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Generates and caches razor-sharp, integer-scaled QR code `CGImage`s with zero interpolation blur.
@MainActor
enum QRCodeGenerator {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])
    private static var lastPayload: String?
    private static var lastImage: CGImage?

    /// Generates (or returns the cached) pixel-exact `CGImage` for the given payload string.
    /// Caching avoids regenerating `CIFilter` + `CIContext` every second during live telemetry updates.
    static func makeCGImage(from string: String, correctionLevel: String = "M", targetPixels: CGFloat = 320) -> CGImage? {
        guard !string.isEmpty else {
            return nil
        }
        let cacheKey = "\(correctionLevel)|\(Int(targetPixels))|\(string)"
        if lastPayload == cacheKey, let cached = lastImage {
            return cached
        }
        guard let data = string.data(using: .utf8) else {
            return nil
        }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = correctionLevel

        guard let outputImage = filter.outputImage else {
            return nil
        }

        let extent = outputImage.extent.integral
        guard extent.width > 0, extent.height > 0 else {
            return nil
        }

        // Integer scale factor preserves crisp 90-degree module edges without subpixel anti-aliasing.
        let moduleScale = max(1, floor(targetPixels / max(extent.width, extent.height)))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: moduleScale, y: moduleScale))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent.integral) else {
            return nil
        }
        lastPayload = cacheKey
        lastImage = cgImage
        return cgImage
    }
}
