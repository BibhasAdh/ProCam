import Foundation
import Testing
@testable import ProCam

struct DeviceCapabilitiesTests {
    private func caps(bayer: Bool, proRaw: Bool, heif: Bool = true) -> DeviceCapabilities {
        var c = DeviceCapabilities()
        c.supportsBayerRAW = bayer
        c.supportsProRAW = proRaw
        c.supportsHEIF = heif
        return c
    }

    @Test func baseModelOffersOnlyProcessedFormats() {
        #expect(caps(bayer: false, proRaw: false).availableFormats == [.heif, .jpeg])
    }

    @Test func rawWithoutProRAW() {
        #expect(caps(bayer: true, proRaw: false).availableFormats == [.heif, .jpeg, .raw, .rawHeif, .natural, .naturalRaw])
    }

    @Test func naturalNeedsBayerRAW() {
        #expect(caps(bayer: false, proRaw: false).effectiveFormat(for: .natural) == .heif)
        #expect(caps(bayer: false, proRaw: false).effectiveFormat(for: .naturalRaw) == .heif)
        #expect(caps(bayer: true, proRaw: false).effectiveFormat(for: .naturalRaw) == .naturalRaw)
        #expect(PhotoFormat.natural.rawKind == .bayer)
        #expect(PhotoFormat.natural.processedCodec == nil)
        #expect(PhotoFormat.naturalRaw.isNatural)
        #expect(!PhotoFormat.rawHeif.isNatural)
    }

    @Test func sensorCropOptionIsAddedAfterWide() {
        let lenses = [LensInfo(lens: .ultraWide, factor: 0.5), LensInfo(lens: .wide, factor: 1), LensInfo(lens: .telephoto, factor: 5)]
        let result = LensCatalog.withSensorCrop(lenses, wideSupportsCrop: true)
        #expect(result.map(\.label) == [".5", "1", "2", "5"])
        #expect(result[2].lens == .wide)
        #expect(result[2].zoom == 2)
        #expect(result[2].isSensorCrop)
        #expect(Set(result.map(\.id)).count == result.count)
    }

    @Test func sensorCropSkippedWhenUnsupportedOrPhysical2x() {
        let lenses = [LensInfo(lens: .wide, factor: 1), LensInfo(lens: .telephoto, factor: 2)]
        #expect(LensCatalog.withSensorCrop(lenses, wideSupportsCrop: true) == lenses)
        let base = [LensInfo(lens: .ultraWide, factor: 0.5), LensInfo(lens: .wide, factor: 1)]
        #expect(LensCatalog.withSensorCrop(base, wideSupportsCrop: false) == base)
    }

    @Test func proModelOffersEveryFormat() {
        #expect(caps(bayer: true, proRaw: true).availableFormats == PhotoFormat.allCases)
    }

    @Test func effectiveFormatFallsBackGracefully() {
        let bayerOnly = caps(bayer: true, proRaw: false)
        #expect(bayerOnly.effectiveFormat(for: .proRaw) == .raw)
        #expect(bayerOnly.effectiveFormat(for: .proRawHeif) == .rawHeif)
        #expect(bayerOnly.effectiveFormat(for: .raw) == .raw)

        let frontCamera = caps(bayer: false, proRaw: false)
        #expect(frontCamera.effectiveFormat(for: .raw) == .heif)
        #expect(frontCamera.effectiveFormat(for: .proRawHeif) == .heif)
        #expect(frontCamera.effectiveFormat(for: .jpeg) == .jpeg)

        let noHEIF = caps(bayer: false, proRaw: false, heif: false)
        #expect(noHEIF.effectiveFormat(for: .heif) == .jpeg)
    }

    @Test func megapixelBuckets() {
        #expect(DeviceCapabilities.megapixelBucket(width: 4032, height: 3024) == 12)
        #expect(DeviceCapabilities.megapixelBucket(width: 5712, height: 4284) == 24)
        #expect(DeviceCapabilities.megapixelBucket(width: 8064, height: 6048) == 48)
        #expect(DeviceCapabilities.megapixelBucket(width: 1920, height: 1440) == 12)
    }

    @Test func bestDimensionIndexPicksRequestedClass() {
        let sizes = [(width: 1920, height: 1440), (width: 4032, height: 3024), (width: 8064, height: 6048)]
        #expect(DeviceCapabilities.bestDimensionIndex(forMegapixels: 48, in: sizes) == 2)
        // Largest size in the 12 MP class, not the smallest.
        #expect(DeviceCapabilities.bestDimensionIndex(forMegapixels: 12, in: sizes) == 1)
        // No 24 MP option, so fall back to the largest smaller size.
        #expect(DeviceCapabilities.bestDimensionIndex(forMegapixels: 24, in: sizes) == 1)
        #expect(DeviceCapabilities.bestDimensionIndex(forMegapixels: 48, in: [(width: 4032, height: 3024)]) == 0)
        #expect(DeviceCapabilities.bestDimensionIndex(forMegapixels: 12, in: []) == nil)
    }

    @Test func evStopsClampToDeviceRange() {
        var c = DeviceCapabilities()
        c.minEVBias = -2
        c.maxEVBias = 2
        #expect(c.evStops.first == -2)
        #expect(c.evStops.last == 2)

        c.minEVBias = -8
        c.maxEVBias = 8
        #expect(c.evStops.first == -3)
        #expect(c.evStops.last == 3)
    }

    @Test func lensMagnificationRoundsToHalfSteps() {
        // A 120° ultra wide next to a ~70° wide camera reads as 0.5×.
        #expect(LensCatalog.magnification(of: 106, relativeTo: 70) == 0.5)
        #expect(LensCatalog.magnification(of: 70, relativeTo: 70) == 1)
        // A 5× telephoto has roughly a 16° horizontal field of view.
        #expect(LensCatalog.magnification(of: 16, relativeTo: 70) == 5)
    }

    @Test func lensLabels() {
        #expect(LensInfo(lens: .ultraWide, factor: 0.5).label == ".5")
        #expect(LensInfo(lens: .wide, factor: 1).label == "1")
        #expect(LensInfo(lens: .telephoto, factor: 2.5).label == "2.5")
    }
}
