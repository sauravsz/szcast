import AppKit
import SwiftUI

struct SettingsPaletteSpec: Sendable {
    let darkCanvas: NSColor
    let lightCanvas: NSColor
    let darkCard: NSColor
    let lightCard: NSColor
    let darkSoft: NSColor
    let lightSoft: NSColor
    let darkStrong: NSColor
    let lightStrong: NSColor
    let darkHairline: NSColor
    let lightHairline: NSColor
    let darkHairlineSoft: NSColor
    let lightHairlineSoft: NSColor
    let darkHairlineHover: NSColor
    let lightHairlineHover: NSColor
    let darkAccent: NSColor
    let lightAccent: NSColor
    let darkAccentPressed: NSColor
    let lightAccentPressed: NSColor
    let darkAccentDisabled: NSColor
    let lightAccentDisabled: NSColor
    let darkAccentSoft: NSColor
    let lightAccentSoft: NSColor
    let darkAccentGlowStroke: NSColor
    let lightAccentGlowStroke: NSColor
    let darkOnAccent: NSColor
    let lightOnAccent: NSColor
    let darkSwitchTint: NSColor
    let lightSwitchTint: NSColor
    let darkInk: NSColor
    let lightInk: NSColor
    let darkBody: NSColor
    let lightBody: NSColor
    let darkMuted: NSColor
    let lightMuted: NSColor
    let darkMutedSoft: NSColor
    let lightMutedSoft: NSColor
    let darkSelectedSegmentBg: NSColor
    let lightSelectedSegmentBg: NSColor
    let darkSelectedSegmentInk: NSColor
    let lightSelectedSegmentInk: NSColor
    let forcesDark: Bool

