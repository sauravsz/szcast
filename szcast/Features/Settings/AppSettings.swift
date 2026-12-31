import EventKit
import SwiftUI

/// Delay before a closed palette pops to root; an unset key reads as `.immediately`.
enum PopToRootTimeout: Int, CaseIterable, Identifiable, Sendable {
    case immediately = 0
    case afterFive = 5
    case afterFifteen = 15
    case afterThirty = 30
    case afterSixty = 60
    case afterNinety = 90

    var id: Int { rawValue }

    var title: String {
        self == .immediately
            ? String(localized: "Immediately") : String(localized: "After \(rawValue) seconds")
    }

    var interval: TimeInterval { TimeInterval(rawValue) }
}

/// How early the join card appears, and how long past the start it stays. See UpcomingWindow.
enum JoinWindow: Int, CaseIterable, Identifiable, Sendable {
    case one = 1
    case two = 2
    case five = 5
    case ten = 10
    case fifteen = 15

    var id: Int { rawValue }

    var title: String { String(localized: "\(rawValue) minutes") }
}

/// How early the calendar item picks the next event up. Zero, which `integer(forKey:)` also
/// returns unset, keeps it for the rest of today.
enum MenuBarEvents: Int, CaseIterable, Identifiable, Sendable {
    case today = 0
    case two = 2
    case five = 5
    case ten = 10
    case thirty = 30

    var id: Int { rawValue }

    var title: String {
        self == .today ? String(localized: "Today") : String(localized: "\(rawValue) minutes before")
    }
}

/// The calendar's independent menu-bar presence. Zero matches an unset preference.
enum CalendarMenuBarDisplay: Int, CaseIterable, Identifiable, Sendable {
    case disabled = 0
    case meetingIcon = 1
    case meetingTitle = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .disabled: String(localized: "Disabled")
        case .meetingIcon: String(localized: "Meeting Icon")
        case .meetingTitle: String(localized: "Meeting Title")
        }
    }
}

enum CalendarLauncherLimit: Int, CaseIterable, Identifiable, Sendable {
    case one = 1
    case three = 3
    case five = 5
    case all = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .one, .three, .five: String(localized: "\(rawValue) next")
        case .all: String(localized: "All")
        }
    }

    var maximum: Int? { self == .all ? nil : rawValue }
}

/// Whether a started event remains in the menu bar long enough to show its time left.
enum HideCurrentEvent: Int, CaseIterable, Identifiable, Sendable {
    case dontHide = -1
    case automatically = 0
    case afterFive = 5
    case afterTen = 10
    case afterThirty = 30

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .dontHide: String(localized: "Keep visible — show time left")
        case .automatically: String(localized: "Automatically")
        default: String(localized: "After \(rawValue) minutes")
        }
    }

    var hidesAtStart: Bool { self == .automatically }
    var minutes: Int? { rawValue > 0 ? rawValue : nil }
}

