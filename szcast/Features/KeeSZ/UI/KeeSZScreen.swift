import AppKit
import SwiftUI

/// 1Password Design System tokens applied strictly to KeeSZ Vault surfaces.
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

    static func strengthColor(_ strength: KdbxPasswordGenerator.Strength) -> Color {
        switch strength {
        case .weak: .red
        case .fair: .orange
        case .strong: amber
        case .veryStrong: .green
        }
    }
}

extension View {
    func vaultInputField() -> some View {
        self
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(VaultPalette.graphiteWell)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(VaultPalette.strongHairline, lineWidth: 1)
            )
    }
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

struct KeeSZScreen: PaletteScreen {
    let service: KeeSZService
    let core: AppCore
    let vm: PaletteState

    struct Row: Identifiable {
        let id: String
        let entry: KeeSZEntry
    }

    var hidesSearchField: Bool {
        service.isFormActive || (service.autofillPicker != nil && service.resumedEntry != nil)
    }

    var actsWithoutRows: Bool {
        service.isFormActive
    }

    var rows: [Row] {
        if let resumed = service.resumedEntry {
            return [Row(id: resumed.id, entry: resumed)]
        }
        return filteredItems.map { Row(id: $0.id, entry: $0) }
    }

    var rowCount: Int {
        if service.isFormActive { return 0 }
        if service.resumedEntry != nil { return 1 }
        return filteredItems.count
    }

    var primaryActionTitle: String {
        if service.isPickingLogin {
            let items = filteredItems
            if items.indices.contains(vm.selection), !service.shouldFill(items[vm.selection]) {
                return String(localized: "Open Account")
            }
            return String(localized: "Autofill Login")
        }
        if service.resumedEntry != nil {
            return String(localized: "Copy Password")
        }
        return String(localized: "Open Account")
    }

    func hasActions(at selection: Int) -> Bool {
        guard service.isConfigured, service.isUnlocked, !service.isFormActive,
              !service.isPickingLogin else { return false }
        return service.resumedEntry != nil || filteredItems.indices.contains(selection)
    }

