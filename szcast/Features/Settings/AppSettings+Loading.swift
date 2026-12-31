import Foundation

struct DisplayTweaksDefaults {
    let enabled: Bool
    let displayID: UInt32
    let red: Double
    let green: Double
    let blue: Double
    let blacks: Double
    let shadows: Double
    let highlights: Double
    let whites: Double
    let contrast: Double
    let brightness: Double
    let preset: String
    let gammaSet: DisplayTweaksService.GammaSetData
}

extension AppSettings {
    static func loadDisplayTweaks(from defaults: UserDefaults) -> DisplayTweaksDefaults {
        let enabled: Bool
        let displayID: UInt32
        let red: Double
        let green: Double
        let blue: Double
        let blacks: Double
        let shadows: Double
        let highlights: Double
        let whites: Double
        let contrast: Double
        let brightness: Double
        let preset: String
        let gammaSet: DisplayTweaksService.GammaSetData

        let isTweaksEnabled = defaults.bool(forKey: AppSettingsKey.displayTweaksEnabled.rawValue)
        enabled = isTweaksEnabled
        displayID =
            StoredDefaults.uint32(forKey: AppSettingsKey.displayTweaksDisplayID.rawValue, in: defaults) ?? 0
        let hasMigratedDisplayTweaks = defaults.bool(forKey: AppSettingsKey.displayTweaksV1Migrated.rawValue)
        let rawRed = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksRed.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawGreen = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksGreen.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawBlue = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksBlue.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawBlacks = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksBlacks.rawValue, in: defaults, range: -100...200, fallback: 0.0)
        let rawShadows = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksShadows.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawHighlights = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksHighlights.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawWhites = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksWhites.rawValue, in: defaults, range: -100...200, fallback: 100.0)
        let rawContrast = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksContrast.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawBrightness = StoredDefaults.clampedDouble(
            forKey: AppSettingsKey.displayTweaksBrightness.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        if hasMigratedDisplayTweaks {
            red = rawRed
            green = rawGreen
            blue = rawBlue
            blacks = rawBlacks
            shadows = rawShadows
            highlights = rawHighlights
            whites = rawWhites
            contrast = rawContrast
            brightness = rawBrightness
        } else {
            let migratedRed = rawRed <= 2.0 ? 50.0 : rawRed
            let migratedGreen = rawGreen <= 2.0 ? 50.0 : rawGreen
            let migratedBlue = rawBlue <= 2.0 ? 50.0 : rawBlue
            let migratedBlacks = rawBlacks <= 1.0 && rawBlacks > 0.0 ? rawBlacks * 100.0 : rawBlacks
            let migratedShadows = rawShadows <= 1.0 && rawShadows >= -1.0 ? 50.0 + rawShadows * 50.0 : rawShadows
            let migratedHighlights = rawHighlights <= 1.0 && rawHighlights >= -1.0 ? 50.0 + rawHighlights * 50.0 : rawHighlights
            let migratedWhites = rawWhites <= 1.0 ? 100.0 : rawWhites
            let migratedContrast = rawContrast <= 1.0 && rawContrast >= -1.0 ? 50.0 + rawContrast * 50.0 : rawContrast
            let migratedBrightness = rawBrightness <= 1.0 && rawBrightness >= -1.0 ? 50.0 + rawBrightness * 50.0 : rawBrightness
            red = migratedRed
            green = migratedGreen
            blue = migratedBlue
            blacks = migratedBlacks
            shadows = migratedShadows
            highlights = migratedHighlights
            whites = migratedWhites
            contrast = migratedContrast
            brightness = migratedBrightness
            defaults.set(migratedRed, forKey: AppSettingsKey.displayTweaksRed.rawValue)
            defaults.set(migratedGreen, forKey: AppSettingsKey.displayTweaksGreen.rawValue)
            defaults.set(migratedBlue, forKey: AppSettingsKey.displayTweaksBlue.rawValue)
            defaults.set(migratedBlacks, forKey: AppSettingsKey.displayTweaksBlacks.rawValue)
            defaults.set(migratedShadows, forKey: AppSettingsKey.displayTweaksShadows.rawValue)
            defaults.set(migratedHighlights, forKey: AppSettingsKey.displayTweaksHighlights.rawValue)
            defaults.set(migratedWhites, forKey: AppSettingsKey.displayTweaksWhites.rawValue)
            defaults.set(migratedContrast, forKey: AppSettingsKey.displayTweaksContrast.rawValue)
            defaults.set(migratedBrightness, forKey: AppSettingsKey.displayTweaksBrightness.rawValue)
            defaults.set(true, forKey: AppSettingsKey.displayTweaksV1Migrated.rawValue)
        }
        let savedPreset = defaults.string(forKey: AppSettingsKey.displayTweaksPreset.rawValue) ?? "Default"
        preset = savedPreset
        if let data = defaults.data(forKey: AppSettingsKey.displayTweaksGammaSetData.rawValue),
           let decoded = try? JSONDecoder().decode(DisplayTweaksService.GammaSetData.self, from: data) {
            gammaSet = decoded
        } else {
            let preset = DisplayTweaksPreset(rawValue: savedPreset) ?? .gammaControl
            gammaSet = DisplayTweaksService.GammaSetData.make(
                for: preset == .neutral && isTweaksEnabled ? .gammaControl : preset)
        }

        return DisplayTweaksDefaults(
            enabled: enabled,
            displayID: displayID,
            red: red,
            green: green,
            blue: blue,
            blacks: blacks,
            shadows: shadows,
            highlights: highlights,
            whites: whites,
            contrast: contrast,
            brightness: brightness,
            preset: preset,
            gammaSet: gammaSet
        )
    }
}
