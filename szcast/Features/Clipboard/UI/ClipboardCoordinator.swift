import AppKit
#if canImport(SzcastURLCore)
import SzcastURLCore
#endif

@MainActor
final class ClipboardCoordinator {
    private let clipboardStore: ClipboardStore
    private let clipboardManager: ClipboardManager
    private let settings: AppSettings
    private let appIndex: AppIndex
    private let palette: PaletteState
    private let windowController: PaletteWindowController
    private let paletteCoordinator: PaletteCoordinator
    /// Dialogs, for the one action here that can't be undone.
    private unowned let core: AppCore
    /// One Copy Text at a time: a newer trigger cancels the helper an older one is waiting on.
    private var textTask: Task<Void, Never>?
    private var textTaskID: UUID?
    private var textTaskItemID: ClipboardItem.ID?
    private var loadTask: Task<Void, Never>?
    private var loadTaskID: UUID?
    private var pasteSequence: PasteSequence?

    init(
        clipboardStore: ClipboardStore,
        clipboardManager: ClipboardManager,
        settings: AppSettings,
        appIndex: AppIndex,
        palette: PaletteState,
        windowController: PaletteWindowController,
        paletteCoordinator: PaletteCoordinator,
        core: AppCore
    ) {
        self.clipboardStore = clipboardStore
        self.clipboardManager = clipboardManager
        self.settings = settings
        self.appIndex = appIndex
        self.palette = palette
        self.windowController = windowController
        self.paletteCoordinator = paletteCoordinator
        self.core = core
    }

    /// Off means the poller stops, the database closes and nothing new is ever recorded.
    func applyEnabled() {
        appIndex.setCommandsVisible([.clipboardHistory, .pasteSequentially], settings.clipboardEnabled)
        loadTaskID = nil
        loadTask?.cancel()
        loadTask = nil
        guard settings.clipboardEnabled else {
            cancelTextExtraction(dismissProgress: true)
            core.applyClipboardTextSearch()
            clipboardManager.stop()
            if palette.mode == .clipboard { palette.prepare(mode: .launcher) }
            clipboardStore.close()
            return
        }
        clipboardStore.open()
        clipboardStore.maxAge = settings.clipboardRetention.maxAge
        clipboardManager.start()
        core.applyClipboardTextSearch()
        // Deferred off the launch path: the palette fills in behind the SQLite read and prune.
        let id = UUID()
        loadTaskID = id
        loadTask = Task { [weak self] in
            defer {
                if let self, self.loadTaskID == id {
                    self.loadTaskID = nil
                    self.loadTask = nil
                }
            }
            guard let self, !Task.isCancelled, self.loadTaskID == id, settings.clipboardEnabled else {
                return
            }
            clipboardStore.load()
        }
    }

    func cancelTextExtraction(dismissProgress: Bool = true) {
        let hadTask = textTaskID != nil
        textTaskID = nil
        textTaskItemID = nil
        textTask?.cancel()
        textTask = nil
        if dismissProgress && hadTask {
            core.hideProgress()
        }
    }

    func stop() {
        loadTaskID = nil
        loadTask?.cancel()
        loadTask = nil
        cancelTextExtraction(dismissProgress: true)
    }

    func followSearchResults(query: String, previous: [ClipboardItem], current: [ClipboardItem]) {
        guard palette.isVisible, palette.mode == .clipboard,
            palette.query.trimmingCharacters(in: .whitespaces) == query,
            previous.indices.contains(palette.selection)
        else { return }
        let selectedID = previous[palette.selection].id
        if let index = current.firstIndex(where: { $0.id == selectedID }) {
            palette.selection = index
        }
    }

    func applyRetention(_ retention: ClipboardRetention) {
        clipboardStore.maxAge = retention.maxAge
        clipboardStore.enforceLimits()
    }

    /// ↵ runs the configured default and the other chords follow it; false when `chord` has none.
    @discardableResult
    func activate(_ item: ClipboardItem, chord: ClipboardChord = .return) -> Bool {
        guard let action = settings.clipboardDefaultAction.action(for: chord, on: item) else {
            return false
        }
        perform(action, on: item)
        return true
    }

