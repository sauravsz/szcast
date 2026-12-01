import AppKit
import SwiftUI

enum PaletteThemePreset: String, CaseIterable, Identifiable, Sendable {
    case szcastDark = "szcast-dark"
    case oledBlack = "oled-black"
    case nordicSlate = "nordic-slate"
    case warmEspresso = "warm-espresso"
    case studioDark = "studio-dark"
    case funUs = "fun-us"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .szcastDark: return String(localized: "szcast Dark")
        case .oledBlack: return String(localized: "OLED Black")
        case .nordicSlate: return String(localized: "Nordic Slate")
        case .warmEspresso: return String(localized: "Warm Espresso")
        case .studioDark: return String(localized: "Studio Dark")
        case .funUs: return "fun us"
        }
    }

    var subtitle: String {
        switch self {
        case .szcastDark: return String(localized: "Default balanced neutral dark chrome.")
        case .oledBlack: return String(localized: "True pitch-black background with high contrast for OLED displays.")
        case .nordicSlate: return String(localized: "Cool deep slate blue tones with frosty accents.")
        case .warmEspresso: return String(localized: "Warm earthy charcoal with subtle amber highlights.")
        case .studioDark: return String(localized: "Balanced slate-graphite dark chrome with crisp contrast.")
        case .funUs: return String(localized: "Deep warm charcoal chrome (#141416), coral-rose (#FF385C) highlights & dark search orb.")
        }
    }

    var panelOpaqueBackground: (dark: NSColor, light: NSColor) {
        switch self {
        case .szcastDark:
            return (dark: .srgbInk(0.12, alpha: 1.0), light: .srgbInk(0.96, alpha: 1.0))
        case .oledBlack:
            return (dark: .srgbInk(0.00, alpha: 1.0), light: .srgbInk(0.96, alpha: 1.0))
        case .nordicSlate:
            return (dark: NSColor(srgbRed: 0.07, green: 0.10, blue: 0.15, alpha: 1.0), light: .srgbInk(0.96, alpha: 1.0))
        case .warmEspresso:
            return (dark: NSColor(srgbRed: 0.11, green: 0.09, blue: 0.08, alpha: 1.0), light: .srgbInk(0.96, alpha: 1.0))
        case .studioDark:
            let bg = NSColor(srgbRed: 0.145, green: 0.150, blue: 0.165, alpha: 1.0)
            return (dark: bg, light: bg)
        case .funUs:
            let bg = NSColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 1.0)
            return (dark: bg, light: bg)
        }
    }

    var panelScrim: (dark: NSColor, light: NSColor) {
        switch self {
        case .szcastDark:
            return (dark: .srgbInk(0, alpha: 0.40), light: .srgbInk(1, alpha: 0.55))
        case .oledBlack:
            return (dark: .srgbInk(0, alpha: 0.65), light: .srgbInk(1, alpha: 0.55))
        case .nordicSlate:
            return (dark: NSColor(srgbRed: 0.04, green: 0.06, blue: 0.09, alpha: 0.50), light: .srgbInk(1, alpha: 0.55))
        case .warmEspresso:
            return (dark: NSColor(srgbRed: 0.06, green: 0.04, blue: 0.03, alpha: 0.50), light: .srgbInk(1, alpha: 0.55))
        case .studioDark:
            return (dark: .srgbInk(0, alpha: 0.45), light: .srgbInk(0, alpha: 0.45))
        case .funUs:
            let scrim = NSColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 0.72)
            return (dark: scrim, light: scrim)
        }
    }

    var selectionFill: (dark: Double, light: Double) {
        switch self {
        case .szcastDark:
            return (dark: 0.10, light: 0.09)
        case .oledBlack:
            return (dark: 0.15, light: 0.09)
        case .nordicSlate:
            return (dark: 0.13, light: 0.09)
        case .warmEspresso:
            return (dark: 0.13, light: 0.09)
        case .studioDark:
            return (dark: 0.13, light: 0.13)
        case .funUs:
            return (dark: 0.11, light: 0.11)
        }
    }

    var rowHoverFill: (dark: Double, light: Double) {
        switch self {
        case .szcastDark:
            return (dark: 0.05, light: 0.045)
        case .oledBlack:
            return (dark: 0.08, light: 0.045)
        case .nordicSlate:
            return (dark: 0.07, light: 0.045)
        case .warmEspresso:
            return (dark: 0.07, light: 0.045)
        case .studioDark:
            return (dark: 0.07, light: 0.07)
        case .funUs:
            return (dark: 0.06, light: 0.06)
        }
    }

    var borderStroke: (dark: Double, light: Double) {
        switch self {
        case .szcastDark:
            return (dark: 0.20, light: 0.18)
        case .oledBlack:
            return (dark: 0.28, light: 0.18)
        case .nordicSlate:
            return (dark: 0.24, light: 0.18)
        case .warmEspresso:
            return (dark: 0.24, light: 0.18)
        case .studioDark:
            return (dark: 0.24, light: 0.24)
        case .funUs:
            return (dark: 0.20, light: 0.20)
        }
    }

    var separatorStroke: (dark: Double, light: Double) {
        switch self {
        case .szcastDark:
            return (dark: 0.10, light: 0.12)
        case .oledBlack:
            return (dark: 0.18, light: 0.12)
        case .nordicSlate:
            return (dark: 0.14, light: 0.12)
        case .warmEspresso:
            return (dark: 0.14, light: 0.12)
        case .studioDark:
            return (dark: 0.13, light: 0.13)
        case .funUs:
            return (dark: 0.10, light: 0.10)
        }
    }

    var cardFill: (dark: Double, light: Double) {
        switch self {
        case .szcastDark:
            return (dark: 0.05, light: 0.04)
        case .oledBlack:
            return (dark: 0.08, light: 0.04)
        case .nordicSlate:
            return (dark: 0.07, light: 0.04)
        case .warmEspresso:
            return (dark: 0.07, light: 0.04)
        case .studioDark:
            return (dark: 0.07, light: 0.07)
        case .funUs:
            return (dark: 0.07, light: 0.07)
        }
    }

    var controlSurface: (dark: Double, light: Double) {
        switch self {
        case .szcastDark:
            return (dark: 0.10, light: 0.08)
        case .oledBlack:
            return (dark: 0.15, light: 0.08)
        case .nordicSlate:
            return (dark: 0.12, light: 0.08)
        case .warmEspresso:
            return (dark: 0.12, light: 0.08)
        case .studioDark:
            return (dark: 0.12, light: 0.12)
        case .funUs:
            return (dark: 0.12, light: 0.12)
        }
    }

    var swatchPreviewColor: Color {
        switch self {
        case .szcastDark: return Color(red: 0.12, green: 0.12, blue: 0.12)
        case .oledBlack: return Color.black
        case .nordicSlate: return Color(red: 0.07, green: 0.10, blue: 0.15)
        case .warmEspresso: return Color(red: 0.11, green: 0.09, blue: 0.08)
        case .studioDark: return Color(red: 0.145, green: 0.150, blue: 0.165)
        case .funUs: return Color(red: 0.078, green: 0.078, blue: 0.086)
        }
    }

    var swatchAccentColor: Color {
        switch self {
        case .szcastDark: return Color(red: 0.525, green: 0.231, blue: 1.0)
        case .oledBlack: return Color.white
        case .nordicSlate: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .warmEspresso: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case .studioDark: return Color(red: 0.78, green: 0.82, blue: 0.90)
        case .funUs: return Color(red: 1.0, green: 0.22, blue: 0.36)
        }
    }

    var isFunUs: Bool { self == .funUs }
}
