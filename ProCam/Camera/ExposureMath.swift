import Foundation

/// Pure exposure arithmetic and formatting. Contains no AVFoundation, so all of it is unit-tested.
enum ExposureMath {
    /// Nominal ISO values in 1/3-stop steps.
    static let isoTable: [Float] = [
        20, 25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800,
        1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800, 16000, 20000, 25600
    ]

    /// Nominal shutter speeds (seconds) in 1/3-stop steps, fastest first.
    static let shutterTable: [Double] = {
        let denominators: [Double] = [
            16000, 12800, 10000, 8000, 6400, 5000, 4000, 3200, 2500, 2000, 1600, 1250, 1000,
            800, 640, 500, 400, 320, 250, 200, 160, 125, 100, 80, 60, 50, 40, 30, 25, 20,
            15, 13, 10, 8, 6, 5, 4, 3
        ]
        let slow: [Double] = [0.4, 0.5, 0.6, 0.8, 1, 1.3, 1.6, 2, 2.5, 3.2, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30]
        return denominators.map { 1 / $0 } + slow
    }()

    static let kelvinStops: [Float] = stride(from: 2000, through: 10000, by: 100).map { Float($0) }

    static let focusStepCount = 101

    // MARK: Stop lists clipped to a device range

    static func isoStops(min lo: Float, max hi: Float) -> [Float] {
        guard hi > lo else { return [lo] }
        let inner = isoTable.filter { $0 > lo * 1.04 && $0 < hi / 1.04 }
        return [lo] + inner + [hi]
    }

    static func shutterStops(min lo: Double, max hi: Double) -> [Double] {
        guard hi > lo else { return [lo] }
        let inner = shutterTable.filter { $0 > lo * 1.04 && $0 < hi / 1.04 }
        return [lo] + inner + [hi]
    }

    static func evStops(limit: Float) -> [Float] {
        let n = max(0, Int((limit * 3).rounded(.down)))
        return (-n...n).map { Float($0) / 3 }
    }

    // MARK: Lookup

    static func nearestIndex(of value: Double, in stops: [Double], logarithmic: Bool = false) -> Int {
        guard !stops.isEmpty else { return 0 }
        func distance(_ candidate: Double) -> Double {
            if logarithmic {
                return abs(log2(Swift.max(candidate, 1e-9)) - log2(Swift.max(value, 1e-9)))
            }
            return abs(candidate - value)
        }
        return stops.indices.min { distance(stops[$0]) < distance(stops[$1]) } ?? 0
    }

    static func nearestIndex(of value: Float, in stops: [Float], logarithmic: Bool = false) -> Int {
        nearestIndex(of: Double(value), in: stops.map { Double($0) }, logarithmic: logarithmic)
    }

    static func clamp<T: Comparable>(_ value: T, _ lo: T, _ hi: T) -> T {
        Swift.min(Swift.max(value, lo), hi)
    }

    // MARK: Exposure

    /// Exposure value normalised to ISO 100.
    static func ev100(iso: Float, shutter: Double, aperture: Float) -> Double {
        guard iso > 0, shutter > 0, aperture > 0 else { return 0 }
        return log2(Double(aperture * aperture) / shutter) - log2(Double(iso) / 100)
    }

    // MARK: Bracketing

    /// EV offsets for a bracket, centred on zero: 3 × 1 EV → [-1, 0, +1].
    static func bracketBiases(count: Int, step: Float) -> [Float] {
        let n = max(1, count)
        let half = Float(n - 1) / 2
        return (0..<n).map { (Float($0) - half) * step }
    }

    /// Manual-exposure bracket frames around a base exposure. Each offset goes on the shutter
    /// first, to keep noise down. Whatever the shutter range can't cover goes on ISO.
    static func manualBracket(baseSeconds: Double, baseISO: Float, biases: [Float],
                              shutterRange: ClosedRange<Double>, isoRange: ClosedRange<Float>) -> [(seconds: Double, iso: Float)] {
        biases.map { bias in
            let wanted = baseSeconds * pow(2, Double(bias))
            let seconds = clamp(wanted, shutterRange.lowerBound, shutterRange.upperBound)
            let remainder = wanted / seconds
            let iso = clamp(Float(Double(baseISO) * remainder), isoRange.lowerBound, isoRange.upperBound)
            return (seconds, iso)
        }
    }

    static func formatStep(_ step: Float) -> String {
        let thirds = Int((step * 3).rounded())
        switch thirds {
        case 1: return "⅓"
        case 2: return "⅔"
        default:
            if thirds % 3 == 0 { return "\(thirds / 3)" }
            return String(format: "%.1f", step)
        }
    }

    /// ISO that keeps total exposure unchanged when the shutter goes from `currentSeconds` to `newSeconds`.
    static func equivalentISO(currentISO: Float, currentSeconds: Double, newSeconds: Double) -> Float {
        guard currentISO > 0, currentSeconds > 0, newSeconds > 0 else { return currentISO }
        return Float(Double(currentISO) * currentSeconds / newSeconds)
    }

    /// Shutter time that keeps total exposure unchanged when ISO goes from `currentISO` to `newISO`.
    static func equivalentShutter(currentSeconds: Double, currentISO: Float, newISO: Float) -> Double {
        guard currentSeconds > 0, currentISO > 0, newISO > 0 else { return currentSeconds }
        return currentSeconds * Double(currentISO) / Double(newISO)
    }

    /// Stops to change exposure by in a priority mode, so that the metering offset
    /// converges on the requested bias. Returns `nil` inside the dead band.
    static func priorityCorrection(offset: Float, bias: Float, deadband: Float = 1.0 / 12, damping: Float = 0.6) -> Float? {
        guard offset.isFinite else { return nil }
        let correction = bias - offset
        guard abs(correction) >= deadband else { return nil }
        return correction * damping
    }

    // MARK: Formatting

    static func formatShutter(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        if seconds < 0.35 {
            let denominator = 1 / seconds
            if denominator >= 10 || abs(denominator - denominator.rounded()) < 0.05 {
                return "1/\(Int(denominator.rounded()))"
            }
            return String(format: "1/%.1f", denominator)
        }
        if abs(seconds - seconds.rounded()) < 0.05 {
            return "\(Int(seconds.rounded()))\""
        }
        return String(format: "%.1f\"", seconds)
    }

    static func formatEV(_ value: Float) -> String {
        guard value.isFinite else { return "—" }
        let rounded = (value * 10).rounded() / 10
        if abs(rounded) < 0.05 { return "±0.0" }
        return String(format: "%+.1f", rounded)
    }

    static func formatISO(_ value: Float) -> String {
        "\(Int(value.rounded()))"
    }

    static func formatKelvin(_ value: Float) -> String {
        "\(Int(value.rounded()))K"
    }

    /// Intervalometer spacing: "5s", "1m", "1m30s".
    static func formatInterval(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole)s" }
        let minutes = whole / 60
        let rest = whole % 60
        return rest == 0 ? "\(minutes)m" : "\(minutes)m\(rest)s"
    }

    static func formatLensPosition(_ position: Float) -> String {
        if position >= 0.995 { return "∞" }
        if position <= 0.005 { return "MACRO" }
        return "\(Int((position * 100).rounded()))"
    }
}
