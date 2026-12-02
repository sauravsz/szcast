import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TOTPSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    private enum ActiveSheet: Identifiable {
        case editor
        case paste
        case importReview

        var id: Int {
            switch self {
            case .editor: 1
            case .paste: 2
            case .importReview: 3
            }
        }
    }

    @State private var activeSheet: ActiveSheet?
    @State private var editorDraft: TOTPStore.EditorDraft = .blank
    @State private var pasteText: String = ""
    @State private var statusMessage: String?
    @State private var accountSearchQuery: String = ""
    @State private var pendingDeleteAccount: TOTPAccount?
    @State private var confirmingDeleteAll: Bool = false

    private var store: TOTPStore { core.totpStore }

    private var filteredAccounts: [TOTPAccount] {
        let query = accountSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.accounts }
        return store.accounts.filter { acc in
            acc.issuer.localizedCaseInsensitiveContains(query)
                || acc.username.localizedCaseInsensitiveContains(query)
                || acc.kind.label.localizedCaseInsensitiveContains(query)
                || acc.tags.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        DashboardSettingsPage(tab: .totp) {
            DashboardPageHeader(
                "TOTP",
                subtitle: "Offline TOTP, HOTP & Steam authenticator with device-bound encrypted storage."
            )

            DashboardSettingsCard(anchor: .totpTOTP) {
                SettingsRow(
                    title: "Universal 2FA Import",
                    subtitle: statusMessage ?? "Import from files, QR codes, or other authenticators (plaintext or encrypted)."
                ) {
                    SettingsTabIcon(
                        systemImage: "key.fill",
                        tint: DashboardPalette.ink,
                        size: Theme.Size.settingsRowIcon * 1.5
                    )
                } trailing: {
                    HStack(spacing: Theme.Spacing.sm) {
                        Button("Import File…") {
                            store.chooseAndImportFile(openReviewFlow: false)
                            if store.importSession != nil {
                                activeSheet = .importReview
                            }
                        }
                        .buttonStyle(.brandInk(compact: true))

                        Button("Scan Screen QR…") {
                            scanScreenQRFromSettings()
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }

                DashboardDivider()

                SettingsRow(
                    title: "Paste or Add Manually",
                    subtitle: "Supports otpauth://, Google migration links, Aegis, 2FAS, Bitwarden, Proton, CSV & Base32."
                ) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Button("Paste URIs / Text…") {
                            pasteText = ""
                            activeSheet = .paste
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        Button("Add Account…") {
                            editorDraft = .blank
                            activeSheet = .editor
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                    }
                }

                DashboardDivider()

                SettingsRow(
                    title: "Clipboard & Backup Export",
                    subtitle: "Detect QR/URIs from clipboard or export otpauth:// backup lines."
                ) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Button("From Clipboard") {
                            store.importFromClipboard(openReviewFlow: false)
                            if store.importSession != nil {
                                activeSheet = .importReview
                            } else {
                                statusMessage = store.lastStatusMessage
                            }
                        }
                        .buttonStyle(.brandSecondary(compact: true))

                        Button("Export URIs…") {
                            let res = store.exportToFile()
                            statusMessage = res.message
                        }
                        .buttonStyle(.brandSecondary(compact: true))
                        .disabled(store.accounts.isEmpty)
                    }
                }
            }
            .onDrop(of: [.fileURL, .plainText, .utf8PlainText], isTargeted: nil) { providers in
                handleDrop(providers)
            }

            FeatureCommandsCard(owner: .totp, anchor: .totpCommands)

            DashboardSettingsCard(
                anchor: .totpAccounts,
                trailingText: store.accounts.isEmpty ? nil : "\(store.accounts.count)",
                footer: "Secrets are encrypted locally using device-bound AES-GCM storage."
            ) {
                if !store.accounts.isEmpty && store.accounts.count > 4 {
                    SettingsFilterField(prompt: "Filter accounts…", query: $accountSearchQuery)
                    DashboardDivider()
                }

                if store.accounts.isEmpty {
                    Text("No 2FA accounts configured yet.")
                        .dashboardFont(size: 13)
                        .foregroundStyle(DashboardPalette.muted)
                        .padding(.vertical, Theme.Spacing.xs)
                } else {
                    ForEach(Array(filteredAccounts.enumerated()), id: \.element.id) { index, account in
                        if index > 0 {
                            DashboardDivider()
                        }
                        SettingsRow(
                            title: account.displayTitle,
                            subtitle: accountSubtitle(account)
                        ) {
                            Button {
                                store.toggleFavorite(id: account.id)
                            } label: {
                                Image(systemName: account.isFavorite ? "star.fill" : "star")
                                    .foregroundStyle(account.isFavorite ? DashboardPalette.rausch : DashboardPalette.muted)
                            }
                            .buttonStyle(.plain)
                            .help(account.isFavorite ? "Unpin account" : "Pin account")
                            .frame(width: SettingsListMetrics.iconSize)
                        } trailing: {
                            HStack(spacing: Theme.Spacing.sm) {
                                Text(accountBadge(account))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(DashboardPalette.muted)

                                Button {
                                    editorDraft = TOTPStore.EditorDraft(account: account)
                                    activeSheet = .editor
                                } label: {
                                    Image(systemName: "pencil")
                                        .foregroundStyle(DashboardPalette.ink)
                                }
                                .buttonStyle(.plain)
                                .help("Edit account")

                                Button {
                                    Paster.copyConcealedText(account.otpAuthURI())
                                    statusMessage = String(localized: "Copied otpauth:// URI for \(account.issuer).")
                                } label: {
                                    Image(systemName: "link")
                                        .foregroundStyle(DashboardPalette.ink)
                                }
                                .buttonStyle(.plain)
                                .help("Copy otpauth:// URI")

                                Button(role: .destructive) {
                                    pendingDeleteAccount = account
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(DashboardPalette.errorText)
                                }
                                .buttonStyle(.plain)
                                .help("Delete account")
                            }
                        }
                    }

                    if store.accounts.count > 1 {
                        DashboardDivider()
                        HStack {
                            Spacer()
                            Button("Delete All Accounts…", role: .destructive) {
                                confirmingDeleteAll = true
                            }
                            .buttonStyle(.brandSecondary(compact: true))
                        }
                    }
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .editor:
                TOTPSettingsEditorSheet(
                    store: store,
                    draft: $editorDraft,
                    onSave: { account in
                        store.upsertAccount(account)
                        statusMessage = String(localized: "Saved \(account.displayTitle).")
                        activeSheet = nil
                    },
                    onCancel: { activeSheet = nil }
                )
            case .paste:
                TOTPSettingsPasteSheet(
                    text: $pasteText,
                    onInspect: {
                        store.prepareTextImport(
                            pasteText,
                            sourceTitle: String(localized: "Pasted Import"),
                            openReviewFlow: false
                        )
                        activeSheet = .importReview
                    },
                    onCancel: { activeSheet = nil }
                )
            case .importReview:
                TOTPSettingsImportReviewSheet(
                    store: store,
                    onCommitted: { summary in
                        statusMessage = summary.message
                        activeSheet = nil
                    },
                    onCancel: {
                        store.cancelActiveFlow()
                        activeSheet = nil
                    }
                )
            }
        }
        .confirmationDialog(
            String(localized: "Delete \(pendingDeleteAccount?.displayTitle ?? "account")?"),
            isPresented: Binding(
                get: { pendingDeleteAccount != nil },
                set: { if !$0 { pendingDeleteAccount = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete"), role: .destructive) {
                if let pending = pendingDeleteAccount {
                    store.deleteAccount(id: pending.id)
                    statusMessage = String(localized: "Deleted \(pending.displayTitle).")
                }
                pendingDeleteAccount = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingDeleteAccount = nil
            }
        } message: {
            Text("This permanently removes the 2FA secret from encrypted storage.")
        }
        .confirmationDialog(
            String(localized: "Delete all \(store.accounts.count) TOTP accounts?"),
            isPresented: $confirmingDeleteAll,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete All"), role: .destructive) {
                store.deleteAllAccounts()
                statusMessage = String(localized: "Removed all TOTP accounts.")
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text("This action cannot be undone unless you have a backup.")
        }
    }

    private func scanScreenQRFromSettings() {
        let store = store
        Task { @MainActor in
            guard let payloads = await TOTPQRScanner.captureScreenQRCodes(), !payloads.isEmpty else {
                statusMessage = String(localized: "No QR code detected on screen.")
                return
            }
            store.prepareTextImport(
                payloads.joined(separator: "\n"),
                sourceTitle: String(localized: "Screen QR Capture"),
                openReviewFlow: false
            )
            activeSheet = .importReview
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      let fileData = try? Data(contentsOf: url)
                else { return }
                Task { @MainActor in
                    store.inspectAndPrepareImport(
                        data: fileData,
                        fileName: url.lastPathComponent,
                        sourceTitle: url.lastPathComponent,
                        openReviewFlow: false
                    )
                    activeSheet = .importReview
                }
            }
            return true
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let droppedText: String? = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                guard let droppedText else { return }
                Task { @MainActor in
                    store.prepareTextImport(droppedText, sourceTitle: String(localized: "Dropped Text"), openReviewFlow: false)
                    activeSheet = .importReview
                }
            }
            return true
        }
        return false
    }

    private func accountSubtitle(_ account: TOTPAccount) -> String {
        var parts: [String] = []
        if !account.username.isEmpty { parts.append(account.username) }
        if !account.tags.isEmpty { parts.append(account.tags.joined(separator: ", ")) }
        return parts.isEmpty ? String(localized: "No username") : parts.joined(separator: " · ")
    }

    private func accountBadge(_ account: TOTPAccount) -> String {
        switch account.kind {
        case .hotp: return "HOTP #\(account.counter) · \(account.digits)d"
        case .steam: return "Steam · \(account.period)s"
        case .totp: return "\(account.algorithm.rawValue) · \(account.digits)d · \(account.period)s"
        }
    }
}