    func actions(at selection: Int) -> PopoverMenuContent? {
        guard service.isConfigured, service.isUnlocked, !service.isFormActive,
              !service.isPickingLogin else { return nil }
        let entry = Self.activeEntry(service: service, query: vm.query, selection: selection)
        guard let entry else { return nil }

        var menuItems: [PopoverMenuItem] = []
        if let id = entry.uuid, !entry.isInRecycleBin, !service.isSaving, !service.isLoading {
            let modified = entry.lastModificationTime
            if !entry.password.isEmpty, !service.shouldFill(entry),
               let action = core.autofillCoordinator.addSiteAction(for: .keesz, edit: {
                   [weak service] site in
                   service?.editAddingSite(site, id: id, modified: modified)
               }) {
                menuItems.append(action)
            } else if service.resumedEntry != nil,
                      let action = core.autofillCoordinator.addSiteFromBrowserAction(
                        for: .keesz,
                        edit: { [weak service, weak core] site in
                            guard let service, let core else { return }
                            switch service.editAddingBrowserSite(site, id: id, modified: modified) {
                            case .openedEditor:
                                break
                            case .alreadyPresent:
                                core.showMessage(String(localized: "This website is already saved on this login."))
                            case .rejected:
                                core.showMessage(
                                    String(localized: "Could not add the current website to this login."),
                                    tone: .danger)
                            }
                        }) {
                menuItems.append(action)
            }
        }
        if !entry.isInRecycleBin && !entry.password.isEmpty {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Autofill Login"),
                    systemImage: "rectangle.and.pencil.and.ellipsis",
                    shortcut: "⌘F"
                ) {
                    service.requestAutofill(for: entry)
                }
            )
        }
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
            },
        ])
        if !entry.url.isEmpty {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Copy URL"),
                    systemImage: "link"
                ) {
                    service.copyToPasteboard(entry.url, conceal: false)
                    service.onShowMessage?(String(localized: "URL copied"))
                })
        }
        if !entry.notes.isEmpty {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Copy Notes"),
                    systemImage: "note.text"
                ) {
                    service.copyToPasteboard(entry.notes, conceal: false)
                    service.onShowMessage?(String(localized: "Notes copied"))
                })
        }
        menuItems.append(contentsOf: [
            PopoverMenuItem(
                title: String(localized: "Edit Entry"),
                systemImage: "pencil",
                startsSection: true,
                shortcut: "⌘E"
            ) {
                service.beginEditEntry(entry)
            },
            PopoverMenuItem(
                title: entry.isFavorite
                    ? String(localized: "Remove Favorite")
                    : String(localized: "Mark Favorite"),
                systemImage: entry.isFavorite ? "star.slash" : "star"
            ) {
                Task { @MainActor in _ = await service.toggleFavorite(entry: entry) }
            },
            PopoverMenuItem(
                title: String(localized: "Duplicate Entry"),
                systemImage: "doc.on.doc"
            ) {
                Task { @MainActor in _ = await service.duplicateEntry(entry) }
            }
        ])

        if entry.isInRecycleBin {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Restore Entry"),
                    systemImage: "arrow.uturn.backward",
                    startsSection: true
                ) {
                    Task { @MainActor in _ = await service.restoreEntry(entry) }
                }
            )
        }
        menuItems.append(
            PopoverMenuItem(
                title: entry.isInRecycleBin
                    ? String(localized: "Delete Forever")
                    : String(localized: "Move to Recycle Bin"),
                systemImage: "trash",
                startsSection: !entry.isInRecycleBin
            ) {
                Task { @MainActor in _ = await service.recycleOrDeleteEntry(entry) }
            }
        )
        menuItems.append(
            PopoverMenuItem(
                title: String(localized: "New Entry"),
                systemImage: "plus",
                startsSection: true,
                shortcut: "⌘N"
            ) {
                service.beginCreateEntry()
            }
        )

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

    static func filteredEntries(service: KeeSZService, query: String) -> [KeeSZEntry] {
        service.searchResults(query: query)
    }

    static func activeEntry(service: KeeSZService, query: String, selection: Int) -> KeeSZEntry? {
        if let resumed = service.resumedEntry {
            return resumed
        }
        let items = filteredEntries(service: service, query: query)
        guard !items.isEmpty else {
            return service.autofillPicker == nil ? service.selectedEntry : nil
        }
        let clamped = min(max(selection, 0), items.count - 1)
        return items[clamped]
    }

    private var filteredItems: [KeeSZEntry] {
        Self.filteredEntries(service: service, query: vm.query)
    }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        guard service.isConfigured, service.isUnlocked, !service.isFormActive else { return false }
        switch shortcut {
        case .favoriteSlot(let index):
            guard service.isPickingLogin else { return false }
            let items = filteredItems
            guard items.indices.contains(index) else { return false }
            vm.selection = index
            service.activateSuggestion(items[index])
            return true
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
        if service.isFormActive { return }
        if service.isPickingLogin {
            let items = filteredItems
            guard items.indices.contains(selection) else { return }
            service.activateSuggestion(items[selection])
            return
        }
        if let resumed = service.resumedEntry {
            service.handleShortcutCopyPassword(entry: resumed)
            return
        }
        let items = filteredItems
        guard items.indices.contains(selection) else { return }
        let selected = items[selection]
        service.resumedEntry = selected
        service.selectedEntry = selected
        service.recordActivity()
    }

    func secondary(at selection: Int) -> Bool {
        if service.isFormActive || service.autofillPicker != nil { return false }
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
                if service.activeFormMode == .createVault {
                    VaultCreateOverlayView(service: service)
                } else if !service.isConfigured {
                    KeeSZSetupView(service: service)
                } else if !service.isUnlocked {
                    KeeSZUnlockView(service: service, core: core)
                } else if let draft = service.editorDraft {
                    VaultEntryEditorView(draft: draft, service: service)
                } else if let picker = service.autofillPicker, service.isPickingLogin {
                    KeeSZSuggestionList(service: service, picker: picker, entries: filteredItems, vm: vm)
                } else if let resumed = service.resumedEntry {
                    KeeSZEntryDetailView(entry: resumed, service: service)
                } else {
                    KeeSZEntryListView(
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
            await service.ensureUnlockedIfPossible()
        }
        .onDisappear {
            if vm.mode != .keesz { core.autofillCoordinator.closePicker() }
        }
    }
}

