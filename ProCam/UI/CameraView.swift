import SwiftUI
import UIKit

struct CameraView: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            TopBar()
            Viewfinder()
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            ControlStrip()
                .padding(.horizontal, 10)
                .padding(.top, 8)
            BottomBar()
        }
        // The camera screen has fixed-size controls; very large text would break its layout.
        // Settings, the viewer and Diagnostics follow the user's text size.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
                .environment(model)
        }
        .fullScreenCover(isPresented: $model.showReview) {
            ReviewView()
                .environment(model)
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
}

// MARK: - Viewfinder

struct Viewfinder: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var blinkOpacity = 0.0

    var body: some View {
        ZStack {
            CameraPreview(
                session: model.engine.session,
                onLayerReady: { layer in model.attach(previewLayer: layer) },
                onHardwareShutter: { model.capture() }
            )

            if model.showsLUTPreview {
                LUTPreview(renderer: model.lutRenderer)
                    .allowsHitTesting(false)
            }

            AssistOverlayLayer()
                .allowsHitTesting(false)

            GridOverlay(style: model.settings.grid)
                .allowsHitTesting(false)

            CropGuideOverlay(guide: model.settings.cropGuide)
                .allowsHitTesting(false)

            if model.settings.metering == .spot {
                SpotMarker(point: model.spotPoint)
            }

            if let framing = model.framing {
                FramingAssistOverlay(overlay: framing)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if model.settings.showLevel && !model.level.isFlat {
                LevelOverlay(roll: model.level.roll)
                    .allowsHitTesting(false)
            }

            if let indicator = model.focusIndicator {
                FocusReticle(locked: model.aeafLocked)
                    .position(indicator.point)
                    .id(indicator.id)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            Color.black
                .opacity(blinkOpacity)
                .allowsHitTesting(false)

            if let remaining = model.countdown {
                Text("\(remaining)")
                    .font(.system(size: 110, weight: .thin, design: .rounded))
                    .foregroundStyle(theme.foreground)
                    .shadow(radius: 8)
                    .contentTransition(.numericText(countsDown: true))
                    .allowsHitTesting(false)
            }

            if let message = model.interruptionMessage {
                ZStack {
                    Color.black.opacity(0.75)
                    Label(message, systemImage: "pause.circle")
                        .font(.headline)
                        .foregroundStyle(theme.foreground)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            model.handleTap(at: location)
        }
        .onLongPressGesture(minimumDuration: 0.6) {
            model.toggleAEAFLock()
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { model.pinchChanged($0.magnification) }
                .onEnded { _ in model.pinchEnded() }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onChanged { model.evDragChanged($0.translation.height) }
                .onEnded { _ in model.evDragEnded() }
        )
        // Added after the gestures, so taps and drags on these controls don't reach the viewfinder.
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                if let sequence = model.sequenceStatus {
                    SequencePill(text: sequence)
                }
                if let status = model.statusMessage {
                    StatusToast(text: status)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if model.effectiveFormat.isNatural {
                    TagBadge(text: "NATURAL · \(model.settings.naturalTone.label.uppercased())", highlighted: true)
                        .padding(4)
                        .background(Capsule().fill(Color.black.opacity(0.4)))
                }
                if let look = model.settings.lutName {
                    TagBadge(text: LUTLibrary.displayName(look).uppercased(), highlighted: true)
                        .padding(4)
                        .background(Capsule().fill(Color.black.opacity(0.4)))
                        .accessibilityLabel("Look \(LUTLibrary.displayName(look))")
                }
            }
            .padding(.top, 10)
        }
        .overlay(alignment: .topLeading) {
            AssistReadouts()
                .padding(10)
        }
        .overlay(alignment: .center) {
            if model.isLoupeVisible {
                LoupeView()
                    .offset(y: -40)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                model.toggleFramingAssist()
            } label: {
                Image(systemName: "viewfinder")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(model.framingAssist ? theme.onAccent : theme.foreground)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(model.framingAssist ? theme.accent : Color.black.opacity(0.45)))
            }
            .rotationEffect(model.iconRotation)
            .padding(10)
            .accessibilityLabel(model.framingAssist ? "Turn off framing assist" : "Turn on framing assist")
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if model.framingAssist, let framing = model.framing, model.selectedControl == nil {
                    FramingGuidePill(overlay: framing,
                                     onApply: { model.applySuggestedFraming() },
                                     onUnpin: { model.unpinFramingSubject() })
                        .transition(.opacity)
                }
                LensSelector()
                if let kind = model.selectedControl {
                    DialPanel(kind: kind)
                }
            }
            .padding(.bottom, 8)
        }
        .clipped()
        .animation(.snappy(duration: 0.25), value: model.selectedControl)
        .animation(.easeOut(duration: 0.2), value: model.statusMessage)
        .animation(.easeOut(duration: 0.25), value: model.framing == nil)
        .sensoryFeedback(.selection, trigger: model.isFramingAligned) { _, aligned in
            aligned && model.settings.haptics
        }
        .onChange(of: model.shutterBlink) {
            blinkOpacity = 0.7
            withAnimation(.easeOut(duration: 0.25)) { blinkOpacity = 0 }
        }
    }
}

