import SwiftUI

struct GridOverlay: View {
    @Environment(\.theme) private var theme
    let style: GridStyle

    var body: some View {
        let lineColor = theme.overlayLine
        Canvas { context, size in
            var path = Path()
            func vertical(_ fraction: CGFloat) {
                path.move(to: CGPoint(x: fraction * size.width, y: 0))
                path.addLine(to: CGPoint(x: fraction * size.width, y: size.height))
            }
            func horizontal(_ fraction: CGFloat) {
                path.move(to: CGPoint(x: 0, y: fraction * size.height))
                path.addLine(to: CGPoint(x: size.width, y: fraction * size.height))
            }
            switch style {
            case .none:
                break
            case .thirds:
                for f: CGFloat in [1.0 / 3, 2.0 / 3] { vertical(f); horizontal(f) }
            case .golden:
                for f: CGFloat in [0.382, 0.618] { vertical(f); horizontal(f) }
            case .quarters:
                for f: CGFloat in [0.25, 0.5, 0.75] { vertical(f); horizontal(f) }
            case .square:
                let side = min(size.width, size.height)
                path.addRect(CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side))
            case .crosshair:
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                path.move(to: CGPoint(x: center.x - 12, y: center.y))
                path.addLine(to: CGPoint(x: center.x + 12, y: center.y))
                path.move(to: CGPoint(x: center.x, y: center.y - 12))
                path.addLine(to: CGPoint(x: center.x, y: center.y + 12))
            case .diagonals:
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.move(to: CGPoint(x: size.width, y: 0))
                path.addLine(to: CGPoint(x: 0, y: size.height))
            }
            context.stroke(path, with: .color(lineColor), lineWidth: 0.5)
        }
    }
}

/// Dims the frame outside a target aspect ratio.
struct CropGuideOverlay: View {
    @Environment(\.theme) private var theme
    let guide: CropGuide

    var body: some View {
        if let ratio = guide.ratio {
            let lineColor = theme.overlayLine
            Canvas { context, size in
                let rect = AssistMath.cropGuideRect(ratio: ratio, in: size)
                var dim = Path(CGRect(origin: .zero, size: size))
                dim.addRect(rect)
                context.fill(dim, with: .color(.black.opacity(0.45)), style: FillStyle(eoFill: true))
                context.stroke(Path(rect), with: .color(lineColor), lineWidth: 1)
            }
        }
    }
}

/// Peaking, zebra and false-colour pixels from the assist analyzer, stretched like the preview.
struct AssistOverlayLayer: View {
    @Environment(CameraModel.self) private var model

    var body: some View {
        if let overlay = model.assistFrame?.overlay {
            Image(decorative: overlay, scale: 1)
                .resizable()
                .interpolation(.low)
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
    }
}

/// Histogram, waveform and the info HUD in the viewfinder's top-left corner.
struct AssistReadouts: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let style = model.settings.histogram
        VStack(alignment: .leading, spacing: 6) {
            if style == .waveform, let waveform = model.assistFrame?.waveform {
                Image(decorative: waveform, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: 128, height: 64)
                    .background(Color.black.opacity(0.45))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(theme.foreground.opacity(0.25), lineWidth: 0.5))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("Waveform")
            } else if style == .luma || style == .rgb, let histogram = model.assistFrame?.histogram {
                HistogramView(histogram: histogram, rgb: style == .rgb)
                    .frame(width: 128, height: 56)
            }
            if model.settings.metering != .matrix, let meter = model.meterReading {
                Label(ExposureMath.formatEV(meter), systemImage: model.settings.metering.symbol)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.foreground)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.5)))
                    .accessibilityLabel("Meter \(ExposureMath.formatEV(meter)) EV")
            }
            if model.settings.showInfoHUD {
                InfoHUD()
            }
        }
        .allowsHitTesting(false)
    }
}

struct HistogramView: View {
    @Environment(\.theme) private var theme
    let histogram: HistogramData
    var rgb = false

