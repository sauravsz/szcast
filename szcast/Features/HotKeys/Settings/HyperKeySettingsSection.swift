import SwiftUI

struct HyperKeySettingsSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var diagnostics: HyperKeyDiagnostics?
    @State private var takeover: HyperKeyDiagnostics.Takeover?

    private var manager: HyperKeyManager { core.hyperKey }

    private var hyperGlyphs: String { settings.hyperKeyIncludesShift ? "⌃⌥⇧⌘" : "⌃⌥⌘" }

    /// Only a choice made here resets Quick Press: settings.json may set both keys at once.
    private var hyperKeySelection: Binding<HyperKeyPhysicalKey> {
        Binding(
            get: { settings.hyperKey },
            set: { key in
                guard key != settings.hyperKey else { return }
                settings.hyperKey = key
                // A Quick Press choice is meaningless for a different key.
                settings.hyperKeyQuickPress = .none
                if key != .none { Permissions.ensureAccessibility() }
            })
    }

    private var hyperSubtitle: String {
        guard settings.hyperKey != .none else {
            return String(localized: "Use one key to hold \(hyperGlyphs) together.")
        }
        return String(
            localized: "\(settings.hyperKey.title) sends \(hyperGlyphs), shown as ✦ in shortcuts.")
    }

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsCard(anchor: .generalHyperKey) {
            DashboardLabeledRow {
                SettingsRowTitle(.generalHyperKey, "Hyper Key")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(hyperSubtitle)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: hyperKeySelection) {
                    ForEach(HyperKeyPhysicalKey.allCases) { key in
                        Text(key.title).tag(key)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }

            if settings.hyperKey != .none {
                DashboardDivider()
                HyperKeyStatusRow(
                    status: manager.status, takeover: takeover, isShowingDiagnostics: diagnostics != nil
                ) {
                    diagnostics = diagnostics == nil ? manager.diagnostics() : nil
                    takeover = manager.takeover()
                }
            }

            if settings.hyperKey.hasOriginalFunction {
                DashboardDivider()
                DashboardLabeledRow {
                    SettingsRowTitle(.generalHyperKey, "Quick Press")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("When you press and release \(settings.hyperKey.title) on its own.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.hyperKeyQuickPress) {
                        Text("Does Nothing").tag(HyperKeyQuickPress.none)
                        if let original = settings.hyperKey.quickPressOriginalTitle {
                            Text(original).tag(HyperKeyQuickPress.originalKey)
                        }
                        Text("Trigger Escape").tag(HyperKeyQuickPress.escape)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.generalHyperKey, "Include Shift (⇧)")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: $settings.hyperKeyIncludesShift)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }
            // Flipping it re-points recorded chords, so it needs a chord to mean.
            .settingsEnabled(settings.hyperKey != .none)

            if settings.hyperKey.supportsSecureInputCompatibility {
                DashboardDivider()
                DashboardLabeledRow {
                    SettingsRowTitle(.generalHyperKey, "Secure Input Compatibility")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        """
                        szcast's Hyper shortcuts also work in password fields and secure terminals, \
                        where Right Control (⌃) with the same key triggers them. \
                        While on, Right Control (⌃) acts as the Hyper Key too.
                        """
                    )
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.hyperKeySecureInputCompatibility)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
            }
        }
        .onAppear { takeover = manager.takeover() }
        .onChange(of: manager.status) {
            takeover = manager.takeover()
            if diagnostics != nil { diagnostics = manager.diagnostics() }
        }

        if let diagnostics, settings.hyperKey != .none {
            HyperKeyDiagnosticsSection(
                diagnostics: diagnostics,
                refresh: {
                    self.diagnostics = manager.diagnostics()
                    takeover = self.diagnostics?.takeover
                },
                restart: {
                    manager.restart()
                    self.diagnostics = manager.diagnostics()
                    takeover = self.diagnostics?.takeover
                })
        }
    }

    private struct HyperKeyStatusRow: View {
        let status: HyperKeyManager.Status
        let takeover: HyperKeyDiagnostics.Takeover?
        let isShowingDiagnostics: Bool
        let toggleDiagnostics: () -> Void

        var body: some View {
            SettingsRow(title: String(localized: "Status"), subtitle: detail, subtitleLineLimit: 3) {
                HStack(spacing: Theme.Spacing.sm) {
                    ColorDot(color: tint)
                    Text(title).foregroundStyle(DashboardPalette.muted)
                    if status == .needsAccessibility {
                        Button("Grant Access…") { Permissions.openAccessibilitySettings() }
                            .buttonStyle(.brandPrimary(compact: true))
                    }
                    Button(
                        isShowingDiagnostics ? "Hide Diagnostics" : "Diagnostics…", action: toggleDiagnostics
                    )
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }

        private var title: String {
            if takeover != nil { return String(localized: "Taken Over") }
            switch status {
            case .off: return String(localized: "Off")
            case .active: return String(localized: "Active")
            case .needsAccessibility: return String(localized: "Needs Accessibility")
            case .blocked: return String(localized: "Blocked")
            case .remapUnavailable: return String(localized: "Unavailable")
            case .paused: return String(localized: "Paused")
            }
        }

        private var detail: String? {
            if let takeover { return describe(takeover) }
            switch status {
            case .blocked(let appName):
                return String(localized: "\(appName) runs its own Hyper Key. Quit it to use this one.")
            case .remapUnavailable: return String(localized: "macOS refused to remap the keyboard.")
            case .paused:
                return String(
                    localized: "The key works normally during sleep, screen lock or user switching.")
            case .off, .active, .needsAccessibility: return nil
            }
        }

        private var tint: Color {
            if takeover != nil { return Theme.Colors.destructive }
            switch status {
            case .active: return Theme.Colors.success
            case .needsAccessibility, .paused: return Theme.Colors.warning
            case .off, .blocked, .remapUnavailable: return Theme.Colors.destructive
            }
        }

        private func describe(_ takeover: HyperKeyDiagnostics.Takeover) -> String {
            let keyboards = takeover.keyboards.formatted(.list(type: .and))
            var sentences = [String(localized: "Another app now remaps Caps Lock on \(keyboards).")]
            if !takeover.likelyApps.isEmpty {
                sentences.append(
                    String(localized: "Probably \(takeover.likelyApps.formatted(.list(type: .or)))."))
            }
            return sentences.joined(separator: " ")
        }
    }
}
