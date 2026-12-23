@preconcurrency import AVFoundation
import Observation
import SwiftUI
import UIKit

enum ControlKind: String, CaseIterable, Identifiable, Sendable {
    case iso, shutter, ev, whiteBalance, focus

    var id: String { rawValue }
}

struct FocusIndicator: Equatable {
    let id = UUID()
    let point: CGPoint
}

/// What the viewfinder draws for Framing Assist. Rects are in preview-layer coordinates.
struct FramingOverlay: Equatable {
    var crop: CGRect
    var subject: CGRect?
    var message: String
    var symbol: String
    /// Relative zoom that the suggestion needs once it's centred.
    var zoomFactor: Double
    var canApply: Bool
    var looksGood: Bool
    var scoreText: String?
    /// On-screen rotation of the detected horizon line (SwiftUI degrees, clockwise).
    var horizonScreenDegrees: Double?
    var horizonText: String?
    /// The subject was picked by a tap and is tracked.
    var subjectPinned = false
}

/// Battery, storage and heat, for the info HUD and warnings.
struct SystemStatus: Equatable {
    var battery: Float?
    var freeBytes: Int64?
    var thermal: ProcessInfo.ThermalState = .nominal

    var isHot: Bool { thermal == .serious || thermal == .critical }
    var isLowStorage: Bool { (freeBytes ?? .max) < 1_000_000_000 }
    var isLowBattery: Bool { (battery ?? 1) < 0.1 }