    static func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    static func make(
        darkCanvas: NSColor,
        lightCanvas: NSColor = srgb(1.0, 1.0, 1.0),
        darkCard: NSColor,
        lightCard: NSColor = srgb(1.0, 1.0, 1.0),
        darkSoft: NSColor,
        lightSoft: NSColor = srgb(0.969, 0.969, 0.969),
        darkStrong: NSColor,
        lightStrong: NSColor = srgb(0.949, 0.949, 0.949),
        darkHairline: NSColor = srgb(1.0, 1.0, 1.0, 0.11),
        lightHairline: NSColor = srgb(0.867, 0.867, 0.867),
        darkHairlineSoft: NSColor = srgb(1.0, 1.0, 1.0, 0.06),
        lightHairlineSoft: NSColor = srgb(0.922, 0.922, 0.922),
        darkHairlineHover: NSColor = srgb(1.0, 1.0, 1.0, 0.25),
        lightHairlineHover: NSColor = srgb(0.757, 0.757, 0.757),
        darkAccent: NSColor,
        lightAccent: NSColor,
        darkAccentPressed: NSColor,
        lightAccentPressed: NSColor,
        darkAccentDisabled: NSColor? = nil,
        lightAccentDisabled: NSColor? = nil,
        darkAccentSoft: NSColor? = nil,
        lightAccentSoft: NSColor? = nil,
        darkAccentGlowStroke: NSColor? = nil,
        lightAccentGlowStroke: NSColor? = nil,
        darkOnAccent: NSColor = srgb(1.0, 1.0, 1.0),
        lightOnAccent: NSColor = srgb(1.0, 1.0, 1.0),
        darkSwitchTint: NSColor? = nil,
        lightSwitchTint: NSColor? = nil,
        darkInk: NSColor = srgb(0.96, 0.96, 0.97),
        lightInk: NSColor = srgb(0.133, 0.133, 0.133),
        darkBody: NSColor = srgb(0.80, 0.80, 0.82),
        lightBody: NSColor = srgb(0.247, 0.247, 0.247),
        darkMuted: NSColor = srgb(0.58, 0.58, 0.61),
        lightMuted: NSColor = srgb(0.416, 0.416, 0.416),
        darkMutedSoft: NSColor = srgb(0.60, 0.60, 0.63),
        lightMutedSoft: NSColor = srgb(0.388, 0.388, 0.388),
        forcesDark: Bool = false
    ) -> SettingsPaletteSpec {
        let resolvedLightCanvas = forcesDark ? darkCanvas : lightCanvas
        let resolvedLightCard = forcesDark ? darkCard : lightCard
        let resolvedLightSoft = forcesDark ? darkSoft : lightSoft
        let resolvedLightStrong = forcesDark ? darkStrong : lightStrong
        let resolvedLightHairline = forcesDark ? darkHairline : lightHairline
        let resolvedLightHairlineSoft = forcesDark ? darkHairlineSoft : lightHairlineSoft
        let resolvedLightHairlineHover = forcesDark ? darkHairlineHover : lightHairlineHover
        let resolvedLightAccent = forcesDark ? darkAccent : lightAccent
        let resolvedLightPressed = forcesDark ? darkAccentPressed : lightAccentPressed
        let resolvedDarkDisabled = darkAccentDisabled ?? darkAccent.withAlphaComponent(0.30)
        let resolvedLightDisabled = forcesDark
            ? resolvedDarkDisabled
            : (lightAccentDisabled ?? lightAccent.withAlphaComponent(0.26))
        let resolvedDarkSoft = darkAccentSoft ?? darkAccent.withAlphaComponent(0.15)
        let resolvedLightSoftAccent = forcesDark
            ? resolvedDarkSoft
            : (lightAccentSoft ?? lightAccent.withAlphaComponent(0.10))
        let resolvedDarkGlow = darkAccentGlowStroke ?? darkAccent.withAlphaComponent(0.42)
        let resolvedLightGlow = forcesDark
            ? resolvedDarkGlow
            : (lightAccentGlowStroke ?? lightAccent.withAlphaComponent(0.32))
        let resolvedLightOnAccent = forcesDark ? darkOnAccent : lightOnAccent
        let resolvedDarkSwitch = darkSwitchTint ?? darkAccent
        let resolvedLightSwitch = forcesDark ? resolvedDarkSwitch : (lightSwitchTint ?? resolvedLightAccent)
        let resolvedLightInk = forcesDark ? darkInk : lightInk
        let resolvedLightBody = forcesDark ? darkBody : lightBody
        let resolvedLightMuted = forcesDark ? darkMuted : lightMuted
        let resolvedLightMutedSoft = forcesDark ? darkMutedSoft : lightMutedSoft

        return SettingsPaletteSpec(
            darkCanvas: darkCanvas,
            lightCanvas: resolvedLightCanvas,
            darkCard: darkCard,
            lightCard: resolvedLightCard,
            darkSoft: darkSoft,
            lightSoft: resolvedLightSoft,
            darkStrong: darkStrong,
            lightStrong: resolvedLightStrong,
            darkHairline: darkHairline,
            lightHairline: resolvedLightHairline,
            darkHairlineSoft: darkHairlineSoft,
            lightHairlineSoft: resolvedLightHairlineSoft,
            darkHairlineHover: darkHairlineHover,
            lightHairlineHover: resolvedLightHairlineHover,
            darkAccent: darkAccent,
            lightAccent: resolvedLightAccent,
            darkAccentPressed: darkAccentPressed,
            lightAccentPressed: resolvedLightPressed,
            darkAccentDisabled: resolvedDarkDisabled,
            lightAccentDisabled: resolvedLightDisabled,
            darkAccentSoft: resolvedDarkSoft,
            lightAccentSoft: resolvedLightSoftAccent,
            darkAccentGlowStroke: resolvedDarkGlow,
            lightAccentGlowStroke: resolvedLightGlow,
            darkOnAccent: darkOnAccent,
            lightOnAccent: resolvedLightOnAccent,
            darkSwitchTint: resolvedDarkSwitch,
            lightSwitchTint: resolvedLightSwitch,
            darkInk: darkInk,
            lightInk: resolvedLightInk,
            darkBody: darkBody,
            lightBody: resolvedLightBody,
            darkMuted: darkMuted,
            lightMuted: resolvedLightMuted,
            darkMutedSoft: darkMutedSoft,
            lightMutedSoft: resolvedLightMutedSoft,
            darkSelectedSegmentBg: srgb(0.95, 0.95, 0.97),
            lightSelectedSegmentBg: forcesDark ? srgb(0.95, 0.95, 0.97) : srgb(0.133, 0.133, 0.133),
            darkSelectedSegmentInk: srgb(0.10, 0.10, 0.12),
            lightSelectedSegmentInk: forcesDark ? srgb(0.10, 0.10, 0.12) : srgb(1.0, 1.0, 1.0),
            forcesDark: forcesDark
        )
    }
}

