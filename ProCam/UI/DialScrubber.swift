import SwiftUI

/// A horizontal ruler-style dial that snaps to discrete stops and gives a haptic tick per stop.
///
/// The dial follows `index` while idle, so it tracks live auto values. It reports a
/// selection through `onSelect` only when the user drags it. Without this, the dial
/// updating to a new auto value would count as the user picking it, and the control
/// would drop out of auto.
struct DialScrubber: View {
    @Environment(\.theme) private var theme
    let count: Int
    let index: Int
    var majorEvery: Int = 3
    var majorOffset: Int = 0
    var haptics: Bool = true
    var isEnabled: Bool = true
    /// What VoiceOver calls the dial, e.g. "ISO".
    var accessibilityTitle: String = ""
    let label: (Int) -> String
    let onSelect: (Int) -> Void

    @State private var position: Int?
    @State private var phase: ScrollPhase = .idle

    private let tickWidth: CGFloat = 12

    private var isUserScrolling: Bool {
        phase == .tracking || phase == .interacting || phase == .decelerating
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { i in
                        tick(i)
                            .frame(width: tickWidth, height: 44)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max(0, (geometry.size.width - tickWidth) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $position, anchor: .center)
            .onScrollPhaseChange { oldPhase, newPhase in
                phase = newPhase
                if newPhase == .idle, oldPhase != .idle, let current = position, current != index {
                    onSelect(current)
                }
            }
            .onChange(of: position) { _, newValue in
                guard let newValue, isUserScrolling, newValue != index else { return }
                onSelect(newValue)
            }
            .onChange(of: index) { _, newValue in
                if !isUserScrolling && position != newValue { position = newValue }
            }
            .onAppear { position = index }
            .sensoryFeedback(.selection, trigger: position) { _, _ in haptics && isUserScrolling }
            .overlay { centerMarker }
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.12),
                    .init(color: .black, location: 0.88),
                    .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing)
            )
        }
        .frame(height: 44)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        // VoiceOver: one adjustable element; swipe up or down to step through the stops.
        .accessibilityElement()
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(count > 0 ? label(min(max(index, 0), count - 1)) : "")
        .accessibilityAdjustableAction { direction in
            guard isEnabled, count > 0 else { return }
            switch direction {
            case .increment: if index < count - 1 { onSelect(index + 1) }
            case .decrement: if index > 0 { onSelect(index - 1) }
            @unknown default: break
            }
        }
    }

    private func isMajor(_ i: Int) -> Bool {
        majorEvery <= 1 || (i - majorOffset) % majorEvery == 0
    }

    private func tick(_ i: Int) -> some View {
        let major = isMajor(i)
        return VStack(spacing: 0) {
            Rectangle()
                .fill(theme.foreground.opacity(major ? 0.95 : 0.45))
                .frame(width: major ? 1.5 : 1, height: major ? 16 : 9)
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            if major {
                Text(label(i))
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.foreground.opacity(0.8))
                    .fixedSize()
            }
        }
    }

    private var centerMarker: some View {
        VStack(spacing: 0) {
            Triangle()
                .fill(theme.accent)
                .frame(width: 8, height: 5)
            Rectangle()
                .fill(theme.accent)
                .frame(width: 2, height: 22)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