    func perform(_ action: ClipboardDefaultAction, on item: ClipboardItem) {
        switch action {
        case .paste: paste(item)
        case .copy: copyToClipboard(item)
        case .pastePlainText: pasteAsPlainText(item)
        }
    }

    func paste(_ item: ClipboardItem) {
        recordClipboardLearning(item, signal: .paste)
        let target = windowController.previousTarget
        paletteCoordinator.hidePalette(restoreFocus: target?.ownEditor != nil)
        // A paste promotes the item, so follow it and keep the moved row highlighted.
        if Paster.paste(item, store: clipboardStore, into: target) {
            selectClip(item)
        } else {
            reportUnavailable(item)
        }
    }

    /// A file's path stays valid text after the file goes, so this never reports it missing.
    func pasteAsPlainText(_ item: ClipboardItem) {
        recordClipboardLearning(item, signal: .pasteFile)
        let target = windowController.previousTarget
        paletteCoordinator.hidePalette(restoreFocus: target?.ownEditor != nil)
        if Paster.pastePlainText(item, store: clipboardStore, into: target) {
            selectClip(item)
        }
    }

    func pasteKeepingWindowOpen(_ item: ClipboardItem) {
        guard Paster.write(item, store: clipboardStore) else { return reportUnavailable(item) }
        Paster.pasteContents(into: windowController.previousTarget, delivery: .inPlace)
    }

    /// Each press pastes the next older entry into the app in front, never promoting it.
    func pasteNextInSequence() {
        let now = Date()
        // Dropped rather than queued, so a held shortcut cannot paste a burst of entries.
        if let pasteSequence, pasteSequence.isSettling(at: now) { return }
        guard let target = paletteCoordinator.isVisible
            ? windowController.previousTarget : InjectionTarget.current()
        else { return }
        // A copy made just before the press must reach history, or the walk starts one entry late.
        clipboardManager.prepareForSzcastPasteboardMutation()
        var sequence = continuingPasteSequence(at: now)
        while let item = sequence.next(in: clipboardStore.items) {
            if paletteCoordinator.isVisible {
                paletteCoordinator.hidePalette(restoreFocus: target.ownEditor != nil)
            }
            // An image or file gone from disk writes nothing, so the press moves on to the next.
            guard Paster.write(item, store: clipboardStore) else { continue }
            sequence.recordPaste(changeCount: NSPasteboard.general.changeCount, at: now)
            pasteSequence = sequence
            Paster.pasteContents(
                into: target, delivery: .inPlace,
                completion: { [weak self] delivered, count in
                    guard let self, !delivered, NSPasteboard.general.changeCount == count else { return }
                    pasteSequence?.retryLastPaste(changeCount: count)
                    core.showMessage(
                        String(localized: "Couldn’t paste. The item is on the clipboard."), tone: .danger)
                })
            return
        }
        core.showMessage(String(localized: "Nothing left to paste"), tone: .neutral)
    }

    /// A copy since the last press, or a long pause, starts the walk over from the newest entry.
    private func continuingPasteSequence(at now: Date) -> PasteSequence {
        let changeCount = NSPasteboard.general.changeCount
        if let pasteSequence, pasteSequence.continues(changeCount: changeCount, at: now) {
            return pasteSequence
        }
        return PasteSequence(history: clipboardStore.items, changeCount: changeCount, now: now)
    }

    /// A palette that just closes explains nothing.
    private func reportUnavailable(_ item: ClipboardItem) {
        switch item.kind {
        case .text: return
        case .image:
            core.showMessage(String(localized: "That image is no longer available."), tone: .danger)
        case .file:
            core.showMessage(String(localized: "That file has moved or been deleted."), tone: .danger)
        }
    }

    func delete(_ item: ClipboardItem) {
        if textTaskItemID == item.id {
            cancelTextExtraction(dismissProgress: true)
        }
        clipboardStore.remove(item)
        QuickLookCoordinator.shared.close()
    }

