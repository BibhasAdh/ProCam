@preconcurrency import AVFoundation
import UIKit

/// Live values read back from the device about 15 times a second.
struct DeviceState: Sendable, Equatable {
    var iso: Float = 0
    var shutter: Double = 0
    /// Metering offset from the exposure target, in EV. In manual mode this is the light meter.
    var exposureOffset: Float = 0
    var evBias: Float = 0
    var lensPosition: Float = 0
    var kelvin: Float = 5500
    var tint: Float = 0
    var zoom: Double = 1
    var isAdjustingFocus = false
    var isAdjustingExposure = false
}

enum CameraControlChange: Sendable {
    case iso(Float)
    case evBias(Float)
    case shutter(Double)
    case lensPosition(Float)
    case kelvin(Float)
    /// Index into the lens list the engine reported.
    case lens(Int)
}

enum EngineEvent: Sendable {
    case willCapture
    case cameraControl(CameraControlChange)
    case whiteBalanceMeasured(kelvin: Float, tint: Float)
    case error(String)
}

enum CameraEngineError: LocalizedError {
    case noCameraAvailable, cannotAddInput, cannotAddOutput, notRunning, noImageData, captureRejected

    var errorDescription: String? {
        switch self {
        case .captureRejected: return "This camera rejected the capture settings. See Diagnostics for details."
        case .noCameraAvailable: return "No camera is available on this device."
        case .cannotAddInput: return "The camera could not be connected."
        case .cannotAddOutput: return "The photo output could not be configured."
        case .notRunning: return "The camera is not running."
        case .noImageData: return "The capture produced no image data."
        }
    }
}

/// Owns the AVCaptureSession. All session and device work runs on one serial queue;
/// every mutable property below is confined to that queue. Results go back to the
/// main actor through the handlers.
final class CameraEngine: NSObject, @unchecked Sendable {
    typealias StateHandler = @MainActor @Sendable (DeviceState) -> Void
    typealias CapabilitiesHandler = @MainActor @Sendable (DeviceCapabilities, [LensInfo]) -> Void
    typealias EventHandler = @MainActor @Sendable (EngineEvent) -> Void
    typealias CaptureCompletion = @MainActor @Sendable (Result<[CaptureOutput], Error>) -> Void

    let session = AVCaptureSession()

