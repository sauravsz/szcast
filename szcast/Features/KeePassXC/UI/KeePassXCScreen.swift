import AppKit
import SwiftUI

/// 1Password Design System tokens applied strictly to KeePassXC Vault surfaces.
enum VaultPalette {
    static let charcoal = Color(red: 0x1D / 255.0, green: 0x1D / 255.0, blue: 0x21 / 255.0)
    static let graphite = Color(red: 0x30 / 255.0, green: 0x31 / 255.0, blue: 0x36 / 255.0)
    static let graphiteWell = Color(red: 0x24 / 255.0, green: 0x25 / 255.0, blue: 0x2A / 255.0)
    static let silver = Color(red: 0xD2 / 255.0, green: 0xD2 / 255.0, blue: 0xD3 / 255.0)
    static let strongWhite = Color.white
    static let amber = Color(red: 0xCB / 255.0, green: 0xB8 / 255.0, blue: 0x8E / 255.0)
    static let onAmber = Color.black
    static let vividBlue = Color(red: 0x14 / 255.0, green: 0x5F / 255.0, blue: 0xE4 / 255.0)
    static let hairline = Color.white.opacity(0.08)
    static let strongHairline = Color.white.opacity(0.14)
    static let blueOutline = vividBlue.opacity(0.72)
}

/// Signature Amber keyhole shield badge inspired by 1Password's visual identity.
struct VaultEmblem: View {
    var size: CGFloat = 34
    var iconSize: CGFloat?

    private var glyphSize: CGFloat {
        iconSize ?? (size * 0.46)
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(VaultPalette.amber.opacity(0.16))
            Circle()
                .inset(by: size * 0.12)
                .fill(VaultPalette.amber)
            Image(systemName: "lock.fill")
                .font(.system(size: glyphSize, weight: .bold))
                .foregroundStyle(VaultPalette.onAmber)
        }
        .frame(width: size, height: size)
        .overlay(
            Circle().stroke(VaultPalette.amber.opacity(0.45), lineWidth: 1)
        )
    }
}

/// Pill-shaped control styling aligned with 1Password's flat capsule controls.
struct VaultPillButtonStyle: ButtonStyle {
    enum Variant {
        case primary
        case amber
        case secondary
    }

    let variant: Variant

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .tracking(-0.2)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(backgroundColor(pressed: configuration.isPressed))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(borderColor, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.85 : 1)
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary: VaultPalette.strongWhite
        case .amber: VaultPalette.onAmber
        case .secondary: VaultPalette.silver
        }
    }

    private func backgroundColor(pressed: Bool) -> Color {
        switch variant {
        case .primary: VaultPalette.vividBlue.opacity(pressed ? 0.85 : 1)
        case .amber: VaultPalette.amber.opacity(pressed ? 0.85 : 1)
        case .secondary: VaultPalette.graphite.opacity(pressed ? 0.75 : 1)
        }
    }

    private var borderColor: Color {
        switch variant {
        case .primary: VaultPalette.vividBlue
        case .amber: VaultPalette.amber
        case .secondary: VaultPalette.strongHairline
        }
    }
}

struct VaultKeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold).monospaced())
            .foregroundStyle(VaultPalette.silver)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(VaultPalette.graphiteWell)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(VaultPalette.hairline, lineWidth: 1))
    }
}

private struct VaultEntryAvatar: View {
    let title: String
    let group: String?
    var size: CGFloat = 30
    var isSelected: Bool = false

    private var metadata: (symbol: String, tint: Color) {
        let lower = "\(title) \(group ?? "")".lowercased()
        if lower.contains("google") || lower.contains("mail") || lower.contains("gmail") {
            return ("envelope.fill", VaultPalette.vividBlue)
        }
        if lower.contains("github") || lower.contains("gitlab") || lower.contains("git") {
            return ("chevron.left.forwardslash.chevron.right", VaultPalette.amber)
        }
        if lower.contains("aws") || lower.contains("cloud") || lower.contains("server") {
            return ("cloud.fill", VaultPalette.vividBlue)
        }
        if lower.contains("bank") || lower.contains("finance") || lower.contains("card") {
            return ("creditcard.fill", VaultPalette.amber)
        }
        if lower.contains("key") || lower.contains("api") || lower.contains("token") || lower.contains("ai") {
            return ("key.fill", VaultPalette.amber)
        }
        if lower.contains("wifi") || lower.contains("network") || lower.contains("ssh") {
            return ("network", VaultPalette.silver)
        }
        return ("lock.shield.fill", VaultPalette.amber)
    }

