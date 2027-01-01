import AppKit
import SwiftUI

/// Settings pane for contextual completion (`;;`), kept opt-in and excluded from backup/sync.
struct CompletionSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(CompletionCoordinator.self) private var coordinator

    @State private var triggerDraft = ""
    @State private var hexColorDraft = ""
    @State private var appearancePreview: CompletionAppearance?
    @State private var appearanceSaveTask: Task<Void, Never>?
    @State private var saveError: String?
    @State private var accessibilityTrusted = Permissions.isAccessibilityTrusted()

    private var isReadOnly: Bool {
        coordinator.effectiveConfig.isGlobalReadOnlyInGUI
    }

    private var activeAppearance: CompletionAppearance {
        appearancePreview ?? coordinator.appearance
    }

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .completion) {
            DashboardPageHeader(
                "Completion",
                subtitle: "Type a short trigger anywhere to search snippets, project files, Git refs, skills, and paths."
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

            CompletionTriggerSearchCard(
                triggerDraft: $triggerDraft,
                caseSensitive: coordinator.effectiveConfig.caseSensitive ?? false,
                maxBranchAgeDays: coordinator.effectiveConfig.maxBranchAgeDays
                    ?? CompletionProjectScanner.defaultMaxBranchAgeDays,
                skillInsertionMode: coordinator.effectiveConfig.skillInsertionMode ?? .path,
                isReadOnly: isReadOnly,
                onApplyTrigger: applyTrigger,
                onToggleCaseSensitive: applyCaseSensitive,
                onChangeMaxBranchAgeDays: applyMaxBranchAgeDays,
                onSelectSkillInsertionMode: applySkillInsertionMode
            )

            CompletionProvidersCard(
                categories: CompletionConfigEditor.categoryStates(from: coordinator.effectiveConfig),
                isReadOnly: isReadOnly,
                onUpdateCategories: applyCategories
            )

            CompletionAppearanceCard(
                popupPosition: coordinator.popupPosition,
                appearance: activeAppearance,
                hexColorDraft: $hexColorDraft,
                isReadOnly: isReadOnly,
                onSelectPosition: applyPopupPosition,
                onApplyAppearance: applyAppearance,
                onPreviewColorChange: previewColorChange,
                onResetDefaults: resetAppearanceDefaults
            )

            CompletionPreviewCard(appearance: activeAppearance)

            CompletionConfigFileCard(
                activeGlobalURL: coordinator.activeGlobalConfigURL,
                discoveredFiles: coordinator.discoveredConfigFiles,
                projectRootPath: coordinator.activeProjectRootPath,
                mainCheckoutPath: coordinator.activeMainCheckoutPath,
                globalSnippetCount: coordinator.effectiveConfig.snippets.count,
                appSnippetAppCount: coordinator.effectiveConfig.appSnippets.count,
                adaptiveLearningEnabled: settings.adaptiveLearningEnabled,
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
        .onDisappear {
            appearanceSaveTask?.cancel()
            appearanceSaveTask = nil
        }
        .onChange(of: coordinator.effectiveConfig.trigger) { _, _ in
            syncDraftsFromState()
        }
        .onChange(of: settings.contextualCompletionTrigger) { _, _ in
            syncDraftsFromState()
        }
        .onChange(of: coordinator.appearance) { _, newValue in
            appearancePreview = nil
            hexColorDraft = newValue.fontColorHex ?? ""
        }
        .onChange(of: settings.contextualCompletionEnabled) { _, _ in
            accessibilityTrusted = Permissions.isAccessibilityTrusted()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let trusted = Permissions.isAccessibilityTrusted()
            accessibilityTrusted = trusted
            if settings.contextualCompletionEnabled && trusted && !coordinator.isListenerRunning {
                coordinator.start()
            }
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
                        .dashboardFont(size: 12.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Required to notice your trigger and insert the item you pick.")
                        .dashboardFont(size: 11.5)
                        .foregroundStyle(DashboardPalette.muted)
                }
                Spacer(minLength: 8)
                Button("Grant Access…") { Permissions.openAccessibilitySettings() }
                    .buttonStyle(.brandSecondary(compact: true))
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
                    Text("Paused while Secure Input is active")
                        .dashboardFont(size: 12.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Completions resume automatically once Secure Input turns off.")
                        .dashboardFont(size: 11.5)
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
            Image(systemName: "doc.text.magnifyingglass")
                .foregroundStyle(DashboardPalette.rawAmber)
                .frame(width: SettingsListMetrics.iconSize)
            VStack(alignment: .leading, spacing: 2) {
                Text("Global TOML config is active (read-only)")
                    .dashboardFont(size: 12.5, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Text("TOML overrides JSON in the same folder. Edit the file directly or remove it to use these controls.")
                    .dashboardFont(size: 11.5)
                    .foregroundStyle(DashboardPalette.muted)
            }
            Spacer(minLength: 8)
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
        appearancePreview = nil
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
        if let effective = coordinator.effectiveConfig.trigger, effective != sanitized {
            saveError = "Saved to settings, but a higher-precedence config file still overrides trigger to '\(effective)'."
        }
    }

    private func applySkillInsertionMode(_ mode: CompletionSkillInsertionMode) {
        handleSaveResult(
            coordinator.saveGlobalJSON { data in
                try CompletionConfigEditor.setSkillInsertionMode(
                    mode,
                    in: data,
                    isGlobalReadOnlyInGUI: isReadOnly)
            }
        )
    }

    private func applyCaseSensitive(_ enabled: Bool) {
        handleSaveResult(
            coordinator.saveGlobalJSON { data in
                try CompletionConfigEditor.setCaseSensitive(
                    enabled,
                    in: data,
                    isGlobalReadOnlyInGUI: isReadOnly)
            }
        )
    }

    private func applyMaxBranchAgeDays(_ days: Int) {
        handleSaveResult(
            coordinator.saveGlobalJSON { data in
                try CompletionConfigEditor.setMaxBranchAgeDays(
                    days,
                    in: data,
                    isGlobalReadOnlyInGUI: isReadOnly)
            }
        )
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
        appearanceSaveTask?.cancel()
        appearanceSaveTask = nil
        appearancePreview = nil
        handleSaveResult(
            coordinator.saveGlobalJSON { data in
                try CompletionConfigEditor.setAppearance(
                    appearance,
                    in: data,
                    isGlobalReadOnlyInGUI: isReadOnly)
            }
        )
    }

    private func previewColorChange(_ hex: String) {
        var next = activeAppearance
        next.fontColorHex = hex
        appearancePreview = next
        hexColorDraft = hex
        appearanceSaveTask?.cancel()
        appearanceSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            applyAppearance(next)
        }
    }

    private func resetAppearanceDefaults() {
        hexColorDraft = ""
        applyAppearance(CompletionAppearance())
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

private enum CompletionAppearancePreset: String, CaseIterable, Identifiable {
    case glass
    case dark
    case light

    var id: String { rawValue }

    var label: String {
        switch self {
        case .glass: "Glass"
        case .dark: "Dark"
        case .light: "Light"
        }
    }

    static func from(_ appearance: CompletionAppearance) -> Self {
        if appearance.material == .glass {
            return .glass
        }
        return appearance.solidTone == .light ? .light : .dark
    }

    func applied(to appearance: CompletionAppearance) -> CompletionAppearance {
        var next = appearance
        switch self {
        case .glass:
            next.material = .glass
        case .dark:
            next.material = .solid
            next.solidTone = .dark
        case .light:
            next.material = .solid
            next.solidTone = .light
        }
        return next
    }
}

private struct CompletionTriggerSearchCard: View {
    @Environment(AppSettings.self) private var settings
    @Binding var triggerDraft: String
    let caseSensitive: Bool
    let maxBranchAgeDays: Int
    let skillInsertionMode: CompletionSkillInsertionMode
    let isReadOnly: Bool
    let onApplyTrigger: () -> Void
    let onToggleCaseSensitive: @MainActor @Sendable (Bool) -> Void
    let onChangeMaxBranchAgeDays: @MainActor @Sendable (Int) -> Void
    let onSelectSkillInsertionMode: @MainActor @Sendable (CompletionSkillInsertionMode) -> Void

    var body: some View {
        DashboardSettingsCard(anchor: .completionTrigger) {
            DashboardLabeledRow {
                SettingsRowTitle(.completionTrigger, "Trigger sequence")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                HStack(spacing: 8) {
                    TextField(";;", text: $triggerDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, design: .monospaced))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 112)
                        .disabled(isReadOnly)
                        .onSubmit(onApplyTrigger)
                        .accessibilityLabel("Trigger sequence")
                    Button("Apply", action: onApplyTrigger)
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(isReadOnly)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionTrigger, "Case-sensitive search")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle(
                    "Case-sensitive search",
                    isOn: Binding(
                        get: { caseSensitive },
                        set: { newValue in onToggleCaseSensitive(newValue) })
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(DashboardPalette.switchTint)
                .controlSize(.small)
                .disabled(isReadOnly)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionTrigger, "Max branch age")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(maxBranchAgeDays == 0
                    ? "No age limit (shows all Git branches)"
                    : "Days before inactive Git branches are hidden (0 = no limit)")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                HStack(spacing: 8) {
                    Text(maxBranchAgeDays == 0 ? "Off" : "\(maxBranchAgeDays)d")
                        .dashboardFont(size: 12, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(DashboardPalette.muted)
                        .frame(minWidth: 36, alignment: .trailing)
                    Stepper(
                        "Max branch age",
                        value: Binding(
                            get: { maxBranchAgeDays },
                            set: { newValue in onChangeMaxBranchAgeDays(newValue) }),
                        in: 0...365,
                        step: 10
                    )
                    .labelsHidden()
                    .disabled(isReadOnly)
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionTrigger, "Skill insertion")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Insert either the SKILL.md path or the skill name.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker(
                    "Skill insertion",
                    selection: Binding(
                        get: { skillInsertionMode },
                        set: { newValue in onSelectSkillInsertionMode(newValue) })
                ) {
                    Text("File path").tag(CompletionSkillInsertionMode.path)
                    Text("Skill name").tag(CompletionSkillInsertionMode.name)
                }
                .labelsHidden()
                .frame(maxWidth: 160)
                .disabled(isReadOnly)
            }
        }
    }
}

private struct CompletionProvidersCard: View {
    @Environment(AppSettings.self) private var settings
    let categories: [CompletionCategoryToggleState]
    let isReadOnly: Bool
    let onUpdateCategories: ([CompletionCategoryToggleState]) -> Void

    @State private var draggedCategory: CompletionCategory?
    @State private var dropTargetCategory: CompletionCategory?

    var body: some View {
        DashboardSettingsCard(
            anchor: .completionCategories,
            trailingText: "\(categories.filter(\.isEnabled).count)/\(categories.count)",
            footer: """
                Choose which sources appear in completions. Drag to reorder, \
                toggle the eye to show or hide. Custom providers stay intact.
                """,
            spacing: 0
        ) {
            DashboardLabeledRow {
                SettingsRowTitle(.completionCategories, "Providers")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Drag to reorder, toggle to show or hide.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                EmptyView()
            }
            .padding(.bottom, 10)

            ForEach(Array(categories.enumerated()), id: \.element.id) { index, state in
                DashboardDivider()
                providerRow(index: index, state: state)
            }
        }
    }

    @ViewBuilder
    private func providerRow(index: Int, state: CompletionCategoryToggleState) -> some View {
        let isDropTarget = dropTargetCategory == state.category && draggedCategory != state.category
        let row = HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DashboardPalette.muted.opacity(isReadOnly ? 0.35 : 0.65))
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 1) {
                Text(state.category.title)
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(state.isEnabled ? DashboardPalette.ink : DashboardPalette.muted)
                Text(providerSubtitle(for: state.category))
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                var next = categories
                next[index].isEnabled.toggle()
                onUpdateCategories(next)
            } label: {
                Image(systemName: state.isEnabled ? "eye" : "eye.slash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(state.isEnabled ? DashboardPalette.switchTint : DashboardPalette.muted.opacity(0.65))
                    .frame(width: 28, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isReadOnly)
            .help(state.isEnabled ? "Hide \(state.category.title)" : "Show \(state.category.title)")
            .accessibilityLabel(state.isEnabled ? "Hide \(state.category.title)" : "Show \(state.category.title)")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isDropTarget ? DashboardPalette.switchTint.opacity(0.10) : Color.clear)
        )
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle()
                    .fill(DashboardPalette.switchTint)
                    .frame(height: 2)
                    .padding(.horizontal, 4)
            }
        }
        .opacity(draggedCategory == state.category ? 0.5 : 1.0)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Move Up")) {
            guard !isReadOnly, index > 0 else { return }
            onUpdateCategories(CompletionConfigEditor.moveCategory(at: index, by: -1, in: categories))
        }
        .accessibilityAction(named: Text("Move Down")) {
            guard !isReadOnly, index < categories.count - 1 else { return }
            onUpdateCategories(CompletionConfigEditor.moveCategory(at: index, by: 1, in: categories))
        }

        if isReadOnly {
            row
        } else {
            row
                .draggable(state.category.rawValue) {
                    Text(state.category.title)
                        .dashboardFont(size: 12, weight: .medium)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(DashboardPalette.surfaceStrong)
                        )
                        .onAppear { draggedCategory = state.category }
                }
                .dropDestination(for: String.self) { items, _ in
                    defer {
                        draggedCategory = nil
                        dropTargetCategory = nil
                    }
                    guard let raw = items.first,
                        let sourceCategory = CompletionCategory(rawValue: raw),
                        let sourceIndex = categories.firstIndex(where: { $0.category == sourceCategory }),
                        sourceIndex != index
                    else { return false }
                    onUpdateCategories(
                        CompletionConfigEditor.reorderCategory(from: sourceIndex, to: index, in: categories)
                    )
                    return true
                } isTargeted: { targeted in
                    if targeted {
                        dropTargetCategory = state.category
                    } else if dropTargetCategory == state.category {
                        dropTargetCategory = nil
                    }
                }
        }
    }

    private func providerSubtitle(for category: CompletionCategory) -> String {
        switch category {
        case .recent: "Recently used snippets"
        case .files: "Project files and folders"
        case .app: "App-specific snippets"
        case .manual: "Custom snippets"
        case .git: "Branches, tags, remotes"
        case .docs: "CLAUDE.md, AGENTS.md, README.md"
        case .scripts: "NPM scripts and Makefile commands"
        case .skills: "Agent Skills (Global + Project)"
        }
    }
}