    private let queue = DispatchQueue(label: "com.procam.camera.session", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()

    private var input: AVCaptureDeviceInput?
    private var settings = CameraSettings()
    private var activeLens: Lens = .wide
    private var lenses: [LensInfo] = []
    private var isConfigured = false
    private var aeafLocked = false
    private var inFlight: [Int64: PhotoCaptureProcessor] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var lastState = DeviceState()
    private var priorityPending = false
    private var priorityCooldown = 0
    private var pendingTicks = 0
    private var smoothedOffset: Float?
    /// Device zoom factor that corresponds to 1× on the current lens (see LensCatalog.zoomBase).
    private var zoomBase: CGFloat = 1
    private var depthAvailable = false
    private let frameHub = FrameHub()
    private var frameConsumers: [any FrameConsumer] = []
    private var frameOutput: AVCaptureVideoDataOutput?
    /// Extra exposure bias from ProCam's own center-weighted or spot meter (auto exposure).
    private var meteringCompensation: Float = 0
    /// Latest computed meter reading, used by the priority loop instead of the system meter.
    private var externalMeter: (value: Float, measuredAt: Date)?
    private var lastAdjustmentLanded = Date.distantPast

    private var stateHandler: StateHandler?
    private var capabilitiesHandler: CapabilitiesHandler?
    private var eventHandler: EventHandler?

    private var device: AVCaptureDevice? { input?.device }

    // MARK: - Public API (callable from any thread)

    func setHandlers(state: @escaping StateHandler,
                     capabilities: @escaping CapabilitiesHandler,
                     event: @escaping EventHandler) {
        queue.async {
            self.stateHandler = state
            self.capabilitiesHandler = capabilities
            self.eventHandler = event
        }
    }

    func start(with settings: CameraSettings) {
        queue.async {
            self.settings = settings
            if !self.isConfigured { self.configureSession() }
            guard self.isConfigured else { return }
            if !self.session.isRunning {
                self.session.startRunning()
                Log.camera.info("Session started")
            }
            self.startPolling()
        }
    }

    func stop() {
        queue.async {
            self.stopPolling()
            if self.session.isRunning {
                self.session.stopRunning()
                Log.camera.info("Session stopped")
            }
        }
    }

    func restartAfterError() {
        queue.async {
            guard self.isConfigured, !self.session.isRunning else { return }
            self.session.startRunning()
            Log.camera.info("Session restarted after error")
        }
    }

    func apply(_ settings: CameraSettings, domains: Set<SettingsDomain>) {
        queue.async {
            self.settings = settings
            guard self.isConfigured else { return }
            if domains.contains(.lens) {
                self.switchLens()
                return
            }
            if domains.contains(.output) {
                self.session.beginConfiguration()
                self.configureOutput()
                self.session.commitConfiguration()
                self.reportCapabilities()
            }
            if domains.contains(.exposure) || domains.contains(.focus) {
                self.aeafLocked = false
            }
            guard let device = self.device else { return }
            self.withLockedDevice(device) { d in
                if domains.contains(.exposure) { self.applyExposure(d) }
                if domains.contains(.focus) { self.applyFocus(d) }
                if domains.contains(.whiteBalance) { self.applyWhiteBalance(d) }
                if domains.contains(.zoom) { self.applyZoom(d) }
            }
        }
    }

    /// Live preview analysis (framing assist, viewfinder assists, look preview). The video data
    /// output exists only while at least one consumer is set.
    func setFrameConsumers(_ consumers: [any FrameConsumer]) {
        queue.async {
            self.frameConsumers = consumers
            self.frameHub.setConsumers(consumers)
            guard self.isConfigured, consumers.isEmpty != (self.frameOutput == nil) else { return }
            self.session.beginConfiguration()
            self.updateFrameOutput()
            self.session.commitConfiguration()
        }
    }

    /// Frames per second reaching the analysis consumers, for Diagnostics.
    var analysisFrameRate: Double { frameHub.frameRate }

    /// Must be called inside begin/commitConfiguration. Frames arrive unrotated (sensor
    /// orientation) and unmirrored, the same space as metadata-output rects, so the analyzers'
    /// results map straight onto the preview layer.
    private func updateFrameOutput() {
        let problem = ObjCException.catching {
            if !self.frameConsumers.isEmpty {
                if self.frameOutput == nil {
                    let output = AVCaptureVideoDataOutput()
                    output.alwaysDiscardsLateVideoFrames = true
                    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                    guard self.session.canAddOutput(output) else {
                        Log.camera.error("Video data output can't be added to this session")
                        return
                    }
                    self.session.addOutput(output)
                    self.frameOutput = output
                }
                guard let output = self.frameOutput else { return }
                output.setSampleBufferDelegate(self.frameHub, queue: self.frameHub.queue)
                if let connection = output.connection(with: .video) {
                    if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
                    if connection.isVideoMirroringSupported {
                        connection.automaticallyAdjustsVideoMirroring = false
                        connection.isVideoMirrored = false
                    }
                }
            } else if let output = self.frameOutput {
                output.setSampleBufferDelegate(nil, queue: nil)
                self.session.removeOutput(output)
                self.frameOutput = nil
            }
        }
        if let problem {
            Log.camera.error("Video data output rejected: \(problem)")
            emit(.error("Live analysis isn't available right now"))
        }
    }

    /// Center-weighted or spot metering: extra bias on top of the user's EV in auto exposure.
    func setMeteringCompensation(_ value: Float) {
        queue.async {
            self.meteringCompensation = value
            guard self.settings.exposureMode == .auto, !self.aeafLocked, let device = self.device else { return }
            self.withLockedDevice(device) { d in
                let bias = ExposureMath.clamp(self.settings.evBias + value, d.minExposureTargetBias, d.maxExposureTargetBias)
                d.setExposureTargetBias(bias, completionHandler: nil)
            }
        }
    }

    /// A computed meter reading (EV from middle gray) for the priority loop. `nil` goes back
    /// to the system meter.
    func setExternalMeter(_ value: Float?, measuredAt: Date) {
        queue.async {
            self.externalMeter = value.map { (value: $0, measuredAt: measuredAt) }
        }
    }

    /// Locks focus at a lens position and calls back once the lens has arrived there.
    func lockFocus(at position: Float, completion: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            var started = false
            if let device = self.device, device.isLockingFocusWithCustomLensPositionSupported {
                self.withLockedDevice(device) { d in
                    d.setFocusModeLocked(lensPosition: ExposureMath.clamp(position, 0, 1)) { _ in
                        Task { @MainActor in completion() }
                    }
                    started = true
                }
            }
            if !started {
                Task { @MainActor in completion() }
            }
        }
    }

    /// `point` is in device coordinates (0…1, landscape-right), as the preview layer converts it.
    func focusAndMeter(at point: CGPoint) {
        queue.async {
            guard let device = self.device else { return }
            self.aeafLocked = false
            self.withLockedDevice(device) { d in
                if self.settings.focusMode != .manual, d.isFocusPointOfInterestSupported {
                    d.focusPointOfInterest = point
                    let mode: AVCaptureDevice.FocusMode = self.settings.focusMode == .continuous ? .continuousAutoFocus : .autoFocus
                    if d.isFocusModeSupported(mode) { d.focusMode = mode }
                }
                if self.settings.exposureMode != .manual, d.isExposurePointOfInterestSupported {
                    d.exposurePointOfInterest = point
                    if self.settings.exposureMode == .auto, d.isExposureModeSupported(.continuousAutoExposure) {
                        d.exposureMode = .continuousAutoExposure
                    }
                }
            }
        }
    }

