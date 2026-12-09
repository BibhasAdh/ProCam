import SwiftUI
import UIKit

@main
struct ProCamApp: App {
    @State private var model = CameraModel()
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .classic

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .environment(\.theme, theme)
                .tint(theme.accent)
                .preferredColorScheme(.dark)
        }
    }
}

struct ContentView: View {
    @Environment(CameraModel.self) private var model

    var body: some View {
        Group {
            if CameraModel.isRunningTests {
                Color.black
            } else {
                switch model.cameraAuthorization {
                case .authorized:
                    CameraView()
                case .notDetermined:
                    Color.black
                default:
                    PermissionDeniedView()
                }
            }
        }
        .task { await model.prepare() }
    }
}

struct PermissionDeniedView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 44))
            Text("Camera access is off")
                .font(.title2.weight(.semibold))
            Text("ProCam needs the camera to take photos. Turn on Camera access for ProCam in Settings.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