    var thermalLabel: String {
        switch thermal {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

/// UI state for the camera screen. It sends setting changes to the CameraEngine and
/// receives live device state back.
@MainActor
@Observable
final class CameraModel {
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    static let maxRecentCaptures = 10
    static let maxStackFrames = 400

    // MARK: Observed state

    private var storage: CameraSettings
    private(set) var deviceState = DeviceState()
    private(set) var capabilities = DeviceCapabilities()
    private(set) var lenses: [LensInfo] = []
    private(set) var presets: [Int: CameraSettings]
    private(set) var presetNames: [Int: String]
    private(set) var cameraAuthorization: AVAuthorizationStatus

    var selectedControl: ControlKind? {
        didSet { if selectedControl != oldValue { updateAnalysis() } }
    }
    var showSettings = false
    var showReview = false

    private(set) var lastThumbnail: UIImage?
    /// Shots from this session, newest first, for the in-app viewer.
    private(set) var recentCaptures: [ReviewItem] = []
    private(set) var processingCount = 0
    private(set) var captureInFlight = 0
    private(set) var shutterBlink = 0
    private(set) var countdown: Int?
    private(set) var aeafLocked = false
    private(set) var focusIndicator: FocusIndicator?
    private(set) var statusMessage: String?
    private(set) var interruptionMessage: String?
    private(set) var iconRotation: Angle = .zero
    private(set) var framingAssist = false
    private(set) var framing: FramingOverlay?

    /// Latest peaking / zebra / false-colour overlay, histogram, waveform and loupe image.
    private(set) var assistFrame: AssistFrame?
    /// ProCam's own meter (center-weighted or spot), EV from middle gray.
    private(set) var meterReading: Float?
    /// Metering spot and loupe centre, normalized viewfinder coordinates.
    private(set) var spotPoint = CGPoint(x: 0.5, y: 0.5)
    /// A burst, time-lapse, focus bracket or long exposure is running.
    private(set) var sequenceActive = false
    private(set) var sequenceStatus: String?
    private(set) var system = SystemStatus()
    /// Bumped when looks are imported or deleted, so lists refresh.
    private(set) var lookListVersion = 0

    let engine = CameraEngine()
    let level = LevelMonitor()
    let lutRenderer = LUTPreviewRenderer()

    /// Geotag, artist and copyright. Not part of presets.
    var profile: CaptureProfile {
        didSet {
            guard profile != oldValue else { return }
            profile.save()
            if profile.geotag != oldValue.geotag { updateLocationUpdates() }
        }
    }

    // MARK: Non-observed plumbing

    private let store: SettingsStore
    @ObservationIgnored private let location = LocationProvider()
    @ObservationIgnored private let framingAnalyzer = FramingAnalyzer()
    @ObservationIgnored private let assistAnalyzer = AssistAnalyzer()
    @ObservationIgnored private var activeConsumerIDs: Set<ObjectIdentifier> = []
    @ObservationIgnored private var smoothedFramingCrop: CGRect?
    /// Upright point that focus last followed the tracked subject to.
    @ObservationIgnored private var followedFocusPoint: CGPoint?
    @ObservationIgnored private weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var lastBackLens: Lens = .wide
    @ObservationIgnored private var started = false
    @ObservationIgnored private var pinchStartZoom: Double?
    @ObservationIgnored private var evDragStart: Float?
    @ObservationIgnored private var lastLocalZoomChange = Date.distantPast
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var focusIndicatorTask: Task<Void, Never>?
    @ObservationIgnored private var sequenceTask: Task<Void, Never>?
    @ObservationIgnored private var systemTask: Task<Void, Never>?
    @ObservationIgnored private var meteringCompensation: Float = 0
    @ObservationIgnored private var lastCompensationChange = Date.distantPast

    /// The single entry point for setting changes. Changes are persisted and the affected
    /// domains are re-applied to the device. Views bind to this with `$model.settings.x`.
    var settings: CameraSettings {
        get { storage }
        set {
            let old = storage
            guard newValue != old else { return }
            storage = newValue
            store.saveCurrent(newValue)
            let domains = newValue.changedDomains(from: old)
            if domains.contains(.zoom) || domains.contains(.lens) {
                lastLocalZoomChange = Date()
                smoothedFramingCrop = nil
                if framingAssist {
                    // A new lens frames a different scene; a zoom just rescales the subject.
                    if domains.contains(.lens) {
                        framingAnalyzer.unpinSubject()
                    } else if old.zoom > 0 {
                        framingAnalyzer.zoomChanged(by: newValue.zoom / old.zoom)
                    }
                }
            }
            if aeafLocked && !domains.isDisjoint(with: [.exposure, .focus, .lens]) { aeafLocked = false }
            if newValue.metering != old.metering || newValue.exposureMode != old.exposureMode || domains.contains(.lens) {
                resetMeteringCompensation()
            }
            if !domains.isEmpty { engine.apply(newValue, domains: domains) }
            updateAnalysis()
        }
    }

    init() {
        let store = SettingsStore()
        let loaded = store.loadCurrent()
        self.store = store
        self.storage = loaded
        self.presets = store.loadPresets()
        self.presetNames = store.loadPresetNames()
        self.profile = CaptureProfile.load()
        self.cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
        self.lastBackLens = loaded.lens.isFront ? .wide : loaded.lens
        CapturePipeline.clearReviewCache()
        connectEngine()
        framingAnalyzer.setHandler { [weak self] result in self?.receive(framing: result) }
        assistAnalyzer.setHandler { [weak self] frame in self?.receive(assist: frame) }
        updateAnalysis()
    }

    func update(_ change: (inout CameraSettings) -> Void) {
        var copy = storage
        change(&copy)
        settings = copy
    }

    // MARK: - Lifecycle

    func prepare() async {
        guard !Self.isRunningTests, !started else { return }
        if cameraAuthorization == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
        }
        guard cameraAuthorization == .authorized else { return }
        started = true
        installObservers()
        level.start()
        engine.start(with: storage)
        updateLocationUpdates()
        startSystemMonitor()
        importLockedCaptures()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        guard started else { return }
        switch phase {
        case .active:
            engine.start(with: storage)
            level.start()
            updateLocationUpdates()
            refreshSystemStatus()
            importLockedCaptures()
        case .background:
            if sequenceActive { stopSequence() }
            engine.stop()
            level.stop()
            location.stop()
        default:
            break
        }
    }

    private func updateLocationUpdates() {
        if profile.geotag && started {
            location.start()
        } else {
            location.stop()
        }
    }

    func attach(previewLayer layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        updateRotationCoordinator()
    }

    private func importLockedCaptures() {
        Task { [weak self] in
            let count = await LockedCaptureImporter.importPending()
            if count > 0 {
                self?.showStatus("Imported \(count) Lock Screen photo\(count == 1 ? "" : "s")")
            }
        }
    }

    // MARK: - Engine callbacks

    private func connectEngine() {
        engine.setHandlers(
            state: { [weak self] state in self?.receive(state: state) },
            capabilities: { [weak self] caps, lenses in self?.receive(capabilities: caps, lenses: lenses) },
            event: { [weak self] event in self?.receive(event: event) }
        )
    }

    private func receive(state: DeviceState) {
        deviceState = state
        // Adopt zoom changes made with the Camera Control button. Skip this while the user is
        // pinching or just changed zoom, or the poll would fight their gesture.
        let recentlyChanged = Date().timeIntervalSince(lastLocalZoomChange) < 0.6
        if pinchStartZoom == nil, !recentlyChanged, abs(state.zoom - storage.zoom) > 0.02 {
            storage.zoom = state.zoom
        }
    }

    private func receive(capabilities caps: DeviceCapabilities, lenses: [LensInfo]) {
        capabilities = caps
        self.lenses = lenses
        if caps.activeLens != storage.lens {
            storage.lens = caps.activeLens
            store.saveCurrent(storage)
        }
        updateRotationCoordinator()
    }

    private func receive(event: EngineEvent) {
        switch event {
        case .willCapture:
            shutterBlink += 1
        case .cameraControl(.iso(let value)):
            update { $0.isoAuto = false; $0.iso = value }
        case .cameraControl(.evBias(let value)):
            update { $0.evBias = value }
        case .cameraControl(.shutter(let seconds)):
            setShutter(seconds)
        case .cameraControl(.lensPosition(let position)):
            setLensPosition(position)
        case .cameraControl(.kelvin(let kelvin)):
            setKelvin(kelvin)
        case .cameraControl(.lens(let index)):
            if lenses.indices.contains(index) { selectLens(lenses[index]) }
        case .whiteBalanceMeasured(let kelvin, let tint):
            update {
                $0.wbMode = .manual
                $0.kelvin = ExposureMath.clamp(kelvin.rounded(), 2000, 10000)
                $0.tint = ExposureMath.clamp(tint.rounded(), -150, 150)
            }
            showStatus("White balance set to \(ExposureMath.formatKelvin(kelvin))")
        case .error(let message):
            showStatus(message)
        }
    }

    private func updateRotationCoordinator() {
        guard let layer = previewLayer, !capabilities.deviceID.isEmpty,
              let camera = AVCaptureDevice(uniqueID: capabilities.deviceID) else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: layer)
        rotationCoordinator = coordinator
        let angle = coordinator.videoRotationAngleForHorizonLevelPreview
        if let connection = layer.connection, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        updateAnalysis()
    }

    // MARK: - Live analysis

    /// Clockwise degrees the preview turns the sensor frame by.
    private var previewRotation: Int {
        Int((rotationCoordinator?.videoRotationAngleForHorizonLevelPreview ?? 90).rounded())
    }

    var activeLUT: ColorLUT? {
        storage.lutName.flatMap { LUTLibrary.load($0) }
    }

    /// The look is drawn live over the preview.
    var showsLUTPreview: Bool {
        storage.lutPreview && storage.lutName != nil
    }

    var isLoupeVisible: Bool {
        storage.loupeZoom > 1 && selectedControl == .focus && storage.focusMode == .manual
    }

    /// Re-derives what the frame analysers do from the settings, and which of them need frames.
    private func updateAnalysis() {
        let s = storage
        var config = AssistConfig()
        config.peaking = s.peakingActive
        config.peakingColor = s.peakingColor
        config.peakingThreshold = s.peakingSensitivity.threshold
        config.zebras = s.zebras
        config.zebraLevel = Float(s.zebraThreshold) / 100
        config.falseColor = s.falseColor
        config.histogram = s.histogram
        config.metering = s.metering
        config.spot = spotPoint
        config.loupeZoom = isLoupeVisible ? Double(s.loupeZoom) : 0
        config.rotation = previewRotation
        config.mirrored = s.lens.isFront
        assistAnalyzer.configure(config)
        if !config.isActive, assistFrame != nil { assistFrame = nil }
        if s.metering == .matrix, meterReading != nil { meterReading = nil }

        let lut = showsLUTPreview ? activeLUT : nil
        lutRenderer.configure(lut: lut, rotation: previewRotation, mirrored: s.lens.isFront)

        var consumers: [any FrameConsumer] = []
        if framingAssist { consumers.append(framingAnalyzer) }
        if config.isActive { consumers.append(assistAnalyzer) }
        if lut != nil { consumers.append(lutRenderer) }
        let ids = Set(consumers.map { ObjectIdentifier($0) })
        if ids != activeConsumerIDs {
            activeConsumerIDs = ids
            engine.setFrameConsumers(consumers)
        }
    }

    private func receive(assist frame: AssistFrame) {
        guard activeConsumerIDs.contains(ObjectIdentifier(assistAnalyzer)) else { return }
        assistFrame = frame
        let reading = frame.meterEV.map { ($0 * 10).rounded() / 10 }
        if reading != meterReading { meterReading = reading }

        guard storage.metering != .matrix, let meter = frame.meterEV else { return }
        switch storage.exposureMode {
        case .auto:
            if !aeafLocked && !sequenceActive { updateMeteringCompensation(meter: meter, measuredAt: frame.measuredAt) }
        case .shutterPriority, .isoPriority:
            engine.setExternalMeter(meter, measuredAt: frame.measuredAt)
        case .manual:
            break
        }
    }

    /// Steers auto exposure so the spot or center-weighted area lands at the user's EV.
    private func updateMeteringCompensation(meter: Float, measuredAt: Date) {
        // Wait for the last change to settle in auto exposure before measuring again.
        guard measuredAt > lastCompensationChange.addingTimeInterval(0.4) else { return }
        guard let correction = ExposureMath.priorityCorrection(offset: meter, bias: storage.evBias,
                                                               deadband: 1.0 / 6, damping: 0.6) else { return }
        let next = ExposureMath.clamp(meteringCompensation + correction, -4, 4)
        guard abs(next - meteringCompensation) > 0.02 else { return }
        meteringCompensation = next
        lastCompensationChange = Date()
        engine.setMeteringCompensation(next)
    }

    private func resetMeteringCompensation() {
        meteringCompensation = 0
        lastCompensationChange = Date()
        engine.setMeteringCompensation(0)
        engine.setExternalMeter(nil, measuredAt: Date())
    }

    /// The light meter shown in manual exposure: ProCam's own when center-weighted or spot is on.
    var meterOffset: Float {
        if storage.metering != .matrix, let meterReading { return meterReading }
        return deviceState.exposureOffset
    }

    // MARK: - Capture

    /// The shutter: starts the self-timer or the drive mode, or stops whatever is running.
    func capture() {
        if sequenceActive {
            stopSequence()
            return
        }
        if countdownTask != nil {
            countdownTask?.cancel()
            countdownTask = nil
            countdown = nil
            return
        }
        guard storage.timer > 0 else {
            startDrive()
            return
        }
        let total = storage.timer
        countdownTask = Task { [weak self] in
            for remaining in stride(from: total, to: 0, by: -1) {
                self?.countdown = remaining
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self?.countdown = nil
            self?.countdownTask = nil
            self?.startDrive()
        }
    }

    private func startDrive() {
        switch storage.driveMode {
        case .single, .bracket:
            performCapture()
        case .burst, .interval, .focusBracket, .stack:
            runSequence(storage.driveMode)
        }
    }

    private var captureAngle: CGFloat {
        rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
    }

    private func makeMetadata() -> CaptureMetadata {
        let metadata = CaptureMetadata(geo: profile.geotag ? location.current : nil,
                                       artist: profile.artist.trimmingCharacters(in: .whitespaces),
                                       copyright: profile.copyright.trimmingCharacters(in: .whitespaces))
        if profile.geotag && metadata.geo == nil {
            Log.capture.info("Geotag on, but no recent location fix; saving without location")
        }
        return metadata
    }

    private func performCapture() {
        captureInFlight += 1
        let snapshot = storage
        engine.capture(settings: storage, rotationAngle: captureAngle, metadata: makeMetadata()) { [weak self] result in
            self?.handleCapture(result, settings: snapshot)
        }
    }

    /// One shot with per-shot overrides, for the drive modes.
    private func shoot(_ overrides: CaptureOverrides) async -> Result<[CaptureOutput], Error> {
        let settings = storage
        let angle = captureAngle
        let metadata = makeMetadata()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Result<[CaptureOutput], Error>, Never>) in
            engine.capture(settings: settings, overrides: overrides, rotationAngle: angle, metadata: metadata) { result in
                continuation.resume(returning: result)
            }
        }
    }

