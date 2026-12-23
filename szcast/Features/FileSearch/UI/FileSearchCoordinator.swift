import AppKit

@MainActor
final class FileSearchCoordinator {
    private let settings: AppSettings
    private let appIndex: AppIndex
    private let session: FileSearchSession
    private let indexer: FileIndexer
    private let palette: PaletteState
    private let paletteCoordinator: PaletteCoordinator
    private let windowController: PaletteWindowController
    private var sharePicker: NSSharingServicePicker?
    private var currentPolicy: FileSearchPolicy?
    private var learnedPathCache: [String: (exists: Bool, isDirectory: Bool, refreshedAt: Date)] = [:]
    private unowned let core: AppCore

    init(
        settings: AppSettings, appIndex: AppIndex, session: FileSearchSession,
        indexer: FileIndexer, palette: PaletteState, paletteCoordinator: PaletteCoordinator,
        windowController: PaletteWindowController, core: AppCore
    ) {
        self.settings = settings
        self.appIndex = appIndex
        self.session = session
        self.indexer = indexer
        self.palette = palette
        self.paletteCoordinator = paletteCoordinator
        self.windowController = windowController
        self.core = core
        indexer.onIndexChanged = { [weak session, weak indexer] in
            session?.refresh(clearResults: indexer?.hasIndex != true)
        }
        indexer.onRecentChanged = { [weak session] in session?.refreshRecent() }
    }

    func applyEnabled() {
        appIndex.setCommandsVisible([.searchFiles], settings.fileSearchEnabled)
        indexer.setEnabled(settings.fileSearchEnabled)
        guard !settings.fileSearchEnabled else { return }
        session.cancel()
        if palette.mode == .fileSearch { palette.prepare(mode: .launcher) }
    }