enum ThemeAppearancePolicy {
    static func windowAppearanceName(for preset: PaletteThemePreset) -> NSAppearance.Name? {
        preset.forcesDark ? .darkAqua : nil
    }

    static func windowAppearance(for preset: PaletteThemePreset) -> NSAppearance? {
        windowAppearanceName(for: preset).flatMap { NSAppearance(named: $0) }
    }

    static func colorScheme(for preset: PaletteThemePreset) -> ColorScheme? {
        preset.forcesDark ? .dark : nil
    }

    static func isDarkSurface(preset: PaletteThemePreset, appEffectiveIsDark: Bool) -> Bool {
        preset.forcesDark || appEffectiveIsDark
    }
}

/// Surfaces that must lock to dark aqua under forced-dark presets (e.g. Studio Dark).
@MainActor
protocol ThemeAppearancePanel: NSWindow {
    func applyThemeAppearance(_ preset: PaletteThemePreset)
}

extension ThemeAppearancePanel {
    func applyThemeAppearance(_ preset: PaletteThemePreset) {
        appearance = ThemeAppearancePolicy.windowAppearance(for: preset)
    }
}

private struct PaletteThemePresetEnvironmentKey: EnvironmentKey {
    static let defaultValue: PaletteThemePreset = .szcastDark
}

