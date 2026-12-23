import Foundation

/// What the active camera supports. The UI shows only controls and formats the device can use.
/// This file has no AVFoundation, so the gating logic is unit-tested. See
/// DeviceCapabilities+AVFoundation.swift for how it is built from a real device.
struct DeviceCapabilities: Sendable, Equatable {
    var deviceName = "—"
    var deviceID = ""
    var activeLens: Lens = .wide
    var lensFactor: Double = 1

    var minISO: Float = 50
    var maxISO: Float = 3200
    var minShutter: Double = 1.0 / 16000
    var maxShutter: Double = 1.0
    var minEVBias: Float = -8
    var maxEVBias: Float = 8
    var aperture: Float = 1.8

    var supportsCustomExposure = true
    var supportsManualFocus = true
    var supportsManualWhiteBalance = true
    var supportsFocusPointOfInterest = true
    var supportsExposurePointOfInterest = true
    var supportsSmoothAutoFocus = false
    var supportsFocusRangeRestriction = false

    var minZoom: Double = 1
    var maxZoom: Double = 10

    var supportsFlash = false
    var supportsBayerRAW = false
    var supportsProRAW = false
    var supportsHEIF = true
    var photoMegapixels: [Int] = [12]
    var maxQuality: QualityMode = .quality
    var supportsResponsiveCapture = false
    var supportsFastCapturePrioritization = false
    var supportsCameraControl = false

    var maxBracketCount = 3
    var supportsLivePhoto = false
    /// A depth-capable camera exists for the current lens (LiDAR, dual, or TrueDepth on the front).
    var supportsDepthCapture = false
    /// Depth and matte delivery is currently enabled on the output.
    var depthActive = false
    var supportsPortraitMatte = false
    var semanticMatteCount = 0

    /// Drive modes this camera can run.
    var availableDriveModes: [DriveMode] {
        DriveMode.allCases.filter { mode in
            switch mode {
            case .bracket: return maxBracketCount >= 2
            case .focusBracket: return supportsManualFocus
            case .single, .burst, .interval, .stack: return true
            }
        }
    }

    /// Bracket frame counts the UI offers on this device.
    var bracketCountOptions: [Int] {
        [3, 5, 7, 9].filter { $0 <= maxBracketCount }
    }

    /// Bracketing doesn't support Apple ProRAW. A ProRAW bracket falls back to Bayer RAW.
    func bracketFormat(for format: PhotoFormat) -> PhotoFormat {
        switch effectiveFormat(for: format) {
        case .proRaw: return supportsBayerRAW ? .raw : fallbackProcessed
        case .proRawHeif: return supportsBayerRAW ? .rawHeif : fallbackProcessed
        case let other: return other
        }
    }

    /// Live Photos and depth apply only to purely processed captures (HEIF/JPEG).
    func allowsLivePhoto(with format: PhotoFormat) -> Bool {
        supportsLivePhoto && format.rawKind == .none
    }

    // MARK: Formats

    func supports(_ format: PhotoFormat) -> Bool {
        switch format.rawKind {
        case .none: break
        case .bayer: if !supportsBayerRAW { return false }
        case .proRaw: if !supportsProRAW { return false }
        }
        if format.processedCodec == .heif && !supportsHEIF { return false }
        return true
    }

    var availableFormats: [PhotoFormat] {
        PhotoFormat.allCases.filter { supports($0) }
    }

    /// The format a capture will actually use. A format the current lens can't produce
    /// (e.g. ProRAW on the front camera) falls back without changing the user's choice.
    func effectiveFormat(for format: PhotoFormat) -> PhotoFormat {
        if supports(format) { return format }
        switch format {
        case .proRaw: return supports(.raw) ? .raw : fallbackProcessed
        case .proRawHeif: return supports(.rawHeif) ? .rawHeif : fallbackProcessed
        case .raw, .rawHeif, .heif, .natural, .naturalRaw: return fallbackProcessed
        case .jpeg: return .jpeg
        }
    }

    private var fallbackProcessed: PhotoFormat { supportsHEIF ? .heif : .jpeg }

    // MARK: Dial stops

    var isoStops: [Float] { ExposureMath.isoStops(min: minISO, max: maxISO) }
    var shutterStops: [Double] { ExposureMath.shutterStops(min: minShutter, max: maxShutter) }
    var evStops: [Float] { ExposureMath.evStops(limit: Swift.min(3, Swift.min(-minEVBias, maxEVBias))) }

    // MARK: Resolution

    static func megapixelBucket(width: Int, height: Int) -> Int {
        let megapixels = Double(width * height) / 1_000_000
        if megapixels < 18 { return 12 }
        if megapixels < 36 { return 24 }
        return 48
    }

    /// Index of the largest size in the requested megapixel class. If there is none,
    /// the largest smaller size; if there is none of those, the smallest size.
    static func bestDimensionIndex(forMegapixels megapixels: Int, in sizes: [(width: Int, height: Int)]) -> Int? {
        guard !sizes.isEmpty else { return nil }
        let byArea = sizes.indices.sorted { sizes[$0].width * sizes[$0].height < sizes[$1].width * sizes[$1].height }
        let bucket: (Int) -> Int = { megapixelBucket(width: sizes[$0].width, height: sizes[$0].height) }
        if let exact = byArea.last(where: { bucket($0) == megapixels }) { return exact }
        if let smaller = byArea.last(where: { bucket($0) <= megapixels }) { return smaller }
        return byArea.first
    }
}
