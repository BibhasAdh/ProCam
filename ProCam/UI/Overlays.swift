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