    /// Both the ⌃⇧X chord and the menu row land here, so neither can skip the confirmation.
    func deleteAllClips() async {
        guard
            await core.confirm(
                title: String(localized: "Delete All Entries"),
                message: String(
                    localized: """
                        Are you sure you want to delete all clipboard history entries? Pinned entries \
                        are kept.
                        """),
                symbol: PaletteMode.clipboard.systemImage, confirmTitle: String(localized: "Delete All"))
        else { return }
        clearHistory()
        QuickLookCoordinator.shared.close()
    }

    /// Reachable with the feature off, so what was kept before can still be erased afterwards.
    func clearHistory() {
        cancelTextExtraction(dismissProgress: true)
        clipboardStore.open()
        defer {
            if !settings.clipboardEnabled { clipboardStore.close() }
        }
        guard clipboardStore.clearAll() else {
            core.showMessage(String(localized: "Couldn’t clear clipboard history. Try again."), tone: .danger)
            return
        }
        core.learningStore.reset(scope: .clipboard)
    }

    func copyToClipboard(_ item: ClipboardItem) {
        recordClipboardLearning(item, signal: .copyText)
        paletteCoordinator.hidePalette(restoreFocus: false)
        if Paster.copy(item, store: clipboardStore) {
            selectClip(item)
        } else {
            reportUnavailable(item)
        }
    }

    private func recordClipboardLearning(_ item: ClipboardItem, signal: LearningSignalKind) {
        guard !LearningRedaction.isExcluded(
            scope: .clipboard, itemKey: item.id.uuidString, query: item.text,
            path: item.filePath, bundleID: item.sourceBundleID)
        else { return }
        let query = palette.mode == .clipboard
            ? palette.query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        core.learningStore.recordInteraction(
            scope: .clipboard, itemKey: item.id.uuidString, query: query.isEmpty ? nil : query,
            signal: signal, path: item.filePath, context: core.currentLearningContext())
    }

    /// Unmarked, so a converted colour enters history itself — it is one you meant to keep.
    func copyColor(_ color: ColorValue, as format: ColorFormat) {
        paletteCoordinator.hidePalette(restoreFocus: false)
        Paster.copyPlainText(format.string(for: color))
    }

    func revealClip(_ item: ClipboardItem) {
        guard let url = clipURL(for: item) else { return }
        paletteCoordinator.hidePalette(restoreFocus: false)
        AppLauncher.showInFinder(url)
    }

    func toggleQuickLook(_ item: ClipboardItem) {
        guard let url = clipURL(for: item) else { return }
        // A captured image's file is named by UUID.
        let title = item.kind == .image ? String(localized: "Image") : nil
        QuickLookCoordinator.shared.toggle(url: url, title: title)
    }

    /// Nil only for a vanished file or image, which the HUD reports rather than hand over a dead path.
    func dragPayload(for item: ClipboardItem) -> ClipDragPayload? {
        let payload = item.dragPayload
        guard case .file = payload else { return payload }
        return clipURL(for: item).map(ClipDragPayload.file)
    }

    func openClip(_ item: ClipboardItem) {
        guard let url = clipURL(for: item) else { return }
        paletteCoordinator.hidePalette(restoreFocus: false)
        AppLauncher.open(url)
    }

    /// Unmarked, so the path enters history like any other copy the reader meant to make.
    func copyClipPath(_ item: ClipboardItem) {
        guard let path = item.filePath else { return }
        paletteCoordinator.hidePalette(restoreFocus: false)
        Paster.copyPlainText(path)
        core.showMessage(String(localized: "Copied path"))
    }

    func cleanAndCopyURL(_ item: ClipboardItem) {
        guard let text = item.text, !text.isEmpty else { return }
        paletteCoordinator.hidePalette(restoreFocus: false)
        let result = URLSanitizer.sanitize(text)
        Paster.copyPlainText(result.cleanURL)
        if result.hasModifications {
            let count = result.removedParameters.count
            if result.wasUnwrapped {
                core.showMessage(String(localized: "Unwrapped & Copied Clean URL"))
            } else {
                core.showMessage(String(localized: "Removed \(count) tracking params & copied"))
            }
        } else {
            core.showMessage(String(localized: "Copied clean URL"))
        }
    }

