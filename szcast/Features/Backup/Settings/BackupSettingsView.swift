import AppKit
import SwiftUI

struct BackupSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    private var runningApps: RunningAppsMonitor { core.runningApps }
    @State private var raycastFile: URL?
    @State private var passphrase = ""
    @State private var importing = false
    @State private var status: Status?
    @State private var selection: RaycastImportOptions = .all
    @State private var isRaycastExport = false
    @State private var exportSelection = BackupCategory.all
    @State private var importSelection: Set<BackupCategory> = []
    @State private var exporting = false
    @State private var openTask: Task<Void, Never>?
    private var openingBackup: Bool { openTask != nil }
    @State private var importingBackup = false
    @State private var isPresented = false
    @State private var backupStatus: Status?
    @State private var backupFile: URL?
    @State private var openedManifest: BackupManifest?
    /// Held between opening the file and applying it, so the extracted tree survives the picker.
    @State private var openedStaging: BackupStaging?
    @FocusState private var passphraseFocused: Bool

    private enum Status {
        case success(String)
        case failure(String)
    }

    private var raycastRunning: Bool {
        runningApps.runningBundleIDs.contains(where: BackupActions.isRaycastBundleID)
    }

    /// Turning it on may ask first, so the switch follows the setting rather than the click.
    private var settingsFileSync: Binding<Bool> {
        Binding(
            get: { core.settings.settingsFileEnabled },
            set: { enabled in Task { await BackupActions.setSettingsFileEnabled(enabled, core: core) } })
    }

    private var raycastFileSubtitle: String? {
        guard let name = raycastFile?.lastPathComponent else {
            return nil
        }
        return isRaycastExport
            ? String(localized: "\(name) — Raycast export")
            : String(localized: "\(name) — not a Raycast export")
    }

    var body: some View {
        DashboardSettingsPage(tab: .backup) {
            DashboardPageHeader("Backup & Import")

            EncryptedBackupCard(scheduler: core.backupScheduler) { url, code in
                chooseBackupFile(encrypted: url, code: code)
            }
            .disabled(openingBackup || importingBackup)

            DashboardSettingsCard(anchor: .backupExport) {
                DashboardLabeledRow {
                    SettingsRowTitle(.backupExport, "Export Backup")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    if exporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Export…") { runExport() }
                            .buttonStyle(.brandPrimary(compact: true))
                            .disabled(exportSelection.isEmpty)
                    }
                }

                DashboardDivider()

                BackupCategorySelection(selection: $exportSelection)

                if let backupStatus {
                    DashboardDivider()
                    statusRow(backupStatus)
                }
            }

            DashboardSettingsCard(anchor: .backupImport) {
                DashboardLabeledRow {
                    SettingsRowTitle(.backupImport, "Backup File")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    if let backupFileSubtitle {
                        Text(backupFileSubtitle)
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                } control: {
                    Button("Choose…") { chooseBackupFile() }
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(openingBackup || importingBackup)
                        .help("Choose a .szcast file exported from szcast.")
                }

                if let manifest = openedManifest {
                    DashboardDivider()
                    BackupCategorySelection(
                        selection: $importSelection, available: available(in: manifest))
                        .disabled(importingBackup)
                    DashboardDivider()
                    DashboardLabeledRow {
                        Text("Import selected items")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    } control: {
                        if importingBackup {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Import") { runBackupImport() }
                                .buttonStyle(.brandPrimary(compact: true))
                                .disabled(importSelection.isEmpty)
                        }
                    }
                }
            }

            DashboardSettingsCard(anchor: .backupImportFromRaycast) {
                DashboardLabeledRow {
                    SettingsRowTitle(.backupImportFromRaycast, "Raycast Export")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    if let raycastFileSubtitle {
                        Text(raycastFileSubtitle)
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                    }
                } control: {
                    Button("Choose…") { chooseRaycastFile() }
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(importing)
                        .help("Choose a .rayconfig file from Raycast 2.0 or later.")
                }

                DashboardDivider()

                DashboardLabeledRow {
                    Text("Passphrase")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    RevealableSecureField(
                        title: String(localized: "Passphrase"), text: $passphrase,
                        prompt: Text("Export password")
                    )
                    .labelsHidden()
                    .dashboardTextInput(isFocused: passphraseFocused, compact: true)
                    .focused($passphraseFocused)
                    .frame(width: 180)
                    .onSubmit(runRaycastImport)
                }

                DashboardDivider()

                RaycastImportSelection(selection: $selection)

                DashboardDivider()

                conflictNotice

                DashboardDivider()

                DashboardLabeledRow {
                    Text("Import")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    if importing {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Import") { runRaycastImport() }
                            .buttonStyle(.brandPrimary(compact: true))
                            .disabled(!isRaycastExport || passphrase.isEmpty || selection.isEmpty)
                    }
                }

                if let status {
                    DashboardDivider()
                    statusRow(status)
                }
            }

            DashboardSettingsCard(anchor: .backupSettingsFile) {
                DashboardLabeledRow {
                    SettingsRowTitle(.backupSettingsFile, "Sync settings file")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(BackupActions.settingsFilePath)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: settingsFileSync)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                if core.settings.settingsFileEnabled {
                    DashboardDivider()
                    DashboardLabeledRow {
                        Text("Edits sync both ways.")
                            .dashboardFont(size: 12)
                            .foregroundStyle(DashboardPalette.muted)
                    } control: {
                        Button("Show in Finder", action: BackupActions.revealSettingsFile)
                            .buttonStyle(.brandSecondary(compact: true))
                            .help("Settings changed here write to the file, and file edits apply here.")
                    }
                }
            }
        }
        .onAppear { isPresented = true }
        .onDisappear {
            isPresented = false
            openTask?.cancel()
            if !importingBackup { discardStagedBackup() }
        }
    }

    @ViewBuilder
    private var conflictNotice: some View {
        if raycastRunning {
            DashboardLabeledRow {
                Label(
                    "Raycast is running — quit it to avoid hotkey conflicts.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .dashboardFont(size: 12, weight: .medium)
                .foregroundStyle(DashboardPalette.errorText)
            } control: {
                Button("Quit Raycast") { BackupActions.quitRaycast() }
                    .buttonStyle(.brandSecondary(compact: true))
            }
        } else {
            Label(
                "Unset matching Raycast shortcuts to avoid conflicts.",
                systemImage: "info.circle"
            )
            .dashboardFont(size: 12)
            .foregroundStyle(DashboardPalette.muted)
        }
    }

    @ViewBuilder
    private func statusRow(_ status: Status) -> some View {
        switch status {
        case .success(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .dashboardFont(size: 12, weight: .medium)
                .foregroundStyle(DashboardPalette.liveGreen)
        case .failure(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .dashboardFont(size: 12, weight: .medium)
                .foregroundStyle(DashboardPalette.errorText)
        }
    }

    private var backupFileSubtitle: String? {
        guard let name = backupFile?.lastPathComponent else {
            return nil
        }
        return openedManifest == nil ? String(localized: "\(name) — couldn't be read") : name
    }

    private func available(in manifest: BackupManifest) -> [BackupCategory: Int] {
        Dictionary(
            uniqueKeysWithValues: BackupCategory.ordered(manifest.categories).map {
                ($0, manifest.count($0))
            })
    }

    private func runExport() {
        guard !exporting else { return }
        exporting = true
        backupStatus = nil
        let categories = exportSelection
        Task {
            defer { exporting = false }
            do {
                let result = try await BackupActions.exportBackup(
                    core: core, categories: categories)
                backupStatus = .success(BackupActions.exportText(result))
            } catch is CancellationError {
                // The user closed the save panel; nothing to report.
            } catch {
                backupStatus = .failure(error.localizedDescription)
            }
        }
    }

    private func chooseBackupFile(encrypted: URL? = nil, code: String = "") {
        guard isPresented, !openingBackup, !importingBackup else { return }
        backupStatus = nil
        openTask = Task {
            defer { openTask = nil }
            let url: URL
            if let encrypted {
                url = encrypted
            } else {
                guard let selected = await BackupActions.chooseBackupFile() else { return }
                url = selected
            }
            guard isPresented, !Task.isCancelled else { return }
            discardStagedBackup()
            backupFile = url
            do {
                let result = if encrypted != nil {
                    try await BackupScheduler.stage(file: url, code: code)
                } else {
                    try await BackupActions.openBackup(at: url)
                }
                let (staging, manifest) = result
                guard isPresented, !Task.isCancelled else {
                    staging.discard()
                    return
                }
                openedStaging = staging
                openedManifest = manifest
                importSelection = manifest.categories
                if encrypted != nil {
                    backupStatus = .success(String(localized: "Unlocked. Review the categories below before importing."))
                }
            } catch {
                guard isPresented, !Task.isCancelled else { return }
                backupStatus = .failure(error.localizedDescription)
            }
        }
    }

    private func runBackupImport() {
        guard let staging = openedStaging, !openingBackup, !importingBackup,
            !importSelection.isEmpty
        else {
            return
        }
        importingBackup = true
        backupStatus = nil
        let categories = importSelection
        Task {
            defer { importingBackup = false }
            let summary = await BackupActions.applyBackup(
                categories, from: staging, to: core)
            guard let summary else {
                if !isPresented { discardStagedBackup() }
                return
            }
            // Staged files are adopted by the stores during apply, so the tree goes either way.
            discardStagedBackup()
            backupFile = nil
            let text = BackupActions.summaryText(summary)
            backupStatus = summary.problems.isEmpty ? .success(text) : .failure(text)
        }
    }

    /// The extracted tree can run to gigabytes, so leaving the pane must not strand it.
    private func discardStagedBackup() {
        openedStaging?.discard()
        openedStaging = nil
        openedManifest = nil
        importSelection = []
    }

    private func chooseRaycastFile() {
        guard !importing else { return }
        Task {
            guard let url = await BackupActions.pickRaycastFile(), isPresented else { return }
            raycastFile = url
            isRaycastExport = BackupActions.isRaycastExport(url)
            status = nil
        }
    }

    private func runRaycastImport() {
        guard let file = raycastFile, isRaycastExport, !passphrase.isEmpty, !selection.isEmpty,
            !importing
        else { return }
        importing = true
        status = nil
        Task {
            defer { importing = false }
            do {
                let outcome = try await BackupActions.importRaycast(
                    core: core, file: file, passphrase: passphrase, options: selection)
                let text = BackupActions.raycastText(outcome)
                let hasError = outcome.snippetsError != nil || outcome.quicklinksError != nil
                status = hasError ? .failure(text) : .success(text)
                passphrase = ""
            } catch {
                status = .failure(error.localizedDescription)
            }
        }
    }
}
