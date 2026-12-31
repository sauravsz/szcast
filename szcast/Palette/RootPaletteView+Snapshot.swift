import SwiftUI

extension RootPaletteView {
    var snapshotMode: String {
        isCollapsed ? "\(vm.mode.rawValue):compact" : vm.mode.rawValue
    }

    var activeFilter: String {
        switch vm.mode {
        case .clipboard: String(describing: vm.clipboardFilter)
        case .fileSearch: String(describing: vm.fileSearchFilter)
        case .emoji: String(describing: vm.emojiCategoryFilter)
        case .dictionary: String(describing: dictionary.scope)
        case .snippets: vm.snippetFolderPath ?? ""
        default: ""
        }
    }

    static func rowIDs(in screen: any PaletteScreen) -> [String] {
        func extract<S: PaletteScreen>(_ resolved: S) -> [String] {
            resolved.rows.map { ($0.id as? String) ?? String(describing: $0.id) }
        }
        return extract(screen)
    }

    func snapshotInput(for screen: any PaletteScreen) -> PaletteSnapshotInput {
        PaletteSnapshotInput(
            mode: snapshotMode,
            query: vm.query,
            filter: activeFilter,
            rowIDs: Self.rowIDs(in: screen))
    }

    private func effectiveLanding(
        in screen: any PaletteScreen, rowIDs: [String], restoringSelection: Bool
    ) -> Int {
        let restored = restoringSelection ? vm.restoredIndex(in: rowIDs) : nil
        return restored ?? screen.landingSelection
    }

    private func previewSnapshot(for screen: any PaletteScreen) -> PaletteSnapshotResolution {
        let input = snapshotInput(for: screen)
        return snapshotCoordinator.tracker.preview(
            mode: input.mode,
            query: input.query,
            filter: input.filter,
            rowIDs: input.rowIDs,
            currentSelection: vm.selection,
            landingSelection: effectiveLanding(
                in: screen, rowIDs: input.rowIDs,
                restoringSelection: vm.restoredSelection != nil))
    }

    func resolvedScreenWithPreview() -> (
        screen: any PaletteScreen, preview: PaletteSnapshotResolution
    ) {
        var currentScreen = screen
        let preview = previewSnapshot(for: currentScreen)
        if var launcher = currentScreen as? LauncherScreen {
            launcher.snapshotGeneration = preview.snapshot.generation
            launcher.displaySelection = preview.selectedIndex
            currentScreen = launcher
        }
        return (currentScreen, preview)
    }

    @discardableResult
    func reconcileSnapshot(
        screen: any PaletteScreen,
        forceLanding: Bool = false,
        restoringSelection: Bool = false
    ) -> PaletteSnapshotResolution {
        let input = snapshotInput(for: screen)
        let previousSelection = vm.selection
        let landing = effectiveLanding(
            in: screen, rowIDs: input.rowIDs, restoringSelection: restoringSelection)
        let resolution = snapshotCoordinator.tracker.reconcile(
            mode: input.mode,
            query: input.query,
            filter: input.filter,
            rowIDs: input.rowIDs,
            currentSelection: previousSelection,
            landingSelection: landing,
            forceLanding: forceLanding)
        if resolution.selectedIndex != previousSelection {
            vm.selection = resolution.selectedIndex
            if !forceLanding, resolution.preservedSelection {
                scroll = ScrollIntent(kind: .follow)
            } else if resolution.generationChanged {
                scroll = ScrollIntent(kind: resolution.selectedIndex == 0 ? .top : .center)
            }
        }
        return resolution
    }

    func resolvedScreenWithReconcile(
        forceLanding: Bool = false,
        restoringSelection: Bool = false
    ) -> (screen: any PaletteScreen, resolution: PaletteSnapshotResolution) {
        var currentScreen = screen
        let resolution = reconcileSnapshot(
            screen: currentScreen, forceLanding: forceLanding,
            restoringSelection: restoringSelection)
        if var launcher = currentScreen as? LauncherScreen {
            launcher.snapshotGeneration = resolution.snapshot.generation
            launcher.displaySelection = resolution.selectedIndex
            currentScreen = launcher
        }
        return (currentScreen, resolution)
    }

    func validateLauncherStamp(
        _ stamp: ActivationStamp
    ) -> (screen: LauncherScreen, index: Int)? {
        guard vm.mode == .launcher, !isCollapsed else { return nil }
        var launcher = makeLauncherScreen(snapshotGeneration: snapshotCoordinator.tracker.current.generation)
        let resolution = reconcileSnapshot(screen: launcher)
        guard let index = resolution.snapshot.validatedIndex(for: stamp) else { return nil }
        launcher.snapshotGeneration = resolution.snapshot.generation
        launcher.displaySelection = index
        return (launcher, index)
    }

    func makeEmojiScreen() -> EmojiScreen {
        EmojiScreen(
            index: emojiIndex, frequent: frequentEmoji, pinned: core.pinnedEmoji, core: core, vm: vm,
            tone: settings.emojiSkinTone, defaultColumns: settings.emojiGridColumns,
            openActions: openActions,
            commitSelection: commitEmojiSelection)
    }

    func commitLauncherSelection(_ index: Int) {
        guard vm.mode == .launcher else { return }
        let launcher = makeLauncherScreen(snapshotGeneration: snapshotCoordinator.tracker.current.generation)
        let input = snapshotInput(for: launcher)
        snapshotCoordinator.tracker.commitSelection(
            index: index,
            mode: input.mode,
            query: input.query,
            filter: input.filter,
            rowIDs: input.rowIDs)
    }

    private func commitEmojiSelection(_ index: Int) {
        guard vm.mode == .emoji else { return }
        let emoji = makeEmojiScreen()
        let input = snapshotInput(for: emoji)
        snapshotCoordinator.tracker.commitSelection(
            index: index,
            mode: input.mode,
            query: input.query,
            filter: input.filter,
            rowIDs: input.rowIDs)
    }

    var hasMarkedText: Bool {
        (hostWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    var keyOwner: PaletteState.KeyOwner { vm.keyOwner(markedText: hasMarkedText) }

    func handleFormReturn(_ press: KeyPress) -> KeyPress.Result {
        guard !vm.isEditingField else { return .ignored }
        let modifiers = press.modifiers.intersection([.command, .control, .option, .shift])
        guard modifiers == .command else { return .ignored }
        activateSelection()
        return .handled
    }

    var isExtensionForm: Bool {
        vm.mode == .extensionCommand && extensionScreen.kind == .form
    }

    var menuOpen: Bool { openMenu != nil }
}
