@preconcurrency import AVFoundation
import ImageIO
import UIKit

/// One saved photo: the processed image and/or the RAW DNG, plus a small preview.
/// A bracket produces one of these per frame.
struct CaptureOutput: @unchecked Sendable {
    let processedData: Data?
    let rawData: Data?
    let thumbnail: UIImage?
    /// The format actually captured, after any fallback.
    let format: PhotoFormat
    /// Device zoom factor relative to the lens when the shot was taken.
    let zoom: Double
    /// Paired movie for a Live Photo.
    var livePhotoMovieURL: URL?
    /// Location for the Photos library (already written into EXIF too).
    var geo: GeoTag?

    func replacing(processedData: Data?, rawData: Data?) -> CaptureOutput {
        CaptureOutput(processedData: processedData, rawData: rawData, thumbnail: thumbnail, format: format,
                      zoom: zoom, livePhotoMovieURL: livePhotoMovieURL, geo: geo)
    }
}

/// Everything one shutter press asks for. The engine may retry with a simpler request if
/// AVFoundation rejects a combination (see CameraEngine.capture).
struct CaptureRequest {
    enum Bracket {
        case none
        /// Offsets from the metered exposure (auto exposure).
        case autoBiases([Float])
        /// Explicit frames (manual and priority modes).
        case manual([(seconds: Double, iso: Float)])
    }

    var format: PhotoFormat
    var dimensions: CMVideoDimensions?
    var bracket: Bracket = .none
    var livePhotoMovieURL: URL?
    var depth = false
    var label = "full"

    var isBracket: Bool {
        if case .none = bracket { return false }
        return true
    }

    /// Same capture without the optional extras: no custom size, Live Photo or depth.
    func simplified() -> CaptureRequest {
        var copy = self
        copy.dimensions = nil
        copy.livePhotoMovieURL = nil
        copy.depth = false
        copy.label = "simplified"
        return copy
    }
}

/// Per-shot changes a drive mode makes to the user's settings, e.g. fast processing for a
/// burst. They apply to that capture only; the user's settings are left alone.
struct CaptureOverrides: Sendable {
    var format: PhotoFormat?
    var quality: QualityMode?
    /// One frame: no exposure bracket and no Live Photo.
    var singleFrame = false
    var noFlash = false

    static let none = CaptureOverrides()

    func applied(to settings: CameraSettings) -> CameraSettings {
        var shot = settings
        if let format { shot.photoFormat = format }
        if let quality { shot.quality = quality }
        if singleFrame {
            shot.driveMode = .single
            shot.livePhoto = false
        }
        if noFlash { shot.flash = .off }
        return shot
    }
}

// MARK: - Settings factory

