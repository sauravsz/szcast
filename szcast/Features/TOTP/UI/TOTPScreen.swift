import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TOTPScreen: PaletteScreen {
    let store: TOTPStore
    let core: AppCore
    let vm: PaletteState

    struct Row: Identifiable {
        enum Kind {
            case account(TOTPAccount)
            case importFile
            case scanQR
            case pasteOrText
            case addManual
        }

        let id: String
        let kind: Kind
        let title: String
        let subtitle: String?
        let symbol: String
    }

    var hidesSearchField: Bool { store.isFormActive }
    var actsWithoutRows: Bool { store.isFormActive }

    var rows: [Row] {
        if store.isFormActive {
            return []
        }

        let query = vm.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if store.accounts.isEmpty {
            return emptyActionRows
        }

        var matched = store.accounts.filter { acc in
            guard !query.isEmpty else { return true }
            return acc.issuer.localizedCaseInsensitiveContains(query)
                || acc.username.localizedCaseInsensitiveContains(query)
                || acc.kind.label.localizedCaseInsensitiveContains(query)
                || acc.tags.contains { $0.localizedCaseInsensitiveContains(query) }
                || (acc.notes?.localizedCaseInsensitiveContains(query) ?? false)
        }

        // Favorites first, then highest useCount, then alphabetical by issuer/username.
        matched.sort { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite && !b.isFavorite }
            if a.useCount != b.useCount { return a.useCount > b.useCount }
            return a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle) == .orderedAscending
        }

        return matched.map { acc in
            Row(
                id: acc.id.uuidString,
                kind: .account(acc),
                title: acc.displayTitle,
                subtitle: rowSubtitle(for: acc),
                symbol: acc.isFavorite ? "star.fill" : "key.fill"
            )
        }
    }

    private var emptyActionRows: [Row] {
        [
            Row(
                id: "empty-scan-qr",
                kind: .scanQR,
                title: String(localized: "Scan QR Code on Screen"),
                subtitle: String(localized: "Capture a standard or Google migration QR code directly on screen."),
                symbol: "qrcode.viewfinder"
            ),
            Row(
                id: "empty-import-file",
                kind: .importFile,
                title: String(localized: "Import 2FA File…"),
                subtitle: String(localized: "Supports JSON, CSV, .2fas, .1pux, .txt, .aes, and encrypted backups."),
                symbol: "arrow.down.doc"
            ),
            Row(
                id: "empty-paste-uri",
                kind: .pasteOrText,
                title: String(localized: "Paste URIs, Text, or Clipboard QR"),
                subtitle: String(localized: "Paste otpauth://, Google migration links, JSON, CSV, or an image."),
                symbol: "doc.on.clipboard"
            ),
            Row(
                id: "empty-add-manual",
                kind: .addManual,
                title: String(localized: "Add 2FA Account Manually"),
                subtitle: String(localized: "Enter a Base32 key for TOTP, HOTP, or Steam Guard."),
                symbol: "plus.circle"
            )
        ]
    }

    var primaryActionTitle: String {
        if let flow = store.activeFlow {
            switch flow {
            case .editor: return String(localized: "Save Account")
            case .pasteOrImportText: return String(localized: "Inspect Import")
            case .importReview:
                return store.importSession?.needsPassword == true
                    ? String(localized: "Unlock Backup")
                    : String(localized: "Import Accounts")
            }
        }
        if store.accounts.isEmpty {
            return String(localized: "Select")
        }
        return String(localized: "Copy Code")
    }

    func hasPrimaryAction(at selection: Int) -> Bool {
        if store.isFormActive { return true }
        return rows.indices.contains(selection)
    }

    func hasActions(at selection: Int) -> Bool {
        !store.isFormActive && (rows.indices.contains(selection) || !store.accounts.isEmpty)
    }

    func actions(at selection: Int) -> PopoverMenuContent? {
        let items = rows
        guard items.indices.contains(selection) else { return globalImportMenu() }
        let row = items[selection]

        guard case .account(let acc) = row.kind else {
            return PopoverMenuContent(
                header: row.title,
                items: [
                    PopoverMenuItem(
                        title: row.title,
                        systemImage: row.symbol,
                        shortcut: "↵"
                    ) {
                        activate(at: selection)
                    }
                ]
            )
        }

        var menuItems: [PopoverMenuItem] = [
            PopoverMenuItem(
                title: String(localized: "Copy Code"),
                systemImage: "doc.on.doc",
                shortcut: "↵"
            ) {
                activate(at: selection)
            },
            PopoverMenuItem(
                title: String(localized: "Paste Code"),
                systemImage: "doc.on.clipboard",
                shortcut: "⌘↵"
            ) {
                _ = secondary(at: selection)
            }
        ]

        if acc.kind == .hotp {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Next HOTP Counter (#\(acc.counter + 1))"),
                    systemImage: "forward.frame",
                    shortcut: "⌘D"
                ) {
                    store.incrementCounter(id: acc.id)
                    let info = TOTPEngine.tokenInfo(for: store.accounts.first { $0.id == acc.id } ?? acc)
                    core.showMessage(
                        String(localized: "\(acc.issuer) advanced to #\(info.counter) (\(info.currentFormatted))"),
                        tone: .success
                    )
                }
            )
        }

        menuItems.append(contentsOf: [
            PopoverMenuItem(
                title: acc.isFavorite ? String(localized: "Unpin Account") : String(localized: "Pin Account"),
                systemImage: acc.isFavorite ? "star.slash" : "star",
                shortcut: "⇧⌘F"
            ) {
                store.toggleFavorite(id: acc.id)
            },
            PopoverMenuItem(
                title: String(localized: "Copy otpauth:// URI"),
                systemImage: "link",
                shortcut: "⇧⌘C"
            ) {
                copyAccountURI(acc)
            },
            PopoverMenuItem(
                title: String(localized: "Edit Account…"),
                systemImage: "pencil",
                shortcut: "⌘E"
            ) {
                store.beginEditAccount(acc)
            },
            PopoverMenuItem(
                title: String(localized: "Delete Account"),
                systemImage: "trash",
                startsSection: true,
                shortcut: "⌘⌫"
            ) {
                confirmAndDelete(acc)
            },
            PopoverMenuItem(
                title: String(localized: "Add Account Manually…"),
                systemImage: "plus.circle",
                startsSection: true,
                shortcut: "⌘N"
            ) {
                store.beginCreateAccount()
            },
            PopoverMenuItem(
                title: String(localized: "Import 2FA File…"),
                systemImage: "arrow.down.doc",
                shortcut: "⌘I"
            ) {
                store.chooseAndImportFile(openReviewFlow: true)
            },
            PopoverMenuItem(
                title: String(localized: "Scan QR Code on Screen"),
                systemImage: "qrcode.viewfinder"
            ) {
                triggerScreenQRScan()
            },
            PopoverMenuItem(
                title: String(localized: "Paste URIs / Export Text…"),
                systemImage: "doc.on.clipboard",
                shortcut: "⇧⌘V"
            ) {
                store.beginPasteImport()
            },
            PopoverMenuItem(
                title: String(localized: "Open TOTP Settings…"),
                systemImage: "gearshape",
                startsSection: true,
                shortcut: "⌥⌘,"
            ) {
                openSettings()
            }
        ])

        return PopoverMenuContent(header: row.title, items: menuItems)
    }

    private func globalImportMenu() -> PopoverMenuContent {
        PopoverMenuContent(
            header: String(localized: "TOTP Actions"),
            items: [
                PopoverMenuItem(title: String(localized: "Add Account Manually…"), systemImage: "plus.circle", shortcut: "⌘N") {
                    store.beginCreateAccount()
                },
                PopoverMenuItem(title: String(localized: "Import 2FA File…"), systemImage: "arrow.down.doc", shortcut: "⌘I") {
                    store.chooseAndImportFile(openReviewFlow: true)
                },
                PopoverMenuItem(title: String(localized: "Scan QR Code on Screen"), systemImage: "qrcode.viewfinder") {
                    triggerScreenQRScan()
                },
                PopoverMenuItem(title: String(localized: "Paste URIs / Export Text…"), systemImage: "doc.on.clipboard") {
                    store.beginPasteImport()
                }
            ]
        )
    }

    func activate(at selection: Int) {
        if let flow = store.activeFlow {
            activateActiveFlow(flow)
            return
        }

        let items = rows
        guard items.indices.contains(selection) else { return }
        let row = items[selection]

        switch row.kind {
        case .scanQR:
            triggerScreenQRScan()
        case .importFile:
            store.chooseAndImportFile(openReviewFlow: true)
        case .pasteOrText:
            if !TOTPQRScanner.decodeQRCodesFromPasteboard().isEmpty {
                store.importFromClipboard(openReviewFlow: true)
            } else {
                store.beginPasteImport(initialText: NSPasteboard.general.string(forType: .string) ?? "")
            }
        case .addManual:
            store.beginCreateAccount()
        case .account(let acc):
            let info = TOTPEngine.tokenInfo(for: acc)
            Paster.copyConcealedText(info.currentCode)
            store.recordUsage(id: acc.id)
            core.paletteCoordinator.hidePalette()
            core.showMessage(
                String(localized: "Copied \(acc.issuer) code (\(info.currentFormatted))"),
                tone: .success
            )
        }
    }

    func secondary(at selection: Int) -> Bool {
        if let flow = store.activeFlow {
            activateActiveFlow(flow)
            return true
        }
        let items = rows
        guard items.indices.contains(selection),
              case .account(let acc) = items[selection].kind
        else { return false }

        let info = TOTPEngine.tokenInfo(for: acc)
        let targetApp = core.paletteCoordinator.targetApp ?? NSWorkspace.shared.frontmostApplication
        store.recordUsage(id: acc.id)
        core.paletteCoordinator.hidePalette()

        Paster.pasteString(info.currentCode, previousApp: targetApp, concealed: true) {
            core.showMessage(
                String(localized: "Pasted \(acc.issuer) code (\(info.currentFormatted))"),
                tone: .success
            )
        }
        return true
    }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        if store.isFormActive {
            return false
        }
        let items = rows
        switch shortcut {
        case .newItem:
            store.beginCreateAccount()
            return true
        case .showDetails:
            store.chooseAndImportFile(openReviewFlow: true)
            return true
        case .pasteFile:
            store.importFromClipboard(openReviewFlow: true)
            return true
        case .settings:
            openSettings()
            return true
        case .edit:
            guard items.indices.contains(selection), case .account(let acc) = items[selection].kind else { return false }
            store.beginEditAccount(acc)
            return true
        case .copyPath:
            guard items.indices.contains(selection), case .account(let acc) = items[selection].kind else { return false }
            copyAccountURI(acc)
            return true
        case .toggleFavorite:
            guard items.indices.contains(selection), case .account(let acc) = items[selection].kind else { return false }
            store.toggleFavorite(id: acc.id)
            return true
        case .duplicate:
            guard items.indices.contains(selection),
                  case .account(let acc) = items[selection].kind,
                  acc.kind == .hotp
            else { return false }
            store.incrementCounter(id: acc.id)
            return true
        case .commandDelete:
            guard items.indices.contains(selection), case .account(let acc) = items[selection].kind else { return false }
            confirmAndDelete(acc)
            return true
        default:
            return false
        }
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        if let flow = store.activeFlow {
            return AnyView(activeFlowView(flow))
        }
        return AnyView(
            TOTPAccountListView(
                rows: rows,
                selection: selection,
                scroll: scroll,
                hasQuery: !vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                onSelect: { activate(at: $0) },
                onImportFile: { store.chooseAndImportFile(openReviewFlow: true) },
                onScanQR: { triggerScreenQRScan() },
                onAddManual: { store.beginCreateAccount() }
            )
        )
    }

    // MARK: - Helper Flows

    @ViewBuilder
    private func activeFlowView(_ flow: TOTPStore.ActivePaletteFlow) -> some View {
        switch flow {
        case .editor:
            TOTPPaletteEditorView(store: store, vm: vm, core: core)
        case .pasteOrImportText:
            TOTPPalettePasteView(store: store, vm: vm)
        case .importReview:
            TOTPPaletteImportReviewView(store: store, vm: vm, core: core)
        }
    }

    private func activateActiveFlow(_ flow: TOTPStore.ActivePaletteFlow) {
        switch flow {
        case .editor:
            guard let draft = store.editorDraft else { return }
            switch store.buildAccount(from: draft) {
            case .success(let acc):
                store.upsertAccount(acc)
                store.cancelActiveFlow()
                core.showMessage(String(localized: "Saved \(acc.issuer)"), tone: .success)
            case .failure(let error):
                core.showMessage(error.message, tone: .danger)
            }
        case .pasteOrImportText:
            if let session = store.importSession, !session.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                store.prepareTextImport(session.rawText, sourceTitle: String(localized: "Pasted Import"), openReviewFlow: true)
            }
        case .importReview:
            if let session = store.importSession, session.needsPassword {
                store.unlockCurrentImportWithPassword(session.passwordInput)
            } else if let summary = store.commitImportSession() {
                core.showMessage(summary.message, tone: .success)
            }
        }
    }

    private func triggerScreenQRScan() {
        let store = store
        let core = core
        core.paletteCoordinator.hidePalette(restoreFocus: false)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard let payloads = await TOTPQRScanner.captureScreenQRCodes() else {
                core.paletteCoordinator.togglePalette(mode: .totp)
                core.showMessage(String(localized: "No QR code detected on screen."), tone: .danger)
                return
            }
            let combined = payloads.joined(separator: "\n")
            store.prepareTextImport(combined, sourceTitle: String(localized: "Screen QR Capture"), openReviewFlow: true)
            core.paletteCoordinator.togglePalette(mode: .totp)
        }
    }

    private func copyAccountURI(_ account: TOTPAccount) {
        Paster.copyConcealedText(account.otpAuthURI())
        core.paletteCoordinator.hidePalette()
        core.showMessage(String(localized: "Copied \(account.issuer) otpauth:// URI"), tone: .success)
    }

    private func confirmAndDelete(_ account: TOTPAccount) {
        Task { @MainActor in
            let ok = await core.confirm(
                title: String(localized: "Delete \(account.displayTitle)?"),
                message: String(localized: "This permanently removes the 2FA secret from encrypted storage."),
                symbol: "trash",
                confirmTitle: String(localized: "Delete"),
                tone: .danger,
                confirmRole: .destructive
            )
            guard ok else { return }
            store.deleteAccount(id: account.id)
            core.showMessage(String(localized: "Deleted \(account.displayTitle)"), tone: .neutral)
        }
    }

    private func openSettings() {
        core.paletteCoordinator.hidePalette()
        core.settingsCoordinator.showSettings(tab: .totp)
    }

    private func rowSubtitle(for account: TOTPAccount) -> String? {
        var parts: [String] = []
        if !account.username.isEmpty { parts.append(account.username) }
        if account.kind != .totp { parts.append(account.kind.label) }
        if !account.tags.isEmpty { parts.append(account.tags.joined(separator: " · ")) }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }
}

