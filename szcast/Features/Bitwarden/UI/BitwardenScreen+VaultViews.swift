import SwiftUI

// MARK: - Split Vault View

struct BitwardenSplitVaultView: View {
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

struct BitwardenSuggestionList: View {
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

struct BitwardenSuggestionRow: View {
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

struct BitwardenListRow: View {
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