    func setAEAFLock(_ locked: Bool) {
        queue.async {
            guard let device = self.device else { return }
            self.aeafLocked = locked
            self.withLockedDevice(device) { d in
                if locked {
                    if self.settings.exposureMode == .auto, d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
                    if self.settings.focusMode != .manual, d.isFocusModeSupported(.locked) { d.focusMode = .locked }
                } else {
                    self.applyExposure(d)
                    self.applyFocus(d)
                }
            }
        }
    }

    /// Locks white balance to a gray-world estimate of the current scene and reports the
    /// resulting Kelvin and tint, so the UI can switch to manual WB at those values.
    func measureGrayWorldWhiteBalance() {
        queue.async {
            guard let device = self.device, device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else { return }
            var measured: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues?
            self.withLockedDevice(device) { d in
                let gains = self.normalized(d.grayWorldDeviceWhiteBalanceGains, for: d)
                d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                measured = d.temperatureAndTintValues(for: gains)
            }
            if let measured {
                self.emit(.whiteBalanceMeasured(kelvin: measured.temperature, tint: measured.tint))
            }
        }
    }

    /// `settings` is the model's current state. Capture-only options (flash, drive mode,
    /// bracket) have no device domain and reach the engine only through here.
    func capture(settings: CameraSettings, overrides: CaptureOverrides = .none, rotationAngle: CGFloat,
                 metadata: CaptureMetadata, completion: @escaping CaptureCompletion) {
        queue.async {
            self.settings = settings
            let shot = overrides.applied(to: settings)
            guard self.isConfigured, self.session.isRunning, let device = self.device else {
                Task { @MainActor in completion(.failure(CameraEngineError.notRunning)) }
                return
            }
            if let connection = self.photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(rotationAngle) {
                connection.videoRotationAngle = rotationAngle
            }

            // AVFoundation raises an exception (normally fatal) for setting combinations a given
            // phone doesn't accept. Each attempt is guarded, and a rejected request is retried
            // with fewer extras, so a bad combination costs features, not the app.
            let request = self.makeRequest(for: device, settings: shot)
            var minimal = request.simplified()
            minimal.bracket = .none
            minimal.dimensions = self.dimensions(megapixels: 12, for: device)
            minimal.label = "minimal 12 MP"
            for attempt in [request, request.simplified(), minimal] {
                if self.startCapture(attempt, settings: shot, device: device, metadata: metadata, completion: completion) { return }
            }
            Task { @MainActor in completion(.failure(CameraEngineError.captureRejected)) }
        }
    }

    private func makeRequest(for device: AVCaptureDevice, settings: CameraSettings) -> CaptureRequest {
        let caps = makeCapabilities(for: device)
        let bracketing = settings.driveMode == .bracket && caps.maxBracketCount >= 2
        let format = bracketing ? caps.bracketFormat(for: settings.photoFormat) : caps.effectiveFormat(for: settings.photoFormat)
        var request = CaptureRequest(format: format)
        request.dimensions = sensorCropDimensions(for: device)

        if bracketing {
            let count = min(settings.bracketCount, caps.maxBracketCount)
            let biases = ExposureMath.bracketBiases(count: count, step: settings.bracketStep)
            if settings.exposureMode == .auto {
                let base = settings.evBias + meteringCompensation
                request.bracket = .autoBiases(biases.map {
                    ExposureMath.clamp(base + $0, device.minExposureTargetBias, device.maxExposureTargetBias)
                })
            } else {
                let deviceFormat = device.activeFormat
                request.bracket = .manual(ExposureMath.manualBracket(
                    baseSeconds: device.exposureDuration.seconds,
                    baseISO: device.iso,
                    biases: biases,
                    shutterRange: deviceFormat.minExposureDuration.seconds...deviceFormat.maxExposureDuration.seconds,
                    isoRange: deviceFormat.minISO...deviceFormat.maxISO))
            }
        } else if settings.livePhoto, caps.allowsLivePhoto(with: format), photoOutput.isLivePhotoCaptureEnabled {
            request.livePhotoMovieURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("live-\(UUID().uuidString).mov")
        }
        request.depth = settings.depthCapture && photoOutput.isDepthDataDeliveryEnabled && format.rawKind == .none
        return request
    }