private struct KeeSZSuggestionList: View {
    let service: KeeSZService
    let picker: AutofillPicker
    let entries: [KeeSZEntry]
    @Bindable var vm: PaletteState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(VaultPalette.amber)
                    .accessibilityHidden(true)
                if case .matches(let destination) = picker {
                    Text(verbatim: destination.label)
                        .font(.headline)
                        .foregroundStyle(VaultPalette.strongWhite)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(destination.label)
                } else {
                    Text("Autofill Login")
                        .font(.headline)
                        .foregroundStyle(VaultPalette.strongWhite)
                }
                Spacer()
                if AutofillPicker.isSearching(vm.query) {
                    Text("All Logins").font(.subheadline).foregroundStyle(VaultPalette.silver)
                }
            }
            Rectangle().fill(VaultPalette.hairline).frame(height: 1)
            let searching = AutofillPicker.isSearching(vm.query)
            switch picker {
            case .resolving where !searching:
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable where !searching:
                ContentUnavailableView {
                    Label("Couldn’t verify the active site", systemImage: "globe")
                } description: {
                    Text("Open an HTTPS login page and allow Accessibility access for szcast.")
                }
                .foregroundStyle(VaultPalette.silver)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            default:
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("No matching logins", systemImage: "key")
                    } description: {
                        if !searching {
                            Text("Type to search all logins.")
                        } else {
                            Text("Try a different search.")
                        }
                    }
                    .foregroundStyle(VaultPalette.silver)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    matches
                }
            }
        }
        .padding(16)
    }

    private var matches: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        VaultEntryRow(
                            entry: entry,
                            isSelected: vm.selection == index,
                            siteMatch: AutofillPicker.isSearching(vm.query) && service.shouldFill(entry),
                            slot: entries.count > 1 ? FavoriteSlots.digit(at: index) : nil,
                            onSelect: {
                                vm.selection = index
                                service.selectedEntry = entry
                            },
                            onOpen: {
                                vm.selection = index
                                service.activateSuggestion(entry)
                            }
                        )
                        .id(entry.id)
                    }
                }
            }
            .onChange(of: vm.query) { _, _ in
                vm.selection = 0
                if let first = entries.first { proxy.scrollTo(first.id, anchor: .top) }
            }
            .onChange(of: vm.selection) { _, index in
                guard entries.indices.contains(index) else { return }
                proxy.scrollTo(entries[index].id)
            }
        }
    }
}

// MARK: - Create Vault Modal Overlay

private struct VaultCreateOverlayView: View {
    let service: KeeSZService

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    VaultEmblem(size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Create New KeeSZ Vault"))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(VaultPalette.strongWhite)
                        Text(String(localized: "Encrypted natively in KDBX 4 with Argon2id."))
                            .font(.caption)
                            .foregroundStyle(VaultPalette.silver)
                    }
                    Spacer()
                }

                VaultCreateFormView(
                    service: service,
                    showCancelButton: true,
                    onCancel: { service.cancelFormFlow() })
            }
            .padding(20)
            .frame(maxWidth: 490)
            .background(VaultPalette.graphite)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(VaultPalette.hairline, lineWidth: 1)
            )
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Vault Setup Card (Open Existing / Create New)

private struct KeeSZSetupView: View {
    let service: KeeSZService

    enum Mode: Int {
        case openExisting = 0
        case createNew = 1
    }

    @State private var mode: Mode = .openExisting
    @State private var dbPath: String = ""
    @State private var kfPath: String = ""
    @State private var vaultPasswordInput: String = ""
    @State private var saveToKeychain: Bool = true

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VaultEmblem(size: 50)

                VStack(spacing: 4) {
                    Text(String(localized: "KeeSZ Password Manager"))
                        .font(.title3.weight(.semibold))
                        .tracking(-0.3)
                        .foregroundStyle(VaultPalette.strongWhite)
                    Text(
                        String(localized: "Open an existing .kdbx / .kdb vault or create a new encrypted database.")
                    )
                    .font(.caption)
                    .foregroundStyle(VaultPalette.silver)
                    .multilineTextAlignment(.center)
                }

                HStack(spacing: 8) {
                    Button(String(localized: "Open Existing")) {
                        mode = .openExisting
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: mode == .openExisting ? .amber : .secondary))

                    Button(String(localized: "Create New Vault")) {
                        mode = .createNew
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: mode == .createNew ? .amber : .secondary))
                }

                if mode == .openExisting {
                    openExistingForm
                } else {
                    VaultCreateFormView(
                        service: service,
                        showCancelButton: false,
                        onCancel: nil)
                }
            }
            .padding(22)
            .frame(maxWidth: 460)
            .background(VaultPalette.graphite)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(VaultPalette.hairline, lineWidth: 1)
            )
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var openExistingForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("Database path (.kdbx / .kdb)...", text: $dbPath)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(VaultPalette.strongWhite)
                    .vaultInputField()

                Button(String(localized: "Browse…")) {
                    if let url = KeeSZPanels.chooseDatabase() {
                        dbPath = url.path
                    }
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            }

            HStack(spacing: 8) {
                TextField("Keyfile path (optional)...", text: $kfPath)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(VaultPalette.strongWhite)
                    .vaultInputField()

                Button(String(localized: "Keyfile…")) {
                    if let url = KeeSZPanels.chooseKeyfile() {
                        kfPath = url.path
                    }
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            }

            SecureField("Master Password (optional if using keyfile)...", text: $vaultPasswordInput)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(VaultPalette.strongWhite)
                .vaultInputField()

            if let error = service.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Toggle(String(localized: "Save to Keychain for Touch ID"), isOn: $saveToKeychain)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .foregroundStyle(VaultPalette.silver)

                Spacer()

                Button(String(localized: "Unlock Vault")) {
                    let cleanDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanKF = kfPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanDB.isEmpty else { return }
                    service.databasePath = cleanDB
                    service.keyfilePath = cleanKF
                    service.unlockWithSessionPassword(vaultPasswordInput, saveToKeychain: saveToKeychain)
                }
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
                .disabled(
                    dbPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || (vaultPasswordInput.isEmpty
                            && kfPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                )
            }
        }
    }
}