// MARK: - List Body with 1s Live Ticker

private struct TOTPAccountListView: View {
    @Environment(\.metrics) private var metrics
    let rows: [TOTPScreen.Row]
    let selection: Int
    let scroll: ScrollIntent
    let hasQuery: Bool
    let onSelect: (Int) -> Void
    let onImportFile: () -> Void
    let onScanQR: () -> Void
    let onAddManual: () -> Void

    var body: some View {
        if rows.isEmpty {
            VStack(spacing: metrics.spacing.md) {
                SymbolImage(name: "key.slash", size: metrics.size.dialogIcon)
                    .foregroundStyle(Theme.Colors.textSecondary)
                Text(String(localized: "No matching TOTP accounts"))
                    .font(metrics.typography.panelTitle)
                    .foregroundStyle(Theme.Colors.textSecondary)
                if hasQuery {
                    Text(String(localized: "Try another query or press ⌘I to import, ⌘N to add manually."))
                        .font(metrics.typography.rowTrailing)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                HStack(spacing: metrics.spacing.sm) {
                    Button(String(localized: "Scan QR"), action: onScanQR)
                        .buttonStyle(.modalAction(.standard, fillsWidth: false))
                    Button(String(localized: "Import File…"), action: onImportFile)
                        .buttonStyle(.modalAction(.standard, fillsWidth: false))
                    Button(String(localized: "Add Manually"), action: onAddManual)
                        .buttonStyle(.modalAction(.standard, fillsWidth: false))
                }
                .padding(.top, metrics.spacing.xs)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(metrics.spacing.xxl)
        } else {
            TimelineView(.periodic(from: Date(), by: 1.0)) { context in
                let selectedID = rows.indices.contains(selection) ? rows[selection].id : nil
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: metrics.spacing.xxs) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                TOTPRowView(
                                    row: row,
                                    timestamp: context.date,
                                    isSelected: index == selection,
                                    onSelect: { onSelect(index) }
                                )
                                .id(row.id)
                                .selectionFrame(index == selection)
                            }
                        }
                        .padding(.horizontal, metrics.spacing.md)
                        .padding(.vertical, metrics.spacing.xs)
                        .hideNativeScrollers()
                        .scrollOriginAnchor()
                    }
                    .edgeDissolve()
                    .thinScrollbar()
                    .scrollFollowsSelection(
                        scroll,
                        row: selectedID,
                        atOrigin: selection == 0,
                        proxy: proxy
                    )
                }
            }
        }
    }
}

