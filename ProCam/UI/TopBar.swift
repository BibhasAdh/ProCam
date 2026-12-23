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

            if model.system.isHot || model.system.isLowStorage {
                Image(systemName: model.system.isHot ? "thermometer.high" : "externaldrive.badge.exclamationmark")
                    .foregroundStyle(theme.warning)
                    .accessibilityLabel(model.system.isHot ? "Phone is hot" : "Storage almost full")
            }

            Spacer(minLength: 0)

            Menu {
                Picker("Drive", selection: $model.settings.driveMode) {
                    ForEach(model.capabilities.availableDriveModes, id: \.self) { mode in
                        Label(mode.label, systemImage: mode.symbol).tag(mode)
                    }
                }
                driveOptions
                if model.capabilities.supportsLivePhoto {
                    Section {
                        Toggle("Live Photo", isOn: $model.settings.livePhoto)
                    }
                }
            } label: {
                driveLabel
            }
            .disabled(model.sequenceActive)
            .accessibilityLabel("Drive mode")
            .accessibilityValue(model.settings.driveMode.label)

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
            .accessibilityValue(model.settings.timer > 0 ? "\(model.settings.timer) seconds" : "Off")

            Menu {
                Section("Recall") {
                    ForEach(SettingsStore.presetSlots, id: \.self) { slot in
                        Button(model.presetTitle(slot)) { model.recallPreset(slot) }
                            .disabled(model.presets[slot] == nil)
                    }
                }
                Section("Save current settings as") {
                    ForEach(SettingsStore.presetSlots, id: \.self) { slot in
                        Button(model.presetTitle(slot) + (model.presets[slot] == nil ? "" : " (replace)")) { model.savePreset(slot) }
                    }
                }
            } label: {
                if let slot = model.activePresetSlot {
                    TagBadge(text: "C\(slot)", highlighted: true)
                } else {
                    Image(systemName: "square.stack.3d.up")
                }
            }
            .accessibilityLabel("Custom presets")
            .accessibilityValue(model.activePresetSlot.map { model.presetTitle($0) } ?? "None active")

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

    /// Quick options for the current drive mode. The rest are in Settings.
    @ViewBuilder private var driveOptions: some View {
        @Bindable var model = model
        switch model.settings.driveMode {
        case .single:
            EmptyView()
        case .burst:
            Picker("Frames", selection: $model.settings.burstCount) {
                ForEach([5, 10, 20, 30, 50], id: \.self) { Text("\($0) frames").tag($0) }
            }
        case .bracket:
            Picker("Frames", selection: $model.settings.bracketCount) {
                ForEach(model.capabilities.bracketCountOptions, id: \.self) { Text("\($0) frames").tag($0) }
            }
            Toggle("Merge to HDR", isOn: $model.settings.hdrMerge)
        case .focusBracket:
            Picker("Frames", selection: $model.settings.focusBracketCount) {
                ForEach([3, 5, 8, 10, 15], id: \.self) { Text("\($0) frames").tag($0) }
            }
        case .interval:
            Picker("Every", selection: $model.settings.intervalSeconds) {
                ForEach(SettingsView.intervalOptions, id: \.self) { Text(ExposureMath.formatInterval($0)).tag($0) }
            }
            Picker("Frames", selection: $model.settings.intervalCount) {
                ForEach(SettingsView.intervalCountOptions, id: \.self) { Text($0 == 0 ? "Until stopped" : "\($0) frames").tag($0) }
            }
        case .stack:
            Picker("Merge", selection: $model.settings.stackMode) {
                ForEach(StackMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Duration", selection: $model.settings.stackSeconds) {
                ForEach(SettingsView.stackDurationOptions, id: \.self) { Text("\($0) s").tag($0) }
            }
        }
    }

    @ViewBuilder private var driveLabel: some View {
        if let badge = model.driveBadge {
            TagBadge(text: badge, highlighted: true)
        } else {
            let live = model.settings.livePhoto && model.capabilities.allowsLivePhoto(with: model.effectiveFormat)
            Image(systemName: live ? "livephoto" : "livephoto.slash")
                .foregroundStyle(live ? theme.accent : theme.foreground)
                .frame(width: 28, height: 28)
        }
    }
}
