import Foundation
import Testing
@testable import ProCam

struct ExposureMathTests {
    @Test func isoStopsIncludeDeviceBoundsAndAreSorted() {
        let stops = ExposureMath.isoStops(min: 32, max: 3072)
        #expect(stops.first == 32)
        #expect(stops.last == 3072)
        #expect(stops == stops.sorted())
        #expect(stops.contains(100))
        #expect(stops.contains(1600))
    }

    @Test func isoStopsDoNotDuplicateNominalBounds() {
        let stops = ExposureMath.isoStops(min: 100, max: 3200)
        #expect(stops.filter { $0 == 100 }.count == 1)
        #expect(stops.filter { $0 == 3200 }.count == 1)
    }

    @Test func shutterStopsRespectDeviceRange() {
        let stops = ExposureMath.shutterStops(min: 1.0 / 20000, max: 1.0)
        #expect(stops.first == 1.0 / 20000)
        #expect(stops.last == 1.0)
        #expect(stops == stops.sorted())
        #expect(stops.contains { abs($0 - 1.0 / 125) < 1e-12 })
    }

    @Test func evStopsAreThirdsAroundZero() {
        let stops = ExposureMath.evStops(limit: 3)
        #expect(stops.count == 19)
        #expect(stops.contains(0))
        #expect(abs(stops[1] - stops[0] - 1.0 / 3) < 1e-5)
        #expect(ExposureMath.evStops(limit: 0) == [0])
    }

    @Test func shutterFormatting() {
        let cases: [(Double, String)] = [
            (1.0 / 125, "1/125"),
            (1.0 / 8000, "1/8000"),
            (1.0 / 3, "1/3"),
            (0.4, "0.4\""),
            (0.5, "0.5\""),
            (2.0, "2\""),
            (1.3, "1.3\"")
        ]
        for (seconds, expected) in cases {
            #expect(ExposureMath.formatShutter(seconds) == expected, "\(seconds)")
        }
        #expect(ExposureMath.formatShutter(0) == "—")
    }

    @Test func evAndLensFormatting() {
        #expect(ExposureMath.formatEV(0) == "±0.0")
        #expect(ExposureMath.formatEV(0.02) == "±0.0")
        #expect(ExposureMath.formatEV(1.0 / 3) == "+0.3")
        #expect(ExposureMath.formatEV(-1) == "-1.0")
        #expect(ExposureMath.formatLensPosition(1) == "∞")
        #expect(ExposureMath.formatLensPosition(0) == "MACRO")
        #expect(ExposureMath.formatLensPosition(0.42) == "42")
        #expect(ExposureMath.formatKelvin(5500) == "5500K")
    }

    @Test func nearestIndexUsesLogDistanceForISO() {
        let stops: [Float] = [100, 125, 160, 200]
        #expect(ExposureMath.nearestIndex(of: 140, in: stops, logarithmic: true) == 1)
        #expect(ExposureMath.nearestIndex(of: 1000, in: stops, logarithmic: true) == 3)
        #expect(ExposureMath.nearestIndex(of: 1, in: stops, logarithmic: true) == 0)
        #expect(ExposureMath.nearestIndex(of: 5, in: [Double]()) == 0)
    }

    @Test func ev100() {
        #expect(abs(ExposureMath.ev100(iso: 100, shutter: 1, aperture: 1)) < 1e-9)
        // Sunny 16: f/16, 1/125 s, ISO 100 ≈ EV 15
        #expect(abs(ExposureMath.ev100(iso: 100, shutter: 1.0 / 125, aperture: 16) - 15) < 0.1)
        // Doubling ISO lowers EV100 by one stop.
        let base = ExposureMath.ev100(iso: 100, shutter: 1.0 / 60, aperture: 1.8)
        let doubled = ExposureMath.ev100(iso: 200, shutter: 1.0 / 60, aperture: 1.8)
        #expect(abs(base - doubled - 1) < 1e-9)
    }

    @Test func priorityCorrectionConvergesTowardBias() {
        #expect(ExposureMath.priorityCorrection(offset: 0.05, bias: 0) == nil)
        #expect(ExposureMath.priorityCorrection(offset: .nan, bias: 0) == nil)
        // Overexposed by one stop → reduce exposure.
        #expect((ExposureMath.priorityCorrection(offset: 1, bias: 0) ?? 0) < 0)
        // User asks for +1 EV while metered exactly on target → increase exposure.
        #expect((ExposureMath.priorityCorrection(offset: 0, bias: 1) ?? 0) > 0)
        // Damped: never overshoots in one step.
        #expect(abs(ExposureMath.priorityCorrection(offset: 2, bias: 0) ?? 0) < 2)
    }

    @Test func equivalentExposureKeepsBrightness() {
        // 1/60 at ISO 400 → 1/120 needs ISO 800.
        #expect(abs(ExposureMath.equivalentISO(currentISO: 400, currentSeconds: 1.0 / 60, newSeconds: 1.0 / 120) - 800) < 0.01)
        // ISO 100 at 1/50 → ISO 400 needs 1/200.
        #expect(abs(ExposureMath.equivalentShutter(currentSeconds: 1.0 / 50, currentISO: 100, newISO: 400) - 1.0 / 200) < 1e-9)
        // Invalid inputs leave the value unchanged.
        #expect(ExposureMath.equivalentISO(currentISO: 400, currentSeconds: 0, newSeconds: 1) == 400)
        #expect(ExposureMath.equivalentShutter(currentSeconds: 0.01, currentISO: 100, newISO: 0) == 0.01)
    }

    @Test func clamp() {
        #expect(ExposureMath.clamp(5, 0, 3) == 3)
        #expect(ExposureMath.clamp(-1, 0, 3) == 0)
        #expect(ExposureMath.clamp(2, 0, 3) == 2)
    }
}
