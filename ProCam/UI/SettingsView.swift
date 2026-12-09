import SwiftUI

struct SettingsView: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.dismiss) private var dismiss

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
