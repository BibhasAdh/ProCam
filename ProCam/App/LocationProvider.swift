import CoreLocation
import Foundation

/// Keeps a recent location fix while geotagging is on. Uses the async CLLocationUpdate API.
@MainActor
final class LocationProvider {
    private(set) var latest: GeoTag?

    private let manager = CLLocationManager()
    private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        task = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates() {
                    guard let location = update.location else { continue }
                    self?.latest = GeoTag(latitude: location.coordinate.latitude,
                                          longitude: location.coordinate.longitude,
                                          altitude: location.altitude,
                                          horizontalAccuracy: location.horizontalAccuracy,
                                          timestamp: location.timestamp)
                }
            } catch {
                Log.app.error("Location updates stopped: \(error.localizedDescription)")
            }
        }
        Log.app.info("Geotagging on")
    }

    func stop() {
        task?.cancel()
        task = nil
        latest = nil
    }

    /// The latest fix, if it's under two minutes old.
    var current: GeoTag? {
        guard let latest, Date().timeIntervalSince(latest.timestamp) < 120 else { return nil }
        return latest
    }
}
