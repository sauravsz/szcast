import AppKit
import SwiftUI

/// Dark charcoal/graphite Bitwarden vault theme paired with Bitwarden blue (#175DDC) accents.
enum BitwardenPalette {
    static let windowFill = Color(red: 0.082, green: 0.088, blue: 0.100)
    static let surfaceElevated = Color(red: 0.118, green: 0.125, blue: 0.142)
    static let surfaceInput = Color(red: 0.150, green: 0.158, blue: 0.178)
    static let rowSelected = Color(red: 0.090, green: 0.365, blue: 0.863).opacity(0.24)
    static let borderSubtle = Color.white.opacity(0.085)
    static let borderStrong = Color.white.opacity(0.14)
    static let accent = Color(red: 0.090, green: 0.365, blue: 0.863) // #175DDC
    static let accentSoft = Color(red: 0.090, green: 0.365, blue: 0.863).opacity(0.16)
    static let accentMutedText = Color(red: 0.56, green: 0.74, blue: 1.00)
    static let success = Color(red: 0.30, green: 0.78, blue: 0.50)
    static let danger = Color(red: 0.92, green: 0.36, blue: 0.34)
    static let warning = Color(red: 0.95, green: 0.72, blue: 0.25)
    static let textPrimary = Color.white.opacity(0.92)
    static let textSecondary = Color.white.opacity(0.62)
    static let textMuted = Color.white.opacity(0.42)
}

private extension View {
    @ViewBuilder
    func optionalTextSelection(_ enabled: Bool) -> some View {
        if enabled {
            textSelection(.enabled)
        } else {
            textSelection(.disabled)
        }
    }
}

private func bitwardenFont(
    _ metrics: InterfaceMetrics, size: CGFloat, weight: Font.Weight = .regular,
    design: Font.Design = .default
) -> Font {
    let scaled = metrics.scaled(size)
    if design == .default, let family = metrics.typography.fontFamily, !family.isEmpty {
        return .custom(family, size: scaled).weight(weight)
    }
    return .system(size: scaled, weight: weight, design: design)
}

struct BitwardenPillButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case danger
        case subtle
    }

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, kind: kind)
    }

    private struct PillBody: View {
        @Environment(\.metrics) private var metrics
        let configuration: Configuration
        let kind: Kind

        var body: some View {
            let radius = metrics.scaled(7)
            configuration.label
                .font(bitwardenFont(metrics, size: 11.5, weight: .semibold))
                .padding(.horizontal, metrics.spacing.md)
                .padding(.vertical, metrics.scaled(6))
                .foregroundStyle(foreground)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(background.opacity(configuration.isPressed ? 0.78 : 1.0))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }

        private var foreground: Color {
            switch kind {
            case .primary: .white
            case .secondary: BitwardenPalette.textPrimary
            case .danger: BitwardenPalette.danger
            case .subtle: BitwardenPalette.textSecondary
            }
        }

        private var background: Color {
            switch kind {
            case .primary: BitwardenPalette.accent
            case .secondary: BitwardenPalette.surfaceInput
            case .danger: BitwardenPalette.danger.opacity(0.14)
            case .subtle: Color.white.opacity(0.04)
            }
        }

        private var borderColor: Color {
            switch kind {
            case .primary: Color.white.opacity(0.16)
            case .secondary: BitwardenPalette.borderStrong
            case .danger: BitwardenPalette.danger.opacity(0.35)
            case .subtle: BitwardenPalette.borderSubtle
            }
        }
    }
}

/// Bitwarden Vault palette screen supporting login, 2FA, offline unlock, Touch ID, and full CRUD.
@MainActor
struct BitwardenScreen: PaletteScreen {
    @Bindable var service: BitwardenService
    let core: AppCore
    @Bindable var vm: PaletteState

    var rows: [BitwardenItem] {
        guard service.isUnlocked, !service.isFormActive else { return [] }
        if let resumed = service.resumedItem { return [resumed] }
        return service.filteredItems
    }

    var primaryActionTitle: String {
        if service.isPickingLogin {
            if let item = targetItem(at: vm.selection), !service.shouldFill(item) {
                return String(localized: "Open Account")
            }
            return String(localized: "Autofill Login")
        }
        guard let item = targetItem(at: vm.selection) else {
            return String(localized: "Copy Username")
        }
        if item.type == .card { return String(localized: "Copy Card Number") }
        if item.username.isEmpty && !item.notes.isEmpty { return String(localized: "Copy Notes") }
        return String(localized: "Copy Username")
    }

    var hidesSearchField: Bool {
        !service.isUnlocked || service.isFormActive || service.resumedItem != nil
    }

    func hasPrimaryAction(at selection: Int) -> Bool {
        service.isUnlocked && !service.isFormActive && service.pendingReprompt == nil && targetItem(at: selection) != nil
    }

    func hasActions(at selection: Int) -> Bool {
        service.isUnlocked && !service.isFormActive && service.pendingReprompt == nil && !service.isPickingLogin
    }

    func activate(at selection: Int) {
        guard service.pendingReprompt == nil, let item = targetItem(at: selection) else { return }
        if service.isPickingLogin {
            guard service.searchQuery == vm.query else { return }
            service.activateSuggestion(item)
            return
        }
        if item.type == .card, let number = item.card?.number, !number.isEmpty {
            service.copyCardNumber(for: item)
        } else if !item.username.isEmpty {
            service.copyUsername(for: item)
        } else if !item.notes.isEmpty {
            service.copyNotes(for: item)
        }
    }

