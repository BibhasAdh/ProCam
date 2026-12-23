import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// What the assist analyzer should compute and draw.
struct AssistConfig: Sendable, Equatable {
    var peaking = false
    var peakingColor: PeakingColor = .red
    var peakingThreshold: Float = 0.24
    var zebras = false
    var zebraLevel: Float = 0.95
    var falseColor = false
    var histogram: HistogramStyle = .off
    var metering: MeteringMode = .matrix
    /// Metering spot and loupe centre, normalized in viewfinder coordinates (origin top-left).
    var spot = CGPoint(x: 0.5, y: 0.5)
    /// Loupe magnification; 0 or 1 = no loupe.
    var loupeZoom: Double = 0
    /// Clockwise degrees from the sensor frame to the screen, and front-camera mirroring.
    var rotation = 90
    var mirrored = false

    var drawsOverlay: Bool { peaking || zebras || falseColor }
    var needsPixels: Bool { drawsOverlay || histogram != .off || metering != .matrix }
    var isActive: Bool { needsPixels || loupeZoom > 1 }
}

struct HistogramData: Sendable, Equatable {
    var red: [Float]
    var green: [Float]
    var blue: [Float]
    var luma: [Float]
    var clippedHighlights: Bool
    var clippedShadows: Bool
}

/// One analysed preview frame. Images are in viewfinder orientation.
struct AssistFrame: @unchecked Sendable {
    var overlay: CGImage?
    var waveform: CGImage?
    var histogram: HistogramData?
    var loupe: CGImage?
    /// Computed meter reading for the configured metering mode, in EV from middle gray.
    var meterEV: Float?
    var measuredAt: Date
}

