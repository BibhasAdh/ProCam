import CoreImage
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A recent shot for the in-app viewer: a screen-sized image, its metadata, and a temporary
/// file copy of the full-resolution original for sharing.
struct ReviewItem: Identifiable, @unchecked Sendable {
    struct InfoLine: Identifiable, Sendable {
        let id: String
        let value: String
    }

    let id = UUID()
    let image: UIImage
    let fileURL: URL
    let format: PhotoFormat
    let byteCount: Int
    let date: Date
    let info: [InfoLine]
    var histogram: HistogramData?
    /// Name of the look applied to the processed image, if any.
    var look: String?
}

struct ProcessedCapture: @unchecked Sendable {
    let output: CaptureOutput
    let review: ReviewItem?
}

/// Post-capture work, done off the main actor: develops Natural captures, applies the look,
/// then builds the viewer item.
enum CapturePipeline {
    static let reviewDisplaySize = 2048
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static var reviewDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ProCamReview", isDirectory: true)
    }

    static func clearReviewCache() {
        try? FileManager.default.removeItem(at: reviewDirectory)
    }

    static func process(_ output: CaptureOutput, tone: NaturalTone, lut: ColorLUT? = nil) async throws -> ProcessedCapture {
        var final = output
        if output.format.isNatural, let raw = output.rawData {
            let start = Date()
            let heif = try NaturalDeveloper.develop(dng: raw, tone: tone, zoom: output.zoom)
            Log.capture.info("Natural develop took \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
            final = output.replacing(processedData: heif, rawData: output.format == .naturalRaw ? raw : nil)
        }
        var appliedLook: String?
        if let lut, let processed = final.processedData {
            if let graded = applyLook(lut, to: processed) {
                final = final.replacing(processedData: graded, rawData: final.rawData)
                appliedLook = lut.name
            } else {
                Log.capture.error("Look \(lut.name) couldn't be applied; saved without it")
            }
        }
        var review = makeReviewItem(final)
        review?.look = appliedLook
        return ProcessedCapture(output: final, review: review)
    }

    /// Re-encodes a HEIF or JPEG with the look applied. Metadata (including orientation) is
    /// carried over; depth and mattes are not.
    static func applyLook(_ lut: ColorLUT, to data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CIImage(data: data) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        let graded = lut.apply(to: image).cropped(to: image.extent).settingProperties(properties)
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let quality = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92]
        let isJPEG = (CGImageSourceGetType(source) as String?) == UTType.jpeg.identifier
        if isJPEG {
            return context.jpegRepresentation(of: graded, colorSpace: space, options: quality)
        }
        return context.heifRepresentation(of: graded, format: .RGBA8, colorSpace: space, options: quality)
    }

    /// Luma and RGB histogram of a review image.
    static func histogram(of image: CGImage) -> HistogramData? {
        let width = 256
        let height = max(1, Int((Double(image.height) / Double(max(1, image.width)) * 256).rounded()))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                         space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let bins = AssistMath.histogramBins
        var red = [Int](repeating: 0, count: bins)
        var green = [Int](repeating: 0, count: bins)
        var blue = [Int](repeating: 0, count: bins)
        var luma = [Int](repeating: 0, count: bins)
        for i in 0..<(width * height) {
            let r = Int(pixels[i * 4])
            let g = Int(pixels[i * 4 + 1])
            let b = Int(pixels[i * 4 + 2])
            red[r >> 2] += 1
            green[g >> 2] += 1
            blue[b >> 2] += 1
            luma[min(bins - 1, ((2126 * r + 7152 * g + 722 * b) / 10000) >> 2)] += 1
        }
        let total = width * height
        return HistogramData(red: AssistMath.normalizedHistogram(red),
                             green: AssistMath.normalizedHistogram(green),
                             blue: AssistMath.normalizedHistogram(blue),
                             luma: AssistMath.normalizedHistogram(luma),
                             clippedHighlights: luma[bins - 1] * 200 > total,
                             clippedShadows: luma[0] * 200 > total)
    }

    private static func makeReviewItem(_ output: CaptureOutput) -> ReviewItem? {
        guard let data = output.processedData ?? output.rawData,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: reviewDisplaySize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        // Write the original to a temp file so the viewer can share it at full resolution.
        let ext = (CGImageSourceGetType(source) as String?).flatMap { UTType($0)?.preferredFilenameExtension } ?? "heic"
        let url = reviewDirectory.appendingPathComponent("ProCam-\(UUID().uuidString.prefix(8)).\(ext)")
        do {
            try FileManager.default.createDirectory(at: reviewDirectory, withIntermediateDirectories: true)
            try data.write(to: url)
        } catch {
            Log.capture.error("Review file write failed: \(error.localizedDescription)")
        }

        // Developed Natural HEIFs may carry less EXIF than the DNG, so prefer the RAW's metadata.
        var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        if let raw = output.rawData, properties[kCGImagePropertyExifDictionary as String] == nil,
           let rawSource = CGImageSourceCreateWithData(raw as CFData, nil),
           let rawProperties = CGImageSourceCopyPropertiesAtIndex(rawSource, 0, nil) as? [String: Any] {
            properties = rawProperties
        }

        return ReviewItem(image: UIImage(cgImage: cgImage),
                          fileURL: url,
                          format: output.format,
                          byteCount: data.count + (output.processedData != nil ? (output.rawData?.count ?? 0) : 0),
                          date: Date(),
                          info: infoLines(from: properties, format: output.format, size: CGSize(width: cgImage.width, height: cgImage.height)),
                          histogram: histogram(of: cgImage))
    }

    static func infoLines(from properties: [String: Any], format: PhotoFormat, size: CGSize) -> [ReviewItem.InfoLine] {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        var lines: [ReviewItem.InfoLine] = []
        func add(_ key: String, _ value: String?) {
            if let value, !value.isEmpty { lines.append(.init(id: key, value: value)) }
        }

        add("Format", format.label)
        if let width = (properties[kCGImagePropertyPixelWidth as String] as? Int) ?? (exif[kCGImagePropertyExifPixelXDimension as String] as? Int),
           let height = (properties[kCGImagePropertyPixelHeight as String] as? Int) ?? (exif[kCGImagePropertyExifPixelYDimension as String] as? Int) {
            add("Size", "\(width) × \(height) (\(Int((Double(width * height) / 1_000_000).rounded())) MP)")
        }
        if let seconds = exif[kCGImagePropertyExifExposureTime as String] as? Double {
            add("Shutter", ExposureMath.formatShutter(seconds))
        }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first {
            add("ISO", "\(iso)")
        }
        if let aperture = exif[kCGImagePropertyExifFNumber as String] as? Double {
            add("Aperture", String(format: "ƒ/%.1f", aperture))
        }
        if let bias = exif[kCGImagePropertyExifExposureBiasValue as String] as? Double, abs(bias) > 0.01 {
            add("Exposure bias", ExposureMath.formatEV(Float(bias)))
        }
        if let focal = exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? Int {
            add("Focal length", "\(focal) mm (35 mm equiv.)")
        }
        add("Lens", exif[kCGImagePropertyExifLensModel as String] as? String)
        return lines
    }
}
