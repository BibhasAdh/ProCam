import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Vision

/// Long-exposure simulation. Frames (HEIF/JPEG data from the same locked exposure) are merged
/// one at a time into a half-float accumulator, so memory stays flat however many are added.
/// Averaging happens in Core Image's linear working space, which is how a real long exposure
/// adds light. Not thread-safe: use it from one task at a time.
final class FrameStacker: @unchecked Sendable {
    let mode: StackMode
    private(set) var count = 0

    private var accumulator: CIImageAccumulator?
    private var reference: CIImage?
    private var properties: [String: Any] = [:]
    private var colorSpace: CGColorSpace?
    private let context = CIContext(options: [.cacheIntermediates: false])

    /// Night alignment runs on frames scaled by this factor; Vision only needs coarse detail.
    private static let alignmentScale: CGFloat = 0.25

    init(mode: StackMode) {
        self.mode = mode
    }

    /// Adds one frame. Returns false if the data couldn't be decoded or doesn't match.
    func add(_ data: Data) -> Bool {
        guard let image = CIImage(data: data) else { return false }
        guard let accumulator else {
            let created: CIImageAccumulator? = CIImageAccumulator(extent: image.extent, format: .RGBAh)
            guard let created else { return false }
            created.setImage(image)
            self.accumulator = created
            properties = image.properties
            colorSpace = image.colorSpace
            reference = image.transformed(by: CGAffineTransform(scaleX: Self.alignmentScale, y: Self.alignmentScale))
            count = 1
            return true
        }
        guard image.extent.size == accumulator.extent.size else { return false }

        var frame = image
        let current = accumulator.image()
        if mode == .night, let transform = alignment(of: image) {
            // Uncovered edges keep what has been accumulated so far.
            frame = image.transformed(by: transform).composited(over: current).cropped(to: accumulator.extent)
        }
        count += 1

        let merged: CIImage?
        switch mode {
        case .average, .night:
            // Running mean: acc + (frame − acc) / n.
            let dissolve = CIFilter.dissolveTransition()
            dissolve.inputImage = current
            dissolve.targetImage = frame
            dissolve.time = 1 / Float(count)
            merged = dissolve.outputImage
        case .lighten:
            let lighten = CIFilter.lightenBlendMode()
            lighten.inputImage = frame
            lighten.backgroundImage = current
            merged = lighten.outputImage
        }
        guard let merged else { return false }
        accumulator.setImage(merged.cropped(to: accumulator.extent))
        return true
    }

    /// The merged image as HEIF, with the first frame's metadata.
    func render() -> Data? {
        guard let accumulator, count > 0 else { return nil }
        let image = accumulator.image().settingProperties(properties)
        let space = colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return context.heifRepresentation(of: image, format: .RGBA8, colorSpace: space,
                                          options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92])
    }

    /// Translation that lines `image` up with the first frame, from Vision image registration.
    private func alignment(of image: CIImage) -> CGAffineTransform? {
        guard let reference else { return nil }
        let scale = Self.alignmentScale
        let floating = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let request = VNTranslationalImageRegistrationRequest(targetedCIImage: floating, options: [:])
        do {
            try VNImageRequestHandler(ciImage: reference, options: [:]).perform([request])
        } catch {
            Log.capture.error("Stack alignment failed: \(error.localizedDescription)")
            return nil
        }
        let first: VNObservation? = request.results?.first
        guard let observation = first as? VNImageTranslationAlignmentObservation else { return nil }
        let t = observation.alignmentTransform
        // Ignore implausible jumps (more than a tenth of the frame): better unaligned than smeared.
        guard abs(t.tx) < reference.extent.width * 0.1, abs(t.ty) < reference.extent.height * 0.1 else { return nil }
        return CGAffineTransform(translationX: t.tx / scale, y: t.ty / scale)
    }
}

/// Merges an exposure bracket into one image. The frame nearest 0 EV is the base; the darker
/// frame fills in its highlights and the brighter frame its shadows, through soft masks made
/// from the base's brightness. This is a simple exposure fusion: natural-looking, no halos to
/// speak of, and it works on processed HEIF/JPEG as well as RAW frames.
enum HDRMerger {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func merge(_ outputs: [CaptureOutput], biases: [Float]) -> Data? {
        guard outputs.count >= 2, outputs.count == biases.count else { return nil }
        let images = outputs.map(decode)
        let picks = AssistMath.hdrFrameIndices(biases: biases)
        guard let base = images[picks.base] else { return nil }

        let extent = base.extent
        let luma = perceptualLuma(base)
        let blurSigma = Double(max(extent.width, extent.height)) * 0.006
        var result = base

        if let index = picks.dark, let dark = images[index], dark.extent.size == extent.size {
            // 0 below mid-tones, rising to 0.85 at white.
            let mask = softMask(luma, points: [(0, 0), (0.55, 0), (0.75, 0.4), (0.9, 0.75), (1, 0.85)],
                                sigma: blurSigma, extent: extent)
            result = blend(dark, over: result, mask: mask) ?? result
        }
        if let index = picks.bright, let bright = images[index], bright.extent.size == extent.size {
            // 0.65 in deep shadow, fading to 0 by the lower mid-tones.
            let mask = softMask(luma, points: [(0, 0.65), (0.08, 0.55), (0.2, 0.25), (0.35, 0), (1, 0)],
                                sigma: blurSigma, extent: extent)
            result = blend(bright, over: result, mask: mask) ?? result
        }

        let vibrance = CIFilter.vibrance()
        vibrance.inputImage = result
        vibrance.amount = 0.15
        result = (vibrance.outputImage ?? result).cropped(to: extent)

        let properties = base.properties
        result = result.settingProperties(properties)
        let space = base.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return context.heifRepresentation(of: result, format: .RGBA8, colorSpace: space,
                                          options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92])
    }

    private static func decode(_ output: CaptureOutput) -> CIImage? {
        if let processed = output.processedData, let image = CIImage(data: processed) { return image }
        if let raw = output.rawData, let filter = CIRAWFilter(imageData: raw, identifierHint: "com.adobe.raw-image") {
            return filter.outputImage
        }
        return nil
    }

    /// Gray image of display brightness (0…1, gamma-encoded) for building masks.
    private static func perceptualLuma(_ image: CIImage) -> CIImage {
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        let weights = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        matrix.rVector = weights
        matrix.gVector = weights
        matrix.bVector = weights
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        let gray = matrix.outputImage ?? image
        let encode = CIFilter.linearToSRGBToneCurve()
        encode.inputImage = gray
        return encode.outputImage ?? gray
    }

    private static func softMask(_ luma: CIImage, points: [(CGFloat, CGFloat)], sigma: Double, extent: CGRect) -> CIImage {
        let curve = CIFilter.toneCurve()
        curve.inputImage = luma
        let p = points.map { CGPoint(x: $0.0, y: $0.1) }
        curve.point0 = p[0]
        curve.point1 = p[1]
        curve.point2 = p[2]
        curve.point3 = p[3]
        curve.point4 = p[4]
        let mask = curve.outputImage ?? luma
        return mask.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
    }

    private static func blend(_ foreground: CIImage, over background: CIImage, mask: CIImage) -> CIImage? {
        let filter = CIFilter.blendWithMask()
        filter.inputImage = foreground
        filter.backgroundImage = background
        filter.maskImage = mask
        return filter.outputImage
    }
}
