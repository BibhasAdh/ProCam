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

/// UI state for the camera screen. It sends setting changes to the CameraEngine and
/// receives live device state back.
@MainActor
@Observable
final class CameraModel {
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    // MARK: Observed state

    private var storage: CameraSettings
    private(set) var deviceState = DeviceState()
    private(set) var capabilities = DeviceCapabilities()
    private(set) var lenses: [LensInfo] = []
    private(set) var presets: [Int: CameraSettings]
    private(set) var cameraAuthorization: AVAuthorizationStatus

    var selectedControl: ControlKind?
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

    let engine = CameraEngine()
    let level = LevelMonitor()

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
            if !domains.isEmpty { engine.apply(newValue, domains: domains) }
        }
    }

    init() {
        let store = SettingsStore()
        let loaded = store.loadCurrent()
        self.store = store
        self.storage = loaded
        self.presets = store.loadPresets()
        self.profile = CaptureProfile.load()
        self.cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
        self.lastBackLens = loaded.lens.isFront ? .wide : loaded.lens
        CapturePipeline.clearReviewCache()
        connectEngine()
        framingAnalyzer.setHandler { [weak self] result in self?.receive(framing: result) }
    }

    static let maxRecentCaptures = 10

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
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        guard started else { return }
        switch phase {
        case .active:
            engine.start(with: storage)
            level.start()
            updateLocationUpdates()
        case .background:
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
    }

    // MARK: - Capture

    func capture() {
        if countdownTask != nil {
            countdownTask?.cancel()
            countdownTask = nil
            countdown = nil
            return
        }
        guard storage.timer > 0 else {
            performCapture()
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
            self?.performCapture()
        }
    }

    private func performCapture() {
        let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90
        captureInFlight += 1
        let metadata = CaptureMetadata(geo: profile.geotag ? location.current : nil,
                                       artist: profile.artist.trimmingCharacters(in: .whitespaces),
                                       copyright: profile.copyright.trimmingCharacters(in: .whitespaces))
        if profile.geotag && metadata.geo == nil {
            Log.capture.info("Geotag on, but no recent location fix; saving without location")
        }
        engine.capture(settings: storage, rotationAngle: angle, metadata: metadata) { [weak self] result in
            self?.handleCapture(result)
        }
    }

    private func handleCapture(_ result: Result<[CaptureOutput], Error>) {
        captureInFlight = max(0, captureInFlight - 1)
        switch result {
        case .success(let outputs):
            if let thumbnail = outputs.first?.thumbnail { lastThumbnail = thumbnail }
            if outputs.count > 1 { showStatus("Bracket: \(outputs.count) frames") }
            let tone = storage.naturalTone
            processingCount += outputs.count
            Task { [weak self] in
                // Frames go one at a time, so a bracket of 48 MP RAWs doesn't develop all at once.
                for output in outputs {
                    var processingDone = false
                    do {
                        // Runs off the main actor: Natural develop, viewer image, temp file.
                        let processed = try await CapturePipeline.process(output, tone: tone)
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
        case .failure(let error):
            Log.capture.error("Capture failed: \(error.localizedDescription)")
            showStatus("Capture failed: \(error.localizedDescription)")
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
            engine.setFramingAnalyzer(framingAnalyzer)
            showStatus("Framing assist on")
        } else {
            engine.setFramingAnalyzer(nil)
        }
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

    func setFocusMode(_ mode: FocusMode) {
        let current = deviceState.lensPosition
        update {
            if mode == .manual && $0.focusMode != .manual { $0.lensPosition = current }
            $0.focusMode = mode
        }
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
            return ExposureMath.formatEV(storage.exposureMode == .manual ? deviceState.exposureOffset : storage.evBias)
        case .whiteBalance:
            return ExposureMath.formatKelvin(displayedKelvin)
        case .focus:
            return storage.focusMode == .manual ? ExposureMath.formatLensPosition(storage.lensPosition) : storage.focusMode.label
        }
    }

    // MARK: - Top bar actions

    func cycleTimer() {
        let options = [0, 3, 10]
        let next = options[((options.firstIndex(of: storage.timer) ?? 0) + 1) % options.count]
        update { $0.timer = next }
    }

    func savePreset(_ slot: Int) {
        presets[slot] = storage
        store.savePresets(presets)
        showStatus("Saved to C\(slot)")
    }

    func recallPreset(_ slot: Int) {
        guard let preset = presets[slot] else { return }
        settings = preset
        showStatus("Recalled C\(slot)")
    }

    func deletePreset(_ slot: Int) {
        presets[slot] = nil
        store.savePresets(presets)
    }

    func resetSettings() {
        settings = CameraSettings()
        showStatus("Settings reset")
    }

    func showStatus(_ text: String) {
        statusMessage = text
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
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
