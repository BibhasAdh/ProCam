import SwiftUI

/// The bottom row of chips: ISO · SHUTTER · EV · WB · FOCUS.
/// Tap a chip to open its dial. Long-press to switch between auto and manual.
struct ControlStrip: View {
    var body: some View {
        HStack(spacing: 6) {
            ForEach(ControlKind.allCases) { kind in
                ControlChip(kind: kind)
            }
        }
    }
}

struct ControlChip: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme
    let kind: ControlKind

    var body: some View {
        let selected = model.selectedControl == kind
        let isAuto = model.isAuto(kind)
        VStack(spacing: 2) {
            Text(model.chipTitle(kind))
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(theme.secondary)
            Text(model.chipValue(kind))
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(isAuto ? theme.foreground : theme.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(selected ? theme.selectedFill : theme.chipFill)
        )
        .overlay(alignment: .topTrailing) {
            if isAuto && kind != .ev {
                Text("A")
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(theme.onAccent)
                    .frame(width: 11, height: 11)
                    .background(Circle().fill(theme.foreground.opacity(0.85)))
                    .offset(x: -3, y: 3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedControl = selected ? nil : kind
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            model.toggleAuto(kind)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: isAuto) { _, _ in model.settings.haptics }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.accessibilityName(kind))
        .accessibilityValue(model.chipValue(kind) + (isAuto && kind != .ev ? ", auto" : ""))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Double-tap to adjust. Use the actions to switch between auto and manual.")
        .accessibilityAction(named: isAuto ? "Switch to manual" : "Switch to auto") { model.toggleAuto(kind) }
    }
}

// MARK: - Dial panel

struct DialPanel: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme
    let kind: ControlKind

    var body: some View {
        VStack(spacing: 6) {
            header
            dial
            if kind == .whiteBalance {
                tintRow
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14).fill(theme.panelFill))
        .padding(.horizontal, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            switch kind {
            case .iso:
                Pill(title: "AUTO", isOn: model.settings.isoAuto) { model.toggleAuto(.iso) }
                meterReadout
            case .shutter:
                Pill(title: "AUTO", isOn: model.settings.shutterAuto) { model.toggleAuto(.shutter) }
                meterReadout
            case .ev:
                Pill(title: "RESET") { model.resetEV() }
                if model.settings.exposureMode == .manual {
                    Text("Manual exposure. EV shows the meter.")
                        .font(.caption2)
                        .foregroundStyle(theme.secondary)
                }
            case .whiteBalance:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Pill(title: "AWB", isOn: model.settings.wbMode == .auto) { model.setWhiteBalanceMode(.auto) }
                        Pill(title: "LOCK", isOn: model.settings.wbMode == .locked) { model.setWhiteBalanceMode(.locked) }
                        Pill(systemImage: "eyedropper") { model.measureWhiteBalance() }
                            .accessibilityLabel("Measure white balance from scene")
                        ForEach(WhiteBalancePreset.allCases) { preset in
                            Pill(title: preset.label, isOn: model.isActivePreset(preset)) { model.applyPreset(preset) }
                        }
                    }
                }
            case .focus:
                ForEach(FocusMode.allCases, id: \.self) { mode in
                    Pill(title: mode.label, isOn: model.settings.focusMode == mode) { model.setFocusMode(mode) }
                        .disabled(mode == .manual && !model.capabilities.supportsManualFocus)
                }
                Pill(title: "∞") { model.focusAtInfinity() }
                    .disabled(!model.capabilities.supportsManualFocus)
                    .accessibilityLabel("Focus at infinity")
                if model.settings.focusMode == .manual {
                    Pill(title: model.settings.loupeZoom > 1 ? "LOUPE \(model.settings.loupeZoom)×" : "LOUPE",
                         isOn: model.settings.loupeZoom > 1) { model.cycleLoupe() }
                        .accessibilityLabel("Focus loupe")
                        .accessibilityValue(model.settings.loupeZoom > 1 ? "\(model.settings.loupeZoom) times" : "Off")
                }
            }
            Spacer(minLength: 0)
            Text(model.chipValue(kind))
                .font(.system(.headline, design: .monospaced))
                .foregroundStyle(theme.accent)
        }
    }

    @ViewBuilder private var meterReadout: some View {
        if model.settings.exposureMode == .manual {
            let offset = model.meterOffset
            Text("METER \(ExposureMath.formatEV(offset))")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(abs(offset) < 0.35 ? theme.positive : theme.warning)
        }
    }

    // MARK: Dial

    @ViewBuilder private var dial: some View {
        let haptics = model.settings.haptics
        switch kind {
        case .iso:
            let stops = model.capabilities.isoStops
            DialScrubber(
                count: stops.count,
                index: ExposureMath.nearestIndex(of: model.displayedISO, in: stops, logarithmic: true),
                majorOffset: ExposureMath.nearestIndex(of: Float(100), in: stops, logarithmic: true) % 3,
                haptics: haptics,
                isEnabled: model.capabilities.supportsCustomExposure,
                accessibilityTitle: model.accessibilityName(kind),
                label: { ExposureMath.formatISO(stops[$0]) },
                onSelect: { model.setISO(stops[$0]) }
            )
        case .shutter:
            let stops = model.capabilities.shutterStops
            DialScrubber(
                count: stops.count,
                index: ExposureMath.nearestIndex(of: model.displayedShutter, in: stops, logarithmic: true),
                majorOffset: ExposureMath.nearestIndex(of: 1.0 / 125, in: stops, logarithmic: true) % 3,
                haptics: haptics,
                isEnabled: model.capabilities.supportsCustomExposure,
                accessibilityTitle: model.accessibilityName(kind),
                label: { ExposureMath.formatShutter(stops[$0]) },
                onSelect: { model.setShutter(stops[$0]) }
            )
        case .ev:
            let stops = model.capabilities.evStops
            DialScrubber(
                count: stops.count,
                index: ExposureMath.nearestIndex(of: model.settings.evBias, in: stops),
                majorOffset: ExposureMath.nearestIndex(of: Float(0), in: stops) % 3,
                haptics: haptics,
                isEnabled: model.settings.exposureMode != .manual,
                accessibilityTitle: model.accessibilityName(kind),
                label: { ExposureMath.formatEV(stops[$0]) },
                onSelect: { model.setEV(stops[$0]) }
            )
        case .whiteBalance:
            let stops = ExposureMath.kelvinStops
            DialScrubber(
                count: stops.count,
                index: ExposureMath.nearestIndex(of: model.displayedKelvin, in: stops),
                majorEvery: 5,
                haptics: haptics,
                isEnabled: model.capabilities.supportsManualWhiteBalance,
                accessibilityTitle: model.accessibilityName(kind),
                label: { "\(Int(stops[$0]))" },
                onSelect: { model.setKelvin(stops[$0]) }
            )
        case .focus:
            let steps = ExposureMath.focusStepCount
            DialScrubber(
                count: steps,
                index: Int((model.displayedLensPosition * Float(steps - 1)).rounded()),
                majorEvery: 10,
                haptics: haptics,
                isEnabled: model.capabilities.supportsManualFocus,
                accessibilityTitle: model.accessibilityName(kind),
                label: { $0 == steps - 1 ? "∞" : "\($0)" },
                onSelect: { model.setLensPosition(Float($0) / Float(steps - 1)) }
            )
        }
    }

    private var tintRow: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Text("TINT")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.secondary)
            Slider(value: $model.tint, in: -150...150, step: 1)
                .tint(theme.accent)
            Text("\(Int(model.settings.tint))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(theme.foreground)
                .frame(width: 36, alignment: .trailing)
        }
    }
}
