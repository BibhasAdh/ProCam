import Foundation

/// The photographer's metadata preferences. Kept apart from CameraSettings so that recalling
/// a preset never turns geotagging on or off, or changes the copyright line.
struct CaptureProfile: Codable, Equatable, Sendable {
    var geotag = false
    var artist = ""
    var copyright = ""

    static let storageKey = "procam.profile.v1"

    static func load(from defaults: UserDefaults = .standard) -> CaptureProfile {
        guard let data = defaults.data(forKey: storageKey),
              let profile = try? JSONDecoder().decode(CaptureProfile.self, from: data) else {
            return CaptureProfile()
        }
        return profile
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

/// A location fix as plain values, so it can cross actors and go into EXIF.
struct GeoTag: Sendable, Equatable {
    let latitude: Double
    let longitude: Double
    let altitude: Double
    let horizontalAccuracy: Double
    let timestamp: Date
}

/// Extra metadata written into every file of a capture.
struct CaptureMetadata: Sendable {
    var geo: GeoTag?
    var artist: String = ""
    var copyright: String = ""

    var isEmpty: Bool { geo == nil && artist.isEmpty && copyright.isEmpty }
}