extension EnvironmentValues {
    var paletteThemePreset: PaletteThemePreset {
        get { self[PaletteThemePresetEnvironmentKey.self] }
        set { self[PaletteThemePresetEnvironmentKey.self] = newValue }
    }
}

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
        case .funUs: return String(localized: "the always inspired theme")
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
            return (
                dark: NSColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 1.0),
                light: NSColor(srgbRed: 0.976, green: 0.976, blue: 0.980, alpha: 1.0)
            )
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
            return (
                dark: NSColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 0.72),
                light: NSColor(srgbRed: 0.976, green: 0.976, blue: 0.980, alpha: 0.76)
            )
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
            return (dark: 0.11, light: 0.08)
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
            return (dark: 0.06, light: 0.045)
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
            return (dark: 0.20, light: 0.16)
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
            return (dark: 0.07, light: 0.035)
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
            return (dark: 0.12, light: 0.075)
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

    var forcesDark: Bool {
        self == .studioDark
    }

    var forcedColorScheme: ColorScheme? {
        ThemeAppearancePolicy.colorScheme(for: self)
    }

    var forcedAppearance: NSAppearance? {
        ThemeAppearancePolicy.windowAppearance(for: self)
    }

    var settingsSpec: SettingsPaletteSpec {
        switch self {
        case .szcastDark:
            return .make(
                darkCanvas: SettingsPaletteSpec.srgb(0.118, 0.118, 0.129),
                darkCard: SettingsPaletteSpec.srgb(0.153, 0.153, 0.169),
                darkSoft: SettingsPaletteSpec.srgb(0.188, 0.188, 0.208),
                darkStrong: SettingsPaletteSpec.srgb(0.227, 0.227, 0.247),
                darkAccent: SettingsPaletteSpec.srgb(0.545, 0.275, 1.0),
                lightAccent: SettingsPaletteSpec.srgb(0.478, 0.165, 0.949),
                darkAccentPressed: SettingsPaletteSpec.srgb(0.455, 0.180, 0.920),
                lightAccentPressed: SettingsPaletteSpec.srgb(0.396, 0.114, 0.824),
                darkMuted: SettingsPaletteSpec.srgb(0.61, 0.61, 0.64)
            )

        case .oledBlack:
            return .make(
                darkCanvas: .srgbInk(0.00, alpha: 1.0),
                darkCard: .srgbInk(0.055, alpha: 1.0),
                darkSoft: .srgbInk(0.098, alpha: 1.0),
                darkStrong: .srgbInk(0.145, alpha: 1.0),
                darkHairline: .srgbInk(1.0, alpha: 0.15),
                darkHairlineSoft: .srgbInk(1.0, alpha: 0.08),
                darkHairlineHover: .srgbInk(1.0, alpha: 0.32),
                darkAccent: SettingsPaletteSpec.srgb(0.980, 0.980, 0.988),
                lightAccent: .srgbInk(0.110, alpha: 1.0),
                darkAccentPressed: SettingsPaletteSpec.srgb(0.830, 0.830, 0.855),
                lightAccentPressed: .srgbInk(0.220, alpha: 1.0),
                darkAccentDisabled: .srgbInk(1.0, alpha: 0.22),
                darkAccentSoft: .srgbInk(1.0, alpha: 0.12),
                darkAccentGlowStroke: .srgbInk(1.0, alpha: 0.45),
                darkOnAccent: .srgbInk(0.04, alpha: 1.0),
                lightOnAccent: .srgbInk(1.0, alpha: 1.0),
                darkSwitchTint: SettingsPaletteSpec.srgb(0.380, 0.380, 0.420),
                lightSwitchTint: .srgbInk(0.110, alpha: 1.0)
            )

        case .nordicSlate:
            return .make(
                darkCanvas: SettingsPaletteSpec.srgb(0.070, 0.100, 0.150),
                darkCard: SettingsPaletteSpec.srgb(0.098, 0.136, 0.200),
                lightCard: SettingsPaletteSpec.srgb(1.0, 1.0, 1.0),
                darkSoft: SettingsPaletteSpec.srgb(0.128, 0.174, 0.250),
                lightSoft: SettingsPaletteSpec.srgb(0.955, 0.972, 0.990),
                darkStrong: SettingsPaletteSpec.srgb(0.162, 0.216, 0.305),
                lightStrong: SettingsPaletteSpec.srgb(0.918, 0.945, 0.976),
                darkHairline: SettingsPaletteSpec.srgb(0.70, 0.84, 1.0, 0.13),
                lightHairline: SettingsPaletteSpec.srgb(0.835, 0.878, 0.922),
                darkHairlineSoft: SettingsPaletteSpec.srgb(0.70, 0.84, 1.0, 0.07),
                lightHairlineSoft: SettingsPaletteSpec.srgb(0.898, 0.925, 0.953),
                darkHairlineHover: SettingsPaletteSpec.srgb(0.70, 0.84, 1.0, 0.28),
                lightHairlineHover: SettingsPaletteSpec.srgb(0.690, 0.761, 0.835),
                darkAccent: SettingsPaletteSpec.srgb(0.220, 0.740, 0.970),
                lightAccent: SettingsPaletteSpec.srgb(0.008, 0.400, 0.616),
                darkAccentPressed: SettingsPaletteSpec.srgb(0.055, 0.647, 0.914),
                lightAccentPressed: SettingsPaletteSpec.srgb(0.008, 0.345, 0.533),
                darkOnAccent: SettingsPaletteSpec.srgb(0.04, 0.10, 0.16),
                lightOnAccent: .srgbInk(1.0, alpha: 1.0),
                darkSwitchTint: SettingsPaletteSpec.srgb(0.090, 0.565, 0.850),
                lightSwitchTint: SettingsPaletteSpec.srgb(0.008, 0.400, 0.616),
                darkInk: SettingsPaletteSpec.srgb(0.95, 0.97, 1.0),
                darkBody: SettingsPaletteSpec.srgb(0.79, 0.84, 0.91),
                darkMuted: SettingsPaletteSpec.srgb(0.55, 0.63, 0.74),
                darkMutedSoft: SettingsPaletteSpec.srgb(0.56, 0.64, 0.75)
            )

        case .warmEspresso:
            return .make(
                darkCanvas: SettingsPaletteSpec.srgb(0.110, 0.090, 0.080),
                darkCard: SettingsPaletteSpec.srgb(0.148, 0.122, 0.108),
                lightCard: SettingsPaletteSpec.srgb(1.0, 1.0, 1.0),
                darkSoft: SettingsPaletteSpec.srgb(0.184, 0.152, 0.134),
                lightSoft: SettingsPaletteSpec.srgb(0.976, 0.965, 0.953),
                darkStrong: SettingsPaletteSpec.srgb(0.224, 0.186, 0.164),
                lightStrong: SettingsPaletteSpec.srgb(0.950, 0.933, 0.914),
                darkHairline: SettingsPaletteSpec.srgb(1.0, 0.90, 0.78, 0.12),
                lightHairline: SettingsPaletteSpec.srgb(0.894, 0.863, 0.831),
                darkHairlineSoft: SettingsPaletteSpec.srgb(1.0, 0.90, 0.78, 0.07),
                lightHairlineSoft: SettingsPaletteSpec.srgb(0.937, 0.914, 0.890),
                darkHairlineHover: SettingsPaletteSpec.srgb(1.0, 0.90, 0.78, 0.26),
                lightHairlineHover: SettingsPaletteSpec.srgb(0.776, 0.725, 0.678),
                darkAccent: SettingsPaletteSpec.srgb(0.960, 0.620, 0.040),
                lightAccent: SettingsPaletteSpec.srgb(0.608, 0.290, 0.008),
                darkAccentPressed: SettingsPaletteSpec.srgb(0.851, 0.467, 0.024),
                lightAccentPressed: SettingsPaletteSpec.srgb(0.510, 0.243, 0.008),
                darkOnAccent: SettingsPaletteSpec.srgb(0.11, 0.08, 0.05),
                lightOnAccent: .srgbInk(1.0, alpha: 1.0),
                darkSwitchTint: SettingsPaletteSpec.srgb(0.820, 0.490, 0.030),
                lightSwitchTint: SettingsPaletteSpec.srgb(0.608, 0.290, 0.008),
                darkInk: SettingsPaletteSpec.srgb(0.97, 0.95, 0.92),
                darkBody: SettingsPaletteSpec.srgb(0.83, 0.79, 0.75),
                darkMuted: SettingsPaletteSpec.srgb(0.61, 0.56, 0.52),
                darkMutedSoft: SettingsPaletteSpec.srgb(0.62, 0.57, 0.53)
            )

        case .studioDark:
            return .make(
                darkCanvas: SettingsPaletteSpec.srgb(0.145, 0.150, 0.165),
                darkCard: SettingsPaletteSpec.srgb(0.180, 0.186, 0.204),
                darkSoft: SettingsPaletteSpec.srgb(0.214, 0.220, 0.242),
                darkStrong: SettingsPaletteSpec.srgb(0.252, 0.260, 0.284),
                darkHairline: SettingsPaletteSpec.srgb(0.85, 0.88, 0.95, 0.13),
                darkHairlineSoft: SettingsPaletteSpec.srgb(0.85, 0.88, 0.95, 0.07),
                darkHairlineHover: SettingsPaletteSpec.srgb(0.85, 0.88, 0.95, 0.27),
                darkAccent: SettingsPaletteSpec.srgb(0.780, 0.820, 0.900),
                lightAccent: SettingsPaletteSpec.srgb(0.780, 0.820, 0.900),
                darkAccentPressed: SettingsPaletteSpec.srgb(0.640, 0.690, 0.785),
                lightAccentPressed: SettingsPaletteSpec.srgb(0.640, 0.690, 0.785),
                darkOnAccent: SettingsPaletteSpec.srgb(0.09, 0.10, 0.12),
                darkSwitchTint: SettingsPaletteSpec.srgb(0.460, 0.500, 0.580),
                darkInk: SettingsPaletteSpec.srgb(0.95, 0.96, 0.98),
                darkBody: SettingsPaletteSpec.srgb(0.80, 0.82, 0.86),
                darkMuted: SettingsPaletteSpec.srgb(0.62, 0.65, 0.71),
                darkMutedSoft: SettingsPaletteSpec.srgb(0.61, 0.64, 0.70),
                forcesDark: true
            )

        case .funUs:
            return .make(
                darkCanvas: SettingsPaletteSpec.srgb(0.078, 0.078, 0.086),
                lightCanvas: SettingsPaletteSpec.srgb(0.976, 0.976, 0.980),
                darkCard: SettingsPaletteSpec.srgb(0.110, 0.110, 0.122),
                lightCard: SettingsPaletteSpec.srgb(1.0, 1.0, 1.0),
                darkSoft: SettingsPaletteSpec.srgb(0.141, 0.141, 0.157),
                lightSoft: SettingsPaletteSpec.srgb(0.957, 0.957, 0.965),
                darkStrong: SettingsPaletteSpec.srgb(0.176, 0.176, 0.196),
                lightStrong: SettingsPaletteSpec.srgb(0.925, 0.925, 0.937),
                darkHairline: .srgbInk(1.0, alpha: 0.10),
                lightHairline: SettingsPaletteSpec.srgb(0.078, 0.078, 0.098, 0.11),
                darkHairlineSoft: .srgbInk(1.0, alpha: 0.06),
                lightHairlineSoft: SettingsPaletteSpec.srgb(0.078, 0.078, 0.098, 0.06),
                darkHairlineHover: .srgbInk(1.0, alpha: 0.24),
                lightHairlineHover: SettingsPaletteSpec.srgb(0.078, 0.078, 0.098, 0.24),
                darkAccent: SettingsPaletteSpec.srgb(1.0, 0.30, 0.43),
                lightAccent: SettingsPaletteSpec.srgb(0.765, 0.035, 0.196),
                darkAccentPressed: SettingsPaletteSpec.srgb(0.90, 0.14, 0.29),
                lightAccentPressed: SettingsPaletteSpec.srgb(0.635, 0.027, 0.165),
                darkAccentDisabled: SettingsPaletteSpec.srgb(1.0, 0.30, 0.43, 0.30),
                lightAccentDisabled: SettingsPaletteSpec.srgb(0.765, 0.035, 0.196, 0.30),
                darkAccentSoft: SettingsPaletteSpec.srgb(1.0, 0.30, 0.43, 0.15),
                lightAccentSoft: SettingsPaletteSpec.srgb(0.765, 0.035, 0.196, 0.08),
                darkAccentGlowStroke: SettingsPaletteSpec.srgb(1.0, 0.30, 0.43, 0.42),
                lightAccentGlowStroke: SettingsPaletteSpec.srgb(0.765, 0.035, 0.196, 0.36),
                lightOnAccent: SettingsPaletteSpec.srgb(1.0, 1.0, 1.0),
                lightSwitchTint: SettingsPaletteSpec.srgb(0.765, 0.035, 0.196),
                lightInk: SettingsPaletteSpec.srgb(0.098, 0.098, 0.114),
                lightBody: SettingsPaletteSpec.srgb(0.220, 0.220, 0.243),
                lightMuted: SettingsPaletteSpec.srgb(0.373, 0.373, 0.404),
                lightMutedSoft: SettingsPaletteSpec.srgb(0.396, 0.396, 0.427)
            )
        }
    }
}