    /// Starts one capture attempt. Returns false if AVFoundation rejected the settings.
    private func startCapture(_ request: CaptureRequest, settings shot: CameraSettings, device: AVCaptureDevice,
                              metadata: CaptureMetadata, completion: @escaping CaptureCompletion) -> Bool {
        let events = eventHandler
        let zoom = Double(device.videoZoomFactor / zoomBase)
        var settingsID: Int64?
        let description = describe(request, device: device)
        // Logged (and flushed to disk) before capturing, so a crash still leaves a trace.
        Log.capture.info("Capture attempt: \(description)")

        let problem = ObjCException.catching {
            let photoSettings = PhotoSettingsFactory.make(settings: shot, request: request, output: self.photoOutput)
            let id = photoSettings.uniqueID
            settingsID = id
            let processor = PhotoCaptureProcessor(
                format: request.format,
                zoom: zoom,
                metadata: metadata,
                willCapture: {
                    if let events { Task { @MainActor in events(.willCapture) } }
                },
                completion: { [weak self] result in
                    if let self { self.queue.async { self.inFlight[id] = nil } }
                    Task { @MainActor in completion(result) }
                }
            )
            self.inFlight[id] = processor
            self.photoOutput.capturePhoto(with: photoSettings, delegate: processor)
        }
        if let problem {
            if let settingsID { inFlight[settingsID] = nil }
            Log.capture.error("Capture '\(request.label)' rejected: \(problem)")
            return false
        }
        return true
    }

    private func describe(_ request: CaptureRequest, device: AVCaptureDevice) -> String {
        var parts = [request.label, request.format.label,
                     "ISO \(Int(device.iso))", ExposureMath.formatShutter(device.exposureDuration.seconds),
                     String(format: "zoom %.2f", device.videoZoomFactor)]
        if let dimensions = request.dimensions { parts.append("\(dimensions.width)×\(dimensions.height)") }
        switch request.bracket {
        case .none: break
        case .autoBiases(let biases): parts.append("AEB \(biases.map { ExposureMath.formatEV($0) }.joined(separator: ","))")
        case .manual(let frames): parts.append("manual bracket ×\(frames.count)")
        }
        if request.livePhotoMovieURL != nil { parts.append("live") }
        if request.depth { parts.append("depth") }
        return parts.joined(separator: " · ")
    }

    /// At the wide lens's native 2× crop, ask for the 12 MP crop read straight off the 48 MP
    /// sensor, rather than a 48 MP image upscaled from the crop.
    private func sensorCropDimensions(for device: AVCaptureDevice) -> CMVideoDimensions? {
        let zoom = device.videoZoomFactor
        guard zoomBase == 1, device.deviceType == .builtInWideAngleCamera,
              zoom >= LensCatalog.sensorCropZoom - 0.01, zoom <= LensCatalog.sensorCropZoom + 0.3,
              LensCatalog.isNativeCropZoom(LensCatalog.sensorCropZoom, in: device.activeFormat) else { return nil }
        return dimensions(megapixels: 12, for: device)
    }

    /// The largest supported size in a megapixel class that the output allows.
    private func dimensions(megapixels: Int, for device: AVCaptureDevice) -> CMVideoDimensions? {
        let limit = photoOutput.maxPhotoDimensions
        let candidates = device.activeFormat.supportedMaxPhotoDimensions.filter {
            DeviceCapabilities.megapixelBucket(width: Int($0.width), height: Int($0.height)) == megapixels
                && $0.width <= limit.width && $0.height <= limit.height
        }
        return candidates.max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
    }

    // MARK: - Session configuration