    var body: some View {
        let meta = metadata
        let corner = size * 0.28
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(isSelected ? meta.tint.opacity(0.20) : VaultPalette.graphite)
            Image(systemName: meta.symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(meta.tint)
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .stroke(isSelected ? VaultPalette.amber.opacity(0.65) : VaultPalette.hairline, lineWidth: 1)
        )
    }
}

struct KeePassXCScreen: PaletteScreen {
    let service: KeePassXCService
    let core: AppCore
    let vm: PaletteState

    struct Row: Identifiable {
        let id: String
        let entry: KeePassXCEntry
    }

    var rows: [Row] {
        if let resumed = service.resumedEntry {
            return [Row(id: resumed.id, entry: resumed)]
        }
        return filteredItems.map { Row(id: $0.id, entry: $0) }
    }

    var rowCount: Int {
        if service.resumedEntry != nil {
            return 1
        }
        return filteredItems.count
    }

    var primaryActionTitle: String {
        if service.resumedEntry != nil {
            return String(localized: "Copy Password")
        }
        return String(localized: "Open Account")
    }

    func hasActions(at selection: Int) -> Bool {
        guard service.isConfigured, service.isUnlocked else { return false }
        return service.resumedEntry != nil || filteredItems.indices.contains(selection)
    }

    func actions(at selection: Int) -> PopoverMenuContent? {
        guard service.isConfigured, service.isUnlocked else { return nil }
        let targetEntry: KeePassXCEntry?
        if let resumed = service.resumedEntry {
            targetEntry = resumed
        } else {
            let items = filteredItems
            targetEntry = items.indices.contains(selection) ? items[selection] : nil
        }
        guard let entry = targetEntry else { return nil }

        var menuItems: [PopoverMenuItem] = []
        if service.resumedEntry == nil {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Open Account"),
                    systemImage: "person.text.rectangle",
                    shortcut: "↵"
                ) {
                    activate(at: selection)
                }
            )
        }
        menuItems.append(contentsOf: [
            PopoverMenuItem(
                title: String(localized: "Copy Password"),
                systemImage: "key",
                startsSection: service.resumedEntry == nil,
                shortcut: "⌘C"
            ) {
                service.handleShortcutCopyPassword(entry: entry)
            },
            PopoverMenuItem(
                title: String(localized: "Copy TOTP"),
                systemImage: "number",
                shortcut: "⌘T"
            ) {
                service.handleShortcutCopyTOTP(entry: entry)
            },
            PopoverMenuItem(
                title: String(localized: "Copy Username"),
                systemImage: "person",
                shortcut: "⌘B"
            ) {
                service.handleShortcutCopyUsername(entry: entry)
            },
            PopoverMenuItem(
                title: String(localized: "Open URL"),
                systemImage: "arrow.up.right.square",
                shortcut: "⌘U"
            ) {
                service.handleShortcutOpenURL(entry: entry)
            }
        ])
        if service.resumedEntry != nil {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Back to List"),
                    systemImage: "chevron.left",
                    startsSection: true,
                    shortcut: "Esc"
                ) {
                    service.clearResumedEntry()
                }
            )
        }
        return PopoverMenuContent(header: entry.title, items: menuItems)
    }

    static func filteredEntries(service: KeePassXCService, query rawQuery: String) -> [KeePassXCEntry] {
        let active = service.entries.filter { !KeePassXCService.isRecycleBinPath($0.path, group: $0.group) }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            return active
        }
        let inMemory = active.filter { entry in
            entry.title.localizedCaseInsensitiveContains(query) ||
            entry.path.localizedCaseInsensitiveContains(query) ||
            (entry.group?.localizedCaseInsensitiveContains(query) ?? false) ||
            entry.username.localizedCaseInsensitiveContains(query)
        }
        if !inMemory.isEmpty {
            return inMemory
        }
        service.filterEntries(query: query)
        return service.filteredEntries
    }

    static func activeEntry(service: KeePassXCService, query: String, selection: Int) -> KeePassXCEntry? {
        if let resumed = service.resumedEntry {
            return resumed
        }
        let items = filteredEntries(service: service, query: query)
        guard !items.isEmpty else { return service.selectedEntry }
        let clamped = min(max(selection, 0), items.count - 1)
        return items[clamped]
    }

    private var filteredItems: [KeePassXCEntry] {
        Self.filteredEntries(service: service, query: vm.query)
    }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        guard service.isConfigured, service.isUnlocked else { return false }
        switch shortcut {
        case .copyFile:
            guard let target = Self.activeEntry(
                service: service, query: vm.query, selection: selection)
            else { return false }
            service.handleShortcutCopyPassword(entry: target)
            return true
        default:
            return false
        }
    }

    func activate(at selection: Int) {
        if let resumed = service.resumedEntry {
            service.handleShortcutCopyPassword(entry: resumed)
            return
        }

        let items = filteredItems
        guard items.indices.contains(selection) else { return }
        let selected = items[selection]
        service.resumedEntry = selected
        service.selectedEntry = selected
        Task { @MainActor in
            _ = try? await service.fetchEntryDetails(entryPath: selected.path)
        }
    }

    func secondary(at selection: Int) -> Bool {
        if let resumed = service.resumedEntry {
            service.handleShortcutCopyUsername(entry: resumed)
            return true
        }
        let items = filteredItems
        guard items.indices.contains(selection) else { return false }
        service.handleShortcutCopyPassword(entry: items[selection])
        return true
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(screenContent(selection: selection))
    }

    @ViewBuilder
    private func screenContent(selection: Int) -> some View {
        ZStack {
            VaultPalette.charcoal
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if !service.isConfigured {
                    KeePassXCSetupView(service: service)
                } else if !service.isUnlocked {
                    KeePassXCUnlockView(service: service)
                } else if let resumed = service.resumedEntry {
                    KeePassXCEntryDetailView(entry: resumed, service: service)
                } else {
                    KeePassXCEntryListView(
                        entries: filteredItems,
                        selection: selection,
                        service: service,
                        core: core,
                        onHighlight: { idx in vm.selection = idx },
                        onOpen: { idx in activate(at: idx) }
                    )
                }
            }
        }
        .task {
            if service.isConfigured && service.isUnlocked && service.entries.isEmpty {
                await service.loadEntries()
            }
        }
    }
}

