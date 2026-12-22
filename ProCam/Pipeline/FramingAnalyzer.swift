@preconcurrency import AVFoundation
import CoreImage
import Vision

/// The best framing found for one analysed frame. Rects are normalized upright coordinates
/// (origin top-left) of the frame as the photo will be saved.
struct FramingResult: Sendable, Equatable {
    var crop: CGRect
    var subject: CGRect?
    var hasSubject: Bool
    /// The current framing already scores as well as any candidate.
    var isCurrentBest: Bool
    var currentScore: Double
    var bestScore: Double
    /// Scene horizon angle from Vision, counter-clockwise positive. `nil` if none was found.
    var horizonDegrees: Double?
    /// Clockwise rotation (0/90/180/270) that turned the sensor frame upright.
    var rotationAngle: Int
}

/// Framing Assist. It receives low-rate preview frames from a video data output and finds
/// people, faces, salient objects and the horizon with Vision. FramingMath builds candidate
/// framings, and Vision's aesthetics model scores the most promising ones against the current
/// frame. Runs on its own utility queue; late frames are dropped while one is being analysed.
final class FramingAnalyzer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    typealias ResultHandler = @MainActor @Sendable (FramingResult) -> Void

    let queue = DispatchQueue(label: "com.procam.framing", qos: .utility)

    private let lock = NSLock()
    private var rotationAngle = 90
    private var maxZoom = 3.0
    private var handler: ResultHandler?

    // Confined to `queue`.
    private var lastRun = Date.distantPast
    private var loggedTiming = false
    private var aestheticsUnavailable = false
    private let context = CIContext(options: [.cacheIntermediates: false])

    private static let interval: TimeInterval = 0.7
    private static let analysisSize: CGFloat = 960

    func setHandler(_ handler: @escaping ResultHandler) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    /// `rotationAngle` is the capture rotation (clockwise degrees that make the sensor frame
    /// upright). `maxZoom` limits how far in a suggestion may go from the current zoom.
    func configure(rotationAngle: Int, maxZoom: Double) {
        lock.lock()
        self.rotationAngle = rotationAngle
        self.maxZoom = maxZoom
        lock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastRun) >= Self.interval,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastRun = now

        lock.lock()
        let angle = rotationAngle
        let zoomLimit = maxZoom
        let handler = self.handler
        lock.unlock()

        guard let result = analyze(pixelBuffer, angle: angle, maxZoom: zoomLimit) else { return }
        if !loggedTiming {
            loggedTiming = true
            Log.camera.info("Framing analysis took \(Int(Date().timeIntervalSince(now) * 1000)) ms")
        }
        if let handler {
            Task { @MainActor in handler(result) }
        }
    }

    // MARK: - Analysis

    private func analyze(_ pixelBuffer: CVPixelBuffer, angle: Int, maxZoom: Double) -> FramingResult? {
        var image = CIImage(cvPixelBuffer: pixelBuffer).oriented(Self.orientation(forClockwiseDegrees: angle))
        let longSide = max(image.extent.width, image.extent.height)
        guard longSide > 0 else { return nil }
        let scale = min(1, Self.analysisSize / longSide)
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let frame = context.createCGImage(image, from: image.extent) else { return nil }

        let handler = VNImageRequestHandler(cgImage: frame, orientation: .up)
        let faceRequest = VNDetectFaceRectanglesRequest()
        let humanRequest = VNDetectHumanRectanglesRequest()
        humanRequest.upperBodyOnly = false
        let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()
        let horizonRequest = VNDetectHorizonRequest()
        // Each runs on its own, so one failing doesn't lose the others.
        for request in [faceRequest, humanRequest, saliencyRequest, horizonRequest] as [VNRequest] {
            do {
                try handler.perform([request])
            } catch {
                Log.camera.error("Vision \(type(of: request)) failed: \(error.localizedDescription)")
            }
        }

        let faces = (faceRequest.results ?? []).filter { $0.confidence > 0.5 }.map { FramingMath.fromVision($0.boundingBox) }
        let humans = (humanRequest.results ?? []).filter { $0.confidence > 0.5 }.map { FramingMath.fromVision($0.boundingBox) }
        let salient = (saliencyRequest.results?.first?.salientObjects ?? []).map { FramingMath.fromVision($0.boundingBox) }
        let horizon = horizonRequest.results?.first.map { Double($0.angle) * 180 / .pi }

        guard let subject = FramingMath.subject(faces: faces, humans: humans, salient: salient) else {
            let score = aesthetics(of: frame).map { ($0 + 1) / 2 } ?? 0
            return FramingResult(crop: FramingMath.fullFrame, subject: nil, hasSubject: false, isCurrentBest: false,
                                 currentScore: score, bestScore: score, horizonDegrees: horizon, rotationAngle: angle)
        }

        let candidates = FramingMath.candidates(subject: subject, faces: faces, maxZoom: maxZoom)
        var shortlist = Array(candidates.prefix(4))
        if !shortlist.contains(where: { FramingMath.approximatelyEqual($0.crop, FramingMath.fullFrame) }),
           let current = candidates.first(where: { FramingMath.approximatelyEqual($0.crop, FramingMath.fullFrame) }) {
            shortlist.append(current)
        }

        // Final score: composition rules plus Vision's learned aesthetics of each crop.
        let scored = shortlist.map { candidate -> (candidate: FramingCandidate, score: Double) in
            guard let cropped = crop(frame, to: candidate.crop),
                  let aesthetic = aesthetics(of: cropped) else { return (candidate, candidate.composition) }
            return (candidate, 0.55 * candidate.composition + 0.45 * (aesthetic + 1) / 2)
        }
        guard let best = scored.max(by: { $0.score < $1.score }) else { return nil }
        let currentScore = scored.first { FramingMath.approximatelyEqual($0.candidate.crop, FramingMath.fullFrame) }?.score ?? 0
        // Only suggest a change that is clearly better, so the guide doesn't nag over noise.
        let keepCurrent = FramingMath.approximatelyEqual(best.candidate.crop, FramingMath.fullFrame) || best.score < currentScore + 0.04

        return FramingResult(crop: keepCurrent ? FramingMath.fullFrame : best.candidate.crop,
                             subject: subject,
                             hasSubject: true,
                             isCurrentBest: keepCurrent,
                             currentScore: currentScore,
                             bestScore: keepCurrent ? currentScore : best.score,
                             horizonDegrees: horizon,
                             rotationAngle: angle)
    }

    /// Vision's overall aesthetics score, -1…1. `nil` where the model isn't available.
    private func aesthetics(of image: CGImage) -> Double? {
        guard !aestheticsUnavailable else { return nil }
        let request = VNCalculateImageAestheticsScoresRequest()
        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        } catch {
            aestheticsUnavailable = true
            Log.camera.error("Aesthetics scoring unavailable: \(error.localizedDescription)")
            return nil
        }
        return request.results?.first.map { Double($0.overallScore) }
    }

    private func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let pixels = CGRect(x: rect.minX * width, y: rect.minY * height,
                            width: rect.width * width, height: rect.height * height).integral
        return image.cropping(to: pixels)
    }

    private static func orientation(forClockwiseDegrees degrees: Int) -> CGImagePropertyOrientation {
        switch ((degrees % 360) + 360) % 360 {
        case 90: return .right
        case 180: return .down
        case 270: return .left
        default: return .up
        }
    }
}
