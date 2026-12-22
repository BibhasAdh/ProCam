import CoreLocation
import Foundation
import Photos

/// Saves captures to the Photos library. A RAW+processed pair becomes one asset, with the
/// DNG attached as the alternate resource, the same way the system Camera stores RAW+JPEG.
/// A Live Photo gets its movie attached as the paired video.
enum PhotoLibrarySaver {
    enum SaveError: LocalizedError {
        case notAuthorized
        case nothingToSave

        var errorDescription: String? {
            switch self {
            case .notAuthorized: return "Photo library access was denied. Enable it in Settings."
            case .nothingToSave: return "The capture produced no image data."
            }
        }
    }

    static func save(_ output: CaptureOutput) async throws {
        let movieURL = output.livePhotoMovieURL
        defer {
            // The movie is moved into the library on success; otherwise clean up the temp file.
            if let movieURL { try? FileManager.default.removeItem(at: movieURL) }
        }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.notAuthorized }

        let processed = output.processedData
        let raw = output.rawData
        guard processed != nil || raw != nil else { throw SaveError.nothingToSave }

        let pairedMovie = movieURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let location = output.geo.map {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude),
                       altitude: $0.altitude,
                       horizontalAccuracy: $0.horizontalAccuracy,
                       verticalAccuracy: -1,
                       timestamp: $0.timestamp)
        }

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let rawOptions = PHAssetResourceCreationOptions()
            rawOptions.uniformTypeIdentifier = "com.adobe.raw-image"
            if let processed {
                request.addResource(with: .photo, data: processed, options: nil)
                if let raw {
                    request.addResource(with: .alternatePhoto, data: raw, options: rawOptions)
                }
                if let pairedMovie {
                    let movieOptions = PHAssetResourceCreationOptions()
                    movieOptions.shouldMoveFile = true
                    request.addResource(with: .pairedVideo, fileURL: pairedMovie, options: movieOptions)
                }
            } else if let raw {
                request.addResource(with: .photo, data: raw, options: rawOptions)
            }
            if let location { request.location = location }
        }
        Log.capture.info("Saved photo (processed: \(processed?.count ?? 0) B, raw: \(raw?.count ?? 0) B"
                         + "\(pairedMovie != nil ? ", live" : "")\(location != nil ? ", geotagged" : ""))")
    }
}
