import Foundation
import Testing
@testable import ProCam

struct DriveModeTests {
    @Test func overridesChangeOnlyTheShot() {
        var settings = CameraSettings()
        settings.photoFormat = .proRaw
        settings.quality = .quality
        settings.driveMode = .stack
        settings.livePhoto = true
        settings.flash = .on

        let stack = CaptureOverrides(format: .heif, quality: .speed, singleFrame: true, noFlash: true).applied(to: settings)
        #expect(stack.photoFormat == .heif)
        #expect(stack.quality == .speed)
        #expect(stack.driveMode == .single)
        #expect(!stack.livePhoto)
        #expect(stack.flash == .off)
        #expect(stack.iso == settings.iso)

        #expect(CaptureOverrides.none.applied(to: settings) == settings)
    }

    @Test func availableDriveModesFollowCapabilities() {
        var caps = DeviceCapabilities()
        caps.maxBracketCount = 1
        caps.supportsManualFocus = false
        let limited = caps.availableDriveModes
        #expect(!limited.contains(.bracket))
        #expect(!limited.contains(.focusBracket))
        #expect(limited.contains(.burst) && limited.contains(.interval) && limited.contains(.stack))

        caps.maxBracketCount = 5
        caps.supportsManualFocus = true
        #expect(caps.availableDriveModes == DriveMode.allCases)
    }

    @Test func newSettingsRoundTrip() throws {
        var settings = CameraSettings()
        settings.driveMode = .interval
        settings.intervalSeconds = 30
        settings.intervalCount = 0
        settings.stackMode = .night
        settings.stackSeconds = 15
        settings.hdrMerge = true
        settings.lutName = "builtin:mono"
        settings.peaking = .always
        settings.peakingColor = .cyan
        settings.zebras = true
        settings.zebraThreshold = 90
        settings.falseColor = true
        settings.histogram = .waveform
        settings.metering = .spot
        settings.loupeZoom = 4
        settings.cropGuide = .panoramic
        settings.grid = .diagonals
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(CameraSettings.self, from: data) == settings)
    }

    @Test func oldSettingsDecodeWithNewDefaults() throws {
        let json = Data(#"{"driveMode": "bracket", "bracketCount": 5}"#.utf8)
        let decoded = try JSONDecoder().decode(CameraSettings.self, from: json)
        #expect(decoded.driveMode == .bracket)
        #expect(decoded.lutName == nil)
        #expect(decoded.metering == .matrix)
        #expect(decoded.burstCount == CameraSettings().burstCount)
    }

    @Test func meteringChangeReappliesExposure() {
        let base = CameraSettings()
        var spot = base
        spot.metering = .spot
        #expect(spot.changedDomains(from: base) == [.exposure])

        var look = base
        look.lutName = "builtin:warm"
        look.zebras = true
        look.driveMode = .burst
        #expect(look.changedDomains(from: base).isEmpty)
    }

    @Test func peakingFollowsFocusMode() {
        var settings = CameraSettings()
        settings.peaking = .manualFocus
        settings.focusMode = .continuous
        #expect(!settings.peakingActive)
        settings.focusMode = .manual
        #expect(settings.peakingActive)
        settings.peaking = .off
        #expect(!settings.peakingActive)
        settings.peaking = .always
        settings.focusMode = .single
        #expect(settings.peakingActive)
    }

    @Test func intervalFormatting() {
        #expect(ExposureMath.formatInterval(5) == "5s")
        #expect(ExposureMath.formatInterval(60) == "1m")
        #expect(ExposureMath.formatInterval(90) == "1m30s")
    }

    @Test func presetNamesPersist() throws {
        let suite = "procam.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        #expect(store.loadPresetNames().isEmpty)
        store.savePresetNames([1: "Street", 4: "Night tripod"])
        #expect(store.loadPresetNames() == [1: "Street", 4: "Night tripod"])
    }
}
