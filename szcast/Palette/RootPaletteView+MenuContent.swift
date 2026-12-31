import SwiftUI

extension RootPaletteView {
    // MARK: - Popover menu content

    /// The clipboard type filter's rows; activating one is the only way the filter changes.
    private var clipboardFilterContent: PopoverMenuContent {
        PopoverMenuContent(
            items: ClipboardFilter.allCases.enumerated().map { index, filter in
                PopoverMenuItem(
                    title: filter.title, systemImage: filter.systemImage,
                    startsSection: index == 1
                ) {
                    vm.clipboardFilter = filter
                }
            })
    }

    private var fileSearchFilterContent: PopoverMenuContent {
        PopoverMenuContent(
            items: FileSearchFilter.allCases.map { filter in
                PopoverMenuItem(title: filter.title, systemImage: filter.systemImage) {
                    vm.fileSearchFilter = filter
                }
            })
    }

    /// All Categories stays above the divider; the remaining rows match their section order.
    private var emojiCategoryContent: PopoverMenuContent {
        PopoverMenuContent(
            items: EmojiCategoryFilter.allCases.enumerated().map { index, filter in
                PopoverMenuItem(
                    title: filter.title, systemImage: filter.systemImage,
                    startsSection: index == 1
                ) {
                    vm.emojiCategoryFilter = filter
                }
            })
    }

    private var dictionaryScopeContent: PopoverMenuContent {
        PopoverMenuContent(
            items: DictionaryScope.allCases.map { scope in
                PopoverMenuItem(title: scope.title, systemImage: scope.systemImage) {
                    dictionary.select(scope)
                }
            })
    }

    private var appMenuContent: PopoverMenuContent {
        let appName = Bundle.main.appDisplayName
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let title = version.map { "\(appName) v\($0)" } ?? appName
        return PopoverMenuContent(
            header: title,
            items: [
                PopoverMenuItem(
                    title: String(localized: "Changelog"),
                    systemImage: "clock.arrow.trianglehead.2.counterclockwise.rotate.90"
                ) {
                    if let url = URL(string: "https://github.com/sauravsz/szcast/releases") {
                        openURL(url)
                    }
                },
                PopoverMenuItem(title: String(localized: "About szcast"), systemImage: "info.circle") {
                    core.settingsCoordinator.showAbout()
                },
                PopoverMenuItem(
                    title: String(localized: "Settings"), systemImage: "gearshape", shortcut: "⌘,"
                ) {
                    core.settingsCoordinator.showSettings()
                },
                PopoverMenuItem(
                    title: String(localized: "Quit \(appName)"),
                    systemImage: "rectangle.portrait.and.arrow.right",
                    startsSection: true, isDestructive: true
                ) {
                    NSApp.terminate(nil)
                }
            ])
    }