// MARK: - Setup & Unlock Views

private struct KeePassXCSetupView: View {
    let service: KeePassXCService

    @State private var dbPath: String = ""
    @State private var vaultPasswordInput: String = ""
    @State private var saveToKeychain: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 18) {
                VaultEmblem(size: 54)

                VStack(spacing: 4) {
                    Text(String(localized: "Connect KeeSZ Vault"))
                        .font(.title3.weight(.semibold))
                        .tracking(-0.3)
                        .foregroundStyle(VaultPalette.strongWhite)
                    Text(String(localized: "Select your .kdbx database to enable instant search and autofill."))
                        .font(.callout)
                        .foregroundStyle(VaultPalette.silver)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        TextField("Database path (.kdbx)...", text: $dbPath)
                            .textFieldStyle(.plain)
                            .font(.callout)
                            .foregroundStyle(VaultPalette.strongWhite)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(VaultPalette.graphiteWell)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(VaultPalette.strongHairline, lineWidth: 1)
                            )

                        Button(String(localized: "Browse…")) {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = []
                            panel.allowsMultipleSelection = false
                            panel.canChooseDirectories = false
                            panel.canChooseFiles = true
                            if panel.runModal() == .OK, let url = panel.url {
                                dbPath = url.path
                            }
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                    }

                    SecureField("Master Password...", text: $vaultPasswordInput)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(VaultPalette.strongWhite)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(VaultPalette.graphiteWell)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(VaultPalette.strongHairline, lineWidth: 1)
                        )

                    HStack {
                        Toggle(String(localized: "Save to Keychain for Touch ID"), isOn: $saveToKeychain)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                            .foregroundStyle(VaultPalette.silver)

                        Spacer()

                        Button(String(localized: "Unlock Vault")) {
                            let cleanPath = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !cleanPath.isEmpty else { return }
                            service.databasePath = cleanPath
                            service.unlockWithSessionPassword(vaultPasswordInput, saveToKeychain: saveToKeychain)
                            Task { @MainActor in
                                await service.loadEntries()
                            }
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .primary))
                        .disabled(dbPath.isEmpty || vaultPasswordInput.isEmpty)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 440)
            .background(VaultPalette.graphite)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(VaultPalette.hairline, lineWidth: 1)
            )
            Spacer()
        }
        .padding(20)
    }
}

