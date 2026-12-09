@preconcurrency import AVFoundation
import ImageIO
import UIKit

/// Result of one shutter press: the processed image and/or the RAW DNG, plus a small preview.
struct CaptureOutput: @unchecked Sendable {
    let processedData: Data?
    let rawData: Data?
    let thumbnail: UIImage?
    /// The format actually captured, after any fallback.
    let format: PhotoFormat
    /// Device zoom factor when the shot was taken.
    let zoom: Double
}

// MARK: - Settings factory

enum PhotoSettingsFactory {
    static func make(settings: CameraSettings,
                     format: PhotoFormat,
                     output: AVCapturePhotoOutput,
                     dimensions: CMVideoDimensions? = nil) -> AVCapturePhotoSettings {
        let processed = processedFormat(for: format.processedCodec, output: output)
        let rawType = rawPixelFormat(for: format.rawKind, output: output)

        let photoSettings: AVCapturePhotoSettings
        if let rawType {
            if let processed {
                photoSettings = AVCapturePhotoSettings(rawPixelFormatType: rawType, processedFormat: processed)
            } else {
                photoSettings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
            }
        } else {
            // RAW was requested but is unavailable right now, so fall back to a processed image.
            photoSettings = AVCapturePhotoSettings(format: processed ?? processedFormat(for: .heif, output: output))
        }

        photoSettings.maxPhotoDimensions = dimensions ?? output.maxPhotoDimensions

        // Bayer RAW is unprocessed, so leave its prioritization at the default.
        if rawType == nil || format.rawKind == .proRaw {
            let wanted = settings.quality.avValue
            let maximum = output.maxPhotoQualityPrioritization
            photoSettings.photoQualityPrioritization = wanted.rawValue <= maximum.rawValue ? wanted : maximum
        }

        var flash = settings.flash.avValue
        if rawType != nil && flash == .auto { flash = .off }
        if output.supportedFlashModes.contains(flash) {
            photoSettings.flashMode = flash
        }

        if let previewType = photoSettings.availablePreviewPhotoPixelFormatTypes.first {
            photoSettings.previewPhotoFormat = [
                kCVPixelBufferPixelFormatTypeKey as String: previewType,
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 320
            ]
        }
        return photoSettings
    }

    static func processedFormat(for codec: ProcessedCodec?, output: AVCapturePhotoOutput) -> [String: Any]? {
        switch codec {
        case .heif:
            let type: AVVideoCodecType = output.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
            return [AVVideoCodecKey: type]
        case .jpeg:
            return [AVVideoCodecKey: AVVideoCodecType.jpeg]
        case nil:
            return nil
        }
    }

    static func rawPixelFormat(for kind: RawKind, output: AVCapturePhotoOutput) -> OSType? {
        switch kind {
        case .none:
            return nil
        case .bayer:
            return output.availableRawPhotoPixelFormatTypes.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        case .proRaw:
            guard output.isAppleProRAWEnabled else { return nil }
            return output.availableRawPhotoPixelFormatTypes.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
        }
    }
}

// MARK: - Delegate

/// Gathers every image a single capture produces (RAW and processed arrive separately)
/// and reports once the whole capture has finished.
final class PhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let format: PhotoFormat
    private let zoom: Double
    private let willCapture: @Sendable () -> Void
    private let completion: @Sendable (Result<CaptureOutput, Error>) -> Void

    private let lock = NSLock()
    private var processedData: Data?
    private var rawData: Data?
    private var thumbnail: UIImage?
    private var firstError: Error?

    init(format: PhotoFormat,
         zoom: Double,
         willCapture: @escaping @Sendable () -> Void,
         completion: @escaping @Sendable (Result<CaptureOutput, Error>) -> Void) {
        self.format = format
        self.zoom = zoom
        self.willCapture = willCapture
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        willCapture()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        if let error {
            firstError = firstError ?? error
            Log.capture.error("Processing failed: \(error.localizedDescription)")
            return
        }
        let data = photo.fileDataRepresentation()
        if photo.isRawPhoto {
            rawData = data
        } else {
            processedData = data
        }
        if thumbnail == nil, let preview = photo.previewCGImageRepresentation() {
            thumbnail = UIImage(cgImage: preview, scale: 1, orientation: Self.orientation(from: photo.metadata))
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        lock.lock()
        let result: Result<CaptureOutput, Error>
        if let failure = error ?? firstError {
            result = .failure(failure)
        } else if processedData == nil && rawData == nil {
            result = .failure(CameraEngineError.noImageData)
        } else {
            result = .success(CaptureOutput(processedData: processedData, rawData: rawData, thumbnail: thumbnail,
                                            format: format, zoom: zoom))
        }
        lock.unlock()
        completion(result)
    }

    private static func orientation(from metadata: [String: Any]) -> UIImage.Orientation {
        guard let raw = metadata[kCGImagePropertyOrientation as String] as? UInt32,
              let orientation = CGImagePropertyOrientation(rawValue: raw) else {
            return .right
        }
        switch orientation {
        case .up: return .up
        case .upMirrored: return .upMirrored
        case .down: return .down
        case .downMirrored: return .downMirrored
        case .left: return .left
        case .leftMirrored: return .leftMirrored
        case .right: return .right
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
