import CoreMotion
import Observation

/// Horizon level from device gravity. `roll` is the clockwise rotation of the phone around
/// the lens axis, in radians: 0 in portrait, ±π/2 in landscape.
@MainActor
@Observable
final class LevelMonitor {
    private(set) var roll: Double = 0
    /// True when the phone points at the floor or the sky, where a horizon line is meaningless.
    private(set) var isFlat = false

    @ObservationIgnored private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let gravity = motion?.gravity else { return }
            let x = gravity.x, y = gravity.y, z = gravity.z
            MainActor.assumeIsolated { self?.update(x: x, y: y, z: z) }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }

    private func update(x: Double, y: Double, z: Double) {
        let flat = abs(z) > 0.85
        if flat != isFlat { isFlat = flat }
        let newRoll = atan2(x, -y)
        if abs(newRoll - roll) > 0.002 { roll = newRoll }
    }
}
