import Metal
import QuartzCore
import SwiftUI
import UIKit

final class MetalPreviewUIView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    var onLayout: ((CAMetalLayer, CGSize) -> Void)?

    var metalLayer: CAMetalLayer {
        // swiftlint:disable:next force_cast
        layer as! CAMetalLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size.width > 0, size.height > 0 else { return }
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = size
        onLayout?(metalLayer, size)
    }
}

/// Shows the LUT renderer's output. It covers the system preview while a look is previewed.
struct LUTPreview: UIViewRepresentable {
    let renderer: LUTPreviewRenderer

    func makeUIView(context: Context) -> MetalPreviewUIView {
        let view = MetalPreviewUIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        let layer = view.metalLayer
        layer.device = renderer.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.isOpaque = false
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        let renderer = self.renderer
        view.onLayout = { layer, size in renderer.attach(layer, drawableSize: size) }
        return view
    }

    func updateUIView(_ uiView: MetalPreviewUIView, context: Context) {}
}
