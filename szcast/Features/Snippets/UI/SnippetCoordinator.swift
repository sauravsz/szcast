import AppKit
#if canImport(TextDeliveryCore)
import TextDeliveryCore
#endif

@MainActor
@Observable
final class SnippetCoordinator {
    private(set) var editor: SnippetEditorSession?
    private let store: SnippetsStore
    private let listener: SnippetKeywordListener
    private let injector: TextInjector
    private let clipboardStore: ClipboardStore
    private let appIndex: AppIndex
    private let settings: AppSettings
    private let windowController: PaletteWindowController
    private let paletteCoordinator: PaletteCoordinator
    private let palette: PaletteState
    /// Routed out so `MessageHUDController` stays owned by `AppCore`.
    private let showMessage: @MainActor (String, DialogTone) -> Void
    /// The consent dialog stays owned by the composition root.
    private unowned let core: AppCore

    init(
        store: SnippetsStore,
        listener: SnippetKeywordListener,
        injector: TextInjector,
        clipboardStore: ClipboardStore,
        appIndex: AppIndex,
        settings: AppSettings,
        windowController: PaletteWindowController,
        paletteCoordinator: PaletteCoordinator,
        palette: PaletteState,
        showMessage: @escaping @MainActor (String, DialogTone) -> Void,
        core: AppCore
    ) {
        self.store = store
        self.listener = listener
        self.injector = injector
        self.clipboardStore = clipboardStore
        self.appIndex = appIndex
        self.settings = settings
        self.windowController = windowController
        self.paletteCoordinator = paletteCoordinator
        self.palette = palette
        self.showMessage = showMessage
        self.core = core
    }

    // MARK: - Feature switch

    func revealSnippetsInFinder() {
        NSWorkspace.shared.open(store.snippetsDirectory)
    }

    /// Points the library at a folder as it is; nothing is moved out of the old one.
    func chooseSnippetsFolder() {
        let currentDir = store.snippetsDirectory
        Task {
            guard
                let url = await FolderPicker.choose(
                    message: String(localized: "Choose the folder your snippets are kept in."),
                    startingAt: currentDir)
            else { return }
            settings.snippetsFolder = AppPaths.contentFolderSetting(for: url, named: "Snippets")
        }
    }

    func resetSnippetsFolder() {
        settings.snippetsFolder = nil
    }