// MARK: - Settings Modals

private struct TOTPSettingsEditorSheet: View {
    let store: TOTPStore
    @Binding var draft: TOTPStore.EditorDraft
    let onSave: (TOTPAccount) -> Void
    let onCancel: () -> Void

    @State private var validationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            Text(draft.editingAccountID == nil ? String(localized: "Add 2FA Account") : String(localized: "Edit 2FA Account"))
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                TextField("Secret Key or otpauth:// URI", text: $draft.secretOrURI)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))

                HStack(spacing: Theme.Spacing.md) {
                    TextField("Issuer (e.g. GitHub)", text: $draft.issuer)
                        .textFieldStyle(.roundedBorder)
                    TextField("Username / Email", text: $draft.username)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: Theme.Spacing.md) {
                    Picker("Type", selection: $draft.kind) {
                        ForEach(OTPEncodingKind.allCases, id: \.self) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    Picker("Algorithm", selection: $draft.algorithm) {
                        ForEach(TOTPAlgorithm.allCases, id: \.self) { algo in
                            Text(algo.rawValue).tag(algo)
                        }
                    }
                    .disabled(draft.kind == .steam)
                }

                HStack(spacing: Theme.Spacing.md) {
                    Stepper("Digits: \(draft.kind == .steam ? 5 : draft.digits)", value: $draft.digits, in: 4...10)
                        .disabled(draft.kind == .steam)
                    if draft.kind == .hotp {
                        Stepper("Counter: \(draft.counter)", value: $draft.counter, in: 0...1_000_000)
                    } else {
                        Stepper("Period: \(draft.period)s", value: $draft.period, in: 10...120, step: 15)
                    }
                }

                HStack(spacing: Theme.Spacing.md) {
                    TextField("Tags (comma-separated)", text: $draft.tagsText)
                        .textFieldStyle(.roundedBorder)
                    TextField("Notes", text: $draft.notes)
                        .textFieldStyle(.roundedBorder)
                }

                Toggle("Pin to top", isOn: $draft.isFavorite)
            }

            if let validationError {
                Text(validationError)
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.errorText)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary)
                Button("Save") {
                    switch store.buildAccount(from: draft) {
                    case .success(let acc):
                        onSave(acc)
                    case .failure(let err):
                        validationError = err.message
                    }
                }
                .buttonStyle(.brandInk)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 480)
        .background(DashboardPalette.surfaceCard)
    }
}

