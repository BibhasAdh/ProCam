import Foundation
import ImageIO

/// Merges ProCam's metadata (GPS, artist, copyright, software) into an image's metadata.
/// It's a pure function over dictionaries, so it's unit-tested. AVFoundation applies the
/// result through MetadataCustomizer.
enum MetadataWriter {
    static let software = "ProCam"

    static func merged(_ base: [String: Any], with extra: CaptureMetadata) -> [String: Any] {
        var metadata = base

        var tiff = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        tiff[kCGImagePropertyTIFFSoftware as String] = software
        if !extra.artist.isEmpty { tiff[kCGImagePropertyTIFFArtist as String] = extra.artist }
        if !extra.copyright.isEmpty { tiff[kCGImagePropertyTIFFCopyright as String] = extra.copyright }
        metadata[kCGImagePropertyTIFFDictionary as String] = tiff

        if let geo = extra.geo {
            metadata[kCGImagePropertyGPSDictionary as String] = gpsDictionary(for: geo)
        }
        return metadata
    }

    static func gpsDictionary(for geo: GeoTag) -> [String: Any] {
        let utc = TimeZone(identifier: "UTC") ?? .current
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = utc
        date.dateFormat = "yyyy:MM:dd"
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.timeZone = utc
        time.dateFormat = "HH:mm:ss.SS"

        return [
            kCGImagePropertyGPSLatitude as String: abs(geo.latitude),
            kCGImagePropertyGPSLatitudeRef as String: geo.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(geo.longitude),
            kCGImagePropertyGPSLongitudeRef as String: geo.longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSAltitude as String: abs(geo.altitude),
            kCGImagePropertyGPSAltitudeRef as String: geo.altitude >= 0 ? 0 : 1,
            kCGImagePropertyGPSHPositioningError as String: geo.horizontalAccuracy,
            kCGImagePropertyGPSDateStamp as String: date.string(from: geo.timestamp),
            kCGImagePropertyGPSTimeStamp as String: time.string(from: geo.timestamp)
        ]
    }
}
