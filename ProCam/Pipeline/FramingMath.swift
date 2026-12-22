import CoreGraphics
import Foundation

/// A possible framing of the current scene: a crop of the frame with the frame's own aspect
/// ratio, in normalized upright coordinates (origin top-left, 0…1). A crop of side 0.5 means
/// zooming in 2× after aiming at the crop's centre.
struct FramingCandidate: Sendable, Equatable {
    var crop: CGRect
    var composition: Double

    var zoom: Double { crop.width > 0 ? 1 / Double(crop.width) : 1 }
}

/// Which way to aim to bring a crop to the centre of the frame.
struct FramingGuidance: Sendable, Equatable {
    /// Positive: aim right / down.
    let panX: Double
    let panY: Double
    let centered: Bool
}

/// Composition rules for Framing Assist. Pure functions over normalized rectangles, so they're
/// unit-tested. FramingAnalyzer supplies the Vision detections, and adds the aesthetics score.
enum FramingMath {
    static let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let zoomSteps: [Double] = [1.25, 1.5, 2, 2.5, 3]
    static let powerPoints = [
        CGPoint(x: 1.0 / 3, y: 1.0 / 3), CGPoint(x: 2.0 / 3, y: 1.0 / 3),
        CGPoint(x: 1.0 / 3, y: 2.0 / 3), CGPoint(x: 2.0 / 3, y: 2.0 / 3)
    ]

    // MARK: Subject

    /// The region a framing has to keep whole: people first, then faces expanded to head and
    /// shoulders, then the salient objects Vision's attention model found.
    static func subject(faces: [CGRect], humans: [CGRect], salient: [CGRect]) -> CGRect? {
        if !humans.isEmpty {
            let largest = humans.sorted { area($0) > area($1) }.prefix(3)
            return union(Array(largest) + faces)?.intersection(fullFrame)
        }
        if let faceBox = union(faces) {
            let expanded = CGRect(x: faceBox.minX - faceBox.width * 0.6,
                                  y: faceBox.minY - faceBox.height * 0.5,
                                  width: faceBox.width * 2.2,
                                  height: faceBox.height * 3)
            return expanded.intersection(fullFrame)
        }
        guard let all = union(salient) else { return nil }
        // One box covering most of the frame says little; fall back to the biggest object.
        if area(all) <= 0.6 { return all }
        return salient.max { area($0) < area($1) }
    }

    /// The subject the user tapped: the smallest person, face (as head and shoulders) or object
    /// under the tap, else the nearest object close by, else a box around the tap itself.
    static func tappedSubject(at point: CGPoint, faces: [CGRect], humans: [CGRect], objects: [CGRect]) -> CGRect {
        let smallestFirst: ([CGRect]) -> [CGRect] = { $0.sorted { area($0) < area($1) } }
        if let human = smallestFirst(humans).first(where: { $0.contains(point) }) {
            let inside = faces.filter { human.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            return (union([human] + inside) ?? human).intersection(fullFrame)
        }
        if let face = smallestFirst(faces).first(where: { $0.insetBy(dx: -$0.width * 0.3, dy: -$0.height * 0.3).contains(point) }),
           let subject = subject(faces: [face], humans: [], salient: []) {
            return subject
        }
        if let object = smallestFirst(objects).first(where: { $0.contains(point) }) {
            return object
        }
        let centered: (CGRect) -> Double = { Double(hypot($0.midX - point.x, $0.midY - point.y)) }
        if let nearby = (humans + objects).filter({ centered($0) < 0.12 }).min(by: { centered($0) < centered($1) }) {
            return nearby
        }
        let side: CGFloat = 0.2
        return CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side).intersection(fullFrame)
    }