    private func handleCapture(_ result: Result<[CaptureOutput], Error>, settings shot: CameraSettings) {
        captureInFlight = max(0, captureInFlight - 1)
        switch result {
        case .success(let outputs):
            if let thumbnail = outputs.first?.thumbnail { lastThumbnail = thumbnail }
            let isBracket = shot.driveMode == .bracket && outputs.count > 1
            if isBracket {
                showStatus("Bracket: \(outputs.count) frames" + (shot.hdrMerge ? " + HDR merge" : ""))
            }
            if isBracket && shot.hdrMerge {
                mergeHDR(outputs, step: shot.bracketStep)
                if shot.hdrKeepFrames { processAndSave(outputs) }
            } else {
                processAndSave(outputs)
            }
        case .failure(let error):
            Log.capture.error("Capture failed: \(error.localizedDescription)")
            showStatus("Capture failed: \(error.localizedDescription)")
        }
    }

    /// Develops, applies the look, adds to the viewer and saves, one frame at a time, so a
    /// bracket of 48 MP RAWs doesn't develop all at once.
    private func processAndSave(_ outputs: [CaptureOutput]) {
        guard !outputs.isEmpty else { return }
        let tone = storage.naturalTone
        let lut = activeLUT
        processingCount += outputs.count
        Task { [weak self] in
            for output in outputs {
                var processingDone = false
                do {
                    // Runs off the main actor: Natural develop, look, viewer image, temp file.
                    let processed = try await CapturePipeline.process(output, tone: tone, lut: lut)
                    if let review = processed.review { self?.addRecent(review) }
                    self?.processingCount -= 1
                    processingDone = true
                    try await PhotoLibrarySaver.save(processed.output)
                } catch {
                    if !processingDone { self?.processingCount -= 1 }
                    Log.capture.error("Capture processing/save failed: \(error.localizedDescription)")
                    self?.showStatus(error.localizedDescription)
                }
            }
        }
    }