    func secondary(at selection: Int) -> Bool {
        guard service.autofillPicker == nil, let item = targetItem(at: selection) else { return false }
        if !item.password.isEmpty {
            service.copyPassword(for: item)
            return true
        }
        if let code = item.card?.code, !code.isEmpty {
            service.copyCardCode(for: item)
            return true
        }
        if !item.notes.isEmpty {
            service.copyNotes(for: item)
            return true
        }
        return false
    }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        guard service.isUnlocked, !service.isFormActive, service.pendingReprompt == nil,
              service.isPickingLogin, service.searchQuery == vm.query,
              case .favoriteSlot(let index) = shortcut,
              service.filteredItems.indices.contains(index)
        else { return false }
        vm.selection = index
        service.activateSuggestion(service.filteredItems[index])
        return true
    }

    func move(_ delta: Int, axis: PaletteAxis, from selection: Int) -> Int? {
        guard axis == .vertical, !rows.isEmpty else { return nil }
        let next = max(0, min(rows.count - 1, selection + delta))
        service.selectItem(rows[next])
        return next
    }

    func headerAccessory(
        at selection: Int, focus: FocusState<String?>.Binding
    ) -> PaletteHeaderAccessory? {
        nil
    }

    func actions(at selection: Int) -> PopoverMenuContent? {
        guard hasActions(at: selection) else { return nil }
        let item = targetItem(at: selection)
        var menuItems: [PopoverMenuItem] = []

        if let item {
            if service.canAddSite(to: item),
               let action = core.autofillCoordinator.addSiteAction(
                   for: .bitwarden,
                   edit: { [weak service, id = item.id, revision = item.serverRevision] site in
                       service?.editAddingSite(site, id: id, revision: revision)
                   }
               ) {
                menuItems.append(action)
            }
            if item.type == .login, !item.isInTrash, !item.password.isEmpty {
                menuItems.append(PopoverMenuItem(
                    title: String(localized: "Autofill Login"), systemImage: "rectangle.and.pencil.and.ellipsis",
                    shortcut: "⌘F") { service.requestAutofill(for: item) })
                menuItems.append(PopoverMenuItem(
                    title: String(localized: "Auto-Type Login"), systemImage: "keyboard"
                ) { service.requestAutoType(for: item, pressReturn: false) })
                menuItems.append(PopoverMenuItem(
                    title: String(localized: "Auto-Type & Press Return"), systemImage: "return"
                ) { service.requestAutoType(for: item, pressReturn: true) })
            }
            if item.type == .sshKey, let sshKey = item.sshKey {
                if !sshKey.publicKey.isEmpty {
                    menuItems.append(PopoverMenuItem(
                        title: String(localized: "Copy Public Key"), systemImage: "doc.on.doc"
                    ) { service.copySSHPublicKey(for: item) })
                }
                if !sshKey.keyFingerprint.isEmpty {
                    menuItems.append(PopoverMenuItem(
                        title: String(localized: "Copy Fingerprint"), systemImage: "number"
                    ) { service.copySSHFingerprint(for: item) })
                }
                if !sshKey.privateKey.isEmpty {
                    menuItems.append(PopoverMenuItem(
                        title: String(localized: "Copy Private Key"), systemImage: "key.fill"
                    ) { service.copySSHPrivateKey(for: item) })
                }
            }
            if !item.username.isEmpty {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Copy Username"),
                        systemImage: "person.fill",
                        shortcut: "⌘B"
                    ) { service.copyUsername(for: item) })
            }
            if !item.password.isEmpty {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Copy Password"),
                        systemImage: "key.fill",
                        shortcut: "⌘C"
                    ) { service.copyPassword(for: item) })
            }
            if item.totpConfig != nil {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Copy 2FA Code"),
                        systemImage: "clock.badge.checkmark",
                        shortcut: "⌘T"
                    ) { service.copyTotpCode(for: item) })
            }
            if !item.uris.isEmpty {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Open Website"),
                        systemImage: "globe",
                        shortcut: "⌘U"
                    ) { service.openPrimaryURL(for: item) })
            }
            if !item.isInTrash {
                menuItems.append(
                    PopoverMenuItem(
                        title: String(localized: "Edit Item"),
                        systemImage: "pencil",
                        startsSection: true,
                        shortcut: "⌘E"
                    ) { service.openEditor(for: item) })
            }
        }

        menuItems.append(
            PopoverMenuItem(
                title: String(localized: "New Item"),
                systemImage: "plus",
                startsSection: true,
                shortcut: "⌘N"
            ) { service.beginCreateItem() })
        menuItems.append(
            PopoverMenuItem(
                title: String(localized: "Sync Vault"),
                systemImage: "arrow.triangle.2.circlepath",
                shortcut: "⌘R"
            ) { Task { _ = await service.syncNow() } })
        menuItems.append(
            PopoverMenuItem(
                title: String(localized: "Lock Vault"),
                systemImage: "lock.fill",
                shortcut: "⌘L"
            ) { service.lockVault() })

        if service.resumedItem != nil {
            menuItems.append(
                PopoverMenuItem(
                    title: String(localized: "Back to List"),
                    systemImage: "chevron.left",
                    startsSection: true,
                    shortcut: "Esc"
                ) { service.clearResumedItem() })
        }

        return PopoverMenuContent(header: String(localized: "Bitwarden"), items: menuItems)
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(BitwardenPaletteContainerView(service: service, core: core, vm: vm))
    }

    private func targetItem(at selection: Int) -> BitwardenItem? {
        if let resumed = service.resumedItem { return resumed }
        let items = rows
        guard !items.isEmpty else { return nil }
        if items.indices.contains(selection) { return items[selection] }
        if let sel = service.selectedItem,
           let match = items.first(where: { $0.id == sel.id }) { return match }
        return items.first
    }

    static func activeItem(service: BitwardenService, selection: Int = 0) -> BitwardenItem? {
        if let resumed = service.resumedItem { return resumed }
        let items = service.filteredItems
        guard !items.isEmpty else { return nil }
        if items.indices.contains(selection) { return items[selection] }
        if let sel = service.selectedItem,
           let match = items.first(where: { $0.id == sel.id }) { return match }
        return items.first
    }
}

private struct BitwardenPaletteContainerView: View {
    @Bindable var service: BitwardenService
    let core: AppCore
    @Bindable var vm: PaletteState

    private var hidesSearchField: Bool {
        !service.isUnlocked || service.isFormActive || service.resumedItem != nil
    }

    var body: some View {
        ZStack {
            if service.isUnlocked && service.isPickingLogin && !service.isFormActive {
                Theme.Colors.panelOpaqueBackground
            } else {
                BitwardenPalette.windowFill.ignoresSafeArea()
            }
            contentView
            if service.pendingReprompt != nil {
                BitwardenRepromptOverlay(service: service)
            }
        }
        .foregroundStyle(BitwardenPalette.textPrimary)
        .onAppear {
            service.handlePaletteOpen()
            if !hidesSearchField, service.searchQuery != vm.query {
                service.searchQuery = vm.query
            }
        }
        .onDisappear {
            if vm.mode != .bitwarden { core.autofillCoordinator.closePicker() }
        }
        .onChange(of: vm.query) { _, next in
            guard !hidesSearchField else { return }
            if service.searchQuery != next {
                service.searchQuery = next
            }
        }
        .onChange(of: service.searchQuery) { _, next in
            if !hidesSearchField, vm.query != next {
                vm.query = next
            }
        }
        .onChange(of: hidesSearchField) { _, hidden in
            if !hidden, vm.query != service.searchQuery {
                vm.query = service.searchQuery
            }
        }
    }

    @ViewBuilder
    private var contentView: some View {
        if service.isUnlocked {
            unlockedContent
        } else {
            BitwardenUnlockView(service: service, core: core)
        }
    }

    @ViewBuilder
    private var unlockedContent: some View {
        switch service.activeFormMode {
        case .createFolder:
            BitwardenNewFolderView(service: service)
        case .createItem, .editItem:
            BitwardenItemEditorView(service: service)
        case .none:
            if let picker = service.autofillPicker, service.isPickingLogin {
                BitwardenSuggestionList(service: service, picker: picker, vm: vm)
            } else if let resumed = service.resumedItem {
                BitwardenResumedCard(
                    item: resumed,
                    service: service,
                    onShowAll: { service.clearResumedItem() })
            } else {
                BitwardenSplitVaultView(service: service, vm: vm)
            }
        }
    }
}

// MARK: - Unlock & Sign-In View

private struct BitwardenUnlockView: View {
    @Environment(\.metrics) private var metrics
    @Bindable var service: BitwardenService
    let core: AppCore

    var body: some View {
        ScrollView {
            VStack(spacing: metrics.scaled(14)) {
                headerBanner
                BitwardenSignInView(service: service, core: core, presentation: .palette)
            }
            .padding(metrics.scaled(20))
            .frame(maxWidth: metrics.scaled(460))
            .frame(maxWidth: .infinity)
        }
    }

