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

extension View {
    @ViewBuilder
    func optionalTextSelection(_ enabled: Bool) -> some View {
        if enabled {
            textSelection(.enabled)
        } else {
            textSelection(.disabled)
        }
    }
}

func bitwardenFont(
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

struct BitwardenPaletteContainerView: View {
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

struct BitwardenUnlockView: View {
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
