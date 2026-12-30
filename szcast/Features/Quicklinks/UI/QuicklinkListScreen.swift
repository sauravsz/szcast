import SwiftUI

struct QuicklinkListScreen: PaletteScreen {
    let store: QuicklinkStore
    let core: AppCore
    let vm: PaletteState

    private var metrics: InterfaceMetrics { core.settings.interfaceSize.metrics }
    let openActions: () -> Void
    let openArgumentOptions: (String) -> Void

    var rows: [Quicklink] {
        let q = vm.query.trimmingCharacters(in: .whitespaces)
        let base = store.enabled(matching: vm.query)
        guard !q.isEmpty else { return base }
        let snap = core.learningStore.snapshot(for: .quicklink)
        guard !snap.items.isEmpty else { return base }
        let ctx = core.currentLearningContext()
        let now = Date().timeIntervalSinceReferenceDate
        let normQuery = SuffixQueryMatcher.normalize(q)
        let matches = normQuery.isEmpty ? [] : snap.queryMatcher.match(normQuery)
        let scored = base.enumerated().map { offset, element -> (element: Quicklink, offset: Int, score: Double) in
            let boost = AdaptiveRanker.boost(
                for: element.entryID, query: q, snapshot: snap, context: ctx, now: now,
                normalizedQuery: normQuery, precomputedMatches: matches).total
            return (element, offset, boost - Double(offset) * 140)
        }
        return scored.sorted { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : lhs.offset < rhs.offset
        }.map(\.element)
    }

    var primaryActionTitle: String { String(localized: "Open Quicklink") }

    /// A prompt for one row opens on that row, so the show's reset can't move it back to the top.
    var landingSelection: Int {
        guard let pending = vm.pendingArgumentEntryID else { return 0 }
        return rows.firstIndex { $0.entryID == pending } ?? 0
    }

    private func quicklink(at selection: Int) -> Quicklink? {
        let rows = rows
        return rows.indices.contains(selection) ? rows[selection] : nil
    }

    func actions(at selection: Int) -> PopoverMenuContent? {
        guard let quicklink = quicklink(at: selection) else { return nil }
        return QuicklinkActionsMenu.content(
            quicklink: quicklink, core: core,
            values: QuicklinkArgumentsAccessory.values(for: quicklink, vm: vm))
    }

    func activate(at selection: Int) {
        guard let quicklink = quicklink(at: selection) else { return }
        recordLearning(for: quicklink, signal: .open)
        core.quicklinkCoordinator.openQuicklink(
            id: quicklink.id,
            values: QuicklinkArgumentsAccessory.values(for: quicklink, vm: vm))
    }

    func headerAccessory(
        at selection: Int, focus: FocusState<String?>.Binding
    ) -> PaletteHeaderAccessory? {
        QuicklinkArgumentsAccessory.make(
            quicklink: quicklink(at: selection), core: core, vm: vm, focus: focus,
            placement: .besideSearchField, onOpenOptions: openArgumentOptions,
            onSubmit: { activate(at: selection) })
    }

    /// ⌘↵ bypasses a saved "open with" app; without one there is nothing to bypass.
    func secondary(at selection: Int) -> Bool {
        guard let quicklink = quicklink(at: selection), quicklink.openWithBundleID != nil else {
            return false
        }
        recordLearning(for: quicklink, signal: .secondaryAction)
        core.quicklinkCoordinator.openQuicklink(
            id: quicklink.id, forcingDefaultApp: true,
            values: QuicklinkArgumentsAccessory.values(for: quicklink, vm: vm))
        return true
    }

    private func recordLearning(for quicklink: Quicklink, signal: LearningSignalKind) {
        let q = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
        core.learningStore.recordInteraction(
            scope: .quicklink, itemKey: quicklink.entryID, query: q.isEmpty ? nil : q,
            signal: signal, context: core.currentLearningContext())
        if !q.isEmpty, let idx = rows.firstIndex(of: quicklink), idx > 0 {
            let skipped = Array(rows.prefix(idx).prefix(2).map(\.entryID))
            core.learningStore.recordSkip(
                scope: .quicklink, query: q, skippedItemKeys: skipped,
                chosenItemKey: quicklink.entryID)
        }
    }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        if shortcut == .newItem {
            core.quicklinkCoordinator.editQuicklink(nil)
            return true
        }
        guard let quicklink = quicklink(at: selection) else { return false }
        let coordinator = core.quicklinkCoordinator
        switch shortcut {
        case .edit: coordinator.editQuicklink(quicklink)
        case .duplicate: coordinator.duplicateQuicklink(id: quicklink.id)
        case .copyPath: coordinator.copyQuicklink(id: quicklink.id)
        case .pin: coordinator.toggleQuicklinkPinned(id: quicklink.id)
        case .showInFinder: return coordinator.showQuicklinkInFinder(quicklink)
        case .delete: Task { await coordinator.deleteQuicklink(id: quicklink.id) }
        default: return false
        }
        return true
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(content(selection: selection, scroll: scroll))
    }

    @ViewBuilder
    private func content(selection: Int, scroll: ScrollIntent) -> some View {
        let rows = rows
        if rows.isEmpty {
            EmptyResults(
                text: store.enabled.isEmpty
                    ? String(localized: "No quicklinks yet") : String(localized: "No matching quicklinks"))
        } else {
            let selected = quicklink(at: selection)
            HStack(spacing: 0) {
                QuicklinkList(
                    results: rows, selectedID: selected?.id, scroll: scroll,
                    onSelect: { link in
                        if let index = rows.firstIndex(of: link) { vm.selection = index }
                    },
                    onActivate: { activate(at: vm.selection) },
                    onActions: { link in
                        if let index = rows.firstIndex(of: link) { vm.selection = index }
                        openActions()
                    }
                )
                .frame(width: metrics.size.clipboardListWidth)
                Rectangle().fill(Theme.Colors.separator).frame(width: Theme.Size.hairline)
                QuicklinkPreview(quicklink: selected)
            }
        }
    }
}

