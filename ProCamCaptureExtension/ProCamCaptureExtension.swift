@preconcurrency import AVFoundation
import AVKit
import LockedCameraCapture
import Observation
import SwiftUI
import UIKit

/// The Lock Screen camera. It runs while the phone is locked, so it can't read ProCam's
/// settings or the photo library. It shoots HEIF in auto mode into the session folder, and
/// ProCam moves those photos into the library the next time it opens.
@main
struct ProCamCaptureExtension: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            LockedCaptureView(contentURL: session.sessionContentURL)
        }
    }
}

@MainActor
@Observable
final class LockedCaptureState {
    var saved = 0
    var flash = 0
    var message: String?
}

struct LockedCaptureView: View {
    @State private var state: LockedCaptureState
    @State private var camera: LockedCaptureCamera

    init(contentURL: URL) {
        let state = LockedCaptureState()
        _state = State(initialValue: state)
        _camera = State(initialValue: LockedCaptureCamera(contentURL: contentURL, state: state))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            LockedPreview(session: camera.session, onHardwareShutter: { camera.capture() })
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .frame(maxHeight: .infinity, alignment: .center)
            Color.white
                .opacity(state.flash % 2 == 1 ? 0.6 : 0)
                .animation(.easeOut(duration: 0.2), value: state.flash)
                .allowsHitTesting(false)
            VStack {
                HStack {
                    Text("ProCam")
                        .font(.headline)
                    Spacer()
                    if state.saved > 0 {
                        Text("\(state.saved) saved")
                            .font(.subheadline.monospacedDigit())
                    }
                }
                .foregroundStyle(.white)
                .padding()
                if let message = state.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(Capsule().fill(Color.black.opacity(0.6)))
                }
                Spacer()
                Button {
                    camera.capture()
                } label: {
                    ZStack {
                        Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
                        Circle().fill(Color.white).frame(width: 62, height: 62)
                    }
                }
                .accessibilityLabel("Take photo")
                .padding(.bottom, 24)
                Text("Photos move to your library the next time you open ProCam.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.bottom, 12)
            }
        }
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
    }
}

final class LockedPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }
}

struct LockedPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onHardwareShutter: () -> Void

    func makeUIView(context: Context) -> LockedPreviewView {
        let view = LockedPreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        if let connection = view.previewLayer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        let shutter = onHardwareShutter
        view.addInteraction(AVCaptureEventInteraction { event in
            if event.phase == .ended { shutter() }
        })
        return view
    }

    func updateUIView(_ uiView: LockedPreviewView, context: Context) {
        if let connection = uiView.previewLayer.connection, connection.isVideoRotationAngleSupported(90),
           connection.videoRotationAngle != 90 {
            connection.videoRotationAngle = 90
        }
    }
}

/// A minimal back-camera session: preview plus HEIF capture. All session work runs on one queue.
final class LockedCaptureCamera: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()

    private let queue = DispatchQueue(label: "com.procam.locked.session", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private let contentURL: URL
    private let state: LockedCaptureState
    private var configured = false
    private var savedCount = 0

    init(contentURL: URL, state: LockedCaptureState) {
        self.contentURL = contentURL
        self.state = state
        super.init()
    }

    func start() {
        queue.async {
            if !self.configured { self.configure() }
            guard self.configured, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func capture() {
        queue.async {
            guard self.configured, self.session.isRunning else { return }
            let settings: AVCapturePhotoSettings
            if self.output.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            } else {
                settings = AVCapturePhotoSettings()
            }
            settings.photoQualityPrioritization = .balanced
            if let connection = self.output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    private func configure() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            report("Open ProCam once and allow camera access to use it from the Lock Screen.")
            return
        }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera) else {
            report("The camera isn't available.")
            return
        }
        session.beginConfiguration()
        session.sessionPreset = .photo
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        output.maxPhotoQualityPrioritization = .quality
        session.commitConfiguration()
        configured = !session.inputs.isEmpty && !session.outputs.isEmpty
        if !configured { report("The camera couldn't be set up.") }
    }

    private func report(_ message: String) {
        let state = self.state
        Task { @MainActor in state.message = message }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        let state = self.state
        Task { @MainActor in
            state.flash += 1
            try? await Task.sleep(for: .milliseconds(120))
            state.flash += 1
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else {
            report("The photo couldn't be taken.")
            return
        }
        let ext = data.starts(with: [0xFF, 0xD8]) ? "jpg" : "heic"
        let url = contentURL.appendingPathComponent("ProCam-\(Int(Date().timeIntervalSince1970 * 1000)).\(ext)")
        do {
            try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
            try data.write(to: url)
        } catch {
            report("The photo couldn't be saved.")
            return
        }
        queue.async {
            self.savedCount += 1
            let count = self.savedCount
            let state = self.state
            Task { @MainActor in state.saved = count }
        }
    }
}