private struct KeePassXCUnlockView: View {
    let service: KeePassXCService
    @State private var password: String = ""
    @State private var saveToKeychain: Bool = true
    @State private var showPasswordFallback: Bool = false
    @State private var didAttemptAutoTouchID: Bool = false

    private var databaseName: String {
        URL(fileURLWithPath: service.databasePath).lastPathComponent
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 16) {
                if service.requiresTouchIDUnlock && !showPasswordFallback {
                    ZStack {
                        Circle()
                            .fill(VaultPalette.amber.opacity(0.16))
                        Circle()
                            .inset(by: 6)
                            .fill(VaultPalette.amber)
                        Image(systemName: "touchid")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(VaultPalette.onAmber)
                    }
                    .frame(width: 54, height: 54)
                    .overlay(Circle().stroke(VaultPalette.amber.opacity(0.45), lineWidth: 1))
                } else {
                    VaultEmblem(size: 52)
                }

                VStack(spacing: 4) {
                    Text(String(localized: "Unlock KeeSZ Database"))
                        .font(.title3.weight(.semibold))
                        .tracking(-0.3)
                        .foregroundStyle(VaultPalette.strongWhite)

                    if !databaseName.isEmpty {
                        Text(databaseName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(VaultPalette.amber)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(VaultPalette.amber.opacity(0.14))
                            .clipShape(Capsule())
                    }
                }

                if service.requiresTouchIDUnlock && !showPasswordFallback {
                    VStack(spacing: 10) {
                        if let error = service.touchIDErrorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .multilineTextAlignment(.center)
                        }

                        HStack(spacing: 8) {
                            Button {
                                Task { @MainActor in
                                    await service.authenticateWithTouchID()
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "touchid")
                                    Text(
                                        service.isAuthenticatingTouchID
                                            ? String(localized: "Waiting for Touch ID…")
                                            : String(localized: "Unlock with Touch ID")
                                    )
                                }
                            }
                            .buttonStyle(VaultPillButtonStyle(variant: .primary))
                            .disabled(service.isAuthenticatingTouchID)

                            Button(String(localized: "Use Password")) {
                                showPasswordFallback = true
                            }
                            .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        SecureField("Master Password...", text: $password)
                            .textFieldStyle(.plain)
                            .font(.callout)
                            .foregroundStyle(VaultPalette.strongWhite)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(VaultPalette.graphiteWell)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(VaultPalette.blueOutline, lineWidth: 1)
                            )

                        if !service.hasStoredPassword {
                            Toggle(String(localized: "Save to Keychain for Touch ID"), isOn: $saveToKeychain)
                                .toggleStyle(.checkbox)
                                .font(.caption)
                                .foregroundStyle(VaultPalette.silver)
                        }

                        HStack(spacing: 8) {
                            if service.requiresTouchIDUnlock {
                                Button {
                                    showPasswordFallback = false
                                    Task { @MainActor in
                                        await service.authenticateWithTouchID()
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "touchid")
                                        Text(String(localized: "Touch ID"))
                                    }
                                }
                                .buttonStyle(VaultPillButtonStyle(variant: .amber))
                            }

                            Button(String(localized: "Unlock")) {
                                service.unlockWithSessionPassword(
                                    password,
                                    saveToKeychain: !service.hasStoredPassword && saveToKeychain
                                )
                                Task { @MainActor in
                                    await service.loadEntries()
                                }
                            }
                            .buttonStyle(VaultPillButtonStyle(variant: .primary))
                            .disabled(password.isEmpty)
                        }
                    }
                    .frame(maxWidth: 320)
                }
            }
            .padding(24)
            .frame(maxWidth: 400)
            .background(VaultPalette.graphite)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(VaultPalette.hairline, lineWidth: 1)
            )
            Spacer()
        }
        .padding(20)
        .task(id: service.databasePath) {
            guard service.requiresTouchIDUnlock, !didAttemptAutoTouchID else { return }
            didAttemptAutoTouchID = true
            await service.authenticateWithTouchID()
        }
    }
}

