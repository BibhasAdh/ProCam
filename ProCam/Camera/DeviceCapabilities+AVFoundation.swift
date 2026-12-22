@preconcurrency import AVFoundation

extension DeviceCapabilities {
    init(device: AVCaptureDevice, output: AVCapturePhotoOutput, supportsControls: Bool) {
        self.init()
        let format = device.activeFormat
        deviceName = device.localizedName
        deviceID = device.uniqueID

        minISO = format.minISO
        maxISO = format.maxISO
        minShutter = format.minExposureDuration.seconds
        maxShutter = format.maxExposureDuration.seconds
        minEVBias = device.minExposureTargetBias
        maxEVBias = device.maxExposureTargetBias
        aperture = device.lensAperture

        supportsCustomExposure = device.isExposureModeSupported(.custom)
        supportsManualFocus = device.isLockingFocusWithCustomLensPositionSupported
        supportsManualWhiteBalance = device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        supportsFocusPointOfInterest = device.isFocusPointOfInterestSupported
        supportsExposurePointOfInterest = device.isExposurePointOfInterestSupported
        supportsSmoothAutoFocus = device.isSmoothAutoFocusSupported
        supportsFocusRangeRestriction = device.isAutoFocusRangeRestrictionSupported

        minZoom = Double(device.minAvailableVideoZoomFactor)
        maxZoom = Double(min(device.maxAvailableVideoZoomFactor, 15))

        supportsFlash = device.hasFlash && output.supportedFlashModes.contains(.on)
        // Every ProRAW-capable iPhone also captures Bayer RAW, but the Bayer formats may be
        // missing from the list while ProRAW is enabled.
        supportsBayerRAW = output.availableRawPhotoPixelFormatTypes.contains { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
            || (output.isAppleProRAWSupported && output.isAppleProRAWEnabled)
        supportsProRAW = output.isAppleProRAWSupported
        supportsHEIF = output.availablePhotoCodecTypes.contains(.hevc)
        let buckets = format.supportedMaxPhotoDimensions.map {
            DeviceCapabilities.megapixelBucket(width: Int($0.width), height: Int($0.height))
        }
        photoMegapixels = Array(Set(buckets)).sorted()
        if photoMegapixels.isEmpty { photoMegapixels = [12] }
        maxQuality = QualityMode(output.maxPhotoQualityPrioritization)
        supportsResponsiveCapture = output.isResponsiveCaptureSupported
        supportsFastCapturePrioritization = output.isFastCapturePrioritizationSupported
        supportsCameraControl = supportsControls
        maxBracketCount = output.maxBracketedCapturePhotoCount
        supportsLivePhoto = output.isLivePhotoCaptureSupported
        depthActive = output.isDepthDataDeliveryEnabled
        supportsPortraitMatte = output.isPortraitEffectsMatteDeliveryEnabled
        semanticMatteCount = output.enabledSemanticSegmentationMatteTypes.count
    }
}

// MARK: - Conversions between app settings and AVFoundation types

extension QualityMode {
    init(_ prioritization: AVCapturePhotoOutput.QualityPrioritization) {
        switch prioritization {
        case .speed: self = .speed
        case .balanced: self = .balanced
        case .quality: self = .quality
        @unknown default: self = .balanced
        }
    }

    var avValue: AVCapturePhotoOutput.QualityPrioritization {
        switch self {
        case .speed: return .speed
        case .balanced: return .balanced
        case .quality: return .quality
        }
    }
}

extension FlashSetting {
    var avValue: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }
}

extension FocusRange {
    var avValue: AVCaptureDevice.AutoFocusRangeRestriction {
        switch self {
        case .none: return .none
        case .near: return .near
        case .far: return .far
        }
    }
}