    private var headerBanner: some View {
        HStack(spacing: metrics.spacing.md) {
            ZStack {
                let iconSize = metrics.scaled(42)
                let radius = metrics.scaled(11)
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(BitwardenPalette.accentSoft)
                    .frame(width: iconSize, height: iconSize)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(BitwardenPalette.accent.opacity(0.4), lineWidth: 1)
                    )
                Image(systemName: "shield.lefthalf.filled")
                    .font(bitwardenFont(metrics, size: 19, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
            }
            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                Text(String(localized: "Bitwarden Vault"))
                    .font(bitwardenFont(metrics, size: 16, weight: .semibold))
                Text(subtitleText)
                    .font(bitwardenFont(metrics, size: 11.5))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if service.hasCachedOfflineVault {
                Text(String(localized: "Offline Ready"))
                    .font(bitwardenFont(metrics, size: 10, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.success)
                    .padding(.horizontal, metrics.spacing.sm)
                    .padding(.vertical, metrics.scaled(3))
                    .background(Capsule().fill(BitwardenPalette.success.opacity(0.14)))
            }
        }
    }

    private var subtitleText: String {
        let trimmedEmail = service.email.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEmail.isEmpty {
            return "\(trimmedEmail) · \(service.activeServerLabel)"
        }
        return String(localized: "Connect to Bitwarden or self-hosted Vaultwarden.")
    }
}

// MARK: - Split Vault View

private struct BitwardenSplitVaultView: View {
    @Environment(\.metrics) private var metrics
    @Bindable var service: BitwardenService
    @Bindable var vm: PaletteState

    var body: some View {
        VStack(spacing: 0) {
            topActionBar
            if service.needsRefresh {
                syncWarningBanner
            }
            Divider().overlay(BitwardenPalette.borderSubtle)
            VaultColumns(divider: BitwardenPalette.borderSubtle) {
                sidebarColumn
            } list: {
                itemListColumn
            } inspector: {
                inspectorColumn
            }
        }
    }

    private var topActionBar: some View {
        HStack(spacing: metrics.spacing.sm) {
            Label {
                Text(service.activeFilter.title)
                    .font(bitwardenFont(metrics, size: 12, weight: .semibold))
            } icon: {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(BitwardenPalette.accentMutedText)
            }

            if service.isOfflineSession || service.needsRefresh {
                Text(service.isOfflineSession ? String(localized: "Offline · Read only") : String(localized: "Sync required"))
                    .font(bitwardenFont(metrics, size: 9.5, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.warning)
                    .padding(.horizontal, metrics.scaled(6))
                    .padding(.vertical, metrics.spacing.xxs)
                    .background(Capsule().fill(BitwardenPalette.warning.opacity(0.16)))
            }

            Spacer(minLength: 0)
            Menu {
                Picker("Sort by", selection: $service.order) {
                    ForEach(BitwardenOrder.allCases, id: \.self) { order in
                        Text(order.title).tag(order)
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            .fixedSize()
            .accessibilityLabel(String(localized: "Sort items"))
            .tooltip(String(localized: "Sort items"), edge: .bottom)

            Button {
                Task { _ = await service.syncNow() }
            } label: {
                if service.isSyncing {
                    HStack(spacing: metrics.spacing.xs) {
                        ProgressView().controlSize(.mini)
                        Text(String(localized: "Syncing…"))
                    }
                } else {
                    Label(String(localized: "Sync"), systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            .disabled(service.isSyncing || service.isSaving)
            .tooltip(String(localized: "Sync Vault (⌘R)"), edge: .bottom)

            Button {
                service.beginCreateItem()
            } label: {
                Label(String(localized: "New Item"), systemImage: "plus")
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            .disabled(!service.canWrite)
            .tooltip(String(localized: "New Item (⌘N)"), edge: .bottom)

            Button {
                service.lockVault()
            } label: {
                Label(String(localized: "Lock"), systemImage: "lock.fill")
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
        }
        .padding(.horizontal, metrics.spacing.md)
        .padding(.vertical, metrics.scaled(7))
        .background(BitwardenPalette.surfaceElevated.opacity(0.6))
    }

    private var syncWarningBanner: some View {
        HStack(spacing: metrics.spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(bitwardenFont(metrics, size: 11))
                .foregroundStyle(BitwardenPalette.warning)
            Text(service.errorMessage ?? String(localized: "Sync failed. Editing is paused until the vault syncs."))
                .font(bitwardenFont(metrics, size: 11))
                .foregroundStyle(BitwardenPalette.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(String(localized: "Retry")) {
                Task { _ = await service.syncNow() }
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            .disabled(service.isSyncing || service.isSaving)
        }
        .padding(.horizontal, metrics.spacing.md)
        .padding(.vertical, metrics.scaled(6))
        .background(BitwardenPalette.warning.opacity(0.1))
    }

    private var sidebarColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                filterRow(.all, icon: "tray.full.fill", count: service.activeItemsCount)
                filterRow(.favorites, icon: "star.fill", count: service.favoritesCount)
                filterRow(.totp, icon: "clock.badge.checkmark", count: service.totpItemsCount)

                sectionLabel(String(localized: "Types"))
                filterRow(.logins, icon: "key.fill", count: countType(.login))
                filterRow(.notes, icon: "note.text", count: countType(.secureNote))
                filterRow(.cards, icon: "creditcard.fill", count: countType(.card))
                filterRow(.identities, icon: "person.text.rectangle.fill", count: countType(.identity))
                filterRow(.sshKeys, icon: "terminal.fill", count: countType(.sshKey))

                HStack {
                    sectionLabel(String(localized: "Folders"))
                    Spacer(minLength: 0)
                    Button {
                        service.beginCreateFolder()
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(bitwardenFont(metrics, size: 11))
                            .foregroundStyle(BitwardenPalette.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!service.canWrite)
                    .accessibilityLabel(String(localized: "Create Folder"))
                    .tooltip(String(localized: "Create Folder"))
                }

                ForEach(service.folders) { folder in
                    filterRow(
                        .folder(folder.id, folder.name),
                        icon: "folder.fill",
                        count: service.folderItemCount(folder.id))
                    .contextMenu {
                        Button("Rename Folder…") { service.beginCreateFolder(renaming: folder) }
                            .disabled(!service.canWrite)
                        Button("Delete Folder…", role: .destructive) {
                            Task { await service.deleteFolder(folder) }
                        }
                        .disabled(!service.canWrite)
                    }
                }

                if !service.organizationNames.isEmpty {
                    sectionLabel(String(localized: "Organizations"))
                    ForEach(service.organizationNames.keys.sorted(), id: \.self) { id in
                        filterRow(.organization(id, service.organizationNames[id] ?? id), icon: "building.2",
                                  count: service.items.filter { !$0.isInTrash && $0.organizationId == id }.count)
                    }
                }
                if !service.collections.isEmpty {
                    sectionLabel(String(localized: "Collections"))
                    ForEach(service.collections) { collection in
                        filterRow(.collection(collection.id, collection.name), icon: "square.stack",
                                  count: service.items.filter { !$0.isInTrash && $0.collectionIds.contains(collection.id) }.count)
                    }
                }

                Divider()
                    .overlay(BitwardenPalette.borderSubtle)
                    .padding(.vertical, metrics.scaled(6))

                filterRow(.trash, icon: "trash.fill", count: service.trashedItemsCount)
            }
            .padding(metrics.spacing.sm)
        }
    }

    private func countType(_ type: BitwardenItem.ItemType) -> Int {
        service.items.filter { !$0.isInTrash && $0.type == type }.count
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(bitwardenFont(metrics, size: 9.5, weight: .semibold))
            .foregroundStyle(BitwardenPalette.textMuted)
            .padding(.horizontal, metrics.spacing.sm)
            .padding(.top, metrics.scaled(10))
            .padding(.bottom, metrics.scaled(3))
    }

    @ViewBuilder
    private func itemRow(_ item: BitwardenItem) -> some View {
        let isSelected = service.selectedItem?.id == item.id
        let selectAction = {
            service.selectItem(item)
            if let idx = service.filteredItems.firstIndex(where: { $0.id == item.id }) {
                vm.selection = idx
            }
        }
        BitwardenListRow(item: item, isSelected: isSelected)
            .id(item.id)
            .contentShape(Rectangle())
            .onTapGesture(perform: selectAction)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, selectAction)
    }

    private func filterRow(_ filter: BitwardenFilter, icon: String, count: Int) -> some View {
        VaultFilterRow(
            name: filter.title, symbol: icon, count: count, selected: service.activeFilter == filter,
            highlight: BitwardenPalette.rowSelected
        ) { service.setFilter(filter) }
    }

    private var itemListColumn: some View {
        Group {
            if service.filteredItems.isEmpty {
                VaultEmptyState(symbol: "magnifyingglass", title: "No matching items")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: metrics.spacing.xxs) {
                            ForEach(service.filteredItems) { item in
                                itemRow(item)
                            }
                        }
                        .padding(metrics.scaled(6))
                    }
                    .onChange(of: service.selectedItem?.id, initial: true) { _, id in
                        if let id {
                            if let idx = service.filteredItems.firstIndex(where: { $0.id == id }),
                               vm.selection != idx {
                                vm.selection = idx
                            }
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: service.filteredItems.map(\.id)) { _, ids in
                        guard let id = service.selectedItem?.id,
                              let idx = ids.firstIndex(of: id),
                              vm.selection != idx
                        else { return }
                        vm.selection = idx
                    }
                    .onChange(of: vm.selection) { _, next in
                        let liveItems = service.filteredItems
                        guard liveItems.indices.contains(next) else { return }
                        let item = liveItems[next]
                        if service.selectedItem?.id != item.id {
                            service.selectItem(item)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var inspectorColumn: some View {
        if let item = service.selectedItem {
            BitwardenInspectorView(item: item, service: service)
        } else {
            VaultEmptyState(symbol: "shield.lefthalf.filled", title: "Select an item to view details")
        }
    }
}

private struct BitwardenSuggestionList: View {
    @Environment(\.metrics) private var metrics
    let service: BitwardenService
    let picker: AutofillPicker
    let vm: PaletteState

    private struct Cursor: Equatable {
        let query: String
        let picker: AutofillPicker
        let id: String?
    }

    var body: some View {
        let searching = AutofillPicker.isSearching(service.searchQuery)
        VStack(spacing: 0) {
            HStack(spacing: metrics.spacing.sm) {
                Image(systemName: picker.destination == nil ? "globe" : "lock.shield")
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .accessibilityHidden(true)
                if let destination = picker.destination {
                    Text(verbatim: destination.label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(0)
                        .tooltip(destination.label, edge: .bottom)
                } else {
                    Text("Autofill Login")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: metrics.spacing.sm)
                if searching {
                    Text("All Logins")
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
            }
            .font(metrics.typography.bar)
            .padding(.horizontal, metrics.spacing.md)
            .frame(minHeight: metrics.scaled(36))

            Group {
                if !searching && picker == .resolving {
                    DetectionProgress()
                } else if !searching && picker == .unavailable {
                    notice(
                        "globe", title: Text("Couldn’t verify the active site"),
                        detail: Text("Open an HTTPS login page and allow Accessibility access for szcast."))
                } else if service.filteredItems.isEmpty {
                    notice(
                        "key", title: Text("No matching logins"),
                        detail: searching ? Text("Try a different search.") : Text("Type to search all logins."))
                } else {
                    matches(searching: searching)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(Theme.Colors.textPrimary)
        .padding(.horizontal, metrics.spacing.md)
    }

    private struct DetectionProgress: View {
        @State private var delayed = false

        var body: some View {
            Color.clear.overlay {
                if delayed { ProgressView().controlSize(.small).accessibilityLabel("Autofill Login") }
            }
            .task {
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                delayed = true
            }
        }
    }

    private func notice(_ icon: String, title: Text, detail: Text) -> some View {
        VStack(spacing: metrics.spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: metrics.scaled(17)))
                .accessibilityHidden(true)
            title.font(metrics.typography.rowTitle.weight(.medium))
            detail.font(metrics.typography.rowTrailing).foregroundStyle(Theme.Colors.textSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, metrics.spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func matches(searching: Bool) -> some View {
        let items = service.filteredItems
        let cursor = Cursor(query: service.searchQuery, picker: picker, id: service.selectedItem?.id)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: metrics.spacing.xxs) {
                    ForEach(items.enumerated(), id: \.element.id) { index, item in
                        Button {
                            guard cursor.query == vm.query, service.searchQuery == vm.query,
                                  picker == service.autofillPicker else { return }
                            service.activateSuggestion(item)
                        } label: {
                            BitwardenSuggestionRow(
                                item: item, selected: cursor.id == item.id,
                                siteMatch: searching && service.shouldFill(item),
                                slot: items.count > 1 ? FavoriteSlots.digit(at: index) : nil)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .accessibilityAddTraits(cursor.id == item.id ? .isSelected : [])
                    }
                }
            }
            .onChange(of: cursor, initial: true) { old, next in
                guard let id = next.id else { return }
                if !items.indices.contains(vm.selection) || items[vm.selection].id != id {
                    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                    vm.selection = index
                }
                proxy.scrollTo(id, anchor: old.query == next.query ? nil : .top)
            }
            .onChange(of: vm.selection) { _, next in
                let liveItems = service.filteredItems
                guard liveItems.indices.contains(next) else { return }
                let item = liveItems[next]
                if service.selectedItem?.id != item.id {
                    service.selectItem(item)
                }
            }
        }
    }
}

private struct BitwardenSuggestionRow: View {
    @Environment(\.metrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let item: BitwardenItem
    let selected: Bool
    let siteMatch: Bool
    let slot: Character?

    var body: some View {
        HStack(spacing: metrics.spacing.md) {
            Image(systemName: item.type.symbolName)
                .foregroundStyle(selected ? Theme.Colors.accent : Theme.Colors.textSecondary)
                .frame(width: metrics.size.rowIcon)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                HStack(spacing: metrics.spacing.xs) {
                    Text(verbatim: item.name).font(metrics.typography.rowTitle.weight(.medium))
                    if item.hasPasskey {
                        Image(systemName: "person.badge.key").accessibilityLabel(String(localized: "Has a passkey"))
                            .tooltip(String(localized: "Passkey stored in Bitwarden. Use Bitwarden to sign in."))
                    }
                    if item.favorite {
                        Image(systemName: "star.fill")
                            .foregroundStyle(Theme.Colors.warning)
                            .accessibilityLabel(String(localized: "Favorite"))
                    }
                    if item.reprompt {
                        Image(systemName: "lock.shield")
                            .accessibilityLabel(String(localized: "Master password reprompt"))
                    }
                }
                Text(verbatim: item.subtitle)
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if siteMatch {
                Image(systemName: "checkmark.shield").foregroundStyle(Theme.Colors.accent)
                    .accessibilityLabel(String(localized: "Autofill Login"))
                    .tooltip(String(localized: "Autofill Login"))
            }
            if item.totpConfig != nil {
                Image(systemName: "clock.badge.checkmark")
                    .accessibilityLabel(String(localized: "Has authenticator code"))
            }
            if let slot {
                HStack(spacing: metrics.spacing.xxs) {
                    KeyCapChip(text: "⌘", style: .outline)
                    KeyCapChip(text: String(slot), style: .outline)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Command \(String(slot))")
            }
        }
        .font(metrics.typography.bar)
        .padding(.horizontal, metrics.spacing.md)
        .frame(minHeight: metrics.scaled(50))
        .background {
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(selected ? Theme.Colors.selection : hovered ? Theme.Colors.rowHover : Color.clear)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: hovered)
        }
        .contentShape(Rectangle())
        .armedHover($hovered)
    }
}

private struct BitwardenListRow: View {
    @Environment(\.metrics) private var metrics
    let item: BitwardenItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: metrics.scaled(9)) {
            ZStack {
                let iconBox = metrics.scaled(28)
                RoundedRectangle(cornerRadius: metrics.scaled(7), style: .continuous)
                    .fill(isSelected ? BitwardenPalette.accentSoft : BitwardenPalette.surfaceElevated)
                    .frame(width: iconBox, height: iconBox)
                Image(systemName: item.type.symbolName)
                    .font(bitwardenFont(metrics, size: 12.5))
                    .foregroundStyle(isSelected ? BitwardenPalette.accentMutedText : BitwardenPalette.textSecondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: metrics.spacing.xs) {
                    Text(item.name)
                        .font(bitwardenFont(metrics, size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                    if item.hasPasskey {
                        Image(systemName: "person.badge.key").accessibilityLabel(String(localized: "Has a passkey"))
                            .tooltip(String(localized: "Passkey stored in Bitwarden. Use Bitwarden to sign in."))
                    }
                    if item.favorite {
                        Image(systemName: "star.fill")
                            .font(bitwardenFont(metrics, size: 9))
                            .foregroundStyle(BitwardenPalette.warning)
                            .accessibilityLabel(String(localized: "Favorite"))
                    }
                    if item.reprompt {
                        Image(systemName: "lock.shield")
                            .font(bitwardenFont(metrics, size: 9))
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                            .accessibilityLabel(String(localized: "Master password reprompt"))
                    }
                }
                Text(item.subtitle)
                    .font(bitwardenFont(metrics, size: 10.5))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if item.totpConfig != nil {
                Image(systemName: "clock.badge.checkmark")
                    .font(bitwardenFont(metrics, size: 10.5))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
                    .accessibilityLabel(String(localized: "Has authenticator code"))
            }
        }
        .padding(.horizontal, metrics.spacing.sm)
        .padding(.vertical, metrics.scaled(6))
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(isSelected ? BitwardenPalette.rowSelected : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Inspector View

private struct BitwardenInspectorView: View {
    @Environment(\.metrics) private var metrics
    let item: BitwardenItem
    @Bindable var service: BitwardenService
    @State private var autoTypePressReturn = false

    var body: some View {
        let revealed = service.isRevealed(item)
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.scaled(14)) {
                inspectorHeader(revealed: revealed)

                if item.reprompt && !revealed {
                    repromptBanner
                }

                if item.hasPasskey {
                    passkeysSection
                }

                switch item.type {
                case .login:
                    loginFields(revealed: revealed)
                case .secureNote:
                    EmptyView()
                case .card:
                    cardFields(revealed: revealed)
                case .identity:
                    identityFields(revealed: revealed)
                case .sshKey:
                    sshKeyFields(revealed: revealed)
                }

                if let config = item.totpConfig {
                    BitwardenTotpCard(
                        config: config,
                        onCopy: { service.copyTotpCode(for: item) })
                }

                if !item.attachments.isEmpty {
                    attachmentsSection
                }

                if !item.fields.isEmpty {
                    customFieldsSection(revealed: revealed)
                }

                if !item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    notesSection(revealed: revealed)
                }

                inspectorFooterActions
            }
            .padding(metrics.spacing.lg)
        }
        .onChange(of: item.id) { _, _ in
            autoTypePressReturn = false
        }
    }

    private func inspectorHeader(revealed: Bool) -> some View {
        HStack(alignment: .top, spacing: metrics.scaled(10)) {
            ZStack {
                let iconBox = metrics.scaled(36)
                RoundedRectangle(cornerRadius: metrics.scaled(10), style: .continuous)
                    .fill(BitwardenPalette.accentSoft)
                    .frame(width: iconBox, height: iconBox)
                Image(systemName: item.type.symbolName)
                    .font(bitwardenFont(metrics, size: 16, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
            }
            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                HStack(spacing: metrics.scaled(6)) {
                    Text(item.name)
                        .font(bitwardenFont(metrics, size: 15, weight: .semibold))
                    if item.organizationId != nil {
                        Text(String(localized: "Org"))
                            .font(bitwardenFont(metrics, size: 9.5, weight: .semibold))
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                            .padding(.horizontal, metrics.scaled(6))
                            .padding(.vertical, metrics.spacing.xxs)
                            .background(Capsule().fill(BitwardenPalette.accentSoft))
                    }
                }
                Text(item.folderName ?? item.type.displayName)
                    .font(bitwardenFont(metrics, size: 11))
                    .foregroundStyle(BitwardenPalette.textSecondary)
            }
            Spacer(minLength: 0)

            Button {
                service.toggleRevealSecrets(for: item)
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            .accessibilityLabel(revealed ? String(localized: "Hide secrets") : String(localized: "Reveal secrets"))
            .tooltip(String(localized: "Reveal or Hide Secrets (⌘⇧R)"), edge: .bottom)

            Button {
                Task { _ = await service.toggleFavorite(for: item) }
            } label: {
                Image(systemName: item.favorite ? "star.fill" : "star")
                    .foregroundStyle(item.favorite ? BitwardenPalette.warning : BitwardenPalette.textSecondary)
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            .disabled(!service.canWrite || item.isInTrash)
            .accessibilityLabel(String(localized: "Toggle Favorite"))
            .accessibilityValue(item.favorite ? String(localized: "Favorite") : "")
            .tooltip(String(localized: "Toggle Favorite"), alignment: .trailing, edge: .bottom)
        }
    }

    private var repromptBanner: some View {
        HStack(spacing: metrics.spacing.sm) {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(BitwardenPalette.accentMutedText)
            Text(String(localized: "Master password reprompt enabled for this item."))
                .font(bitwardenFont(metrics, size: 11))
                .foregroundStyle(BitwardenPalette.textSecondary)
            Spacer(minLength: 0)
            Button(String(localized: "Verify")) {
                service.toggleRevealSecrets(for: item)
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
        }
        .padding(metrics.scaled(10))
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(BitwardenPalette.accentSoft)
        )
    }

    @ViewBuilder
    private func loginFields(revealed: Bool) -> some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            if !item.isInTrash, !item.password.isEmpty {
                HStack(spacing: metrics.spacing.sm) {
                    Button {
                        service.requestAutofill(for: item)
                    } label: {
                        Label("Autofill Login", systemImage: "rectangle.and.pencil.and.ellipsis")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        service.requestAutoType(for: item, pressReturn: autoTypePressReturn)
                    } label: {
                        Label(String(localized: "Auto-Type"), systemImage: "keyboard")
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                Toggle(String(localized: "Press Return after Auto-Type"), isOn: $autoTypePressReturn)
                    .toggleStyle(.checkbox)
                    .font(bitwardenFont(metrics, size: 10.5))
                    .foregroundStyle(BitwardenPalette.textSecondary)
            }
            if !item.username.isEmpty {
                fieldCard(
                    label: String(localized: "Username"),
                    value: item.username,
                    shortcutHint: "⌘B",
                    onCopy: { service.copyUsername(for: item) })
            }
            if !item.password.isEmpty {
                fieldCard(
                    label: String(localized: "Password"),
                    value: revealed ? item.password : "••••••••••••",
                    isMonospaced: true,
                    isSensitive: true,
                    isMasked: !revealed,
                    shortcutHint: "⌘C",
                    onCopy: { service.copyPassword(for: item) })
            }
            ForEach(Array(item.uris.enumerated()), id: \.offset) { idx, uriItem in
                HStack {
                    VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                        Text(idx == 0 ? String(localized: "Website") : String(localized: "URI \(idx + 1)"))
                            .font(bitwardenFont(metrics, size: 10, weight: .medium))
                            .foregroundStyle(BitwardenPalette.textMuted)
                        Text(uriItem.uri)
                            .font(bitwardenFont(metrics, size: 12))
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: metrics.spacing.sm)
                    Button(String(localized: "Open")) {
                        let raw = uriItem.uri.trimmingCharacters(in: .whitespacesAndNewlines)
                        let normalized = raw.contains("://") ? raw : "https://\(raw)"
                        if let url = URL(string: normalized),
                           let scheme = url.scheme?.lowercased(),
                           scheme == "http" || scheme == "https"
                        {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                    Button(String(localized: "Copy")) {
                        service.copyPlainValue(uriItem.uri, label: String(localized: "URL"))
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                }
                .padding(metrics.scaled(10))
                .background(RoundedRectangle(cornerRadius: metrics.radius.row).fill(BitwardenPalette.surfaceElevated))
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.radius.row)
                        .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
            }
        }
    }

    @ViewBuilder
    private func cardFields(revealed: Bool) -> some View {
        if let card = item.card {
            VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                if !card.cardholderName.isEmpty {
                    fieldCard(label: String(localized: "Cardholder"), value: card.cardholderName) {
                        service.copyPlainValue(card.cardholderName, label: String(localized: "Cardholder"))
                    }
                }
                if !card.number.isEmpty {
                    let masked = card.number.count > 4
                        ? "•••• •••• •••• \(card.number.suffix(4))"
                        : "••••"
                    fieldCard(
                        label: card.brand.isEmpty ? String(localized: "Card Number") : "\(card.brand) Number",
                        value: revealed ? card.number : masked,
                        isMonospaced: true,
                        isSensitive: true,
                        isMasked: !revealed) {
                        service.copyCardNumber(for: item)
                    }
                }
                if !card.expMonth.isEmpty || !card.expYear.isEmpty {
                    let exp = "\(card.expMonth)/\(card.expYear)"
                    fieldCard(label: String(localized: "Expiration"), value: exp) {
                        service.copyPlainValue(exp, label: String(localized: "Expiration"))
                    }
                }
                if !card.code.isEmpty {
                    fieldCard(
                        label: String(localized: "Security Code (CVV)"),
                        value: revealed ? card.code : "•••",
                        isMonospaced: true,
                        isSensitive: true,
                        isMasked: !revealed) {
                        service.copyCardCode(for: item)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func identityFields(revealed: Bool) -> some View {
        if let identity = item.identity {
            let publicPairs: [(String, String)] = [
                (String(localized: "Full Name"), identity.fullName),
                (String(localized: "Username"), identity.username),
                (String(localized: "Company"), identity.company),
                (String(localized: "Email"), identity.email),
                (String(localized: "Phone"), identity.phone),
                (String(localized: "Address"), [
                    identity.address1, identity.address2, identity.city,
                    identity.state, identity.postalCode, identity.country
                ].filter { !$0.isEmpty }.joined(separator: ", "))
            ].filter { !$0.1.isEmpty }
            let sensitivePairs: [(String, String)] = [
                (String(localized: "SSN"), identity.ssn),
                (String(localized: "Passport Number"), identity.passportNumber),
                (String(localized: "License Number"), identity.licenseNumber)
            ].filter { !$0.1.isEmpty }
            VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                ForEach(Array(publicPairs.enumerated()), id: \.offset) { _, pair in
                    fieldCard(label: pair.0, value: pair.1) {
                        service.copyPlainValue(pair.1, label: pair.0)
                    }
                }
                ForEach(Array(sensitivePairs.enumerated()), id: \.offset) { _, pair in
                    fieldCard(
                        label: pair.0,
                        value: revealed ? pair.1 : "••••••••",
                        isMonospaced: true,
                        isSensitive: true,
                        isMasked: !revealed) {
                        service.copySensitiveIdentityValue(pair.1, label: pair.0, item: item)
                    }
                }
            }
        }
    }

    private var passkeysSection: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.xs) {
            HStack(spacing: metrics.spacing.sm) {
                Image(systemName: "person.badge.key")
                    .foregroundStyle(BitwardenPalette.accentMutedText)
                Text(String(localized: "Passkeys"))
                    .font(bitwardenFont(metrics, size: 11, weight: .semibold))
                Spacer(minLength: 0)
                if !item.passkeys.isEmpty {
                    Text("\(item.passkeys.count)")
                        .font(bitwardenFont(metrics, size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
            }
            Text(String(localized: "Passkey sign-in requires a browser or OS passkey provider."))
                .font(bitwardenFont(metrics, size: 10.5))
                .foregroundStyle(BitwardenPalette.textSecondary)
            ForEach(item.passkeys) { passkey in
                VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                    let party = passkey.rpName.isEmpty ? passkey.rpId : passkey.rpName
                    if !party.isEmpty {
                        Text(party)
                            .font(bitwardenFont(metrics, size: 11.5, weight: .medium))
                    }
                    if !passkey.rpId.isEmpty && passkey.rpId != party {
                        Text(passkey.rpId)
                            .font(bitwardenFont(metrics, size: 10.5, design: .monospaced))
                            .foregroundStyle(BitwardenPalette.textSecondary)
                    }
                    let account = passkey.userDisplayName.isEmpty ? passkey.userName : passkey.userDisplayName
                    if !account.isEmpty {
                        Text(account)
                            .font(bitwardenFont(metrics, size: 10.5))
                            .foregroundStyle(BitwardenPalette.textSecondary)
                    }
                    if !passkey.credentialId.isEmpty {
                        Text(passkey.credentialId)
                            .font(bitwardenFont(metrics, size: 10, design: .monospaced))
                            .foregroundStyle(BitwardenPalette.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    HStack(spacing: metrics.spacing.sm) {
                        if let created = passkey.creationDate {
                            Text(created.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let discoverable = passkey.discoverable {
                            Text(discoverable
                                ? String(localized: "Discoverable")
                                : String(localized: "Non-discoverable"))
                        }
                    }
                    .font(bitwardenFont(metrics, size: 10))
                    .foregroundStyle(BitwardenPalette.textMuted)
                }
                .padding(.top, metrics.spacing.xxs)
            }
        }
        .padding(metrics.scaled(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(BitwardenPalette.accentSoft)
        )
    }

    @ViewBuilder
    private func sshKeyFields(revealed: Bool) -> some View {
        if let sshKey = item.sshKey {
            VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                if !sshKey.keyFingerprint.isEmpty {
                    fieldCard(
                        label: String(localized: "Fingerprint"),
                        value: sshKey.keyFingerprint,
                        isMonospaced: true
                    ) {
                        service.copySSHFingerprint(for: item)
                    }
                }
                if !sshKey.publicKey.isEmpty {
                    fieldCard(
                        label: String(localized: "Public Key"),
                        value: sshKey.publicKey,
                        isMonospaced: true
                    ) {
                        service.copySSHPublicKey(for: item)
                    }
                }
                if !sshKey.privateKey.isEmpty {
                    fieldCard(
                        label: String(localized: "Private Key"),
                        value: revealed ? sshKey.privateKey : "••••••••••••••••",
                        isMonospaced: true,
                        isSensitive: true,
                        isMasked: !revealed
                    ) {
                        service.copySSHPrivateKey(for: item)
                    }
                }
            }
        }
    }

    private var attachmentsSection: some View {
        VStack(alignment: .leading, spacing: metrics.scaled(6)) {
            Text(String(localized: "Attachments"))
                .font(bitwardenFont(metrics, size: 10.5, weight: .semibold))
                .foregroundStyle(BitwardenPalette.textSecondary)
            ForEach(item.attachments) { attachment in
                let displayName = BitwardenAttachmentPolicy.sanitizedFileName(attachment.fileName)
                    ?? String(localized: "Unsafe filename")
                let sizeLabel = BitwardenAttachmentPolicy.displaySize(
                    size: attachment.size, sizeName: attachment.sizeName)
                let canDownload = !service.isOfflineSession && !service.isSyncing && !service.isSaving
                    && attachment.key != nil
                    && BitwardenAttachmentPolicy.sanitizedFileName(attachment.fileName) != nil
                HStack(spacing: metrics.spacing.sm) {
                    VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                        Text(verbatim: displayName)
                            .font(bitwardenFont(metrics, size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: metrics.spacing.xs) {
                            Text(verbatim: sizeLabel)
                            if attachment.key == nil {
                                Text(String(localized: "Unsupported legacy attachment"))
                            }
                        }
                        .font(bitwardenFont(metrics, size: 10))
                        .foregroundStyle(BitwardenPalette.textMuted)
                    }
                    Spacer(minLength: metrics.spacing.sm)
                    Button(String(localized: "Save…")) {
                        Task { await service.saveAttachment(attachment, for: item) }
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                    .disabled(!canDownload)
                }
                .padding(metrics.scaled(10))
                .background(RoundedRectangle(cornerRadius: metrics.radius.row).fill(BitwardenPalette.surfaceElevated))
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.radius.row)
                        .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
            }
        }
    }

    private func customFieldsSection(revealed: Bool) -> some View {
        VStack(alignment: .leading, spacing: metrics.scaled(6)) {
            Text(String(localized: "Custom Fields"))
                .font(bitwardenFont(metrics, size: 10.5, weight: .semibold))
                .foregroundStyle(BitwardenPalette.textSecondary)
            ForEach(Array(item.fields.enumerated()), id: \.offset) { index, field in
                let isMasked = field.isProtected && !revealed
                let display = isMasked ? "••••••••" : field.value
                fieldCard(
                    label: field.name.isEmpty ? String(localized: "Field") : field.name,
                    value: display,
                    isMonospaced: field.isProtected,
                    isSensitive: field.isProtected,
                    isMasked: isMasked) {
                    service.copyCustomField(item: item, index: index)
                }
            }
        }
    }

    private func notesSection(revealed: Bool) -> some View {
        let isMasked = item.reprompt && !revealed
        return VStack(alignment: .leading, spacing: metrics.scaled(6)) {
            HStack {
                Text(String(localized: "Notes"))
                    .font(bitwardenFont(metrics, size: 10.5, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                Spacer(minLength: 0)
                Button(String(localized: "Copy")) {
                    if item.reprompt {
                        service.copySensitiveIdentityValue(
                            item.notes, label: String(localized: "Notes"), item: item)
                    } else {
                        service.copyPlainValue(item.notes, label: String(localized: "Notes"))
                    }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            }
            Text(isMasked ? "••••••••••••" : item.notes)
                .font(bitwardenFont(metrics, size: 12))
                .foregroundStyle(BitwardenPalette.textPrimary)
                .optionalTextSelection(!isMasked)
                .privacySensitive()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(metrics.scaled(10))
                .background(RoundedRectangle(cornerRadius: metrics.radius.row).fill(BitwardenPalette.surfaceElevated))
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.radius.row)
                        .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        }
    }

    private var inspectorFooterActions: some View {
        HStack(spacing: metrics.spacing.sm) {
            if item.isInTrash {
                Button(String(localized: "Restore")) {
                    Task { _ = await service.restoreItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                .disabled(service.isSaving)

                Button(String(localized: "Delete Permanently")) {
                    Task { _ = await service.deleteItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .danger))
                .disabled(service.isSaving)
            } else {
                Button {
                    service.openEditor(for: item)
                } label: {
                    Label(String(localized: "Edit (⌘E)"), systemImage: "pencil")
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))

                Spacer(minLength: 0)

                Button(String(localized: "Move to Trash")) {
                    Task { _ = await service.deleteItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .danger))
                .disabled(service.isSaving)
            }
        }
        .disabled(!service.canWrite)
        .padding(.top, metrics.spacing.xs)
    }

    private func fieldCard(
        label: String,
        value: String,
        isMonospaced: Bool = false,
        isSensitive: Bool = false,
        isMasked: Bool = false,
        shortcutHint: String? = nil,
        onCopy: @escaping () -> Void
    ) -> some View {
        HStack(spacing: metrics.spacing.sm) {
            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                Text(label)
                    .font(bitwardenFont(metrics, size: 10, weight: .medium))
                    .foregroundStyle(BitwardenPalette.textMuted)
                Text(value)
                    .font(bitwardenFont(metrics, size: 12.5, design: isMonospaced ? .monospaced : .default))
                    .optionalTextSelection(!isSensitive)
                    .privacySensitive(isSensitive)
                    .lineLimit(isSensitive && !isMasked ? nil : 2)
                    .fixedSize(horizontal: false, vertical: isSensitive && !isMasked)
            }
            Spacer(minLength: metrics.spacing.sm)
            if let shortcutHint {
                Text(shortcutHint)
                    .font(bitwardenFont(metrics, size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(BitwardenPalette.textMuted)
            }
            Button(String(localized: "Copy"), action: onCopy)
                .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
        }
        .padding(metrics.scaled(10))
        .background(RoundedRectangle(cornerRadius: metrics.radius.row).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: metrics.radius.row).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
    }
}

private struct BitwardenTotpCard: View {
    let config: KdbxTotpParser.Config
    let onCopy: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let token = KdbxTotpParser.tokenInfo(for: config, at: context.date)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Authenticator Code (TOTP)"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(BitwardenPalette.textMuted)
                    Text(formattedCode(token.currentCode))
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(BitwardenPalette.accentMutedText)
                }
                Spacer(minLength: 0)
                Text("\(token.timeRemaining)s")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        token.timeRemaining <= 5 ? BitwardenPalette.danger : BitwardenPalette.textSecondary)
                Text("⌘T")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(BitwardenPalette.textMuted)
                Button(String(localized: "Copy"), action: onCopy)
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(BitwardenPalette.surfaceElevated))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BitwardenPalette.accent.opacity(0.3), lineWidth: 1))
        }
    }

    private func formattedCode(_ raw: String) -> String {
        guard raw.count == 6 else { return raw }
        return "\(raw.prefix(3)) \(raw.suffix(3))"
    }
}

// MARK: - Resumed Quick View & Helpers

private extension BitwardenService {
    func copyNotes(for item: BitwardenItem) {
        if item.reprompt {
            copySensitiveIdentityValue(item.notes, label: String(localized: "Notes"), item: item)
        } else {
            copyPlainValue(item.notes, label: String(localized: "Notes"))
        }
    }
}

private struct BitwardenResumedCard: View {
    @Environment(\.metrics) private var metrics
    let item: BitwardenItem
    @Bindable var service: BitwardenService
    let onShowAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.scaled(14)) {
            HStack(spacing: metrics.scaled(10)) {
                Image(systemName: item.type.symbolName)
                    .font(bitwardenFont(metrics, size: 18, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
                VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                    Text(item.name)
                        .font(bitwardenFont(metrics, size: 15, weight: .semibold))
                    Text(item.subtitle)
                        .font(bitwardenFont(metrics, size: 12))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
                Spacer(minLength: 0)
                Button(String(localized: "All Items"), action: onShowAll)
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            }

            HStack(spacing: metrics.spacing.sm) {
                if !item.username.isEmpty || !(item.identity?.email.isEmpty ?? true) {
                    Button(String(localized: "Copy Username (⌘B)")) {
                        service.copyUsername(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if !item.password.isEmpty {
                    Button(String(localized: "Copy Password (⌘C)")) {
                        service.copyPassword(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.totpConfig != nil {
                    Button(String(localized: "Copy 2FA (⌘T)")) {
                        service.copyTotpCode(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.type == .card, let number = item.card?.number, !number.isEmpty {
                    Button(String(localized: "Copy Card Number")) {
                        service.copyCardNumber(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if item.type == .card, let code = item.card?.code, !code.isEmpty {
                    Button(String(localized: "Copy CVV")) {
                        service.copyCardCode(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.type == .secureNote, !item.notes.isEmpty {
                    Button(String(localized: "Copy Notes")) {
                        service.copyNotes(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if item.type == .sshKey, let sshKey = item.sshKey {
                    if !sshKey.publicKey.isEmpty {
                        Button(String(localized: "Copy Public Key")) {
                            service.copySSHPublicKey(for: item)
                        }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                    }
                    if !sshKey.keyFingerprint.isEmpty {
                        Button(String(localized: "Copy Fingerprint")) {
                            service.copySSHFingerprint(for: item)
                        }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                    }
                    if !sshKey.privateKey.isEmpty {
                        Button(String(localized: "Copy Private Key")) {
                            service.copySSHPrivateKey(for: item)
                        }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                    }
                }
                if !item.uris.isEmpty {
                    Button(String(localized: "Open URL (⌘U)")) {
                        service.openPrimaryURL(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                }
            }
        }
        .padding(metrics.scaled(18))
        .frame(maxWidth: metrics.scaled(520))
        .background(RoundedRectangle(cornerRadius: metrics.radius.card).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: metrics.radius.card).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        .padding(metrics.spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BitwardenNewFolderView: View {
    @Environment(\.metrics) private var metrics
    @Bindable var service: BitwardenService
    @Environment(PaletteState.self) private var palette
    @State private var folderName: String = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let inputRadius = metrics.scaled(7)
        VStack(alignment: .leading, spacing: metrics.spacing.md) {
            Text(service.renamingFolder == nil ? String(localized: "New Bitwarden Folder") : String(localized: "Rename Folder"))
                .font(bitwardenFont(metrics, size: 15, weight: .semibold))
            TextField(String(localized: "Folder name"), text: $folderName)
                .textFieldStyle(.plain)
                .padding(metrics.spacing.sm)
                .background(RoundedRectangle(cornerRadius: inputRadius).fill(BitwardenPalette.surfaceInput))
                .overlay(RoundedRectangle(cornerRadius: inputRadius).strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))
                .focused($nameFocused)
                .onSubmit { save() }

            HStack {
                Button(String(localized: "Cancel")) { service.cancelForm() }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                Spacer(minLength: 0)
                Button(service.renamingFolder == nil ? String(localized: "Create Folder") : String(localized: "Rename")) {
                    save()
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !service.canWrite)
            }
        }
        .padding(metrics.scaled(18))
        .frame(maxWidth: metrics.scaled(400))
        .background(RoundedRectangle(cornerRadius: metrics.radius.card).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: metrics.radius.card).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        .padding(metrics.spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            folderName = service.renamingFolder?.name ?? ""
            nameFocused = true
        }
        .onChange(of: nameFocused) { _, focused in
            palette.noteEditingField(focused)
        }
        .onDisappear {
            palette.noteEditingField(false)
        }
    }

    private func save() {
        Task { _ = await service.createFolder(name: folderName) }
    }
}

private struct BitwardenRepromptOverlay: View {
    @Environment(\.metrics) private var metrics
    @Bindable var service: BitwardenService
    @Environment(PaletteState.self) private var palette
    @State private var passwordInput: String = ""
    @State private var failedAttempt: Bool = false
    @State private var passwordFocusTrigger: Int = 0

    var body: some View {
        let inputRadius = metrics.scaled(7)
        ZStack {
            Color.black.opacity(0.60).ignoresSafeArea()
            VStack(alignment: .leading, spacing: metrics.spacing.md) {
                HStack(spacing: metrics.spacing.sm) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(BitwardenPalette.accentMutedText)
                    Text(String(localized: "Master Password Reprompt"))
                        .font(bitwardenFont(metrics, size: 14, weight: .semibold))
                }
                if let pending = service.pendingReprompt {
                    Text(String(localized: "Re-enter your master password to access \"\(pending.itemName)\"."))
                        .font(bitwardenFont(metrics, size: 12))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
                RevealableSecureField(
                    title: String(localized: "Master Password"),
                    text: $passwordInput,
                    prompt: Text(String(localized: "Master Password")),
                    focusTrigger: passwordFocusTrigger,
                    onFocusChange: { palette.noteEditingField($0) })
                .onSubmit { verify() }
                .padding(metrics.spacing.sm)
                .background(RoundedRectangle(cornerRadius: inputRadius).fill(BitwardenPalette.surfaceInput))
                .overlay(RoundedRectangle(cornerRadius: inputRadius).strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))

                if failedAttempt {
                    Text(String(localized: "Incorrect master password."))
                        .font(bitwardenFont(metrics, size: 11.5))
                        .foregroundStyle(BitwardenPalette.danger)
                }

                HStack {
                    Button(String(localized: "Cancel")) { service.cancelReprompt() }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                    Spacer(minLength: 0)
                    Button(String(localized: "Verify")) { verify() }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                        .disabled(passwordInput.isEmpty)
                }
            }
            .padding(metrics.scaled(18))
            .frame(maxWidth: metrics.scaled(380))
            .background(RoundedRectangle(cornerRadius: metrics.radius.card).fill(BitwardenPalette.surfaceElevated))
            .overlay(
                RoundedRectangle(cornerRadius: metrics.radius.card)
                    .strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))
        }
        .onAppear { passwordFocusTrigger += 1 }
        .onDisappear { palette.noteEditingField(false) }
    }

    private func verify() {
        let ok = service.submitReprompt(vaultPassword: passwordInput)
        if ok {
            passwordInput = ""
            failedAttempt = false
        } else {
            failedAttempt = true
        }
    }
}