// MARK: - Resumed Account Card

private struct KeePassXCEntryDetailView: View {
    let entry: KeePassXCEntry
    let service: KeePassXCService

    @State private var isPasswordRevealed: Bool = false
    @State private var activeEntry: KeePassXCEntry

    init(entry: KeePassXCEntry, service: KeePassXCService) {
        self.entry = entry
        self.service = service
        _activeEntry = State(initialValue: service.cachedEntry(for: entry.path) ?? entry)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    service.clearResumedEntry()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text(String(localized: "Vault"))
                    }
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))

                VaultEntryAvatar(title: activeEntry.title, group: activeEntry.group, size: 34, isSelected: true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(activeEntry.title)
                        .font(.headline.weight(.semibold))
                        .tracking(-0.2)
                        .foregroundStyle(VaultPalette.strongWhite)
                        .lineLimit(1)

                    if let group = activeEntry.group {
                        Text(group)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(VaultPalette.amber)
                    }
                }

                Spacer()

                Button {
                    service.handleShortcutCopyPassword(entry: activeEntry)
                } label: {
                    Label(String(localized: "Copy Password"), systemImage: "key.fill")
                }
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(VaultPalette.graphiteWell)

            Rectangle().fill(VaultPalette.hairline).frame(height: 1)

            ScrollView {
                VaultFieldCard(
                    entry: activeEntry,
                    isLoading: false,
                    isPasswordRevealed: $isPasswordRevealed,
                    service: service
                )
                .padding(16)
            }
        }
        .task(id: entry.path) {
            if let cached = service.cachedEntry(for: entry.path) {
                activeEntry = cached
            }
            if let full = try? await service.fetchEntryDetails(entryPath: entry.path) {
                activeEntry = full
            }
        }
    }
}

// MARK: - Split Vault Browser (List + Live Inspector)

private struct KeePassXCEntryListView: View {
    let entries: [KeePassXCEntry]
    let selection: Int
    let service: KeePassXCService
    let core: AppCore
    let onHighlight: (Int) -> Void
    let onOpen: (Int) -> Void

    private var selectedEntry: KeePassXCEntry? {
        entries.indices.contains(selection) ? entries[selection] : nil
    }

    private var databaseName: String {
        let name = URL(fileURLWithPath: service.databasePath).lastPathComponent
        return name.isEmpty ? "Vault" : name
    }

