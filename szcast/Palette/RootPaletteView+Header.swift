import SwiftUI

extension RootPaletteView {
    var topDragStrip: some View {
        Color.clear
            // Compact, it stops at the capsule, so a button keeps its whole press.
            .frame(width: compactCapsuleWidth, height: metrics.size.headerPadding)
            .windowDraggable(settings.paletteDraggable, onBegan: beginDrag, onEnded: endDrag)
    }

    /// A header sliver nothing occupies — safe to drag; the search field handles its own.
    private func headerGutter(width: CGFloat) -> some View {
        Color.clear
            .frame(width: width)
            .windowDraggable(settings.paletteDraggable, onBegan: beginDrag, onEnded: endDrag)
    }

    private func beginDrag() { core.paletteCoordinator.beginPaletteDrag() }
    private func endDrag() { core.paletteCoordinator.endPaletteDrag() }

    /// A command can push a Form over its own list, which takes the keyboard mid-session.
    func applySearchFieldHiding(_ hidden: Bool) {
        searchFocused = !hidden
        if hidden { vm.query = "" }
    }

    func header(accessory: PaletteHeaderAccessory?) -> some View {
        VStack(spacing: 0) {
            headerBar(accessory: accessory)
                // The field stops where the capsule will, so it never runs under a button.
                .frame(width: compactCapsuleWidth)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Behind the row, which a glass container would otherwise paint over.
                .background(alignment: .topLeading) {
                    if bareWindow {
                        CompactBar(
                            commands: compactCommands, selection: compactSelection.command,
                            onRun: runCompactCommand, onSettled: { hostWindow?.invalidateShadow() })
                    }
                }
        }
        // Next turn, once the show's `land()` and search refocus are done, so neither undoes it.
        .onChange(of: vm.pendingArgument) { _, request in
            guard let request else { return }
            Task { @MainActor in
                focusPendingArgument(request, requiresKeyWindow: true)
            }
        }
        .onChange(of: argumentFocused) { _, field in vm.noteEditingField(field != nil) }
        .onChange(of: quickAI.pendingAttachments.map(\.id)) { refreshAttachmentsMenu() }
    }

    var compactCommands: [CommandID] {
        settings.compactBarCommands.filter(appIndex.isCommandEnabled)
    }

    var compactWidgetsBody: some View {
        let slots = visibleWidgetSlots
        return WidgetRowView(
            slots: slots,
            compact: true,
            selectedIndex: selectedWidgetSlot?.index,
            pagesByID: vm.widgetPageByID,
            showSlotBadges: vm.optionCommandHeld && selectedWidgetSlot == nil,
            showItemBadgesForSelected: vm.commandHeld || vm.optionCommandHeld,
            onSelectSlot: { idx in
                vm.selectedWidgetIndex = idx
            },
            onSetPage: { widgetID, page in
                vm.widgetPageByID[widgetID] = page
            },
            onConfigureSlot: { slot in
                widgetActions.configureWidgetSlot(slot)
            },
            onShowError: { title, message in
                Task {
                    _ = await core.reportFailure(
                        title: title, message: message,
                        symbol: "exclamationmark.triangle",
                        recovery: nil)
                }
            },
            onRightClickSlot: { idx in
                vm.selectedWidgetIndex = idx
                vm.noteWidgetAction(.openActions)
            }
        )
        .padding(.horizontal, metrics.spacing.md)
        .padding(.top, metrics.size.compactHeight + metrics.spacing.md)
        .padding(.bottom, metrics.spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.container, edges: .top)
    }

    func resetCompactSelection() {
        compactSelection.command = nil
        if isCollapsed { vm.selectedWidgetIndex = nil }
    }

    func moveCompactSelection(_ step: Int, modifiers: EventModifiers = []) -> Bool {
        guard bareWindow, vm.query.isEmpty, !hasMarkedText, !menuOpen,
            !vm.isControlListOpen,
            modifiers.isDisjoint(with: [.command, .control, .option, .shift])
        else { return false }
        compactSelection.move(by: step, commands: compactCommands)
        return true
    }

    func activateCompactSelection() {
        guard let command = compactSelection.command else { return }
        runCompactCommand(command)
    }

    func runCompactCommand(_ command: CommandID) {
        guard bareWindow, vm.isVisible, compactCommands.contains(command) else { return }
        withTransaction(\.disablesAnimations, true) {
            core.launcherCoordinator.runCommand(command)
        }
    }

    /// Where the compact capsule ends beside its buttons; nil outside the shortcut bar.
    private var compactCapsuleWidth: CGFloat? {
        guard bareWindow else { return nil }
        return CompactBarGeometry(metrics: metrics, count: compactCommands.count)
            .capsuleWidth(revealed: true)
    }