    private func configureSession() {
        lenses = LensCatalog.discover()
        let (lens, resolved) = resolveDevice(for: settings.lens)
        guard let camera = resolved else {
            Log.camera.error("No camera available")
            emit(.error(CameraEngineError.noCameraAvailable.localizedDescription))
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .photo
        do {
            let newInput = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(newInput) else { throw CameraEngineError.cannotAddInput }
            session.addInput(newInput)
            input = newInput
            activeLens = lens
            deviceDidChange(camera)
            guard session.canAddOutput(photoOutput) else { throw CameraEngineError.cannotAddOutput }
            session.addOutput(photoOutput)
        } catch {
            session.commitConfiguration()
            Log.camera.error("Session configuration failed: \(error.localizedDescription)")
            emit(.error(error.localizedDescription))
            return
        }
        configureOutput()
        updateFrameOutput()
        installCameraControls(for: camera)
        session.commitConfiguration()

        isConfigured = true
        Log.camera.info("Configured \(camera.localizedName) (\(lens.rawValue))")
        applyAllDeviceSettings()
        reportCapabilities()
    }

    private func resolveDevice(for lens: Lens) -> (Lens, AVCaptureDevice?) {
        if let camera = LensCatalog.device(for: lens, depth: settings.depthCapture) { return (lens, camera) }
        return (.wide, LensCatalog.device(for: .wide, depth: settings.depthCapture))
    }

    private func deviceDidChange(_ camera: AVCaptureDevice) {
        zoomBase = LensCatalog.zoomBase(for: camera)
        depthAvailable = LensCatalog.depthDevice(for: activeLens) != nil
    }

    private func switchLens() {
        let (lens, resolved) = resolveDevice(for: settings.lens)
        guard let camera = resolved else { return }
        if camera.uniqueID == device?.uniqueID {
            activeLens = lens
            reportCapabilities()
            return
        }

        session.beginConfiguration()
        let oldInput = input
        if let oldInput { session.removeInput(oldInput) }
        do {
            let newInput = try AVCaptureDeviceInput(device: camera)
            guard session.canAddInput(newInput) else { throw CameraEngineError.cannotAddInput }
            session.addInput(newInput)
            input = newInput
            activeLens = lens
            deviceDidChange(camera)
        } catch {
            if let oldInput, session.canAddInput(oldInput) { session.addInput(oldInput) }
            Log.camera.error("Lens switch failed: \(error.localizedDescription)")
            emit(.error(error.localizedDescription))
        }
        configureOutput()
        updateFrameOutput()
        if let current = device { installCameraControls(for: current) }
        session.commitConfiguration()

        aeafLocked = false
        Log.camera.info("Switched to \(camera.localizedName)")
        applyAllDeviceSettings()
        reportCapabilities()
    }

    /// Must be called inside begin/commitConfiguration.
    private func configureOutput() {
        guard let camera = device else { return }
        let format = makeCapabilities(for: camera).effectiveFormat(for: settings.photoFormat)
        if let problem = ObjCException.catching({ self.applyOutputConfiguration(camera: camera, format: format) }) {
            Log.camera.error("Output configuration rejected: \(problem)")
            emit(.error("Some capture options aren't supported on this camera"))
        }
    }

    private func applyOutputConfiguration(camera: AVCaptureDevice, format: PhotoFormat) {
        photoOutput.maxPhotoQualityPrioritization = .quality
        // Live Photo can't be combined with RAW or ProRAW. Turn it off before ProRAW changes.
        let wantsLivePhoto = settings.livePhoto && format.rawKind == .none
        if !wantsLivePhoto, photoOutput.isLivePhotoCaptureEnabled {
            photoOutput.isLivePhotoCaptureEnabled = false
        }
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = format.rawKind == .proRaw
        }
        if photoOutput.isResponsiveCaptureSupported {
            photoOutput.isResponsiveCaptureEnabled = settings.responsiveCapture
        }
        if photoOutput.isFastCapturePrioritizationSupported {
            photoOutput.isFastCapturePrioritizationEnabled = settings.fastCapturePrioritization && photoOutput.isResponsiveCaptureEnabled
        }
        let dimensions = camera.activeFormat.supportedMaxPhotoDimensions
        let sizes = dimensions.map { (width: Int($0.width), height: Int($0.height)) }
        if let index = DeviceCapabilities.bestDimensionIndex(forMegapixels: settings.megapixels, in: sizes) {
            photoOutput.maxPhotoDimensions = dimensions[index]
        }

        // Turned on last: ProRAW must already be off, or Live Photo isn't supported.
        if wantsLivePhoto, photoOutput.isLivePhotoCaptureSupported {
            photoOutput.isLivePhotoCaptureEnabled = true
        }

        // Depth must be on before mattes can be enabled, and mattes off before depth is disabled.
        let wantsDepth = settings.depthCapture && photoOutput.isDepthDataDeliverySupported
        if wantsDepth {
            photoOutput.isDepthDataDeliveryEnabled = true
            if photoOutput.isPortraitEffectsMatteDeliverySupported {
                photoOutput.isPortraitEffectsMatteDeliveryEnabled = true
            }
            photoOutput.enabledSemanticSegmentationMatteTypes = photoOutput.availableSemanticSegmentationMatteTypes
        } else {
            photoOutput.enabledSemanticSegmentationMatteTypes = []
            if photoOutput.isPortraitEffectsMatteDeliverySupported {
                photoOutput.isPortraitEffectsMatteDeliveryEnabled = false
            }
            if photoOutput.isDepthDataDeliverySupported {
                photoOutput.isDepthDataDeliveryEnabled = false
            }
        }
    }

    /// Camera Control button (iPhone 16 and later): system zoom slider plus custom EV and ISO sliders.
    private func installCameraControls(for camera: AVCaptureDevice) {
        if let problem = ObjCException.catching({ self.installCameraControlsUnchecked(for: camera) }) {
            Log.camera.error("Camera Control setup rejected: \(problem)")
        }
    }

