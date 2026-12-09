import CoreImage
import Foundation
import ImageIO

/// Develops a single Bayer RAW frame into HEIF while skipping the iPhone's computational
/// pipeline: no multi-frame fusion, Deep Fusion, Smart HDR, local tone mapping, luminance noise
/// reduction or sharpening. What's left is demosaic, white balance, lens correction, a global
/// tone curve, and a small amount of chroma noise reduction so colour blotches don't swamp
/// high-ISO shots. Fine luminance grain stays, as on film.
enum NaturalDeveloper {
    enum DevelopError: LocalizedError {
        case unreadableRAW, renderFailed

        var errorDescription: String? {
            switch self {
            case .unreadableRAW: return "The RAW file could not be read."
            case .renderFailed: return "The Natural image could not be rendered."
            }
        }
    }

    nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false])

    static func develop(dng: Data, tone: NaturalTone, zoom: Double) throws -> Data {
        guard let filter = CIRAWFilter(imageData: dng, identifierHint: "com.adobe.raw-image") else {
            throw DevelopError.unreadableRAW
        }
        if filter.isLuminanceNoiseReductionSupported { filter.luminanceNoiseReductionAmount = 0 }
        if filter.isColorNoiseReductionSupported { filter.colorNoiseReductionAmount = 0.2 }
        if filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
        if filter.isDetailSupported { filter.detailAmount = 0 }
        if filter.isLocalToneMapSupported { filter.localToneMapAmount = 0 }
        if filter.isLensCorrectionSupported { filter.isLensCorrectionEnabled = true }
        filter.extendedDynamicRangeAmount = 0
        filter.boostAmount = tone.boost

        guard var image = filter.outputImage else { throw DevelopError.renderFailed }

        // Bayer RAW is always the full sensor, so redo the digital zoom the user framed with.
        if zoom > 1.01 {
            let extent = image.extent
            let width = extent.width / zoom
            let height = extent.height / zoom
            let crop = CGRect(x: extent.midX - width / 2, y: extent.midY - height / 2, width: width, height: height).integral
            image = image.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        }

        image = image.settingProperties(metadata(from: dng))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3),
              let heif = context.heifRepresentation(
                of: image,
                format: .RGBA8,
                colorSpace: colorSpace,
                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92]
              ) else {
            throw DevelopError.renderFailed
        }
        return heif
    }

    /// EXIF/TIFF/GPS metadata from the DNG. The orientation tag is reset to "up" because
    /// CIRAWFilter has already rotated the pixels.
    private static func metadata(from dng: Data) -> [String: Any] {
        guard let source = CGImageSourceCreateWithData(dng as CFData, nil),
              var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return [:]
        }
        properties[kCGImagePropertyOrientation as String] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            tiff[kCGImagePropertyTIFFSoftware as String] = "ProCam Natural"
            properties[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        // Drop size and DNG-specific keys; the HEIF writer fills in the correct ones.
        for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDNGDictionary] {
            properties.removeValue(forKey: key as String)
        }
        return properties
    }
}
