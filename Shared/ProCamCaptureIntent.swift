import AppIntents
import Foundation

/// Opens ProCam's camera from a control: Control Center, the Lock Screen or the Action button.
/// When the phone is locked, the system runs the Lock Screen capture extension instead of the
/// app. This file is built into the app, the widget extension and the capture extension.
struct ProCamCaptureIntent: CameraCaptureIntent {
    typealias AppContext = ProCamCaptureContext

    static var title: LocalizedStringResource { "Open ProCam" }
    static var description: IntentDescription { IntentDescription("Opens the ProCam camera.") }

    @MainActor
    func perform() async throws -> some IntentResult {
        .result()
    }
}

/// Context the capture extension and the app could share. Nothing is shared yet.
struct ProCamCaptureContext: Codable, Sendable {}