    var body: some View {
        VStack(spacing: 0) {
            vaultHeaderStrip
            Rectangle().fill(VaultPalette.hairline).frame(height: 1)

            if service.isLoading && entries.isEmpty {
                VaultStateCard(
                    title: String(localized: "Unlocking KeeSZ database…"),
                    subtitle: databaseName,
                    isLoading: true
                )
            } else if let error = service.errorMessage, entries.isEmpty {
                VaultErrorCard(
                    error: error,
                    hasStoredPassword: service.hasStoredPassword,
                    onRetry: {
                        Task { @MainActor in
                            await service.loadEntries()
                        }
                    },
                    onResetPassword: {
                        service.masterPassword = nil
                    },
                    onOpenSettings: {
                        core.paletteCoordinator.hidePalette(restoreFocus: false)
                        core.settingsCoordinator.showSettings(tab: .keepassxc)
                    }
                )
            } else if entries.isEmpty {
                VaultStateCard(
                    title: String(localized: "No KeeSZ entries found"),
                    subtitle: String(localized: "Try a different search term or check database path in Settings."),
                    isLoading: false
                )
            } else {
                HStack(spacing: 0) {
                    entryListColumn
                        .frame(width: 295)

                    Rectangle()
                        .fill(VaultPalette.hairline)
                        .frame(width: 1)

                    if let active = selectedEntry {
                        VaultItemInspector(
                            entry: active,
                            service: service,
                            onOpenFull: { onOpen(selection) }
                        )
                    } else {
                        Spacer()
                    }
                }
            }
        }
        .onChange(of: selectedEntry?.path, initial: true) { _, _ in
            service.selectedEntry = selectedEntry
        }
    }

    private var vaultHeaderStrip: some View {
        HStack(spacing: 8) {
            VaultEmblem(size: 18, iconSize: 9)

            Text(String(localized: "KeeSZ Vault"))
                .font(.caption.weight(.semibold))
                .tracking(-0.2)
                .foregroundStyle(VaultPalette.strongWhite)

            Text(databaseName)
                .font(.caption2.weight(.medium))
                .foregroundStyle(VaultPalette.amber)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(VaultPalette.amber.opacity(0.14))
                .clipShape(Capsule())

            Spacer()

            if !entries.isEmpty {
                Text("\(entries.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(VaultPalette.silver)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(VaultPalette.graphite)
                    .clipShape(Capsule())
            }

            if service.hasStoredPassword && service.isSessionUnlocked {
                Button {
                    service.lockVault()
                } label: {
                    Image(systemName: "lock.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VaultPalette.amber)
                        .frame(width: 22, height: 22)
                        .background(VaultPalette.graphite)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Lock Vault"))
            }

            Button {
                core.paletteCoordinator.hidePalette(restoreFocus: false)
                core.settingsCoordinator.showSettings(tab: .keepassxc)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VaultPalette.silver)
                    .frame(width: 22, height: 22)
                    .background(VaultPalette.graphite)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Open Settings"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(VaultPalette.graphiteWell)
    }

    private var entryListColumn: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        VaultEntryRow(
                            entry: service.cachedEntry(for: entry.path) ?? entry,
                            isSelected: index == selection,
                            onSelect: { onHighlight(index) },
                            onOpen: { onOpen(index) }
                        )
                        .id(entry.id)
                    }
                }
                .padding(8)
            }
            .onChange(of: selection) { _, newValue in
                guard entries.indices.contains(newValue) else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(entries[newValue].id)
                }
            }
        }
    }
}

private struct VaultEntryRow: View {
    let entry: KeePassXCEntry
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    private var subtitleText: String? {
        if !entry.username.isEmpty {
            return entry.username
        }
        return entry.group
    }

