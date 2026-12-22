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
    /// The subject was chosen by a tap and is being tracked.
    var isPinned = false
    /// Tracking of a tapped subject failed since the last result.
    var pinLost = false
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
    private var pendingPin: CGPoint?
    private var pendingUnpin = false
    private var pendingZoom: Double = 1

    // Confined to `queue`.
    private var trackedObservation: VNDetectedObjectObservation?
    private var sequenceHandler = VNSequenceRequestHandler()
    private var trackFailures = 0
    private var lastTrack = Date.distantPast
    private var pinLost = false
    private var lastRun = Date.distantPast
    private var loggedTiming = false
    private var aestheticsUnavailable = false
    private var analysisCount = 0
    private let context = CIContext(options: [.cacheIntermediates: false])

    private static let interval: TimeInterval = 0.7
    private static let analysisSize: CGFloat = 960
    /// Every candidate and the current frame are scored at this same size.
    private static let aestheticsSize: CGFloat = 512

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

    /// Makes the subject at `point` (normalized upright, origin top-left) the framing subject,
    /// and tracks it from then on.
    func pinSubject(at point: CGPoint) {
        lock.lock()
        pendingPin = point
        pendingUnpin = false
        lock.unlock()
    }

    /// Back to automatic subject detection.
    func unpinSubject() {
        lock.lock()
        pendingPin = nil
        pendingUnpin = true
        lock.unlock()
    }

    /// The zoom changed by `factor`; the tracked subject box is rescaled to match.
    func zoomChanged(by factor: Double) {
        guard factor.isFinite, factor > 0 else { return }
        lock.lock()
        pendingZoom *= factor
        lock.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = Date()

        lock.lock()
        let angle = rotationAngle
        let zoomLimit = maxZoom
        let handler = self.handler
        let pin = pendingPin
        let unpin = pendingUnpin
        let zoom = pendingZoom
        pendingPin = nil
        pendingUnpin = false
        pendingZoom = 1
        lock.unlock()

        if unpin { stopTracking(lost: false) }
        if abs(zoom - 1) > 0.001 { rescaleTrackedSubject(byZoom: zoom) }

        // The tracker runs about 10 times a second, so a tapped subject stays locked while
        // the camera pans; the full analysis runs less often.
        if trackedObservation != nil, now.timeIntervalSince(lastTrack) >= 0.1 {
            lastTrack = now
            track(pixelBuffer, angle: angle)
        }
        guard pin != nil || now.timeIntervalSince(lastRun) >= Self.interval else { return }
        lastRun = now

        guard let result = analyze(pixelBuffer, angle: angle, maxZoom: zoomLimit, pin: pin) else { return }
        if !loggedTiming {
            loggedTiming = true
            Log.camera.info("Framing analysis took \(Int(Date().timeIntervalSince(now) * 1000)) ms")
        }
        if let handler {
            Task { @MainActor in handler(result) }
        }
    }

    // MARK: - Tracking

    private func track(_ pixelBuffer: CVPixelBuffer, angle: Int) {
        guard let observation = trackedObservation else { return }
        let request = VNTrackObjectRequest(detectedObjectObservation: observation)
        request.trackingLevel = .accurate
        do {
            try sequenceHandler.perform([request], on: pixelBuffer, orientation: Self.orientation(forClockwiseDegrees: angle))
        } catch {
            Log.camera.error("Subject tracking failed: \(error.localizedDescription)")
            stopTracking(lost: true)
            return
        }
        let first: VNObservation? = request.results?.first
        guard let updated = first as? VNDetectedObjectObservation, updated.confidence >= 0.3 else {
            trackFailures += 1
            if trackFailures >= 4 { stopTracking(lost: true) }
            return
        }
        trackFailures = 0
        trackedObservation = updated
    }

    private func startTracking(_ box: CGRect) {
        sequenceHandler = VNSequenceRequestHandler()
        trackedObservation = VNDetectedObjectObservation(boundingBox: FramingMath.fromVision(box))
        trackFailures = 0
        pinLost = false
    }

    private func stopTracking(lost: Bool) {
        if lost && trackedObservation != nil {
            pinLost = true
            Log.camera.info("Framing: tapped subject lost")
        }
        trackedObservation = nil
        trackFailures = 0
    }

    private func rescaleTrackedSubject(byZoom factor: Double) {
        guard let observation = trackedObservation else { return }
        if let box = FramingMath.rescaled(FramingMath.fromVision(observation.boundingBox), byZoom: factor) {
            startTracking(box)
        } else {
            stopTracking(lost: true)
        }
    }

    /// The tracked subject in normalized upright coordinates (origin top-left).
    private var trackedBox: CGRect? {
        trackedObservation.map { FramingMath.fromVision($0.boundingBox).intersection(FramingMath.fullFrame) }
    }

    // MARK: - Analysis

    private func analyze(_ pixelBuffer: CVPixelBuffer, angle: Int, maxZoom: Double, pin: CGPoint?) -> FramingResult? {
        // Full-resolution upright frame. Aesthetics crops render from this, so every candidate
        // is judged at the same resolution as the current frame.
        let upright = CIImage(cvPixelBuffer: pixelBuffer).oriented(Self.orientation(forClockwiseDegrees: angle))
        guard let frame = render(upright, crop: FramingMath.fullFrame, longSide: Self.analysisSize) else { return nil }

        let handler = VNImageRequestHandler(cgImage: frame, orientation: .up)
        let faceRequest = VNDetectFaceRectanglesRequest()
        let humanRequest = VNDetectHumanRectanglesRequest()
        humanRequest.upperBodyOnly = false
        let objectRequest = VNGenerateObjectnessBasedSaliencyImageRequest()
        let attentionRequest = VNGenerateAttentionBasedSaliencyImageRequest()
        let horizonRequest = VNDetectHorizonRequest()
        // Each runs on its own, so one failing doesn't lose the others.
        for request in [faceRequest, humanRequest, objectRequest, attentionRequest, horizonRequest] as [VNRequest] {
            do {
                try handler.perform([request])
            } catch {
                Log.camera.error("Vision \(type(of: request)) failed: \(error.localizedDescription)")
            }
        }

        let faces = (faceRequest.results ?? []).filter { $0.confidence > 0.5 }.map { FramingMath.fromVision($0.boundingBox) }
        let humans = (humanRequest.results ?? []).filter { $0.confidence > 0.5 }.map { FramingMath.fromVision($0.boundingBox) }
        // Objectness boxes hug objects; attention boxes are looser, so they're the fallback.
        let objects = (objectRequest.results?.first?.salientObjects ?? [])
            .map { FramingMath.fromVision($0.boundingBox) }
            .filter { FramingMath.area($0) >= 0.005 }
        let attention = (attentionRequest.results?.first?.salientObjects ?? []).map { FramingMath.fromVision($0.boundingBox) }
        let salient = objects.isEmpty ? attention : objects
        let horizon = horizonRequest.results?.first.map { Double($0.angle) * 180 / .pi }

        // A tap picks the subject under it and starts tracking it; the tracked box then
        // replaces automatic detection until it's lost or the user unpins.
        if let pin {
            startTracking(FramingMath.tappedSubject(at: pin, faces: faces, humans: humans, objects: objects + attention))
            Log.camera.info(String(format: "Framing: subject pinned at %.2f, %.2f", pin.x, pin.y))
        }
        let lost = pinLost
        pinLost = false
        let pinnedBox = trackedBox.flatMap { FramingMath.area($0) > 0.0004 ? $0 : nil }

        guard let subject = pinnedBox ?? FramingMath.subject(faces: faces, humans: humans, salient: salient) else {
            logSummary("no subject (faces 0, people 0, objects 0)")
            return FramingResult(crop: FramingMath.fullFrame, subject: nil, hasSubject: false, isCurrentBest: false,
                                 currentScore: 0, bestScore: 0, horizonDegrees: horizon, rotationAngle: angle,
                                 isPinned: false, pinLost: lost)
        }
        // With a pinned subject, only faces belonging to it shape the composition.
        let subjectFaces = pinnedBox == nil ? faces : faces.filter { subject.contains(CGPoint(x: $0.midX, y: $0.midY)) }

        let candidates = FramingMath.candidates(subject: subject, faces: subjectFaces, maxZoom: maxZoom)
        let isFull: (FramingCandidate) -> Bool = { FramingMath.approximatelyEqual($0.crop, FramingMath.fullFrame) }
        guard let current = candidates.first(where: isFull) else { return nil }
        let shortlist = Array(candidates.filter { !isFull($0) }.prefix(4))

        // Composition leads. Vision's aesthetics model adjusts each crop by how it compares
        // with the current frame (both rendered at the same size), which vetoes crops that cut
        // badly or land on a dull part of the scene.
        let currentAesthetic = aestheticsScore(upright, crop: FramingMath.fullFrame)
        let scored = shortlist.map { candidate -> (candidate: FramingCandidate, score: Double, aesthetic: Double?) in
            let aesthetic = aestheticsScore(upright, crop: candidate.crop)
            var score = candidate.composition
            if let aesthetic, let currentAesthetic { score += 0.35 * (aesthetic - currentAesthetic) }
            return (candidate, score, aesthetic)
        }
        let currentScore = current.composition
        let best = scored.max { $0.score < $1.score }
        // Only suggest a change that is clearly better, so the guide doesn't nag over noise.
        let suggestion = best.flatMap { $0.score >= currentScore + 0.03 ? $0 : nil }

        let kind = pinnedBox != nil ? "pinned" : !humans.isEmpty ? "people" : (!faces.isEmpty ? "faces" : (objects.isEmpty ? "attention" : "objects"))
        logSummary(String(format: "%@ area %.2f · %ld candidates · current %.2f (aes %@) · best %.2f @%.1f× (aes %@) → %@",
                          kind, Double(FramingMath.area(subject)), candidates.count,
                          currentScore, Self.format(currentAesthetic),
                          best?.score ?? 0, best?.candidate.zoom ?? 1, Self.format(best?.aesthetic ?? nil),
                          suggestion == nil ? "keep" : "suggest"))

        return FramingResult(crop: suggestion?.candidate.crop ?? FramingMath.fullFrame,
                             subject: subject,
                             hasSubject: true,
                             isCurrentBest: suggestion == nil,
                             currentScore: currentScore,
                             bestScore: suggestion?.score ?? currentScore,
                             horizonDegrees: horizon,
                             rotationAngle: angle,
                             isPinned: pinnedBox != nil,
                             pinLost: lost)
    }

    /// Renders a normalized (top-left origin) crop of `image` with its long side `longSide` px.
    private func render(_ image: CIImage, crop: CGRect, longSide: CGFloat) -> CGImage? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        // Core Image's origin is bottom-left.
        let rect = CGRect(x: extent.minX + crop.minX * extent.width,
                          y: extent.minY + (1 - crop.maxY) * extent.height,
                          width: crop.width * extent.width,
                          height: crop.height * extent.height).integral
        let scale = min(1, longSide / max(rect.width, rect.height))
        let output = image.cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(output, from: output.extent)
    }

    private func aestheticsScore(_ image: CIImage, crop: CGRect) -> Double? {
        guard !aestheticsUnavailable, let rendered = render(image, crop: crop, longSide: Self.aestheticsSize) else { return nil }
        return aesthetics(of: rendered)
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

    /// Writes a scoring summary to the log about every 7 seconds, for tuning from Diagnostics.
    private func logSummary(_ text: String) {
        analysisCount += 1
        guard analysisCount % 10 == 1 else { return }
        Log.camera.info("Framing: \(text)")
    }

    private static func format(_ value: Double?) -> String {
        value.map { String(format: "%.2f", $0) } ?? "n/a"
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
