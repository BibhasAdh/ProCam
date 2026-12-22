import SwiftUI

struct TopBar: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 16) {
            if model.capabilities.supportsFlash {
                Menu {
                    Picker("Flash", selection: $model.settings.flash) {
                        ForEach(FlashSetting.allCases, id: \.self) { flash in
                            Label(flash.label, systemImage: flash.symbol).tag(flash)
                        }
                    }
                } label: {
                    Image(systemName: model.settings.flash.symbol)
                        .foregroundStyle(model.settings.flash == .off ? theme.foreground : theme.accent)
                        .frame(width: 28, height: 28)
                }
                .accessibilityLabel("Flash \(model.settings.flash.label)")
            }

            Menu {
                Picker("Format", selection: $model.settings.photoFormat) {
                    ForEach(model.capabilities.availableFormats, id: \.self) { format in
                        Text(format.label).tag(format)
                    }
                }
            } label: {
                TagBadge(text: model.effectiveFormat.label, highlighted: model.effectiveFormat.rawKind != .none)
            }
            .accessibilityLabel("Photo format \(model.effectiveFormat.label)")

            TagBadge(text: model.settings.exposureMode.shortLabel, highlighted: model.settings.exposureMode != .auto)

            if model.isSensorCropActive {
                TagBadge(text: "12MP CROP", highlighted: true)
            }

            if model.aeafLocked {
                TagBadge(text: "AE/AF L", highlighted: true)
            }

            Spacer(minLength: 0)

            if model.capabilities.maxBracketCount >= 2 || model.capabilities.supportsLivePhoto {
                Menu {
                    if model.capabilities.maxBracketCount >= 2 {
                        Picker("Drive", selection: $model.settings.driveMode) {
                            ForEach(DriveMode.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        if model.settings.driveMode == .bracket {
                            Picker("Frames", selection: $model.settings.bracketCount) {
                                ForEach(model.capabilities.bracketCountOptions, id: \.self) { Text("\($0) frames").tag($0) }
                            }
                        }
                    }
                    if model.capabilities.supportsLivePhoto {
                        Toggle("Live Photo", isOn: $model.settings.livePhoto)
                    }
                } label: {
                    driveLabel
                }
                .accessibilityLabel("Drive mode")
            }

            Button {
                model.cycleTimer()
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "timer")
                    if model.settings.timer > 0 {
                        Text("\(model.settings.timer)s")
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                }
                .foregroundStyle(model.settings.timer > 0 ? theme.accent : theme.foreground)
            }
            .accessibilityLabel("Self-timer")

            Menu {
                Section("Recall") {
                    ForEach(SettingsStore.presetSlots, id: \.self) { slot in
                        Button("C\(slot)") { model.recallPreset(slot) }
                            .disabled(model.presets[slot] == nil)
                    }
                }
                Section("Save current settings as") {
                    ForEach(SettingsStore.presetSlots, id: \.self) { slot in
                        Button("C\(slot)\(model.presets[slot] == nil ? "" : " (replace)")") { model.savePreset(slot) }
                    }
                }
            } label: {
                Image(systemName: "square.stack.3d.up")
            }
            .accessibilityLabel("Custom presets")

            Button {
                model.showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Settings")
        }
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(theme.foreground)
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    @ViewBuilder private var driveLabel: some View {
        if model.settings.driveMode == .bracket {
            TagBadge(text: "BKT \(min(model.settings.bracketCount, model.capabilities.maxBracketCount))", highlighted: true)
        } else {
            let live = model.settings.livePhoto && model.capabilities.allowsLivePhoto(with: model.effectiveFormat)
            Image(systemName: live ? "livephoto" : "livephoto.slash")
                .foregroundStyle(live ? theme.accent : theme.foreground)
                .frame(width: 28, height: 28)
        }
    }
}