    /// The one source every menu path addresses rows through, so none can disagree.
    var menuContent: PaletteMenuContent? {
        switch openMenu {
        case .actions:
            if let (widgetIndex, slot) = selectedWidgetSlot {
                let page = vm.widgetPageByID[slot.id] ?? 0
                let rawMenu = WidgetActionPanelBuilder.menuContent(
                    for: slot,
                    index: widgetIndex,
                    page: page,
                    core: core,
                    widgetStore: widgetStore,
                    extensions: extensions,
                    widgetManager: widgetManager,
                    onConfigure: { widgetActions.configureWidgetSlot(slot) },
                    onShowError: { message in
                        Task {
                            _ = await core.reportFailure(
                                title: String(localized: "Widget Error"),
                                message: message,
                                symbol: "exclamationmark.triangle",
                                recovery: nil)
                        }
                    })
                let filtered = rawMenu.matching(
                    ActionMenuSearchQuery(vm.menuQuery),
                    rawQuery: vm.menuQuery,
                    learningSnapshot: core.learningStore.snapshot(for: .actionMenu),
                    learningContext: core.currentLearningContext())
                return PaletteMenuContent(
                    popover: filtered.content, selection: $menuHighlight.row,
                    visibleRows: Theme.Size.appMenuVisibleRows,
                    search: PopoverMenu.Search(
                        placeholder: String(localized: "Search actions…"), placement: .bottom),
                    onActivate: activateMenuItem, preferredSelection: filtered.bestMatch)
            }
            let (resolved, preview) = resolvedScreenWithPreview()
            guard snapshotCoordinator.menuSnapshotGeneration == preview.snapshot.generation else {
                return nil
            }
            if let stamp = snapshotCoordinator.menuActionStamp {
                guard preview.snapshot.validatedIndex(for: stamp) != nil else { return nil }
            } else if !preview.snapshot.rowIDs.isEmpty {
                return nil
            }
            return resolved.menuContent(
                at: preview.selectedIndex, searchQuery: ActionMenuSearchQuery(vm.menuQuery),
                menuSelection: $menuHighlight.row,
                onActivate: activateMenuItem)
        case .openWith(let targetURL):
            let filtered = OpenWithMenu.content(for: targetURL, core: core)
                .matching(
                    ActionMenuSearchQuery(vm.menuQuery),
                    rawQuery: vm.menuQuery,
                    learningSnapshot: core.learningStore.snapshot(for: .actionMenu),
                    learningContext: core.currentLearningContext())
            return PaletteMenuContent(
                popover: filtered.content, selection: $menuHighlight.row,
                visibleRows: Theme.Size.appMenuVisibleRows,
                search: PopoverMenu.Search(
                    placeholder: String(localized: "Search applications…"), placement: .bottom),
                onActivate: activateMenuItem, preferredSelection: filtered.bestMatch)
        case .app:
            let filtered = appMenuContent.matching(
                ActionMenuSearchQuery(vm.menuQuery),
                rawQuery: vm.menuQuery,
                learningSnapshot: core.learningStore.snapshot(for: .actionMenu),
                learningContext: core.currentLearningContext())
            return PaletteMenuContent(
                popover: filtered.content, selection: $menuHighlight.row,
                visibleRows: Theme.Size.appMenuVisibleRows,
                search: PopoverMenu.Search(
                    placeholder: String(localized: "Search for actions…"), placement: .bottom),
                onActivate: activateMenuItem, preferredSelection: filtered.bestMatch)
        case .clipboardFilter:
            return headerMenu(
                clipboardFilterContent, width: metrics.size.clipboardFilterMenuWidth)
        case .fileSearchFilter:
            return headerMenu(fileSearchFilterContent, width: metrics.size.fileSearchFilterMenuWidth)
        case .emojiCategory:
            return headerMenu(emojiCategoryContent, width: metrics.size.emojiCategoryMenuWidth)
        case .dictionaryScope:
            return headerMenu(dictionaryScopeContent, width: metrics.size.fileSearchFilterMenuWidth)
        case .aiModel:
            guard let modelMenu else { return nil }
            let query = vm.menuQuery
            return headerMenu(modelMenu.content, width: metrics.size.menuWidth) { index in
                guard self.modelMenu === modelMenu, vm.menuQuery == query else { return }
                activateMenuItem(index)
            }
        case .aiReasoning:
            return headerMenu(
                AIModelMenu.reasoning(
                    coordinator: core.aiChatCoordinator, chat: quickAI),
                width: metrics.size.menuWidth)
        case .aiAttachments:
            guard !quickAI.pendingAttachments.isEmpty else { return nil }
            return headerMenu(
                AIModelMenu.attachments(
                    coordinator: core.aiChatCoordinator, chat: quickAI),
                width: metrics.size.menuWidth)
        case .argumentOptions:
            guard let field = argumentOptionsField,
                let popover = headerAccessory?.optionsMenu(field)
            else { return nil }
            return headerMenu(popover, width: metrics.size.menuWidth)
        case .inputOptions(let corner):
            guard let inputOptions else { return nil }
            let width: CGFloat =
                switch corner {
                case .belowControl(let frame, _): max(metrics.size.formMenuMinimumWidth, frame.width)
                default: metrics.size.formMenuMinimumWidth
                }
            return headerMenu(
                inputOptions, width: width, extraRowsHeight: metrics.size.formMenuExtraRowsHeight)
        case .extensionAccessory:
            return extensionCommandScreen?.searchAccessoryMenu(
                searchQuery: ActionMenuSearchQuery(vm.menuQuery),
                menuSelection: $menuHighlight.row, onActivate: activateMenuItem)
        case nil: return nil
        }
    }
}
