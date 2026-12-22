import Foundation
import ImageIO
import Testing
@testable import ProCam

struct BracketTests {
    @Test func biasesAreCentredOnZero() {
        #expect(ExposureMath.bracketBiases(count: 3, step: 1) == [-1, 0, 1])
        #expect(ExposureMath.bracketBiases(count: 5, step: 2) == [-4, -2, 0, 2, 4])
        let thirds = ExposureMath.bracketBiases(count: 3, step: 1.0 / 3)
        #expect(abs(thirds[0] + 1.0 / 3) < 1e-6)
        #expect(thirds[1] == 0)
        #expect(ExposureMath.bracketBiases(count: 0, step: 1) == [0])
    }

    @Test func manualBracketPutsOffsetsOnShutterFirst() {
        let frames = ExposureMath.manualBracket(baseSeconds: 1.0 / 100, baseISO: 100, biases: [-1, 0, 1],
                                                shutterRange: 1.0 / 10_000...1, isoRange: 50...3200)
        #expect(frames.count == 3)
        #expect(abs(frames[0].seconds - 1.0 / 200) < 1e-9)
        #expect(abs(frames[2].seconds - 1.0 / 50) < 1e-9)
        #expect(frames.allSatisfy { $0.iso == 100 })
    }

    @Test func manualBracketSpillsOntoISOAtShutterLimit() {
        // The slowest shutter is 1/50, so +1 EV from 1/50 has to come from ISO.
        let frames = ExposureMath.manualBracket(baseSeconds: 1.0 / 50, baseISO: 200, biases: [1],
                                                shutterRange: 1.0 / 10_000...1.0 / 50, isoRange: 50...3200)
        #expect(abs(frames[0].seconds - 1.0 / 50) < 1e-9)
        #expect(abs(frames[0].iso - 400) < 0.01)
    }

    @Test func manualBracketClampsISO() {
        let frames = ExposureMath.manualBracket(baseSeconds: 1, baseISO: 3200, biases: [2],
                                                shutterRange: 1.0 / 10_000...1, isoRange: 50...3200)
        #expect(frames[0].iso == 3200)
        #expect(frames[0].seconds == 1)
    }

    @Test func stepLabels() {
        #expect(ExposureMath.formatStep(1.0 / 3) == "⅓")
        #expect(ExposureMath.formatStep(2.0 / 3) == "⅔")
        #expect(ExposureMath.formatStep(1) == "1")
        #expect(ExposureMath.formatStep(2) == "2")
    }

    @Test func bracketFormatAvoidsProRAW() {
        var caps = DeviceCapabilities()
        caps.supportsBayerRAW = true
        caps.supportsProRAW = true
        caps.supportsHEIF = true
        #expect(caps.bracketFormat(for: .proRaw) == .raw)
        #expect(caps.bracketFormat(for: .proRawHeif) == .rawHeif)
        #expect(caps.bracketFormat(for: .heif) == .heif)
    }

    @Test func bracketCountOptionsRespectDeviceLimit() {
        var caps = DeviceCapabilities()
        caps.maxBracketCount = 5
        #expect(caps.bracketCountOptions == [3, 5])
    }
}

struct MetadataTests {
    private let geo = GeoTag(latitude: -33.8568, longitude: 151.2153, altitude: 12.5,
                             horizontalAccuracy: 5, timestamp: Date(timeIntervalSince1970: 1_700_000_000))

    @Test func mergeAddsArtistCopyrightAndSoftware() {
        let base: [String: Any] = [
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFModel as String: "iPhone"],
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifISOSpeedRatings as String: [100]]
        ]
        let merged = MetadataWriter.merged(base, with: CaptureMetadata(geo: nil, artist: "A. Photographer", copyright: "© 2026"))
        let tiff = merged[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        #expect(tiff?[kCGImagePropertyTIFFModel as String] as? String == "iPhone")
        #expect(tiff?[kCGImagePropertyTIFFArtist as String] as? String == "A. Photographer")
        #expect(tiff?[kCGImagePropertyTIFFCopyright as String] as? String == "© 2026")
        #expect(tiff?[kCGImagePropertyTIFFSoftware as String] as? String == MetadataWriter.software)
        #expect(merged[kCGImagePropertyExifDictionary as String] != nil)
        #expect(merged[kCGImagePropertyGPSDictionary as String] == nil)
    }

    @Test func emptyStringsAreNotWritten() {
        let merged = MetadataWriter.merged([:], with: CaptureMetadata())
        let tiff = merged[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        #expect(tiff?[kCGImagePropertyTIFFArtist as String] == nil)
        #expect(tiff?[kCGImagePropertyTIFFCopyright as String] == nil)
    }

    @Test func gpsUsesAbsoluteValuesAndReferences() {
        let gps = MetadataWriter.gpsDictionary(for: geo)
        #expect(gps[kCGImagePropertyGPSLatitudeRef as String] as? String == "S")
        #expect(gps[kCGImagePropertyGPSLongitudeRef as String] as? String == "E")
        #expect(abs((gps[kCGImagePropertyGPSLatitude as String] as? Double ?? 0) - 33.8568) < 1e-9)
        #expect(gps[kCGImagePropertyGPSAltitudeRef as String] as? Int == 0)
        #expect(gps[kCGImagePropertyGPSDateStamp as String] as? String == "2023:11:14")
        #expect(gps[kCGImagePropertyGPSTimeStamp as String] as? String == "22:13:20.00")
    }

    @Test func metadataEmptiness() {
        #expect(CaptureMetadata().isEmpty)
        #expect(!CaptureMetadata(geo: geo).isEmpty)
        #expect(!CaptureMetadata(geo: nil, artist: "x").isEmpty)
    }

    @Test func profileRoundTrips() throws {
        let suite = "procam.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(CaptureProfile.load(from: defaults) == CaptureProfile())
        let profile = CaptureProfile(geotag: true, artist: "Me", copyright: "© Me")
        profile.save(to: defaults)
        #expect(CaptureProfile.load(from: defaults) == profile)
    }

    @Test func driveSettingsRoundTripAndDefault() throws {
        var settings = CameraSettings()
        settings.driveMode = .bracket
        settings.bracketCount = 5
        settings.bracketStep = 2.0 / 3
        settings.livePhoto = true
        settings.depthCapture = true
        let decoded = try JSONDecoder().decode(CameraSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)

        // Settings saved before these options existed still decode.
        let old = try JSONDecoder().decode(CameraSettings.self, from: Data(#"{"iso": 200}"#.utf8))
        #expect(old.driveMode == .single)
        #expect(!old.livePhoto)
    }

    @Test func depthToggleIsALensChange() {
        let base = CameraSettings()
        var depth = base
        depth.depthCapture = true
        #expect(depth.changedDomains(from: base).contains(.lens))
        var live = base
        live.livePhoto = true
        #expect(live.changedDomains(from: base) == [.output])
    }
}