private struct TOTPSettingsPasteSheet: View {
    @Binding var text: String
    let onInspect: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            Text("Import 2FA URIs or Backup Text")
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
            Text("Paste otpauth:// links, Google migration links, JSON (Aegis, 2FAS, Bitwarden, Proton, andOTP), or CSV.")
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)

            TextEditor(text: $text)
                .font(.system(size: 11, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(Theme.Spacing.lg)
                .frame(width: 460, height: 190)
                .background(DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
                )

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary)
                Button("Review Import", action: onInspect)
                    .buttonStyle(.brandInk)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.Spacing.xl)
        .background(DashboardPalette.surfaceCard)
    }
}

private struct TOTPSettingsImportReviewSheet: View {
    let store: TOTPStore
    let onCommitted: (TOTPStore.ImportSummary) -> Void
    let onCancel: () -> Void

    @State private var passwordInput: String = ""

    var body: some View {
        let session = store.importSession
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            HStack {
                Text(session?.sourceTitle ?? "Import Review")
                    .dashboardFont(size: 18, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Spacer()
                if let preview = session?.previewResult {
                    DashboardStatusBadge(text: preview.formatLabel, style: .greenSoft)
                }
            }

            if session?.isDecrypting == true {
                HStack(spacing: Theme.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Decrypting and parsing backup…")
                        .dashboardFont(size: 13)
                        .foregroundStyle(DashboardPalette.muted)
                }
                .padding(.vertical, Theme.Spacing.xl)
            } else if session?.needsPassword == true {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    Text("Enter password to unlock \(session?.passwordFormatName ?? "backup"):")
                        .dashboardFont(size: 13)
                        .foregroundStyle(DashboardPalette.ink)
                    HStack(spacing: Theme.Spacing.sm) {
                        SecureField("Backup password", text: $passwordInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                store.unlockCurrentImportWithPassword(passwordInput)
                            }
                        Button("Decrypt") {
                            store.unlockCurrentImportWithPassword(passwordInput)
                        }
                        .buttonStyle(.brandInk)
                    }
                    if let error = session?.errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.errorText)
                    }
                }
            } else if let error = session?.errorMessage {
                Text(error)
                    .dashboardFont(size: 13)
                    .foregroundStyle(DashboardPalette.errorText)
            } else if let preview = session?.previewResult {
                Picker(
                    "Duplicates",
                    selection: Binding(
                        get: { store.importSession?.mergePolicy ?? .skipDuplicates },
                        set: { store.importSession?.mergePolicy = $0 }
                    )
                ) {
                    ForEach(TOTPStore.MergePolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        ForEach(preview.accounts) { acc in
                            HStack {
                                Text(acc.displayTitle)
                                    .dashboardFont(size: 12, weight: .medium)
                                    .foregroundStyle(DashboardPalette.ink)
                                Spacer()
                                Text("\(acc.kind.label) · \(acc.digits)d")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(DashboardPalette.muted)
                            }
                            .padding(.horizontal, Theme.Spacing.sm)
                            .padding(.vertical, Theme.Spacing.xs)
                            .background(DashboardPalette.surfaceSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
                .frame(maxHeight: 210)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.brandSecondary)
                if let preview = session?.previewResult, !preview.accounts.isEmpty {
                    Button("Import \(preview.accounts.count) Account(s)") {
                        if let summary = store.commitImportSession() {
                            onCommitted(summary)
                        }
                    }
                    .buttonStyle(.brandInk)
                }
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 480)
        .background(DashboardPalette.surfaceCard)
    }
}
