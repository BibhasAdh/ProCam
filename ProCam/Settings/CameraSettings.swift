import Foundation

// MARK: - Setting enums

enum Lens: String, Codable, CaseIterable, Sendable {
    case ultraWide, wide, telephoto, front

    var isFront: Bool { self == .front }
}

/// Derived from which of ISO / shutter the user has taken manual control of.
enum ExposureMode: String, Sendable {
    case auto, shutterPriority, isoPriority, manual

    var shortLabel: String {
        switch self {
        case .auto: return "AUTO"
        case .shutterPriority: return "S"
        case .isoPriority: return "ISO"
        case .manual: return "M"
        }
    }
}

enum FocusMode: String, Codable, CaseIterable, Sendable {
    case continuous, single, manual

    var label: String {
        switch self {
        case .continuous: return "AF-C"
        case .single: return "AF-S"
        case .manual: return "MF"
        }
    }
}

enum FocusRange: String, Codable, CaseIterable, Sendable {
    case none, near, far

    var label: String {
        switch self {
        case .none: return "Full range"
        case .near: return "Near"
        case .far: return "Far"
        }
    }
}

enum WhiteBalanceMode: String, Codable, Sendable {
    case auto, locked, manual
}

enum WhiteBalancePreset: String, CaseIterable, Identifiable, Sendable {
    case tungsten, fluorescent, daylight, flash, cloudy, shade

    var id: String { rawValue }

    var kelvin: Float {
        switch self {
        case .tungsten: return 3200
        case .fluorescent: return 4000
        case .daylight: return 5500
        case .flash: return 6000
        case .cloudy: return 6500
        case .shade: return 7500
        }
    }

    var label: String {
        switch self {
        case .tungsten: return "TUNG"
        case .fluorescent: return "FLUO"
        case .daylight: return "DAY"
        case .flash: return "FLASH"
        case .cloudy: return "CLOUD"
        case .shade: return "SHADE"
        }
    }
}

enum RawKind: Sendable {
    case none, bayer, proRaw
}

enum ProcessedCodec: Sendable {
    case heif, jpeg
}

enum PhotoFormat: String, Codable, CaseIterable, Sendable {
    case heif, jpeg, raw, rawHeif, proRaw, proRawHeif
    /// Process Zero-style: captures Bayer RAW and develops it in-app without the iPhone's
    /// multi-frame fusion, noise reduction, sharpening or local tone mapping. Saved as HEIF.
    case natural
    /// Natural HEIF plus the original DNG.
    case naturalRaw

    var label: String {
        switch self {
        case .heif: return "HEIF"
        case .jpeg: return "JPEG"
        case .raw: return "RAW"
        case .rawHeif: return "RAW+HEIF"
        case .proRaw: return "ProRAW"
        case .proRawHeif: return "ProRAW+HEIF"
        case .natural: return "NATURAL"
        case .naturalRaw: return "NATURAL+RAW"
        }
    }

    var rawKind: RawKind {
        switch self {
        case .heif, .jpeg: return .none
        case .raw, .rawHeif, .natural, .naturalRaw: return .bayer
        case .proRaw, .proRawHeif: return .proRaw
        }
    }

    /// The codec the iPhone's own pipeline produces. Natural formats ask for RAW only;
    /// their HEIF is developed in the app afterwards.
    var processedCodec: ProcessedCodec? {
        switch self {
        case .heif, .rawHeif, .proRawHeif: return .heif
        case .jpeg: return .jpeg
        case .raw, .proRaw, .natural, .naturalRaw: return nil
        }
    }

    var isNatural: Bool { self == .natural || self == .naturalRaw }
}

/// Base tone curve used when developing Natural captures.
enum NaturalTone: String, Codable, CaseIterable, Sendable {
    case flat, natural, rich

    var label: String {
        switch self {
        case .flat: return "Flat"
        case .natural: return "Natural"
        case .rich: return "Rich"
        }
    }

    /// CIRAWFilter boost: 0 is linear, 1 is Apple's standard contrast curve.
    var boost: Float {
        switch self {
        case .flat: return 0.35
        case .natural: return 0.7
        case .rich: return 1.0
        }
    }
}

enum QualityMode: String, Codable, CaseIterable, Sendable {
    case speed, balanced, quality

    var label: String {
        switch self {
        case .speed: return "Speed"
        case .balanced: return "Balanced"
        case .quality: return "Quality"
        }
    }

    var rank: Int {
        switch self {
        case .speed: return 0
        case .balanced: return 1
        case .quality: return 2
        }
    }
}

enum FlashSetting: String, Codable, CaseIterable, Sendable {
    case off, auto, on

    var label: String {
        switch self {
        case .off: return "Off"
        case .auto: return "Auto"
        case .on: return "On"
        }
    }

    var symbol: String {
        switch self {
        case .off: return "bolt.slash"
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        }
    }
}

enum DriveMode: String, Codable, CaseIterable, Sendable {
    case single
    /// Auto exposure bracketing: several frames at different exposures in one press.
    case bracket

    var label: String {
        switch self {
        case .single: return "Single"
        case .bracket: return "Bracket"
        }
    }
}

enum GridStyle: String, Codable, CaseIterable, Sendable {
    case none, thirds, golden, quarters, square, crosshair

    var label: String {
        switch self {
        case .none: return "Off"
        case .thirds: return "Rule of thirds"
        case .golden: return "Golden ratio"
        case .quarters: return "4×4"
        case .square: return "Square crop"
        case .crosshair: return "Center cross"
        }
    }
}

// MARK: - Settings

