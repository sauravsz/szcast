import AppKit
import SwiftUI

@MainActor
@main
struct PaletteThemePresetTest {
    static func main() {
        print("Testing PaletteThemePreset...")

        assert(PaletteThemePreset.allCases.count == 6, "Expected 6 curated presets")

        for preset in PaletteThemePreset.allCases {
            assert(!preset.title.isEmpty, "Preset \(preset) title should not be empty")
            assert(!preset.subtitle.isEmpty, "Preset \(preset) subtitle should not be empty")

            let bg = preset.panelOpaqueBackground
            assert(bg.dark.alphaComponent == 1.0, "Dark panel background must be opaque")
            assert(bg.light.alphaComponent == 1.0, "Light panel background must be opaque")

            let scrim = preset.panelScrim
            assert(scrim.dark.alphaComponent > 0.0, "Dark scrim must have alpha")
            assert(scrim.light.alphaComponent > 0.0, "Light scrim must have alpha")

            assert(preset.selectionFill.dark > 0.0, "Selection fill dark must be positive")
            assert(preset.rowHoverFill.dark > 0.0, "Row hover fill dark must be positive")
            assert(preset.borderStroke.dark > 0.0, "Border stroke dark must be positive")
            assert(preset.separatorStroke.dark > 0.0, "Separator stroke dark must be positive")
            assert(preset.cardFill.dark > 0.0, "Card fill dark must be positive")
            assert(preset.controlSurface.dark > 0.0, "Control surface dark must be positive")
        }

        // Test dynamic switching
        Theme.activePreset = .oledBlack
        assert(Theme.activePreset == .oledBlack, "activePreset should be oledBlack")
        assert(
            Theme.activePreset.panelOpaqueBackground.dark == .srgbInk(0.0, alpha: 1.0),
            "oledBlack panelOpaqueBackground should be black")

        Theme.activePreset = .nordicSlate
        assert(Theme.activePreset == .nordicSlate, "activePreset should be nordicSlate")

        Theme.activePreset = .warmEspresso
        assert(Theme.activePreset == .warmEspresso, "activePreset should be warmEspresso")

        Theme.activePreset = .studioDark
        assert(Theme.activePreset == .studioDark, "activePreset should be studioDark")
        assert(
            Theme.activePreset.panelOpaqueBackground.light == Theme.activePreset.panelOpaqueBackground.dark,
            "studioDark must stay dark in both appearance variants")

        Theme.activePreset = .funUs
        assert(Theme.activePreset == .funUs, "activePreset should be funUs")
        assert(Theme.activePreset.title == "fun us", "funUs title should be 'fun us'")
        assert(
            Theme.activePreset.subtitle == "the always inspired theme",
            "funUs subtitle should be 'the always inspired theme'")
        assert(Theme.activePreset.isFunUs, "funUs preset should report isFunUs")
        assert(!Theme.activePreset.forcesDark, "funUs must support light and dark appearance")
        assert(
            Theme.activePreset.panelOpaqueBackground.light != Theme.activePreset.panelOpaqueBackground.dark,
            "funUs panelOpaqueBackground must adapt between light and dark")
        assert(
            Theme.activePreset.panelOpaqueBackground.dark == NSColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 1.0),
            "funUs panelOpaqueBackground dark should stay warm charcoal dark")
        assert(
            Theme.activePreset.panelOpaqueBackground.light == NSColor(srgbRed: 0.976, green: 0.976, blue: 0.980, alpha: 1.0),
            "funUs panelOpaqueBackground light should be crisp alabaster")
        assert(
            Theme.activePreset.settingsSpec.darkAccent == NSColor(srgbRed: 1.0, green: 0.30, blue: 0.43, alpha: 1.0),
            "funUs darkAccent #FF4C6E must remain frozen")

