@preconcurrency import AVFoundation
import AVKit
import SwiftUI
import UIKit

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }
}

/// The live preview. It also hosts AVCaptureEventInteraction, so the volume buttons, the
/// Camera Control click and AirPods stem clicks fire the shutter.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onLayerReady: (AVCaptureVideoPreviewLayer) -> Void
    let onHardwareShutter: () -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill

        let shutter = onHardwareShutter
        let interaction = AVCaptureEventInteraction { event in
            if event.phase == .ended { shutter() }
        }
        view.addInteraction(interaction)

        onLayerReady(view.previewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}