@MainActor
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults = UserDefaults.standard
    private typealias Key = AppSettingsKey

    /// What `AppIndex` scans, in scan order; editing it re-indexes, being observed.
    var searchScopes: [String] {
        didSet { defaults.set(searchScopes, forKey: Key.searchScopes.rawValue) }
    }

    var launcherShowsSuggestions: Bool {
        didSet {
            defaults.set(launcherShowsSuggestions, forKey: Key.launcherShowsSuggestions.rawValue)
        }
    }

    /// How loose a fuzzy root-search hit may be and still show.
    var rootSearchSensitivity: SearchSensitivity {
        didSet {
            defaults.set(rootSearchSensitivity.rawValue, forKey: Key.rootSearchSensitivity.rawValue)
        }
    }

    var adaptiveLearningEnabled: Bool {
        didSet {
            defaults.set(adaptiveLearningEnabled, forKey: Key.adaptiveLearningEnabled.rawValue)
        }
    }

    var adaptiveLearningUsesContext: Bool {
        didSet {
            defaults.set(adaptiveLearningUsesContext, forKey: Key.adaptiveLearningUsesContext.rawValue)
        }
    }

    var adaptiveLearningExcludedApps: [String] {
        didSet {
            defaults.set(adaptiveLearningExcludedApps, forKey: Key.adaptiveLearningExcludedApps.rawValue)
        }
    }

    var adaptiveLearningExcludedPaths: [String] {
        didSet {
            defaults.set(adaptiveLearningExcludedPaths, forKey: Key.adaptiveLearningExcludedPaths.rawValue)
        }
    }

    /// Ships on, unlike every other feature switch: a launcher is expected to keep history.
    var clipboardEnabled: Bool {
        didSet { defaults.set(clipboardEnabled, forKey: Key.clipboardEnabled.rawValue) }
    }

    var clipboardTextSearchEnabled: Bool {
        didSet { defaults.set(clipboardTextSearchEnabled, forKey: Key.clipboardTextSearchEnabled.rawValue) }
    }

    var clipboardFetchLinkPreviews: Bool {
        didSet {
            defaults.set(clipboardFetchLinkPreviews, forKey: Key.clipboardFetchLinkPreviews.rawValue)
        }
    }

    var clipboardRetention: ClipboardRetention {
        didSet {
            defaults.set(clipboardRetention.rawValue, forKey: Key.clipboardRetention.rawValue)
        }
    }

    /// Bundle IDs never recorded from; ordered, so the Settings list stays stable.
    var clipboardDisabledApps: [String] {
        didSet { defaults.set(clipboardDisabledApps, forKey: Key.clipboardDisabledApps.rawValue) }
    }

    /// What ↵ does on a clipboard entry; Paste takes the chord the chosen action leaves free.
    var clipboardDefaultAction: ClipboardDefaultAction {
        didSet {
            defaults.set(
                clipboardDefaultAction.rawValue, forKey: Key.clipboardDefaultAction.rawValue)
        }
    }

    var launchAtLogin: Bool {
        didSet { LaunchAtLogin.set(launchAtLogin) }
    }

    var usageCountEnabled: Bool {
        didSet { defaults.set(usageCountEnabled, forKey: Key.usageCountEnabled.rawValue) }
    }

    var eyeBreaksEnabled: Bool {
        didSet { defaults.set(eyeBreaksEnabled, forKey: Key.eyeBreaksEnabled.rawValue) }
    }

    var eyeBreakInterval: Int {
        didSet { defaults.set(eyeBreakInterval, forKey: Key.eyeBreakInterval.rawValue) }
    }

    var eyeBreakDuration: Int {
        didSet { defaults.set(eyeBreakDuration, forKey: Key.eyeBreakDuration.rawValue) }
    }

    var eyeBreakStrict: Bool {
        didSet { defaults.set(eyeBreakStrict, forKey: Key.eyeBreakStrict.rawValue) }
    }

    var eyeBreakSmartPause: Bool {
        didSet { defaults.set(eyeBreakSmartPause, forKey: Key.eyeBreakSmartPause.rawValue) }
    }

    var eyeBreakBlinkMinutes: Int {
        didSet { defaults.set(eyeBreakBlinkMinutes, forKey: Key.eyeBreakBlinkMinutes.rawValue) }
    }

    var eyeBreakPostureMinutes: Int {
        didSet { defaults.set(eyeBreakPostureMinutes, forKey: Key.eyeBreakPostureMinutes.rawValue) }
    }

    /// The launcher icon's visibility; dragging the icon out of the menu bar turns it off.
    var showInMenuBar: Bool {
        didSet { defaults.set(showInMenuBar, forKey: Key.showInMenuBar.rawValue) }
    }

    var automaticallyCheckForUpdates: Bool {
        didSet {
            defaults.set(
                automaticallyCheckForUpdates, forKey: Key.automaticallyCheckForUpdates.rawValue)
        }
    }

    /// The physical key remapped to the Hyper chord; `HyperKeyManager` reacts via its observer.
    var hyperKey: HyperKeyPhysicalKey {
        didSet { defaults.set(hyperKey.rawValue, forKey: Key.hyperKey.rawValue) }
    }

    var hyperKeyIncludesShift: Bool {
        didSet { defaults.set(hyperKeyIncludesShift, forKey: Key.hyperKeyIncludesShift.rawValue) }
    }

    var hyperKeyQuickPress: HyperKeyQuickPress {
        didSet {
            defaults.set(hyperKeyQuickPress.rawValue, forKey: Key.hyperKeyQuickPress.rawValue)
        }
    }

    var hyperKeySecureInputCompatibility: Bool {
        didSet {
            defaults.set(
                hyperKeySecureInputCompatibility,
                forKey: Key.hyperKeySecureInputCompatibility.rawValue)
        }
    }

    /// Preferred skin tone applied to modifier-capable emoji at render and copy time.
    var emojiSkinTone: EmojiSkinTone {
        didSet { defaults.set(emojiSkinTone.rawValue, forKey: Key.emojiSkinTone.rawValue) }
    }

    /// Grid density used when the emoji picker opens; in-session zoom remains temporary.
    var emojiGridColumns: EmojiGridColumns {
        didSet { defaults.set(emojiGridColumns.rawValue, forKey: Key.emojiGridColumns.rawValue) }
    }

    /// Primary action when pressing Return in the Emoji & Symbols picker (.paste vs .copy).
    var emojiPrimaryAction: EmojiPrimaryAction {
        didSet { defaults.set(emojiPrimaryAction.rawValue, forKey: Key.emojiPrimaryAction.rawValue) }
    }

    /// Whether to automatically store search terms as custom keywords when an emoji is copied/pasted.
    var emojiSaveAIKeywords: Bool {
        didSet { defaults.set(emojiSaveAIKeywords, forKey: Key.emojiSaveAIKeywords.rawValue) }
    }

    /// How long a closed palette keeps its state before popping back to the root launcher.
    var popToRootTimeout: PopToRootTimeout {
        didSet { defaults.set(popToRootTimeout.rawValue, forKey: Key.popToRootTimeout.rawValue) }
    }

    var escapeKeyBehavior: EscapeKeyBehavior {
        didSet { defaults.set(escapeKeyBehavior.rawValue, forKey: Key.escapeKeyBehavior.rawValue) }
    }

    /// Follow macOS, or pin szcast to one appearance. Applied by `AppCore.applyAppearance()`.
    var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance.rawValue) }
    }

    var iconStyle: IconStyle {
        didSet { defaults.set(iconStyle.rawValue, forKey: Key.iconStyle.rawValue) }
    }

    /// Curated native theme preset for the palette and windows.
    var appThemePreset: PaletteThemePreset {
        didSet {
            defaults.set(appThemePreset.rawValue, forKey: Key.appThemePreset.rawValue)
            Theme.activePreset = appThemePreset
            if appThemePreset == .funUs && oldValue != .funUs {
                applyFunThemeTypography()
            }
        }
    }

    func applyFunThemeTypography() {
        let jakarta = BundledFontDefaults.family
        settingsFontFamily = jakarta
        launcherFontFamily = jakarta
        defaults.set(jakarta, forKey: Key.chatFontFamily.rawValue)
    }

    /// Whether Stats system monitoring is enabled.
    var statsEnabled: Bool {
        didSet { defaults.set(statsEnabled, forKey: Key.statsEnabled.rawValue) }
    }
    var statsCPUEnabled: Bool {
        didSet { defaults.set(statsCPUEnabled, forKey: Key.statsCPUEnabled.rawValue) }
    }
    var statsRAMEnabled: Bool {
        didSet { defaults.set(statsRAMEnabled, forKey: Key.statsRAMEnabled.rawValue) }
    }
    var statsDiskEnabled: Bool {
        didSet { defaults.set(statsDiskEnabled, forKey: Key.statsDiskEnabled.rawValue) }
    }
    var statsBatteryEnabled: Bool {
        didSet { defaults.set(statsBatteryEnabled, forKey: Key.statsBatteryEnabled.rawValue) }
    }
    var statsNetworkEnabled: Bool {
        didSet { defaults.set(statsNetworkEnabled, forKey: Key.statsNetworkEnabled.rawValue) }
    }
    var statsCPUMenuBar: Bool {
        didSet { defaults.set(statsCPUMenuBar, forKey: Key.statsCPUMenuBar.rawValue) }
    }
    var statsRAMMenuBar: Bool {
        didSet { defaults.set(statsRAMMenuBar, forKey: Key.statsRAMMenuBar.rawValue) }
    }
    var statsDiskMenuBar: Bool {
        didSet { defaults.set(statsDiskMenuBar, forKey: Key.statsDiskMenuBar.rawValue) }
    }
    var statsBatteryMenuBar: Bool {
        didSet { defaults.set(statsBatteryMenuBar, forKey: Key.statsBatteryMenuBar.rawValue) }
    }
    var statsNetworkMenuBar: Bool {
        didSet { defaults.set(statsNetworkMenuBar, forKey: Key.statsNetworkMenuBar.rawValue) }
    }
    var statsMenuBarSpacing: Double {
        didSet {
            let clamped = min(max(statsMenuBarSpacing.rounded(), 0), 12)
            if statsMenuBarSpacing != clamped {
                statsMenuBarSpacing = clamped
            }
            defaults.set(clamped, forKey: Key.statsMenuBarSpacing.rawValue)
        }
    }
    var statsRefreshInterval: Double {
        didSet { defaults.set(statsRefreshInterval, forKey: Key.statsRefreshInterval.rawValue) }
    }

    /// Whether built-in TOTP (2FA) authenticator is enabled.
    var totpEnabled: Bool {
        didSet { defaults.set(totpEnabled, forKey: Key.totpEnabled.rawValue) }
    }

    /// Whether KeeSZ password search is enabled.
    var keeszEnabled: Bool {
        didSet { defaults.set(keeszEnabled, forKey: Key.keeszEnabled.rawValue) }
    }
    /// Whether Bitwarden vault extension is enabled.
    var bitwardenEnabled: Bool {
        didSet { defaults.set(bitwardenEnabled, forKey: Key.bitwardenEnabled.rawValue) }
    }
    var autofillProvider: AutofillProvider {
        didSet { defaults.set(autofillProvider.rawValue, forKey: Key.autofillProvider.rawValue) }
    }

    /// Whether DuckDuckGo Email Protection address generator is enabled.
    var duckDuckGoEmailEnabled: Bool {
        didSet { defaults.set(duckDuckGoEmailEnabled, forKey: Key.duckDuckGoEmailEnabled.rawValue) }
    }

    /// Whether Systems Reader extension commands & settings are enabled.
    var systemsReaderEnabled: Bool {
        didSet { defaults.set(systemsReaderEnabled, forKey: Key.systemsReaderEnabled.rawValue) }
    }

    /// Base origin URL for Systems Reader API requests.
    var systemsReaderBaseURL: String {
        didSet { defaults.set(systemsReaderBaseURL, forKey: Key.systemsReaderBaseURL.rawValue) }
    }

    /// Default save queue location (`inbox`, `later`, `archive`) for quick commands.
    var systemsReaderDefaultLocation: String {
        didSet { defaults.set(systemsReaderDefaultLocation, forKey: Key.systemsReaderDefaultLocation.rawValue) }
    }

    /// Whether Clean Keyboard mode is enabled.
    var cleanKeyboardEnabled: Bool {
        didSet { defaults.set(cleanKeyboardEnabled, forKey: Key.cleanKeyboardEnabled.rawValue) }
    }

    /// Default lock duration in seconds for Clean Keyboard mode.
    var cleanKeyboardDefaultDuration: Int {
        didSet {
            let clamped = cleanKeyboardDefaultDuration > 0 ? cleanKeyboardDefaultDuration : 60
            if clamped != cleanKeyboardDefaultDuration {
                cleanKeyboardDefaultDuration = clamped
                return
            }
            defaults.set(clamped, forKey: Key.cleanKeyboardDefaultDuration.rawValue)
        }
    }

    /// The per-app key System Settings writes too, so the two never disagree.
    var language: AppLanguage {
        didSet { defaults.set([language.rawValue], forKey: Key.language.rawValue) }
    }

    /// Which separators the calculator reads and writes; `.system` follows Language & Region.
    var calcNumberStyle: CalcNumberStyle {
        didSet { defaults.set(calcNumberStyle.rawValue, forKey: Key.calcNumberStyle.rawValue) }
    }

    /// Scales the palette and its floating siblings only. Read through `InterfaceSize.metrics`.
    var interfaceSize: InterfaceSize {
        didSet {
            defaults.set(interfaceSize.rawValue, forKey: Key.interfaceSize.rawValue)
            let shift = Double(
                (oldValue.metrics.size.panelWidth - interfaceSize.metrics.size.panelWidth) / 2)
            if shift != 0 {
                palettePositions = palettePositions.mapValues { offset in
                    offset.count == 2 ? [offset[0] + shift, offset[1]] : offset
                }
            }
        }
    }

    var paletteMetrics: InterfaceMetrics {
        InterfaceMetrics(
            scale: interfaceSize.scale,
            rowTitleSize: launcherRowTitleFontSize,
            rowSubtitleSize: launcherRowSubtitleFontSize,
            fontFamily: launcherFontFamily
        )
    }

    /// Font size for search result titles in the launcher palette (default: 14pt).
    var launcherRowTitleFontSize: CGFloat {
        didSet { defaults.set(Double(launcherRowTitleFontSize), forKey: Key.launcherRowTitleFontSize.rawValue) }
    }

    /// Font size for search result subtitles and trailing labels in the launcher palette (default: 12pt).
    var launcherRowSubtitleFontSize: CGFloat {
        didSet { defaults.set(Double(launcherRowSubtitleFontSize), forKey: Key.launcherRowSubtitleFontSize.rawValue) }
    }

    /// Font size for row titles in Settings (default: 13pt).
    var settingsRowTitleFontSize: CGFloat {
        didSet { defaults.set(Double(settingsRowTitleFontSize), forKey: Key.settingsRowTitleFontSize.rawValue) }
    }

    /// Font size for subtitles, descriptions, and helper text in Settings (default: 11pt).
    var settingsRowSubtitleFontSize: CGFloat {
        didSet { defaults.set(Double(settingsRowSubtitleFontSize), forKey: Key.settingsRowSubtitleFontSize.rawValue) }
    }

    /// Custom font family for launcher text; nil uses the system font.
    var launcherFontFamily: String? {
        didSet { defaults.set(launcherFontFamily, forKey: Key.launcherFontFamily.rawValue) }
    }

    /// Custom font family for Settings UI; nil uses the system font.
    var settingsFontFamily: String? {
        didSet {
            defaults.set(settingsFontFamily, forKey: Key.settingsFontFamily.rawValue)
            Theme.settingsFontFamily = settingsFontFamily
        }
    }

    /// Summon the launcher as a slim search bar that expands into the full list on typing.
    var compactMode: Bool {
        didSet { defaults.set(compactMode, forKey: Key.compactMode.rawValue) }
    }

    var showWidgetsInCompactMode: Bool {
        didSet { defaults.set(showWidgetsInCompactMode, forKey: Key.showWidgetsInCompactMode.rawValue) }
    }

    var compactBarCommands: [CommandID] {
        didSet { defaults.set(compactBarCommands.map(\.rawValue), forKey: Key.compactBarCommands.rawValue) }
    }

    /// Summon the palette on the display under the pointer instead of the one holding the menu bar.
    var openOnCursorScreen: Bool {
        didSet { defaults.set(openOnCursorScreen, forKey: Key.openOnCursorScreen.rawValue) }
    }

    var autoSwitchInputSourceID: String? {
        didSet {
            guard let autoSwitchInputSourceID else {
                defaults.removeObject(forKey: Key.autoSwitchInputSource.rawValue)
                return
            }
            defaults.set(autoSwitchInputSourceID, forKey: Key.autoSwitchInputSource.rawValue)
        }
    }

    /// Lets the panel be dragged by its top edge; off by default, so most launches never grab it.
    var paletteDraggable: Bool {
        didSet { defaults.set(paletteDraggable, forKey: Key.paletteDraggable.rawValue) }
    }

    /// Off, every surface changes at once; on, Reduce Motion still trims movement where it did.
    var animationsEnabled: Bool {
        didSet { defaults.set(animationsEnabled, forKey: Key.animationsEnabled.rawValue) }
    }

    /// Where a drag left the panel's top-left, per display and relative to it.
    var palettePositions: [String: [Double]] {
        didSet { defaults.set(palettePositions, forKey: Key.palettePosition.rawValue) }
    }

    var paletteExpandedCenterDisplays: Set<String> {
        didSet {
            defaults.set(
                Array(paletteExpandedCenterDisplays),
                forKey: Key.paletteExpandedCenterDisplays.rawValue)
        }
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

    // Feature switches, off out of the box, and off means fully off.
    var fileSearchEnabled: Bool {
        didSet { defaults.set(fileSearchEnabled, forKey: Key.fileSearchEnabled.rawValue) }
    }

    /// Tilde-abbreviated, so a backup taken on one machine still points somewhere on another.
    var fileSearchScopes: [String] {
        didSet { defaults.set(fileSearchScopes, forKey: Key.fileSearchScopes.rawValue) }
    }

    /// Only what the user added; the shipped rules are compiled into `FileSearchIgnoreList`.
    var fileSearchIgnorePatterns: [String] {
        didSet {
            defaults.set(fileSearchIgnorePatterns, forKey: Key.fileSearchIgnorePatterns.rawValue)
        }
    }

    var fileSearchRemovedDefaultPatterns: [String] {
        didSet {
            defaults.set(
                fileSearchRemovedDefaultPatterns,
                forKey: Key.fileSearchRemovedDefaultPatterns.rawValue)
        }
    }

    var fileSearchEffectiveIgnorePatterns: [String] {
        FileSearchIgnoreList.patterns(
            added: fileSearchIgnorePatterns, removedDefaults: fileSearchRemovedDefaultPatterns)
    }

    var fileSearchShowInLauncher: Bool {
        didSet {
            defaults.set(fileSearchShowInLauncher, forKey: Key.fileSearchShowInLauncher.rawValue)
        }
    }

    var fileSearchIncludesHiddenFiles: Bool {
        didSet {
            defaults.set(
                fileSearchIncludesHiddenFiles, forKey: Key.fileSearchIncludesHiddenFiles.rawValue)
        }
    }

    var notesEnabled: Bool {
        didSet { defaults.set(notesEnabled, forKey: Key.notesEnabled.rawValue) }
    }

    var dictationEnabled: Bool {
        didSet { defaults.set(dictationEnabled, forKey: Key.dictationEnabled.rawValue) }
    }

    var dictationMode: DictationMode {
        didSet { defaults.set(dictationMode.rawValue, forKey: Key.dictationMode.rawValue) }
    }

    var dictationModel: DictationModel {
        didSet { defaults.set(dictationModel.rawValue, forKey: Key.dictationModel.rawValue) }
    }

    /// Nil lets macOS follow the system input device as it changes.
    var dictationMicrophone: String? {
        didSet { defaults.set(dictationMicrophone, forKey: Key.dictationMicrophone.rawValue) }
    }

    var dictationDestination: DictationDestination {
        didSet { defaults.set(dictationDestination.rawValue, forKey: Key.dictationDestination.rawValue) }
    }

    var remoteDesktopPasteMode: RemoteDesktopPasteMode {
        didSet { defaults.set(remoteDesktopPasteMode.rawValue, forKey: Key.remoteDesktopPasteMode.rawValue) }
    }

    var dictationLivePreviewEnabled: Bool {
        didSet { defaults.set(dictationLivePreviewEnabled, forKey: Key.dictationLivePreviewEnabled.rawValue) }
    }

    var dictationAdaptsCapitalization: Bool {
        didSet {
            defaults.set(dictationAdaptsCapitalization, forKey: Key.dictationAdaptsCapitalization.rawValue)
        }
    }

    var dictationPlaysSounds: Bool {
        didSet { defaults.set(dictationPlaysSounds, forKey: Key.dictationPlaysSounds.rawValue) }
    }

    var dictationIdleRelease: DictationIdleRelease {
        didSet { defaults.set(dictationIdleRelease.rawValue, forKey: Key.dictationIdleRelease.rawValue) }
    }

    var dictationLanguage: String? {
        didSet { defaults.set(dictationLanguage, forKey: Key.dictationLanguage.rawValue) }
    }

    var dictationConvertSpokenEmoji: Bool {
        didSet { defaults.set(dictationConvertSpokenEmoji, forKey: Key.dictationConvertSpokenEmoji.rawValue) }
    }

    var dictationSpokenPunctuation: Bool {
        didSet { defaults.set(dictationSpokenPunctuation, forKey: Key.dictationSpokenPunctuation.rawValue) }
    }

    var dictationRemoveFillerWords: Bool {
        didSet { defaults.set(dictationRemoveFillerWords, forKey: Key.dictationRemoveFillerWords.rawValue) }
    }

    var dictationOtherAudioMode: DictationOtherAudioMode {
        didSet { defaults.set(dictationOtherAudioMode.rawValue, forKey: Key.dictationOtherAudioMode.rawValue) }
    }

    var dictationAutoCopyToClipboard: Bool {
        didSet { defaults.set(dictationAutoCopyToClipboard, forKey: Key.dictationAutoCopyToClipboard.rawValue) }
    }

    var dictationS1Enabled: Bool {
        didSet { defaults.set(dictationS1Enabled, forKey: Key.dictationS1Enabled.rawValue) }
    }

    var dictationAlwaysPolish: Bool {
        didSet { defaults.set(dictationAlwaysPolish, forKey: Key.dictationAlwaysPolish.rawValue) }
    }

    var dictationCleanupMode: DictationCleanupMode {
        get { DictationCleanupMode.resolve(s1Enabled: dictationS1Enabled, alwaysPolish: dictationAlwaysPolish) }
        set {
            let flags = newValue.flags
            dictationS1Enabled = flags.s1Enabled
            dictationAlwaysPolish = flags.alwaysPolish
        }
    }

    var dictationDeterministicBacktracks: Bool {
        didSet { defaults.set(dictationDeterministicBacktracks, forKey: Key.dictationDeterministicBacktracks.rawValue) }
    }

    var dictationS1Tone: S1Tone {
        didSet { defaults.set(dictationS1Tone.rawValue, forKey: Key.dictationS1Tone.rawValue) }
    }

    var dictationS1Structure: S1Structure {
        didSet { defaults.set(dictationS1Structure.rawValue, forKey: Key.dictationS1Structure.rawValue) }
    }

    var dictationS1Context: S1Context {
        didSet { defaults.set(dictationS1Context.rawValue, forKey: Key.dictationS1Context.rawValue) }
    }

    var dictationS1IdleRelease: DictationIdleRelease {
        didSet { defaults.set(dictationS1IdleRelease.rawValue, forKey: Key.dictationS1IdleRelease.rawValue) }
    }

    var dictationTranscriptionProvider: DictationTranscriptionProvider {
        didSet { defaults.set(dictationTranscriptionProvider.rawValue, forKey: Key.dictationTranscriptionProvider.rawValue) }
    }

    var dictationCloudSpeechProvider: DictationCloudSpeechProvider {
        didSet { defaults.set(dictationCloudSpeechProvider.rawValue, forKey: Key.dictationCloudSpeechProvider.rawValue) }
    }

    var dictationPolishProvider: DictationPolishProvider {
        didSet { defaults.set(dictationPolishProvider.rawValue, forKey: Key.dictationPolishProvider.rawValue) }
    }

    var dictationLocalTextModel: DictationTextModel {
        didSet {
            defaults.set(dictationLocalTextModel.rawValue, forKey: Key.dictationLocalTextModel.rawValue)
        }
    }

    var dictationGroqTranscriptionModel: String {
        didSet { defaults.set(dictationGroqTranscriptionModel, forKey: Key.dictationGroqTranscriptionModel.rawValue) }
    }

    var dictationDeepgramModel: String {
        didSet { defaults.set(dictationDeepgramModel, forKey: Key.dictationDeepgramModel.rawValue) }
    }

    var dictationGroqPolishModel: String {
        didSet { defaults.set(dictationGroqPolishModel, forKey: Key.dictationGroqPolishModel.rawValue) }
    }

    var dictationOllamaPolishModel: String {
        didSet { defaults.set(dictationOllamaPolishModel, forKey: Key.dictationOllamaPolishModel.rawValue) }
    }

    var dictationDoubleTapToLock: Bool {
        didSet { defaults.set(dictationDoubleTapToLock, forKey: Key.dictationDoubleTapToLock.rawValue) }
    }

    var dictationCommandModeEnabled: Bool {
        didSet { defaults.set(dictationCommandModeEnabled, forKey: Key.dictationCommandModeEnabled.rawValue) }
    }

    var dictationAutoAppRouting: Bool {
        didSet { defaults.set(dictationAutoAppRouting, forKey: Key.dictationAutoAppRouting.rawValue) }
    }

    var dictationWhisperMode: Bool {
        didSet { defaults.set(dictationWhisperMode, forKey: Key.dictationWhisperMode.rawValue) }
    }

    var dictationAutoLearnDictionary: Bool {
        didSet { defaults.set(dictationAutoLearnDictionary, forKey: Key.dictationAutoLearnDictionary.rawValue) }
    }

    var dictationInstantInsertion: Bool {
        didSet { defaults.set(dictationInstantInsertion, forKey: Key.dictationInstantInsertion.rawValue) }
    }

    var dictationShareVocabulary: Bool {
        didSet { defaults.set(dictationShareVocabulary, forKey: Key.dictationShareVocabulary.rawValue) }
    }

    var dictationScreenContextEnabled: Bool {
        didSet { defaults.set(dictationScreenContextEnabled, forKey: Key.dictationScreenContextEnabled.rawValue) }
    }

    var dictationScreenOCREnabled: Bool {
        didSet { defaults.set(dictationScreenOCREnabled, forKey: Key.dictationScreenOCREnabled.rawValue) }
    }

    var dictationMacWordRepoEnabled: Bool {
        didSet { defaults.set(dictationMacWordRepoEnabled, forKey: Key.dictationMacWordRepoEnabled.rawValue) }
    }

    var dictationWordRepoAutoScan: Bool {
        didSet { defaults.set(dictationWordRepoAutoScan, forKey: Key.dictationWordRepoAutoScan.rawValue) }
    }

    var dictationWordRepoFolders: [DictationWordRepoFolderScope] {
        didSet {
            if let data = try? JSONEncoder().encode(dictationWordRepoFolders) {
                defaults.set(data, forKey: Key.dictationWordRepoFolders.rawValue)
            }
        }
    }

    var dictationWordRepoMarkdownEnabled: Bool {
        didSet { defaults.set(dictationWordRepoMarkdownEnabled, forKey: Key.dictationWordRepoMarkdownEnabled.rawValue) }
    }

    var dictationWordRepoIncludeObsidianVaults: Bool {
        didSet {
            defaults.set(dictationWordRepoIncludeObsidianVaults, forKey: Key.dictationWordRepoIncludeObsidianVaults.rawValue)
        }
    }

    var dictationWordRepoMarkdownFolders: [String] {
        didSet { defaults.set(dictationWordRepoMarkdownFolders, forKey: Key.dictationWordRepoMarkdownFolders.rawValue) }
    }

    var dictationWordRepoDirectObsidianVaultPath: String? {
        didSet {
            defaults.set(
                dictationWordRepoDirectObsidianVaultPath,
                forKey: Key.dictationWordRepoDirectObsidianVaultPath.rawValue
            )
        }
    }

    var dictationVoiceSubmit: Bool {
        didSet { defaults.set(dictationVoiceSubmit, forKey: Key.dictationVoiceSubmit.rawValue) }
    }

    var dictationCodeAndMarkdownSyntax: Bool {
        didSet { defaults.set(dictationCodeAndMarkdownSyntax, forKey: Key.dictationCodeAndMarkdownSyntax.rawValue) }
    }

    var dictationVoiceCommandsEnabled: Bool {
        didSet { defaults.set(dictationVoiceCommandsEnabled, forKey: Key.dictationVoiceCommandsEnabled.rawValue) }
    }

    var dictationPillPosition: DictationPillPosition {
        didSet { defaults.set(dictationPillPosition.rawValue, forKey: Key.dictationPillPosition.rawValue) }
    }

    var dictationCompactPill: Bool {
        didSet { defaults.set(dictationCompactPill, forKey: Key.dictationCompactPill.rawValue) }
    }

    var dictationAudioRetentionDays: Int {
        didSet { defaults.set(dictationAudioRetentionDays, forKey: Key.dictationAudioRetentionDays.rawValue) }
    }

    var dictationAutoApplyTransform: Bool {
        didSet { defaults.set(dictationAutoApplyTransform, forKey: Key.dictationAutoApplyTransform.rawValue) }
    }

    var dictationActiveTransformID: String? {
        didSet { defaults.set(dictationActiveTransformID, forKey: Key.dictationActiveTransformID.rawValue) }
    }

    var dictationRetainCancelled: Bool {
        didSet { defaults.set(dictationRetainCancelled, forKey: Key.dictationRetainCancelled.rawValue) }
    }

    var dictationSpeakerCount: Int {
        didSet { defaults.set(dictationSpeakerCount, forKey: Key.dictationSpeakerCount.rawValue) }
    }

    var dictationVADEnabled: Bool {
        didSet { defaults.set(dictationVADEnabled, forKey: Key.dictationVADEnabled.rawValue) }
    }

    var dictationWarmPreRoll: Bool {
        didSet { defaults.set(dictationWarmPreRoll, forKey: Key.dictationWarmPreRoll.rawValue) }
    }

    var dictationVoiceProcessing: Bool {
        didSet { defaults.set(dictationVoiceProcessing, forKey: Key.dictationVoiceProcessing.rawValue) }
    }

    var dictationPauseMedia: Bool {
        didSet { defaults.set(dictationPauseMedia, forKey: Key.dictationPauseMedia.rawValue) }
    }

    var dictationMeetingCapturesSystemAudio: Bool {
        didSet { defaults.set(dictationMeetingCapturesSystemAudio, forKey: Key.dictationMeetingCapturesSystemAudio.rawValue) }
    }

    var dictationMeetingStartMuted: Bool {
        didSet { defaults.set(dictationMeetingStartMuted, forKey: Key.dictationMeetingStartMuted.rawValue) }
    }

    var dictationAutoStopSilenceSeconds: Double {
        didSet { defaults.set(dictationAutoStopSilenceSeconds, forKey: Key.dictationAutoStopSilenceSeconds.rawValue) }
    }

    var calendarSuggestsMeetingRecording: Bool {
        didSet { defaults.set(calendarSuggestsMeetingRecording, forKey: Key.calendarSuggestsMeetingRecording.rawValue) }
    }

    var notetakerEnabled: Bool {
        didSet { defaults.set(notetakerEnabled, forKey: Key.notetakerEnabled.rawValue) }
    }

    var notetakerDetectCalls: Bool {
        didSet { defaults.set(notetakerDetectCalls, forKey: Key.notetakerDetectCalls.rawValue) }
    }

    var notetakerAutoStartOnCall: Bool {
        didSet { defaults.set(notetakerAutoStartOnCall, forKey: Key.notetakerAutoStartOnCall.rawValue) }
    }

    var notetakerStopWhenCallEnds: Bool {
        didSet { defaults.set(notetakerStopWhenCallEnds, forKey: Key.notetakerStopWhenCallEnds.rawValue) }
    }

    var notetakerMaxDuration: NotetakerMaxDuration {
        didSet { defaults.set(notetakerMaxDuration.rawValue, forKey: Key.notetakerMaxDurationMinutes.rawValue) }
    }

    var notetakerDefaultTemplateID: String {
        didSet { defaults.set(notetakerDefaultTemplateID, forKey: Key.notetakerDefaultTemplateID.rawValue) }
    }

    var notetakerAutonomy: MeetingAIAutonomy {
        didSet { defaults.set(notetakerAutonomy.rawValue, forKey: Key.notetakerAutonomy.rawValue) }
    }

    var notetakerUseFallbackProviders: Bool {
        didSet { defaults.set(notetakerUseFallbackProviders, forKey: Key.notetakerUseFallbackProviders.rawValue) }
    }

    var widgetsEnabled: Bool {
        didSet { defaults.set(widgetsEnabled, forKey: Key.widgetsEnabled.rawValue) }
    }

    var rootWidgetSlotsJSON: String {
        didSet { defaults.set(rootWidgetSlotsJSON, forKey: Key.rootWidgetSlotsJSON.rawValue) }
    }

    var flightTrackerEnabled: Bool {
        didSet { defaults.set(flightTrackerEnabled, forKey: Key.flightTrackerEnabled.rawValue) }
    }

    var weatherUseFahrenheit: Bool {
        didSet { defaults.set(weatherUseFahrenheit, forKey: Key.weatherUseFahrenheit.rawValue) }
    }

    var weatherDefaultCity: String {
        didSet { defaults.set(weatherDefaultCity, forKey: Key.weatherDefaultCity.rawValue) }
    }

    var notesPinnedIDs: [String] {
        didSet { defaults.set(notesPinnedIDs, forKey: Key.notesPinnedIDs.rawValue) }
    }

    private(set) var groqAPIKeyRevision: Int = 0

    var groqAPIKey: String {
        get {
            _ = groqAPIKeyRevision
            return (try? KeychainSecretStore.groqAPIKeys.secret(for: "groq")) ?? ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                guard (try? KeychainSecretStore.groqAPIKeys.hasSecret(for: "groq")) == true else { return }
                try? KeychainSecretStore.groqAPIKeys.removeSecret(for: "groq")
            } else {
                if trimmed == groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines) { return }
                try? KeychainSecretStore.groqAPIKeys.setSecret(trimmed, for: "groq")
            }
            groqAPIKeyRevision += 1
        }
    }

    private(set) var deepgramAPIKeyRevision: Int = 0

    var deepgramAPIKey: String {
        get {
            _ = deepgramAPIKeyRevision
            return (try? KeychainSecretStore.deepgramAPIKeys.secret(for: "deepgram")) ?? ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                guard (try? KeychainSecretStore.deepgramAPIKeys.hasSecret(for: "deepgram")) == true else { return }
                try? KeychainSecretStore.deepgramAPIKeys.removeSecret(for: "deepgram")
            } else {
                if trimmed == deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines) { return }
                try? KeychainSecretStore.deepgramAPIKeys.setSecret(trimmed, for: "deepgram")
            }
            deepgramAPIKeyRevision += 1
        }
    }

    var displayTweaksEnabled: Bool {
        didSet { defaults.set(displayTweaksEnabled, forKey: Key.displayTweaksEnabled.rawValue) }
    }

    var displayTweaksDisplayID: UInt32 {
        didSet { defaults.set(displayTweaksDisplayID, forKey: Key.displayTweaksDisplayID.rawValue) }
    }

    var displayTweaksRed: Double {
        didSet { defaults.set(displayTweaksRed, forKey: Key.displayTweaksRed.rawValue) }
    }

    var displayTweaksGreen: Double {
        didSet { defaults.set(displayTweaksGreen, forKey: Key.displayTweaksGreen.rawValue) }
    }

    var displayTweaksBlue: Double {
        didSet { defaults.set(displayTweaksBlue, forKey: Key.displayTweaksBlue.rawValue) }
    }

    var displayTweaksBlacks: Double {
        didSet { defaults.set(displayTweaksBlacks, forKey: Key.displayTweaksBlacks.rawValue) }
    }

    var displayTweaksShadows: Double {
        didSet { defaults.set(displayTweaksShadows, forKey: Key.displayTweaksShadows.rawValue) }
    }

    var displayTweaksHighlights: Double {
        didSet { defaults.set(displayTweaksHighlights, forKey: Key.displayTweaksHighlights.rawValue) }
    }

    var displayTweaksWhites: Double {
        didSet { defaults.set(displayTweaksWhites, forKey: Key.displayTweaksWhites.rawValue) }
    }

    var displayTweaksContrast: Double {
        didSet { defaults.set(displayTweaksContrast, forKey: Key.displayTweaksContrast.rawValue) }
    }

    var displayTweaksBrightness: Double {
        didSet { defaults.set(displayTweaksBrightness, forKey: Key.displayTweaksBrightness.rawValue) }
    }

    var displayTweaksPreset: String {
        didSet { defaults.set(displayTweaksPreset, forKey: Key.displayTweaksPreset.rawValue) }
    }

    var displayTweaksGammaSet: DisplayTweaksService.GammaSetData {
        didSet {
            if let data = try? JSONEncoder().encode(displayTweaksGammaSet) {
                defaults.set(data, forKey: Key.displayTweaksGammaSetData.rawValue)
            }
        }
    }

    var notesRendersMarkdown: Bool {
        didSet { defaults.set(notesRendersMarkdown, forKey: Key.notesRendersMarkdown.rawValue) }
    }

    var notesFontSize: CGFloat {
        didSet { defaults.set(Double(notesFontSize), forKey: Key.notesFontSize.rawValue) }
    }

    var notesShowsFormattingBar: Bool {
        didSet { defaults.set(notesShowsFormattingBar, forKey: Key.notesShowsFormattingBar.rawValue) }
    }

    var notesShowsInMenuBar: Bool {
        didSet { defaults.set(notesShowsInMenuBar, forKey: Key.notesShowsInMenuBar.rawValue) }
    }

    /// The notes folder as the user wrote it, `~` allowed; nil keeps it in Application Support.
    var notesFolder: String? {
        didSet { defaults.set(notesFolder, forKey: Key.notesFolder.rawValue) }
    }

    /// Off by default: connecting a server is consent to run code szcast did not write.
    var mcpEnabled: Bool {
        didSet { defaults.set(mcpEnabled, forKey: Key.mcpEnabled.rawValue) }
    }
    var aiEnabled: Bool {
        didSet { defaults.set(aiEnabled, forKey: Key.aiEnabled.rawValue) }
    }

    var customCommandsEnabled: Bool {
        didSet { defaults.set(customCommandsEnabled, forKey: Key.customCommandsEnabled.rawValue) }
    }

    /// With the feature on, controls only whether its launcher section appears.
    var customCommandsShowInLauncher: Bool {
        didSet {
            defaults.set(
                customCommandsShowInLauncher, forKey: Key.customCommandsShowInLauncher.rawValue)
        }
    }

    /// Also keyword-expansion consent, so it confirms first and never rides a backup.
    var snippetsEnabled: Bool {
        didSet { defaults.set(snippetsEnabled, forKey: Key.snippetsEnabled.rawValue) }
    }

    /// Global ;; completion trigger consent: default off and excluded from backups and settings.json.
    var contextualCompletionEnabled: Bool {
        didSet {
            defaults.set(contextualCompletionEnabled, forKey: Key.contextualCompletionEnabled.rawValue)
        }
    }

    var contextualCompletionTrigger: String {
        didSet {
            defaults.set(contextualCompletionTrigger, forKey: Key.contextualCompletionTrigger.rawValue)
        }
    }

    /// Off out of the box: on means szcast may read a selection anywhere and type over it.
    var quickActionsEnabled: Bool {
        didSet { defaults.set(quickActionsEnabled, forKey: Key.quickActionsEnabled.rawValue) }
    }

    var snippetsShowInLauncher: Bool {
        didSet { defaults.set(snippetsShowInLauncher, forKey: Key.snippetsShowInLauncher.rawValue) }
    }

    /// The snippets folder as the user wrote it, `~` allowed; nil keeps it in Application Support.
    var snippetsFolder: String? {
        didSet { defaults.set(snippetsFolder, forKey: Key.snippetsFolder.rawValue) }
    }

    var snippetsDefaultAction: SnippetDefaultAction {
        didSet {
            defaults.set(
                snippetsDefaultAction.rawValue, forKey: Key.snippetsDefaultAction.rawValue)
        }
    }

    var navigationEnabled: Bool {
        didSet { defaults.set(navigationEnabled, forKey: Key.navigationEnabled.rawValue) }
    }

    var menuSearchDisabledApps: [String] {
        didSet { defaults.set(menuSearchDisabledApps, forKey: Key.menuSearchDisabledApps.rawValue) }
    }

    /// Off: the Apple menu is the same on every app, so it would only pad every snapshot.
    var menuSearchShowsAppleMenu: Bool {
        didSet {
            defaults.set(menuSearchShowsAppleMenu, forKey: Key.menuSearchShowsAppleMenu.rawValue)
        }
    }

    /// Consent to run third-party JavaScript: it confirms, defaults off, rides no backup.
    var extensionsEnabled: Bool {
        didSet { defaults.set(extensionsEnabled, forKey: Key.extensionsEnabled.rawValue) }
    }

    var extensionsShowInLauncher: Bool {
        didSet {
            defaults.set(extensionsShowInLauncher, forKey: Key.extensionsShowInLauncher.rawValue)
        }
    }

    /// Only an install from GitHub needs one — the store serves extensions already built.
    var extensionPackageManager: ExtensionPackageManager {
        didSet {
            defaults.set(
                extensionPackageManager.rawValue, forKey: Key.extensionPackageManager.rawValue)
        }
    }

    /// For a toolchain szcast doesn't know — mise or Nix shims are the common case.
    var extensionCustomSearchPaths: [String] {
        didSet {
            defaults.set(
                extensionCustomSearchPaths, forKey: Key.extensionCustomSearchPaths.rawValue)
        }
    }

    /// Doubles as calendar-access consent, so only `CalendarCoordinator` may write it.
    var calendarEnabled: Bool {
        didSet { defaults.set(calendarEnabled, forKey: Key.calendarEnabled.rawValue) }
    }

    var calendarShowInLauncher: Bool {
        didSet {
            defaults.set(calendarShowInLauncher, forKey: Key.calendarShowInLauncher.rawValue)
        }
    }

    var calendarLauncherLimit: CalendarLauncherLimit {
        didSet {
            defaults.set(calendarLauncherLimit.rawValue, forKey: Key.calendarLauncherLimit.rawValue)
        }
    }

    /// Narrows the fetch itself rather than what is shown, so every surface reads the same days.
    var calendarSpan: MeetingSpan {
        didSet { defaults.set(calendarSpan.rawValue, forKey: Key.calendarSpan.rawValue) }
    }

    var joinWindowMinutes: JoinWindow {
        didSet { defaults.set(joinWindowMinutes.rawValue, forKey: Key.joinWindowMinutes.rawValue) }
    }

    /// Arms the app to open meeting links unattended, so only the Calendar pane's switch writes it.
    var autoJoinMeetings: Bool {
        didSet { defaults.set(autoJoinMeetings, forKey: Key.autoJoinMeetings.rawValue) }
    }

    var autoJoinConfirms: Bool {
        didSet { defaults.set(autoJoinConfirms, forKey: Key.autoJoinConfirms.rawValue) }
    }

    var autoJoinNamedProvidersOnly: Bool {
        didSet {
            defaults.set(
                autoJoinNamedProvidersOnly, forKey: Key.autoJoinNamedProvidersOnly.rawValue)
        }
    }

    /// Doubles as camera consent, so only the Calendar pane's switch writes it.
    var cameraPreview: Bool {
        didSet { defaults.set(cameraPreview, forKey: Key.cameraPreview.rawValue) }
    }

    /// Nil opens meeting links in the default browser.
    var meetingBrowserBundleID: String? {
        didSet {
            guard let meetingBrowserBundleID else {
                defaults.removeObject(forKey: Key.meetingBrowser.rawValue)
                return
            }
            defaults.set(meetingBrowserBundleID, forKey: Key.meetingBrowser.rawValue)
        }
    }

    var menuBarEvents: MenuBarEvents {
        didSet { defaults.set(menuBarEvents.rawValue, forKey: Key.menuBarEvents.rawValue) }
    }

    var calendarMenuBarDisplay: CalendarMenuBarDisplay {
        didSet {
            defaults.set(
                calendarMenuBarDisplay.rawValue, forKey: Key.calendarMenuBarDisplay.rawValue)
        }
    }

    var menuBarLinkedEventsOnly: Bool {
        didSet {
            defaults.set(
                menuBarLinkedEventsOnly, forKey: Key.menuBarLinkedEventsOnly.rawValue)
        }
    }

    var calendarMenuBarHidesWhenEmpty: Bool {
        didSet {
            defaults.set(
                calendarMenuBarHidesWhenEmpty, forKey: Key.calendarMenuBarHidesWhenEmpty.rawValue)
        }
    }

    var hideCurrentEvent: HideCurrentEvent {
        didSet { defaults.set(hideCurrentEvent.rawValue, forKey: Key.hideCurrentEvent.rawValue) }
    }

    /// Off means fully off: no launcher entries, and a still-registered shortcut moves nothing.
    var windowManagementEnabled: Bool {
        didSet {
            defaults.set(windowManagementEnabled, forKey: Key.windowManagementEnabled.rawValue)
        }
    }

    var windowManagementShowInLauncher: Bool {
        didSet {
            defaults.set(
                windowManagementShowInLauncher,
                forKey: Key.windowManagementShowInLauncher.rawValue)
        }
    }

    /// Points between tiled windows and the screen edge; `WindowPlacementEngine` caps it.
    var windowGap: Int {
        didSet { defaults.set(windowGap, forKey: Key.windowGap.rawValue) }
    }

    /// Its own flag: hiding 34 command rows must not also hide the layouts you wrote.
    var windowLayoutsShowInLauncher: Bool {
        didSet {
            defaults.set(
                windowLayoutsShowInLauncher, forKey: Key.windowLayoutsShowInLauncher.rawValue)
        }
    }

    var windowRoomsShowInLauncher: Bool {
        didSet {
            defaults.set(windowRoomsShowInLauncher, forKey: Key.windowRoomsShowInLauncher.rawValue)
        }
    }

    /// What re-triggering a half does: nothing, step its size, or walk it across the displays.
    var windowCycle: WindowCycle {
        didSet { defaults.set(windowCycle.rawValue, forKey: Key.windowCycle.rawValue) }
    }

    var windowWrapsDisplays: Bool {
        didSet { defaults.set(windowWrapsDisplays, forKey: Key.windowWrapsDisplays.rawValue) }
    }

    var windowKeepsProportions: Bool {
        didSet {
            defaults.set(windowKeepsProportions, forKey: Key.windowKeepsProportions.rawValue)
        }
    }

    /// Off means fully off, down to a still-registered shortcut opening nothing.
    var quicklinksEnabled: Bool {
        didSet { defaults.set(quicklinksEnabled, forKey: Key.quicklinksEnabled.rawValue) }
    }

    var quicklinksShowInLauncher: Bool {
        didSet {
            defaults.set(quicklinksShowInLauncher, forKey: Key.quicklinksShowInLauncher.rawValue)
        }
    }

    /// Off means the Shortcuts tool is never run, down to a bound shortcut running nothing.
    var appleShortcutsEnabled: Bool {
        didSet { defaults.set(appleShortcutsEnabled, forKey: Key.appleShortcutsEnabled.rawValue) }
    }

    /// Ask for a new window rather than a tab; off is the macOS default.
    var quicklinkOpensNewWindow: Bool {
        didSet {
            defaults.set(quicklinkOpensNewWindow, forKey: Key.quicklinkOpensNewWindow.rawValue)
        }
    }

    var quicklinkPassesSelectedText: Bool {
        didSet {
            defaults.set(
                quicklinkPassesSelectedText, forKey: Key.quicklinkPassesSelectedText.rawValue)
        }
    }

    var quicklinkConfirmsBeforeDelete: Bool {
        didSet {
            defaults.set(
                quicklinkConfirmsBeforeDelete, forKey: Key.quicklinkConfirmsBeforeDelete.rawValue)
        }
    }

    var quicklinkAutoFetchFavicons: Bool {
        didSet {
            defaults.set(
                quicklinkAutoFetchFavicons, forKey: Key.quicklinkAutoFetchFavicons.rawValue)
        }
    }

    /// Whether settings.json mirrors these settings; `AppCore` starts and stops the mirror.
    var settingsFileEnabled: Bool {
        didSet { defaults.set(settingsFileEnabled, forKey: Key.settingsFileEnabled.rawValue) }
    }

    /// Rows a link from outside may run without asking; only `DeepLinkCoordinator` adds to it.
    var allowedDeepLinks: [String] {
        didSet { defaults.set(allowedDeepLinks, forKey: Key.allowedDeepLinks.rawValue) }
    }

    var soundEffectsEnabled: Bool {
        didSet { defaults.set(soundEffectsEnabled, forKey: Key.soundEffectsEnabled.rawValue) }
    }

    var confettiEnabled: Bool {
        didSet { defaults.set(confettiEnabled, forKey: Key.confettiEnabled.rawValue) }
    }

    var focusTimerWorkDuration: Int {
        didSet { defaults.set(focusTimerWorkDuration, forKey: Key.focusTimerWorkDuration.rawValue) }
    }

    var focusTimerShortBreak: Int {
        didSet { defaults.set(focusTimerShortBreak, forKey: Key.focusTimerShortBreak.rawValue) }
    }

    var focusTimerLongBreak: Int {
        didSet { defaults.set(focusTimerLongBreak, forKey: Key.focusTimerLongBreak.rawValue) }
    }

    var focusTimerShowsInMenuBar: Bool {
        didSet { defaults.set(focusTimerShowsInMenuBar, forKey: Key.focusTimerShowsInMenuBar.rawValue) }
    }

    /// With no per-app list the bundle follows macOS's languages, so this runs before any lookup.
    static func pinLanguage() {
        UserDefaults.standard.set([storedLanguage.rawValue], forKey: Key.language.rawValue)
    }

    /// The app's own domain only: a plain read falls through to the global list.
    private static var storedLanguage: AppLanguage {
        AppLanguage(
            storedPreferences: Bundle.main.bundleIdentifier
                .flatMap(UserDefaults.standard.persistentDomain(forName:))?[Key.language.rawValue]
                as? [String], systemPreferences: SystemLanguages.preferred)
    }

    private static func runExtendedFeaturesMigration(defaults: UserDefaults) {
        guard defaults.object(forKey: Key.extendedFeaturesV1Migrated.rawValue) == nil else { return }

        // 1. TOTP: check if sealed TOTP secrets exist
        let hasTOTP = (try? KeychainSecretStore.totpSecrets.hasSecret(for: "accounts.v1")) ?? false
        defaults.set(hasTOTP, forKey: Key.totpEnabled.rawValue)

        // 2. KeeSZ: check if databasePath is non-empty
        let hasKeeSZ = !(defaults.string(forKey: "keesz.databasePath") ?? "").isEmpty
        defaults.set(hasKeeSZ, forKey: Key.keeszEnabled.rawValue)

        // 3. DuckDuckGo Email: check if Keychain has token
        let hasDDG = (try? KeychainSecretStore.duckDuckGoToken.hasSecret(for: "token")) ?? false
        defaults.set(hasDDG, forKey: Key.duckDuckGoEmailEnabled.rawValue)

        // 4. Display Tweaks: check if already enabled
        let hasDisplayTweaks = defaults.bool(forKey: Key.displayTweaksEnabled.rawValue)
        defaults.set(hasDisplayTweaks, forKey: Key.displayTweaksEnabled.rawValue)

        // 5. Calendar: check if EventKit authorization was previously granted
        let calStatus = EKEventStore.authorizationStatus(for: .event)
        let calendarAuthorized: Bool
        if #available(macOS 14.0, *) {
            calendarAuthorized = (calStatus == .fullAccess || calStatus == .writeOnly)
        } else {
            calendarAuthorized = (calStatus == .authorized)
        }
        defaults.set(calendarAuthorized, forKey: Key.calendarEnabled.rawValue)

        // 6. Clean Keyboard: check if customized duration was set
        let hasCleanKeyboard = defaults.object(forKey: "cleanKeyboard.defaultDuration") != nil
        defaults.set(hasCleanKeyboard, forKey: Key.cleanKeyboardEnabled.rawValue)

        // Mark migrated so future updates never overwrite user settings
        defaults.set(true, forKey: Key.extendedFeaturesV1Migrated.rawValue)
    }

    /// Parses integer defaults from plist `Int`, non-bool `NSNumber`, or `NSArgumentDomain` numeric strings.
    static func storedInt(forKey key: String, in defaults: UserDefaults) -> Int? {
        StoredDefaults.int(forKey: key, in: defaults)
    }

    init() {
        Self.runExtendedFeaturesMigration(defaults: defaults)
        BundledFontDefaults.applyIfNeeded(defaults: defaults)

        totpEnabled = defaults.bool(forKey: Key.totpEnabled.rawValue)
        let initialKeeSZEnabled = defaults.bool(forKey: Key.keeszEnabled.rawValue)
        let initialBitwardenEnabled = defaults.bool(forKey: Key.bitwardenEnabled.rawValue)
        keeszEnabled = initialKeeSZEnabled
        bitwardenEnabled = initialBitwardenEnabled
        autofillProvider = AutofillProvider.resolvedDefault(
            storedRawValue: defaults.string(forKey: Key.autofillProvider.rawValue),
            bitwardenEnabled: initialBitwardenEnabled,
            keeszEnabled: initialKeeSZEnabled)
        duckDuckGoEmailEnabled = defaults.bool(forKey: Key.duckDuckGoEmailEnabled.rawValue)
        systemsReaderEnabled =
            defaults.object(forKey: Key.systemsReaderEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.systemsReaderEnabled.rawValue)
        let savedReaderURL = defaults.string(forKey: Key.systemsReaderBaseURL.rawValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        systemsReaderBaseURL = (savedReaderURL?.isEmpty == false)
            ? savedReaderURL!
            : SystemsReaderURLParser.defaultBaseURL
        let savedReaderLocation = defaults.string(forKey: Key.systemsReaderDefaultLocation.rawValue)
        systemsReaderDefaultLocation =
            savedReaderLocation.flatMap { SystemsReaderSaveLocation(rawValue: $0)?.rawValue }
            ?? SystemsReaderSaveLocation.inbox.rawValue
        cleanKeyboardEnabled = defaults.bool(forKey: Key.cleanKeyboardEnabled.rawValue)
        let storedCleanKeyboardDuration =
            StoredDefaults.int(forKey: Key.cleanKeyboardDefaultDuration.rawValue, in: defaults) ?? 0
        cleanKeyboardDefaultDuration = storedCleanKeyboardDuration > 0 ? storedCleanKeyboardDuration : 60
        statsEnabled =
            defaults.object(forKey: Key.statsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.statsEnabled.rawValue)
        statsCPUEnabled =
            defaults.object(forKey: Key.statsCPUEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.statsCPUEnabled.rawValue)
        statsRAMEnabled =
            defaults.object(forKey: Key.statsRAMEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.statsRAMEnabled.rawValue)
        statsDiskEnabled =
            defaults.object(forKey: Key.statsDiskEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.statsDiskEnabled.rawValue)
        statsBatteryEnabled =
            defaults.object(forKey: Key.statsBatteryEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.statsBatteryEnabled.rawValue)
        statsNetworkEnabled =
            defaults.object(forKey: Key.statsNetworkEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.statsNetworkEnabled.rawValue)
        statsCPUMenuBar =
            defaults.object(forKey: Key.statsCPUMenuBar.rawValue) == nil
            || defaults.bool(forKey: Key.statsCPUMenuBar.rawValue)
        statsRAMMenuBar =
            defaults.object(forKey: Key.statsRAMMenuBar.rawValue) == nil
            || defaults.bool(forKey: Key.statsRAMMenuBar.rawValue)
        statsDiskMenuBar = defaults.bool(forKey: Key.statsDiskMenuBar.rawValue)
        statsBatteryMenuBar = defaults.bool(forKey: Key.statsBatteryMenuBar.rawValue)
        statsNetworkMenuBar =
            defaults.object(forKey: Key.statsNetworkMenuBar.rawValue) == nil
            || defaults.bool(forKey: Key.statsNetworkMenuBar.rawValue)
        if defaults.object(forKey: Key.statsMenuBarSpacing.rawValue) != nil {
            statsMenuBarSpacing = StoredDefaults.clampedDouble(
                forKey: Key.statsMenuBarSpacing.rawValue, in: defaults, range: 0...12, fallback: 4
            ).rounded()
        } else {
            statsMenuBarSpacing = 4
        }
        statsRefreshInterval = StoredDefaults.clampedDouble(
            forKey: Key.statsRefreshInterval.rawValue, in: defaults,
            range: 0.25...60.0, fallback: 1.0, requirePositive: true)

        // Every feature switch defaults on, so absence has to outrank a stored `false`.
        // `defaults.object(forKey:) == nil` is how each one tells "never set" from "set to off".
        clipboardEnabled =
            defaults.object(forKey: Key.clipboardEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.clipboardEnabled.rawValue)
        // `integer(forKey:)` returns 0 when unset, which no case matches.
        clipboardTextSearchEnabled =
            defaults.object(forKey: Key.clipboardTextSearchEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.clipboardTextSearchEnabled.rawValue)
        clipboardFetchLinkPreviews =
            defaults.object(forKey: Key.clipboardFetchLinkPreviews.rawValue) == nil
            || defaults.bool(forKey: Key.clipboardFetchLinkPreviews.rawValue)
        clipboardRetention =
            ClipboardRetention(rawValue: defaults.integer(forKey: Key.clipboardRetention.rawValue))
            ?? .threeMonths
        // Password managers ship excluded, until the user first edits the list.
        clipboardDisabledApps =
            defaults.stringArray(forKey: Key.clipboardDisabledApps.rawValue)
            ?? ["com.apple.keychainaccess", "com.apple.Passwords"]
        clipboardDefaultAction =
            defaults.string(forKey: Key.clipboardDefaultAction.rawValue)
            .flatMap(ClipboardDefaultAction.init) ?? .paste
        launchAtLogin = LaunchAtLogin.isEnabled
        usageCountEnabled = defaults.object(forKey: Key.usageCountEnabled.rawValue) as? Bool ?? true
        eyeBreaksEnabled = defaults.object(forKey: Key.eyeBreaksEnabled.rawValue) as? Bool ?? false
        let eyeBreakIntervalValue = defaults.integer(forKey: Key.eyeBreakInterval.rawValue)
        eyeBreakInterval = (1...120).contains(eyeBreakIntervalValue) ? eyeBreakIntervalValue : 20
        let eyeBreakDurationValue = defaults.integer(forKey: Key.eyeBreakDuration.rawValue)
        eyeBreakDuration = (10...120).contains(eyeBreakDurationValue) ? eyeBreakDurationValue : 20
        eyeBreakStrict = defaults.object(forKey: Key.eyeBreakStrict.rawValue) as? Bool ?? false
        eyeBreakSmartPause = defaults.object(forKey: Key.eyeBreakSmartPause.rawValue) as? Bool ?? true
        let eyeBreakBlinkMinutesValue = defaults.integer(forKey: Key.eyeBreakBlinkMinutes.rawValue)
        eyeBreakBlinkMinutes = (0...60).contains(eyeBreakBlinkMinutesValue) ? eyeBreakBlinkMinutesValue : 0
        let eyeBreakPostureMinutesValue = defaults.integer(forKey: Key.eyeBreakPostureMinutes.rawValue)
        eyeBreakPostureMinutes = (0...60).contains(eyeBreakPostureMinutesValue) ? eyeBreakPostureMinutesValue : 0
        showInMenuBar =
            defaults.object(forKey: Key.showInMenuBar.rawValue) == nil
            || defaults.bool(forKey: Key.showInMenuBar.rawValue)
        automaticallyCheckForUpdates =
            defaults.object(forKey: Key.automaticallyCheckForUpdates.rawValue) == nil
            || defaults.bool(forKey: Key.automaticallyCheckForUpdates.rawValue)
        hyperKey =
            defaults.string(forKey: Key.hyperKey.rawValue).flatMap(HyperKeyPhysicalKey.init)
            ?? .capsLock
        // Defaults to true, so absence must be distinguished from a stored `false`.
        hyperKeyIncludesShift =
            defaults.object(forKey: Key.hyperKeyIncludesShift.rawValue) == nil
            || defaults.bool(forKey: Key.hyperKeyIncludesShift.rawValue)
        hyperKeyQuickPress =
            defaults.string(forKey: Key.hyperKeyQuickPress.rawValue)
            .flatMap(HyperKeyQuickPress.init)
            ?? .none
        hyperKeySecureInputCompatibility =
            defaults.object(forKey: Key.hyperKeySecureInputCompatibility.rawValue) == nil
            || defaults.bool(forKey: Key.hyperKeySecureInputCompatibility.rawValue)
        emojiSkinTone =
            defaults.string(forKey: Key.emojiSkinTone.rawValue).flatMap(EmojiSkinTone.init) ?? .none
        emojiGridColumns =
            EmojiGridColumns(rawValue: defaults.integer(forKey: Key.emojiGridColumns.rawValue))
            ?? .default
        emojiPrimaryAction =
            defaults.string(forKey: Key.emojiPrimaryAction.rawValue).flatMap(EmojiPrimaryAction.init)
            ?? .paste
        emojiSaveAIKeywords =
            defaults.object(forKey: Key.emojiSaveAIKeywords.rawValue) as? Bool ?? true
        popToRootTimeout =
            PopToRootTimeout(rawValue: defaults.integer(forKey: Key.popToRootTimeout.rawValue))
            ?? .immediately
        escapeKeyBehavior =
            defaults.string(forKey: Key.escapeKeyBehavior.rawValue).flatMap(EscapeKeyBehavior.init)
            ?? .navigateBackOrClose
        appearance =
            defaults.string(forKey: Key.appearance.rawValue).flatMap(AppAppearance.init) ?? .system
        iconStyle =
            defaults.string(forKey: Key.iconStyle.rawValue).flatMap(IconStyle.init) ?? .system
        let storedPreset =
            defaults.string(forKey: Key.appThemePreset.rawValue).flatMap(PaletteThemePreset.init) ?? .szcastDark
        appThemePreset = storedPreset
        Theme.activePreset = storedPreset
        language = Self.storedLanguage
        calcNumberStyle =
            defaults.string(forKey: Key.calcNumberStyle.rawValue).flatMap(CalcNumberStyle.init)
            ?? .system
        interfaceSize =
            defaults.string(forKey: Key.interfaceSize.rawValue).flatMap(InterfaceSize.init)
            ?? .standard
        launcherRowTitleFontSize = CGFloat(StoredDefaults.clampedDouble(
            forKey: Key.launcherRowTitleFontSize.rawValue, in: defaults,
            range: 8...32, fallback: 14.0, requirePositive: true))
        launcherRowSubtitleFontSize = CGFloat(StoredDefaults.clampedDouble(
            forKey: Key.launcherRowSubtitleFontSize.rawValue, in: defaults,
            range: 8...28, fallback: 12.0, requirePositive: true))
        settingsRowTitleFontSize = CGFloat(StoredDefaults.clampedDouble(
            forKey: Key.settingsRowTitleFontSize.rawValue, in: defaults,
            range: 8...32, fallback: 13.0, requirePositive: true))
        settingsRowSubtitleFontSize = CGFloat(StoredDefaults.clampedDouble(
            forKey: Key.settingsRowSubtitleFontSize.rawValue, in: defaults,
            range: 8...28, fallback: 11.0, requirePositive: true))
        launcherFontFamily = defaults.string(forKey: Key.launcherFontFamily.rawValue)
        let storedSettingsFontFamily = defaults.string(forKey: Key.settingsFontFamily.rawValue)
        settingsFontFamily = storedSettingsFontFamily
        Theme.settingsFontFamily = storedSettingsFontFamily
        compactMode =
            defaults.object(forKey: Key.compactMode.rawValue) == nil
            || defaults.bool(forKey: Key.compactMode.rawValue)
        showWidgetsInCompactMode = defaults.bool(forKey: Key.showWidgetsInCompactMode.rawValue)
        compactBarCommands =
            defaults.stringArray(forKey: Key.compactBarCommands.rawValue)
            .flatMap(CommandID.compactBarCommands(from:)) ?? CommandID.defaultCompactBarCommands
        // Unset seeds the defaults; a stored empty array is a deliberately cleared list.
        searchScopes =
            defaults.stringArray(forKey: Key.searchScopes.rawValue) ?? SearchScopes.defaults
        launcherShowsSuggestions =
            defaults.object(forKey: Key.launcherShowsSuggestions.rawValue) == nil
            || defaults.bool(forKey: Key.launcherShowsSuggestions.rawValue)
        rootSearchSensitivity =
            defaults.string(forKey: Key.rootSearchSensitivity.rawValue)
            .flatMap(SearchSensitivity.init) ?? .default
        adaptiveLearningEnabled =
            defaults.object(forKey: Key.adaptiveLearningEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.adaptiveLearningEnabled.rawValue)
        adaptiveLearningUsesContext =
            defaults.object(forKey: Key.adaptiveLearningUsesContext.rawValue) == nil
            || defaults.bool(forKey: Key.adaptiveLearningUsesContext.rawValue)
        adaptiveLearningExcludedApps =
            defaults.stringArray(forKey: Key.adaptiveLearningExcludedApps.rawValue) ?? []
        adaptiveLearningExcludedPaths =
            defaults.stringArray(forKey: Key.adaptiveLearningExcludedPaths.rawValue) ?? []
        openOnCursorScreen =
            defaults.object(forKey: Key.openOnCursorScreen.rawValue) == nil
            || defaults.bool(forKey: Key.openOnCursorScreen.rawValue)
        autoSwitchInputSourceID = defaults.string(forKey: Key.autoSwitchInputSource.rawValue)
        paletteDraggable = defaults.bool(forKey: Key.paletteDraggable.rawValue)
        animationsEnabled =
            defaults.object(forKey: Key.animationsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.animationsEnabled.rawValue)
        palettePositions =
            defaults.dictionary(forKey: Key.palettePosition.rawValue)
            as? [String: [Double]] ?? [:]
        paletteExpandedCenterDisplays =
            Set(defaults.stringArray(forKey: Key.paletteExpandedCenterDisplays.rawValue) ?? [])
        fileSearchEnabled = defaults.object(forKey: Key.fileSearchEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.fileSearchEnabled.rawValue)
        // Unset seeds home; a stored empty array is a cleared list that searches nothing.
        fileSearchScopes =
            defaults.stringArray(forKey: Key.fileSearchScopes.rawValue)
            ?? FileSearchScope.defaultScopes
        fileSearchIgnorePatterns =
            defaults.stringArray(forKey: Key.fileSearchIgnorePatterns.rawValue) ?? []
        fileSearchRemovedDefaultPatterns =
            defaults.stringArray(forKey: Key.fileSearchRemovedDefaultPatterns.rawValue) ?? []
        fileSearchShowInLauncher = defaults.object(forKey: Key.fileSearchShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.fileSearchShowInLauncher.rawValue)
        fileSearchIncludesHiddenFiles = defaults.bool(
            forKey: Key.fileSearchIncludesHiddenFiles.rawValue)
        notesEnabled = defaults.object(forKey: Key.notesEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.notesEnabled.rawValue)
        dictationEnabled = defaults.object(forKey: Key.dictationEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.dictationEnabled.rawValue)
        dictationMode =
            defaults.string(forKey: Key.dictationMode.rawValue)
            .flatMap(DictationMode.init) ?? .toggle
        let recommendedModel = DictationModel.recommended(forLanguage: nil)
        let rawModel = defaults.string(forKey: Key.dictationModel.rawValue)
        let removedModels: Set<String> = [
            "sravaani-0.5-live", "sravaani-1.0", "whisper-apex", "indic-flex"
        ]
        if let rawModel, removedModels.contains(rawModel) {
            dictationModel = recommendedModel
            defaults.set(recommendedModel.rawValue, forKey: Key.dictationModel.rawValue)
        } else {
            dictationModel = rawModel.flatMap(DictationModel.init) ?? recommendedModel
        }
        dictationMicrophone = defaults.string(forKey: Key.dictationMicrophone.rawValue)
        dictationDestination =
            defaults.string(forKey: Key.dictationDestination.rawValue)
            .flatMap(DictationDestination.init) ?? .paste
        remoteDesktopPasteMode =
            defaults.string(forKey: Key.remoteDesktopPasteMode.rawValue)
            .flatMap(RemoteDesktopPasteMode.init) ?? .off
        dictationLivePreviewEnabled =
            defaults.object(forKey: Key.dictationLivePreviewEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.dictationLivePreviewEnabled.rawValue)
        dictationAdaptsCapitalization =
            defaults.object(forKey: Key.dictationAdaptsCapitalization.rawValue) == nil
            || defaults.bool(forKey: Key.dictationAdaptsCapitalization.rawValue)
        dictationPlaysSounds =
            defaults.object(forKey: Key.dictationPlaysSounds.rawValue) == nil
            || defaults.bool(forKey: Key.dictationPlaysSounds.rawValue)
        let lowMemoryMac = ProcessInfo.processInfo.physicalMemory <= 9_000_000_000
        let defaultIdle: DictationIdleRelease = lowMemoryMac ? .fiveMinutes : .fifteenMinutes
        let storedASRIdle = Self.storedInt(forKey: Key.dictationIdleRelease.rawValue, in: defaults)
            .flatMap(DictationIdleRelease.init(rawValue:))
        dictationIdleRelease = storedASRIdle ?? defaultIdle
        dictationLanguage =
            defaults.string(forKey: Key.dictationLanguage.rawValue)
            .flatMap(DictationLanguage.init(rawValue:))?.rawValue
        dictationConvertSpokenEmoji =
            defaults.object(forKey: Key.dictationConvertSpokenEmoji.rawValue) == nil
            || defaults.bool(forKey: Key.dictationConvertSpokenEmoji.rawValue)
        dictationSpokenPunctuation =
            defaults.object(forKey: Key.dictationSpokenPunctuation.rawValue) == nil
            || defaults.bool(forKey: Key.dictationSpokenPunctuation.rawValue)
        dictationRemoveFillerWords =
            defaults.object(forKey: Key.dictationRemoveFillerWords.rawValue) == nil
            || defaults.bool(forKey: Key.dictationRemoveFillerWords.rawValue)
        dictationOtherAudioMode =
            defaults.string(forKey: Key.dictationOtherAudioMode.rawValue)
            .flatMap(DictationOtherAudioMode.init(rawValue:)) ?? .lower
        dictationAutoCopyToClipboard =
            defaults.object(forKey: Key.dictationAutoCopyToClipboard.rawValue) == nil
            || defaults.bool(forKey: Key.dictationAutoCopyToClipboard.rawValue)
        if defaults.object(forKey: Key.dictationS1Enabled.rawValue) == nil {
            // Default <=9 GB Macs to Fast (Rules Only) until S1-mini is explicitly downloaded (D-P2-03).
            dictationS1Enabled = !(lowMemoryMac && DictationLlamaServerManager.resolveGGUFModel() == nil)
        } else {
            dictationS1Enabled = defaults.bool(forKey: Key.dictationS1Enabled.rawValue)
        }
        dictationAlwaysPolish = defaults.bool(forKey: Key.dictationAlwaysPolish.rawValue)
        dictationDeterministicBacktracks =
            defaults.object(forKey: Key.dictationDeterministicBacktracks.rawValue) == nil
            || defaults.bool(forKey: Key.dictationDeterministicBacktracks.rawValue)
        dictationS1Tone =
            defaults.string(forKey: Key.dictationS1Tone.rawValue)
            .flatMap(S1Tone.init(rawValue:)) ?? .semiFormal
        dictationS1Structure =
            defaults.string(forKey: Key.dictationS1Structure.rawValue)
            .flatMap(S1Structure.init(rawValue:)) ?? .prose
        dictationS1Context =
            defaults.string(forKey: Key.dictationS1Context.rawValue)
            .flatMap(S1Context.init(rawValue:)) ?? .general
        let storedS1Idle = Self.storedInt(forKey: Key.dictationS1IdleRelease.rawValue, in: defaults)
            .flatMap(DictationIdleRelease.init(rawValue:))
        dictationS1IdleRelease = storedS1Idle ?? defaultIdle
        dictationTranscriptionProvider = DictationTranscriptionProvider.fromStored(
            defaults.string(forKey: Key.dictationTranscriptionProvider.rawValue)
        )
        dictationCloudSpeechProvider =
            defaults.string(forKey: Key.dictationCloudSpeechProvider.rawValue)
            .flatMap(DictationCloudSpeechProvider.init(rawValue:)) ?? .groq
        dictationPolishProvider =
            defaults.string(forKey: Key.dictationPolishProvider.rawValue)
            .flatMap(DictationPolishProvider.init(rawValue:)) ?? .localS1
        dictationLocalTextModel =
            defaults.string(forKey: Key.dictationLocalTextModel.rawValue)
            .flatMap(DictationTextModel.init(rawValue:)) ?? .s1Mini
        let savedStt = defaults.string(forKey: Key.dictationGroqTranscriptionModel.rawValue)
        dictationGroqTranscriptionModel =
            (savedStt == "whisper-large-v3" || savedStt == nil) ? "whisper-large-v3-turbo" : savedStt!
        let savedDeepgram = defaults.string(forKey: Key.dictationDeepgramModel.rawValue)
        dictationDeepgramModel = (savedDeepgram?.isEmpty == false) ? savedDeepgram! : "nova-3"

        let validPolishModels = [
            "openai/gpt-oss-120b",
            "openai/gpt-oss-20b",
            "llama-3.3-70b-versatile",
            "qwen/qwen3.8-27b"
        ]
        let savedPolish = defaults.string(forKey: Key.dictationGroqPolishModel.rawValue)
        if let savedPolish, validPolishModels.contains(savedPolish) {
            dictationGroqPolishModel = savedPolish
        } else {
            dictationGroqPolishModel = "openai/gpt-oss-120b"
        }
        dictationOllamaPolishModel = defaults.string(forKey: Key.dictationOllamaPolishModel.rawValue) ?? ""
        dictationDoubleTapToLock = defaults.object(forKey: Key.dictationDoubleTapToLock.rawValue) == nil
            || defaults.bool(forKey: Key.dictationDoubleTapToLock.rawValue)
        dictationCommandModeEnabled = defaults.object(forKey: Key.dictationCommandModeEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.dictationCommandModeEnabled.rawValue)
        dictationAutoAppRouting = defaults.object(forKey: Key.dictationAutoAppRouting.rawValue) == nil
            || defaults.bool(forKey: Key.dictationAutoAppRouting.rawValue)
        dictationWhisperMode = defaults.bool(forKey: Key.dictationWhisperMode.rawValue)
        dictationAutoLearnDictionary = defaults.object(forKey: Key.dictationAutoLearnDictionary.rawValue) == nil
            || defaults.bool(forKey: Key.dictationAutoLearnDictionary.rawValue)
        dictationInstantInsertion = defaults.bool(forKey: Key.dictationInstantInsertion.rawValue)
        dictationShareVocabulary = defaults.bool(forKey: Key.dictationShareVocabulary.rawValue)
        dictationScreenContextEnabled = defaults.object(forKey: Key.dictationScreenContextEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.dictationScreenContextEnabled.rawValue)
        dictationScreenOCREnabled = defaults.bool(forKey: Key.dictationScreenOCREnabled.rawValue)
        dictationMacWordRepoEnabled = defaults.object(forKey: Key.dictationMacWordRepoEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.dictationMacWordRepoEnabled.rawValue)
        dictationWordRepoAutoScan = defaults.object(forKey: Key.dictationWordRepoAutoScan.rawValue) == nil
            || defaults.bool(forKey: Key.dictationWordRepoAutoScan.rawValue)
        if let folderData = defaults.data(forKey: Key.dictationWordRepoFolders.rawValue),
           let decodedFolders = try? JSONDecoder().decode([DictationWordRepoFolderScope].self, from: folderData) {
            dictationWordRepoFolders = DictationWordRepoFolderScope.normalized(decodedFolders)
        } else {
            dictationWordRepoFolders = []
        }
        dictationWordRepoMarkdownEnabled = defaults.bool(forKey: Key.dictationWordRepoMarkdownEnabled.rawValue)
        dictationWordRepoIncludeObsidianVaults =
            defaults.object(forKey: Key.dictationWordRepoIncludeObsidianVaults.rawValue) == nil
            || defaults.bool(forKey: Key.dictationWordRepoIncludeObsidianVaults.rawValue)
        dictationWordRepoMarkdownFolders = DictationWordRepoFolderScope.normalizePaths(
            defaults.stringArray(forKey: Key.dictationWordRepoMarkdownFolders.rawValue) ?? []
        )
        dictationWordRepoDirectObsidianVaultPath = defaults
            .string(forKey: Key.dictationWordRepoDirectObsidianVaultPath.rawValue)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : DictationWordRepoFolderScope.abbreviate($0) }
        dictationVoiceSubmit = defaults.object(forKey: Key.dictationVoiceSubmit.rawValue) == nil
            || defaults.bool(forKey: Key.dictationVoiceSubmit.rawValue)
        dictationCodeAndMarkdownSyntax = defaults.object(forKey: Key.dictationCodeAndMarkdownSyntax.rawValue) == nil
            || defaults.bool(forKey: Key.dictationCodeAndMarkdownSyntax.rawValue)
        dictationVoiceCommandsEnabled = defaults.object(forKey: Key.dictationVoiceCommandsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.dictationVoiceCommandsEnabled.rawValue)
        dictationPillPosition =
            defaults.string(forKey: Key.dictationPillPosition.rawValue)
            .flatMap(DictationPillPosition.init(rawValue:)) ?? .bottomCenter
        dictationCompactPill = defaults.bool(forKey: Key.dictationCompactPill.rawValue)
        dictationAudioRetentionDays = defaults.object(forKey: Key.dictationAudioRetentionDays.rawValue) == nil
            ? 14
            : max(0, min(90, defaults.integer(forKey: Key.dictationAudioRetentionDays.rawValue)))
        dictationAutoApplyTransform = defaults.bool(forKey: Key.dictationAutoApplyTransform.rawValue)
        dictationActiveTransformID = defaults.string(forKey: Key.dictationActiveTransformID.rawValue)
        dictationRetainCancelled = defaults.bool(forKey: Key.dictationRetainCancelled.rawValue)
        dictationSpeakerCount = max(0, min(12, defaults.integer(forKey: Key.dictationSpeakerCount.rawValue)))
        dictationVADEnabled = defaults.object(forKey: Key.dictationVADEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.dictationVADEnabled.rawValue)
        dictationWarmPreRoll = defaults.bool(forKey: Key.dictationWarmPreRoll.rawValue)
        dictationVoiceProcessing = defaults.bool(forKey: Key.dictationVoiceProcessing.rawValue)
        dictationPauseMedia = defaults.bool(forKey: Key.dictationPauseMedia.rawValue)
        dictationMeetingCapturesSystemAudio = defaults.object(forKey: Key.dictationMeetingCapturesSystemAudio.rawValue) == nil
            || defaults.bool(forKey: Key.dictationMeetingCapturesSystemAudio.rawValue)
        dictationMeetingStartMuted = defaults.bool(forKey: Key.dictationMeetingStartMuted.rawValue)
        dictationAutoStopSilenceSeconds = StoredDefaults.clampedDouble(
            forKey: Key.dictationAutoStopSilenceSeconds.rawValue, in: defaults,
            range: 0...3600, fallback: 60.0)
        calendarSuggestsMeetingRecording = defaults.bool(forKey: Key.calendarSuggestsMeetingRecording.rawValue)
        notetakerEnabled = defaults.object(forKey: Key.notetakerEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.notetakerEnabled.rawValue)
        notetakerDetectCalls = defaults.object(forKey: Key.notetakerDetectCalls.rawValue) == nil
            || defaults.bool(forKey: Key.notetakerDetectCalls.rawValue)
        notetakerAutoStartOnCall = defaults.bool(forKey: Key.notetakerAutoStartOnCall.rawValue)
        notetakerStopWhenCallEnds = defaults.object(forKey: Key.notetakerStopWhenCallEnds.rawValue) == nil
            || defaults.bool(forKey: Key.notetakerStopWhenCallEnds.rawValue)
        notetakerMaxDuration = Self.storedInt(forKey: Key.notetakerMaxDurationMinutes.rawValue, in: defaults)
            .flatMap(NotetakerMaxDuration.init(rawValue:)) ?? .twoHours
        notetakerDefaultTemplateID = defaults.string(forKey: Key.notetakerDefaultTemplateID.rawValue) ?? "default"
        notetakerAutonomy = defaults.string(forKey: Key.notetakerAutonomy.rawValue)
            .flatMap(MeetingAIAutonomy.init(rawValue:)) ?? .balanced
        notetakerUseFallbackProviders = defaults.object(forKey: Key.notetakerUseFallbackProviders.rawValue) == nil
            || defaults.bool(forKey: Key.notetakerUseFallbackProviders.rawValue)

        let isTweaksEnabled = defaults.bool(forKey: Key.displayTweaksEnabled.rawValue)
        displayTweaksEnabled = isTweaksEnabled
        displayTweaksDisplayID =
            StoredDefaults.uint32(forKey: Key.displayTweaksDisplayID.rawValue, in: defaults) ?? 0
        let hasMigratedDisplayTweaks = defaults.bool(forKey: Key.displayTweaksV1Migrated.rawValue)
        let rawRed = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksRed.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawGreen = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksGreen.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawBlue = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksBlue.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawBlacks = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksBlacks.rawValue, in: defaults, range: -100...200, fallback: 0.0)
        let rawShadows = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksShadows.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawHighlights = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksHighlights.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawWhites = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksWhites.rawValue, in: defaults, range: -100...200, fallback: 100.0)
        let rawContrast = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksContrast.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        let rawBrightness = StoredDefaults.clampedDouble(
            forKey: Key.displayTweaksBrightness.rawValue, in: defaults, range: -100...200, fallback: 50.0)
        if hasMigratedDisplayTweaks {
            displayTweaksRed = rawRed
            displayTweaksGreen = rawGreen
            displayTweaksBlue = rawBlue
            displayTweaksBlacks = rawBlacks
            displayTweaksShadows = rawShadows
            displayTweaksHighlights = rawHighlights
            displayTweaksWhites = rawWhites
            displayTweaksContrast = rawContrast
            displayTweaksBrightness = rawBrightness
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
            displayTweaksRed = migratedRed
            displayTweaksGreen = migratedGreen
            displayTweaksBlue = migratedBlue
            displayTweaksBlacks = migratedBlacks
            displayTweaksShadows = migratedShadows
            displayTweaksHighlights = migratedHighlights
            displayTweaksWhites = migratedWhites
            displayTweaksContrast = migratedContrast
            displayTweaksBrightness = migratedBrightness
            defaults.set(migratedRed, forKey: Key.displayTweaksRed.rawValue)
            defaults.set(migratedGreen, forKey: Key.displayTweaksGreen.rawValue)
            defaults.set(migratedBlue, forKey: Key.displayTweaksBlue.rawValue)
            defaults.set(migratedBlacks, forKey: Key.displayTweaksBlacks.rawValue)
            defaults.set(migratedShadows, forKey: Key.displayTweaksShadows.rawValue)
            defaults.set(migratedHighlights, forKey: Key.displayTweaksHighlights.rawValue)
            defaults.set(migratedWhites, forKey: Key.displayTweaksWhites.rawValue)
            defaults.set(migratedContrast, forKey: Key.displayTweaksContrast.rawValue)
            defaults.set(migratedBrightness, forKey: Key.displayTweaksBrightness.rawValue)
            defaults.set(true, forKey: Key.displayTweaksV1Migrated.rawValue)
        }
        let savedPreset = defaults.string(forKey: Key.displayTweaksPreset.rawValue) ?? "Default"
        displayTweaksPreset = savedPreset
        if let data = defaults.data(forKey: Key.displayTweaksGammaSetData.rawValue),
           let decoded = try? JSONDecoder().decode(DisplayTweaksService.GammaSetData.self, from: data) {
            displayTweaksGammaSet = decoded
        } else {
            let preset = DisplayTweaksPreset(rawValue: savedPreset) ?? .gammaControl
            displayTweaksGammaSet = DisplayTweaksService.GammaSetData.make(
                for: preset == .neutral && isTweaksEnabled ? .gammaControl : preset)
        }
        notesRendersMarkdown =
            defaults.object(forKey: Key.notesRendersMarkdown.rawValue) == nil
            || defaults.bool(forKey: Key.notesRendersMarkdown.rawValue)
        let storedNotesFontSize = StoredDefaults.clampedDouble(
            forKey: Key.notesFontSize.rawValue, in: defaults,
            range: 11...28, fallback: 15.0, requirePositive: true)
        notesFontSize = CGFloat(storedNotesFontSize)
        notesShowsFormattingBar =
            defaults.object(forKey: Key.notesShowsFormattingBar.rawValue) == nil
            || defaults.bool(forKey: Key.notesShowsFormattingBar.rawValue)
        notesShowsInMenuBar = defaults.bool(forKey: Key.notesShowsInMenuBar.rawValue)
        notesFolder = defaults.string(forKey: Key.notesFolder.rawValue)
        aiEnabled = defaults.object(forKey: Key.aiEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.aiEnabled.rawValue)
        mcpEnabled = defaults.object(forKey: Key.mcpEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.mcpEnabled.rawValue)
        customCommandsEnabled = defaults.object(forKey: Key.customCommandsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.customCommandsEnabled.rawValue)
        // These default on, so absence must be distinguished from a stored `false`.
        customCommandsShowInLauncher =
            defaults.object(forKey: Key.customCommandsShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.customCommandsShowInLauncher.rawValue)
        snippetsEnabled = defaults.object(forKey: Key.snippetsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.snippetsEnabled.rawValue)
        // Capability-grant switch: stays off until explicitly enabled on this Mac.
        contextualCompletionEnabled = defaults.bool(forKey: Key.contextualCompletionEnabled.rawValue)
        contextualCompletionTrigger = CompletionTriggerDetector.normalizeTrigger(
            defaults.string(forKey: Key.contextualCompletionTrigger.rawValue)
                ?? CompletionTriggerDetector.defaultTrigger)
        quickActionsEnabled = defaults.object(forKey: Key.quickActionsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.quickActionsEnabled.rawValue)
        snippetsShowInLauncher =
            defaults.object(forKey: Key.snippetsShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.snippetsShowInLauncher.rawValue)
        snippetsFolder = defaults.string(forKey: Key.snippetsFolder.rawValue)
        snippetsDefaultAction =
            defaults.string(forKey: Key.snippetsDefaultAction.rawValue)
            .flatMap(SnippetDefaultAction.init) ?? .paste
        // Opt-in, unlike its siblings: until it is asked for, nothing about extensions is loaded.
        extensionsEnabled = defaults.object(forKey: Key.extensionsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.extensionsEnabled.rawValue)
        extensionsShowInLauncher =
            defaults.object(forKey: Key.extensionsShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.extensionsShowInLauncher.rawValue)
        extensionPackageManager =
            defaults.string(forKey: Key.extensionPackageManager.rawValue)
            .flatMap(ExtensionPackageManager.init(rawValue:)) ?? .automatic
        extensionCustomSearchPaths =
            defaults.stringArray(forKey: Key.extensionCustomSearchPaths.rawValue) ?? []
        // Opt-in, like extensions: until it is asked for, EventKit is never loaded.
        calendarEnabled = defaults.bool(forKey: Key.calendarEnabled.rawValue)
        calendarShowInLauncher =
            defaults.object(forKey: Key.calendarShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.calendarShowInLauncher.rawValue)
        calendarLauncherLimit =
            Self.storedInt(forKey: Key.calendarLauncherLimit.rawValue, in: defaults)
            .flatMap(CalendarLauncherLimit.init(rawValue:)) ?? .five
        // No case is zero, so an unset key falls through to the default.
        calendarSpan =
            MeetingSpan(rawValue: defaults.integer(forKey: Key.calendarSpan.rawValue))
            ?? .todayAndTomorrow
        joinWindowMinutes =
            JoinWindow(rawValue: defaults.integer(forKey: Key.joinWindowMinutes.rawValue)) ?? .five
        autoJoinMeetings = defaults.bool(forKey: Key.autoJoinMeetings.rawValue)
        autoJoinConfirms =
            defaults.object(forKey: Key.autoJoinConfirms.rawValue) == nil
            || defaults.bool(forKey: Key.autoJoinConfirms.rawValue)
        autoJoinNamedProvidersOnly = defaults.bool(forKey: Key.autoJoinNamedProvidersOnly.rawValue)
        cameraPreview = defaults.bool(forKey: Key.cameraPreview.rawValue)
        meetingBrowserBundleID = defaults.string(forKey: Key.meetingBrowser.rawValue)
        // Both default to their zero case, so an unset key needs no presence check.
        menuBarEvents =
            MenuBarEvents(rawValue: defaults.integer(forKey: Key.menuBarEvents.rawValue)) ?? .today
        calendarMenuBarDisplay =
            defaults.object(forKey: Key.calendarMenuBarDisplay.rawValue) != nil
            ? (CalendarMenuBarDisplay(rawValue: defaults.integer(forKey: Key.calendarMenuBarDisplay.rawValue))
                ?? .meetingTitle)
                : .meetingTitle
        menuBarLinkedEventsOnly =
            defaults.object(forKey: Key.menuBarLinkedEventsOnly.rawValue) == nil
            || defaults.bool(forKey: Key.menuBarLinkedEventsOnly.rawValue)
        calendarMenuBarHidesWhenEmpty =
            defaults.bool(forKey: Key.calendarMenuBarHidesWhenEmpty.rawValue)
        hideCurrentEvent =
            Self.storedInt(forKey: Key.hideCurrentEvent.rawValue, in: defaults)
            .flatMap(HideCurrentEvent.init(rawValue:)) ?? .dontHide
        navigationEnabled = defaults.object(forKey: Key.navigationEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.navigationEnabled.rawValue)
        menuSearchDisabledApps =
            defaults.stringArray(forKey: Key.menuSearchDisabledApps.rawValue) ?? []
        menuSearchShowsAppleMenu = defaults.bool(forKey: Key.menuSearchShowsAppleMenu.rawValue)
        windowManagementEnabled = defaults.object(forKey: Key.windowManagementEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.windowManagementEnabled.rawValue)
        windowManagementShowInLauncher =
            defaults.object(forKey: Key.windowManagementShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.windowManagementShowInLauncher.rawValue)
        // Unset reads as 0, which is the intended default anyway — no gap.
        windowGap = StoredDefaults.clampedInt(
            forKey: Key.windowGap.rawValue, in: defaults, range: 0...64, fallback: 0)
        windowCycle =
            defaults.string(forKey: Key.windowCycle.rawValue).flatMap(WindowCycle.init) ?? .off
        windowWrapsDisplays =
            defaults.object(forKey: Key.windowWrapsDisplays.rawValue) == nil
            || defaults.bool(forKey: Key.windowWrapsDisplays.rawValue)
        windowKeepsProportions =
            defaults.object(forKey: Key.windowKeepsProportions.rawValue) == nil
            || defaults.bool(forKey: Key.windowKeepsProportions.rawValue)
        windowLayoutsShowInLauncher =
            defaults.object(forKey: Key.windowLayoutsShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.windowLayoutsShowInLauncher.rawValue)
        windowRoomsShowInLauncher =
            defaults.object(forKey: Key.windowRoomsShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.windowRoomsShowInLauncher.rawValue)
        quicklinksEnabled = defaults.object(forKey: Key.quicklinksEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.quicklinksEnabled.rawValue)
        quicklinksShowInLauncher =
            defaults.object(forKey: Key.quicklinksShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.quicklinksShowInLauncher.rawValue)
        appleShortcutsEnabled = defaults.object(forKey: Key.appleShortcutsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.appleShortcutsEnabled.rawValue)
        quicklinkOpensNewWindow = defaults.bool(forKey: Key.quicklinkOpensNewWindow.rawValue)
        quicklinkPassesSelectedText = defaults.bool(
            forKey: Key.quicklinkPassesSelectedText.rawValue)
        quicklinkConfirmsBeforeDelete =
            defaults.object(forKey: Key.quicklinkConfirmsBeforeDelete.rawValue) == nil
            || defaults.bool(forKey: Key.quicklinkConfirmsBeforeDelete.rawValue)
        quicklinkAutoFetchFavicons =
            defaults.object(forKey: Key.quicklinkAutoFetchFavicons.rawValue) == nil
            || defaults.bool(forKey: Key.quicklinkAutoFetchFavicons.rawValue)
        settingsFileEnabled = defaults.object(forKey: Key.settingsFileEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.settingsFileEnabled.rawValue)
        allowedDeepLinks = defaults.stringArray(forKey: Key.allowedDeepLinks.rawValue) ?? []
        soundEffectsEnabled =
            defaults.object(forKey: Key.soundEffectsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.soundEffectsEnabled.rawValue)
        confettiEnabled =
            defaults.object(forKey: Key.confettiEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.confettiEnabled.rawValue)
        let workDuration = StoredDefaults.int(forKey: Key.focusTimerWorkDuration.rawValue, in: defaults) ?? 0
        focusTimerWorkDuration = workDuration > 0 ? min(workDuration, 240) : 25
        let shortBreak = StoredDefaults.int(forKey: Key.focusTimerShortBreak.rawValue, in: defaults) ?? 0
        focusTimerShortBreak = shortBreak > 0 ? min(shortBreak, 120) : 5
        let longBreak = StoredDefaults.int(forKey: Key.focusTimerLongBreak.rawValue, in: defaults) ?? 0
        focusTimerLongBreak = longBreak > 0 ? min(longBreak, 180) : 15
        focusTimerShowsInMenuBar =
            defaults.object(forKey: Key.focusTimerShowsInMenuBar.rawValue) == nil
            || defaults.bool(forKey: Key.focusTimerShowsInMenuBar.rawValue)
        widgetsEnabled =
            defaults.object(forKey: Key.widgetsEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.widgetsEnabled.rawValue)
        rootWidgetSlotsJSON = defaults.string(forKey: Key.rootWidgetSlotsJSON.rawValue) ?? "[]"
        flightTrackerEnabled =
            defaults.object(forKey: Key.flightTrackerEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.flightTrackerEnabled.rawValue)
        weatherUseFahrenheit =
            defaults.object(forKey: Key.weatherUseFahrenheit.rawValue) as? Bool
            ?? (Locale.current.measurementSystem == .us)
        weatherDefaultCity = defaults.string(forKey: Key.weatherDefaultCity.rawValue) ?? ""
        notesPinnedIDs = defaults.stringArray(forKey: Key.notesPinnedIDs.rawValue) ?? []
    }
}