        // Test Settings preset palettes, light-mode switching, and OLED/bright accent contrast
        for preset in PaletteThemePreset.allCases {
            let spec = preset.settingsSpec
            let srgbDarkCanvas = spec.darkCanvas.usingColorSpace(.sRGB)!
            let srgbLightCanvas = spec.lightCanvas.usingColorSpace(.sRGB)!
            let srgbDarkAccent = spec.darkAccent.usingColorSpace(.sRGB)!
            let srgbLightAccent = spec.lightAccent.usingColorSpace(.sRGB)!
            let srgbDarkOnAccent = spec.darkOnAccent.usingColorSpace(.sRGB)!
            let srgbLightOnAccent = spec.lightOnAccent.usingColorSpace(.sRGB)!
            let srgbDarkSwitch = spec.darkSwitchTint.usingColorSpace(.sRGB)!

            if preset.forcesDark {
                assert(preset.forcedColorScheme == .dark, "\(preset) must force dark color scheme")
                assert(preset.forcedAppearance?.name == .darkAqua, "\(preset) must force darkAqua")
                assert(spec.forcesDark, "\(preset) settingsSpec must record forcesDark")
                assert(srgbLightCanvas == srgbDarkCanvas, "\(preset) must stay dark in light mode")
                assert(srgbLightAccent == srgbDarkAccent, "\(preset) accent must stay dark-calibrated")
            } else {
                assert(preset.forcedColorScheme == nil, "\(preset) must follow system appearance")
                assert(preset.forcedAppearance == nil, "\(preset) must not lock darkAqua")
                assert(!spec.forcesDark, "\(preset) settingsSpec must allow light appearance")
                assert(
                    srgbLightCanvas.redComponent > 0.95 && srgbLightCanvas.greenComponent > 0.95,
                    "\(preset) must switch to light canvas")
                assert(srgbLightAccent != srgbDarkAccent, "\(preset) must adapt accent for light contrast")
            }

            assert(
                srgbDarkOnAccent.alphaComponent == 1.0 && srgbLightOnAccent.alphaComponent == 1.0,
                "\(preset) onAccent must be opaque")
            assert(srgbDarkSwitch.alphaComponent == 1.0, "\(preset) switchTint must be opaque")
        }

        let oledSpec = PaletteThemePreset.oledBlack.settingsSpec
        assert(oledSpec.darkCanvas == .srgbInk(0.0, alpha: 1.0), "OLED Black canvas must be pure black")
        assert(oledSpec.darkCard.usingColorSpace(.sRGB)!.redComponent > 0.04, "OLED Black cards must separate")
        assert(oledSpec.darkAccent.usingColorSpace(.sRGB)!.brightnessComponent > 0.95, "OLED Black accent must be white")
        assert(
            oledSpec.darkOnAccent.usingColorSpace(.sRGB)!.brightnessComponent < 0.1,
            "OLED Black dark onAccent must be dark to prevent white-on-white")
        assert(
            oledSpec.darkSwitchTint.usingColorSpace(.sRGB)!.brightnessComponent < 0.5,
            "OLED Black switchTint must leave white thumb distinct")
        assert(
            oledSpec.lightAccent.usingColorSpace(.sRGB)!.brightnessComponent < 0.2,
            "OLED Black light accent must be dark monochrome")
        assert(
            oledSpec.lightOnAccent.usingColorSpace(.sRGB)!.brightnessComponent > 0.95,
            "OLED Black light onAccent must be white")

        let studioSpec = PaletteThemePreset.studioDark.settingsSpec
        assert(
            studioSpec.darkOnAccent.usingColorSpace(.sRGB)!.brightnessComponent < 0.15,
            "Studio Dark silver accent must pair with dark ink")
        assert(
            studioSpec.darkSwitchTint.usingColorSpace(.sRGB)!.brightnessComponent < 0.65,
            "Studio Dark switchTint must contrast white switch thumb")

        let darkAppearance = NSAppearance(named: .darkAqua)!
        var nordicCanvas: NSColor?
        var espressoCanvas: NSColor?
        Theme.activePreset = .nordicSlate
        darkAppearance.performAsCurrentDrawingAppearance {
            nordicCanvas = DashboardPalette.canvasNS.usingColorSpace(.sRGB)
        }
        Theme.activePreset = .warmEspresso
        darkAppearance.performAsCurrentDrawingAppearance {
            espressoCanvas = DashboardPalette.canvasNS.usingColorSpace(.sRGB)
        }
        assert(nordicCanvas != nil && espressoCanvas != nil && nordicCanvas != espressoCanvas,
               "Switching Theme.activePreset must update DashboardPalette.canvasNS")