    /// The switch funnels here so enabling, which is also consent, confirms first.
    func setSnippetsEnabled(_ enabled: Bool) {
        guard enabled != settings.snippetsEnabled else { return }
        if !enabled {
            settings.snippetsEnabled = false
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        Task {
            guard
                await core.confirm(
                    title: String(localized: "Enable snippets?"),
                    message: String(
                        localized: """
                            Keyword expansion requires the Accessibility permission. Keystrokes stay on \
                            this Mac.
                            """),
                    symbol: "curlybraces", confirmTitle: String(localized: "Continue"), tone: .neutral,
                    confirmRole: .standard)
            else { return }

            settings.snippetsEnabled = true
            // The one prompt for this feature, raised from the gesture that asked for it.
            Permissions.ensureAccessibility()
        }
    }

    // MARK: - Feature presence

    /// Keeps snippet feature commands in root search when enabled while excluding individual snippets from root search.
    func applySnippetsLauncherPresence() {
        let commands: Set<CommandID> = [.searchSnippets, .createSnippet]
        appIndex.setCommandsVisible(commands, settings.snippetsEnabled)
        appIndex.setCommandsListed(commands, settings.snippetsShowInLauncher)
        appIndex.updateSnippets([], effectiveKeywords: [:])
    }

    /// Reconciles everything the switch owns; off tears down in dependency order.
    func applySnippetsEnabled() {
        if settings.snippetsEnabled {
            Task { await store.start() }
            // An unchanged library publishes no snapshot, so re-project what the store holds.
            applySnippetsLauncherPresence()
            startSnippetKeywordListener()
            return
        }
        listener.stop()
        injector.cancelAutomaticExpansion()
        if palette.mode == .snippetEditor { cancelSnippetEditing() }
        store.stop()
        applySnippetsLauncherPresence()
    }

    // MARK: - Browsing and editing

    /// The switch gates the browser, the way Search Files re-checks its own before opening.
    func showSnippets(query: String = "") {
        guard settings.snippetsEnabled else { return }
        paletteCoordinator.togglePalette(mode: .snippets, seeding: query.isEmpty ? nil : query)
    }

    func editSnippet(_ record: StoredSnippet?, initialFolder: String? = nil) {
        guard settings.snippetsEnabled else { return }
        let session = SnippetEditorSession(record: record)
        if record == nil, let initialFolder {
            session.folder = initialFolder
        }
        editor = session
        paletteCoordinator.showPalette(mode: .snippetEditor)
    }

    func duplicateSnippet(_ record: StoredSnippet) {
        guard settings.snippetsEnabled else { return }
        let editor = SnippetEditorSession(record: nil)
        editor.name = String(localized: "\(record.snippet.name) (Copy)")
        editor.text = record.snippet.text
        editor.folder = record.snippet.folder ?? ""
        editor.keyword = ""
        editor.icon = record.snippet.icon ?? ""
        editor.isEnabled = record.snippet.isEnabled
        editor.showsConfirmation = record.snippet.showsConfirmation
        self.editor = editor
        paletteCoordinator.showPalette(mode: .snippetEditor)
    }

    /// Starts from the text selected in the app in front, read through Accessibility, never ⌘C.
    func createSnippetFromSelection() {
        guard settings.snippetsEnabled else { return }
        let selection = paletteCoordinator.targetApp.flatMap(AccessibilityText.selection(in:))
        createSnippet(name: "", text: selection ?? "", keyword: "")
    }

    /// A link's batch, written only once the reader agrees; copies already here are skipped.
    func importSnippets(offered incoming: [Snippet]) async {
        await importExternalSnippets(incoming, sourceLabel: String(localized: "a link"))
    }

    func importSystemTextReplacements() async {
        guard settings.snippetsEnabled else { return }
        let items = TextReplacementSnippetImport.loadFromSystem()
        guard !items.isEmpty else {
            core.showMessage(String(localized: "No macOS Text Replacements found"), tone: .neutral)
            return
        }
        await importExternalSnippets(items, sourceLabel: String(localized: "macOS Text Replacements"))
    }

    func importAlfredSnippets() async {
        guard settings.snippetsEnabled else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Alfred Snippets")
        panel.prompt = String(localized: "Import")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let items: [Snippet]
        do {
            items = try await Task.detached(priority: .userInitiated) {
                try AlfredSnippetImport.parseURL(url)
            }.value
        } catch {
            await core.showNotice(
                title: String(localized: "Import Failed"), message: error.localizedDescription,
                symbol: "curlybraces", tone: .danger)
            return
        }
        guard !items.isEmpty else {
            core.showMessage(String(localized: "No Alfred snippets found"), tone: .neutral)
            return
        }
        await importExternalSnippets(items, sourceLabel: String(localized: "Alfred"))
    }

    private func importExternalSnippets(_ incoming: [Snippet], sourceLabel: String) async {
        guard settings.snippetsEnabled, !incoming.isEmpty else { return }
        // Matched as a backup import matches, so the same source twice leaves no second copy.
        let existing = Set(store.snippets.map { [$0.snippet.name, $0.snippet.text] })
        let fresh = incoming.filter { !existing.contains([$0.name, $0.text]) }
        guard !fresh.isEmpty else {
            return core.showMessage(String(localized: "Nothing new to import"), tone: .neutral)
        }
        let sample = ListFormatter.localizedString(byJoining: fresh.prefix(8).map(\.name))
        guard
            await core.confirm(
                title: String(localized: "Add \(fresh.count) snippets from \(sourceLabel)?"),
                message: sample,
                symbol: "curlybraces", confirmTitle: String(localized: "Add"), tone: .neutral,
                confirmRole: .standard)
        else { return }
        do {
            let created = try await store.importSnippets(fresh)
            core.showMessage(String(localized: "Imported \(created.count) snippets."))
        } catch {
            await core.showNotice(
                title: String(localized: "Import Failed"), message: error.localizedDescription,
                symbol: "curlybraces", tone: .danger)
        }
    }

    /// A new snippet already filled in, from a link; nothing is written until it is saved.
    func createSnippet(name: String, text: String, keyword: String) {
        guard settings.snippetsEnabled else { return }
        let editor = SnippetEditorSession(record: nil)
        editor.name = name
        editor.text = text
        editor.keyword = keyword
        if !text.isEmpty && name.isEmpty {
            editor.focusedField = .name
        }
        self.editor = editor
        paletteCoordinator.showPalette(mode: .snippetEditor)
    }

    func requestSnippetSave() {
        guard settings.snippetsEnabled, let editor, editor.canSave else { return }
        editor.isSaving = true
    }

    func saveSnippet(_ editor: SnippetEditorSession) async {
        guard settings.snippetsEnabled, !Task.isCancelled, self.editor === editor else { return }
        let snippet = editor.snippet
        defer { editor.isSaving = false }
        do {
            let confirmation: String
            if var record = editor.record {
                record.snippet = snippet
                try await store.save(record)
                confirmation = String(localized: "Snippet saved")
            } else {
                try await store.create(snippet)
                confirmation = String(localized: "Snippet created")
            }
            guard !Task.isCancelled, self.editor === editor else { return }
            cancelSnippetEditing()
            showMessage(confirmation, .success)
        } catch {
            guard !Task.isCancelled, self.editor === editor else { return }
            editor.errorMessage = error.localizedDescription
        }
    }

    func cancelSnippetEditing() {
        guard palette.mode == .snippetEditor else { return }
        if !palette.pop(preservingSelection: true) {
            paletteCoordinator.hidePalette()
            palette.prepare(mode: .launcher)
        }
        editor = nil
    }

    func editorDidClose(_ editor: SnippetEditorSession) {
        if self.editor === editor { self.editor = nil }
    }

    func showSnippetInFinder(_ record: StoredSnippet) {
        paletteCoordinator.hidePalette(restoreFocus: false)
        AppLauncher.showInFinder(record.fileURL)
    }

    func toggleSnippetPinned(id: StoredSnippet.ID) async {
        guard settings.snippetsEnabled, var record = store.record(id: id) else { return }
        record.snippet.isPinned.toggle()
        do {
            try await store.save(record)
        } catch {
            await core.showNotice(
                title: String(localized: "Couldn’t Save the Change"),
                message: error.localizedDescription, symbol: "pin", tone: .danger)
            return
        }
        guard palette.mode == .snippets,
            let index = store.browserRows(
                matching: palette.query, in: palette.snippetFolderPath
            ).firstIndex(where: { $0.id == id })
        else { return }
        let folderOffset = palette.query.trimmingCharacters(in: .whitespaces).isEmpty
            ? store.childFolders(in: palette.snippetFolderPath, includeDisabled: false).count
            : 0
        palette.selection = folderOffset + index
    }

    func deleteSnippet(id: StoredSnippet.ID) async {
        guard settings.snippetsEnabled, let record = store.record(id: id) else { return }
        guard
            await core.confirm(
                title: String(localized: "Delete “\(record.snippet.name)”?"),
                message: String(
                    localized: "This removes \(record.fileURL.lastPathComponent) from your snippets folder."),
                symbol: "doc.text", confirmTitle: String(localized: "Delete"))
        else { return }
        do {
            try await store.delete(id: id)
        } catch {
            await core.showNotice(
                title: String(localized: "Couldn’t Delete “\(record.snippet.name)”"),
                message: error.localizedDescription, symbol: "doc.text", tone: .danger)
        }
    }

    // MARK: - Folders

    func showFolderInFinder(at path: String) {
        paletteCoordinator.hidePalette(restoreFocus: false)
        NSWorkspace.shared.open(store.folderURL(for: path))
    }

    @discardableResult
    func createFolder(parentPath: String?) async -> SnippetFolder? {
        guard settings.snippetsEnabled else { return nil }
        let currentDepth = parentPath.map(SnippetFolderPath.depth) ?? 0
        guard currentDepth < SnippetFolderPath.maxDepth else {
            await core.showNotice(
                title: String(localized: "Folder Depth Limit Reached"),
                message: String(localized: "Snippet folders can be nested up to 3 levels deep."),
                symbol: "folder", tone: .neutral)
            return nil
        }
        guard let result = await core.configureSnippetFolder(
            isCreating: true, parentPath: parentPath, folder: nil)
        else { return nil }
        guard let targetPath = SnippetFolderPath.childPath(parent: parentPath, name: result.name) else {
            await core.showNotice(
                title: String(localized: "Invalid Folder Name"),
                message: String(localized: "Folder names cannot contain slashes or start with a dot."),
                symbol: "folder", tone: .danger)
            return nil
        }
        do {
            return try await store.createFolder(path: targetPath, metadata: result.metadata)
        } catch {
            await core.showNotice(
                title: String(localized: "Couldn’t Create Folder"),
                message: error.localizedDescription, symbol: "folder", tone: .danger)
            return nil
        }
    }

    func configureFolder(at path: String) {
        guard settings.snippetsEnabled, let existing = store.folder(at: path) else { return }
        Task {
            guard let result = await core.configureSnippetFolder(
                isCreating: false, parentPath: existing.parentPath, folder: existing)
            else { return }
            guard let newPath = SnippetFolderPath.childPath(
                parent: existing.parentPath, name: result.name)
            else {
                await core.showNotice(
                    title: String(localized: "Invalid Folder Name"),
                    message: String(localized: "Folder names cannot contain slashes or start with a dot."),
                    symbol: "folder", tone: .danger)
                return
            }
            do {
                var finalPath = path
                if newPath != path {
                    let renamed = try await store.renameFolder(from: path, to: newPath)
                    finalPath = renamed.path
                    if let current = palette.snippetFolderPath {
                        if current == path {
                            palette.snippetFolderPath = finalPath
                        } else if current.hasPrefix(path + "/") {
                            palette.snippetFolderPath =
                                finalPath + String(current.dropFirst(path.count))
                        }
                    }
                }
                if result.metadata != existing.metadata {
                    _ = try await store.updateFolderMetadata(result.metadata, at: finalPath)
                }
            } catch {
                await core.showNotice(
                    title: String(localized: "Couldn’t Update Folder"),
                    message: error.localizedDescription, symbol: "folder", tone: .danger)
            }
        }
    }

    func setFolderEnabled(_ enabled: Bool, at path: String) async {
        guard settings.snippetsEnabled, let folder = store.folder(at: path) else { return }
        var metadata = folder.metadata
        metadata.isEnabled = enabled
        do {
            _ = try await store.updateFolderMetadata(metadata, at: path)
            if !enabled, let current = palette.snippetFolderPath,
                current == path || current.hasPrefix(path + "/")
            {
                palette.snippetFolderPath = SnippetFolderPath.parent(of: path)
            }
        } catch {
            await core.showNotice(
                title: String(localized: "Couldn’t Update Folder"),
                message: error.localizedDescription, symbol: "folder", tone: .danger)
        }
    }

    func deleteFolder(at path: String) async {
        guard settings.snippetsEnabled, let folder = store.folder(at: path) else { return }
        let snippetTotal = store.snippetCount(in: path, includeDisabled: true)
        let subfolderTotal = store.subfolderCount(in: path, includeDisabled: true)
        let message: String
        if snippetTotal == 0 && subfolderTotal == 0 {
            message = String(localized: "This removes the empty folder from your snippets directory.")
        } else {
            message = String(
                localized: """
                    This permanently deletes “\(folder.name)” and all \(snippetTotal) snippets inside it.
                    """)
        }
        guard
            await core.confirm(
                title: String(localized: "Delete Folder “\(folder.name)”?" ),
                message: message,
                symbol: "folder.fill", confirmTitle: String(localized: "Delete Folder"))
        else { return }
        do {
            try await store.deleteFolder(at: path)
            if let current = palette.snippetFolderPath,
                current == path || current.hasPrefix(path + "/")
            {
                palette.snippetFolderPath = SnippetFolderPath.parent(of: path)
            }
        } catch {
            await core.showNotice(
                title: String(localized: "Couldn’t Delete “\(folder.name)”"),
                message: error.localizedDescription, symbol: "folder", tone: .danger)
        }
    }

    func moveSnippetToFolderPrompt(_ record: StoredSnippet) async {
        guard settings.snippetsEnabled else { return }
        let folderPaths = store.folders.map(\.path)
        var options: [DialogAction] = [
            DialogAction(title: String(localized: "None (Root)"), role: .standard)
        ]
        options.append(contentsOf: folderPaths.map { path in
            DialogAction(
                title: path.split(separator: "/").joined(separator: " / "),
                role: .standard)
        })
        options.append(DialogAction(title: String(localized: "Cancel"), role: .cancel))

        let choice = await core.choose(
            title: String(localized: "Move “\(record.snippet.name)”"),
            message: String(localized: "Choose a destination folder."),
            symbol: "folder",
            options: options,
            defaultIndex: 0)
        guard choice < options.count - 1 else { return }
        let targetFolder: String? = choice == 0 ? nil : folderPaths[choice - 1]
        await moveSnippet(id: record.id, toFolder: targetFolder)
    }

    func moveSnippet(id: StoredSnippet.ID, toFolder targetFolder: String?) async {
        guard settings.snippetsEnabled, var updated = store.record(id: id) else { return }
        guard targetFolder != updated.snippet.folder else { return }
        updated.snippet.folder = targetFolder
        do {
            try await store.save(updated)
            showMessage(
                targetFolder.map {
                    String(localized: "Moved to \($0)")
                } ?? String(localized: "Moved to Snippets root"),
                .success)
        } catch {
            await core.showNotice(
                title: String(localized: "Couldn’t Move Snippet"),
                message: error.localizedDescription, symbol: "folder", tone: .danger)
        }
    }

    func setSnippetEnabled(_ enabled: Bool, id: StoredSnippet.ID) async {
        guard settings.snippetsEnabled, var updated = store.record(id: id) else { return }
        guard updated.snippet.isEnabled != enabled else { return }
        updated.snippet.isEnabled = enabled
        do {
            try await store.save(updated)
        } catch {
            await core.showNotice(
                title: String(localized: "Couldn’t Save the Change"),
                message: error.localizedDescription, symbol: "curlybraces", tone: .danger)
        }
    }

    // MARK: - Expansion

    /// How far back `{clipboard offset=N}` reaches; deeper isn't a snippet idiom.
    private static let clipboardHistoryDepth = 20

    func startSnippetKeywordListener() {
        // `beginAutomaticExpansion` is the gate, so this callback doesn't re-check anything.
        listener.start(
            onUserActivity: { [weak self] in self?.injector.cancelAutomaticExpansion() },
            onMatch: { [weak self] id, keyword, keywordLength, target in
                guard let self,
                    let generation = self.injector.beginAutomaticExpansion(target: target)
                else { return }
                self.expandSnippet(
                    id: id,
                    target: target,
                    route: .keyword(keyword, length: keywordLength, generation: generation))
            })
    }

    /// Recent copies, newest first; the live pasteboard leads, the poller may lag behind.
    func clipboardHistoryForExpansion() -> [String] {
        var history = clipboardStore.items
            .filter { $0.kind == .text }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(Self.clipboardHistoryDepth)
            .compactMap(\.text)
        let pb = NSPasteboard.general
        let pbTypes = pb.types.map(Set.init) ?? []
        if !pbTypes.contains(ClipboardManager.internalType),
            pbTypes.isDisjoint(with: ClipboardManager.sensitiveTypes),
            let current = pb.string(forType: .string),
            current != history.first
        {
            history.insert(current, at: 0)
        }
        return history
    }

    /// The browser's ↵. The target has to be read before the panel hides, as the launcher's does.
    func expandSnippetFromPalette(
        id: StoredSnippet.ID, action: SnippetDefaultAction? = nil,
        route: SnippetExpansionRequest.Route = .palette
    ) {
        guard settings.snippetsEnabled, store.isSnippetEffectivelyEnabled(id: id) else { return }
        let target = windowController.previousTarget
        // One of our own editors is only reachable again once the palette hands key back to it.
        paletteCoordinator.hidePalette(restoreFocus: target?.ownEditor != nil)
        expandSnippet(id: id, target: target, action: action, route: route)
    }

    func autoTypeFromPalette(id: StoredSnippet.ID) {
        guard settings.snippetsEnabled, let record = store.record(id: id),
            store.isSnippetEffectivelyEnabled(record), !listener.isPromptingForArguments else { return }
        guard AutoTypePolicy.accepts(record.snippet.text) else {
            showMessage(String(localized: "Auto-Type needs a single line of plain text up to 2,048 characters."), .neutral)
            return
        }
        guard listener.status == .active, let target = windowController.previousTarget,
            let app = target.externalApp, !injector.isDelivering,
            injector.prepareInteractiveExpansion(target: target) else {
            showMessage(String(localized: "Check Accessibility access and focus a text field in another app."), .neutral)
            return
        }
        let request = listener.beginExpansion(route: .palette, target: target)
        guard let element = request.focusedElement, injector.canAutoType(in: app, element: element) else {
            showMessage(String(localized: "Auto-Type needs a focused, non-secure text field."), .neutral)
            return
        }
        paletteCoordinator.hidePalette(restoreFocus: false)
        injector.autoType(record.snippet.text, in: app, element: element) { [weak self] in
            guard let self else { return false }
            return listener.status == .active && !windowController.isVisible
                && !core.isShowingDialog && isValid(request, record: record)
        } stopped: { [weak self] in
            self?.showMessage(String(localized: "Auto-Type stopped."), .neutral)
        }
    }

    func performFromPalette(_ action: SnippetDefaultAction, id: StoredSnippet.ID) {
        expandSnippetFromPalette(id: id, action: action)
    }

    /// A shortcut lands where the caret is; over the palette, that's what the palette covered.
    func expandSnippetFromHotKey(id: StoredSnippet.ID) {
        guard settings.snippetsEnabled,
            let record = store.record(id: id),
            store.isSnippetEffectivelyEnabled(record)
        else {
            return
        }
        if windowController.isVisible {
            expandSnippetFromPalette(id: id, route: .hotKey)
            return
        }
        // A window of ours that isn't an editor, such as Settings, has no caret to type at.
        guard let target = InjectionTarget.current() else {
            showMessage(String(localized: "Click into a text field first"), .neutral)
            return
        }
        expandSnippet(id: id, target: target, route: .hotKey)
    }

    private func isValid(_ request: SnippetExpansionRequest, record: StoredSnippet) -> Bool {
        guard settings.snippetsEnabled, listener.isCurrent(request),
            store.record(id: record.id) == record, store.isSnippetEffectivelyEnabled(record)
        else { return false }
        guard let expected = request.expectedKeyword else { return true }
        guard let value = store.effectiveKeyword(for: record) else { return false }
        let keyword = SnippetKeywordPolicy.Keyword(snippetID: record.id, value: value)
        return keyword.value == expected && keyword.deletionCount == request.keywordLength
    }

    func expandSnippet(
        id: StoredSnippet.ID,
        target: InjectionTarget?,
        action: SnippetDefaultAction? = nil,
        route: SnippetExpansionRequest.Route = .palette
    ) {
        guard settings.snippetsEnabled, !listener.isPromptingForArguments,
            let record = store.record(id: id), store.isSnippetEffectivelyEnabled(record)
        else { return }
        let resolvedAction = action ?? settings.snippetsDefaultAction
        let request = listener.beginExpansion(
            route: route, target: target,
            copyCheckpoint: resolvedAction == .paste ? nil : injector.capturePasteboard())
        if request.automaticGeneration == nil, resolvedAction != .copy {
            guard injector.prepareInteractiveExpansion(target: target) else { return }
        }
        guard isValid(request, record: record) else { return }
        let folders = SnippetFolderPolicy.foldersByPath(from: store.folders)
        let records = store.snippets.filter {
            SnippetFolderPolicy.isSnippetEffectivelyEnabled($0.snippet, foldersByPath: folders)
        }
        let context = injector.captureExpansionContext(
            target: target,
            clipboardHistory: clipboardHistoryForExpansion())
        let result = SnippetTemplateEngine.expand(
            record,
            snippets: records,
            context: context)
        // Only explicit expansion retries a missing selection; typing a keyword clears it.
        guard request.automaticGeneration == nil, result.readsSelection, context.selection.isEmpty,
            let app = target?.externalApp
        else {
            finishExpansion(
                record,
                records: records,
                context: context,
                result: result,
                request: request,
                action: resolvedAction)
            return
        }
        Task {
            guard !Task.isCancelled, isValid(request, record: record) else { return }
            var context = context
            let selected = await injector.readSnippetSelection(from: app) { [weak self] in
                self?.isValid(request, record: record) == true
            }
            guard !Task.isCancelled, isValid(request, record: record) else { return }
            guard let selected else {
                showMessage(String(localized: "Couldn’t read the selection"), .neutral)
                return
            }
            context.selection = selected
            finishExpansion(
                record,
                records: records,
                context: context,
                result: SnippetTemplateEngine.expand(record, snippets: records, context: context),
                request: request,
                action: resolvedAction)
        }
    }

    private func finishExpansion(
        _ record: StoredSnippet,
        records: [StoredSnippet],
        context: SnippetTemplateEngine.ExpansionContext,
        result: SnippetTemplateEngine.ExpansionResult,
        request: SnippetExpansionRequest,
        action: SnippetDefaultAction
    ) {
        let confirmation: String?
        if record.snippet.showsConfirmation {
            switch action {
            case .paste:
                confirmation = String(localized: "Inserted \(record.snippet.name)")
            case .copy:
                confirmation = String(localized: "Copied \(record.snippet.name)")
            case .copyAndPaste:
                confirmation = String(localized: "Copied and Inserted \(record.snippet.name)")
            }
        } else if action == .copy {
            confirmation = String(localized: "Copied “\(record.snippet.name)” to clipboard")
        } else {
            confirmation = nil
        }

        if !result.missingArguments.isEmpty {
            promptSnippetArguments(
                record: record,
                records: records,
                context: context,
                missingArgs: result.missingArguments,
                request: request,
                action: action,
                confirmation: confirmation)
            return
        }
        completeSnippetExpansion(
            result,
            record: record,
            request: request,
            action: action,
            confirmation: confirmation)
    }

    private func promptSnippetArguments(
        record: StoredSnippet,
        records: [StoredSnippet],
        context: SnippetTemplateEngine.ExpansionContext,
        missingArgs: [SnippetTemplateEngine.MissingArgument],
        request: SnippetExpansionRequest,
        action: SnippetDefaultAction,
        confirmation: String?
    ) {
        Task {
            guard !Task.isCancelled, isValid(request, record: record), !core.isShowingDialog else { return }
            listener.isPromptingForArguments = true
            let arguments = await core.fillSnippetArguments(
                snippetName: record.snippet.name,
                arguments: missingArgs)
            listener.isPromptingForArguments = false
            guard !Task.isCancelled, isValid(request, record: record) else { return }
            guard let arguments else {
                injector.cancelArgumentPrompt(
                    automaticGeneration: request.automaticGeneration,
                    target: request.target)
                return
            }

            let result = SnippetTemplateEngine.expand(
                record,
                snippets: records,
                context: context,
                userArguments: arguments)
            completeSnippetExpansion(
                result,
                record: record,
                request: request,
                action: action,
                confirmation: confirmation)
        }
    }

    private func completeSnippetExpansion(
        _ result: SnippetTemplateEngine.ExpansionResult,
        record: StoredSnippet,
        request: SnippetExpansionRequest,
        action: SnippetDefaultAction,
        confirmation: String?
    ) {
        request.deliver(
            result, action: action, injector: injector,
            isValid: { [weak self] in self?.isValid(request, record: record) == true },
            copy: { Paster.copyPlainTextReceipt($0) },
            onDelivered: { [weak self] in
                guard let self, let confirmation, self.isValid(request, record: record) else { return }
                self.showMessage(confirmation, .success)
            })
    }
}