// MARK: - Touch ID & Master Password Unlock

private struct KeeSZUnlockView: View {
    let service: KeeSZService
    let core: AppCore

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
            if service.isLoading {
                VaultStateCard(
                    title: String(localized: "Unlocking KeeSZ database…"),
                    subtitle: databaseName,
                    isLoading: true
                )
            } else {
                unlockCard
            }
            Spacer()
        }
        .padding(20)
        .task(id: service.databasePath) {
            guard service.requiresTouchIDUnlock, !didAttemptAutoTouchID else { return }
            didAttemptAutoTouchID = true
            _ = await service.authenticateWithTouchID()
        }
    }

    private var unlockCard: some View {
        VStack(spacing: 16) {
            if service.requiresTouchIDUnlock && !showPasswordFallback {
                ZStack {
                    Circle().fill(VaultPalette.amber.opacity(0.16))
                    Circle().inset(by: 6).fill(VaultPalette.amber)
                    Image(systemName: "touchid")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(VaultPalette.onAmber)
                }
                .frame(width: 54, height: 54)
                .overlay(Circle().stroke(VaultPalette.amber.opacity(0.45), lineWidth: 1))
            } else {
                VaultEmblem(size: 52)
            }

            VStack(spacing: 6) {
                Text(String(localized: "Unlock KeeSZ Database"))
                    .font(.title3.weight(.semibold))
                    .tracking(-0.3)
                    .foregroundStyle(VaultPalette.strongWhite)

                HStack(spacing: 6) {
                    if !databaseName.isEmpty {
                        Text(databaseName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(VaultPalette.amber)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(VaultPalette.amber.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    if service.hasKeyfile {
                        Label(
                            URL(fileURLWithPath: service.keyfilePath).lastPathComponent,
                            systemImage: "key.horizontal.fill"
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(VaultPalette.silver)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(VaultPalette.graphiteWell)
                        .clipShape(Capsule())
                    }
                }
            }

            if let error = service.errorMessage ?? service.touchIDErrorMessage {
                VStack(spacing: 6) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 8) {
                        Button(String(localized: "Switch Vault…")) {
                            if let url = KeeSZPanels.chooseDatabase() {
                                service.databasePath = url.path
                            }
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))

                        Button(String(localized: "Create New…")) {
                            service.beginCreateVaultFlow()
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))

                        Button(String(localized: "Open Settings")) {
                            core.paletteCoordinator.hidePalette(restoreFocus: false)
                            core.settingsCoordinator.showSettings(tab: .keesz)
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                    }
                }
            }

            if service.requiresTouchIDUnlock && !showPasswordFallback && service.errorMessage == nil {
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
            } else {
                VStack(spacing: 12) {
                    SecureField(
                        service.hasKeyfile
                            ? String(localized: "Master Password (leave blank if keyfile-only)...")
                            : String(localized: "Master Password..."),
                        text: $password
                    )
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
                    .onSubmit { submitUnlock() }

                    if !service.hasStoredPassword && !password.isEmpty {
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

                        Button(String(localized: "Unlock"), action: submitUnlock)
                            .buttonStyle(VaultPillButtonStyle(variant: .primary))
                            .disabled(password.isEmpty && !service.hasKeyfile)
                    }
                }
                .frame(maxWidth: 330)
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
    }

    private func submitUnlock() {
        let shouldSave = !service.hasStoredPassword && saveToKeychain && !password.isEmpty
        service.unlockWithSessionPassword(password, saveToKeychain: shouldSave)
    }
}

// MARK: - Resumed Account Card

private struct KeeSZEntryDetailView: View {
    let entry: KeeSZEntry
    let service: KeeSZService

    @State private var isPasswordRevealed: Bool = false

    private var activeEntry: KeeSZEntry {
        service.entry(withUUID: entry.uuid) ?? service.cachedEntry(for: entry.path) ?? entry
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

                VaultEntryAvatar(
                    title: activeEntry.title, group: activeEntry.group, size: 34, isSelected: true)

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
                    service.beginEditEntry(activeEntry)
                } label: {
                    Label(String(localized: "Edit"), systemImage: "pencil")
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))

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
                VaultInspectorDetailsStack(
                    entry: activeEntry,
                    isLoading: false,
                    isPasswordRevealed: $isPasswordRevealed,
                    service: service
                )
                .padding(16)
            }
        }
    }
}

// MARK: - Split Vault Browser (List + Live Inspector)