/// The complete, persisted state of the camera. Presets are snapshots of this struct.
struct CameraSettings: Codable, Equatable, Sendable {
    var lens: Lens = .wide

    var isoAuto = true
    var iso: Float = 100
    var shutterAuto = true
    var shutter: Double = 1.0 / 60
    var evBias: Float = 0
    /// Slowest shutter speed the auto-exposure may choose. `nil` = device default.
    var autoSlowestShutter: Double?

    var focusMode: FocusMode = .continuous
    var lensPosition: Float = 0.5
    var smoothAutoFocus = false
    var focusRange: FocusRange = .none

    var wbMode: WhiteBalanceMode = .auto
    var kelvin: Float = 5500
    var tint: Float = 0

    var zoom: Double = 1

    var photoFormat: PhotoFormat = .heif
    var megapixels: Int = 12
    var quality: QualityMode = .balanced
    var flash: FlashSetting = .off
    var responsiveCapture = true
    var fastCapturePrioritization = false
    var naturalTone: NaturalTone = .natural

    var driveMode: DriveMode = .single
    var bracketCount: Int = 3
    /// EV spacing between bracketed frames.
    var bracketStep: Float = 1
    var livePhoto = false
    /// Uses a depth-capable camera (LiDAR, dual or TrueDepth) and embeds depth data plus
    /// portrait and semantic mattes (hair, skin, teeth, glasses, sky) in HEIF captures.
    var depthCapture = false

    var grid: GridStyle = .thirds
    var showLevel = true
    var haptics = true
    var timer: Int = 0

    var exposureMode: ExposureMode {
        switch (isoAuto, shutterAuto) {
        case (true, true): return .auto
        case (false, true): return .isoPriority
        case (true, false): return .shutterPriority
        case (false, false): return .manual
        }
    }

    enum CodingKeys: String, CodingKey {
        case lens, isoAuto, iso, shutterAuto, shutter, evBias, autoSlowestShutter
        case focusMode, lensPosition, smoothAutoFocus, focusRange
        case wbMode, kelvin, tint, zoom
        case photoFormat, megapixels, quality, flash, responsiveCapture, fastCapturePrioritization, naturalTone
        case driveMode, bracketCount, bracketStep, livePhoto, depthCapture
        case grid, showLevel, haptics, timer
    }
}

extension CameraSettings {
    /// Tolerant decoding: missing or unrecognised values fall back to defaults so that
    /// saved settings and presets survive app updates that add or rename options.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        lens = value(.lens, lens)
        isoAuto = value(.isoAuto, isoAuto)
        iso = value(.iso, iso)
        shutterAuto = value(.shutterAuto, shutterAuto)
        shutter = value(.shutter, shutter)
        evBias = value(.evBias, evBias)
        autoSlowestShutter = (try? c.decodeIfPresent(Double.self, forKey: .autoSlowestShutter)) ?? nil
        focusMode = value(.focusMode, focusMode)
        lensPosition = value(.lensPosition, lensPosition)
        smoothAutoFocus = value(.smoothAutoFocus, smoothAutoFocus)
        focusRange = value(.focusRange, focusRange)
        wbMode = value(.wbMode, wbMode)
        kelvin = value(.kelvin, kelvin)
        tint = value(.tint, tint)
        zoom = value(.zoom, zoom)
        photoFormat = value(.photoFormat, photoFormat)
        megapixels = value(.megapixels, megapixels)
        quality = value(.quality, quality)
        flash = value(.flash, flash)
        responsiveCapture = value(.responsiveCapture, responsiveCapture)
        fastCapturePrioritization = value(.fastCapturePrioritization, fastCapturePrioritization)
        naturalTone = value(.naturalTone, naturalTone)
        driveMode = value(.driveMode, driveMode)
        bracketCount = value(.bracketCount, bracketCount)
        bracketStep = value(.bracketStep, bracketStep)
        livePhoto = value(.livePhoto, livePhoto)
        depthCapture = value(.depthCapture, depthCapture)
        grid = value(.grid, grid)
        showLevel = value(.showLevel, showLevel)
        haptics = value(.haptics, haptics)
        timer = value(.timer, timer)
    }
}

// MARK: - Change tracking

/// Groups of settings that the camera engine applies together.
enum SettingsDomain: Hashable, Sendable {
    case lens, exposure, focus, whiteBalance, zoom, output
}

extension CameraSettings {
    func changedDomains(from old: CameraSettings) -> Set<SettingsDomain> {
        // Depth capture swaps the physical camera for a depth-capable one, so it is a lens change.
        if lens != old.lens || depthCapture != old.depthCapture {
            return [.lens, .exposure, .focus, .whiteBalance, .zoom, .output]
        }
        var domains = Set<SettingsDomain>()
        if isoAuto != old.isoAuto || iso != old.iso || shutterAuto != old.shutterAuto
            || shutter != old.shutter || evBias != old.evBias || autoSlowestShutter != old.autoSlowestShutter {
            domains.insert(.exposure)
        }
        if focusMode != old.focusMode || lensPosition != old.lensPosition
            || smoothAutoFocus != old.smoothAutoFocus || focusRange != old.focusRange {
            domains.insert(.focus)
        }
        if wbMode != old.wbMode || kelvin != old.kelvin || tint != old.tint {
            domains.insert(.whiteBalance)
        }
        if zoom != old.zoom {
            domains.insert(.zoom)
        }
        if photoFormat != old.photoFormat || megapixels != old.megapixels || quality != old.quality
            || responsiveCapture != old.responsiveCapture || fastCapturePrioritization != old.fastCapturePrioritization
            || livePhoto != old.livePhoto {
            domains.insert(.output)
        }
        return domains
    }
}