    private func headerBar(accessory: PaletteHeaderAccessory?) -> some View {
        HStack(alignment: .center, spacing: 0) {
            // Matches the list rows and section headers' own indent below.
            headerGutter(width: metrics.spacing.md * 2)
            // Every sub-screen leaves the same way, so the slot reads the same on all of them.
            if vm.mode != .launcher {
                HeaderBackButton(
                    label: hasBackStep ? String(localized: "Back") : String(localized: "Close"),
                    help: backHelp,
                    action: goBack)
            } else if settings.appThemePreset.isFunUs {
                ZStack {
                    Circle()
                        .fill(DashboardPalette.rausch)
                        .frame(width: 24, height: 24)
                    Image(systemName: vm.mode.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DashboardPalette.onAccent)
                }
                .frame(width: metrics.size.headerIconSlot)
                .windowDraggable(settings.paletteDraggable, onBegan: beginDrag, onEnded: endDrag)
            } else {
                Image(systemName: vm.mode.systemImage)
                    .font(metrics.typography.headerIcon)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: metrics.size.headerIconSlot)
                    .windowDraggable(settings.paletteDraggable, onBegan: beginDrag, onEnded: endDrag)
            }
            // slot + xl equals a row's icon + lg, so the query starts where the row titles do.
            headerGutter(width: metrics.spacing.xl)
            // One structural position: a field inside a branch loses first responder when it flips.
            headerField(accessory: accessory)
                .simultaneousGesture(TapGesture().onEnded { resetCompactSelection() })
            if let accessory {
                headerGutter(width: metrics.spacing.sm)
                accessory.view
                // Given room last: at the default priority it would split it with the field.
                Spacer(minLength: 0).layoutPriority(-1)
            }
            if tabOpensChat {
                headerGutter(width: metrics.spacing.md)
                quickAITabHint
            }
            if !isCollapsed, vm.mode == .snippets, let folderPath = vm.snippetFolderPath {
                headerGutter(width: metrics.spacing.md)
                SnippetFolderBreadcrumbButton(path: folderPath) {
                    vm.snippetFolderPath = nil
                }
            }
            if !isCollapsed, vm.mode == .clipboard {
                headerGutter(width: metrics.spacing.md)
                ClipboardFilterButton(
                    filter: vm.clipboardFilter, isOpen: openMenu == .clipboardFilter,
                    action: toggleClipboardFilter)
            }
            if !isCollapsed, vm.mode == .fileSearch {
                headerGutter(width: metrics.spacing.md)
                HeaderMenuButton(
                    title: vm.fileSearchFilter.title, systemImage: vm.fileSearchFilter.systemImage,
                    isOpen: openMenu == .fileSearchFilter,
                    help: String(localized: "Filter by type  ⌘P"),
                    action: toggleFileSearchFilter)
            }
            if !isCollapsed, vm.mode == .emoji {
                if settings.aiEnabled, !vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    headerGutter(width: metrics.spacing.sm)
                    EmojiAISearchButton(
                        isActive: vm.emojiShowingAIResults,
                        isSearching: emojiAISearch.isSearching(for: vm.query),
                        modelName: emojiAISearch.activeModelName ?? currentSelectedEmojiModelName
                    ) {
                        vm.emojiShowingAIResults.toggle()
                    }
                    .fixedSize()
                }
                headerGutter(width: metrics.spacing.md)
                HeaderMenuButton(
                    title: vm.emojiCategoryFilter.title,
                    systemImage: vm.emojiCategoryFilter.systemImage,
                    isOpen: openMenu == .emojiCategory,
                    help: String(localized: "Filter by category  ⌘P"),
                    action: toggleEmojiCategory)
            }
            if !isCollapsed, vm.mode == .dictionary, dictionary.hasThesaurus {
                headerGutter(width: metrics.spacing.md)
                HeaderMenuButton(
                    title: dictionary.scope.title, systemImage: dictionary.scope.systemImage,
                    isOpen: openMenu == .dictionaryScope,
                    help: String(localized: "Dictionary or thesaurus  ⌘P"),
                    action: toggleDictionaryScope)
            }
            if !isCollapsed, vm.mode == .ai {
                headerGutter(width: metrics.spacing.md)
                AIModelButton(
                    title: core.aiChatCoordinator.selectedModelTitle(for: quickAI),
                    icon: core.aiChatCoordinator.selectedModelIcon(for: quickAI),
                    isOpen: openMenu == .aiModel,
                    action: toggleAIModel)
                if !core.aiChatCoordinator.reasoningEfforts(for: quickAI).isEmpty {
                    headerGutter(width: metrics.spacing.md)
                    AIReasoningButton(
                        title: core.aiChatCoordinator.selectedReasoningTitle(for: quickAI),
                        isOpen: openMenu == .aiReasoning,
                        action: toggleAIReasoning)
                }
            }
            if !isCollapsed, let command = extensionCommandScreen,
                let accessory = command.searchAccessory
            {
                headerGutter(width: metrics.spacing.md)
                command.searchAccessoryButton(
                    accessory, isOpen: openMenu == .extensionAccessory,
                    action: toggleExtensionSearchAccessory)
            }
            if isCollapsed {
                if let meeting = core.calendarCoordinator.cardedMeeting {
                    CompactNextMeetingPill(meeting: meeting)
                }
                UpdatePill()
            }
            // The slack above and below, so the pill stays concentric with the capsule.
            headerGutter(
                width: bareWindow ? metrics.size.headerPadding : metrics.spacing.md * 2)
        }
        // Identical metrics in both states, so typing can't move the search bar.
        .frame(height: metrics.size.headerHeight)
        .padding(.top, metrics.size.headerPadding)
        .padding(.bottom, isCollapsed ? metrics.size.headerPadding : 0)
        .frame(maxWidth: .infinity)
    }

    /// Mode-gated ahead of the cast, which would otherwise cost every other mode a list build.
    var extensionCommandScreen: ExtensionCommandScreen? {
        guard vm.mode == .extensionCommand else { return nil }
        return screen as? ExtensionCommandScreen
    }

    /// Whichever screen offers one; the compact bar has no room for it.
    var headerAccessory: PaletteHeaderAccessory? {
        guard !isCollapsed else { return nil }
        let (resolved, preview) = resolvedScreenWithPreview()
        return resolved.headerAccessory(at: preview.selectedIndex, focus: $argumentFocused)
    }

    /// Nothing else advertises Tab, so the launcher says where it goes.
    private var quickAITabHint: some View {
        BarButton(chrome: .rounded, action: cycleMode) {
            HStack(spacing: metrics.spacing.sm) {
                Text("Quick AI")
                    .font(metrics.typography.bar)
                    .foregroundStyle(Theme.Colors.textSecondary)
                KeyCapChip(text: "⇥", style: .outline)
                    .accessibilityHidden(true)
            }
        }
        .tooltip(String(localized: "Press Tab to ask Quick AI"), edge: .bottom)
    }

    /// Resolved through `PaletteTabAction`, so the hint cannot promise the wrong destination.
    private var tabOpensChat: Bool {
        guard !isCollapsed, headerAccessory?.fieldNames.isEmpty ?? true else { return false }
        return PaletteTabAction.resolve(
            mode: vm.mode, aiEnabled: settings.aiEnabled,
            clipboardEnabled: settings.clipboardEnabled) == .ask
    }

    var hidesSearchField: Bool { !isCollapsed && screen.hidesSearchField }

    private var currentSelectedEmojiModelName: String? {
        guard let selected = core.aiSettings.defaultModel else { return nil }
        switch selected {
        case .appleIntelligence: return AppleIntelligence.title
        case .localText(let id): return DictationTextModel(rawValue: id)?.title ?? id
        default: return selected.model
        }
    }

    func hidesSearchField(accessory: PaletteHeaderAccessory?) -> Bool {
        guard !isCollapsed, accessory?.fieldNames.isEmpty ?? true else { return false }
        return screen.hidesSearchField
    }

    /// The field, kept mounted and hidden rather than swapped: a branch would tear its editor down.
    private func headerField(accessory: PaletteHeaderAccessory?) -> some View {
        let prompt = searchPrompt(accessory: accessory)
        let width = searchFieldWidth(accessory: accessory, prompt: prompt)
        let hidden = hidesSearchField(accessory: accessory)
        return searchField(prompt: prompt)
            // A ceiling, not a size, so the row squeezes a long query before the strip overruns.
            .frame(minWidth: width.map { min($0, metrics.size.searchFieldMinWidth) }, maxWidth: width)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }

    /// Fixed only where something shares the row: the accessory strip, or a screen's own title.
    private func searchFieldWidth(accessory: PaletteHeaderAccessory?, prompt: String) -> CGFloat? {
        if hidesSearchField(accessory: accessory) { return nil }
        return accessory.map { searchFieldWidth(for: $0, prompt: prompt) }
    }

    /// Capped to keep the strip on screen; empty, it measures the prompt so the strip follows it.
    private func searchFieldWidth(for accessory: PaletteHeaderAccessory, prompt: String) -> CGFloat {
        let font = metrics.typography.searchFieldNSFont
        let text = vm.query.isEmpty ? prompt : vm.query
        let typed = (text as NSString).size(withAttributes: [.font: font]).width
        let chrome = metrics.size.headerIconSlot + metrics.spacing.md * 3 + metrics.spacing.sm + metrics.spacing.xl
        let room = metrics.size.panelWidth - accessory.width - chrome
        // +8pt trailing breathing room so the text, caret, and selection never collide with the accessory.
        return min(
            max(typed + metrics.scaled(8), metrics.scaled(24)),
            max(room, metrics.size.searchFieldMinWidth))
    }

    private func searchPrompt(accessory: PaletteHeaderAccessory?) -> String {
        // Squeezed to the caret, the field has no room for a prompt; beside one it keeps it.
        if accessory?.placement == .afterQuery, vm.mode != .ai { return "" }
        if vm.mode == .extensionCommand, let placeholder = extensionScreen.searchPlaceholder {
            return placeholder
        }
        if core.autofillCoordinator.compactProvider != nil {
            return String(localized: "Type to search all logins.")
        }
        return vm.mode.placeholder
    }

    /// The one search field — empty it's a drag handle, and any text hands every press to editing.
    private func searchField(prompt: String) -> some View {
        _ = vm.isComposing
        return PaletteSearchField(prompt: prompt)
            .focused($searchFocused)
            // Never branches on query — that tore down the field editor mid-keystroke once.
            .overlay {
                if settings.paletteDraggable {
                    EmptyFieldDragHandle(
                        // Marked text leaves `query` empty, and composing it is still editing.
                        isEmpty: vm.query.isEmpty && !hasMarkedText,
                        onBegan: beginDrag, onEnded: endDrag,
                        // A press that never moved was aimed at the field the handle covers.
                        onClick: { searchFocused = true })
                }
            }
    }

    /// The Uninstall screen's primary action is destructive, so its pill isn't white.
    private var pillTint: Color {
        vm.mode == .uninstall ? Theme.Colors.destructive : .primary
    }

    func bottomBar(
        pillLabel: String, showActionGroup: Bool, formPrimaryShortcut: Bool,
        primaryActionEnabled: Bool, showActions: Bool
    ) -> some View {
        // Floating controls, no bar; the edge dissolve ghosts the rows passing beneath.
        HStack(spacing: metrics.spacing.xs) {
            HStack(spacing: 0) {
                appMenuButton
                    .layoutPriority(1)
                if let provider = core.autofillCoordinator.compactProvider {
                    Text(verbatim: provider.displayName)
                        .font(metrics.typography.bar)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .padding(.leading, metrics.spacing.sm)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    UpdatePill()
                }
            }
            .modifier(ExtensionToastSlot(extensions: extensions, showing: vm.mode == .extensionCommand))
            Spacer(minLength: 0)
            if showActionGroup {
                actionGroup(
                    pillLabel: pillLabel, formPrimaryShortcut: formPrimaryShortcut,
                    primaryActionEnabled: primaryActionEnabled,
                    showActions: showActions
                )
            }
        }
        .padding(.horizontal, metrics.spacing.md)
        .frame(height: metrics.size.bottomBarHeight)
        .frame(maxWidth: .infinity)
    }

    private var appMenuButton: some View {
        MenuCircleButton {
            if openMenu == .app { closeMenus() } else { open(.app, highlighting: 0) }
        }
    }

    private func actionGroup(
        pillLabel: String, formPrimaryShortcut: Bool, primaryActionEnabled: Bool, showActions: Bool
    ) -> some View {
        HStack(spacing: 2) {
            BarButton(action: activateSelection) {
                HStack(spacing: metrics.spacing.sm) {
                    Text(pillLabel)
                        .font(metrics.typography.bar)
                        .foregroundStyle(pillTint)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if formPrimaryShortcut {
                        HStack(spacing: metrics.spacing.xxs) {
                            KeyCapChip(text: "⌘", style: .outline)
                            KeyCapChip(text: "↵", style: .outline)
                        }
                        .fixedSize()
                        .accessibilityHidden(true)
                    } else {
                        KeyCapChip(text: "↵", style: .outline)
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                }
            }
            .disabled(!primaryActionEnabled)
            if showActions {
                BarButton(action: toggleActions) {
                    HStack(spacing: metrics.spacing.sm) {
                        Text("Actions")
                            .font(metrics.typography.bar)
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: metrics.spacing.xxs) {
                            KeyCapChip(text: "⌘", style: .outline)
                            KeyCapChip(text: "K", style: .outline)
                        }
                        .fixedSize()
                        .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(metrics.spacing.xs)
        .frosted(in: Capsule())
    }
}
