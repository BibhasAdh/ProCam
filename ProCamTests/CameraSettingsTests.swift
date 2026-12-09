import Foundation
import Testing
@testable import ProCam

struct CameraSettingsTests {
    @Test func roundTripsThroughJSON() throws {
        var settings = CameraSettings()
        settings.iso = 800
        settings.isoAuto = false
        settings.photoFormat = .proRawHeif
        settings.autoSlowestShutter = 1.0 / 15
        settings.wbMode = .manual
        settings.kelvin = 3200
        settings.grid = .golden
        settings.naturalTone = .rich
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(CameraSettings.self, from: data)
        #expect(decoded == settings)
    }

    @Test func partialOrUnknownValuesFallBackToDefaults() throws {
        let json = Data(#"{"iso": 640, "photoFormat": "notAFormat", "grid": 7}"#.utf8)
        let decoded = try JSONDecoder().decode(CameraSettings.self, from: json)
        let defaults = CameraSettings()
        #expect(decoded.iso == 640)
        #expect(decoded.photoFormat == defaults.photoFormat)
        #expect(decoded.grid == defaults.grid)
        #expect(decoded.lens == defaults.lens)
        #expect(decoded.autoSlowestShutter == nil)
    }

    @Test func exposureModeDerivesFromAutoFlags() {
        var settings = CameraSettings()
        #expect(settings.exposureMode == .auto)
        settings.shutterAuto = false
        #expect(settings.exposureMode == .shutterPriority)
        settings.isoAuto = false
        #expect(settings.exposureMode == .manual)
        settings.shutterAuto = true
        #expect(settings.exposureMode == .isoPriority)
    }

    @Test func changedDomainsAreMinimal() {
        let base = CameraSettings()

        var iso = base
        iso.iso = 400
        #expect(iso.changedDomains(from: base) == [.exposure])

        var wb = base
        wb.kelvin = 3200
        #expect(wb.changedDomains(from: base) == [.whiteBalance])

        var format = base
        format.photoFormat = .raw
        #expect(format.changedDomains(from: base) == [.output])

        var uiOnly = base
        uiOnly.grid = .golden
        uiOnly.flash = .on
        uiOnly.timer = 3
        uiOnly.naturalTone = .flat
        #expect(uiOnly.changedDomains(from: base).isEmpty)

        var lens = base
        lens.lens = .telephoto
        #expect(lens.changedDomains(from: base).contains(.lens))
        #expect(lens.changedDomains(from: base).contains(.exposure))
    }

    @Test func presetsDictionaryRoundTrips() throws {
        var preset = CameraSettings()
        preset.shutterAuto = false
        preset.shutter = 1.0 / 1000
        let presets: [Int: CameraSettings] = [1: preset, 3: CameraSettings()]
        let data = try JSONEncoder().encode(presets)
        let decoded = try JSONDecoder().decode([Int: CameraSettings].self, from: data)
        #expect(decoded == presets)
    }

    @Test func settingsStorePersists() throws {
        let suite = "procam.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        #expect(store.loadCurrent() == CameraSettings())

        var settings = CameraSettings()
        settings.evBias = -0.7
        store.saveCurrent(settings)
        #expect(store.loadCurrent() == settings)

        store.savePresets([2: settings])
        #expect(store.loadPresets()[2] == settings)
    }
}
