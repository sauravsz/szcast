import SwiftUI

extension AppSettings {
    func applyFunThemeTypography() {
        let jakarta = BundledFontDefaults.family
        settingsFontFamily = jakarta
        launcherFontFamily = jakarta
        defaults.set(jakarta, forKey: AppSettingsKey.chatFontFamily.rawValue)
    }

    var paletteMetrics: InterfaceMetrics {
        InterfaceMetrics(
            scale: interfaceSize.scale,
            rowTitleSize: launcherRowTitleFontSize,
            rowSubtitleSize: launcherRowSubtitleFontSize,
            fontFamily: launcherFontFamily
        )
    }

    func palettePosition(on display: String) -> CGPoint? {
        palettePositions[display].flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
    }

    func setPalettePosition(_ offset: CGPoint?, on display: String, expandedCenter: Bool) {
        if offset != nil && expandedCenter {
            paletteExpandedCenterDisplays.insert(display)
        } else {
            paletteExpandedCenterDisplays.remove(display)
        }
        guard let offset else {
            palettePositions.removeValue(forKey: display)
            return
        }
        palettePositions[display] = [offset.x, offset.y]
    }

    var fileSearchEffectiveIgnorePatterns: [String] {
        FileSearchIgnoreList.patterns(
            added: fileSearchIgnorePatterns, removedDefaults: fileSearchRemovedDefaultPatterns)
    }

    var dictationCleanupMode: DictationCleanupMode {
        get { DictationCleanupMode.resolve(s1Enabled: dictationS1Enabled, alwaysPolish: dictationAlwaysPolish) }
        set {
            let flags = newValue.flags
            dictationS1Enabled = flags.s1Enabled
            dictationAlwaysPolish = flags.alwaysPolish
        }
    }

    /// With no per-app list the bundle follows macOS's languages, so this runs before any lookup.
    static func pinLanguage() {
        UserDefaults.standard.set([storedLanguage.rawValue], forKey: AppSettingsKey.language.rawValue)
    }

    /// The app's own domain only: a plain read falls through to the global list.
    static var storedLanguage: AppLanguage {
        AppLanguage(
            storedPreferences: Bundle.main.bundleIdentifier
                .flatMap(UserDefaults.standard.persistentDomain(forName:))?[AppSettingsKey.language.rawValue]
                as? [String], systemPreferences: SystemLanguages.preferred)
    }

    /// Parses integer defaults from plist `Int`, non-bool `NSNumber`, or `NSArgumentDomain` numeric strings.
    static func storedInt(forKey key: String, in defaults: UserDefaults) -> Int? {
        StoredDefaults.int(forKey: key, in: defaults)
    }
}