    func applyPolicy() {
        let policy = FileSearchPolicy(
            scopes: settings.fileSearchScopes,
            ignorePatterns: settings.fileSearchEffectiveIgnorePatterns,
            includesHiddenFiles: settings.fileSearchIncludesHiddenFiles,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        currentPolicy = policy
        indexer.apply(policy)
    }

    var showsFilesInLauncher: Bool {
        settings.fileSearchEnabled && settings.fileSearchShowInLauncher
    }

    var favoriteFiles: [FileSearchResult] {
        guard settings.fileSearchEnabled else { return [] }
        return core.favorites.files(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Borrows the screen's session, so Search Files then opens on the request already answered.
    func searchFromLauncher(_ query: String) {
        guard showsFilesInLauncher, FileSearchQuery.answersLauncher(query) else {
            session.cancel()
            return
        }
        session.search(query)
    }

    /// Checks the switch before reading the session, so with it off the launcher observes nothing.
    func launcherFiles(for query: String) -> [FileSearchResult] {
        guard settings.fileSearchEnabled, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return []
        }
        let learned = showsFilesInLauncher ? learnedLauncherFiles(for: query) : []
        let results =
            showsFilesInLauncher && FileSearchQuery.answersLauncher(query) ? session.results(for: query) : []
        return FileSearchQuery.launcherResults(
            query, favorites: favoriteFiles, learned: learned, indexed: results)
    }

    private func learnedLauncherFiles(for query: String) -> [FileSearchResult] {
        let snapshot = core.learningStore.snapshot(for: .file)
        guard !snapshot.items.isEmpty, let prepared = FileSearchQuery.prepare(query), !prepared.terms.isEmpty
        else { return [] }
        let context = core.currentLearningContext()
        let home = FileManager.default.homeDirectoryForCurrentUser
        var scored: [(result: FileSearchResult, score: Double)] = []
        var stalePaths: [String] = []
        let now = Date()
        for path in snapshot.items.keys {
            let fileName = (path as NSString).lastPathComponent
            if let policy = currentPolicy {
                let components = URL(fileURLWithPath: path).pathComponents.dropFirst()
                guard policy.roots.contains(where: { FileSearchScope.contains($0, path) }),
                    policy.includesHiddenFiles || !components.contains(where: { $0.hasPrefix(".") }),
                    !policy.ignore.excludes(name: fileName, path: path)
                else { continue }
            }
            let boost = AdaptiveRanker.boost(
                for: path, query: query, snapshot: snapshot, context: context,
                queryMatchBoost: 4_200, frecencyScale: 900, contextScale: 380, skipScale: 3_000)
            var name = fileName
            let nameMatch = name.withUTF8 { bytes in
                let folded = FileSearchQuery.fold(String(decoding: bytes, as: UTF8.self))
                return Array(folded.utf8).withUnsafeBufferPointer { buf in
                    prepared.terms.allSatisfy { FileSearchQuery.find($0, in: buf) != nil }
                }
            }
            guard nameMatch || boost.queryAffinity > 0 else { continue }
            let cached = learnedPathCache[path]
            if let cached, !cached.exists { continue }
            if cached == nil || now.timeIntervalSince(cached!.refreshedAt) > 10 {
                stalePaths.append(path)
            }
            let isDir = cached?.isDirectory ?? (URL(fileURLWithPath: path).pathExtension.isEmpty)
            let url = URL(filePath: path, directoryHint: isDir ? .isDirectory : .notDirectory)
            scored.append((
                FileSearchResult(url: url, isDirectory: isDir, homeDirectory: home),
                boost.total + (nameMatch ? 500 : 0)))
        }
        if !stalePaths.isEmpty {
            let batch = Array(stalePaths.prefix(32))
            Task.detached(priority: .utility) { [weak self] in
                var checked: [(String, Bool, Bool)] = []
                checked.reserveCapacity(batch.count)
                for path in batch {
                    var isDir: ObjCBool = false
                    let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                    checked.append((path, exists, isDir.boolValue))
                }
                await MainActor.run {
                    guard let self else { return }
                    let stamp = Date()
                    for (path, exists, isDir) in checked {
                        self.learnedPathCache[path] = (exists, isDir, stamp)
                        if !exists {
                            self.core.learningStore.pruneItem(scope: .file, itemKey: path)
                        }
                    }
                }
            }
        }
        return scored.sorted { $0.score > $1.score }
            .prefix(FileSearchQuery.launcherLimit)
            .map(\.result)
    }

    func applyLauncherFiles() {
        guard palette.mode == .launcher else { return }
        searchFromLauncher(palette.query)
    }

    func rebuildIndex() {
        indexer.rebuild()
    }

    func openFullDiskAccessSettings() {
        paletteCoordinator.hidePalette(restoreFocus: false)
        Permissions.openFullDiskAccessSettings()
    }

    /// `query` is the fallback row's: the screen opens already narrowed to what was typed.
    func show(query: String = "") {
        guard settings.fileSearchEnabled else { return }
        indexer.refreshAccess()
        paletteCoordinator.togglePalette(mode: .fileSearch, seeding: query.isEmpty ? nil : query)
    }

    func open(_ result: FileSearchResult, queryOverride: String? = nil) {
        recordAction(result, signal: .open, queryOverride: queryOverride)
        paletteCoordinator.hidePalette(restoreFocus: false)
        Task {
            do {
                _ = try await NSWorkspace.shared.open(
                    result.url, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                await core.showNotice(
                    title: String(localized: "Couldn’t Open \(result.name)"),
                    message: error.localizedDescription,
                    symbol: result.isDirectory ? "folder" : "doc", tone: .danger)
            }
        }
    }

    func showInFinder(_ result: FileSearchResult) {
        recordAction(result, signal: .showInFinder)
        paletteCoordinator.hidePalette(restoreFocus: false)
        AppLauncher.showInFinder(result.url)
    }

    func showInfo(_ result: FileSearchResult) {
        paletteCoordinator.hidePalette(restoreFocus: false)
        Task { await AppLauncher.showInfoInFinder(result.url) }
    }

    func openWith(_ result: FileSearchResult) {
        recordAction(result, signal: .openWith)
        core.launcherCoordinator.openWithURL(result.url)
    }

    func toggleQuickLook(_ result: FileSearchResult) {
        recordAction(result, signal: .quickLook)
        QuickLookCoordinator.shared.toggle(url: result.url)
    }

    func updateQuickLookSelection(_ result: FileSearchResult?) {
        QuickLookCoordinator.shared.updateSelection(url: result?.url)
    }

    func closeQuickLook() {
        QuickLookCoordinator.shared.close()
    }

    /// macOS's own share sheet, anchored to the palette's trailing edge so the row stays beside it.
    func share(_ result: FileSearchResult) {
        guard let provider = NSItemProvider(contentsOf: result.url),
            let anchor = paletteCoordinator.anchorView
        else { return }
        let picker = NSSharingServicePicker(items: [provider])
        sharePicker = picker
        picker.show(
            relativeTo: CGRect(
                x: anchor.bounds.maxX, y: anchor.bounds.midY, width: 0, height: 0),
            of: anchor, preferredEdge: .maxX)
    }

    func copyPath(_ result: FileSearchResult) {
        recordAction(result, signal: .copyPath)
        Paster.copyPlainText(result.id)
        core.showMessage(String(localized: "Copied path"))
    }

    func copyName(_ result: FileSearchResult) {
        recordAction(result, signal: .copyName)
        Paster.copyPlainText(result.name)
        core.showMessage(String(localized: "Copied name"))
    }

    /// The file itself rather than its path, so Finder and Mail paste a copy of it.
    func copyFile(_ result: FileSearchResult) {
        recordAction(result, signal: .copyFile)
        PasteboardFiles.write(result.url, to: .general)
        core.showMessage(String(localized: "Copied file"))
    }

    /// Into whichever app the palette was summoned over, which is what the row's title names.
    func pasteFile(_ result: FileSearchResult) {
        recordAction(result, signal: .pasteFile)
        let previous = windowController.previousApp
        paletteCoordinator.hidePalette(restoreFocus: false)
        Paster.pasteFile(result.url, previousApp: previous)
    }

    func recordDragOut(_ result: FileSearchResult) {
        recordAction(result, signal: .dragOut)
    }

    private func recordAction(
        _ result: FileSearchResult,
        signal: LearningSignalKind,
        queryOverride: String? = nil
    ) {
        let query = (queryOverride ?? (palette.mode == .fileSearch ? session.activeQuery : palette.query))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        core.learningStore.recordInteraction(
            scope: .file, itemKey: result.id, query: query.isEmpty ? nil : query,
            signal: signal, path: result.id, context: core.currentLearningContext())
        if signal.weight >= 0.9, !query.isEmpty, palette.mode == .fileSearch,
            let chosenIndex = session.results.firstIndex(where: { $0.id == result.id }),
            chosenIndex > 0
        {
            let skipped = Array(session.results.prefix(chosenIndex).prefix(2).map(\.id))
            core.learningStore.recordSkip(
                scope: .file, query: query, skippedItemKeys: skipped, chosenItemKey: result.id)
        }
        if signal.weight >= 0.6 {
            session.refreshRecent()
        }
    }

    func trash(_ result: FileSearchResult) {
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.trashItem(at: result.url, resultingItemURL: nil)
                }.value
                session.remove(result)
                core.learningStore.pruneItem(scope: .file, itemKey: result.id)
                core.showMessage(String(localized: "Moved to Trash"))
            } catch {
                await core.showNotice(
                    title: String(localized: "Couldn’t Move \(result.name) to Trash"),
                    message: error.localizedDescription,
                    symbol: "trash", tone: .danger)
            }
        }
    }
}