@MainActor
enum QuicklinkActionsMenu {
    /// `values` are the header's argument fields, so a menu row opens with what ↵ would have used.
    static func content(
        quicklink: Quicklink, core: AppCore, values: [String: String]
    ) -> PopoverMenuContent {
        var items: [PopoverMenuItem] = [
            PopoverMenuItem(
                title: String(localized: "Open Quicklink"), systemImage: quicklink.symbol, shortcut: "↵"
            ) {
                core.quicklinkCoordinator.openQuicklink(id: quicklink.id, values: values)
            }
        ]
        // A flat menu has no picker, so the palette offers only the system-handler bypass.
        if quicklink.openWithBundleID != nil {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Open With Default App"), systemImage: "arrow.up.forward.app",
                    shortcut: "⌘↵"
                ) {
                    core.quicklinkCoordinator.openQuicklink(
                        id: quicklink.id, forcingDefaultApp: true, values: values)
                })
        }
        items.append(
            PopoverMenuItem(
                title: String(localized: "Copy Link"), systemImage: "doc.on.clipboard", shortcut: "⌃⌘C"
            ) {
                core.quicklinkCoordinator.copyQuicklink(id: quicklink.id)
            })
        if QuicklinkFaviconService.extractHost(from: quicklink.link) != nil {
            items.append(
                PopoverMenuItem(
                    title: quicklink.iconPath != nil ? String(localized: "Refresh Favicon") : String(localized: "Fetch Favicon"),
                    systemImage: "arrow.triangle.2.circlepath"
                ) {
                    core.quicklinkCoordinator.fetchFavicon(for: quicklink.id)
                })
            if quicklink.iconPath != nil {
                items.append(
                    PopoverMenuItem(
                        title: String(localized: "Remove Favicon"),
                        systemImage: "trash"
                    ) {
                        core.quicklinkCoordinator.removeFavicon(for: quicklink.id)
                    })
            }
        }
        items.append(
            PopoverMenuItem(
                title: String(localized: "Edit Quicklink"), systemImage: "pencil", startsSection: true,
                shortcut: "⌘E"
            ) {
                core.quicklinkCoordinator.editQuicklink(quicklink)
            })
        items.append(
            PopoverMenuItem(
                title: String(localized: "Create Quicklink"), systemImage: "plus", shortcut: "⌘N"
            ) {
                core.quicklinkCoordinator.editQuicklink(nil)
            })
        items.append(
            PopoverMenuItem(
                title: String(localized: "Duplicate Quicklink"), systemImage: "plus.square.on.square",
                shortcut: "⌘D"
            ) {
                core.quicklinkCoordinator.duplicateQuicklink(id: quicklink.id)
            })
        items.append(
            quicklink.isPinned
                ? PopoverMenuItem(
                    title: String(localized: "Unpin Quicklink"), systemImage: "pin.slash",
                    startsSection: true, shortcut: "⇧⌘P"
                ) {
                    core.quicklinkCoordinator.toggleQuicklinkPinned(id: quicklink.id)
                }
                : PopoverMenuItem(
                    title: String(localized: "Pin Quicklink"), systemImage: "pin", startsSection: true,
                    shortcut: "⇧⌘P"
                ) {
                    core.quicklinkCoordinator.toggleQuicklinkPinned(id: quicklink.id)
                })
        if QuicklinkCoordinator.revealablePath(of: quicklink) != nil {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Show in Finder"), systemImage: "folder", startsSection: true,
                    shortcut: "⌘F"
                ) {
                    core.quicklinkCoordinator.showQuicklinkInFinder(quicklink)
                })
        }
        items.append(
            PopoverMenuItem(
                title: String(localized: "Delete Quicklink"), systemImage: "trash", startsSection: true,
                shortcut: "⌃X", isDestructive: true
            ) {
                Task { await core.quicklinkCoordinator.deleteQuicklink(id: quicklink.id) }
            })
        return PopoverMenuContent(header: quicklink.name, items: items)
    }
}