    /// Where a subject box lands after zooming by `factor` (zoom crops around the centre).
    /// `nil` if it ends up mostly outside the frame.
    static func rescaled(_ box: CGRect, byZoom factor: Double) -> CGRect? {
        let f = CGFloat(factor)
        let scaled = CGRect(x: (box.minX - 0.5) * f + 0.5, y: (box.minY - 0.5) * f + 0.5,
                            width: box.width * f, height: box.height * f)
        let visible = scaled.intersection(fullFrame)
        guard !visible.isNull, area(visible) >= area(scaled) * 0.5, area(visible) > 0.0004 else { return nil }
        return visible
    }

    /// Rotates a normalized point (origin top-left) like `rotate(_:clockwiseDegrees:)`.
    static func rotate(_ p: CGPoint, clockwiseDegrees degrees: Int) -> CGPoint {
        let r = rotate(CGRect(origin: p, size: .zero), clockwiseDegrees: degrees)
        return CGPoint(x: r.minX, y: r.minY)
    }

    /// The point the composition places: eye level for people, otherwise the subject's centre.
    static func focusPoint(subject: CGRect, faces: [CGRect]) -> CGPoint {
        if let faceBox = union(faces) {
            return CGPoint(x: faceBox.midX, y: faceBox.minY + faceBox.height * 0.4)
        }
        return CGPoint(x: subject.midX, y: subject.midY)
    }

    // MARK: Candidates

