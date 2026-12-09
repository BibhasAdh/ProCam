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
}

struct ProcessedCapture: @unchecked Sendable {
    let output: CaptureOutput
    let review: ReviewItem?
}

/// Post-capture work, done off the main actor: develops Natural captures, then builds the
/// viewer item.
enum CapturePipeline {
    static let reviewDisplaySize = 2048

    static var reviewDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ProCamReview", isDirectory: true)
    }

    static func clearReviewCache() {
        try? FileManager.default.removeItem(at: reviewDirectory)
    }

    static func process(_ output: CaptureOutput, tone: NaturalTone) async throws -> ProcessedCapture {
        var final = output
        if output.format.isNatural, let raw = output.rawData {
            let start = Date()
            let heif = try NaturalDeveloper.develop(dng: raw, tone: tone, zoom: output.zoom)
            Log.capture.info("Natural develop took \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
            final = CaptureOutput(processedData: heif,
                                  rawData: output.format == .naturalRaw ? raw : nil,
                                  thumbnail: output.thumbnail,
                                  format: output.format,
                                  zoom: output.zoom)
        }
        return ProcessedCapture(output: final, review: makeReviewItem(final))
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
                          info: infoLines(from: properties, format: output.format, size: CGSize(width: cgImage.width, height: cgImage.height)))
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
