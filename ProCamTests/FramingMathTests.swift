import CoreGraphics
import Testing
@testable import ProCam

struct FramingMathTests {
    private func near(_ a: CGRect, _ b: CGRect) -> Bool { FramingMath.approximatelyEqual(a, b, tolerance: 1e-6) }

    // MARK: Geometry

    @Test func rotationMatchesImageRotation() {
        let r = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        // Rotating an image 90° clockwise moves its top-left corner to the top-right.
        #expect(near(FramingMath.rotate(CGRect(x: 0, y: 0, width: 0.1, height: 0.1), clockwiseDegrees: 90),
                     CGRect(x: 0.9, y: 0, width: 0.1, height: 0.1)))
        #expect(near(FramingMath.rotate(r, clockwiseDegrees: 90), CGRect(x: 0.4, y: 0.1, width: 0.4, height: 0.3)))
        #expect(near(FramingMath.rotate(r, clockwiseDegrees: 180), CGRect(x: 0.6, y: 0.4, width: 0.3, height: 0.4)))
        #expect(near(FramingMath.rotate(r, clockwiseDegrees: 0), r))
    }

    @Test func rotationRoundTrips() {
        let r = CGRect(x: 0.15, y: 0.05, width: 0.5, height: 0.25)
        for angle in [0, 90, 180, 270] {
            let back = FramingMath.rotate(FramingMath.rotate(r, clockwiseDegrees: angle), clockwiseDegrees: 360 - angle)
            #expect(near(back, r))
        }
        #expect(near(FramingMath.rotate(r, clockwiseDegrees: -90), FramingMath.rotate(r, clockwiseDegrees: 270)))
    }

    @Test func visionRectsFlipVertically() {
        let vision = CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.2)
        #expect(near(FramingMath.fromVision(vision), CGRect(x: 0.2, y: 0.7, width: 0.3, height: 0.2)))
    }

    @Test func iouAndBlend() {
        let a = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        #expect(FramingMath.iou(a, a) == 1)
        #expect(FramingMath.iou(a, CGRect(x: 0.6, y: 0.6, width: 0.2, height: 0.2)) == 0)
        let mid = FramingMath.blend(a, CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5), amount: 0.5)
        #expect(near(mid, CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)))
    }

    // MARK: Subject

    @Test func peopleTakePriorityOverSaliency() throws {
        let human = CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.6)
        let salient = CGRect(x: 0, y: 0, width: 0.2, height: 0.2)
        let subject = try #require(FramingMath.subject(faces: [], humans: [human], salient: [salient]))
        // Clipping to the frame goes through min/max, so compare with a tolerance.
        #expect(near(subject, human))
    }

    @Test func facesExpandToHeadAndShoulders() throws {
        let face = CGRect(x: 0.45, y: 0.3, width: 0.1, height: 0.1)
        let subject = try #require(FramingMath.subject(faces: [face], humans: [], salient: []))
        #expect(subject.contains(face))
        #expect(subject.height > face.height * 2)
    }

    @Test func oversizedSaliencyFallsBackToLargestObject() {
        let big = CGRect(x: 0.05, y: 0.05, width: 0.6, height: 0.6)
        let small = CGRect(x: 0.8, y: 0.8, width: 0.15, height: 0.15)
        #expect(FramingMath.subject(faces: [], humans: [], salient: [big, small]) == big)
        #expect(FramingMath.subject(faces: [], humans: [], salient: []) == nil)
    }

    // MARK: Tapped subject

    @Test func tapPicksTheSmallestObjectUnderIt() {
        let table = CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.5)
        let cup = CGRect(x: 0.6, y: 0.5, width: 0.1, height: 0.1)
        let picked = FramingMath.tappedSubject(at: CGPoint(x: 0.65, y: 0.55), faces: [], humans: [], objects: [table, cup])
        #expect(near(picked, cup))
    }

    @Test func tapOnAPersonPicksThePersonWithTheirFace() {
        let person = CGRect(x: 0.3, y: 0.2, width: 0.2, height: 0.7)
        let face = CGRect(x: 0.35, y: 0.22, width: 0.1, height: 0.08)
        let other = CGRect(x: 0.7, y: 0.25, width: 0.1, height: 0.08)
        let picked = FramingMath.tappedSubject(at: CGPoint(x: 0.4, y: 0.5), faces: [face, other], humans: [person], objects: [])
        #expect(near(picked, person))
        #expect(!picked.intersects(other))
    }

    @Test func tapOnNothingUsesABoxAroundTheTap() {
        let picked = FramingMath.tappedSubject(at: CGPoint(x: 0.5, y: 0.5), faces: [], humans: [], objects: [])
        #expect(near(picked, CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)))
        let corner = FramingMath.tappedSubject(at: CGPoint(x: 0.02, y: 0.02), faces: [], humans: [], objects: [])
        #expect(corner.minX >= 0 && corner.minY >= 0)
    }

    @Test func tapNearAnObjectSnapsToIt() {
        let vase = CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1)
        let picked = FramingMath.tappedSubject(at: CGPoint(x: 0.5, y: 0.47), faces: [], humans: [], objects: [vase])
        #expect(near(picked, vase))
    }

    @Test func zoomRescalesAroundTheCentre() throws {
        let box = CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1)
        let zoomed = try #require(FramingMath.rescaled(box, byZoom: 2))
        #expect(near(zoomed, CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2)))
        // Zooming in on the centre pushes an edge subject out of the frame.
        #expect(FramingMath.rescaled(CGRect(x: 0.02, y: 0.02, width: 0.1, height: 0.1), byZoom: 3) == nil)
    }

    @Test func pointRotationMatchesRectRotation() {
        let p = CGPoint(x: 0.2, y: 0.7)
        let rotated = FramingMath.rotate(p, clockwiseDegrees: 90)
        #expect(abs(rotated.x - 0.3) < 1e-9 && abs(rotated.y - 0.2) < 1e-9)
        let back = FramingMath.rotate(rotated, clockwiseDegrees: 270)
        #expect(abs(back.x - p.x) < 1e-9 && abs(back.y - p.y) < 1e-9)
    }

    // MARK: Candidates and scoring

    @Test func candidatesKeepTheWholeSubjectAndIncludeCurrentFrame() {
        let subject = CGRect(x: 0.55, y: 0.5, width: 0.12, height: 0.15)
        let candidates = FramingMath.candidates(subject: subject, faces: [], maxZoom: 3)
        #expect(candidates.contains { near($0.crop, FramingMath.fullFrame) })
        for candidate in candidates {
            #expect(candidate.crop.contains(subject))
            #expect(candidate.crop.minX >= -1e-6 && candidate.crop.maxX <= 1 + 1e-6)
            #expect(candidate.crop.minY >= -1e-6 && candidate.crop.maxY <= 1 + 1e-6)
            #expect(abs(candidate.crop.width - candidate.crop.height) < 1e-6)
            #expect(candidate.zoom <= 3 + 1e-6)
        }
        #expect(zip(candidates, candidates.dropFirst()).allSatisfy { $0.composition >= $1.composition })
    }

    @Test func maxZoomLimitsCandidates() {
        let subject = CGRect(x: 0.45, y: 0.45, width: 0.05, height: 0.05)
        let candidates = FramingMath.candidates(subject: subject, faces: [], maxZoom: 1)
        #expect(candidates.count == 1)
    }

    @Test func smallOffCentreSubjectGetsZoomedAndPlacedOnAThird() throws {
        // A small subject near the top-left corner: the current frame is weak.
        let subject = CGRect(x: 0.1, y: 0.1, width: 0.08, height: 0.08)
        let best = try #require(FramingMath.candidates(subject: subject, faces: [], maxZoom: 3).first)
        #expect(best.zoom > 1.2)
        let current = FramingMath.compositionScore(crop: FramingMath.fullFrame, subject: subject, faces: [])
        #expect(best.composition > current)
    }

    @Test func subjectOnAThirdScoresAboveCentredSmallSubject() {
        let onThird = CGRect(x: 1.0 / 3 - 0.1, y: 1.0 / 3 - 0.1, width: 0.2, height: 0.2)
        let centred = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let thirdScore = FramingMath.compositionScore(crop: FramingMath.fullFrame, subject: onThird, faces: [])
        let centreScore = FramingMath.compositionScore(crop: FramingMath.fullFrame, subject: centred, faces: [])
        #expect(thirdScore > centreScore)
    }

    @Test func faceAgainstTheTopEdgeLosesHeadroom() {
        let crop = FramingMath.fullFrame
        let tight = CGRect(x: 0.4, y: 0.01, width: 0.2, height: 0.2)
        let roomy = CGRect(x: 0.4, y: 0.15, width: 0.2, height: 0.2)
        let tightScore = FramingMath.compositionScore(crop: crop, subject: tight, faces: [tight])
        let roomyScore = FramingMath.compositionScore(crop: crop, subject: roomy, faces: [roomy])
        #expect(roomyScore > tightScore)
    }

    @Test func guidancePointsTowardsTheCrop() {
        let right = FramingMath.guidance(for: CGRect(x: 0.4, y: 0.25, width: 0.5, height: 0.5))
        #expect(right.panX > 0)
        #expect(!right.centered)
        let up = FramingMath.guidance(for: CGRect(x: 0.25, y: 0.05, width: 0.5, height: 0.5))
        #expect(up.panY < 0)
        #expect(FramingMath.guidance(for: CGRect(x: 0.26, y: 0.24, width: 0.5, height: 0.5)).centered)
    }
}
