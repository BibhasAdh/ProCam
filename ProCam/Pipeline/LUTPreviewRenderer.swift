import CoreImage
import CoreVideo
import Metal
import QuartzCore

/// Live look preview: draws each preview frame with the active LUT into a CAMetalLayer that
/// covers the system preview. Core Image renders on the GPU straight into the drawable.
final class LUTPreviewRenderer: FrameConsumer, @unchecked Sendable {
    let frameQueue = DispatchQueue(label: "com.procam.lutpreview", qos: .userInteractive)
    let device: MTLDevice?

    private let commandQueue: MTLCommandQueue?
    private let context: CIContext?
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private let lock = NSLock()
    private weak var layer: CAMetalLayer?
    private var drawableSize: CGSize = .zero
    private var lut: ColorLUT?
    private var rotation = 90
    private var mirrored = false
    private var loggedFailure = false

    init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        commandQueue = device?.makeCommandQueue()
        context = device.map { CIContext(mtlDevice: $0, options: [.cacheIntermediates: false]) }
    }

    func attach(_ layer: CAMetalLayer, drawableSize: CGSize) {
        lock.lock()
        self.layer = layer
        self.drawableSize = drawableSize
        lock.unlock()
    }

    func configure(lut: ColorLUT?, rotation: Int, mirrored: Bool) {
        lock.lock()
        self.lut = lut
        self.rotation = rotation
        self.mirrored = mirrored
        lock.unlock()
    }

    func process(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        let layer = self.layer
        let size = drawableSize
        let lut = self.lut
        let rotation = self.rotation
        let mirrored = self.mirrored
        lock.unlock()

        guard let layer, let lut, size.width >= 1, size.height >= 1,
              let commandQueue, let context,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let drawable = layer.nextDrawable() else { return }

        var image = AssistMath.displayImage(CIImage(cvPixelBuffer: pixelBuffer), rotation: rotation, mirrored: mirrored)
        image = lut.apply(to: image)

        // Aspect fill, like the preview layer's resizeAspectFill.
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return }
        let scale = max(size.width / extent.width, size.height / extent.height)
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let offsetX = image.extent.minX + (image.extent.width - size.width) / 2
        let offsetY = image.extent.minY + (image.extent.height - size.height) / 2
        image = image.transformed(by: CGAffineTransform(translationX: -offsetX, y: -offsetY))

        let destination = CIRenderDestination(width: Int(size.width),
                                              height: Int(size.height),
                                              pixelFormat: .bgra8Unorm,
                                              commandBuffer: commandBuffer,
                                              mtlTextureProvider: { drawable.texture })
        destination.colorSpace = colorSpace
        do {
            _ = try context.startTask(toRender: image, from: CGRect(origin: .zero, size: size), to: destination, at: .zero)
        } catch {
            if !loggedFailure {
                loggedFailure = true
                Log.camera.error("LUT preview render failed: \(error.localizedDescription)")
            }
            return
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
