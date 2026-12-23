import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ProCam

struct AssistMathTests {
    private func rgb(_ luma: Float) -> [UInt8] {
        let color = AssistMath.falseColor(luma)
        return [color.0, color.1, color.2]
    }

    @Test func meterReadsZeroAtMiddleGray() {
        #expect(abs(AssistMath.meterEV(meanLinear: 0.18)) < 0.001)
        #expect(abs(AssistMath.meterEV(meanLinear: 0.36) - 1) < 0.001)
        #expect(abs(AssistMath.meterEV(meanLinear: 0.09) + 1) < 0.001)
        #expect(AssistMath.meterEV(meanLinear: 0).isFinite)
    }

    @Test func linearTableIsMonotonicSRGB() {
        let table = AssistMath.linearTable
        #expect(table.count == 256)
        #expect(table[0] == 0)
        #expect(abs(table[255] - 1) < 0.0001)
        // sRGB 118 is roughly 18 % gray.
        #expect(abs(table[118] - 0.18) < 0.01)
        #expect(zip(table, table.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func centerWeightFallsOff() {
        let center = AssistMath.centerWeight(dx: 0, dy: 0)
        let edge = AssistMath.centerWeight(dx: 0.5, dy: 0)
        #expect(center == 1)
        #expect(edge < 0.3)
        #expect(AssistMath.centerWeight(dx: 0.2, dy: 0) == AssistMath.centerWeight(dx: 0, dy: -0.2))
    }

    @Test func falseColorBands() {
        #expect(rgb(0.0) == [128, 0, 160])
        #expect(rgb(0.05) == [0, 80, 255])
        #expect(rgb(0.42) == [0, 200, 60])
        #expect(rgb(0.55) == [255, 120, 180])
        #expect(rgb(0.95) == [255, 230, 0])
        #expect(rgb(1.0) == [255, 0, 0])
        let gray = rgb(0.25)
        #expect(gray[0] == gray[1] && gray[1] == gray[2])
    }

    @Test func histogramNormalizationIgnoresClippedEnds() {
        let counts = [1000, 2, 4, 1, 500]
        let normalized = AssistMath.normalizedHistogram(counts)
        #expect(normalized[2] == 1)
        #expect(normalized[1] == 0.5)
        #expect(normalized[0] == 1)
        #expect(normalized[4] == 1)
        #expect(AssistMath.normalizedHistogram([0, 0, 0]).allSatisfy { $0 == 0 })
    }

    @Test func focusBracketSweepsTowardsInfinity() {
        let positions = AssistMath.focusBracketPositions(start: 0.3, span: 0.2, count: 5)
        #expect(positions == [0.3, 0.35, 0.4, 0.45, 0.5])

        // Near infinity the sweep starts earlier so it doesn't pile up at 1.0.
        let late = AssistMath.focusBracketPositions(start: 0.95, span: 0.2, count: 3)
        #expect(late == [0.8, 0.9, 1.0])

        #expect(AssistMath.focusBracketPositions(start: 0.5, span: 0.1, count: 1).count == 2)
    }

    @Test func hdrPicksFramesNearOneAndAHalfStops() {
        let three = AssistMath.hdrFrameIndices(biases: [-1, 0, 1])
        #expect(three.base == 1 && three.dark == 0 && three.bright == 2)

        let five = AssistMath.hdrFrameIndices(biases: [-2, -1, 0, 1, 2])
        #expect(five.base == 2)
        #expect(five.dark == 0 || five.dark == 1)
        #expect(five.bright == 3 || five.bright == 4)

        let none = AssistMath.hdrFrameIndices(biases: [0])
        #expect(none.dark == nil && none.bright == nil)
    }

    @Test func cropGuideFitsInsidePortraitView() {
        let size = CGSize(width: 300, height: 400)
        let square = AssistMath.cropGuideRect(ratio: 1, in: size)
        #expect(square.width == 300 && square.height == 300)
        #expect(square.midY == 200)

        // 16:9 runs along the long (vertical) side of a portrait view.
        let wide = AssistMath.cropGuideRect(ratio: 16.0 / 9, in: size)
        #expect(wide.height == 400)
        #expect(abs(wide.width - 225) < 0.01)

        let pano = AssistMath.cropGuideRect(ratio: 65.0 / 24, in: size)
        #expect(pano.height <= 400 && pano.width <= 300)
    }

    @Test func orientationForRotation() {
        #expect(AssistMath.orientation(forClockwiseDegrees: 90) == .right)
        #expect(AssistMath.orientation(forClockwiseDegrees: -90) == .left)
        #expect(AssistMath.orientation(forClockwiseDegrees: 360) == .up)
    }
}
