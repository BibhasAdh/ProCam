import SwiftUI

struct Pill: View {
    @Environment(\.theme) private var theme
    var title: String?
    var systemImage: String?
    var isOn = false
    let action: () -> Void

    init(title: String, isOn: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isOn = isOn
        self.action = action
    }

    init(systemImage: String, isOn: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.isOn = isOn
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                } else {
                    Text(title ?? "")
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(isOn ? theme.accent : theme.pillFill))
            .foregroundStyle(isOn ? theme.onAccent : theme.foreground)
        }
        .buttonStyle(.plain)
    }
}

struct TagBadge: View {
    @Environment(\.theme) private var theme
    let text: String
    var highlighted = false

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(highlighted ? theme.accent : theme.foreground)
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(highlighted ? theme.accent : theme.foreground.opacity(0.6), lineWidth: 1)
            )
    }
}

struct StatusToast: View {
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(theme.foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.black.opacity(0.7)))
    }
}
