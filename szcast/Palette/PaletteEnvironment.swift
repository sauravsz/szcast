import SwiftUI

/// A stored environment value would freeze at panel-build time; a body re-reads under Observation.
private struct InterfaceMetricsScope: ViewModifier {
    let settings: AppSettings

    func body(content: Content) -> some View {
        let metrics = InterfaceMetrics(
            scale: settings.interfaceSize.scale,
            rowTitleSize: settings.launcherRowTitleFontSize,
            rowSubtitleSize: settings.launcherRowSubtitleFontSize,
            fontFamily: settings.launcherFontFamily
        )
        content
            .environment(\.metrics, metrics)
            .environment(\.paletteThemePreset, settings.appThemePreset)
            .environment(\.themeTokens, ThemeTokens.tokens(for: settings.appThemePreset))
            .preferredColorScheme(ThemeAppearancePolicy.colorScheme(for: settings.appThemePreset))
    }
}

extension View {
    /// Shared, so the ⌘K menu's own hosted hierarchy cannot drift from the palette's.
    func paletteEnvironment(_ core: AppCore) -> some View {
        self
            .modifier(InterfaceMetricsScope(settings: core.settings))
            .environment(core)
            .environment(core.settings)
            .environment(core.palette)
            .environment(core.appIndex)
            .environment(core.clipboardStore)
            .environment(core.favorites)
            .environment(core.visibility)
            .environment(core.aliases)
            .environment(core.fallbacks)
            .environment(core.calcHistory)
            .environment(core.currencyRates)
            .environment(core.emojiIndex)
            .environment(core.emojiAISearch)
            .environment(core.frequentEmoji)
            .environment(core.fileSearch)
            .environment(core.dictionary)
            .environment(core.menuSearch)
            .environment(core.windowSwitch)
            .environment(core.runningApps)
            .environment(core.hotKeys)
            .environment(core.uninstall)
            .environment(core.quicklinks)
            .environment(core.snippetsStore)
            .environment(core.extensions)
            .environment(core.calendarStore)
            .environment(core.meetingClock)
            .environment(core.updateCoordinator)
            .environment(core.rootWidgetStore)
            .environment(core.nowPlayingService)
            .environment(core.extensionWidgetManager)
            .motionScope()
    }
}