    var body: some View {
        Canvas { context, size in
            func curve(_ bins: [Float]) -> Path {
                var path = Path()
                guard bins.count > 1 else { return path }
                path.move(to: CGPoint(x: 0, y: size.height))
                for (index, value) in bins.enumerated() {
                    let x = size.width * CGFloat(index) / CGFloat(bins.count - 1)
                    path.addLine(to: CGPoint(x: x, y: size.height * (1 - CGFloat(value))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                return path
            }
            if rgb {
                context.blendMode = .plusLighter
                context.fill(curve(histogram.red), with: .color(.red.opacity(0.6)))
                context.fill(curve(histogram.green), with: .color(.green.opacity(0.6)))
                context.fill(curve(histogram.blue), with: .color(.blue.opacity(0.7)))
                context.blendMode = .normal
            } else {
                context.fill(curve(histogram.luma), with: .color(theme.foreground.opacity(0.75)))
            }
            // Clipping warnings at either end.
            if histogram.clippedShadows {
                context.fill(Path(CGRect(x: 0, y: 0, width: 3, height: size.height)), with: .color(.blue))
            }
            if histogram.clippedHighlights {
                context.fill(Path(CGRect(x: size.width - 3, y: 0, width: 3, height: size.height)), with: .color(.red))
            }
        }
        .background(Color.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(theme.foreground.opacity(0.25), lineWidth: 0.5))
        .accessibilityElement()
        .accessibilityLabel("Histogram")
        .accessibilityValue(clippingDescription)
    }

    private var clippingDescription: String {
        switch (histogram.clippedShadows, histogram.clippedHighlights) {
        case (true, true): return "Shadows and highlights clipped"
        case (true, false): return "Shadows clipped"
        case (false, true): return "Highlights clipped"
        case (false, false): return "No clipping"
        }
    }
}

/// Exposure, format, battery, storage and heat in one line.
struct InfoHUD: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let system = model.system
        let s = model.settings
        VStack(alignment: .leading, spacing: 2) {
            Text("ISO \(ExposureMath.formatISO(model.displayedISO)) · \(ExposureMath.formatShutter(model.displayedShutter)) · "
                 + "\(ExposureMath.formatKelvin(model.displayedKelvin)) · \(model.effectiveFormat.label)")
            HStack(spacing: 6) {
                if let battery = system.battery {
                    Label("\(Int((battery * 100).rounded()))%", systemImage: "battery.50percent")
                        .foregroundStyle(system.isLowBattery ? theme.warning : theme.foreground)
                }
                if let free = system.freeBytes {
                    Label(ByteCountFormatter.string(fromByteCount: free, countStyle: .file), systemImage: "internaldrive")
                        .foregroundStyle(system.isLowStorage ? theme.warning : theme.foreground)
                }
                Label(system.thermalLabel, systemImage: "thermometer.medium")
                    .foregroundStyle(system.isHot ? theme.warning : theme.foreground)
                if let look = s.lutName {
                    Label(LUTLibrary.displayName(look), systemImage: "camera.filters")
                }
            }
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .labelStyle(CompactLabelStyle())
        .foregroundStyle(theme.foreground)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.5)))
        .accessibilityElement(children: .combine)
    }
}

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon
            configuration.title
        }
    }
}

/// Magnified view of the focus point while focusing manually.
struct LoupeView: View {
    @Environment(CameraModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let loupe = model.assistFrame?.loupe {
            Image(decorative: loupe, scale: 1)
                .resizable()
                .scaledToFill()
                .frame(width: 150, height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.accent, lineWidth: 1.5))
                .overlay(alignment: .bottomTrailing) {
                    Text("\(model.settings.loupeZoom)×")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 4)
                        .background(Capsule().fill(theme.accent))
                        .padding(5)
                }
                .shadow(radius: 6)
                .allowsHitTesting(false)
                .accessibilityLabel("Focus loupe")
        }
    }
}

/// Where the spot meter reads.
struct SpotMarker: View {
    @Environment(\.theme) private var theme
    let point: CGPoint

    var body: some View {
        GeometryReader { geometry in
            let radius = min(geometry.size.width, geometry.size.height) * 0.06
            Circle()
                .stroke(theme.accent.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(width: radius * 2, height: radius * 2)
                .position(x: point.x * geometry.size.width, y: point.y * geometry.size.height)
        }
        .allowsHitTesting(false)
    }
}

/// Artificial horizon. The long line stays parallel to the real horizon and turns green
/// within 1° of level. The short marks show the screen's own axis.
struct LevelOverlay: View {
    @Environment(\.theme) private var theme
    let roll: Double

