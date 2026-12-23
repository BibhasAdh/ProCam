@preconcurrency import AVFoundation
import CoreVideo

/// Something that analyses or draws live preview frames. Frames arrive in sensor orientation,
/// unrotated and unmirrored.
protocol FrameConsumer: AnyObject, Sendable {
    var frameQueue: DispatchQueue { get }
    func process(_ pixelBuffer: CVPixelBuffer)
}

/// A pixel buffer handed between queues. The capture pool keeps it alive while it's held.
struct FrameBuffer: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

/// The delegate of the session's one video data output. It passes each frame to every
/// consumer on that consumer's own queue. A consumer that is still busy with an earlier
/// frame skips the new one, so a slow analysis never delays a fast one.
final class FrameHub: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.procam.frames", qos: .userInitiated)

    private let lock = NSLock()
    private var consumers: [ObjectIdentifier: any FrameConsumer] = [:]
    private var busy: Set<ObjectIdentifier> = []
    private var frameCount = 0
    private var countStart = Date()
    private var measuredRate: Double = 0

    func setConsumers(_ list: [any FrameConsumer]) {
        lock.lock()
        consumers = Dictionary(list.map { (ObjectIdentifier($0), $0) }, uniquingKeysWith: { first, _ in first })
        busy = busy.filter { consumers[$0] != nil }
        lock.unlock()
    }

    /// Frames per second arriving from the camera, for Diagnostics.
    var frameRate: Double {
        lock.lock()
        defer { lock.unlock() }
        return measuredRate
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let frame = FrameBuffer(pixelBuffer: pixelBuffer)

        lock.lock()
        frameCount += 1
        let elapsed = Date().timeIntervalSince(countStart)
        if elapsed >= 2 {
            measuredRate = Double(frameCount) / elapsed
            frameCount = 0
            countStart = Date()
        }
        let ready = consumers.filter { !busy.contains($0.key) }
        busy.formUnion(ready.keys)
        lock.unlock()

        for (id, consumer) in ready {
            consumer.frameQueue.async {
                consumer.process(frame.pixelBuffer)
                self.finished(id)
            }
        }
    }

    private func finished(_ id: ObjectIdentifier) {
        lock.lock()
        busy.remove(id)
        lock.unlock()
    }
}