private struct TOTPRowView: View {
    @Environment(\.metrics) private var metrics
    let row: TOTPScreen.Row
    let timestamp: Date
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: metrics.spacing.md) {
            iconView

            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                Text(row.title)
                    .font(metrics.typography.rowTitle)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)

                if let sub = row.subtitle {
                    Text(sub)
                        .font(metrics.typography.rowTrailing)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if case .account(let account) = row.kind {
                let info = TOTPEngine.tokenInfo(for: account, timestamp: timestamp)
                tokenView(account: account, info: info)
            }
        }
        .padding(.horizontal, metrics.spacing.md)
        .padding(.vertical, metrics.spacing.sm)
        .background(isSelected ? Theme.Colors.selection : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private var iconView: some View {
        let isAction: Bool = switch row.kind {
        case .account: false
        default: true
        }
        let tint: Color = isAction ? Theme.Colors.accent : Theme.Colors.brand
        return SymbolImage(name: row.symbol, size: 13)
            .foregroundStyle(tint)
            .frame(width: metrics.size.rowIcon, height: metrics.size.rowIcon)
            .background(tint.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: metrics.radius.thumbnail, style: .continuous))
    }

    @ViewBuilder
    private func tokenView(account: TOTPAccount, info: TOTPEngine.TokenInfo) -> some View {
        HStack(spacing: metrics.spacing.sm) {
            Text(info.isCounterBased ? "Next: \(info.nextFormatted)" : "Next: \(info.nextFormatted)")
                .font(.caption2.monospaced())
                .foregroundStyle(Theme.Colors.textTertiary)

            Text(info.currentFormatted)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.Colors.textPrimary)

            if info.isCounterBased {
                Text("#\(info.counter)")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .padding(.horizontal, metrics.spacing.sm)
                    .padding(.vertical, metrics.spacing.xxs)
                    .background(Theme.Colors.controlSurface)
                    .clipShape(Capsule())
            } else {
                let color = urgencyColor(info.timeRemaining)
                HStack(spacing: metrics.spacing.xs) {
                    ZStack {
                        Circle()
                            .stroke(color.opacity(0.22), lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: info.progress)
                            .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 12, height: 12)

                    Text("\(info.timeRemaining)s")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(color)
                }
                .padding(.horizontal, metrics.spacing.sm)
                .padding(.vertical, metrics.spacing.xxs)
                .background(color.opacity(0.18))
                .clipShape(Capsule())
            }
        }
    }

    private func urgencyColor(_ remaining: Int) -> Color {
        if remaining > 10 { return Theme.Colors.success }
        if remaining > 5 { return Theme.Colors.warning }
        return Theme.Colors.destructive
    }
}