/// Viewfinder assists computed from preview frames on the CPU: focus peaking, zebras, false
/// colour, the histogram and waveform, spot / center-weighted metering, and the focus loupe.
/// Each frame is turned upright and scaled to about 480 px, which keeps one pass well under a
/// few milliseconds. Runs at about 12 frames a second.
final class AssistAnalyzer: FrameConsumer, @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (AssistFrame) -> Void

    let frameQueue = DispatchQueue(label: "com.procam.assist", qos: .userInitiated)

    private let lock = NSLock()
    private var config = AssistConfig()
    private var handler: Handler?

    // Confined to frameQueue.
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var lastRun = Date.distantPast
    private var rgba: [UInt8] = []
    private var overlayPixels: [UInt8] = []
    private var luma: [Float] = []
    private var centerWeights: [Float] = []
    private var weightsSize = (0, 0)
    private var zebraPhase = 0

    private static let interval: TimeInterval = 1.0 / 12
    private static let analysisLongSide: CGFloat = 480
    private static let waveColumns = 96
    private static let waveLevels = 48

    func setHandler(_ handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func configure(_ config: AssistConfig) {
        lock.lock()
        self.config = config
        lock.unlock()
    }

    func process(_ pixelBuffer: CVPixelBuffer) {
        let now = Date()
        guard now.timeIntervalSince(lastRun) >= Self.interval else { return }
        lastRun = now

        lock.lock()
        let config = self.config
        let handler = self.handler
        lock.unlock()
        guard config.isActive, let handler else { return }

        let upright = AssistMath.displayImage(CIImage(cvPixelBuffer: pixelBuffer), rotation: config.rotation, mirrored: config.mirrored)
        var frame = AssistFrame(measuredAt: now)
        if config.loupeZoom > 1 {
            frame.loupe = renderLoupe(upright, config: config)
        }
        if config.needsPixels {
            analyze(upright, config: config, into: &frame)
        }
        let result = frame
        Task { @MainActor in handler(result) }
    }

    // MARK: - Loupe

    private func renderLoupe(_ image: CIImage, config: AssistConfig) -> CGImage? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let width = extent.width / config.loupeZoom
        let height = extent.height / config.loupeZoom
        // Core Image's origin is bottom-left; the spot is top-left based.
        let centerX = ExposureMath.clamp(config.spot.x * extent.width, width / 2, extent.width - width / 2)
        let centerY = ExposureMath.clamp((1 - config.spot.y) * extent.height, height / 2, extent.height - height / 2)
        let rect = CGRect(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height).integral
        let scale = min(1, 420 / max(rect.width, rect.height))
        let output = image.cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(output, from: output.extent)
    }

    // MARK: - Pixel analysis

    private func analyze(_ image: CIImage, config: AssistConfig, into frame: inout AssistFrame) {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return }
        let scale = Self.analysisLongSide / max(extent.width, extent.height)
        let width = max(8, Int((extent.width * scale).rounded(.down)))
        let height = max(8, Int((extent.height * scale).rounded(.down)))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        let count = width * height
        if rgba.count != count * 4 { rgba = [UInt8](repeating: 0, count: count * 4) }
        if luma.count != count { luma = [Float](repeating: 0, count: count) }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        rgba.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(scaled, toBitmap: base, rowBytes: width * 4, bounds: bounds, format: .RGBA8, colorSpace: colorSpace)
        }

        let stats = measure(width: width, height: height, config: config)
        frame.meterEV = stats.meter
        if config.histogram == .luma || config.histogram == .rgb {
            frame.histogram = stats.histogram
        }
        if config.histogram == .waveform {
            frame.waveform = makeWaveform(stats.wave)
            frame.histogram = stats.histogram
        }
        if config.drawsOverlay {
            frame.overlay = drawOverlay(width: width, height: height, config: config)
        }
    }

    private struct Stats {
        var histogram: HistogramData
        var wave: [Int]
        var meter: Float?
    }

    /// One pass over the pixels: luma, histograms, waveform and the meter.
    private func measure(width: Int, height: Int, config: AssistConfig) -> Stats {
        let bins = AssistMath.histogramBins
        var red = [Int](repeating: 0, count: bins)
        var green = [Int](repeating: 0, count: bins)
        var blue = [Int](repeating: 0, count: bins)
        var lum = [Int](repeating: 0, count: bins)
        let wantsWave = config.histogram == .waveform
        let columns = Self.waveColumns
        let levels = Self.waveLevels
        var wave = [Int](repeating: 0, count: wantsWave ? columns * levels : 0)

        if config.metering == .centerWeighted { prepareCenterWeights(width: width, height: height) }
        let linear = AssistMath.linearTable
        var weightedSum: Double = 0
        var weightTotal: Double = 0
        let shortSide = Double(min(width, height))
        let spotX = Double(config.spot.x) * Double(width)
        let spotY = Double(config.spot.y) * Double(height)
        let spotRadius = shortSide * 0.06
        let spotRadiusSquared = spotRadius * spotRadius

        rgba.withUnsafeBufferPointer { src in
            luma.withUnsafeMutableBufferPointer { out in
                centerWeights.withUnsafeBufferPointer { weights in
                    for y in 0..<height {
                        let row = y * width
                        for x in 0..<width {
                            let i = row + x
                            let r = Int(src[i * 4])
                            let g = Int(src[i * 4 + 1])
                            let b = Int(src[i * 4 + 2])
                            let l = (2126 * r + 7152 * g + 722 * b) / 10000
                            out[i] = Float(l) / 255
                            red[r >> 2] += 1
                            green[g >> 2] += 1
                            blue[b >> 2] += 1
                            lum[min(bins - 1, l >> 2)] += 1
                            if wantsWave {
                                let column = x * columns / width
                                let level = min(levels - 1, l * levels / 256)
                                wave[(levels - 1 - level) * columns + column] += 1
                            }

                            switch config.metering {
                            case .matrix:
                                break
                            case .centerWeighted:
                                let lin = Double(0.2126 * linear[r] + 0.7152 * linear[g] + 0.0722 * linear[b])
                                let weight = Double(weights[i])
                                weightedSum += lin * weight
                                weightTotal += weight
                            case .spot:
                                let dx = Double(x) - spotX
                                let dy = Double(y) - spotY
                                if dx * dx + dy * dy <= spotRadiusSquared {
                                    weightedSum += Double(0.2126 * linear[r] + 0.7152 * linear[g] + 0.0722 * linear[b])
                                    weightTotal += 1
                                }
                            }
                        }
                    }
                }
            }
        }

        let total = max(1, width * height)
        let histogram = HistogramData(red: AssistMath.normalizedHistogram(red),
                                      green: AssistMath.normalizedHistogram(green),
                                      blue: AssistMath.normalizedHistogram(blue),
                                      luma: AssistMath.normalizedHistogram(lum),
                                      clippedHighlights: lum[bins - 1] * 200 > total,
                                      clippedShadows: lum[0] * 200 > total)
        let meter: Float? = weightTotal > 0 ? AssistMath.meterEV(meanLinear: weightedSum / weightTotal) : nil
        return Stats(histogram: histogram, wave: wave, meter: meter)
    }

    private func prepareCenterWeights(width: Int, height: Int) {
        guard weightsSize != (width, height) || centerWeights.count != width * height else { return }
        weightsSize = (width, height)
        let shortSide = Double(min(width, height))
        var weights = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let dx = (Double(x) - Double(width) / 2) / shortSide
                let dy = (Double(y) - Double(height) / 2) / shortSide
                weights[y * width + x] = Float(AssistMath.centerWeight(dx: dx, dy: dy))
            }
        }
        centerWeights = weights
    }

    /// Peaking, zebras and false colour as one transparent RGBA image.
    private func drawOverlay(width: Int, height: Int, config: AssistConfig) -> CGImage? {
        let count = width * height
        if overlayPixels.count != count * 4 { overlayPixels = [UInt8](repeating: 0, count: count * 4) }
        zebraPhase = (zebraPhase + 1) % 8
        let phase = zebraPhase
        let threshold = config.peakingThreshold
        let zebraLevel = config.zebraLevel
        let peak = config.peakingColor.rgb

        overlayPixels.withUnsafeMutableBufferPointer { out in
            luma.withUnsafeBufferPointer { lum in
                for y in 0..<height {
                    for x in 0..<width {
                        let i = y * width + x
                        let l = lum[i]
                        var r: UInt8 = 0, g: UInt8 = 0, b: UInt8 = 0, a: UInt8 = 0
                        if config.falseColor {
                            (r, g, b) = AssistMath.falseColor(l)
                            a = 255
                        }
                        if config.zebras, l >= zebraLevel {
                            // Diagonal stripes that crawl, black and white so they show on any colour.
                            let stripe = ((x + y + phase) / 4) % 2 == 0
                            let value: UInt8 = stripe ? 0 : 255
                            r = value; g = value; b = value; a = 255
                        }
                        if config.peaking, x > 0, y > 0, x < width - 1, y < height - 1 {
                            let gx = lum[i + 1] - lum[i - 1]
                            let gy = lum[i + width] - lum[i - width]
                            if abs(gx) + abs(gy) > threshold {
                                (r, g, b) = peak
                                a = 255
                            }
                        }
                        out[i * 4] = r
                        out[i * 4 + 1] = g
                        out[i * 4 + 2] = b
                        out[i * 4 + 3] = a
                    }
                }
            }
        }
        return makeImage(overlayPixels, width: width, height: height)
    }

    private func makeWaveform(_ counts: [Int]) -> CGImage? {
        let columns = Self.waveColumns
        let levels = Self.waveLevels
        guard counts.count == columns * levels else { return nil }
        // Scale so a column with all its pixels at one level saturates.
        let peak = Float(max(1, (counts.max() ?? 1))) * 0.35
        var pixels = [UInt8](repeating: 0, count: columns * levels * 4)
        for i in 0..<counts.count where counts[i] > 0 {
            let strength = min(1, sqrt(Float(counts[i]) / peak))
            let alpha = UInt8(min(255, 60 + strength * 195))
            // Premultiplied pale green.
            pixels[i * 4] = UInt8(Float(alpha) * 0.7)
            pixels[i * 4 + 1] = alpha
            pixels[i * 4 + 2] = UInt8(Float(alpha) * 0.7)
            pixels[i * 4 + 3] = alpha
        }
        return makeImage(pixels, width: columns, height: levels)
    }

    private func makeImage(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width,
                       height: height,
                       bitsPerComponent: 8,
                       bitsPerPixel: 32,
                       bytesPerRow: width * 4,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: false,
                       intent: .defaultIntent)
    }
}
