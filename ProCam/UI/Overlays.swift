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
            }
            context.stroke(path, with: .color(lineColor), lineWidth: 0.5)
        }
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
