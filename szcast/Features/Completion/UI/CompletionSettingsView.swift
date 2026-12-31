import AppKit
import SwiftUI

/// Settings pane for contextual completion (`;;`), kept opt-in and excluded from backup/sync.
struct CompletionSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(CompletionCoordinator.self) private var coordinator

    @State private var triggerDraft = ""
    @State private var hexColorDraft = ""
    @State private var saveError: String?
    @State private var accessibilityTrusted = Permissions.isAccessibilityTrusted()

    private var isReadOnly: Bool {
        coordinator.effectiveConfig.isGlobalReadOnlyInGUI
    }

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .completion) {
            DashboardPageHeader(
                "Completion",
                subtitle: "Type a short trigger anywhere to search snippets, project files, Git refs, and paths."
            )

            DashboardFeatureSwitchCard(
                anchor: .completionCompletion,
                enableTitle: "Enable contextual completion",
                enableSubtitle: "Off by default. Pauses automatically while macOS Secure Input is active.",
                isEnabled: $settings.contextualCompletionEnabled,
                showsIcon: true,
                showsHeader: false
            )

            statusBanners

            if isReadOnly {
                readOnlyTOMLBanner
            }

            if let saveError {
                inlineErrorBanner(saveError)
            }

            CompletionTriggerCard(
                triggerDraft: $triggerDraft,
                popupPosition: coordinator.popupPosition,
                isReadOnly: isReadOnly,
                onApplyTrigger: applyTrigger,
                onSelectPosition: applyPopupPosition
            )

            CompletionAppearanceCard(
                appearance: coordinator.appearance,
                hexColorDraft: $hexColorDraft,
                isReadOnly: isReadOnly,
                onApplyAppearance: applyAppearance
            )

            CompletionCategoriesCard(
                categories: CompletionConfigEditor.categoryStates(from: coordinator.effectiveConfig),
                isReadOnly: isReadOnly,
                onUpdateCategories: applyCategories
            )

            CompletionConfigFileCard(
                activeGlobalURL: coordinator.activeGlobalConfigURL,
                discoveredFiles: coordinator.discoveredConfigFiles,
                projectRootPath: coordinator.activeProjectRootPath,
                mainCheckoutPath: coordinator.activeMainCheckoutPath,
                warnings: coordinator.configWarnings,
                isReadOnly: isReadOnly,
                onReload: {
                    coordinator.reloadConfig()
                    syncDraftsFromState()
                },
                onOpenFile: openActiveConfigFile,
                onEditJSON: openOrCreateJSONConfigFile
            )

            CompletionDiagnosticsCard(
                isEnabled: settings.contextualCompletionEnabled,
                accessibilityTrusted: accessibilityTrusted,
                isSecureInputPaused: coordinator.isSecureInputPaused,
                activeRemoteHost: coordinator.activeRemoteHost,
                rexHosts: coordinator.rexHosts,
                customProviders: coordinator.customProviderSpecs,
                warningCount: coordinator.configWarnings.count,
                onOpenAccessibility: { Permissions.openAccessibilitySettings() },
                onOpenRexBrowser: { coordinator.openRexBrowser() }
            )
        }
        .onAppear {
            refreshState()
        }
        .onChange(of: coordinator.effectiveConfig.trigger) { _, _ in
            syncDraftsFromState()
        }
        .onChange(of: settings.contextualCompletionTrigger) { _, _ in
            syncDraftsFromState()
        }
        .onChange(of: coordinator.appearance.fontColorHex) { _, newValue in
            hexColorDraft = newValue ?? ""
        }
        .onChange(of: settings.contextualCompletionEnabled) { _, _ in
            accessibilityTrusted = Permissions.isAccessibilityTrusted()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityTrusted = Permissions.isAccessibilityTrusted()
        }
    }

    @ViewBuilder
    private var statusBanners: some View {
        if settings.contextualCompletionEnabled && !accessibilityTrusted {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DashboardPalette.errorText)
                    .frame(width: SettingsListMetrics.iconSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Contextual completion needs Accessibility access")
                        .dashboardFont(size: 13, weight: .semibold)
                        .foregroundStyle(DashboardPalette.errorText)
                    Text("Required to notice your trigger and insert the item you pick.")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                }
                Spacer(minLength: 12)
                Button("Grant Access…") { Permissions.openAccessibilitySettings() }
                    .buttonStyle(.brandPrimary(compact: true))
            }
            .dashboardSurfaceCard(
                padding: 14,
                background: DashboardPalette.surfaceSoft,
                stroke: DashboardPalette.errorText.opacity(0.35)
            )
        }

        if coordinator.isSecureInputPaused {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(DashboardPalette.rawAmber)
                    .frame(width: SettingsListMetrics.iconSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(CompletionCoordinator.secureInputPausedMessage)
                        .dashboardFont(size: 13, weight: .semibold)
                        .foregroundStyle(DashboardPalette.rawAmber)
                    Text("Completions resume automatically once Secure Input turns off.")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                }
                Spacer(minLength: 0)
            }
            .dashboardSurfaceCard(
                padding: 14,
                background: DashboardPalette.surfaceSoft,
                stroke: DashboardPalette.rawAmber.opacity(0.35)
            )
        }
    }

    private var readOnlyTOMLBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text.fill")
                .foregroundStyle(DashboardPalette.rawAmber)
                .frame(width: SettingsListMetrics.iconSize)
            VStack(alignment: .leading, spacing: 2) {
                Text("Global TOML config is active (read-only)")
                    .dashboardFont(size: 13, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Text("TOML overrides JSON in the same folder. Edit the file directly or remove it to use these controls.")
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
            Spacer(minLength: 12)
            Button("Open File", action: openActiveConfigFile)
                .buttonStyle(.brandSecondary(compact: true))
        }
        .dashboardSurfaceCard(
            padding: 14,
            background: DashboardPalette.surfaceSoft,
            stroke: DashboardPalette.rawAmber.opacity(0.35)
        )
    }

    private func inlineErrorBanner(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(DashboardPalette.errorText)
                .frame(width: SettingsListMetrics.iconSize)
            Text(message)
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.errorText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Dismiss") { saveError = nil }
                .buttonStyle(.brandSecondary(compact: true))
        }
        .dashboardSurfaceCard(
            padding: 12,
            background: DashboardPalette.surfaceSoft,
            stroke: DashboardPalette.errorText.opacity(0.35)
        )
    }

    private func refreshState() {
        accessibilityTrusted = Permissions.isAccessibilityTrusted()
        syncDraftsFromState()
    }

    private func syncDraftsFromState() {
        triggerDraft = coordinator.effectiveConfig.trigger ?? settings.contextualCompletionTrigger
        hexColorDraft = coordinator.appearance.fontColorHex ?? ""
    }

    private func applyTrigger() {
        guard let sanitized = CompletionConfigEditor.sanitizedTrigger(triggerDraft) else {
            saveError = CompletionConfigEditorError.invalidTrigger.userMessage
            return
        }
        saveError = nil
        triggerDraft = sanitized
        settings.contextualCompletionTrigger = sanitized
        if !isReadOnly && FileManager.default.fileExists(atPath: coordinator.editableGlobalJSONURL.path) {
            handleSaveResult(
                coordinator.saveGlobalJSON { data in
                    try CompletionConfigEditor.setTrigger(
                        sanitized,
                        in: data,
                        isGlobalReadOnlyInGUI: isReadOnly)
                }
            )
        }
    }

    private func applyPopupPosition(_ position: CompletionPopupPosition) {
        handleSaveResult(
            coordinator.saveGlobalJSON { data in
                try CompletionConfigEditor.setPopupPosition(
                    position,
                    in: data,
                    isGlobalReadOnlyInGUI: isReadOnly)
            }
        )
    }

    private func applyAppearance(_ appearance: CompletionAppearance) {
        handleSaveResult(
            coordinator.saveGlobalJSON { data in
                try CompletionConfigEditor.setAppearance(
                    appearance,
                    in: data,
                    isGlobalReadOnlyInGUI: isReadOnly)
            }
        )
    }

    private func applyCategories(_ categories: [CompletionCategoryToggleState]) {
        let existingProviders = coordinator.effectiveConfig.providers
        handleSaveResult(
            coordinator.saveGlobalJSON { data in
                try CompletionConfigEditor.setProviders(
                    categories,
                    existingProviders: existingProviders,
                    in: data,
                    isGlobalReadOnlyInGUI: isReadOnly)
            }
        )
    }

    private func handleSaveResult(_ result: Result<Void, CompletionConfigEditorError>) {
        switch result {
        case .success:
            saveError = nil
        case .failure(let error):
            saveError = error.userMessage
        }
    }

    private func openActiveConfigFile() {
        let url = coordinator.activeGlobalConfigURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
            return
        }
        openOrCreateJSONConfigFile()
    }

    private func openOrCreateJSONConfigFile() {
        switch coordinator.ensureGlobalJSONConfigFile() {
        case .success(let url):
            saveError = nil
            NSWorkspace.shared.open(url)
        case .failure(let error):
            saveError = error.userMessage
        }
    }
}