// MARK: - Inline Palette Editor View

private struct TOTPPaletteEditorView: View {
    @Environment(\.metrics) private var metrics
    let store: TOTPStore
    let vm: PaletteState
    let core: AppCore

    @State private var draft: TOTPStore.EditorDraft = .blank

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.spacing.md) {
                HStack {
                    Text(
                        draft.editingAccountID == nil
                            ? String(localized: "Add 2FA Account")
                            : String(localized: "Edit 2FA Account")
                    )
                    .font(metrics.typography.panelTitle)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    Spacer()
                    Button(String(localized: "Cancel")) {
                        store.cancelActiveFlow()
                    }
                    .buttonStyle(.modalAction(.cancel, fillsWidth: false))
                    Button(String(localized: "Save")) {
                        save()
                    }
                    .buttonStyle(.modalAction(.primary, fillsWidth: false))
                }

                Divider().overlay(Theme.Colors.separator)

                VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                    fieldRow(String(localized: "Secret or URI")) {
                        TextField(
                            String(localized: "Base32 key or otpauth://totp/..."),
                            text: $draft.secretOrURI
                        )
                        .textFieldStyle(.plain)
                        .font(.system(.body, design: .monospaced))
                        .padding(metrics.spacing.sm)
                        .background(Theme.Colors.controlSurface)
                        .clipShape(RoundedRectangle(cornerRadius: metrics.radius.formField, style: .continuous))
                    }

                    HStack(spacing: metrics.spacing.md) {
                        fieldRow(String(localized: "Issuer")) {
                            TextField(String(localized: "e.g. GitHub"), text: $draft.issuer)
                                .textFieldStyle(.plain)
                                .padding(metrics.spacing.sm)
                                .background(Theme.Colors.controlSurface)
                                .clipShape(RoundedRectangle(cornerRadius: metrics.radius.formField, style: .continuous))
                        }
                        fieldRow(String(localized: "Account / Email")) {
                            TextField(String(localized: "alice@example.com"), text: $draft.username)
                                .textFieldStyle(.plain)
                                .padding(metrics.spacing.sm)
                                .background(Theme.Colors.controlSurface)
                                .clipShape(RoundedRectangle(cornerRadius: metrics.radius.formField, style: .continuous))
                        }
                    }

                    HStack(spacing: metrics.spacing.md) {
                        fieldRow(String(localized: "Type")) {
                            Picker("", selection: $draft.kind) {
                                ForEach(OTPEncodingKind.allCases, id: \.self) { kind in
                                    Text(kind.label).tag(kind)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                        fieldRow(String(localized: "Algorithm")) {
                            Picker("", selection: $draft.algorithm) {
                                ForEach(TOTPAlgorithm.allCases, id: \.self) { algo in
                                    Text(algo.rawValue).tag(algo)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .disabled(draft.kind == .steam)
                        }
                    }

                    HStack(spacing: metrics.spacing.md) {
                        fieldRow(String(localized: "Digits")) {
                            Stepper(
                                "\(draft.kind == .steam ? 5 : draft.digits)",
                                value: $draft.digits,
                                in: 4...10
                            )
                            .disabled(draft.kind == .steam)
                        }
                        if draft.kind == .hotp {
                            fieldRow(String(localized: "Counter")) {
                                Stepper("\(draft.counter)", value: $draft.counter, in: 0...1_000_000)
                            }
                        } else {
                            fieldRow(String(localized: "Period (s)")) {
                                Stepper("\(draft.period)s", value: $draft.period, in: 10...120, step: 15)
                            }
                        }
                        fieldRow(String(localized: "Pin")) {
                            Toggle(String(localized: "Favorite"), isOn: $draft.isFavorite)
                                .toggleStyle(.switch)
                        }
                    }

                    HStack(spacing: metrics.spacing.md) {
                        fieldRow(String(localized: "Tags (comma-separated)")) {
                            TextField(String(localized: "Work, Cloud"), text: $draft.tagsText)
                                .textFieldStyle(.plain)
                                .padding(metrics.spacing.sm)
                                .background(Theme.Colors.controlSurface)
                                .clipShape(RoundedRectangle(cornerRadius: metrics.radius.formField, style: .continuous))
                        }
                        fieldRow(String(localized: "Notes")) {
                            TextField(String(localized: "Optional note"), text: $draft.notes)
                                .textFieldStyle(.plain)
                                .padding(metrics.spacing.sm)
                                .background(Theme.Colors.controlSurface)
                                .clipShape(RoundedRectangle(cornerRadius: metrics.radius.formField, style: .continuous))
                        }
                    }

                    if case .success(let preview) = store.buildAccount(from: draft) {
                        let token = TOTPEngine.tokenInfo(for: preview)
                        HStack {
                            Text(String(localized: "Live preview:"))
                                .font(.caption)
                                .foregroundStyle(Theme.Colors.textSecondary)
                            Text(token.currentFormatted)
                                .font(.system(.headline, design: .monospaced))
                                .foregroundStyle(Theme.Colors.textPrimary)
                        }
                        .padding(.top, metrics.spacing.xs)
                    }
                }
            }
            .padding(metrics.spacing.xxl)
        }
        .edgeDissolve()
        .onAppear {
            draft = store.editorDraft ?? .blank
            vm.noteEditingField(true)
        }
        .onDisappear {
            vm.noteEditingField(false)
        }
        .onChange(of: draft) { _, updated in
            store.editorDraft = updated
        }
    }

    @ViewBuilder
    private func fieldRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: metrics.spacing.xs) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.Colors.textSecondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() {
        switch store.buildAccount(from: draft) {
        case .success(let acc):
            store.upsertAccount(acc)
            store.cancelActiveFlow()
            core.showMessage(String(localized: "Saved \(acc.issuer)"), tone: .success)
        case .failure(let error):
            core.showMessage(error.message, tone: .danger)
        }
    }
}