    private func installCameraControlsUnchecked(for camera: AVCaptureDevice) {
        guard session.supportsControls else { return }
        session.setControlsDelegate(self, queue: queue)
        for control in session.controls { session.removeControl(control) }

        let zoom = AVCaptureSystemZoomSlider(device: camera)
        if session.canAddControl(zoom) { session.addControl(zoom) }

        let handler = eventHandler
        let bias = AVCaptureSlider("Exposure", symbolName: "plusminus.circle", in: -3...3, step: 1.0 / 3.0)
        bias.value = ExposureMath.clamp(settings.evBias, -3, 3)
        bias.setActionQueue(queue) { value in
            guard let handler else { return }
            Task { @MainActor in handler(.cameraControl(.evBias(value))) }
        }
        if session.canAddControl(bias) { session.addControl(bias) }

        if camera.isExposureModeSupported(.custom) {
            let stops = ExposureMath.isoStops(min: camera.activeFormat.minISO, max: camera.activeFormat.maxISO)
            let iso = AVCaptureSlider("ISO", symbolName: "camera.aperture", values: stops)
            iso.value = stops[ExposureMath.nearestIndex(of: settings.iso, in: stops, logarithmic: true)]
            iso.setActionQueue(queue) { value in
                guard let handler else { return }
                Task { @MainActor in handler(.cameraControl(.iso(value))) }
            }
            if session.canAddControl(iso) { session.addControl(iso) }

            // Shutter speeds read as fractions, so they're a picker rather than a slider.
            let shutterStops = ExposureMath.shutterStops(min: camera.activeFormat.minExposureDuration.seconds,
                                                         max: camera.activeFormat.maxExposureDuration.seconds)
            let shutter = AVCaptureIndexPicker("Shutter", symbolName: "timer",
                                               localizedIndexTitles: shutterStops.map { ExposureMath.formatShutter($0) })
            shutter.selectedIndex = ExposureMath.nearestIndex(of: settings.shutter, in: shutterStops, logarithmic: true)
            shutter.setActionQueue(queue) { index in
                guard let handler, shutterStops.indices.contains(index) else { return }
                let seconds = shutterStops[index]
                Task { @MainActor in handler(.cameraControl(.shutter(seconds))) }
            }
            if session.canAddControl(shutter) { session.addControl(shutter) }
        }

        if camera.isLockingFocusWithCustomLensPositionSupported {
            let focus = AVCaptureSlider("Focus", symbolName: "scope", in: 0...1, step: 0.01)
            focus.value = ExposureMath.clamp(settings.lensPosition, 0, 1)
            focus.setActionQueue(queue) { value in
                guard let handler else { return }
                Task { @MainActor in handler(.cameraControl(.lensPosition(value))) }
            }
            if session.canAddControl(focus) { session.addControl(focus) }
        }

        if camera.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
            let whiteBalance = AVCaptureSlider("White Balance", symbolName: "thermometer.medium", in: 2000...10000, step: 100)
            whiteBalance.localizedValueFormat = "%.0fK"
            whiteBalance.value = ExposureMath.clamp(settings.kelvin, 2000, 10000)
            whiteBalance.setActionQueue(queue) { value in
                guard let handler else { return }
                Task { @MainActor in handler(.cameraControl(.kelvin(value))) }
            }
            if session.canAddControl(whiteBalance) { session.addControl(whiteBalance) }
        }