private struct CompletionAppearanceCard: View {
    @Environment(AppSettings.self) private var settings
    let popupPosition: CompletionPopupPosition
    let appearance: CompletionAppearance
    @Binding var hexColorDraft: String
    let isReadOnly: Bool
    let onSelectPosition: @MainActor @Sendable (CompletionPopupPosition) -> Void
    let onApplyAppearance: (CompletionAppearance) -> Void
    let onPreviewColorChange: (String) -> Void
    let onResetDefaults: () -> Void

    private var isFontColorEnabled: Bool {
        !isReadOnly && appearance.material == .solid
    }

    var body: some View {
        DashboardSettingsCard(anchor: .completionAppearance) {
            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Popup position")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Picker(
                    "Popup position",
                    selection: Binding(
                        get: { popupPosition },
                        set: { newValue in onSelectPosition(newValue) })
                ) {
                    ForEach(CompletionPopupPosition.allCases) { position in
                        Text(position.settingsLabel).tag(position)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
                .disabled(isReadOnly)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Font size")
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
                SettingsRowTitle(.completionAppearance, "Font color")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(isFontColorEnabled ? DashboardPalette.ink : DashboardPalette.muted)
                if appearance.material == .glass {
                    Text("Switch Appearance to Dark or Light to set a custom text color.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                }
            } control: {
                HStack(spacing: 8) {
                    ColorPicker(
                        "Font color",
                        selection: fontColorBinding,
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .disabled(!isFontColorEnabled)
                    .opacity(isFontColorEnabled ? 1.0 : 0.45)

                    TextField("#F5F5F7", text: $hexColorDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 84)
                        .disabled(!isFontColorEnabled)
                        .onSubmit(applyHexColor)
                        .accessibilityLabel("Font color hex")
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
                SettingsRowTitle(.completionAppearance, "Badge style")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Picker(
                    "Badge style",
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
                .frame(maxWidth: 160)
                .disabled(isReadOnly)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.completionAppearance, "Appearance")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Glass follows macOS Reduce Transparency automatically.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker(
                    "Appearance",
                    selection: Binding(
                        get: { CompletionAppearancePreset.from(appearance) },
                        set: { preset in
                            onApplyAppearance(preset.applied(to: appearance))
                        })
                ) {
                    ForEach(CompletionAppearancePreset.allCases) { preset in
                        Text(preset.label).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                .disabled(isReadOnly)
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

            DashboardDivider()

            HStack {
                Button("Reset to Defaults", action: onResetDefaults)
                    .buttonStyle(.brandSecondary(compact: true))
                    .disabled(isReadOnly)
                Spacer(minLength: 0)
            }
        }
    }

    private var fontColorBinding: Binding<Color> {
        Binding(
            get: {
                if let hex = appearance.fontColorHex, let parsed = CompletionHexColor.parse(hex) {
                    return parsed
                }
                return appearance.solidTone == .light
                    ? Color(red: 0.12, green: 0.12, blue: 0.14)
                    : Color(red: 0.94, green: 0.94, blue: 0.95)
            },
            set: { color in
                guard let hex = Self.hexString(from: color) else { return }
                onPreviewColorChange(hex)
            }
        )
    }

    private func applyHexColor() {
        var next = appearance
        let trimmed = hexColorDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        next.fontColorHex = trimmed.isEmpty ? nil : trimmed
        onApplyAppearance(next)
    }

    private static func hexString(from color: Color) -> String? {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let r = Int((min(max(srgb.redComponent, 0), 1) * 255).rounded())
        let g = Int((min(max(srgb.greenComponent, 0), 1) * 255).rounded())
        let b = Int((min(max(srgb.blueComponent, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

private struct CompletionDimensionStepper: View {
    let value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    let suffix: String
    let isDisabled: Bool
    let onChange: @MainActor @Sendable (Double) -> Void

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
                    set: { newValue in onChange(newValue) }),
                in: range,
                step: step
            )
            .labelsHidden()
            .disabled(isDisabled)
        }
    }
}

private struct CompletionPreviewCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let appearance: CompletionAppearance

    private struct SampleRow: Identifiable {
        let id: String
        let label: String
        let badge: String
        let isSelected: Bool
    }

    private static let sampleRows: [SampleRow] = [
        SampleRow(id: "skill", label: "design-motion-principles", badge: "Skill", isSelected: true),
        SampleRow(id: "npm", label: "dev-server-config", badge: "npm", isSelected: false),
        SampleRow(id: "git", label: "feature/dark-mode", badge: "Git", isSelected: false),
        SampleRow(id: "user", label: "standup-template", badge: "User", isSelected: false)
    ]

    var body: some View {
        let clamped = appearance.clamped().value
        let isLightSurface = clamped.material == .solid
            ? clamped.solidTone == .light
            : colorScheme == .light
        let solidFontColor = clamped.material == .solid
            ? clamped.fontColorHex.flatMap(CompletionHexColor.parse)
            : nil
        let baseText = solidFontColor
            ?? (isLightSurface ? Color.black.opacity(0.88) : Color.white.opacity(0.92))
        let surfaceFill: Color = isLightSurface
            ? Color(red: 0.96, green: 0.96, blue: 0.97)
            : Color(red: 0.14, green: 0.14, blue: 0.15)
        let selectedFill: Color = isLightSurface
            ? Color.black.opacity(0.08)
            : Color.white.opacity(0.10)
        let borderColor: Color = isLightSurface
            ? Color.black.opacity(0.12)
            : Color.white.opacity(0.12)

        DashboardSettingsCard(anchor: .completionPreview) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsRowTitle(.completionPreview, "Preview")
                    .dashboardFont(size: 12, weight: .medium)
                    .foregroundStyle(DashboardPalette.muted)

                VStack(spacing: 2) {
                    ForEach(Self.sampleRows) { row in
                        HStack(spacing: 12) {
                            Text(verbatim: row.label)
                                .font(.system(
                                    size: CGFloat(clamped.fontSize),
                                    weight: row.isSelected ? .medium : .regular,
                                    design: .monospaced
                                ))
                                .foregroundStyle(row.isSelected ? baseText : baseText.opacity(0.76))
                                .lineLimit(1)
                            Spacer(minLength: 12)
                            CompletionBadgePill(
                                label: row.badge,
                                palette: clamped.badgePalette,
                                isLightSurface: isLightSurface,
                                isSelected: row.isSelected
                            )
                        }
                        .padding(.horizontal, max(8, CGFloat(clamped.rowPadding) + 4))
                        .frame(minHeight: CGFloat(clamped.rowHeight))
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(row.isSelected ? selectedFill : .clear)
                        )
                    }
                }
                .padding(8)
                .frame(maxWidth: min(CGFloat(clamped.popupWidth), 480), alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(clamped.material == .glass
                            ? surfaceFill.opacity(isLightSurface ? 0.78 : 0.72)
                            : surfaceFill)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(borderColor, lineWidth: 1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Live completion popup preview")
        }
    }
}

private struct CompletionConfigFileCard: View {
    @Environment(AppSettings.self) private var settings
    let activeGlobalURL: URL
    let discoveredFiles: [CompletionConfigDiscoveredFile]
    let projectRootPath: String?
    let mainCheckoutPath: String?
    let globalSnippetCount: Int
    let appSnippetAppCount: Int
    let adaptiveLearningEnabled: Bool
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
                Text(verbatim: CompletionConfigPaths.displayPath(activeGlobalURL))
                    .font(.system(size: settings.settingsRowSubtitleFontSize, design: .monospaced))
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
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(isReadOnly)
                }
            }

            if let projectRootPath {
                DashboardDivider()
                DashboardLabeledRow {
                    Text("Active project")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(verbatim: projectRootPath)
                        .font(.system(size: settings.settingsRowSubtitleFontSize, design: .monospaced))
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } control: {
                    EmptyView()
                }
            }

            if let mainCheckoutPath {
                DashboardDivider()
                DashboardLabeledRow {
                    Text("Main checkout")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(verbatim: mainCheckoutPath)
                        .font(.system(size: settings.settingsRowSubtitleFontSize, design: .monospaced))
                        .foregroundStyle(DashboardPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } control: {
                    EmptyView()
                }
            }

            if !discoveredFiles.isEmpty {
                DashboardDivider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Loaded layers (\(discoveredFiles.count))")
                        .dashboardFont(size: 11.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.muted)
                    ForEach(Array(discoveredFiles.enumerated()), id: \.offset) { _, file in
                        HStack(spacing: 8) {
                            DashboardStatusBadge(
                                text: file.format.rawValue.uppercased(),
                                style: file.format == .toml ? .amberSoft : .neutral
                            )
                            Text(verbatim: CompletionConfigPaths.displayPath(file.url))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(DashboardPalette.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }

            if globalSnippetCount > 0 || appSnippetAppCount > 0 || !adaptiveLearningEnabled {
                DashboardDivider()
                VStack(alignment: .leading, spacing: 4) {
                    if globalSnippetCount > 0 || appSnippetAppCount > 0 {
                        Text(
                            "\(globalSnippetCount) global/project snippet(s) · "
                                + "\(appSnippetAppCount) app-specific scope(s) loaded"
                        )
                        .dashboardFont(size: 11.5)
                        .foregroundStyle(DashboardPalette.muted)
                    }
                    if !adaptiveLearningEnabled {
                        Text("Adaptive learning is off, so the Recent category stays empty.")
                            .dashboardFont(size: 11.5)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                }
            }

            if !warnings.isEmpty {
                DashboardDivider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Warnings (\(warnings.count))")
                        .dashboardFont(size: 11.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.rawAmber)
                    ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                        Text(verbatim: warning)
                            .dashboardFont(size: 11.5)
                            .foregroundStyle(DashboardPalette.muted)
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
                    Text("Configured custom providers")
                        .dashboardFont(size: 11.5, weight: .semibold)
                        .foregroundStyle(DashboardPalette.muted)
                    ForEach(customProviders) { provider in
                        HStack(spacing: 8) {
                            DashboardStatusBadge(text: provider.badge, style: .neutral)
                            Text(verbatim: provider.label)
                                .dashboardFont(size: 12, weight: .medium)
                                .foregroundStyle(DashboardPalette.ink)
                            Text(verbatim: "@\(provider.scope)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(DashboardPalette.muted)
                            Spacer(minLength: 8)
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