    func copyImageText(_ item: ClipboardItem) {
        guard settings.clipboardEnabled, let path = item.imagePath ?? item.filePath else { return }
        cancelTextExtraction(dismissProgress: false)
        paletteCoordinator.hidePalette(restoreFocus: false)
        core.showProgress(String(localized: "Reading text…"))
        let changeCount = NSPasteboard.general.changeCount
        let id = UUID()
        textTaskID = id
        textTaskItemID = item.id
        textTask = Task { [weak self] in
            defer {
                if let self, self.textTaskID == id {
                    self.textTaskID = nil
                    self.textTaskItemID = nil
                    self.textTask = nil
                }
            }
            guard let self else { return }
            do {
                try Task.checkCancellation()
                // A stat on an unmounted or network volume can stall, so it stays off-main.
                let exists = await Self.fileExists(atPath: path)
                try Task.checkCancellation()
                guard self.isCurrentTextExtraction(id: id, itemID: item.id) else { return }
                guard exists else { return reportUnavailable(item) }
                let text = try await ClipboardTextWorker.extract(item)
                try Task.checkCancellation()
                guard self.isCurrentTextExtraction(id: id, itemID: item.id) else { return }
                guard !text.isEmpty else {
                    return core.showMessage(String(localized: "No text found"), tone: .neutral)
                }
                guard NSPasteboard.general.changeCount == changeCount else {
                    return core.showMessage(
                        String(localized: "Clipboard changed, text not copied"), tone: .neutral)
                }
                Paster.copyPlainText(text)
                core.showMessage(String(localized: "Copied text"))
            } catch is CancellationError {
            } catch {
                guard self.isCurrentTextExtraction(id: id, itemID: item.id) else { return }
                core.showMessage(String(localized: "Couldn’t read the text"), tone: .danger)
            }
        }
    }

    private func isCurrentTextExtraction(id: UUID, itemID: ClipboardItem.ID) -> Bool {
        textTaskID == id && !Task.isCancelled && settings.clipboardEnabled
            && clipboardStore.items.contains(where: { $0.id == itemID })
    }

    @concurrent
    private static func fileExists(atPath path: String) async -> Bool {
        guard !Task.isCancelled else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    /// Nil once the file is gone, so every action reports rather than silently no-opping.
    private func clipURL(for item: ClipboardItem) -> URL? {
        let url = clipboardStore.imageURL(for: item) ?? clipboardStore.fileURL(for: item)
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            reportUnavailable(item)
            return nil
        }
        return url
    }

    func editClip(_ item: ClipboardItem) async {
        guard item.kind == .text else { return }
        guard let text = await core.editClipboardText(item.text ?? ""), !text.isEmpty else { return }
        do {
            guard let edited = try clipboardStore.updateText(text, of: item) else {
                Paster.copyPlainText(text)
                return
            }
            Paster.copy(edited, store: clipboardStore)
            guard palette.mode == .clipboard else { return }
            if !palette.clipboardFilter.matches(edited) { palette.clipboardFilter = .all }
            if clipboardStore.rowIndex(of: edited, in: palette.query, filter: palette.clipboardFilter) == nil
            {
                palette.query = ""
            }
            selectClip(edited)
            palette.preserveSelection()
            palette.followToken = UUID()
        } catch .tooLong {
            let limit = ClipboardStore.maxTextLength.formatted()
            core.showMessage(
                String(localized: "Too long to save. Keep it under \(limit) characters."), tone: .danger)
        } catch {
            core.showMessage(String(localized: "Couldn’t save the clipboard entry"), tone: .danger)
        }
    }

    /// Pin or unpin an entry; the selection and scroll follow the row as it moves.
    func togglePinnedClip(_ item: ClipboardItem) {
        clipboardStore.togglePinned(item)
        selectClip(item)
        palette.followToken = UUID()
    }

    /// Select `item`'s row as currently filtered; a moved row isn't always index 0.
    private func selectClip(_ item: ClipboardItem) {
        palette.selection =
            clipboardStore.rowIndex(
                of: item, in: palette.query, filter: palette.clipboardFilter) ?? 0
    }
}
