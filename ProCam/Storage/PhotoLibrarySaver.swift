import Foundation
import Photos

/// Saves captures to the Photos library. A RAW+processed pair becomes one asset, with the
/// DNG attached as the alternate resource, the same way the system Camera stores RAW+JPEG.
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
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.notAuthorized }

        let processed = output.processedData
        let raw = output.rawData
        guard processed != nil || raw != nil else { throw SaveError.nothingToSave }

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let rawOptions = PHAssetResourceCreationOptions()
            rawOptions.uniformTypeIdentifier = "com.adobe.raw-image"
            if let processed {
                request.addResource(with: .photo, data: processed, options: nil)
                if let raw {
                    request.addResource(with: .alternatePhoto, data: raw, options: rawOptions)
                }
            } else if let raw {
                request.addResource(with: .photo, data: raw, options: rawOptions)
            }
        }
        Log.capture.info("Saved photo (processed: \(processed?.count ?? 0) B, raw: \(raw?.count ?? 0) B)")
    }
}