        Theme.activePreset = .szcastDark
        assert(Theme.activePreset == .szcastDark, "activePreset should be szcastDark")

        assert(
            Theme.settingsFontFamily == nil,
            "Theme.settingsFontFamily starts nil before AppSettings initializes")
        assert(BundledFontCatalog.featuredFamilies == ["Plus Jakarta Sans"])
        let bundledDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("szcast/Resources/Fonts", isDirectory: true)
        BundledFontCatalog.registerFonts(in: bundledDir)
        let featured = BundledFontCatalog.featuredAvailableFamilies()
        let system = BundledFontCatalog.systemAvailableFamilies()
        assert(featured.contains("Plus Jakarta Sans"), "Bundled Plus Jakarta Sans must register")
        assert(!system.contains("Plus Jakarta Sans"), "Featured font must not duplicate in system list")

        // WCAG 2.1 AA >= 4.5:1 checks for DashboardPalette text tokens across all 6 presets.
        func srgbLuminance(_ color: NSColor) -> Double {
            let rgb = color.usingColorSpace(.sRGB)!
            func lin(_ c: Double) -> Double {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(Double(rgb.redComponent))
                + 0.7152 * lin(Double(rgb.greenComponent))
                + 0.0722 * lin(Double(rgb.blueComponent))
        }
        func contrastRatio(_ a: NSColor, _ b: NSColor) -> Double {
            let la = srgbLuminance(a)
            let lb = srgbLuminance(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        for preset in PaletteThemePreset.allCases {
            let spec = preset.settingsSpec
            for bg in [spec.darkCanvas, spec.darkCard, spec.darkSoft] {
                for (name, fg) in [
                    ("darkInk", spec.darkInk),
                    ("darkBody", spec.darkBody),
                    ("darkMuted", spec.darkMuted),
                    ("darkMutedSoft", spec.darkMutedSoft)
                ] {
                    assert(
                        contrastRatio(fg, bg) >= 4.5,
                        "\(preset.rawValue).\(name) failed WCAG AA 4.5:1")
                }
            }
            if !spec.forcesDark {
                for bg in [spec.lightCanvas, spec.lightCard, spec.lightSoft] {
                    for (name, fg) in [
                        ("lightInk", spec.lightInk),
                        ("lightBody", spec.lightBody),
                        ("lightMuted", spec.lightMuted),
                        ("lightMutedSoft", spec.lightMutedSoft)
                    ] {
                        assert(
                            contrastRatio(fg, bg) >= 4.5,
                            "\(preset.rawValue).\(name) failed WCAG AA 4.5:1")
                    }
                }
            }
        }
        let lightAppearance = NSAppearance(named: .aqua)!
        lightAppearance.performAsCurrentDrawingAppearance {
            let white = NSColor.white
            for (name, color) in [
                ("legalLink", NSColor(DashboardPalette.legalLink)),
                ("activeFlame", NSColor(DashboardPalette.activeFlame)),
                ("liveGreen", NSColor(DashboardPalette.liveGreen)),
                ("rawAmber", NSColor(DashboardPalette.rawAmber))
            ] {
                assert(
                    contrastRatio(color, white) >= 4.5,
                    "DashboardPalette.\(name) light failed WCAG AA 4.5:1")
            }
        }

        // Verify fun us light accent meets WCAG 2.1 AA >= 4.5:1 on surfaces, onAccent, and accentSoft.
        let funSpec = PaletteThemePreset.funUs.settingsSpec
        for (name, bg) in [
            ("lightCanvas", funSpec.lightCanvas),
            ("lightCard", funSpec.lightCard),
            ("lightSoft", funSpec.lightSoft),
            ("lightStrong", funSpec.lightStrong),
            ("lightOnAccent", funSpec.lightOnAccent)
        ] {
            assert(
                contrastRatio(funSpec.lightAccent, bg) >= 4.5,
                "fun-us.lightAccent vs \(name) failed WCAG AA 4.5:1")
        }
        let accentRGB = funSpec.lightAccent.usingColorSpace(.sRGB)!
        let cardRGB = funSpec.lightCard.usingColorSpace(.sRGB)!
        let softAlpha = accentRGB.alphaComponent * funSpec.lightAccentSoft.usingColorSpace(.sRGB)!.alphaComponent
        let blendedSoft = NSColor(
            srgbRed: accentRGB.redComponent * softAlpha + cardRGB.redComponent * (1 - softAlpha),
            green: accentRGB.greenComponent * softAlpha + cardRGB.greenComponent * (1 - softAlpha),
            blue: accentRGB.blueComponent * softAlpha + cardRGB.blueComponent * (1 - softAlpha),
            alpha: 1.0
        )
        assert(
            contrastRatio(funSpec.lightAccent, blendedSoft) >= 4.5,
            "fun-us.lightAccent vs lightAccentSoft failed WCAG AA 4.5:1")

        // Verify ThemeTokens parity and immutability across all 6 presets.
        for preset in PaletteThemePreset.allCases {
            let tokens = ThemeTokens.tokens(for: preset)
            assert(tokens.preset == preset, "ThemeTokens preset mismatch for \(preset)")
            assert(tokens.canvasNS == DashboardPalette.tokens(for: preset).canvas, "canvasNS parity failed")
            assert(tokens.accentNS == DashboardPalette.tokens(for: preset).accent, "accentNS parity failed")

            let spec = preset.settingsSpec
            // ThemeAppearancePolicy matrix across {light, dark}.
            if preset.forcesDark {
                assert(ThemeAppearancePolicy.windowAppearanceName(for: preset) == .darkAqua)
                assert(ThemeAppearancePolicy.windowAppearance(for: preset)?.name == .darkAqua)
                assert(ThemeAppearancePolicy.colorScheme(for: preset) == .dark)
                assert(ThemeAppearancePolicy.isDarkSurface(preset: preset, appEffectiveIsDark: false))
                assert(ThemeAppearancePolicy.isDarkSurface(preset: preset, appEffectiveIsDark: true))
            } else {
                assert(ThemeAppearancePolicy.windowAppearanceName(for: preset) == nil)
                assert(ThemeAppearancePolicy.windowAppearance(for: preset) == nil)
                assert(ThemeAppearancePolicy.colorScheme(for: preset) == nil)
                assert(!ThemeAppearancePolicy.isDarkSurface(preset: preset, appEffectiveIsDark: false))
                assert(ThemeAppearancePolicy.isDarkSurface(preset: preset, appEffectiveIsDark: true))
            }

            // Matte dark labStage in both Light and Dark appearances.
            let darkLab = tokens.labStage
            var darkLabRGB: NSColor?
            var lightLabRGB: NSColor?
            darkAppearance.performAsCurrentDrawingAppearance {
                darkLabRGB = NSColor(darkLab).usingColorSpace(.sRGB)
            }
            lightAppearance.performAsCurrentDrawingAppearance {
                lightLabRGB = NSColor(darkLab).usingColorSpace(.sRGB)
            }
            assert(darkLabRGB == lightLabRGB, "\(preset) labStage must stay identical in Light and Dark")
            assert(srgbLuminance(lightLabRGB!) < 0.1, "\(preset) labStage must remain matte dark")

            // Full Light WCAG AA matrix incl. lightStrong and accentSoft over card/soft/strong.
            if !spec.forcesDark {
                for (bgName, bg) in [
                    ("lightCanvas", spec.lightCanvas),
                    ("lightCard", spec.lightCard),
                    ("lightSoft", spec.lightSoft),
                    ("lightStrong", spec.lightStrong),
                ] {
                    for (fgName, fg) in [
                        ("lightInk", spec.lightInk),
                        ("lightBody", spec.lightBody),
                        ("lightMuted", spec.lightMuted),
                        ("lightMutedSoft", spec.lightMutedSoft),
                        ("lightAccent", spec.lightAccent),
                    ] {
                        assert(
                            contrastRatio(fg, bg) >= 4.5,
                            "\(preset.rawValue).\(fgName) vs \(bgName) = \(contrastRatio(fg, bg)) < 4.5")
                    }
                    let aRGB = spec.lightAccent.usingColorSpace(.sRGB)!
                    let bRGB = bg.usingColorSpace(.sRGB)!
                    let alpha = aRGB.alphaComponent * spec.lightAccentSoft.usingColorSpace(.sRGB)!.alphaComponent
                    let softBg = NSColor(
                        srgbRed: aRGB.redComponent * alpha + bRGB.redComponent * (1 - alpha),
                        green: aRGB.greenComponent * alpha + bRGB.greenComponent * (1 - alpha),
                        blue: aRGB.blueComponent * alpha + bRGB.blueComponent * (1 - alpha),
                        alpha: 1.0
                    )
                    assert(
                        contrastRatio(spec.lightAccent, softBg) >= 4.5,
                        "\(preset.rawValue).lightAccent vs accentSoft on \(bgName) "
                            + "= \(contrastRatio(spec.lightAccent, softBg)) < 4.5")

                    lightAppearance.performAsCurrentDrawingAppearance {
                        let g = NSColor(DashboardPalette.liveGreen).usingColorSpace(.sRGB)!
                        let fl = NSColor(DashboardPalette.activeFlame).usingColorSpace(.sRGB)!
                        let gSoft = NSColor(
                            srgbRed: g.redComponent * 0.14 + bRGB.redComponent * 0.86,
                            green: g.greenComponent * 0.14 + bRGB.greenComponent * 0.86,
                            blue: g.blueComponent * 0.14 + bRGB.blueComponent * 0.86,
                            alpha: 1.0
                        )
                        assert(
                            contrastRatio(g, gSoft) >= 4.5,
                            "liveGreen in greenSoft(0.14) on \(preset.rawValue).\(bgName) "
                                + "= \(contrastRatio(g, gSoft)) < 4.5")
                        assert(
                            contrastRatio(fl, bg) >= 4.5,
                            "activeFlame on \(preset.rawValue).\(bgName) = \(contrastRatio(fl, bg)) < 4.5")
                        let t3 = NSColor(Theme.Colors.textTertiary).usingColorSpace(.sRGB)!
                        let t3Blend = NSColor(
                            srgbRed: t3.redComponent * t3.alphaComponent + bRGB.redComponent * (1 - t3.alphaComponent),
                            green: t3.greenComponent * t3.alphaComponent + bRGB.greenComponent * (1 - t3.alphaComponent),
                            blue: t3.blueComponent * t3.alphaComponent + bRGB.blueComponent * (1 - t3.alphaComponent),
                            alpha: 1.0
                        )
                        assert(
                            contrastRatio(t3Blend, bg) >= 4.5,
                            "Theme.Colors.textTertiary light on \(preset.rawValue).\(bgName) "
                                + "= \(contrastRatio(t3Blend, bg)) < 4.5")
                    }
                }
                assert(
                    contrastRatio(spec.lightAccent, spec.lightOnAccent) >= 4.5,
                    "\(preset.rawValue).lightAccent vs lightOnAccent failed WCAG AA 4.5:1")
            }
        }

        // Destructive button fills and disabled pairs meet WCAG AA 4.5:1 in both Light and Dark.
        darkAppearance.performAsCurrentDrawingAppearance {
            let fill = NSColor(DashboardPalette.destructiveFill)
            let pressed = NSColor(DashboardPalette.destructiveFillPressed)
            let dis = NSColor(DashboardPalette.destructiveDisabledFill)
            let err = NSColor(DashboardPalette.errorText)
            assert(contrastRatio(.white, fill) >= 4.5, "Dark destructiveFill vs white < 4.5")
            assert(contrastRatio(.white, pressed) >= 4.5, "Dark destructiveFillPressed vs white < 4.5")
            assert(contrastRatio(err, dis) >= 4.5, "Dark errorText vs destructiveDisabledFill < 4.5")
        }
        lightAppearance.performAsCurrentDrawingAppearance {
            let fill = NSColor(DashboardPalette.destructiveFill)
            let pressed = NSColor(DashboardPalette.destructiveFillPressed)
            let dis = NSColor(DashboardPalette.destructiveDisabledFill)
            let err = NSColor(DashboardPalette.errorText)
            assert(contrastRatio(.white, fill) >= 4.5, "Light destructiveFill vs white < 4.5")
            assert(contrastRatio(.white, pressed) >= 4.5, "Light destructiveFillPressed vs white < 4.5")
            assert(contrastRatio(err, dis) >= 4.5, "Light errorText vs destructiveDisabledFill < 4.5")
        }

        print("PaletteThemePresetTest passed successfully.")
    }
}