        if lenses.count > 1, camera.position == .back {
            let titles = lenses.map { $0.label + "×" }
            let lensPicker = AVCaptureIndexPicker("Lens", symbolName: "camera.aperture", localizedIndexTitles: titles)
            let zoom = Double(camera.videoZoomFactor / zoomBase)
            let current = lenses.indices.last { lenses[$0].lens == activeLens && lenses[$0].zoom <= zoom + 0.01 }
            lensPicker.selectedIndex = current ?? 0
            lensPicker.setActionQueue(queue) { index in
                guard let handler else { return }
                Task { @MainActor in handler(.cameraControl(.lens(index))) }
            }
            if session.canAddControl(lensPicker) { session.addControl(lensPicker) }
        }
        Log.camera.info("Camera Control: \(session.controls.count) of \(session.maxControlsCount) controls")
    }

    // MARK: - Device settings

    private func withLockedDevice(_ device: AVCaptureDevice, _ body: (AVCaptureDevice) -> Void) {
        do {
            try device.lockForConfiguration()
        } catch {
            Log.camera.error("lockForConfiguration failed: \(error.localizedDescription)")
            return
        }
        if let problem = ObjCException.catching({ body(device) }) {
            Log.camera.error("Device configuration rejected: \(problem)")
        }
        device.unlockForConfiguration()
    }

    private func applyAllDeviceSettings() {
        guard let camera = device else { return }
        withLockedDevice(camera) { d in
            applyExposure(d)
            applyFocus(d)
            applyWhiteBalance(d)
            applyZoom(d)
        }
    }

    private func applyExposure(_ d: AVCaptureDevice) {
        let format = d.activeFormat
        let minDuration = format.minExposureDuration.seconds
        let maxDuration = format.maxExposureDuration.seconds

        if settings.exposureMode == .auto || !d.isExposureModeSupported(.custom) {
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            let bias = settings.evBias + (settings.metering == .matrix ? 0 : meteringCompensation)
            d.setExposureTargetBias(ExposureMath.clamp(bias, d.minExposureTargetBias, d.maxExposureTargetBias),
                                    completionHandler: nil)
            if let slowest = settings.autoSlowestShutter {
                let seconds = ExposureMath.clamp(slowest, minDuration, maxDuration)
                d.activeMaxExposureDuration = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
            } else {
                d.activeMaxExposureDuration = .invalid
            }
            return
        }

        // Priority and manual modes use custom exposure. Bias stays at zero; the priority
        // loop applies the user's bias itself (see runPriorityLoop).
        d.setExposureTargetBias(0, completionHandler: nil)

        // When the user sets one value, give the free value whatever keeps total exposure
        // unchanged, in the same step. Brightness then stays put, instead of jumping and
        // letting the loop crawl back.
        let currentSeconds = d.exposureDuration.seconds
        let currentISO = d.iso
        var seconds = ExposureMath.clamp(settings.shutter, minDuration, maxDuration)
        var iso = ExposureMath.clamp(settings.iso, format.minISO, format.maxISO)
        switch settings.exposureMode {
        case .shutterPriority:
            iso = ExposureMath.clamp(ExposureMath.equivalentISO(currentISO: currentISO, currentSeconds: currentSeconds, newSeconds: seconds),
                                     format.minISO, format.maxISO)
        case .isoPriority:
            seconds = ExposureMath.clamp(ExposureMath.equivalentShutter(currentSeconds: currentSeconds, currentISO: currentISO, newISO: iso),
                                         minDuration, maxDuration)
        case .manual, .auto:
            break
        }
        beginPriorityAdjustment()
        d.setExposureModeCustom(duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000),
                                iso: iso,
                                completionHandler: priorityCompletion())
    }

    private func applyFocus(_ d: AVCaptureDevice) {
        switch settings.focusMode {
        case .continuous:
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        case .single:
            if d.isFocusModeSupported(.autoFocus) { d.focusMode = .autoFocus }
        case .manual:
            if d.isLockingFocusWithCustomLensPositionSupported {
                d.setFocusModeLocked(lensPosition: ExposureMath.clamp(settings.lensPosition, 0, 1), completionHandler: nil)
            }
        }
        if d.isSmoothAutoFocusSupported { d.isSmoothAutoFocusEnabled = settings.smoothAutoFocus }
        if d.isAutoFocusRangeRestrictionSupported { d.autoFocusRangeRestriction = settings.focusRange.avValue }
    }

    private func applyWhiteBalance(_ d: AVCaptureDevice) {
        switch settings.wbMode {
        case .auto:
            if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }
        case .locked:
            if d.isWhiteBalanceModeSupported(.locked) { d.whiteBalanceMode = .locked }
        case .manual:
            guard d.isLockingWhiteBalanceWithCustomDeviceGainsSupported else { return }
            let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: settings.kelvin, tint: settings.tint)
            let gains = normalized(d.deviceWhiteBalanceGains(for: values), for: d)
            d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        }
    }

    private func applyZoom(_ d: AVCaptureDevice) {
        let upper = min(d.maxAvailableVideoZoomFactor, 15 * zoomBase)
        d.videoZoomFactor = ExposureMath.clamp(CGFloat(settings.zoom) * zoomBase, d.minAvailableVideoZoomFactor, upper)
    }

    private func normalized(_ gains: AVCaptureDevice.WhiteBalanceGains, for d: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceGains {
        var g = gains
        let maxGain = d.maxWhiteBalanceGain
        g.redGain = ExposureMath.clamp(g.redGain, 1, maxGain)
        g.greenGain = ExposureMath.clamp(g.greenGain, 1, maxGain)
        g.blueGain = ExposureMath.clamp(g.blueGain, 1, maxGain)
        return g
    }

    // MARK: - Polling and priority modes

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(66))
        timer.setEventHandler { [weak self] in self?.pollTick() }
        timer.resume()
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    private func pollTick() {
        guard let d = device else { return }
        runPriorityLoop(d)

        let wb = d.temperatureAndTintValues(for: d.deviceWhiteBalanceGains)
        let offset = d.exposureTargetOffset
        var state = DeviceState()
        state.iso = d.iso.rounded()
        state.shutter = d.exposureDuration.seconds
        state.exposureOffset = offset.isFinite ? (offset * 20).rounded() / 20 : 0
        state.evBias = d.exposureTargetBias
        state.lensPosition = (d.lensPosition * 100).rounded() / 100
        state.kelvin = wb.temperature.isFinite ? (wb.temperature / 50).rounded() * 50 : 0
        state.tint = wb.tint.isFinite ? wb.tint.rounded() : 0
        state.zoom = (Double(d.videoZoomFactor / zoomBase) * 100).rounded() / 100
        state.isAdjustingFocus = d.isAdjustingFocus
        state.isAdjustingExposure = d.isAdjustingExposure

        guard state != lastState else { return }
        lastState = state
        if let handler = stateHandler {
            Task { @MainActor in handler(state) }
        }
    }

    /// Shutter priority and ISO priority. iOS has no such modes, so the device runs in custom
    /// exposure and this loop adjusts the free parameter until the metered offset matches the
    /// user's EV bias.
    ///
    /// To avoid flicker, it smooths the meter reading, ignores errors under 1/6 EV, applies
    /// half of each correction, and waits for one change to land on the sensor (and the meter
    /// to catch up) before making the next.
    private func runPriorityLoop(_ d: AVCaptureDevice) {
        let mode = settings.exposureMode
        guard mode == .shutterPriority || mode == .isoPriority, !aeafLocked, d.exposureMode == .custom else {
            smoothedOffset = nil
            return
        }
        if priorityPending {
            // Watchdog: if a completion handler never fires, resume after about a second.
            pendingTicks += 1
            if pendingTicks < 15 { return }
            priorityPending = false
        }
        if d.isAdjustingExposure { return }
        if priorityCooldown > 0 {
            priorityCooldown -= 1
            return
        }
        // ProCam's own meter when center-weighted or spot is on. Each reading is used once, and
        // only if it was measured after the last change reached the sensor.
        let raw: Float
        if settings.metering != .matrix {
            guard let meter = externalMeter, meter.measuredAt > lastAdjustmentLanded.addingTimeInterval(0.05) else { return }
            externalMeter = nil
            raw = meter.value
        } else {
            raw = d.exposureTargetOffset
        }
        guard raw.isFinite else { return }
        let offset = smoothedOffset.map { $0 * 0.6 + raw * 0.4 } ?? raw
        smoothedOffset = offset
        guard let stops = ExposureMath.priorityCorrection(offset: offset, bias: settings.evBias,
                                                          deadband: 1.0 / 6, damping: 0.5) else { return }

        let format = d.activeFormat
        let factor = pow(2, Double(stops))
        withLockedDevice(d) { d in
            if mode == .shutterPriority {
                let iso = ExposureMath.clamp(Float(Double(d.iso) * factor), format.minISO, format.maxISO)
                guard abs(iso - d.iso) / max(d.iso, 1) > 0.01 else { return }
                beginPriorityAdjustment()
                d.setExposureModeCustom(duration: AVCaptureDevice.currentExposureDuration, iso: iso,
                                        completionHandler: priorityCompletion())
            } else {
                let current = d.exposureDuration.seconds
                let seconds = ExposureMath.clamp(current * factor,
                                                 format.minExposureDuration.seconds,
                                                 format.maxExposureDuration.seconds)
                guard abs(seconds - current) / max(current, 1e-6) > 0.01 else { return }
                beginPriorityAdjustment()
                d.setExposureModeCustom(duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000),
                                        iso: AVCaptureDevice.currentISO,
                                        completionHandler: priorityCompletion())
            }
        }
    }

    private func beginPriorityAdjustment() {
        priorityPending = true
        pendingTicks = 0
        smoothedOffset = nil
    }

    /// Called once the new exposure is on frames coming off the sensor. Waits two more
    /// polls (~130 ms) so the meter reflects the new exposure before the next correction.
    private func priorityCompletion() -> @Sendable (CMTime) -> Void {
        { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.priorityPending = false
                self.priorityCooldown = 2
                self.lastAdjustmentLanded = Date()
            }
        }
    }

    // MARK: - Reporting

    private func makeCapabilities(for camera: AVCaptureDevice) -> DeviceCapabilities {
        var caps = DeviceCapabilities(device: camera, output: photoOutput, supportsControls: session.supportsControls)
        caps.activeLens = activeLens
        caps.lensFactor = lenses.first { $0.lens == activeLens && !$0.isSensorCrop }?.factor ?? 1
        caps.minZoom /= Double(zoomBase)
        caps.maxZoom = min(caps.maxZoom, 15 * Double(zoomBase)) / Double(zoomBase)
        caps.supportsDepthCapture = depthAvailable
        return caps
    }

    private func reportCapabilities() {
        guard let camera = device, let handler = capabilitiesHandler else { return }
        let caps = makeCapabilities(for: camera)
        let lenses = self.lenses
        Task { @MainActor in handler(caps, lenses) }
    }

    private func emit(_ event: EngineEvent) {
        guard let handler = eventHandler else { return }
        Task { @MainActor in handler(event) }
    }
}

// MARK: - Camera Control

extension CameraEngine: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        Log.camera.info("Camera Control active")
    }

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}

    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}

    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        Log.camera.info("Camera Control inactive")
    }
}
