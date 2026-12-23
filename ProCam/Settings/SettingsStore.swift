import Foundation

/// Persists the current settings and the C1–C5 presets in UserDefaults as JSON.
struct SettingsStore {
    static let presetSlots = Array(1...5)

    private let defaults: UserDefaults
    private let currentKey = "procam.settings.v1"
    private let presetsKey = "procam.presets.v1"
    private let presetNamesKey = "procam.presetNames.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadCurrent() -> CameraSettings {
        guard let data = defaults.data(forKey: currentKey),
              let settings = try? JSONDecoder().decode(CameraSettings.self, from: data) else {
            return CameraSettings()
        }
        return settings
    }

    func saveCurrent(_ settings: CameraSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: currentKey)
        }
    }

    func loadPresets() -> [Int: CameraSettings] {
        guard let data = defaults.data(forKey: presetsKey),
              let presets = try? JSONDecoder().decode([Int: CameraSettings].self, from: data) else {
            return [:]
        }
        return presets
    }

    func savePresets(_ presets: [Int: CameraSettings]) {
        if let data = try? JSONEncoder().encode(presets) {
            defaults.set(data, forKey: presetsKey)
        }
    }

    /// Optional names for the preset slots, e.g. "Street" or "Night tripod".
    func loadPresetNames() -> [Int: String] {
        guard let data = defaults.data(forKey: presetNamesKey),
              let names = try? JSONDecoder().decode([Int: String].self, from: data) else {
            return [:]
        }
        return names
    }

    func savePresetNames(_ names: [Int: String]) {
        if let data = try? JSONEncoder().encode(names) {
            defaults.set(data, forKey: presetNamesKey)
        }
    }
}
