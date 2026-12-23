import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    static let intervalOptions: [Double] = [1, 2, 3, 5, 10, 15, 30, 60, 120, 300]
    static let intervalCountOptions: [Int] = [10, 20, 30, 60, 100, 300, 0]
    static let stackDurationOptions: [Int] = [1, 2, 4, 8, 15, 30, 60]

    @Environment(CameraModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let caps = model.capabilities
        NavigationStack {
            Form {
                CaptureSettingsSections()
                LookSettingsSection()
                DriveSettingsSections()
                ExtrasSettingsSections()
                ExposureFocusSections()
                AssistSettingsSection()
                AppearanceSettingsSections()
                PresetSettingsSection()

                Section("Active camera") {
                    LabeledContent("Camera", value: caps.deviceName)
                    LabeledContent("Aperture", value: String(format: "ƒ/%.2g", caps.aperture))
                    LabeledContent("ISO", value: "\(ExposureMath.formatISO(caps.minISO))–\(ExposureMath.formatISO(caps.maxISO))")
                    LabeledContent("Shutter", value: "\(ExposureMath.formatShutter(caps.minShutter)) – \(ExposureMath.formatShutter(caps.maxShutter))")
                    LabeledContent("RAW / ProRAW", value: "\(caps.supportsBayerRAW ? "Yes" : "No") / \(caps.supportsProRAW ? "Yes" : "No")")
                    LabeledContent("Camera Control", value: caps.supportsCameraControl ? "Yes" : "No")
                    NavigationLink("Diagnostics") { DiagnosticsView() }
                }

                Section {
                    Button("Reset all settings", role: .destructive) { model.resetSettings() }
                } footer: {
                    Text("Resets camera settings. Presets, looks, the theme and your metadata stay.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Format, resolution, processing and Natural mode.
private struct CaptureSettingsSections: View {
    @Environment(CameraModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let caps = model.capabilities
        Section {
            Picker("Format", selection: $model.settings.photoFormat) {
                ForEach(caps.availableFormats, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Resolution", selection: $model.settings.megapixels) {
                ForEach(caps.photoMegapixels, id: \.self) { Text("\($0) MP").tag($0) }
            }
            Picker("Processing", selection: $model.settings.quality) {
                ForEach(QualityMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            if caps.supportsResponsiveCapture {
                Toggle("Responsive capture", isOn: $model.settings.responsiveCapture)
            }
            if caps.supportsFastCapturePrioritization {
                Toggle("Fast capture prioritization", isOn: $model.settings.fastCapturePrioritization)
                    .disabled(!model.settings.responsiveCapture)
            }
        } header: {
            Text("Capture")
        } footer: {
            Text("RAW saves an unprocessed DNG. ProRAW keeps Apple's multi-frame processing in a DNG. "
                 + "Processing sets how much the phone trades speed for image quality on HEIF and JPEG.")
        }

        if caps.supportsBayerRAW {
            Section {
                Picker("Tone curve", selection: $model.settings.naturalTone) {
                    ForEach(NaturalTone.allCases, id: \.self) { tone in
                        Text(tone.label).tag(tone)
                    }
                }
                Button(model.settings.photoFormat.isNatural ? "Natural is on" : "Use Natural") {
                    model.update { $0.photoFormat = .natural }
                }
                .disabled(model.settings.photoFormat.isNatural)
            } header: {
                Text("Natural mode")
            } footer: {
                Text("Natural skips the iPhone's computational processing: no multi-frame fusion, "
                     + "Smart HDR, noise smoothing or sharpening. ProCam develops a single RAW frame "
                     + "with a simple tone curve, and you get real grain and natural contrast. "
                     + "Choose NATURAL+RAW in the format menu to keep the DNG too. Natural images are "
                     + "12 MP, and the 2× option crops this frame, so shoot HEIF or ProRAW for 2×.")
            }
        }
    }
}

/// Metering, auto-exposure limits and focus options.
private struct ExposureFocusSections: View {
    @Environment(CameraModel.self) private var model

    private let slowestShutterOptions: [Double] = [1.0 / 60, 1.0 / 30, 1.0 / 15, 1.0 / 8, 1.0 / 4, 1.0 / 2, 1]

    var body: some View {
        @Bindable var model = model
        let caps = model.capabilities
        Section {
            Picker("Metering", selection: $model.settings.metering) {
                ForEach(MeteringMode.allCases, id: \.self) { mode in
                    Label(mode.label, systemImage: mode.symbol).tag(mode)
                }
            }
            Picker("Auto: slowest shutter", selection: $model.settings.autoSlowestShutter) {
                Text("Device default").tag(Double?.none)
                ForEach(slowestShutterOptions.filter { $0 <= caps.maxShutter }, id: \.self) { seconds in
                    Text(ExposureMath.formatShutter(seconds)).tag(Optional(seconds))
                }
            }
        } header: {
            Text("Exposure")
        } footer: {
            Text("Matrix uses the iPhone's own meter. Center-weighted and spot are measured by ProCam "
                 + "from the preview and set the exposure so that area comes out as middle gray (plus "
                 + "your EV). Tap the viewfinder to move the spot. In manual exposure they drive the meter readout.")
        }

        Section("Focus") {
            if caps.supportsSmoothAutoFocus {
                Toggle("Smooth autofocus", isOn: $model.settings.smoothAutoFocus)
            }
            if caps.supportsFocusRangeRestriction {
                Picker("Autofocus range", selection: $model.settings.focusRange) {
                    ForEach(FocusRange.allCases, id: \.self) { range in
                        Text(range.label).tag(range)
                    }
                }
            }
            Picker("Loupe in manual focus", selection: $model.settings.loupeZoom) {
                Text("Off").tag(0)
                Text("2×").tag(2)
                Text("4×").tag(4)
            }
        }
    }
}

/// Theme, grid, guides and layout.
private struct AppearanceSettingsSections: View {
    @Environment(CameraModel.self) private var model
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .classic
    @AppStorage(BottomBar.leftHandedKey) private var leftHanded = false

    var body: some View {
        @Bindable var model = model
        Section("Theme") {
            ForEach(AppTheme.allCases) { option in
                Button {
                    theme = option
                } label: {
                    HStack(spacing: 12) {
                        HStack(spacing: 3) {
                            ForEach(Array(option.swatch.enumerated()), id: \.offset) { _, color in
                                Circle().fill(color).frame(width: 14, height: 14)
                                    .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 0.5))
                            }
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black))
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.name).foregroundStyle(.primary)
                            Text(option.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if option == theme {
                            Image(systemName: "checkmark").foregroundStyle(option.accent)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(option == theme ? .isSelected : [])
            }
        }

        Section {
            Picker("Grid", selection: $model.settings.grid) {
                ForEach(GridStyle.allCases, id: \.self) { style in
                    Text(style.label).tag(style)
                }
            }
            Picker("Crop guide", selection: $model.settings.cropGuide) {
                ForEach(CropGuide.allCases, id: \.self) { guide in
                    Text(guide.label).tag(guide)
                }
            }
            Toggle("Horizon level", isOn: $model.settings.showLevel)
            Toggle("Info display", isOn: $model.settings.showInfoHUD)
            Toggle("Haptics", isOn: $model.settings.haptics)
            Toggle("Left-handed layout", isOn: $leftHanded)
        } header: {
            Text("Viewfinder")
        } footer: {
            Text("Crop guides only mark the frame; photos keep their full size. The info display shows "
                 + "exposure, battery, free storage and heat. Left-handed swaps the viewer and camera-switch buttons.")
        }
    }
}

/// C1–C5: names, summaries, delete.
private struct PresetSettingsSection: View {
    @Environment(CameraModel.self) private var model
    @State private var renamingSlot: Int?
    @State private var renameText = ""

    var body: some View {
        Section {
            ForEach(SettingsStore.presetSlots, id: \.self) { slot in
                Button {
                    renameText = model.presetNames[slot] ?? ""
                    renamingSlot = slot
                } label: {
                    HStack {
                        Text(model.presetTitle(slot)).font(.body.weight(.semibold)).foregroundStyle(.primary)
                        Spacer()
                        if let preset = model.presets[slot] {
                            Text(summary(of: preset)).font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        } else {
                            Text("Empty").foregroundStyle(.tertiary)
                        }
                    }
                }
                .accessibilityHint("Rename")
                .swipeActions {
                    if model.presets[slot] != nil {
                        Button("Delete", role: .destructive) { model.deletePreset(slot) }
                    }
                }
            }
        } header: {
            Text("Custom presets")
        } footer: {
            Text("Save presets from the stack button in the camera's top bar. Tap one here to name it; "
                 + "swipe to delete. A preset stores every camera setting, including the look and drive mode.")
        }
        .alert("Name preset", isPresented: Binding(get: { renamingSlot != nil },
                                                  set: { if !$0 { renamingSlot = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let slot = renamingSlot { model.renamePreset(slot, to: renameText) }
                renamingSlot = nil
            }
            Button("Cancel", role: .cancel) { renamingSlot = nil }
        } message: {
            Text("Shown in the presets menu, e.g. Street or Night tripod.")
        }
    }

    private func summary(of preset: CameraSettings) -> String {
        let iso = preset.isoAuto ? "ISO A" : "ISO \(ExposureMath.formatISO(preset.iso))"
        let shutter = preset.shutterAuto ? "S A" : ExposureMath.formatShutter(preset.shutter)
        let wb = preset.wbMode == .manual ? ExposureMath.formatKelvin(preset.kelvin) : "AWB"
        return "\(iso) · \(shutter) · \(wb) · \(preset.photoFormat.label)"
    }
}

/// Colour looks (3D LUTs): pick, import .cube files, delete imported ones.
private struct LookSettingsSection: View {
    @Environment(CameraModel.self) private var model
    @State private var importing = false

    var body: some View {
        @Bindable var model = model
        Section {
            Picker("Look", selection: $model.settings.lutName) {
                Text("None").tag(String?.none)
                ForEach(model.availableLooks, id: \.id) { look in
                    Text(look.name).tag(Optional(look.id))
                }
            }
            if model.settings.lutName != nil {
                Toggle("Preview in viewfinder", isOn: $model.settings.lutPreview)
            }
            Button("Import .cube file…") { importing = true }
            ForEach(LUTLibrary.importedLooks(), id: \.id) { look in
                Text(look.name)
                    .swipeActions {
                        Button("Delete", role: .destructive) { model.deleteLook(look.id) }
                    }
            }
            .id(model.lookListVersion)
        } header: {
            Text("Look")
        } footer: {
            Text("A look is a 3D colour LUT (.cube, up to 65 points). It's applied to HEIF and JPEG photos, "
                 + "including Natural; RAW files stay untouched. Graded photos don't keep depth data. "
                 + "Swipe an imported look to delete it.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .plainText]) { result in
            switch result {
            case .success(let url):
                model.importLook(from: url)
            case .failure(let error):
                model.showStatus(error.localizedDescription)
            }
        }
    }
}

/// Burst, intervalometer, focus bracket, long exposure and HDR options.
private struct DriveSettingsSections: View {
    @Environment(CameraModel.self) private var model

    private let bracketSteps: [Float] = [1.0 / 3, 2.0 / 3, 1, 2]
    private let focusSpans: [Float] = [0.05, 0.1, 0.2, 0.35, 0.5]

    var body: some View {
        @Bindable var model = model
        let caps = model.capabilities
        Section {
            Picker("Drive", selection: $model.settings.driveMode) {
                ForEach(caps.availableDriveModes, id: \.self) { mode in
                    Label(mode.label, systemImage: mode.symbol).tag(mode)
                }
            }
            .disabled(model.sequenceActive)
            Picker("Self-timer", selection: $model.settings.timer) {
                ForEach(CameraModel.timerOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) s").tag($0) }
            }

            switch model.settings.driveMode {
            case .single:
                EmptyView()
            case .burst:
                Stepper("Frames: \(model.settings.burstCount)", value: $model.settings.burstCount, in: 2...100, step: 1)
            case .bracket:
                Picker("Frames", selection: $model.settings.bracketCount) {
                    ForEach(caps.bracketCountOptions, id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("Step", selection: $model.settings.bracketStep) {
                    ForEach(bracketSteps, id: \.self) { step in
                        Text("\(ExposureMath.formatStep(step)) EV").tag(step)
                    }
                }
                Toggle("Merge to HDR", isOn: $model.settings.hdrMerge)
                if model.settings.hdrMerge {
                    Toggle("Also keep the frames", isOn: $model.settings.hdrKeepFrames)
                }
            case .focusBracket:
                Stepper("Frames: \(model.settings.focusBracketCount)", value: $model.settings.focusBracketCount, in: 2...30)
                Picker("Depth covered", selection: $model.settings.focusBracketSpan) {
                    ForEach(focusSpans, id: \.self) { span in
                        Text(spanLabel(span)).tag(span)
                    }
                }
            case .interval:
                Picker("Every", selection: $model.settings.intervalSeconds) {
                    ForEach(SettingsView.intervalOptions, id: \.self) { Text(ExposureMath.formatInterval($0)).tag($0) }
                }
                Picker("Frames", selection: $model.settings.intervalCount) {
                    ForEach(SettingsView.intervalCountOptions, id: \.self) { Text($0 == 0 ? "Until stopped" : "\($0)").tag($0) }
                }
                Toggle("Lock exposure and focus", isOn: $model.settings.intervalLockExposure)
            case .stack:
                Picker("Merge", selection: $model.settings.stackMode) {
                    ForEach(StackMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Duration", selection: $model.settings.stackSeconds) {
                    ForEach(SettingsView.stackDurationOptions, id: \.self) { Text("\($0) s").tag($0) }
                }
            }
        } header: {
            Text("Drive")
        } footer: {
            Text(footer(caps))
        }
    }

    private func spanLabel(_ span: Float) -> String {
        switch span {
        case ..<0.08: return "Very shallow"
        case ..<0.15: return "Shallow"
        case ..<0.3: return "Medium"
        case ..<0.45: return "Deep"
        default: return "Very deep"
        }
    }

    private func footer(_ caps: DeviceCapabilities) -> String {
        let s = model.settings
        switch s.driveMode {
        case .single:
            return "Press the shutter again to stop a burst, time-lapse or long exposure."
        case .burst:
            return "Shoots \(s.burstCount) photos as fast as the camera allows, with fast processing. Press again to stop early."
        case .bracket:
            var text = "One press takes \(min(s.bracketCount, caps.maxBracketCount)) frames around the metered exposure "
                + "(or your manual exposure). Brackets use fast processing, turn the flash off, and save ProRAW as Bayer RAW."
            if s.hdrMerge {
                text += " HDR merge blends the darker and brighter frames into the middle one and saves the result as HEIF."
            }
            return text
        case .focusBracket:
            return "Starts at the current focus and steps towards infinity, one photo per step. "
                + "Merge the frames in a focus-stacking app on your computer. Use a tripod."
        case .interval:
            let count = s.intervalCount == 0 ? "until you stop it" : "\(s.intervalCount) times"
            return "Takes a photo every \(ExposureMath.formatInterval(s.intervalSeconds)), \(count). The screen stays on. "
                + "Locking keeps exposure and focus from the first frame, so the sequence doesn't flicker."
        case .stack:
            return "Shoots continuously for \(s.stackSeconds) s with exposure locked and merges the frames into one HEIF. "
                + "Silky smooths water and crowds, light trails keeps the brightest pixels, and night aligns hand-held "
                + "frames to cut noise. Use a tripod for silky and light trails."
        }
    }
}

/// Live Photo, depth, and the metadata profile.
private struct ExtrasSettingsSections: View {
    @Environment(CameraModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let caps = model.capabilities
        if caps.supportsLivePhoto || caps.supportsDepthCapture || model.settings.depthCapture {
            Section {
                if caps.supportsLivePhoto {
                    Toggle("Live Photo", isOn: $model.settings.livePhoto)
                }
                if caps.supportsDepthCapture || model.settings.depthCapture {
                    Toggle("Depth & portrait mattes", isOn: $model.settings.depthCapture)
                }
            } header: {
                Text("Extras")
            } footer: {
                Text("Live Photo applies to HEIF and JPEG single shots only. Depth switches to a depth-capable camera "
                     + "and embeds depth plus hair, skin, teeth, glasses and sky mattes in HEIF photos. "
                     + "It isn't available on every lens.")
            }
        }

        Section {
            Toggle("Geotag photos", isOn: $model.profile.geotag)
            TextField("Artist", text: $model.profile.artist)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            TextField("Copyright", text: $model.profile.copyright)
                .autocorrectionDisabled()
        } header: {
            Text("Metadata")
        } footer: {
            Text("Written into every HEIF, JPEG and DNG. Presets don't change these. "
                 + "Example copyright: © 2026 Your Name")
        }
    }
}

/// Focus peaking, zebras, false colour and the histogram.
private struct AssistSettingsSection: View {
    @Environment(CameraModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            Picker("Focus peaking", selection: $model.settings.peaking) {
                ForEach(PeakingMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if model.settings.peaking != .off {
                Picker("Peaking colour", selection: $model.settings.peakingColor) {
                    ForEach(PeakingColor.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Peaking sensitivity", selection: $model.settings.peakingSensitivity) {
                    ForEach(PeakingSensitivity.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Toggle("Zebras", isOn: $model.settings.zebras)
            if model.settings.zebras {
                Stepper("Zebra level: \(model.settings.zebraThreshold) %", value: $model.settings.zebraThreshold, in: 70...100)
            }
            Toggle("False colour", isOn: $model.settings.falseColor)
            Picker("Histogram", selection: $model.settings.histogram) {
                ForEach(HistogramStyle.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        } header: {
            Text("Assists")
        } footer: {
            Text("Peaking outlines sharp edges. Zebras stripe areas at or above the level. False colour maps brightness: "
                 + "purple and blue are near black, green is middle gray, pink is one stop over (skin), yellow is near "
                 + "clipping and red is clipped. The histogram's edge bars light up when shadows or highlights clip.")
        }
    }
}
