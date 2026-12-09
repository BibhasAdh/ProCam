import SwiftUI

/// Colour themes for the camera UI. This is an interface preference, so it's kept apart from
/// CameraSettings: recalling a preset never changes the theme.
enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case classic, graphite, night, ocean, amber

    static let storageKey = "procam.theme"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .classic: return "Classic"
        case .graphite: return "Graphite"
        case .night: return "Night (red)"
        case .ocean: return "Ocean"
        case .amber: return "Amber"
        }
    }

    var summary: String {
        switch self {
        case .classic: return "Yellow accents on black"
        case .graphite: return "Monochrome, minimal"
        case .night: return "All red, keeps your eyes dark-adapted"
        case .ocean: return "Cyan accents"
        case .amber: return "Warm, film-camera feel"
        }
    }

    /// Selected values, active controls, dial marker.
    var accent: Color {
        switch self {
        case .classic: return Color(red: 1.0, green: 0.84, blue: 0.04)
        case .graphite: return Color(white: 0.96)
        case .night: return Color(red: 1.0, green: 0.27, blue: 0.2)
        case .ocean: return Color(red: 0.3, green: 0.85, blue: 1.0)
        case .amber: return Color(red: 1.0, green: 0.62, blue: 0.16)
        }
    }

    /// Primary text and icons.
    var foreground: Color {
        switch self {
        case .classic, .ocean: return .white
        case .graphite: return Color(white: 0.82)
        case .night: return Color(red: 0.85, green: 0.16, blue: 0.12)
        case .amber: return Color(red: 1.0, green: 0.95, blue: 0.86)
        }
    }

    var secondary: Color { foreground.opacity(0.6) }

    /// Text drawn on top of an accent-filled pill.
    var onAccent: Color { .black }

    var chipFill: Color {
        switch self {
        case .night: return Color(red: 0.5, green: 0.05, blue: 0.04).opacity(0.25)
        case .graphite: return Color.white.opacity(0.05)
        default: return Color.white.opacity(0.08)
        }
    }

    var selectedFill: Color { accent.opacity(self == .graphite ? 0.16 : 0.22) }

    var panelFill: Color { Color.black.opacity(self == .night ? 0.8 : 0.62) }

    var pillFill: Color { foreground.opacity(0.15) }

    /// Grid lines and other thin viewfinder overlays.
    var overlayLine: Color { foreground.opacity(self == .night ? 0.55 : 0.45) }

    /// "Correct" indicator: meter on target, horizon level.
    var positive: Color {
        switch self {
        case .night: return accent
        case .graphite: return .white
        default: return .green
        }
    }

    var warning: Color {
        switch self {
        case .night: return foreground
        default: return .orange
        }
    }

    /// Small preview swatch for the theme picker.
    var swatch: [Color] { [accent, foreground, chipFill] }
}

extension EnvironmentValues {
    @Entry var theme: AppTheme = .classic
}