// MARK: - Bottom bar

struct BottomBar: View {
    static let leftHandedKey = "procam.leftHanded"

    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @AppStorage(BottomBar.leftHandedKey) private var leftHanded = false

    var body: some View {
        HStack {
            // Left-handed layout swaps the viewer and camera-switch buttons.
            if leftHanded { flipButton } else { reviewButton }

            Spacer()

            ShutterButton(busy: model.captureInFlight > 0,
                          timerActive: model.countdown != nil,
                          sequenceActive: model.sequenceActive) {
                model.capture()
            }

            Spacer()

            if leftHanded { reviewButton } else { flipButton }
        }
        .foregroundStyle(theme.foreground)
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .sensoryFeedback(.impact(weight: .medium), trigger: model.shutterBlink) { _, _ in model.settings.haptics }
    }

    private var reviewButton: some View {
        Button {
            if model.canReview {
                model.showReview = true
            } else if let url = URL(string: "photos-redirect://") {
                openURL(url)
            }
        } label: {
            thumbnail
        }
        .accessibilityLabel(model.canReview ? "View last photo" : "Open Photos")
        .accessibilityValue(model.processingCount > 0 ? "Processing \(model.processingCount)" : "")
    }

    private var flipButton: some View {
        Button {
            model.flipCamera()
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.system(size: 21, weight: .medium))
                .frame(width: 52, height: 52)
                .background(Circle().fill(theme.chipFill))
        }
        .rotationEffect(model.iconRotation)
        .accessibilityLabel("Switch camera")
        .disabled(model.sequenceActive)
    }

    @ViewBuilder private var thumbnail: some View {
        ZStack {
            if let image = model.lastThumbnail {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.foreground.opacity(0.3), lineWidth: 1))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(theme.chipFill)
                    .frame(width: 52, height: 52)
            }
            if model.processingCount > 0 {
                ProgressView()
                    .tint(theme.accent)
                    .frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.45)))
            }
        }
        .rotationEffect(model.iconRotation)
    }
}

struct ShutterButton: View {
    @Environment(\.theme) private var theme
    let busy: Bool
    let timerActive: Bool
    var sequenceActive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(sequenceActive ? Color.red : theme.foreground, lineWidth: 4)
                    .frame(width: 76, height: 76)
                if sequenceActive {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.red)
                        .frame(width: 28, height: 28)
                } else {
                    Circle()
                        .fill(timerActive ? Color.red : theme.foreground)
                        .frame(width: 62, height: 62)
                        .opacity(busy ? 0.6 : 1)
                }
            }
        }
        .buttonStyle(ShutterPressStyle())
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        if sequenceActive { return "Stop" }
        if timerActive { return "Cancel timer" }
        return "Take photo"
    }
}

/// Progress of a running burst, time-lapse, focus bracket or long exposure.
struct SequencePill: View {
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color.red).frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(theme.foreground)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.7)))
        .accessibilityElement(children: .combine)
    }
}

struct ShutterPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - Lens selector

struct LensSelector: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if model.lenses.count > 1 && !model.settings.lens.isFront {
            let active = model.activeLensOption
            HStack(spacing: 10) {
                ForEach(model.lenses) { option in
                    let selected = option.id == active?.id
                    Button {
                        model.selectLens(option)
                    } label: {
                        Text(selected ? model.zoomLabel : option.label)
                            .font(.system(size: selected ? 13 : 11, weight: .bold, design: .rounded))
                            .foregroundStyle(selected ? theme.accent : theme.foreground)
                            .frame(width: selected ? 42 : 32, height: selected ? 42 : 32)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .overlay(alignment: .bottom) {
                                // Marks the 48 MP sensor-crop option.
                                if option.isSensorCrop {
                                    Circle().fill(theme.accent).frame(width: 4, height: 4).offset(y: 6)
                                }
                            }
                    }
                    .rotationEffect(model.iconRotation)
                    .accessibilityLabel(option.isSensorCrop ? "2× sensor crop" : "Lens \(option.label)×")
                }
            }
            .padding(4)
            .background(Capsule().fill(Color.black.opacity(0.25)))
            .animation(.snappy(duration: 0.2), value: active?.id)
        }
    }
}
