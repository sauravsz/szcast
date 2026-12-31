import AppKit
import AVFoundation
import SwiftUI

extension DictationSettingsView {
    // MARK: - General Section

    @ViewBuilder
    func generalSection(settings: AppSettings) -> some View {
        DashboardFeatureSwitchCard(
            anchor: .dictationDictation,
            enableTitle: "Enable Dictation",
            isEnabled: enabledBinding
        )

        if microphoneAccess != .authorized {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DashboardPalette.errorText)
                    .frame(width: SettingsListMetrics.iconSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Microphone access required")
                        .dashboardFont(size: 13, weight: .semibold)
                        .foregroundStyle(DashboardPalette.errorText)
                    Text("Needed to record your dictation.")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.muted)
                }
                Spacer(minLength: 12)
                Button(microphoneAccess == .notDetermined ? "Grant Access…" : "Open System Settings") {
                    if microphoneAccess == .notDetermined {
                        Task {
                            _ = await Permissions.requestMicrophoneAccess()
                            microphoneAccess = Permissions.microphoneAccess()
                        }
                    } else {
                        Permissions.openMicrophoneSettings()
                    }
                }
                .buttonStyle(.brandPrimary(compact: true))
            }
            .dashboardSurfaceCard(
                padding: 14,
                background: DashboardPalette.surfaceSoft,
                stroke: DashboardPalette.errorText.opacity(0.35)
            )
        }

        if settings.dictationEnabled {
            dictationHealthWarningSection(settings: settings)
            generalPrimarySetupCard(settings: settings)
            generalCleanupCard(settings: settings)
        }
    }

    @ViewBuilder
    private func generalPrimarySetupCard(settings: AppSettings) -> some View {
        @Bindable var bSettings = settings

        DashboardSettingsCard(anchor: .dictationCommands) {
            DashboardLabeledRow {
                SettingsRowTitle(.dictationCommands, "Shortcut")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(dictationPresetBinding.wrappedValue.summary)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: dictationPresetBinding) {
                    ForEach(DictationHotkeyPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }

            DashboardDivider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Spacing.xs) {
                        SettingsRowTitle(
                            .dictationCommands,
                            dictationPresetBinding.wrappedValue == .custom ? "Custom Hotkey" : "Assigned Key"
                        )
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                        if coordinator.holdShortcutIssue != nil {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(DashboardPalette.errorText)
                                .font(.caption)
                        }
                    }
                    if let issue = coordinator.holdShortcutIssue {
                        Text(issue)
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.errorText)
                    }
                }
                Spacer()
                ShortcutRecorder(action: .dictation)
            }

            HStack(spacing: 6) {
                Text("Presets:")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.muted)

                hotkeyPresetChip("Fn key", isActive: dictationPresetBinding.wrappedValue == .fn) {
                    hotKeys.setBinding(DictationHotkeyPreset.fn.binding, for: .dictation)
                }
                hotkeyPresetChip("⌥Space", isActive: dictationPresetBinding.wrappedValue == .optionSpace) {
                    hotKeys.setBinding(DictationHotkeyPreset.optionSpace.binding, for: .dictation)
                }
                hotkeyPresetChip("⌃Space", isActive: dictationPresetBinding.wrappedValue == .controlSpace) {
                    hotKeys.setBinding(DictationHotkeyPreset.controlSpace.binding, for: .dictation)
                }
                hotkeyPresetChip("Record custom…", isActive: dictationPresetBinding.wrappedValue == .custom) {
                    hotKeys.recordingAction = .dictation
                }
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationCommands, "Add to Dictionary")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Copies the selected word (default Hyper + X) without overwriting the clipboard.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                ShortcutRecorder(action: .dictationAddWord)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationCommands, "Recording mode")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Picker("", selection: $bSettings.dictationMode) {
                    ForEach(DictationMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Input device")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Picker("", selection: microphoneBinding) {
                    Text(microphones.isEmpty ? "No microphone available" : "System default").tag("")
                    if !microphones.isEmpty { Divider() }
                    ForEach(microphones, id: \.uniqueID) { microphone in
                        Text(microphone.localizedName).tag(microphone.uniqueID)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationCommands, "Play sounds")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: $bSettings.dictationPlaysSounds)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.dictationOutput, "Media during dictation")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(otherAudioModeBinding.wrappedValue.summary)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: otherAudioModeBinding) {
                    ForEach(DictationOtherAudioMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }
        }
    }

    @ViewBuilder
    private func generalCleanupCard(settings: AppSettings) -> some View {
        DashboardSettingsCard(anchor: .dictationOutput, title: "Cleanup & AI Polish") {
            let modeBinding = Binding<DictationCleanupMode>(
                get: { settings.dictationCleanupMode },
                set: { settings.dictationCleanupMode = $0 }
            )
            VStack(alignment: .leading, spacing: 6) {
                DashboardLabeledRow {
                    SettingsRowTitle(.dictationOutput, "Cleanup mode")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: modeBinding) {
                        ForEach(DictationCleanupMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 340)
                }
                Text(settings.dictationCleanupMode.summary)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }

            if settings.dictationS1Enabled {
                DashboardDivider()
                DictationCleanupModelRows(
                    usesSplitRows: true,
                    modelLabel: {
                        SettingsRowTitle(.dictationOutput, "Cleanup model")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    },
                    effortLabel: {
                        SettingsRowTitle(.dictationOutput, "Cleanup reasoning effort")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                )

                if settings.dictationPolishProvider == .localS1,
                   !coordinator.s1Downloader.isInstalled(settings.dictationLocalTextModel) {
                    let targetModel = settings.dictationLocalTextModel
                    DashboardDivider()
                    if case .downloading(let progress, let statusText) = coordinator.s1Downloader.status {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                ProgressView(value: progress > 0 ? progress : nil)
                                    .tint(DashboardPalette.rausch)
                                Text(statusText)
                                    .dashboardFont(size: 11.5)
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                            Button("Cancel") {
                                coordinator.s1Downloader.cancelDownload()
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                        }
                    } else {
                        let sizeMB = Int((Double(targetModel.expectedBytes) / 1_048_576.0).rounded())
                        HStack(spacing: 10) {
                            Text(
                                "\(targetModel.title) is not downloaded yet (\(sizeMB) MB). "
                                    + "Dictation uses Fast rules until installed."
                            )
                                .dashboardFont(size: 12)
                                .foregroundStyle(DashboardPalette.muted)
                            Spacer()
                            Button {
                                coordinator.s1Downloader.download(targetModel)
                            } label: {
                                Label("Download \(targetModel.title)", systemImage: "icloud.and.arrow.down")
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                            .disabled(coordinator.s1Downloader.isDownloading)
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Manage in Model Library…") {
                        navigation.select(.modelLibrary, revealing: .section(.modelLibraryTextModels))
                    }
                    .buttonStyle(.brandSecondary(compact: true))
                }
            }
        }
    }

    @ViewBuilder
    private func hotkeyPresetChip(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .dashboardFont(size: 11.5, weight: isActive ? .semibold : .medium)
            .foregroundStyle(isActive ? DashboardPalette.selectedSegmentInk : DashboardPalette.body)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(isActive ? DashboardPalette.selectedSegmentBg : DashboardPalette.surfaceSoft)
            )
            .overlay(
                Capsule().strokeBorder(
                    isActive ? DashboardPalette.selectedSegmentBg : DashboardPalette.hairline,
                    lineWidth: 1
                )
            )
    }

    // MARK: - Health Warning Banner (Shown Only When Unhealthy)

    @ViewBuilder
    private func dictationHealthWarningSection(settings: AppSettings) -> some View {
        let axTrusted = Permissions.isAccessibilityTrusted()
        let stuckIssue = coordinator.accessibilityStuckIssue
        let activeModelInstalled = settings.dictationTranscriptionProvider == .cloud
            || coordinator.models.isInstalled(settings.dictationModel)
        let hasIssue = !axTrusted || stuckIssue != nil || coordinator.holdShortcutIssue != nil || !activeModelInstalled

        if hasIssue {
            DashboardSettingsCard(title: "Needs Attention") {
                if !axTrusted || stuckIssue != nil {
                    healthStatusRow(
                        title: "Accessibility & direct paste",
                        detail: !axTrusted
                            ? "Needed for auto-paste (otherwise copied cleanly)"
                            : (stuckIssue ?? "Direct AX insertion & auto-paste enabled"),
                        isHealthy: false,
                        actionTitle: !axTrusted ? "Open Settings" : "Repair Access…"
                    ) {
                        if !axTrusted {
                            Permissions.openAccessibilitySettings()
                        } else if !hotKeys.repairStuckHotKeyListener() {
                            Permissions.repairStuckAccessibility(force: true)
                        }
                    }
                }

                if let hotkeyIssue = coordinator.holdShortcutIssue {
                    if !axTrusted || stuckIssue != nil { DashboardDivider() }
                    healthStatusRow(
                        title: "Hotkey & Fn/Globe readiness",
                        detail: hotkeyIssue,
                        isHealthy: false,
                        actionTitle: nil
                    ) {}
                }

                if !activeModelInstalled {
                    if !axTrusted || stuckIssue != nil || coordinator.holdShortcutIssue != nil { DashboardDivider() }
                    healthStatusRow(
                        title: "Speech model missing",
                        detail: "Download selected speech model in Model Library",
                        isHealthy: false,
                        actionTitle: "Model Library"
                    ) {
                        navigation.select(.modelLibrary, revealing: .section(.modelLibrarySpeech))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func healthStatusRow(
        title: String,
        detail: String,
        isHealthy: Bool,
        actionTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: isHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(isHealthy ? DashboardPalette.liveGreen : DashboardPalette.rawAmber)
                .dashboardFont(size: 13)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text(detail)
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: Theme.Spacing.md)

            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.brandSecondary(compact: true))
                    .accessibilityLabel("\(title): \(actionTitle)")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
    }
}
