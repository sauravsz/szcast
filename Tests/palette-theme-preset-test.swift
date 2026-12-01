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
        assert(
            Theme.activePreset.panelOpaqueBackground.light == Theme.activePreset.panelOpaqueBackground.dark,
            "funUs must stay dark in both appearance variants")
        assert(
            Theme.activePreset.panelOpaqueBackground.dark == NSColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 1.0),
            "funUs panelOpaqueBackground should be warm charcoal dark")

        Theme.activePreset = .szcastDark
        assert(Theme.activePreset == .szcastDark, "activePreset should be szcastDark")

        assert(Theme.settingsFontFamily == nil, "settingsFontFamily must default to System Default (nil)")
        assert(BundledFontCatalog.featuredFamilies == ["Plus Jakarta Sans"])
        let bundledDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("szcast/Resources/Fonts", isDirectory: true)
        BundledFontCatalog.registerFonts(in: bundledDir)
        let featured = BundledFontCatalog.featuredAvailableFamilies()
        let system = BundledFontCatalog.systemAvailableFamilies()
        assert(featured.contains("Plus Jakarta Sans"), "Bundled Plus Jakarta Sans must register")
        assert(!system.contains("Plus Jakarta Sans"), "Featured font must not duplicate in system list")

        print("PaletteThemePresetTest passed successfully.")
    }
}
