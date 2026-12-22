@preconcurrency import AVFoundation

/// One button in the lens selector: a physical lens, optionally at a fixed zoom.
/// The 2× option on 48 MP phones is the wide lens at zoom 2, read from the middle of the sensor.
struct LensInfo: Sendable, Equatable, Identifiable {
    let lens: Lens
    /// Field-of-view magnification relative to the main wide camera (0.5, 1, 2, 3, 5 …).
    let factor: Double
    /// Zoom applied when this option is selected (2 for the sensor-crop option).
    var zoom: Double = 1

    var id: String { "\(lens.rawValue)@\(zoom)" }

    var isSensorCrop: Bool { zoom > 1 }

    var label: String {
        if factor < 1 { return String(format: ".%d", Int((factor * 10).rounded())) }
        if abs(factor - factor.rounded()) < 0.05 { return "\(Int(factor.rounded()))" }
        return String(format: "%.1f", factor)
    }
}

/// Maps lenses to physical capture devices. Pro apps use physical lenses so that manual
/// exposure and focus stay predictable; virtual multi-camera switching comes later as an option.
enum LensCatalog {
    static let sensorCropZoom: CGFloat = 2

    static func device(for lens: Lens) -> AVCaptureDevice? {
        switch lens {
        case .ultraWide: return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .wide: return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .telephoto: return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
        case .front: return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
    }

    /// The camera to use for a lens: a depth-capable one when depth capture is on and available.
    static func device(for lens: Lens, depth: Bool) -> AVCaptureDevice? {
        if depth, let camera = depthDevice(for: lens) { return camera }
        return device(for: lens)
    }

    /// Depth-capable cameras with the same framing as the lens: LiDAR + wide, then dual
    /// (wide + tele), then dual wide (ultra wide + wide) on the back; TrueDepth on the front.
    static func depthDevice(for lens: Lens) -> AVCaptureDevice? {
        switch lens {
        case .wide:
            return AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInDualCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
        case .front:
            return AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
        case .ultraWide, .telephoto:
            return nil
        }
    }

    /// Device zoom factor that matches 1× on the lens. On a dual-wide virtual camera, zoom 1
    /// is the ultra wide, so the wide lens starts at the first switch-over factor (usually 2).
    static func zoomBase(for device: AVCaptureDevice) -> CGFloat {
        guard device.deviceType == .builtInDualWideCamera,
              let switchOver = device.virtualDeviceSwitchOverVideoZoomFactors.first else { return 1 }
        return CGFloat(switchOver.doubleValue)
    }

    /// Back lens options on this phone, with their magnification relative to the wide camera.
    static func discover() -> [LensInfo] {
        guard let wide = device(for: .wide) else { return [] }
        let wideFOV = Double(wide.activeFormat.videoFieldOfView)
        var result: [LensInfo] = []
        for lens in [Lens.ultraWide, .wide, .telephoto] {
            guard let camera = device(for: lens) else { continue }
            let factor = lens == .wide ? 1 : magnification(of: Double(camera.activeFormat.videoFieldOfView), relativeTo: wideFOV)
            result.append(LensInfo(lens: lens, factor: factor))
        }
        return withSensorCrop(result, wideSupportsCrop: supportsSensorCrop(wide))
    }

    /// Adds the wide-lens 2× sensor-crop option, unless a physical lens already sits at about 2×.
    static func withSensorCrop(_ lenses: [LensInfo], wideSupportsCrop: Bool) -> [LensInfo] {
        guard wideSupportsCrop,
              let wideIndex = lenses.firstIndex(where: { $0.lens == .wide && $0.zoom == 1 }),
              !lenses.contains(where: { abs($0.factor - Double(sensorCropZoom)) < 0.3 }) else {
            return lenses
        }
        var result = lenses
        result.insert(LensInfo(lens: .wide, factor: Double(sensorCropZoom), zoom: Double(sensorCropZoom)), at: wideIndex + 1)
        return result
    }

    /// True if the 48 MP wide camera can read a full-resolution 12 MP crop from the middle of
    /// the sensor at 2×. That's the "optical-quality" 2× of the system Camera app.
    static func supportsSensorCrop(_ device: AVCaptureDevice) -> Bool {
        isNativeCropZoom(sensorCropZoom, in: device.activeFormat)
            || device.formats.contains { isNativeCropZoom(sensorCropZoom, in: $0) }
    }

    static func isNativeCropZoom(_ zoom: CGFloat, in format: AVCaptureDevice.Format) -> Bool {
        format.secondaryNativeResolutionZoomFactors.contains { abs($0 - zoom) < 0.01 }
    }

    static func magnification(of fov: Double, relativeTo referenceFOV: Double) -> Double {
        guard fov > 0, referenceFOV > 0 else { return 1 }
        let ratio = tan(referenceFOV * .pi / 360) / tan(fov * .pi / 360)
        return (ratio * 2).rounded() / 2
    }
}
