import Foundation
import LockedCameraCapture

/// Photos taken with the Lock Screen camera are written by the capture extension into a
/// session folder, because it can't reach the photo library while the phone is locked. When
/// ProCam next opens, they are moved into the library and the session is cleared.
enum LockedCaptureImporter {
    /// Returns how many photos were imported.
    @MainActor
    static func importPending() async -> Int {
        let manager = LockedCameraCaptureManager.shared
        var imported = 0
        for folder in manager.sessionContentURLs {
            let files = photoFiles(in: folder)
            var failed = false
            for file in files {
                guard let data = try? Data(contentsOf: file) else { continue }
                let isRAW = file.pathExtension.lowercased() == "dng"
                let output = CaptureOutput(processedData: isRAW ? nil : data, rawData: isRAW ? data : nil, thumbnail: nil,
                                           format: isRAW ? .raw : .heif, zoom: 1, livePhotoMovieURL: nil, geo: nil)
                do {
                    try await PhotoLibrarySaver.save(output)
                    imported += 1
                } catch {
                    failed = true
                    Log.capture.error("Lock Screen import failed: \(error.localizedDescription)")
                }
            }
            // Keep the session if anything failed, so the photos aren't lost.
            guard !failed else { continue }
            do {
                try await manager.invalidateSessionContent(at: folder)
            } catch {
                Log.capture.error("Lock Screen session cleanup failed: \(error.localizedDescription)")
            }
        }
        if imported > 0 { Log.capture.info("Imported \(imported) Lock Screen photos") }
        return imported
    }

    private static func photoFiles(in folder: URL) -> [URL] {
        let extensions: Set<String> = ["heic", "heif", "jpg", "jpeg", "dng"]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { extensions.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