    var body: some View {
        HStack(spacing: 10) {
            VaultEntryAvatar(
                title: entry.title,
                group: entry.group,
                size: 30,
                isSelected: isSelected
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .font(.callout.weight(isSelected ? .semibold : .medium))
                    .tracking(-0.2)
                    .foregroundStyle(isSelected ? VaultPalette.strongWhite : VaultPalette.silver)
                    .lineLimit(1)

                if let subtitle = subtitleText, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(isSelected ? VaultPalette.amber : VaultPalette.silver.opacity(0.62))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isSelected {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VaultPalette.silver)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .background(isSelected ? VaultPalette.graphite : Color.clear)
        .overlay(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(VaultPalette.amber)
                    .frame(width: 3, height: 22)
                    .padding(.leading, 2)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? VaultPalette.blueOutline : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onSelect()
            onOpen()
        }
        .onTapGesture {
            onSelect()
        }
    }
}

// MARK: - Live Inspector Pane

private struct VaultItemInspector: View {
    let entry: KeePassXCEntry
    let service: KeePassXCService
    let onOpenFull: () -> Void

    @State private var detailedEntry: KeePassXCEntry?
    @State private var isLoadingDetail: Bool = false
    @State private var isPasswordRevealed: Bool = false

    private var displayedEntry: KeePassXCEntry {
        if let detailedEntry, detailedEntry.path == entry.path {
            return detailedEntry
        }
        return service.cachedEntry(for: entry.path) ?? entry
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                inspectorHeader
                actionPillRow
                VaultFieldCard(
                    entry: displayedEntry,
                    isLoading: isLoadingDetail,
                    isPasswordRevealed: $isPasswordRevealed,
                    service: service
                )
            }
            .padding(16)
        }
        .background(VaultPalette.charcoal)
        .task(id: entry.path) {
            isPasswordRevealed = false
            if let cached = service.cachedEntry(for: entry.path), !cached.password.isEmpty {
                detailedEntry = cached
                isLoadingDetail = false
                return
            }
            detailedEntry = entry
            isLoadingDetail = true
            // Brief debounce so fast arrow scrolling never queues unnecessary CLI calls.
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            if let loaded = try? await service.fetchEntryDetails(entryPath: entry.path) {
                detailedEntry = loaded
            }
            isLoadingDetail = false
        }
    }

    private var inspectorHeader: some View {
        HStack(spacing: 12) {
            VaultEntryAvatar(
                title: displayedEntry.title,
                group: displayedEntry.group,
                size: 40,
                isSelected: true
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(displayedEntry.title)
                    .font(.headline.weight(.semibold))
                    .tracking(-0.3)
                    .foregroundStyle(VaultPalette.strongWhite)
                    .lineLimit(2)

                if let group = displayedEntry.group, !group.isEmpty {
                    Text(group)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VaultPalette.onAmber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(VaultPalette.amber)
                        .clipShape(Capsule())
                }
            }

            Spacer()

            Button(action: onOpenFull) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            .help(String(localized: "Open Account"))
        }
    }

    private var actionPillRow: some View {
        HStack(spacing: 8) {
            Button {
                service.handleShortcutCopyPassword(entry: displayedEntry)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "key.fill")
                    Text(String(localized: "Copy Password"))
                    Text("⌘C")
                        .font(.caption2.weight(.semibold).monospaced())
                        .opacity(0.85)
                }
            }
            .buttonStyle(VaultPillButtonStyle(variant: .primary))

            Button {
                service.handleShortcutCopyTOTP(entry: displayedEntry)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "number")
                    Text(String(localized: "Copy TOTP"))
                    Text("⌘T")
                        .font(.caption2.weight(.semibold).monospaced())
                        .opacity(0.8)
                }
            }
            .buttonStyle(VaultPillButtonStyle(variant: .amber))

            if !displayedEntry.url.isEmpty {
                Button {
                    service.handleShortcutOpenURL(entry: displayedEntry)
                } label: {
                    Image(systemName: "safari")
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                .help(String(localized: "Open URL"))
            }

            Spacer()
        }
    }
}

private struct VaultFieldCard: View {
    let entry: KeePassXCEntry
    let isLoading: Bool
    @Binding var isPasswordRevealed: Bool
    let service: KeePassXCService

