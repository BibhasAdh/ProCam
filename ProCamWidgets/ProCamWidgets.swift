import AppIntents
import SwiftUI
import WidgetKit

@main
struct ProCamWidgets: WidgetBundle {
    var body: some Widget {
        ProCamCaptureControl()
    }
}

/// A Control Center, Lock Screen and Action button control that opens the camera.
struct ProCamCaptureControl: ControlWidget {
    static let kind = "com.procam.app.capture-control"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ProCamCaptureIntent()) {
                Label("ProCam", systemImage: "camera.aperture")
            }
        }
        .displayName("ProCam")
        .description("Opens the ProCam camera, also from the Lock Screen.")
    }
}
