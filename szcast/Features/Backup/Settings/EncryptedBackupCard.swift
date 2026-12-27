import SwiftUI

struct EncryptedBackupCard: View {
    let scheduler: BackupScheduler
    let restore: (URL, String) -> Void
    @State private var editing = false
    @State private var forgetting = false
    @State private var file: URL?
    @State private var code = ""

    var body: some View {
        DashboardSettingsCard(title: "Encrypted Backups") {
            Text("Includes settings, workflows, commands, hotkeys, quicklinks and snippets.")
            Text("Excludes clipboard history, notes and learning data. Only open backups you trust.")
                .foregroundStyle(.secondary)
            if let schedule = scheduler.schedule {
                Text(schedule.folder.path).lineLimit(1).truncationMode(.middle).help(schedule.folder.path)
                HStack {
                    switch schedule.frequency {
                    case .manual: Text("Manual")
                    case .daily: Text("Daily")
                    case .weekly: Text("Weekly")
                    }
                    Text("Keep \(schedule.keep)")
                    if let date = schedule.lastSuccess {
                        Text("Last saved: \(date.formatted())")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if scheduler.schedule == nil {
                    Button("Set Up…") { editing = true }
                } else {
                    Button("Back Up Now") { scheduler.backUp() }
                    Button("Edit…") { editing = true }
                    Button("Disconnect…") { forgetting = true }
                }
                Button("Open Encrypted Backup…") {
                    Task { file = await BackupActions.chooseEncryptedBackup() }
                }
                if scheduler.busy { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.brandSecondary(compact: true))
            .disabled(scheduler.busy)
            if let file {
                Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                HStack {
                    SecureField("Recovery code", text: $code)
                    Button("Cancel") { clear() }
                    Button("Unlock") {
                        restore(file, code)
                        clear()
                    }
                    .disabled(code.isEmpty)
                }
            }
            if let error = scheduler.error { Text(error).foregroundStyle(DashboardPalette.errorText) }
        }
        .onDisappear { clear() }
        .sheet(isPresented: $editing) { BackupSetup(scheduler: scheduler) }
        .confirmationDialog("Disconnect this backup folder?", isPresented: $forgetting) {
            Button("Disconnect", role: .destructive) { scheduler.forget() }
        } message: {
            Text("Existing files stay in place. Keep their recovery code. New setups use a new code.")
        }
    }

    private func clear() {
        file = nil
        code = ""
    }
}

private struct BackupSetup: View {
    let scheduler: BackupScheduler
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var frequency: BackupSchedule.Frequency = .daily
    @State private var keep = 7
    @State private var code: String?
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Encrypted Backups").font(.headline)
            HStack {
                Button("Choose Folder…") {
                    Task {
                        if let url = await FolderPicker.choose(
                            message: String(localized: "Choose where to save encrypted backups."),
                            startingAt: folder ?? FileManager.default.homeDirectoryForCurrentUser
                        ) { folder = url }
                    }
                }
                if let folder { Text(folder.path).lineLimit(1).truncationMode(.middle) }
            }
            Picker("Back up", selection: $frequency) {
                Text("Manually").tag(BackupSchedule.Frequency.manual)
                Text("Daily").tag(BackupSchedule.Frequency.daily)
                Text("Weekly").tag(BackupSchedule.Frequency.weekly)
            }
            .pickerStyle(.segmented)
            Stepper("Keep the last \(keep) backups", value: $keep, in: 1...30)
            Text("Runs while szcast is open. Missed backups run when it reopens. Changing folders leaves earlier files in place.")
                .foregroundStyle(.secondary)
            if let code {
                Divider()
                Text("Save this recovery code separately. It won’t be shown again. Without it you can’t restore these backups.")
                Text(code).font(.system(.body, design: .monospaced)).textSelection(.enabled).privacySensitive()
                Text("Copying the code may save it in clipboard history.").font(.caption)
                Toggle("I saved my recovery code", isOn: $saved)
            }
            if let error = scheduler.error { Text(error).foregroundStyle(DashboardPalette.errorText) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let folder else { return }
                    Task {
                        await scheduler.configure(folder: folder, code: code, frequency: frequency, keep: keep)
                        if scheduler.schedule != nil, scheduler.error == nil {
                            code = nil
                            dismiss()
                        }
                    }
                }
                .disabled(folder == nil || (code != nil && !saved))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 480)
        .disabled(scheduler.busy)
        .interactiveDismissDisabled(scheduler.busy)
        .onAppear {
            if let schedule = scheduler.schedule {
                folder = schedule.folder
                frequency = schedule.frequency
                keep = schedule.keep
            } else if code == nil {
                code = EncryptedBackup.newCode()
            }
        }
    }
}