private struct CompletionTriggerCard: View {
    @Environment(AppSettings.self) private var settings
    @Binding var triggerDraft: String
    let popupPosition: CompletionPopupPosition
    let isReadOnly: Bool
    let onApplyTrigger: () -> Void
    let onSelectPosition: (CompletionPopupPosition) -> Void

    var body: some View {
        DashboardSettingsCard(anchor: .completionTrigger) {
            DashboardLabeledRow {
                SettingsRowTitle(.completionTrigger, "Trigger prefix")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Default is ;; — short punctuation works best so it won't fire while typing words.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: 8) {
                    TextField(";;", text: $triggerDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, design: .monospaced))
                        .frame(width: 84)
                        .disabled(isReadOnly)
                        .onSubmit(onApplyTrigger)
                        .accessibilityLabel("Trigger prefix")
                    Button("Apply", action: onApplyTrigger)
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(isReadOnly)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionTrigger, "Popup position")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("App-specific positions in your config file override this default.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker(
                    "Popup position",
                    selection: Binding(
                        get: { popupPosition },
                        set: onSelectPosition)
                ) {
                    ForEach(CompletionPopupPosition.allCases) { position in
                        Text(position.settingsLabel).tag(position)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
                .disabled(isReadOnly)
            }
        }
    }
}

