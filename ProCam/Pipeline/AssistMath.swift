import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Pure maths behind the viewfinder assists and drive modes. No AVFoundation, so it is unit-tested.
enum AssistMath {
    static let histogramBins = 64

    /// sRGB-encoded byte → linear light.
    static let linearTable: [Float] = (0..<256).map { srgbToLinear(Float($0) / 255) }

    static func srgbToLinear(_ value: Float) -> Float {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    /// Exposure of a metered area relative to middle gray (18 % linear reflectance), in EV.
    /// Positive means brighter than middle gray.
    static func meterEV(meanLinear: Double) -> Float {
        Float(log2(max(meanLinear, 1e-5) / 0.18))
    }

    /// Center-weighted metering weight for a pixel `dx`, `dy` away from the centre, as a
    /// fraction of the frame's short side.
    static func centerWeight(dx: Double, dy: Double) -> Double {
        let sigma = 0.28
        return exp(-(dx * dx + dy * dy) / (2 * sigma * sigma))
    }

    /// False-colour palette for a display luma value (0…1). Bands follow the usual cinema
    /// convention: purple crushed, blue near black, green middle gray, pink one stop over
    /// (skin), yellow near clipping, red clipped. Everything else is a dim gray.
    static func falseColor(_ luma: Float) -> (UInt8, UInt8, UInt8) {
        switch luma {
        case ..<0.02: return (128, 0, 160)
        case ..<0.10: return (0, 80, 255)
        case 0.38..<0.46: return (0, 200, 60)
        case 0.52..<0.58: return (255, 120, 180)
        case 0.93..<0.99: return (255, 230, 0)
        case 0.99...: return (255, 0, 0)
        default:
            let gray = UInt8(max(0, min(255, luma * 255 * 0.8)))
            return (gray, gray, gray)
        }
    }

    /// Bin counts scaled so the tallest inner bin is 1. The two end bins are left out of the
    /// scale, so a big clipped spike doesn't flatten the rest of the graph.
    static func normalizedHistogram(_ counts: [Int]) -> [Float] {
        guard counts.count > 2 else { return counts.map { $0 > 0 ? 1 : 0 } }
        let peak = max(1, counts[1..<(counts.count - 1)].max() ?? 1)
        return counts.map { min(1, Float($0) / Float(peak)) }
    }

    /// Lens positions for a focus bracket, from `start` towards infinity (1.0). If the span
    /// would run past infinity, the sweep starts earlier so every frame is distinct.
    static func focusBracketPositions(start: Float, span: Float, count: Int) -> [Float] {
        let frames = max(2, count)
        let width = min(max(span, 0.01), 1)
        let first = min(max(start, 0), 1 - width)
        return (0..<frames).map { index in
            let position = first + width * Float(index) / Float(frames - 1)
            return (min(1, position) * 1000).rounded() / 1000
        }
    }

    /// The darker and brighter frames an HDR merge uses: the ones closest to ±1.5 EV.
    static func hdrFrameIndices(biases: [Float]) -> (base: Int, dark: Int?, bright: Int?) {
        guard !biases.isEmpty else { return (0, nil, nil) }
        let base = biases.indices.min { abs(biases[$0]) < abs(biases[$1]) } ?? 0
        let dark = biases.indices.filter { biases[$0] < -0.1 }.min { abs(biases[$0] + 1.5) < abs(biases[$1] + 1.5) }
        let bright = biases.indices.filter { biases[$0] > 0.1 }.min { abs(biases[$0] - 1.5) < abs(biases[$1] - 1.5) }
        return (base, dark, bright)
    }

    /// The rect (in a `size` view) that a crop guide keeps, centred, in the orientation of the view.
    static func cropGuideRect(ratio: Double, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, ratio > 0 else { return CGRect(origin: .zero, size: size) }
        // The guide's long side runs along the view's long side. Aspect is width / height.
        let targetAspect = size.height >= size.width ? 1 / ratio : ratio
        var width = size.width
        var height = width / targetAspect
        if height > size.height {
            height = size.height
            width = height * targetAspect
        }
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    static func orientation(forClockwiseDegrees degrees: Int) -> CGImagePropertyOrientation {
        switch ((degrees % 360) + 360) % 360 {
        case 90: return .right
        case 180: return .down
        case 270: return .left
        default: return .up
        }
    }

    /// Turns a sensor-orientation frame into what the preview shows: rotated, mirrored for the
    /// front camera, with its origin at zero.
    static func displayImage(_ image: CIImage, rotation: Int, mirrored: Bool) -> CIImage {
        var result = image.oriented(orientation(forClockwiseDegrees: rotation))
        result = result.transformed(by: CGAffineTransform(translationX: -result.extent.minX, y: -result.extent.minY))
        if mirrored {
            result = result.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: result.extent.width, ty: 0))
        }
        return result
    }
}