    private func mergeHDR(_ outputs: [CaptureOutput], step: Float) {
        guard let first = outputs.first else { return }
        let biases = ExposureMath.bracketBiases(count: outputs.count, step: step)
        processingCount += 1
        Task { [weak self] in
            let start = Date()
            let merged = await Task.detached(priority: .userInitiated) {
                HDRMerger.merge(outputs, biases: biases)
            }.value
            self?.processingCount -= 1
            guard let merged else {
                Log.capture.error("HDR merge failed")
                self?.showStatus("HDR merge failed")
                return
            }
            Log.capture.info("HDR merge of \(outputs.count) frames took \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
            self?.processAndSave([CaptureOutput(processedData: merged, rawData: nil, thumbnail: first.thumbnail, format: .heif,
                                                zoom: first.zoom, livePhotoMovieURL: nil, geo: first.geo)])
        }
    }

    private func addRecent(_ item: ReviewItem) {
        lastThumbnail = item.image
        recentCaptures.insert(item, at: 0)
        while recentCaptures.count > Self.maxRecentCaptures {
            let evicted = recentCaptures.removeLast()
            try? FileManager.default.removeItem(at: evicted.fileURL)
        }
    }

    /// The thumbnail opens the in-app viewer, or the Photos app when nothing was shot yet.
    var canReview: Bool { !recentCaptures.isEmpty }

    // MARK: - Drive sequences

    private func runSequence(_ mode: DriveMode) {
        guard sequenceTask == nil else { return }
        if mode == .focusBracket && !capabilities.supportsManualFocus {
            showStatus("This camera can't focus manually")
            return
        }
        sequenceActive = true
        selectedControl = nil
        UIApplication.shared.isIdleTimerDisabled = true
        Log.capture.info("Drive sequence started: \(mode.rawValue)")
        sequenceTask = Task { [weak self] in
            guard let self else { return }
            switch mode {
            case .burst: await self.runBurst()
            case .interval: await self.runInterval()
            case .focusBracket: await self.runFocusBracket()
            case .stack: await self.runStack()
            case .single, .bracket: break
            }
            self.finishSequence()
        }
    }

    func stopSequence() {
        guard sequenceActive else { return }
        sequenceTask?.cancel()
        sequenceStatus = "Stopping…"
    }

    private func finishSequence() {
        sequenceTask = nil
        sequenceActive = false
        sequenceStatus = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func runBurst() async {
        let total = max(1, storage.burstCount)
        let snapshot = storage
        var taken = 0
        while taken < total, !Task.isCancelled {
            sequenceStatus = "Burst \(taken + 1)/\(total)"
            captureInFlight += 1
            let result = await shoot(CaptureOverrides(quality: .speed, singleFrame: true))
            handleCapture(result, settings: snapshot)
            guard case .success = result else { break }
            taken += 1
        }
        showStatus("Burst: \(taken) photo\(taken == 1 ? "" : "s")")
    }

    private func runInterval() async {
        let interval = max(1, storage.intervalSeconds)
        let total = max(0, storage.intervalCount)
        let snapshot = storage
        let lockHere = storage.intervalLockExposure && !aeafLocked
        let start = Date()
        var shot = 0
        while !Task.isCancelled, total == 0 || shot < total {
            let due = start.addingTimeInterval(Double(shot) * interval)
            while !Task.isCancelled, due.timeIntervalSinceNow > 0.05 {
                sequenceStatus = Self.intervalStatus(shot: shot, total: total, wait: due.timeIntervalSinceNow)
                try? await Task.sleep(for: .milliseconds(200))
            }
            if Task.isCancelled { break }
            sequenceStatus = Self.intervalStatus(shot: shot, total: total, wait: 0)
            captureInFlight += 1
            let result = await shoot(CaptureOverrides(singleFrame: true))
            handleCapture(result, settings: snapshot)
            // Lock after the first frame has metered the scene, so the rest match it.
            if shot == 0 && lockHere { engine.setAEAFLock(true) }
            shot += 1
        }
        if lockHere { engine.setAEAFLock(false) }
        showStatus("Time-lapse: \(shot) photo\(shot == 1 ? "" : "s")")
    }

    private static func intervalStatus(shot: Int, total: Int, wait: TimeInterval) -> String {
        let count = total == 0 ? "\(shot + 1)" : "\(shot + 1)/\(total)"
        return wait > 0.05 ? "Interval \(count) · \(Int(wait.rounded(.up)))s" : "Interval \(count)"
    }

    private func runFocusBracket() async {
        let snapshot = storage
        let positions = AssistMath.focusBracketPositions(start: displayedLensPosition,
                                                         span: storage.focusBracketSpan,
                                                         count: storage.focusBracketCount)
        var taken = 0
        for (index, position) in positions.enumerated() {
            if Task.isCancelled { break }
            sequenceStatus = "Focus \(index + 1)/\(positions.count)"
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                engine.lockFocus(at: position) { continuation.resume() }
            }
            // Let a frame or two expose at the new focus before the shot.
            try? await Task.sleep(for: .milliseconds(150))
            captureInFlight += 1
            let result = await shoot(CaptureOverrides(singleFrame: true))
            handleCapture(result, settings: snapshot)
            guard case .success = result else { break }
            taken += 1
        }
        engine.apply(storage, domains: [.focus])
        showStatus("Focus bracket: \(taken) photo\(taken == 1 ? "" : "s")")
    }

    /// Shoots frames for the chosen time and merges them into one long exposure. Exposure and
    /// focus stay locked, so every frame matches. Merging overlaps with the next capture.
    private func runStack() async {
        let mode = storage.stackMode
        let duration = Double(max(1, storage.stackSeconds))
        let lockHere = !aeafLocked
        if lockHere { engine.setAEAFLock(true) }
        let stacker = FrameStacker(mode: mode)
        let overrides = CaptureOverrides(format: .heif, quality: .speed, singleFrame: true, noFlash: true)
        let start = Date()
        var pending: Task<Bool, Never>?
        var added = 0
        var shots = 0
        var first: CaptureOutput?

        while !Task.isCancelled, shots < Self.maxStackFrames {
            let elapsed = Date().timeIntervalSince(start)
            if elapsed >= duration && shots >= 2 { break }
            sequenceStatus = String(format: "%@ %.1f / %.0f s · %d", mode.shortLabel, min(elapsed, duration), duration, shots)
            let result = await shoot(overrides)
            guard case .success(let outputs) = result, let output = outputs.first, let data = output.processedData else {
                if case .failure(let error) = result {
                    Log.capture.error("Long exposure frame failed: \(error.localizedDescription)")
                }
                break
            }
            if first == nil { first = output }
            shots += 1
            if let previous = pending, await previous.value { added += 1 }
            pending = Task.detached(priority: .userInitiated) { stacker.add(data) }
        }
        if let previous = pending, await previous.value { added += 1 }
        if lockHere { engine.setAEAFLock(false) }

        guard added >= 2, let first else {
            showStatus("Long exposure needs at least 2 frames")
            return
        }
        sequenceStatus = "Merging \(added) frames…"
        processingCount += 1
        let merged = await Task.detached(priority: .userInitiated) { stacker.render() }.value
        processingCount -= 1
        guard let merged else {
            showStatus("Long exposure couldn't be rendered")
            return
        }
        Log.capture.info("Long exposure (\(mode.rawValue)): \(added) frames over \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        lastThumbnail = first.thumbnail ?? lastThumbnail
        processAndSave([CaptureOutput(processedData: merged, rawData: nil, thumbnail: first.thumbnail, format: .heif,
                                      zoom: first.zoom, livePhotoMovieURL: nil, geo: first.geo)])
        showStatus("Long exposure: \(added) frames")
    }

    // MARK: - Framing assist

    /// True once the camera is aimed at the suggestion (or the framing already works).
    var isFramingAligned: Bool {
        guard let framing else { return false }
        return framing.canApply || framing.looksGood
    }

    func toggleFramingAssist() {
        framingAssist.toggle()
        smoothedFramingCrop = nil
        followedFocusPoint = nil
        framing = nil
        framingAnalyzer.unpinSubject()
        if framingAssist {
            configureFramingAnalyzer()
            showStatus("Framing assist on")
        }
        updateAnalysis()
    }

    /// Zooms to the suggested framing. Meant for when the suggestion is centred, since zoom
    /// always crops the middle of the frame.
    func applySuggestedFraming() {
        guard let overlay = framing, overlay.zoomFactor > 1.05 else { return }
        let target = ExposureMath.clamp(storage.zoom * overlay.zoomFactor, capabilities.minZoom, capabilities.maxZoom)
        update { $0.zoom = (target * 100).rounded() / 100 }
        framing = nil
    }

    /// Goes back to automatic subject detection after a tap pinned one.
    func unpinFramingSubject() {
        framingAnalyzer.unpinSubject()
        followedFocusPoint = nil
        smoothedFramingCrop = nil
        showStatus("Subject: automatic")
    }

    /// Clockwise degrees from the sensor frame to the upright photo.
    private var captureRotationAngle: Int {
        Int((rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90).rounded())
    }

    /// In continuous AF, focus and metering follow the tracked subject as the camera pans, so
    /// reframing doesn't leave the focus point on the wrong thing.
    private func followPinnedSubject(_ subject: CGRect, rotationAngle: Int) {
        guard storage.focusMode == .continuous, !aeafLocked else { return }
        let center = CGPoint(x: subject.midX, y: subject.midY)
        if let last = followedFocusPoint, hypot(last.x - center.x, last.y - center.y) < 0.04 { return }
        followedFocusPoint = center
        engine.focusAndMeter(at: FramingMath.rotate(center, clockwiseDegrees: 360 - rotationAngle))
    }

    private func configureFramingAnalyzer() {
        let headroom = capabilities.maxZoom / max(storage.zoom, 0.01)
        framingAnalyzer.configure(rotationAngle: captureRotationAngle, maxZoom: max(1, min(3, headroom)))
    }

    private func receive(framing result: FramingResult) {
        guard framingAssist, let layer = previewLayer else { return }
        configureFramingAnalyzer()
        if result.pinLost {
            showStatus("Subject lost. Tap to pick it again")
            followedFocusPoint = nil
        }
        if result.isPinned, let subject = result.subject {
            followPinnedSubject(subject, rotationAngle: result.rotationAngle)
        }

        // Steady the suggestion: ease towards a nearby result, jump to a different one.
        var crop = result.crop
        if let previous = smoothedFramingCrop, FramingMath.iou(previous, crop) > 0.4 {
            crop = FramingMath.blend(previous, crop, amount: 0.5)
        }
        smoothedFramingCrop = crop

        // Upright → sensor orientation (metadata-output space) → preview layer.
        let toSensor = 360 - result.rotationAngle
        func layerRect(_ rect: CGRect) -> CGRect {
            layer.layerRectConverted(fromMetadataOutputRect: FramingMath.rotate(rect, clockwiseDegrees: toSensor))
        }

        let guide = FramingMath.guidance(for: crop)
        let zoom = crop.width > 0 ? Double(1 / crop.width) : 1
        var overlay = FramingOverlay(crop: layerRect(crop),
                                     subject: result.subject.map(layerRect),
                                     message: "",
                                     symbol: "viewfinder",
                                     zoomFactor: zoom,
                                     canApply: false,
                                     looksGood: false)
        overlay.subjectPinned = result.isPinned
        if !result.hasSubject {
            overlay.message = "No clear subject. Try moving closer"
            overlay.symbol = "eye.slash"
        } else if result.isCurrentBest || (guide.centered && zoom < 1.05) {
            overlay.message = "Framing looks good"
            overlay.symbol = "checkmark.circle"
            overlay.looksGood = true
            overlay.scoreText = "\(Int((result.currentScore * 100).rounded()))"
        } else if !guide.centered {
            let (text, symbol) = Self.aimInstruction(guide)
            overlay.message = text
            overlay.symbol = symbol
            overlay.scoreText = "\(Int((result.currentScore * 100).rounded())) → \(Int((result.bestScore * 100).rounded()))"
        } else {
            let total = currentLensFactor * storage.zoom * zoom
            overlay.message = "Zoom to " + String(format: "%.1f×", total)
            overlay.symbol = "plus.magnifyingglass"
            overlay.canApply = true
            overlay.scoreText = "\(Int((result.currentScore * 100).rounded())) → \(Int((result.bestScore * 100).rounded()))"
        }

        if let degrees = result.horizonDegrees, abs(degrees) >= 0.7, abs(degrees) <= 20, !storage.lens.isFront {
            overlay.horizonScreenDegrees = -(degrees + Double(result.rotationAngle - 90))
            overlay.horizonText = String(format: "Horizon %.1f°", abs(degrees))
        }
        framing = overlay
    }

    private static func aimInstruction(_ guide: FramingGuidance) -> (String, String) {
        let tolerance = 0.06
        let horizontal: String? = abs(guide.panX) > tolerance ? (guide.panX > 0 ? "right" : "left") : nil
        let vertical: String? = abs(guide.panY) > tolerance ? (guide.panY > 0 ? "down" : "up") : nil
        // SF Symbols name these "arrow.up.right" etc.: vertical part first.
        let parts = [vertical, horizontal].compactMap { $0 }
        let symbol = parts.isEmpty ? "viewfinder" : "arrow." + parts.joined(separator: ".")
        let words = [horizontal, vertical].compactMap { $0 }.joined(separator: " and ")
        return ("Aim \(words)", symbol)
    }

    // MARK: - Viewfinder gestures

    func handleTap(at layerPoint: CGPoint) {
        if selectedControl != nil {
            selectedControl = nil
        }
        guard let layer = previewLayer else { return }
        let devicePoint = layer.captureDevicePointConverted(fromLayerPoint: layerPoint)
        aeafLocked = false
        engine.focusAndMeter(at: devicePoint)
        showFocusIndicator(at: layerPoint)
        let bounds = layer.bounds
        if bounds.width > 0, bounds.height > 0 {
            spotPoint = CGPoint(x: ExposureMath.clamp(layerPoint.x / bounds.width, 0, 1),
                                y: ExposureMath.clamp(layerPoint.y / bounds.height, 0, 1))
            lastCompensationChange = .distantPast
            updateAnalysis()
        }
        if framingAssist {
            // The tap also picks the framing subject (sensor point → upright photo point).
            let upright = FramingMath.rotate(devicePoint, clockwiseDegrees: captureRotationAngle)
            framingAnalyzer.pinSubject(at: upright)
            followedFocusPoint = upright
            smoothedFramingCrop = nil
        }
    }

    func toggleAEAFLock() {
        aeafLocked.toggle()
        engine.setAEAFLock(aeafLocked)
        showStatus(aeafLocked ? "AE/AF locked" : "AE/AF unlocked")
    }

    func pinchChanged(_ magnification: CGFloat) {
        if pinchStartZoom == nil { pinchStartZoom = storage.zoom }
        guard let start = pinchStartZoom else { return }
        let zoom = ExposureMath.clamp(start * Double(magnification), capabilities.minZoom, capabilities.maxZoom)
        update { $0.zoom = (zoom * 100).rounded() / 100 }
    }

    func pinchEnded() {
        pinchStartZoom = nil
    }

    func evDragChanged(_ translationHeight: CGFloat) {
        guard storage.exposureMode != .manual, pinchStartZoom == nil else { return }
        if evDragStart == nil { evDragStart = storage.evBias }
        guard let start = evDragStart, let lo = capabilities.evStops.first, let hi = capabilities.evStops.last else { return }
        let raw = start - Float(translationHeight) / 120
        let quantized = ExposureMath.clamp((raw * 3).rounded() / 3, lo, hi)
        update { $0.evBias = quantized }
    }

    func evDragEnded() {
        evDragStart = nil
    }

    private func showFocusIndicator(at point: CGPoint) {
        withAnimation(.easeOut(duration: 0.15)) { focusIndicator = FocusIndicator(point: point) }
        focusIndicatorTask?.cancel()
        focusIndicatorTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { self?.focusIndicator = nil }
        }
    }

    // MARK: - Lenses

    func selectLens(_ option: LensInfo) {
        select(lens: option.lens, zoom: option.zoom)
    }

    private func select(lens: Lens, zoom: Double) {
        if !lens.isFront { lastBackLens = lens }
        update {
            $0.lens = lens
            $0.zoom = zoom
        }
    }

    func flipCamera() {
        select(lens: storage.lens.isFront ? lastBackLens : .front, zoom: 1)
    }

    /// The lens-selector option that matches the current lens and zoom. Zooming the wide
    /// lens past 2× lights up the 2× sensor-crop option.
    var activeLensOption: LensInfo? {
        let options = lenses.filter { $0.lens == storage.lens }.sorted { $0.zoom < $1.zoom }
        return options.last { $0.zoom <= storage.zoom + 0.01 } ?? options.first
    }

    var currentLensFactor: Double {
        lenses.first { $0.lens == storage.lens && !$0.isSensorCrop }?.factor ?? 1
    }

    /// True when the next shot will be a native 12 MP crop from the middle of the 48 MP sensor.
    var isSensorCropActive: Bool {
        storage.lens == .wide && abs(storage.zoom - Double(LensCatalog.sensorCropZoom)) < 0.3
            && lenses.contains { $0.isSensorCrop }
    }

    var zoomLabel: String {
        let total = currentLensFactor * storage.zoom
        let text = abs(total - total.rounded()) < 0.05 ? "\(Int(total.rounded()))" : String(format: "%.1f", total)
        return text + "×"
    }

    var effectiveFormat: PhotoFormat {
        capabilities.effectiveFormat(for: storage.photoFormat)
    }

    // MARK: - Manual controls

    var displayedISO: Float { storage.isoAuto ? deviceState.iso : storage.iso }
    var displayedShutter: Double { storage.shutterAuto ? deviceState.shutter : storage.shutter }
    var displayedKelvin: Float { storage.wbMode == .manual ? storage.kelvin : deviceState.kelvin }
    var displayedLensPosition: Float { storage.focusMode == .manual ? storage.lensPosition : deviceState.lensPosition }

    /// Bindable tint: moving the tint slider switches white balance to manual.
    var tint: Float {
        get { storage.tint }
        set { update { $0.wbMode = .manual; $0.tint = newValue } }
    }

    func setISO(_ value: Float) {
        update { $0.isoAuto = false; $0.iso = value }
    }

    func setShutter(_ value: Double) {
        update { $0.shutterAuto = false; $0.shutter = value }
    }

    func setEV(_ value: Float) {
        update { $0.evBias = value }
    }

    func resetEV() {
        update { $0.evBias = 0 }
    }

    func setKelvin(_ value: Float) {
        update { $0.wbMode = .manual; $0.kelvin = value }
    }

    func setLensPosition(_ value: Float) {
        update { $0.focusMode = .manual; $0.lensPosition = value }
    }

    /// Focus at infinity, for landscapes and stars.
    func focusAtInfinity() {
        setLensPosition(1)
    }

    func setFocusMode(_ mode: FocusMode) {
        let current = deviceState.lensPosition
        update {
            if mode == .manual && $0.focusMode != .manual { $0.lensPosition = current }
            $0.focusMode = mode
        }
    }

    func cycleLoupe() {
        let options = [0, 2, 4]
        let next = options[((options.firstIndex(of: storage.loupeZoom) ?? 0) + 1) % options.count]
        update { $0.loupeZoom = next }
    }

    func setWhiteBalanceMode(_ mode: WhiteBalanceMode) {
        update { $0.wbMode = mode }
    }

    func applyPreset(_ preset: WhiteBalancePreset) {
        update {
            $0.wbMode = .manual
            $0.kelvin = preset.kelvin
            $0.tint = 0
        }
    }

    func isActivePreset(_ preset: WhiteBalancePreset) -> Bool {
        storage.wbMode == .manual && abs(storage.kelvin - preset.kelvin) < 1 && storage.tint == 0
    }

    func measureWhiteBalance() {
        engine.measureGrayWorldWhiteBalance()
    }

    /// Long-press on a chip: switches between auto and manual. The manual value starts at
    /// the current auto value, so the image doesn't jump.
    func toggleAuto(_ kind: ControlKind) {
        let state = deviceState
        let caps = capabilities
        update { s in
            switch kind {
            case .iso:
                if s.isoAuto {
                    let stops = caps.isoStops
                    s.iso = stops[ExposureMath.nearestIndex(of: state.iso, in: stops, logarithmic: true)]
                }
                s.isoAuto.toggle()
            case .shutter:
                if s.shutterAuto {
                    let stops = caps.shutterStops
                    s.shutter = stops[ExposureMath.nearestIndex(of: state.shutter, in: stops, logarithmic: true)]
                }
                s.shutterAuto.toggle()
            case .ev:
                s.evBias = 0
            case .whiteBalance:
                if s.wbMode == .auto {
                    s.kelvin = ExposureMath.clamp((state.kelvin / 100).rounded() * 100, 2000, 10000)
                    s.tint = state.tint
                    s.wbMode = .manual
                } else {
                    s.wbMode = .auto
                }
            case .focus:
                if s.focusMode == .manual {
                    s.focusMode = .continuous
                } else {
                    s.lensPosition = state.lensPosition
                    s.focusMode = .manual
                }
            }
        }
    }

    func isAuto(_ kind: ControlKind) -> Bool {
        switch kind {
        case .iso: return storage.isoAuto
        case .shutter: return storage.shutterAuto
        case .ev: return false
        case .whiteBalance: return storage.wbMode == .auto
        case .focus: return storage.focusMode != .manual
        }
    }

    func chipTitle(_ kind: ControlKind) -> String {
        switch kind {
        case .iso: return "ISO"
        case .shutter: return "SHUTTER"
        case .ev: return storage.exposureMode == .manual ? "METER" : "EV"
        case .whiteBalance: return storage.wbMode == .locked ? "WB LOCK" : "WB"
        case .focus: return "FOCUS"
        }
    }

    func chipValue(_ kind: ControlKind) -> String {
        switch kind {
        case .iso:
            return ExposureMath.formatISO(displayedISO)
        case .shutter:
            return ExposureMath.formatShutter(displayedShutter)
        case .ev:
            return ExposureMath.formatEV(storage.exposureMode == .manual ? meterOffset : storage.evBias)
        case .whiteBalance:
            return ExposureMath.formatKelvin(displayedKelvin)
        case .focus:
            return storage.focusMode == .manual ? ExposureMath.formatLensPosition(storage.lensPosition) : storage.focusMode.label
        }
    }

    /// Spoken name for a chip, e.g. "Shutter speed".
    func accessibilityName(_ kind: ControlKind) -> String {
        switch kind {
        case .iso: return "ISO"
        case .shutter: return "Shutter speed"
        case .ev: return storage.exposureMode == .manual ? "Light meter" : "Exposure compensation"
        case .whiteBalance: return "White balance"
        case .focus: return "Focus"
        }
    }

    // MARK: - Top bar actions

    static let timerOptions = [0, 2, 5, 10]

    func cycleTimer() {
        let options = Self.timerOptions
        let next = options[((options.firstIndex(of: storage.timer) ?? 0) + 1) % options.count]
        update { $0.timer = next }
    }

    /// Short drive-mode badge for the top bar, or nil for single shots.
    var driveBadge: String? {
        let s = storage
        switch s.driveMode {
        case .single: return nil
        case .burst: return "BURST \(s.burstCount)"
        case .bracket: return "BKT \(min(s.bracketCount, capabilities.maxBracketCount))\(s.hdrMerge ? " HDR" : "")"
        case .focusBracket: return "FOCUS \(s.focusBracketCount)"
        case .interval: return "INT \(ExposureMath.formatInterval(s.intervalSeconds))"
        case .stack: return "\(s.stackMode.shortLabel) \(s.stackSeconds)s"
        }
    }

    // MARK: - Presets

    func savePreset(_ slot: Int) {
        presets[slot] = storage
        store.savePresets(presets)
        showStatus("Saved to \(presetTitle(slot))")
    }

    func recallPreset(_ slot: Int) {
        guard let preset = presets[slot] else { return }
        settings = preset
        showStatus("Recalled \(presetTitle(slot))")
    }

    func deletePreset(_ slot: Int) {
        presets[slot] = nil
        presetNames[slot] = nil
        store.savePresets(presets)
        store.savePresetNames(presetNames)
    }

    func renamePreset(_ slot: Int, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        presetNames[slot] = trimmed.isEmpty ? nil : String(trimmed.prefix(24))
        store.savePresetNames(presetNames)
    }

    func presetTitle(_ slot: Int) -> String {
        if let name = presetNames[slot] { return "C\(slot) · \(name)" }
        return "C\(slot)"
    }

    /// The preset that matches the current settings exactly, if any.
    var activePresetSlot: Int? {
        presets.keys.sorted().first { presets[$0] == storage }
    }

    func resetSettings() {
        settings = CameraSettings()
        showStatus("Settings reset")
    }

    // MARK: - Looks

    var availableLooks: [(id: String, name: String)] {
        _ = lookListVersion
        return LUTLibrary.allLooks()
    }

    func selectLook(_ id: String?) {
        update { $0.lutName = id }
    }

    func importLook(from url: URL) {
        do {
            let id = try LUTLibrary.importCube(from: url)
            lookListVersion += 1
            update { $0.lutName = id }
            // The same id may be re-imported with new contents.
            updateAnalysis()
            showStatus("Look \(LUTLibrary.displayName(id)) added")
        } catch {
            Log.app.error("Look import failed: \(error.localizedDescription)")
            showStatus(error.localizedDescription)
        }
    }

    func deleteLook(_ id: String) {
        LUTLibrary.delete(id)
        lookListVersion += 1
        if storage.lutName == id { update { $0.lutName = nil } }
    }

    // MARK: - Status

    func showStatus(_ text: String) {
        statusMessage = text
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    private func startSystemMonitor() {
        guard systemTask == nil else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        systemTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshSystemStatus()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    func refreshSystemStatus() {
        var status = SystemStatus()
        let level = UIDevice.current.batteryLevel
        status.battery = level >= 0 ? level : nil
        let home = URL(fileURLWithPath: NSHomeDirectory())
        status.freeBytes = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        status.thermal = ProcessInfo.processInfo.thermalState
        if status.isHot && !system.isHot {
            Log.app.info("Thermal state: \(status.thermalLabel)")
            showStatus("Phone is \(status.thermalLabel.lowercased()). The camera may slow down")
        }
        if status.isLowStorage && !system.isLowStorage {
            showStatus("Storage is almost full")
        }
        if status != system { system = status }
    }

    // MARK: - System notifications

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default

        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                            object: engine.session, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            MainActor.assumeIsolated { self?.handleInterruption(reason: reason) }
        })
        observers.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
                                            object: engine.session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.interruptionMessage = nil }
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                            object: engine.session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                Log.camera.error("Session runtime error; restarting")
                self?.engine.restartAfterError()
            }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSystemStatus() }
        })

        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        observers.append(center.addObserver(forName: UIDevice.orientationDidChangeNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateIconRotation() }
        })
        updateIconRotation()
    }

    private func handleInterruption(reason: Int?) {
        let text: String
        switch reason.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:)) {
        case .videoDeviceInUseByAnotherClient:
            text = "Camera in use by another app"
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            text = "Camera unavailable while multitasking"
        case .videoDeviceNotAvailableDueToSystemPressure:
            text = "Camera paused: device is too hot"
        default:
            text = "Camera paused"
        }
        Log.camera.info("Interrupted: \(text)")
        interruptionMessage = text
        if sequenceActive { stopSequence() }
    }

    /// The UI stays in portrait. Only the icons turn to follow the phone, like pro cameras do.
    private func updateIconRotation() {
        let angle: Angle
        switch UIDevice.current.orientation {
        case .portrait: angle = .zero
        case .landscapeLeft: angle = .degrees(90)
        case .landscapeRight: angle = .degrees(-90)
        case .portraitUpsideDown: angle = .degrees(180)
        default: return
        }
        withAnimation(.snappy) { iconRotation = angle }
        if framingAssist { configureFramingAnalyzer() }
    }
}