private struct CompletionAppearanceCard: View {
    @Environment(AppSettings.self) private var settings
    let appearance: CompletionAppearance
    @Binding var hexColorDraft: String
    let isReadOnly: Bool
    let onApplyAppearance: (CompletionAppearance) -> Void

    var body: some View {
        DashboardSettingsCard(anchor: .completionAppearance) {
            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Surface style")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Glass follows macOS Reduce Transparency automatically.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker(
                    "Surface style",
                    selection: Binding(
                        get: { appearance.material },
                        set: { value in
                            var next = appearance
                            next.material = value
                            onApplyAppearance(next)
                        })
                ) {
                    ForEach(CompletionMaterial.allCases, id: \.self) { mode in
                        Text(mode.settingsLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
                .disabled(isReadOnly)
            }

            if appearance.material == .solid {
                DashboardDivider()
                solidControls
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Badge palette")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Picker(
                    "Badge palette",
                    selection: Binding(
                        get: { appearance.badgePalette },
                        set: { value in
                            var next = appearance
                            next.badgePalette = value
                            onApplyAppearance(next)
                        })
                ) {
                    ForEach(CompletionBadgePalette.allCases, id: \.self) { palette in
                        Text(palette.settingsLabel).tag(palette)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
                .disabled(isReadOnly)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Text size")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                CompletionDimensionStepper(
                    value: appearance.fontSize,
                    range: CompletionAppearance.fontSizeRange,
                    suffix: "pt",
                    isDisabled: isReadOnly
                ) { value in
                    var next = appearance
                    next.fontSize = value
                    onApplyAppearance(next)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Row height")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                CompletionDimensionStepper(
                    value: appearance.rowHeight,
                    range: CompletionAppearance.rowHeightRange,
                    suffix: "pt",
                    isDisabled: isReadOnly
                ) { value in
                    var next = appearance
                    next.rowHeight = value
                    onApplyAppearance(next)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Row padding")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                CompletionDimensionStepper(
                    value: appearance.rowPadding,
                    range: CompletionAppearance.rowPaddingRange,
                    suffix: "pt",
                    isDisabled: isReadOnly
                ) { value in
                    var next = appearance
                    next.rowPadding = value
                    onApplyAppearance(next)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Popup width")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                CompletionDimensionStepper(
                    value: appearance.popupWidth,
                    range: CompletionAppearance.popupWidthRange,
                    step: 10,
                    suffix: "pt",
                    isDisabled: isReadOnly
                ) { value in
                    var next = appearance
                    next.popupWidth = value
                    onApplyAppearance(next)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Detail pane width")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                CompletionDimensionStepper(
                    value: appearance.detailWidth,
                    range: CompletionAppearance.detailWidthRange,
                    step: 10,
                    suffix: "pt",
                    isDisabled: isReadOnly
                ) { value in
                    var next = appearance
                    next.detailWidth = value
                    onApplyAppearance(next)
                }
            }
        }
    }

    @ViewBuilder
    private var solidControls: some View {
        DashboardLabeledRow {
            SettingsRowTitle(.completionAppearance, "Solid tone")
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
        } control: {
            Picker(
                "Solid tone",
                selection: Binding(
                    get: { appearance.solidTone },
                    set: { value in
                        var next = appearance
                        next.solidTone = value
                        onApplyAppearance(next)
                    })
            ) {
                ForEach(CompletionSolidTone.allCases, id: \.self) { tone in
                    Text(tone.settingsLabel).tag(tone)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)
            .disabled(isReadOnly)
        }

        DashboardDivider()

        DashboardLabeledRow {
            SettingsRowTitle(.completionAppearance, "Text color")
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            Text("Optional hex color for solid mode (for example #F5F5F7). Leave blank for default.")
                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                .foregroundStyle(DashboardPalette.muted)
        } control: {
            HStack(spacing: 8) {
                TextField("#F5F5F7", text: $hexColorDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 96)
                    .disabled(isReadOnly)
                    .onSubmit(applyHexColor)
                Button("Set", action: applyHexColor)
                    .buttonStyle(.brandSecondary(compact: true))
                    .disabled(isReadOnly)
            }
        }
    }

    private func applyHexColor() {
        var next = appearance
        let trimmed = hexColorDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        next.fontColorHex = trimmed.isEmpty ? nil : trimmed
        onApplyAppearance(next)
    }

}

private struct CompletionDimensionStepper: View {
    let value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    let suffix: String
    let isDisabled: Bool
    let onChange: (Double) -> Void

    var body: some View {
        let intValue = Int(value.rounded())
        return HStack(spacing: 8) {
            Text(verbatim: "\(intValue) \(suffix)")
                .dashboardFont(size: 12, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(DashboardPalette.muted)
                .frame(minWidth: 48, alignment: .trailing)
            Stepper(
                "",
                value: Binding(
                    get: { value },
                    set: onChange),
                in: range,
                step: step
            )
            .labelsHidden()
            .disabled(isDisabled)
        }
    }
}

private struct CompletionCategoriesCard: View {
    @Environment(AppSettings.self) private var settings
    let categories: [CompletionCategoryToggleState]
    let isReadOnly: Bool
    let onUpdateCategories: ([CompletionCategoryToggleState]) -> Void

    var body: some View {
        DashboardSettingsCard(
            anchor: .completionCategories,
            trailingText: "\(categories.filter(\.isEnabled).count)/\(categories.count)",
            footer: """
                Turning a category off stops scanning for it and removes it from popup search. \
                Custom providers stay intact.
                """,
            spacing: 0
        ) {
            DashboardLabeledRow {
                SettingsRowTitle(.completionCategories, "Visible categories")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Use arrows to change sidebar order.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                EmptyView()
            }
            .padding(.bottom, 10)

            ForEach(Array(categories.enumerated()), id: \.element.id) { index, state in
                DashboardDivider()
                HStack(spacing: 10) {
                    Image(systemName: state.category.symbolName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(state.isEnabled ? DashboardPalette.rausch : DashboardPalette.muted)
                        .frame(width: 18)
                    Text(state.category.title)
                        .dashboardFont(size: settings.settingsRowTitleFontSize)
                        .foregroundStyle(state.isEnabled ? DashboardPalette.ink : DashboardPalette.muted)
                    Spacer(minLength: 8)
                    Button {
                        onUpdateCategories(CompletionConfigEditor.moveCategory(at: index, by: -1, in: categories))
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.plain)
                    .disabled(isReadOnly || index == 0)
                    .accessibilityLabel("Move \(state.category.title) up")

                    Button {
                        onUpdateCategories(CompletionConfigEditor.moveCategory(at: index, by: 1, in: categories))
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.plain)
                    .disabled(isReadOnly || index == categories.count - 1)
                    .accessibilityLabel("Move \(state.category.title) down")

                    Toggle(
                        "",
                        isOn: Binding(
                            get: { state.isEnabled },
                            set: { enabled in
                                var next = categories
                                next[index].isEnabled = enabled
                                onUpdateCategories(next)
                            })
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
                    .controlSize(.small)
                    .disabled(isReadOnly)
                    .accessibilityLabel("Show \(state.category.title)")
                }
                .padding(.vertical, 8)
            }
        }
    }
}

private struct CompletionConfigFileCard: View {
    @Environment(AppSettings.self) private var settings
    let activeGlobalURL: URL
    let discoveredFiles: [CompletionConfigDiscoveredFile]
    let projectRootPath: String?
    let mainCheckoutPath: String?
    let warnings: [String]
    let isReadOnly: Bool
    let onReload: () -> Void
    let onOpenFile: () -> Void
    let onEditJSON: () -> Void

    var body: some View {
        DashboardSettingsCard(anchor: .completionConfig) {
            DashboardLabeledRow {
                SettingsRowTitle(.completionConfig, "Config file")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(CompletionConfigPaths.displayPath(activeGlobalURL))
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } control: {
                HStack(spacing: 8) {
                    Button("Reload", action: onReload)
                        .buttonStyle(.brandSecondary(compact: true))
                    Button("Open File", action: onOpenFile)
                        .buttonStyle(.brandSecondary(compact: true))
                    Button("Edit JSON", action: onEditJSON)
                        .buttonStyle(.brandPrimary(compact: true))
                        .disabled(isReadOnly)
                }
            }

            if !discoveredFiles.isEmpty || projectRootPath != nil {
                DashboardDivider()
                VStack(alignment: .leading, spacing: 4) {
                    if let projectRootPath {
                        Text(
                            verbatim: "Active project: "
                                + CompletionConfigPaths.displayPath(URL(fileURLWithPath: projectRootPath))
                        )
                        .dashboardFont(size: 11.5)
                        .foregroundStyle(DashboardPalette.muted)
                    }
                    if let mainCheckoutPath {
                        Text(
                            verbatim: "Worktree main checkout: "
                                + CompletionConfigPaths.displayPath(URL(fileURLWithPath: mainCheckoutPath))
                        )
                        .dashboardFont(size: 11.5)
                        .foregroundStyle(DashboardPalette.muted)
                    }
                    ForEach(discoveredFiles, id: \.url) { file in
                        HStack(spacing: 6) {
                            DashboardStatusBadge(text: file.layer.rawValue, style: .neutral)
                            Text(CompletionConfigPaths.displayPath(file.url))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(DashboardPalette.body)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }

            if !warnings.isEmpty {
                DashboardDivider()
                VStack(alignment: .leading, spacing: 6) {
                    Label("\(warnings.count) config warning(s)", systemImage: "exclamationmark.triangle.fill")
                        .dashboardFont(size: 12, weight: .semibold)
                        .foregroundStyle(DashboardPalette.rawAmber)
                    ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                        Text(verbatim: warning)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DashboardPalette.muted)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct CompletionDiagnosticsCard: View {
    @Environment(AppSettings.self) private var settings
    let isEnabled: Bool
    let accessibilityTrusted: Bool
    let isSecureInputPaused: Bool
    let activeRemoteHost: String?
    let rexHosts: [RexHostMapping]
    let customProviders: [CompletionProviderSpec]
    let warningCount: Int
    let onOpenAccessibility: () -> Void
    let onOpenRexBrowser: () -> Void

    var body: some View {
        let summaries = CompletionConfigEditor.buildDiagnostics(
            isEnabled: isEnabled,
            accessibilityTrusted: accessibilityTrusted,
            isSecureInputPaused: isSecureInputPaused,
            activeRemoteHost: activeRemoteHost,
            rexHostCount: rexHosts.count,
            customProviderCount: customProviders.count,
            configWarningCount: warningCount)

        DashboardSettingsCard(anchor: .completionDiagnostics) {
            ForEach(Array(summaries.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    DashboardDivider()
                }
                diagnosticRow(item)
            }

            if !customProviders.isEmpty {
                DashboardDivider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(customProviders) { provider in
                        HStack(spacing: 8) {
                            DashboardStatusBadge(text: provider.mode.rawValue.uppercased(), style: .neutral)
                            Text(verbatim: provider.label)
                                .dashboardFont(size: 12, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text(verbatim: "@\(provider.scope)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(DashboardPalette.muted)
                            Spacer(minLength: 4)
                            Text(verbatim: providerTiming(provider))
                                .dashboardFont(size: 11)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                    }
                }
            }

            if !rexHosts.isEmpty {
                DashboardDivider()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(rexHosts.enumerated()), id: \.offset) { _, mapping in
                        HStack(spacing: 8) {
                            DashboardStatusBadge(text: "REX", style: .neutral)
                            Text(verbatim: mapping.server)
                                .dashboardFont(size: 12, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text(verbatim: mapping.ssh)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(DashboardPalette.muted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
        }
    }

    private func diagnosticRow(_ item: CompletionDiagnosticSummary) -> some View {
        let style: DashboardStatusBadge.Style = switch item.severity {
        case .ok: .greenSoft
        case .warning: .amberSoft
        case .info: .neutral
        }
        return DashboardLabeledRow {
            diagnosticTitle(item)
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)
            if let detail = item.detail {
                Text(detail)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            }
        } control: {
            HStack(spacing: 8) {
                if item.id == "accessibility" && !accessibilityTrusted {
                    Button("Grant Access…", action: onOpenAccessibility)
                        .buttonStyle(.brandSecondary(compact: true))
                }
                if item.id == "remote" && isEnabled {
                    Button("Browse in Rex", action: onOpenRexBrowser)
                        .buttonStyle(.brandSecondary(compact: true))
                }
                DashboardStatusBadge(text: item.status, style: style)
            }
        }
    }

    @ViewBuilder
    private func diagnosticTitle(_ item: CompletionDiagnosticSummary) -> some View {
        switch item.id {
        case "secure-input":
            SettingsRowTitle(.completionDiagnostics, "Secure Input")
        case "accessibility":
            SettingsRowTitle(.completionDiagnostics, "Accessibility")
        case "providers":
            SettingsRowTitle(.completionDiagnostics, "Custom providers")
        case "remote":
            SettingsRowTitle(.completionDiagnostics, "Remote session")
        case "warnings":
            SettingsRowTitle(.completionDiagnostics, "Config warnings")
        default:
            Text(item.title)
        }
    }

    private func providerTiming(_ provider: CompletionProviderSpec) -> String {
        switch provider.mode {
        case .scan:
            "TTL \(Int(provider.ttl.rounded()))s"
        case .live:
            "\(Int(provider.debounceMS.rounded())) ms debounce"
        }
    }
}
