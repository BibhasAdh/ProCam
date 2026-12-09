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
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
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
    @State private var blinkOpacity = 0.0

    var body: some View {
        ZStack {
            CameraPreview(
                session: model.engine.session,
                onLayerReady: { layer in model.attach(previewLayer: layer) },
                onHardwareShutter: { model.capture() }
            )

            GridOverlay(style: model.settings.grid)
                .allowsHitTesting(false)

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
                    .foregroundStyle(.white)
                    .shadow(radius: 8)
                    .contentTransition(.numericText(countsDown: true))
                    .allowsHitTesting(false)
            }

            if let message = model.interruptionMessage {
                ZStack {
                    Color.black.opacity(0.75)
                    Label(message, systemImage: "pause.circle")
                        .font(.headline)
                        .foregroundStyle(.white)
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
            if let status = model.statusMessage {
                StatusToast(text: status)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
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
        .onChange(of: model.shutterBlink) {
            blinkOpacity = 0.7
            withAnimation(.easeOut(duration: 0.25)) { blinkOpacity = 0 }
        }
    }
}

// MARK: - Bottom bar

struct BottomBar: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack {
            Button {
                if let url = URL(string: "photos-redirect://") { openURL(url) }
            } label: {
                thumbnail
            }
            .accessibilityLabel("Open Photos")

            Spacer()

            ShutterButton(busy: model.captureInFlight > 0, timerActive: model.countdown != nil) {
                model.capture()
            }

            Spacer()

            Button {
                model.flipCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 21, weight: .medium))
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .rotationEffect(model.iconRotation)
            .accessibilityLabel("Switch camera")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .sensoryFeedback(.impact(weight: .medium), trigger: model.shutterBlink) { _, _ in model.settings.haptics }
    }

    @ViewBuilder private var thumbnail: some View {
        if let image = model.lastThumbnail {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.3), lineWidth: 1))
                .rotationEffect(model.iconRotation)
        } else {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(0.08))
                .frame(width: 52, height: 52)
        }
    }
}

struct ShutterButton: View {
    let busy: Bool
    let timerActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Color.white, lineWidth: 4)
                    .frame(width: 76, height: 76)
                Circle()
                    .fill(timerActive ? Color.red : Color.white)
                    .frame(width: 62, height: 62)
                    .opacity(busy ? 0.6 : 1)
            }
        }
        .buttonStyle(ShutterPressStyle())
        .accessibilityLabel(timerActive ? "Cancel timer" : "Take photo")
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

    var body: some View {
        if model.lenses.count > 1 && !model.settings.lens.isFront {
            HStack(spacing: 10) {
                ForEach(model.lenses) { info in
                    let selected = info.lens == model.settings.lens
                    Button {
                        model.selectLens(info.lens)
                    } label: {
                        Text(selected ? model.zoomLabel : info.label)
                            .font(.system(size: selected ? 13 : 11, weight: .bold, design: .rounded))
                            .foregroundStyle(selected ? Color.yellow : Color.white)
                            .frame(width: selected ? 42 : 32, height: selected ? 42 : 32)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                    }
                    .rotationEffect(model.iconRotation)
                    .accessibilityLabel("Lens \(info.label)×")
                }
            }
            .padding(4)
            .background(Capsule().fill(Color.black.opacity(0.25)))
            .animation(.snappy(duration: 0.2), value: model.settings.lens)
        }
    }
}