    var body: some View {
        let quarter = Double.pi / 2
        let snapped = (roll / quarter).rounded() * quarter
        let deviation = roll - snapped
        let isLevel = abs(deviation) < .pi / 180
        ZStack {
            HStack(spacing: 120) {
                Rectangle().frame(width: 18, height: 1)
                Rectangle().frame(width: 18, height: 1)
            }
            .foregroundStyle(theme.foreground.opacity(0.6))
            .rotationEffect(.radians(-snapped))

            Rectangle()
                .fill(isLevel ? theme.positive : theme.foreground.opacity(0.85))
                .frame(width: 110, height: isLevel ? 2 : 1)
                .rotationEffect(.radians(-roll))
        }
        .animation(.linear(duration: 0.08), value: roll)
    }
}

/// Framing Assist drawing: dims everything outside the suggested framing, marks the subject,
/// and shows the scene's horizon when it's tilted.
struct FramingAssistOverlay: View {
    @Environment(\.theme) private var theme
    let overlay: FramingOverlay

    var body: some View {
        ZStack {
            if !overlay.looksGood {
                let crop = overlay.crop
                Canvas { context, size in
                    var path = Path(CGRect(origin: .zero, size: size))
                    path.addRect(crop)
                    context.fill(path, with: .color(.black.opacity(0.4)), style: FillStyle(eoFill: true))
                }
                Rectangle()
                    .stroke(theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                    .frame(width: crop.width, height: crop.height)
                    .position(x: crop.midX, y: crop.midY)
            }
            if let subject = overlay.subject {
                SubjectCorners()
                    .stroke(subjectColor, lineWidth: overlay.subjectPinned ? 2.5 : 1.5)
                    .frame(width: subject.width, height: subject.height)
                    .position(x: subject.midX, y: subject.midY)
            }
            if let degrees = overlay.horizonScreenDegrees {
                Rectangle()
                    .fill(theme.accent.opacity(0.8))
                    .frame(width: 260, height: 1)
                    .rotationEffect(.degrees(degrees))
            }
        }
        .animation(.easeOut(duration: 0.35), value: overlay)
    }

    private var subjectColor: Color {
        if overlay.looksGood { return theme.positive }
        return overlay.subjectPinned ? theme.accent : theme.foreground.opacity(0.85)
    }
}

/// Corner brackets around the detected subject.
struct SubjectCorners: Shape {
    func path(in rect: CGRect) -> Path {
        let length = min(18, min(rect.width, rect.height) / 3)
        var path = Path()
        for corner in [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)] {
            let dx: CGFloat = corner.x == rect.minX ? length : -length
            let dy: CGFloat = corner.y == rect.minY ? length : -length
            path.move(to: CGPoint(x: corner.x + dx, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy))
        }
        return path
    }
}

/// Framing Assist instruction, score, and the button that zooms to the suggestion.
struct FramingGuidePill: View {
    @Environment(\.theme) private var theme
    let overlay: FramingOverlay
    let onApply: () -> Void
    let onUnpin: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: overlay.symbol)
                .foregroundStyle(overlay.looksGood ? theme.positive : theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(overlay.message)
                    .font(.system(size: 13, weight: .semibold))
                if let detail = detailText {
                    Text(detail)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(theme.foreground.opacity(0.7))
                }
            }
            if overlay.canApply {
                Button("Apply", action: onApply)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(theme.accent))
            }
            if overlay.subjectPinned {
                Button(action: onUnpin) {
                    Label("Auto", systemImage: "scope")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .overlay(Capsule().stroke(theme.foreground.opacity(0.5), lineWidth: 1))
                }
                .accessibilityLabel("Detect subject automatically")
            }
        }
        .foregroundStyle(theme.foreground)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.black.opacity(0.6)))
        .animation(.snappy(duration: 0.2), value: overlay.message)
    }

    private var detailText: String? {
        let parts = [overlay.subjectPinned ? "Subject locked" : nil,
                     overlay.scoreText.map { "Score \($0)" },
                     overlay.horizonText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct FocusReticle: View {
    @Environment(\.theme) private var theme
    let locked: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .stroke(theme.accent, lineWidth: 1.5)
            .frame(width: 72, height: 72)
            .overlay(alignment: .top) {
                if locked {
                    Text("AE/AF LOCK")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 4)
                        .background(theme.accent)
                        .offset(y: -14)
                }
            }
    }
}