private struct KeeSZEntryListView: View {
    let entries: [KeeSZEntry]
    let selection: Int
    let service: KeeSZService
    let core: AppCore
    let onHighlight: (Int) -> Void
    let onOpen: (Int) -> Void

    @State private var newFolderName: String = ""
    @State private var newFolderParentUUID: UUID?

    private var selectedEntry: KeeSZEntry? {
        entries.indices.contains(selection) ? entries[selection] : nil
    }

    private var databaseName: String {
        service.vaultSummary?.databaseName ?? URL(fileURLWithPath: service.databasePath).lastPathComponent
    }

    var body: some View {
        VStack(spacing: 0) {
            vaultHeaderStrip
            if service.activeFormMode == .createGroup {
                Rectangle().fill(VaultPalette.hairline).frame(height: 1)
                inlineCreateFolderBar
            }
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
                        Task { @MainActor in await service.loadEntries() }
                    },
                    onResetPassword: {
                        service.masterPassword = nil
                    },
                    onOpenSettings: {
                        core.paletteCoordinator.hidePalette(restoreFocus: false)
                        core.settingsCoordinator.showSettings(tab: .keesz)
                    }
                )
            } else if entries.isEmpty {
                emptyFilterState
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
        .onChange(of: selectedEntry?.id, initial: true) { _, _ in
            service.selectedEntry = selectedEntry
        }
    }

    private var vaultHeaderStrip: some View {
        HStack(spacing: 8) {
            VaultEmblem(size: 18, iconSize: 9)

            Text(databaseName)
                .font(.caption.weight(.semibold))
                .tracking(-0.2)
                .foregroundStyle(VaultPalette.strongWhite)
                .lineLimit(1)

            folderFilterMenu

            Spacer()

            Text("\(entries.count)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(VaultPalette.silver)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(VaultPalette.graphite)
                .clipShape(Capsule())

            if service.activeFilter == .recycleBin && !entries.isEmpty {
                Button(String(localized: "Empty Bin")) {
                    Task { @MainActor in _ = await service.emptyRecycleBin() }
                }
                .buttonStyle(VaultPillButtonStyle(variant: .amber))
            }

            Button {
                service.beginCreateEntry()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                    Text(String(localized: "New"))
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(VaultPalette.onAmber)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(VaultPalette.amber)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(String(localized: "New Vault Entry (⌘N)"))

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
            .help(String(localized: "Lock Vault (⌘L)"))

            Button {
                core.paletteCoordinator.hidePalette(restoreFocus: false)
                core.settingsCoordinator.showSettings(tab: .keesz)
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

    private var folderFilterMenu: some View {
        Menu {
            Button {
                service.activeFilter = .all
            } label: {
                Label(
                    "\(String(localized: "All Entries")) (\(service.activeEntries.count))",
                    systemImage: "tray.full")
            }

            Button {
                service.activeFilter = .favorites
            } label: {
                Label(
                    "\(String(localized: "Favorites")) (\(service.favoriteEntries.count))",
                    systemImage: "star.fill")
            }

            Button {
                service.activeFilter = .totp
            } label: {
                Label(
                    "\(String(localized: "2FA Codes")) (\(service.totpEntries.count))",
                    systemImage: "number")
            }

            let nonBinGroups = service.groupSummaries.filter { !$0.isRecycleBin }
            if !nonBinGroups.isEmpty {
                Divider()
                ForEach(nonBinGroups) { group in
                    Button {
                        service.activeFilter = .group(group.uuid, group.name)
                    } label: {
                        let indent = String(repeating: "   ", count: group.depth)
                        Text("\(indent)\(group.name) (\(group.entryCount))")
                    }
                }
            }

            Divider()

            Button {
                service.activeFilter = .recycleBin
            } label: {
                Label(
                    "\(String(localized: "Recycle Bin")) (\(service.recycleBinEntries.count))",
                    systemImage: "trash")
            }

            Divider()

            Button {
                newFolderName = ""
                newFolderParentUUID = nil
                service.activeFormMode = .createGroup
            } label: {
                Label(String(localized: "New Folder…"), systemImage: "folder.badge.plus")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: filterIcon)
                    .font(.caption2)
                Text(service.activeFilter.title)
                    .font(.caption2.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(VaultPalette.amber)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(VaultPalette.amber.opacity(0.14))
            .clipShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var filterIcon: String {
        switch service.activeFilter {
        case .all: "tray.full"
        case .favorites: "star.fill"
        case .totp: "number"
        case .group: "folder.fill"
        case .recycleBin: "trash"
        }
    }

    private var inlineCreateFolderBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.badge.plus")
                .foregroundStyle(VaultPalette.amber)

            TextField("New folder name...", text: $newFolderName)
                .textFieldStyle(.plain)
                .font(.caption)
                .foregroundStyle(VaultPalette.strongWhite)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(VaultPalette.charcoal)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onSubmit { submitCreateFolder() }

            Button(String(localized: "Create"), action: submitCreateFolder)
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button(String(localized: "Cancel")) {
                service.cancelFormFlow()
            }
            .buttonStyle(VaultPillButtonStyle(variant: .secondary))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(VaultPalette.graphite)
    }

    private func submitCreateFolder() {
        let name = newFolderName
        Task { @MainActor in
            _ = await service.createGroup(name: name, parentUUID: newFolderParentUUID)
            newFolderName = ""
        }
    }

    private var emptyFilterState: some View {
        VStack(spacing: 14) {
            Spacer()
            VStack(spacing: 12) {
                VaultEmblem(size: 46)
                Text(String(localized: "No Entries Here"))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(VaultPalette.strongWhite)
                Text(
                    service.activeFilter == .recycleBin
                        ? String(localized: "The Recycle Bin is empty.")
                        : String(localized: "Create a new entry or switch folder filters.")
                )
                .font(.caption)
                .foregroundStyle(VaultPalette.silver)
                .multilineTextAlignment(.center)

                HStack(spacing: 8) {
                    if service.activeFilter != .all {
                        Button(String(localized: "Show All Entries")) {
                            service.activeFilter = .all
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                    }
                    if service.activeFilter != .recycleBin {
                        Button(String(localized: "New Entry (⌘N)")) {
                            service.beginCreateEntry()
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .primary))
                    }
                }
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
    let entry: KeeSZEntry
    let isSelected: Bool
    var siteMatch = false
    var slot: Character?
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
                HStack(spacing: 4) {
                    Text(entry.title)
                        .font(.callout.weight(isSelected ? .semibold : .medium))
                        .tracking(-0.2)
                        .foregroundStyle(isSelected ? VaultPalette.strongWhite : VaultPalette.silver)
                        .lineLimit(1)

                    if entry.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(VaultPalette.amber)
                    }
                }

                if let subtitle = subtitleText, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(isSelected ? VaultPalette.amber : VaultPalette.silver.opacity(0.62))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if siteMatch {
                Image(systemName: "checkmark.shield")
                    .foregroundStyle(VaultPalette.amber)
                    .accessibilityLabel("Autofill Login")
                    .help("Autofill Login")
            }
            if entry.totpConfig != nil {
                Text("2FA")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(VaultPalette.amber)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(VaultPalette.amber.opacity(0.14))
                    .clipShape(Capsule())
            }

            if let slot {
                HStack(spacing: 2) {
                    KeyCapChip(text: "⌘", style: .outline)
                    KeyCapChip(text: String(slot), style: .outline)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Command \(String(slot))")
            }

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
    let entry: KeeSZEntry
    let service: KeeSZService
    let onOpenFull: () -> Void

    @State private var isPasswordRevealed: Bool = false

    private var displayedEntry: KeeSZEntry {
        service.entry(withUUID: entry.uuid) ?? service.cachedEntry(for: entry.path) ?? entry
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                inspectorHeader
                actionPillRow
                if displayedEntry.isInRecycleBin {
                    recycleBinBanner
                }
                VaultInspectorDetailsStack(
                    entry: displayedEntry,
                    isLoading: false,
                    isPasswordRevealed: $isPasswordRevealed,
                    service: service
                )
            }
            .padding(16)
        }
        .background(VaultPalette.charcoal)
        .onChange(of: entry.id) { _, _ in
            isPasswordRevealed = false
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

            Button {
                Task { @MainActor in _ = await service.toggleFavorite(entry: displayedEntry) }
            } label: {
                Image(systemName: displayedEntry.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(displayedEntry.isFavorite ? VaultPalette.amber : VaultPalette.silver)
            }
            .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            .help(String(localized: "Toggle Favorite"))

            Button {
                service.beginEditEntry(displayedEntry)
            } label: {
                Label(String(localized: "Edit"), systemImage: "pencil")
            }
            .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            .help(String(localized: "Edit Entry (⌘E)"))

            moreActionsMenu

            Button(action: onOpenFull) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            .help(String(localized: "Open Account"))
        }
    }

    private var moreActionsMenu: some View {
        Menu {
            Button {
                Task { @MainActor in _ = await service.duplicateEntry(displayedEntry) }
            } label: {
                Label(String(localized: "Duplicate Entry"), systemImage: "doc.on.doc")
            }

            let moveTargets = service.groupSummaries.filter { !$0.isRecycleBin }
            if moveTargets.count > 1 {
                Menu(String(localized: "Move to Folder")) {
                    ForEach(moveTargets) { group in
                        Button(group.name) {
                            Task { @MainActor in
                                _ = await service.moveEntry(displayedEntry, toGroupUUID: group.uuid)
                            }
                        }
                        .disabled(group.uuid == displayedEntry.groupUUID)
                    }
                }
            }

            Divider()

            Button(role: .destructive) {
                Task { @MainActor in _ = await service.recycleOrDeleteEntry(displayedEntry) }
            } label: {
                Label(
                    displayedEntry.isInRecycleBin
                        ? String(localized: "Delete Permanently")
                        : String(localized: "Move to Recycle Bin"),
                    systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.callout)
                .foregroundStyle(VaultPalette.silver)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(VaultPalette.graphite)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(VaultPalette.strongHairline, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var actionPillRow: some View {
        HStack(spacing: 8) {
            if !displayedEntry.isInRecycleBin && !displayedEntry.password.isEmpty {
                Button {
                    service.requestAutofill(for: displayedEntry)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.and.pencil.and.ellipsis")
                        Text(String(localized: "Autofill Login"))
                        Text("⌘F")
                            .font(.caption2.weight(.semibold).monospaced())
                            .opacity(0.85)
                    }
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            }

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

            if displayedEntry.totpConfig != nil {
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
            }

            if !displayedEntry.url.isEmpty {
                Button {
                    service.handleShortcutOpenURL(entry: displayedEntry)
                } label: {
                    Image(systemName: "safari")
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                .help(String(localized: "Open URL (⌘U)"))
            }

            Spacer()
        }
    }

    private var recycleBinBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "trash")
                .foregroundStyle(.orange)
            Text(String(localized: "This item is in the Recycle Bin."))
                .font(.caption)
                .foregroundStyle(VaultPalette.silver)
            Spacer()
            Button(String(localized: "Restore")) {
                Task { @MainActor in _ = await service.restoreEntry(displayedEntry) }
            }
            .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            Button(String(localized: "Delete Forever")) {
                Task { @MainActor in _ = await service.recycleOrDeleteEntry(displayedEntry) }
            }
            .buttonStyle(VaultPillButtonStyle(variant: .primary))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

private struct VaultInspectorDetailsStack: View {
    let entry: KeeSZEntry
    let isLoading: Bool
    @Binding var isPasswordRevealed: Bool
    let service: KeeSZService

    @State private var revealedCustomKeys: Set<String> = []
    @State private var showHistory: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VaultFieldCard(
                entry: entry,
                isLoading: isLoading,
                isPasswordRevealed: $isPasswordRevealed,
                service: service
            )

            if !entry.customFields.isEmpty {
                customFieldsSection
            }

            if !entry.attachments.isEmpty {
                attachmentsSection
            }

            if !entry.tags.isEmpty {
                tagsSection
            }

            if entry.historyCount > 0,
               let uuidStr = entry.uuid,
               let uuid = UUID(uuidString: uuidStr),
               let full = service.fullEntry(uuid: uuid),
               !full.history.isEmpty {
                historySection(entryUUID: uuid, history: full.history)
            }
        }
    }

    private var customFieldsSection: some View {
        VStack(spacing: 0) {
            ForEach(Array(entry.customFields.enumerated()), id: \.offset) { idx, field in
                if idx > 0 {
                    Rectangle().fill(VaultPalette.hairline).frame(height: 1)
                }
                let isRevealed = !field.isProtected || revealedCustomKeys.contains(field.key)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.key)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VaultPalette.silver.opacity(0.68))
                        HStack(spacing: 6) {
                            Text(isRevealed ? field.value : String(repeating: "•", count: 12))
                                .font(.callout.monospaced())
                                .foregroundStyle(
                                    field.isProtected ? VaultPalette.amber : VaultPalette.strongWhite)
                                .textSelection(.enabled)
                            if field.isProtected {
                                Button {
                                    if revealedCustomKeys.contains(field.key) {
                                        revealedCustomKeys.remove(field.key)
                                    } else {
                                        revealedCustomKeys.insert(field.key)
                                    }
                                } label: {
                                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                                        .font(.caption2)
                                        .foregroundStyle(VaultPalette.silver)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Spacer()
                    Button(String(localized: "Copy")) {
                        service.copyToPasteboard(field.value, conceal: field.isProtected)
                        service.onShowMessage?(String(localized: "Copied \(field.key)"))
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
        }
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.hairline, lineWidth: 1)
        )
    }

    private var attachmentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Attachments"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(VaultPalette.silver.opacity(0.68))
            ForEach(Array(entry.attachments.enumerated()), id: \.offset) { idx, item in
                HStack(spacing: 8) {
                    Image(systemName: "doc.fill")
                        .font(.caption)
                        .foregroundStyle(VaultPalette.amber)
                    Text(item.filename)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(VaultPalette.strongWhite)
                        .lineLimit(1)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file))
                        .font(.caption2)
                        .foregroundStyle(VaultPalette.silver.opacity(0.65))
                    Spacer()
                    Button(String(localized: "Save…")) {
                        guard let uuidStr = entry.uuid,
                              let uuid = UUID(uuidString: uuidStr),
                              let dest = KeeSZPanels.saveAttachment(defaultName: item.filename) else {
                            return
                        }
                        do {
                            try service.exportAttachment(entryUUID: uuid, index: idx, to: dest)
                        } catch {
                            service.onShowError?(error.localizedDescription)
                        }
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.hairline, lineWidth: 1)
        )
    }

    private var tagsSection: some View {
        HStack(spacing: 6) {
            ForEach(entry.tags, id: \.self) { tag in
                Text("#\(tag)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VaultPalette.silver)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(VaultPalette.graphite)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(VaultPalette.hairline, lineWidth: 1))
            }
            Spacer()
        }
    }

    private func historySection(entryUUID: UUID, history: [KdbxVault.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showHistory.toggle()
            } label: {
                HStack {
                    Label(
                        String(localized: "History (\(history.count))"),
                        systemImage: "clock.arrow.circlepath"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VaultPalette.silver)
                    Spacer()
                    Image(systemName: showHistory ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(VaultPalette.silver.opacity(0.7))
                }
            }
            .buttonStyle(.plain)

            if showHistory {
                ForEach(Array(history.enumerated().reversed()), id: \.offset) { idx, snap in
                    Rectangle().fill(VaultPalette.hairline).frame(height: 1)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                snap.times.lastModificationTime.formatted(
                                    date: .abbreviated, time: .shortened)
                            )
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(VaultPalette.strongWhite)
                            Text(snap.username.isEmpty ? snap.title : snap.username)
                                .font(.caption2)
                                .foregroundStyle(VaultPalette.silver.opacity(0.65))
                        }
                        Spacer()
                        Button(String(localized: "Restore")) {
                            Task { @MainActor in
                                _ = await service.restoreHistoryVersion(
                                    entryUUID: entryUUID, historyIndex: idx)
                            }
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.hairline, lineWidth: 1)
        )
    }
}

private struct VaultFieldCard: View {
    let entry: KeeSZEntry
    let isLoading: Bool
    @Binding var isPasswordRevealed: Bool
    let service: KeeSZService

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
                        Text(isLoading ? "Decrypting…" : "—")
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

                        let strength = KdbxPasswordGenerator.strength(for: entry.password)
                        Text(strength.rawValue)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(VaultPalette.strengthColor(strength))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(VaultPalette.strengthColor(strength).opacity(0.14))
                            .clipShape(Capsule())
                    }
                }
            } trailing: {
                Button {
                    service.handleShortcutCopyPassword(entry: entry)
                } label: {
                    Text(String(localized: "Copy (⌘C)"))
                }
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
                .disabled(entry.password.isEmpty)
            }

            if let totpConfig = entry.totpConfig {
                Rectangle().fill(VaultPalette.hairline).frame(height: 1)
                totpLiveRow(config: totpConfig)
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
                HStack(spacing: 6) {
                    Button(String(localized: "Copy")) {
                        service.copyToPasteboard(entry.url, conceal: false)
                        service.onShowMessage?(String(localized: "URL copied"))
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                    .disabled(entry.url.isEmpty)

                    Button {
                        service.handleShortcutOpenURL(entry: entry)
                    } label: {
                        Text(String(localized: "Open URL (⌘U)"))
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                    .disabled(entry.url.isEmpty)
                }
            }

            if !entry.notes.isEmpty {
                Rectangle().fill(VaultPalette.hairline).frame(height: 1)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Label(String(localized: "Notes"), systemImage: "note.text")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VaultPalette.silver.opacity(0.7))
                        Spacer()
                        Button(String(localized: "Copy")) {
                            service.copyToPasteboard(entry.notes, conceal: false)
                            service.onShowMessage?(String(localized: "Notes copied"))
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                    }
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

    private func totpLiveRow(config: KdbxTotpParser.Config) -> some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let info = KdbxTotpParser.tokenInfo(for: config, at: context.date)
            fieldRow(
                label: String(localized: "One-Time Password (2FA)"),
                icon: "number"
            ) {
                HStack(spacing: 10) {
                    Text(info.currentFormatted)
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(VaultPalette.amber)
                        .textSelection(.enabled)

                    Text("\(info.timeRemaining)s")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(info.timeRemaining <= 5 ? Color.orange : VaultPalette.silver)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(VaultPalette.graphiteWell)
                        .clipShape(Capsule())
                }
            } trailing: {
                Button {
                    service.handleShortcutCopyTOTP(entry: entry)
                } label: {
                    Text(String(localized: "Copy (⌘T)"))
                }
                .buttonStyle(VaultPillButtonStyle(variant: .amber))
            }
        }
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

// MARK: - Vault Loading & Error States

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