    var body: some View {
        VStack(spacing: 0) {
            fieldRow(
                label: String(localized: "Username"),
                icon: "person.fill"
            ) {
                Text(entry.username.isEmpty ? (isLoading ? "Loading…" : "—") : entry.username)
                    .font(.callout)
                    .foregroundStyle(entry.username.isEmpty ? VaultPalette.silver.opacity(0.55) : VaultPalette.strongWhite)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } trailing: {
                Button {
                    service.handleShortcutCopyUsername(entry: entry)
                } label: {
                    Text(String(localized: "Copy (⌘B)"))
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                .disabled(entry.username.isEmpty)
            }

            Rectangle().fill(VaultPalette.hairline).frame(height: 1)

            fieldRow(
                label: String(localized: "Password"),
                icon: "key.fill"
            ) {
                HStack(spacing: 8) {
                    if entry.password.isEmpty {
                        Text(isLoading ? "Decrypting…" : "••••••••••••")
                            .font(.callout.monospaced())
                            .foregroundStyle(VaultPalette.silver.opacity(0.6))
                    } else if isPasswordRevealed {
                        Text(entry.password)
                            .font(.callout.monospaced())
                            .foregroundStyle(VaultPalette.amber)
                            .textSelection(.enabled)
                    } else {
                        Text(String(repeating: "•", count: min(max(entry.password.count, 10), 18)))
                            .font(.callout.monospaced())
                            .foregroundStyle(VaultPalette.strongWhite)
                    }

                    if !entry.password.isEmpty {
                        Button {
                            isPasswordRevealed.toggle()
                        } label: {
                            Image(systemName: isPasswordRevealed ? "eye.slash" : "eye")
                                .font(.caption)
                                .foregroundStyle(VaultPalette.silver)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } trailing: {
                Button {
                    service.handleShortcutCopyPassword(entry: entry)
                } label: {
                    Text(String(localized: "Copy (⌘C)"))
                }
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
            }

            Rectangle().fill(VaultPalette.hairline).frame(height: 1)

            fieldRow(
                label: String(localized: "Website"),
                icon: "globe"
            ) {
                Text(entry.url.isEmpty ? "—" : entry.url)
                    .font(.callout)
                    .foregroundStyle(entry.url.isEmpty ? VaultPalette.silver.opacity(0.55) : VaultPalette.vividBlue)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } trailing: {
                Button {
                    service.handleShortcutOpenURL(entry: entry)
                } label: {
                    Text(String(localized: "Open URL (⌘U)"))
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                .disabled(entry.url.isEmpty)
            }

            if !entry.notes.isEmpty {
                Rectangle().fill(VaultPalette.hairline).frame(height: 1)

                VStack(alignment: .leading, spacing: 4) {
                    Label(String(localized: "Notes"), systemImage: "note.text")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VaultPalette.silver.opacity(0.7))
                    Text(entry.notes)
                        .font(.caption)
                        .foregroundStyle(VaultPalette.silver)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.hairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func fieldRow<Content: View, Trailing: View>(
        label: String,
        icon: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label(label, systemImage: icon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VaultPalette.silver.opacity(0.68))
                content()
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Vault Loading, Error & Empty States

private struct VaultStateCard: View {
    let title: String
    let subtitle: String
    let isLoading: Bool

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            VStack(spacing: 12) {
                if isLoading {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(VaultPalette.amber)
                } else {
                    VaultEmblem(size: 46)
                }
                Text(title)
                    .font(.headline.weight(.semibold))
                    .tracking(-0.2)
                    .foregroundStyle(VaultPalette.strongWhite)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(VaultPalette.silver)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: 380)
            .background(VaultPalette.graphite)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(VaultPalette.hairline, lineWidth: 1)
            )
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct VaultErrorCard: View {
    let error: String
    let hasStoredPassword: Bool
    let onRetry: () -> Void
    let onResetPassword: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            VStack(spacing: 14) {
                VaultEmblem(size: 46)
                VStack(spacing: 4) {
                    Text(String(localized: "Unable to Access KeeSZ Database"))
                        .font(.headline.weight(.semibold))
                        .tracking(-0.2)
                        .foregroundStyle(VaultPalette.strongWhite)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(VaultPalette.silver)
                        .multilineTextAlignment(.center)
                }
                HStack(spacing: 8) {
                    Button(String(localized: "Retry"), action: onRetry)
                        .buttonStyle(VaultPillButtonStyle(variant: .primary))
                    if hasStoredPassword {
                        Button(String(localized: "Re-enter Password"), action: onResetPassword)
                            .buttonStyle(VaultPillButtonStyle(variant: .amber))
                    }
                    Button(String(localized: "Open Settings"), action: onOpenSettings)
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                }
            }
            .padding(24)
            .frame(maxWidth: 440)
            .background(VaultPalette.graphite)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(VaultPalette.hairline, lineWidth: 1)
            )
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
