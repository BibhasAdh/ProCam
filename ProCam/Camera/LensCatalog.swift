@preconcurrency import AVFoundation

struct LensInfo: Sendable, Equatable, Identifiable {
    let lens: Lens
    /// Field-of-view magnification relative to the main wide camera (0.5, 1, 2, 3, 5 …).
    let factor: Double

    var id: Lens { lens }

    var label: String {
        if factor < 1 { return String(format: ".%d", Int((factor * 10).rounded())) }
        if abs(factor - factor.rounded()) < 0.05 { return "\(Int(factor.rounded()))" }
        return String(format: "%.1f", factor)
    }
}

/// Maps lenses to physical capture devices. Pro apps use physical lenses so that manual
/// exposure and focus stay predictable; virtual multi-camera switching comes later as an option.
enum LensCatalog {
    static func device(for lens: Lens) -> AVCaptureDevice? {
        switch lens {
        case .ultraWide: return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .wide: return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .telephoto: return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
        case .front: return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
    }

    /// Back lenses available on this phone, with their magnification relative to the wide camera.
    static func discover() -> [LensInfo] {
        guard let wide = device(for: .wide) else { return [] }
        let wideFOV = Double(wide.activeFormat.videoFieldOfView)
        var result: [LensInfo] = []
        for lens in [Lens.ultraWide, .wide, .telephoto] {
            guard let camera = device(for: lens) else { continue }
            let factor = lens == .wide ? 1 : magnification(of: Double(camera.activeFormat.videoFieldOfView), relativeTo: wideFOV)
            result.append(LensInfo(lens: lens, factor: factor))
        }
        return result
    }

    static func magnification(of fov: Double, relativeTo referenceFOV: Double) -> Double {
        guard fov > 0, referenceFOV > 0 else { return 1 }
        let ratio = tan(referenceFOV * .pi / 360) / tan(fov * .pi / 360)
        return (ratio * 2).rounded() / 2
    }
}