enum PhotoSettingsFactory {
    static func make(settings: CameraSettings, request: CaptureRequest, output: AVCapturePhotoOutput) -> AVCapturePhotoSettings {
        let format = request.format
        let processed = processedFormat(for: format.processedCodec, output: output)
        let rawType = rawPixelFormat(for: format.rawKind, output: output)

        let photoSettings: AVCapturePhotoSettings
        switch request.bracket {
        case .none:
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
        case .autoBiases(let biases):
            photoSettings = bracketSettings(rawType: rawType, processed: processed, output: output,
                                            frames: biases.map {
                AVCaptureAutoExposureBracketedStillImageSettings.autoExposureSettings(exposureTargetBias: $0)
            })
        case .manual(let frames):
            photoSettings = bracketSettings(rawType: rawType, processed: processed, output: output,
                                            frames: frames.map {
                AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(
                    exposureDuration: CMTime(seconds: $0.seconds, preferredTimescale: 1_000_000_000), iso: $0.iso)
            })
        }

        photoSettings.maxPhotoDimensions = request.dimensions ?? output.maxPhotoDimensions

        if request.isBracket {
            // Brackets need every frame fast and identical in processing.
            photoSettings.photoQualityPrioritization = .speed
        } else if rawType == nil || format.rawKind == .proRaw {
            // Bayer RAW is unprocessed, so leave its prioritization at the default.
            let wanted = settings.quality.avValue
            let maximum = output.maxPhotoQualityPrioritization
            photoSettings.photoQualityPrioritization = wanted.rawValue <= maximum.rawValue ? wanted : maximum
        }

        var flash = settings.flash.avValue
        if (rawType != nil && flash == .auto) || request.isBracket { flash = .off }
        if output.supportedFlashModes.contains(flash) {
            photoSettings.flashMode = flash
        }

        if let movieURL = request.livePhotoMovieURL, output.isLivePhotoCaptureEnabled, !request.isBracket, rawType == nil {
            photoSettings.livePhotoMovieFileURL = movieURL
        }

        if request.depth, output.isDepthDataDeliveryEnabled, rawType == nil {
            photoSettings.isDepthDataDeliveryEnabled = true
            photoSettings.embedsDepthDataInPhoto = true
            if output.isPortraitEffectsMatteDeliveryEnabled {
                photoSettings.isPortraitEffectsMatteDeliveryEnabled = true
            }
            photoSettings.enabledSemanticSegmentationMatteTypes = output.enabledSemanticSegmentationMatteTypes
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

    private static func bracketSettings(rawType: OSType?, processed: [String: Any]?, output: AVCapturePhotoOutput,
                                        frames: [AVCaptureBracketedStillImageSettings]) -> AVCapturePhotoBracketSettings {
        // A bracket needs at least one output; fall back to HEIF/JPEG if RAW isn't available.
        let processedOrDefault = (rawType == nil && processed == nil) ? processedFormat(for: .heif, output: output) : processed
        let settings = AVCapturePhotoBracketSettings(rawPixelFormatType: rawType ?? 0,
                                                     processedFormat: processedOrDefault,
                                                     bracketedSettings: frames)
        settings.isLensStabilizationEnabled = output.isLensStabilizationDuringBracketedCaptureSupported
        return settings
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

// MARK: - Metadata

/// Writes ProCam's metadata (GPS, artist, copyright) into each file AVFoundation produces.
/// It starts from the photo's own metadata, so Apple's maker notes (including the Live Photo
/// pairing identifier) are kept.
final class MetadataCustomizer: NSObject, AVCapturePhotoFileDataRepresentationCustomizer {
    private let extra: CaptureMetadata

    init(extra: CaptureMetadata) {
        self.extra = extra
    }

    func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? {
        MetadataWriter.merged(photo.metadata, with: extra)
    }
}

// MARK: - Delegate

/// Collects every image of one capture request. RAW and processed images arrive separately,
/// and a bracket delivers several frames. Reports once the whole capture has finished.
final class PhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private struct Frame {
        var processed: Data?
        var raw: Data?
    }

    private let format: PhotoFormat
    private let zoom: Double
    private let metadata: CaptureMetadata
    private let willCapture: @Sendable () -> Void
    private let completion: @Sendable (Result<[CaptureOutput], Error>) -> Void

    private let lock = NSLock()
    private var frames: [Int: Frame] = [:]
    private var thumbnail: UIImage?
    private var movieURL: URL?
    private var firstError: Error?

    init(format: PhotoFormat,
         zoom: Double,
         metadata: CaptureMetadata,
         willCapture: @escaping @Sendable () -> Void,
         completion: @escaping @Sendable (Result<[CaptureOutput], Error>) -> Void) {
        self.format = format
        self.zoom = zoom
        self.metadata = metadata
        self.willCapture = willCapture
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        willCapture()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            lock.lock()
            firstError = firstError ?? error
            lock.unlock()
            Log.capture.error("Processing failed: \(error.localizedDescription)")
            return
        }
        let data: Data?
        if metadata.isEmpty {
            data = photo.fileDataRepresentation()
        } else {
            data = photo.fileDataRepresentation(with: MetadataCustomizer(extra: metadata))
        }
        let preview = photo.previewCGImageRepresentation()
        let orientation = Self.orientation(from: photo.metadata)

        lock.lock()
        defer { lock.unlock() }
        var frame = frames[photo.sequenceCount] ?? Frame()
        if photo.isRawPhoto {
            frame.raw = data
        } else {
            frame.processed = data
        }
        frames[photo.sequenceCount] = frame
        if thumbnail == nil, let preview {
            thumbnail = UIImage(cgImage: preview, scale: 1, orientation: orientation)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                     duration: CMTime,
                     photoDisplayTime: CMTime,
                     resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        if let error {
            Log.capture.error("Live Photo movie failed: \(error.localizedDescription)")
            return
        }
        lock.lock()
        movieURL = outputFileURL
        lock.unlock()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        lock.lock()
        let result: Result<[CaptureOutput], Error>
        let ordered = frames.keys.sorted().compactMap { frames[$0] }.filter { $0.processed != nil || $0.raw != nil }
        if let failure = error ?? firstError, ordered.isEmpty {
            result = .failure(failure)
        } else if ordered.isEmpty {
            result = .failure(CameraEngineError.noImageData)
        } else {
            let geo = metadata.geo
            result = .success(ordered.enumerated().map { index, frame in
                CaptureOutput(processedData: frame.processed, rawData: frame.raw,
                              thumbnail: index == 0 ? thumbnail : nil,
                              format: format, zoom: zoom,
                              livePhotoMovieURL: index == 0 ? movieURL : nil,
                              geo: geo)
            })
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
