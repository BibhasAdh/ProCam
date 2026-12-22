import SwiftUI

struct SettingsView: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .classic

    private let slowestShutterOptions: [Double] = [1.0 / 60, 1.0 / 30, 1.0 / 15, 1.0 / 8, 1.0 / 4, 1.0 / 2, 1]

    var body: some View {
        @Bindable var model = model
        let caps = model.capabilities
        NavigationStack {
            Form {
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

                ExtrasSettingsSections()

                Section("Exposure") {
                    Picker("Auto: slowest shutter", selection: $model.settings.autoSlowestShutter) {
                        Text("Device default").tag(Double?.none)
                        ForEach(slowestShutterOptions.filter { $0 <= caps.maxShutter }, id: \.self) { seconds in
                            Text(ExposureMath.formatShutter(seconds)).tag(Optional(seconds))
                        }
                    }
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
                }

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
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.name).foregroundStyle(.primary)
                                    Text(option.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if option == theme {
                                    Image(systemName: "checkmark").foregroundStyle(option.accent)
                                }
                            }
                        }
                    }
                }

                Section("Viewfinder") {
                    Picker("Grid", selection: $model.settings.grid) {
                        ForEach(GridStyle.allCases, id: \.self) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    Toggle("Horizon level", isOn: $model.settings.showLevel)
                    Toggle("Haptics", isOn: $model.settings.haptics)
                }

                Section {
                    ForEach(SettingsStore.presetSlots, id: \.self) { slot in
                        HStack {
                            Text("C\(slot)").font(.body.monospaced().weight(.semibold))
                            Spacer()
                            if let preset = model.presets[slot] {
                                Text(summary(of: preset)).font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("Empty").foregroundStyle(.tertiary)
                            }
                        }
                        .swipeActions {
                            if model.presets[slot] != nil {
                                Button("Delete", role: .destructive) { model.deletePreset(slot) }
                            }
                        }
                    }
                } header: {
                    Text("Custom presets")
                } footer: {
                    Text("Save presets from the stack button in the camera's top bar.")
                }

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

    private func summary(of preset: CameraSettings) -> String {
        let iso = preset.isoAuto ? "ISO A" : "ISO \(ExposureMath.formatISO(preset.iso))"
        let shutter = preset.shutterAuto ? "S A" : ExposureMath.formatShutter(preset.shutter)
        let wb = preset.wbMode == .manual ? ExposureMath.formatKelvin(preset.kelvin) : "AWB"
        return "\(iso) · \(shutter) · \(wb) · \(preset.photoFormat.label)"
    }
}

/// Drive mode, bracketing, Live Photo, depth, and the metadata profile.
private struct ExtrasSettingsSections: View {
    @Environment(CameraModel.self) private var model

    private let bracketSteps: [Float] = [1.0 / 3, 2.0 / 3, 1, 2]

    var body: some View {
        @Bindable var model = model
        let caps = model.capabilities
        Section {
            Picker("Drive", selection: $model.settings.driveMode) {
                ForEach(DriveMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .disabled(caps.maxBracketCount < 2)
            if model.settings.driveMode == .bracket {
                Picker("Frames", selection: $model.settings.bracketCount) {
                    ForEach(caps.bracketCountOptions, id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("Step", selection: $model.settings.bracketStep) {
                    ForEach(bracketSteps, id: \.self) { step in
                        Text("\(ExposureMath.formatStep(step)) EV").tag(step)
                    }
                }
            }
            if caps.supportsLivePhoto {
                Toggle("Live Photo", isOn: $model.settings.livePhoto)
            }
            if caps.supportsDepthCapture || model.settings.depthCapture {
                Toggle("Depth & portrait mattes", isOn: $model.settings.depthCapture)
            }
        } header: {
            Text("Drive & extras")
        } footer: {
            Text(driveFooter(caps))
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

    private func driveFooter(_ caps: DeviceCapabilities) -> String {
        var parts: [String] = []
        if model.settings.driveMode == .bracket {
            parts.append("One press takes \(min(model.settings.bracketCount, caps.maxBracketCount)) frames "
                         + "around the metered exposure (or your manual exposure), each saved as its own photo. "
                         + "Brackets use fast processing, turn the flash off, and save ProRAW as Bayer RAW.")
        }
        if model.settings.livePhoto {
            parts.append("Live Photo applies to HEIF and JPEG single shots only.")
        }
        if model.settings.depthCapture {
            parts.append("Depth switches to a depth-capable camera and embeds depth plus hair, skin, teeth, "
                         + "glasses and sky mattes in HEIF photos. It isn't available on every lens.")
        }
        return parts.isEmpty ? "Bracketing, Live Photo and depth capture." : parts.joined(separator: " ")
    }
}
