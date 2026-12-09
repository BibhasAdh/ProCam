# ProCam

A manual photo camera for iPhone (iOS 26+): SwiftUI, AVFoundation, Swift 6.

## Features so far

- **Manual exposure.** ISO, shutter and EV each sit on a snapping dial with haptic ticks. The mode follows from what you set by hand: Auto, Shutter priority, ISO priority or Manual. Manual mode shows a live light meter.
- **Focus.** AF-C, AF-S, or manual focus with a lens-position dial. Tap to focus and meter; long-press to lock AE/AF.
- **White balance.** Auto, lock, presets, a Kelvin dial from 2000 to 10000 K, tint, and an eyedropper that sets WB from the scene.
- **Lenses.** Ultra-wide, wide and tele where the phone has them, plus the front camera and pinch zoom. On 48 MP phones there's also a **2× sensor crop**: a native 12 MP read from the middle of the sensor, like the system Camera's 2×.
- **Formats.** HEIF, JPEG, Bayer RAW (DNG), Apple ProRAW and RAW+HEIF pairs. Resolution goes up to 48 MP. You can choose speed or quality processing, and turn on responsive capture.
- **Natural mode.** In the spirit of Process Zero: one RAW frame developed in-app with no multi-frame fusion, Smart HDR, noise smoothing or sharpening, then saved as HEIF. There are Flat, Natural and Rich tone curves, and an option to keep the DNG.
- **Photo viewer.** The thumbnail opens this session's shots. Swipe between them, pinch to zoom, see exposure details, and share the full-resolution original.
- **Themes.** Classic, Graphite, Night (all red, for dark-adapted eyes), Ocean and Amber.
- **Shutter.** On-screen button, volume buttons, Camera Control click, AirPods stem click, or a 3 s / 10 s self-timer.
- **Camera Control (iPhone 16 and later).** Zoom, EV and ISO sliders.
- **Viewfinder.** Grid styles and a horizon level.
- **Presets.** Five custom slots, C1–C5.
- **Diagnostics.** An in-app screen with the active camera's capabilities, live device state and an exportable log.

See the plan for the full roadmap: Metal preview with peaking, zebras and histogram; brackets; stacking; and more.

## Building (no Mac required)

The Xcode project is generated from `project.yml` by [XcodeGen](https://github.com/yonaskolb/XcodeGen) and is not checked in.

Every push runs `.github/workflows/build.yml` on a GitHub macOS runner. It:

1. generates the project,
2. runs the unit tests on an iOS 26 simulator,
3. archives an **unsigned** `ProCam.ipa`, uploaded as the `ProCam-ipa` workflow artifact,
4. runs SwiftLint.

To build locally on a Mac:

```sh
brew install xcodegen
xcodegen generate
open ProCam.xcodeproj
```

## Installing on an iPhone from Windows

1. Download `ProCam-ipa` from the latest successful workflow run and unzip it.
2. Install [Sideloadly](https://sideloadly.io) on your PC and connect the iPhone by USB.
3. Drag `ProCam.ipa` into Sideloadly, sign in with your Apple ID and start the install.
4. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode**. Then trust your Apple ID under **Settings → General → VPN & Device Management**.

Apps signed with a free Apple ID expire after 7 days. Re-sideload the IPA to renew it.

## Project layout

```
ProCam/App          app entry, CameraModel (UI state), LevelMonitor
ProCam/Camera       CameraEngine (AVCaptureSession), capture, capabilities, exposure math
ProCam/Settings     CameraSettings (Codable), SettingsStore (current + presets)
ProCam/Storage      Photos library saving (RAW+processed pairs)
ProCam/UI           SwiftUI views: viewfinder, dials, control strip, settings
ProCam/Diagnostics  log buffer + diagnostics screen
ProCamTests         Swift Testing unit tests (pure logic; the simulator has no camera)
```