    /// The current frame plus crops at each zoom step that put the focus point on a third, at
    /// the centre, or (for people) on the upper third line. Crops stay inside the current frame
    /// and must keep the whole subject. Sorted best first by composition.
    static func candidates(subject: CGRect, faces: [CGRect], maxZoom: Double) -> [FramingCandidate] {
        let focus = focusPoint(subject: subject, faces: faces)
        let targets = powerPoints + [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 1.0 / 3)]
        var crops: [CGRect] = [fullFrame]
        for zoom in zoomSteps where zoom <= maxZoom + 0.001 {
            let side = CGFloat(1 / zoom)
            for target in targets {
                let x = clamp(focus.x - target.x * side, 0, 1 - side)
                let y = clamp(focus.y - target.y * side, 0, 1 - side)
                let crop = CGRect(x: x, y: y, width: side, height: side)
                // The same breathing room the margin score asks for, so crops aren't penalised
                // for a tight fit this check allowed.
                guard contains(crop, subject, margin: 0.05 * side) else { continue }
                if !crops.contains(where: { approximatelyEqual($0, crop) }) { crops.append(crop) }
            }
        }
        return crops
            .map { FramingCandidate(crop: $0, composition: compositionScore(crop: $0, subject: subject, faces: faces)) }
            .sorted { $0.composition > $1.composition }
    }

    /// 0…1. Placement on thirds (or centre for large subjects), how much of the frame the
    /// subject fills, breathing room at the edges, headroom for people, and a small penalty per
    /// step of zoom because digital zoom costs detail.
    static func compositionScore(crop: CGRect, subject: CGRect, faces: [CGRect]) -> Double {
        let side = Double(crop.width)
        guard side > 0, crop.height > 0 else { return 0 }
        let focus = focusPoint(subject: subject, faces: faces)
        let local = CGPoint(x: (focus.x - crop.minX) / crop.width, y: (focus.y - crop.minY) / crop.height)
        let visible = subject.intersection(crop)
        let fill = visible.isNull ? 0 : Double(area(visible) / area(crop))

        let thirds = powerPoints.map { distance($0, local) }.min() ?? 1
        let thirdsScore = max(0, 1 - thirds / 0.22)
        // Centring suits a subject that fills the frame; a small one reads better on a third.
        let centerScore = max(0, 1 - distance(CGPoint(x: 0.5, y: 0.5), local) / 0.2) * (fill > 0.35 ? 0.95 : 0.6)
        var placement = max(thirdsScore, centerScore)
        if !faces.isEmpty {
            // Eyes on the upper third line work even when the person is centred.
            let eyeLine = max(0, 1 - abs(Double(local.y) - 1.0 / 3) / 0.12)
            let column = [0.5, 1.0 / 3, 2.0 / 3].map { abs(Double(local.x) - $0) }.min() ?? 1
            placement = max(placement, eyeLine * max(0, 1 - column / 0.12) * 0.95)
        }

        let fillScore: Double
        if fill < 0.15 {
            fillScore = fill / 0.15
        } else if fill <= 0.5 {
            fillScore = 1
        } else {
            fillScore = max(0, 1 - (fill - 0.5) / 0.6)
        }

        let gaps = [subject.minX - crop.minX, crop.maxX - subject.maxX,
                    subject.minY - crop.minY, crop.maxY - subject.maxY].map { Double($0) / side }
        let marginScore = min(1, max(0, (gaps.min() ?? 0) / 0.05))

        var headroom = 1.0
        if let top = faces.map(\.minY).min() {
            let room = Double(top - crop.minY) / side
            headroom = room < 0.03 ? 0.2 : (room < 0.06 ? 0.6 : 1)
        }

        let zoomPenalty = 0.03 * (1 / side - 1)
        let score = 0.45 * placement + 0.30 * fillScore + 0.15 * marginScore + 0.10 * headroom - zoomPenalty
        return min(1, max(0, score))
    }

    // MARK: Guidance

    static func guidance(for crop: CGRect, tolerance: Double = 0.06) -> FramingGuidance {
        let panX = Double(crop.midX) - 0.5
        let panY = Double(crop.midY) - 0.5
        return FramingGuidance(panX: panX, panY: panY, centered: abs(panX) <= tolerance && abs(panY) <= tolerance)
    }

    // MARK: Geometry

    /// Rotates a normalized rect (origin top-left) by a multiple of 90° clockwise, as when the
    /// image it belongs to is rotated. Sensor buffers rotate by the capture rotation angle to
    /// become upright.
    static func rotate(_ r: CGRect, clockwiseDegrees degrees: Int) -> CGRect {
        switch ((degrees % 360) + 360) % 360 {
        case 90: return CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        case 180: return CGRect(x: 1 - r.maxX, y: 1 - r.maxY, width: r.width, height: r.height)
        case 270: return CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
        default: return r
        }
    }

    /// Vision's normalized rects have their origin at the bottom left.
    static func fromVision(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let overlap = a.intersection(b)
        guard !overlap.isNull else { return 0 }
        let shared = area(overlap)
        let total = area(a) + area(b) - shared
        return total > 0 ? Double(shared / total) : 0
    }

    /// Moves `a` part of the way to `b`, to steady the suggestion between frames.
    static func blend(_ a: CGRect, _ b: CGRect, amount: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * amount,
               y: a.minY + (b.minY - a.minY) * amount,
               width: a.width + (b.width - a.width) * amount,
               height: a.height + (b.height - a.height) * amount)
    }

    static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 0.01) -> Bool {
        abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
            && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }

    /// The crop holds the subject with `margin` to spare, except on sides where the crop
    /// reaches the frame edge (the subject is cut there in every framing anyway).
    static func contains(_ crop: CGRect, _ subject: CGRect, margin: CGFloat) -> Bool {
        let eps: CGFloat = 0.001
        let left = crop.minX <= eps ? subject.minX >= -eps : subject.minX >= crop.minX + margin
        let right = crop.maxX >= 1 - eps ? subject.maxX <= 1 + eps : subject.maxX <= crop.maxX - margin
        let top = crop.minY <= eps ? subject.minY >= -eps : subject.minY >= crop.minY + margin
        let bottom = crop.maxY >= 1 - eps ? subject.maxY <= 1 + eps : subject.maxY <= crop.maxY - margin
        return left && right && top && bottom
    }

    static func union(_ rects: [CGRect]) -> CGRect? {
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot(a.x - b.x, a.y - b.y))
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(value, lower), max(lower, upper))
    }
}