// MARK: - Inline Palette Paste View

private struct TOTPPalettePasteView: View {
    @Environment(\.metrics) private var metrics
    let store: TOTPStore
    let vm: PaletteState

    @State private var text: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.md) {
            HStack {
                Text(String(localized: "Paste URIs, Links, JSON, or CSV"))
                    .font(metrics.typography.panelTitle)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
                Button(String(localized: "Paste Clipboard")) {
                    text = NSPasteboard.general.string(forType: .string) ?? text
                }
                .buttonStyle(.modalAction(.standard, fillsWidth: false))
                Button(String(localized: "Cancel")) {
                    store.cancelActiveFlow()
                }
                .buttonStyle(.modalAction(.cancel, fillsWidth: false))
                Button(String(localized: "Review Import")) {
                    store.prepareTextImport(text, sourceTitle: String(localized: "Pasted Import"), openReviewFlow: true)
                }
                .buttonStyle(.modalAction(.primary, fillsWidth: false))
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Text(
                String(
                    localized: "Paste otpauth:// links, Google migration URLs, Aegis/2FAS/Bitwarden JSON, CSV, or raw secrets."
                )
            )
            .font(.caption)
            .foregroundStyle(Theme.Colors.textSecondary)

            TextEditor(text: $text)
                .font(.system(size: 11, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(metrics.spacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Colors.controlSurface)
                .clipShape(RoundedRectangle(cornerRadius: metrics.radius.formField, style: .continuous))
        }
        .padding(metrics.spacing.xxl)
        .onAppear {
            text = store.importSession?.rawText ?? ""
            vm.noteEditingField(true)
        }
        .onDisappear {
            vm.noteEditingField(false)
        }
        .onChange(of: text) { _, updated in
            store.importSession?.rawText = updated
        }
    }
}

// MARK: - Inline Palette Password + Import Preview

private struct TOTPPaletteImportReviewView: View {
    @Environment(\.metrics) private var metrics
    let store: TOTPStore
    let vm: PaletteState
    let core: AppCore

    @State private var passwordInput: String = ""

    var body: some View {
        let session = store.importSession
        VStack(alignment: .leading, spacing: metrics.spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session?.sourceTitle ?? String(localized: "Import Review"))
                        .font(metrics.typography.panelTitle)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    if let preview = session?.previewResult {
                        Text(String(localized: "Detected \(preview.formatLabel) · \(preview.accounts.count) account(s)"))
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.textSecondary)
                    } else if session?.needsPassword == true {
                        Text(String(localized: "Encrypted \(session?.passwordFormatName ?? "Backup")"))
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
                Spacer()
                Button(String(localized: "Cancel")) {
                    store.cancelActiveFlow()
                }
                .buttonStyle(.modalAction(.cancel, fillsWidth: false))

                if let preview = session?.previewResult, !preview.accounts.isEmpty {
                    Button(String(localized: "Import \(preview.accounts.count)")) {
                        if let summary = store.commitImportSession() {
                            core.showMessage(summary.message, tone: .success)
                        }
                    }
                    .buttonStyle(.modalAction(.primary, fillsWidth: false))
                }
            }

            Divider().overlay(Theme.Colors.separator)

            if session?.isDecrypting == true {
                HStack(spacing: metrics.spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "Decrypting and parsing 2FA accounts…"))
                        .font(.caption)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session?.needsPassword == true {
                VStack(alignment: .leading, spacing: metrics.spacing.md) {
                    Text(String(localized: "Enter the export password for \(session?.passwordFormatName ?? "this backup"):"))
                        .font(.callout)
                        .foregroundStyle(Theme.Colors.textPrimary)

                    HStack(spacing: metrics.spacing.sm) {
                        SecureField(String(localized: "Backup password"), text: $passwordInput)
                            .textFieldStyle(.plain)
                            .padding(metrics.spacing.sm)
                            .background(Theme.Colors.controlSurface)
                            .clipShape(RoundedRectangle(cornerRadius: metrics.radius.formField, style: .continuous))
                            .onSubmit {
                                store.unlockCurrentImportWithPassword(passwordInput)
                            }

                        Button(String(localized: "Decrypt")) {
                            store.unlockCurrentImportWithPassword(passwordInput)
                        }
                        .buttonStyle(.modalAction(.primary, fillsWidth: false))
                    }

                    if let error = session?.errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.destructive)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let error = session?.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Theme.Colors.destructive)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let preview = session?.previewResult {
                HStack {
                    Text(String(localized: "Duplicate handling"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { store.importSession?.mergePolicy ?? .skipDuplicates },
                            set: { store.importSession?.mergePolicy = $0 }
                        )
                    ) {
                        ForEach(TOTPStore.MergePolicy.allCases) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                }

                ScrollView {
                    LazyVStack(spacing: metrics.spacing.xs) {
                        ForEach(preview.accounts) { acc in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(acc.displayTitle)
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(Theme.Colors.textPrimary)
                                    if !acc.tags.isEmpty {
                                        Text(acc.tags.joined(separator: ", "))
                                            .font(.caption2)
                                            .foregroundStyle(Theme.Colors.textSecondary)
                                    }
                                }
                                Spacer()
                                Text("\(acc.kind.label) · \(acc.digits)d")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(Theme.Colors.textSecondary)
                            }
                            .padding(.horizontal, metrics.spacing.md)
                            .padding(.vertical, metrics.spacing.xs)
                            .background(Theme.Colors.controlSurface.opacity(0.6))
                            .clipShape(RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous))
                        }
                    }
                }
                .edgeDissolve()
            }
        }
        .padding(metrics.spacing.xxl)
        .onAppear {
            vm.noteEditingField(true)
        }
        .onDisappear {
            vm.noteEditingField(false)
        }
    }
}
