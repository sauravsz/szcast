import Foundation
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

@MainActor
@Observable
final class NotesStore {
    enum Issue: Sendable {
        case load(NotesRepository.Failure)
        case save(NotesRepository.Failure)
        case operation(NotesRepository.Failure)
    }

    private(set) var summaries: [NoteSummary] = []
    private(set) var activeID: NoteID?
    private(set) var source = ""
    private(set) var editorEpoch = 0
    private(set) var isDirty = false
    private(set) var isLoaded = false
    private(set) var saveConflict: NoteSaveConflict?
    private(set) var isResolvingConflict = false
    @ObservationIgnored var onWriteSnapshot: (@MainActor () -> Void)?
    @ObservationIgnored var beforeRenamePublication: (@MainActor () async -> Void)?
    @ObservationIgnored var beforeSelectionPublication: (@MainActor () async -> Void)?
    @ObservationIgnored var beforeCreationPublication: (@MainActor () async -> Void)?
    @ObservationIgnored var beforeTrashPublication: (@MainActor () async -> Void)?
    @ObservationIgnored var beforeDailyNotePublication: (@MainActor () async -> Void)?
    @ObservationIgnored var onSaveWait: (@MainActor () -> Void)?
    @ObservationIgnored var beforeSearchPublication: (@MainActor () async -> Void)?
    var hasConflict: Bool { saveConflict != nil }
    private(set) var searchQuery = ""
    private(set) var searchResults: [NoteSearchResult] = []
    private(set) var isSearching = false
    /// Derived from the live draft, not the last listing, so an unnamed note titles itself as typed.
    var activeTitle: String {
        guard let activeID else { return String(localized: "Notes") }
        let title =
            summaries.first(where: { $0.id == activeID })?.title
            ?? URL(fileURLWithPath: activeID.rawValue).deletingPathExtension().lastPathComponent
        guard NoteTitle.isUnnamed(title) else { return title }
        return NoteTitle.firstLine(of: source) ?? NoteTitle.displayName(title)
    }
    var activeFileURL: URL? { activeID.map(repository.fileURL(for:)) }
    private(set) var notesDirectory: URL
    var onIssue: ((Issue) -> Void)?

    private var repository: NotesRepository
    private let loadSelection: @Sendable () -> NoteID?
    private let saveSelection: @Sendable (NoteID?) -> Void
    @ObservationIgnored private var saveDebounce: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchWorker: Task<[NoteSearchResult], Never>?
    private var saveFailed = false
    /// A folder change that waits on a draft the old folder could not take yet.
    @ObservationIgnored private var pendingRelocation: NotesRepository?
    private var searchGeneration = 0
    @ObservationIgnored private var repositoryGeneration = 0
    @ObservationIgnored private var renamingID: NoteID?
    @ObservationIgnored private var renameGeneration = 0
    @ObservationIgnored private var sourceRevision = 0
    // A late edit can veto selection after the new file was already committed.
    @ObservationIgnored private var pendingCreation: NoteDocument?
    @ObservationIgnored private var creating = false
    @ObservationIgnored private var loadedRevision: NoteRevision?
    private let refreshAfterSave: @Sendable (NotesRepository) -> [NoteSummary]?

    fileprivate struct EditorStamp: Equatable {
        let repository: Int
        let id: NoteID?
        let epoch: Int
        let revision: Int
    }

    private var selection: (Int, NoteID?, Int) { (repositoryGeneration, activeID, editorEpoch) }

    private var editorStamp: EditorStamp {
        EditorStamp(repository: repositoryGeneration, id: activeID, epoch: editorEpoch, revision: sourceRevision)
    }

    init(
        repository: NotesRepository,
        refreshAfterSave: @escaping @Sendable (NotesRepository) -> [NoteSummary]? = { try? $0.list() },
        loadSelection: @escaping @Sendable () -> NoteID? = { nil },
        saveSelection: @escaping @Sendable (NoteID?) -> Void = { _ in }
    ) {
        self.repository = repository
        self.refreshAfterSave = refreshAfterSave
        self.loadSelection = loadSelection
        self.saveSelection = saveSelection
        notesDirectory = repository.notesDirectory
    }

    isolated deinit {
        saveDebounce?.cancel()
        searchTask?.cancel()
        searchWorker?.cancel()
    }

    func start() async -> Bool {
        if let saveTask { await saveTask.value }
        return await reload()
    }

    /// Moves to another folder once the open draft is saved where it was, then the new one lists.
    func relocate(to repository: NotesRepository) async {
        pendingRelocation = nil
        guard repository.notesDirectory != notesDirectory else { return }
        guard await flush() else {
            pendingRelocation = repository
            return
        }
        cancelSearch()
        repositoryGeneration &+= 1
        self.repository = repository
        notesDirectory = repository.notesDirectory
        guard isLoaded else { return }
        // Cleared first, so a folder that fails to load leaves no old note to save into it.
        apply(nil, revision: nil, summaries: [])
        _ = await reload(preferredID: nil)
    }

    func reload() async -> Bool {
        await reload(preferredID: activeID ?? loadSelection())
    }

    func updateSource(_ updated: String) {
        guard activeID != nil, !updated.utf8.elementsEqual(source.utf8) else { return }
        source = updated
        sourceRevision &+= 1
        isDirty = true
        // Keep an unresolved conflict latched so continued typing never auto-overwrites disk.
        guard saveConflict == nil else { return }
        saveFailed = false
        scheduleSave()
    }

    func shouldPresentConflict(_ failure: NotesRepository.Failure, notesEnabled: Bool) -> Bool {
        guard notesEnabled, isDirty, let conflict = saveConflict, conflict.id == activeID,
            case .externalConflict(let url, let revision, _) = failure
        else { return false }
        return activeFileURL?.standardizedFileURL == url.standardizedFileURL
            && conflict.externalRevision == revision
    }

    @discardableResult
    func retrySave() async -> Bool {
        guard !hasConflict else { return false }
        saveFailed = false
        return await flush()
    }

    /// Explicitly replaces the conflicting external snapshot with the current local draft.
    /// Re-checks against the observed conflict snapshot so a third external edit is not overwritten silently.
    @discardableResult
    func keepLocalDraft(confirming confirmed: NoteSaveConflict? = nil) async -> Bool {
        guard !Task.isCancelled, !isResolvingConflict, saveTask == nil,
            let conflict = saveConflict, conflict.id == activeID,
            confirmed == nil || confirmed == conflict
        else { return false }
        isResolvingConflict = true
        defer { isResolvingConflict = false }
        // No suspension before flush reserves the writer for this confirmed revision.
        saveDebounce?.cancel()
        saveDebounce = nil
        let expectation: NotesRepository.WriteExpectation =
            conflict.externalRevision.map(NotesRepository.WriteExpectation.matching) ?? .absent
        saveFailed = false
        return await flush(expectation: expectation)
    }

    struct ReloadRequest {
        let conflict: NoteSaveConflict
        fileprivate let editor: EditorStamp
    }

    /// Capture the draft at the click, before the coordinator queues its operation.
    var reloadRequest: ReloadRequest? {
        guard let conflict = saveConflict, conflict.id == activeID else { return nil }
        return ReloadRequest(conflict: conflict, editor: editorStamp)
    }

    @discardableResult
    func reloadExternalVersion(
        _ request: ReloadRequest,
        permitsApply: @MainActor () -> Bool = { true }
    ) async -> Bool {
        let original = request.editor
        let conflict = request.conflict
        guard !Task.isCancelled, !isResolvingConflict, saveTask == nil,
            original == editorStamp, saveConflict == conflict, let activeID
        else { return false }
        isResolvingConflict = true
        defer { isResolvingConflict = false }
        saveDebounce?.cancel()
        saveDebounce = nil
        let repository = repository
        let result = await detached {
            let list = try repository.list()
            let current = try repository.loadConflictVersion(activeID, matching: conflict.externalRevision)
            if let current { return (list, Optional(current)) }
            if let first = list.first {
                return (list, Optional(try repository.loadWithRevision(first.id)))
            }
            return (list, nil)
        } recover: {
            repository.fileURL(for: activeID)
        }
        guard permitsApply(), !Task.isCancelled, original == editorStamp,
            saveConflict == conflict, saveTask == nil
        else { return false }
        switch result {
        case .success(let (summaries, loaded)):
            apply(loaded?.document, revision: loaded?.revision, summaries: summaries)
            if let pending = pendingRelocation {
                Task { [weak self] in await self?.relocate(to: pending) }
            }
            return true
        case .failure(.externalConflict(_, let revision, let external)):
            saveConflict = NoteSaveConflict(id: activeID, externalRevision: revision, externalSource: external)
            return false
        case .failure(let failure):
            publish(.load(failure))
            return false
        }
    }

    /// The one place a write starts, so a debounced save and a flush can never overlap on one file.
    @discardableResult
    func flush() async -> Bool {
        await flush(expectation: nil)
    }

    private func flush(expectation initialExpectation: NotesRepository.WriteExpectation?) async -> Bool {
        saveDebounce?.cancel()
        saveDebounce = nil
        var nextExpectation = initialExpectation
        // Bounded multi-round flush: drains any edits that landed while a write was already in flight.
        for _ in 0..<16 {
            if let saveTask {
                onSaveWait?()
                await saveTask.value
                continue
            }
            guard isDirty, !saveFailed else { break }
            let expectation = nextExpectation
            nextExpectation = nil
            let task = Task { [weak self] in
                await self?.write(expectation: expectation)
                self?.saveTask = nil
            }
            saveTask = task
            await task.value
        }
        return !isDirty
    }

    @discardableResult
    func create(source: String = "") async -> Bool {
        guard !creating, !Task.isCancelled else { return false }
        creating = true
        defer { creating = false }
        if let pendingCreation, pendingCreation.source == source,
            summaries.contains(where: { $0.id == pendingCreation.id })
        {
            return await select(pendingCreation.id)
        }
        let destination = selection
        let generation = renameGeneration
        guard await flush(), saveConflict == nil, !Task.isCancelled,
            destination == selection, generation == renameGeneration
        else { return false }
        cancelSearch()
        let original = editorStamp
        let repository = repository
        let result = await detached {
            let loaded = try repository.createWithRevision(source: source)
            return (loaded, try? repository.list())
        } recover: {
            repository.notesDirectory
        }
        await beforeCreationPublication?()
        guard original.repository == repositoryGeneration else { return false }
        switch result {
        case .success(let payload):
            let document = payload.0.document
            let listing = generation == renameGeneration && destination == selection ? payload.1 : nil
            var updatedSummaries = listing ?? summaries
            if !updatedSummaries.contains(where: { $0.id == document.id }) {
                let summary = NoteSummary(
                    id: document.id, title: (document.id.rawValue as NSString).deletingPathExtension,
                    firstLine: nil, modifiedAt: Date())
                updatedSummaries.insert(summary, at: 0)
            }
            guard original == editorStamp, generation == renameGeneration, !Task.isCancelled else {
                pendingCreation = document
                summaries = updatedSummaries
                return false
            }
            apply(document, revision: payload.0.revision, summaries: updatedSummaries)
            return true
        case .failure(let failure):
            publish(.operation(failure))
            return false
        }
    }

    private static let dailyTitleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    @discardableResult
    func openOrCreateDailyNote(on date: Date = Date()) async -> Bool {
        let title = Self.dailyTitleFormatter.string(from: date)
        if !isLoaded {
            _ = await start()
        }
        if let existing = summaries.first(where: {
            $0.title.caseInsensitiveCompare(title) == .orderedSame
        }) {
            return await select(existing.id)
        }
        let generation = renameGeneration
        let destination = selection
        guard await flush(), generation == renameGeneration, destination == selection,
            !Task.isCancelled, saveConflict == nil
        else { return false }
        cancelSearch()
        let original = editorStamp
        let repository = repository
        let result = await detached {
            let list = try repository.list()
            if let existing = list.first(where: {
                $0.title.caseInsensitiveCompare(title) == .orderedSame
            }) {
                return (try repository.loadWithRevision(existing.id), list)
            }
            let created = try repository.createWithRevision(title: title, source: "# \(title)\n\n")
            return (created, try repository.list())
        } recover: {
            repository.notesDirectory
        }
        await beforeDailyNotePublication?()
        guard !Task.isCancelled, original.repository == repositoryGeneration,
            generation == renameGeneration
        else { return false }
        switch result {
        case .success(let payload):
            guard original == editorStamp else {
                summaries = payload.1
                return false
            }
            apply(payload.0.document, revision: payload.0.revision, summaries: payload.1)
            return true
        case .failure(let failure):
            publish(.operation(failure))
            return false
        }
    }

    /// Writes imported notes as new files and re-lists, leaving the open draft where it was.
    func importNotes(_ notes: [NotesRepository.Incoming]) async -> Int {
        guard !notes.isEmpty else { return 0 }
        let capturedRepositoryGeneration = repositoryGeneration
        let repository = repository
        let result = await detached {
            (try repository.importNotes(notes), try repository.list())
        } recover: {
            repository.notesDirectory
        }
        guard !Task.isCancelled, repositoryGeneration == capturedRepositoryGeneration else { return 0 }
        switch result {
        case .success(let payload):
            summaries = payload.1
            return payload.0
        case .failure(let failure):
            publish(.operation(failure))
            return 0
        }
    }

    @discardableResult
    func select(
        _ id: NoteID,
        permitsApply: @MainActor () -> Bool = { true }
    ) async -> Bool {
        guard id != activeID else { return true }
        let generation = renameGeneration
        let destination = selection
        guard id != renamingID, !Task.isCancelled, await flush(), saveConflict == nil else { return false }
        guard permitsApply(), generation == renameGeneration, destination == selection,
            !Task.isCancelled, !isDirty
        else { return false }
        cancelSearch()
        let original = editorStamp
        let repository = repository
        let result = await detached {
            try repository.loadWithRevision(id)
        } recover: {
            repository.fileURL(for: id)
        }
        await beforeSelectionPublication?()
        guard permitsApply(), !Task.isCancelled, original == editorStamp, generation == renameGeneration
        else { return false }
        switch result {
        case .success(let loaded):
            apply(loaded.document, revision: loaded.revision, summaries: summaries)
            return true
        case .failure(let failure):
            publish(.load(failure))
            return false
        }
    }

    @discardableResult
    func rename(_ id: NoteID, to title: String) async -> NoteID? {
        let original = editorStamp
        guard !Task.isCancelled, await flush(), !Task.isCancelled, original == editorStamp,
            saveConflict == nil, !isDirty
        else { return nil }
        cancelSearch()
        // A background note can become selected while a move is suspended. Invalidate reads
        // already in flight and reserve the writer through publication for every rename.
        renameGeneration &+= 1
        renamingID = id
        var renamedID: NoteID?
        let task = Task { @MainActor in
            defer {
                renamingID = nil
                saveTask = nil
            }
            guard !Task.isCancelled else { return }
            renamedID = await performRename(id, to: title, generation: original.repository)
        }
        saveTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return renamedID
    }

    private func performRename(_ id: NoteID, to title: String, generation: Int) async -> NoteID? {
        let repository = repository
        let result = await detached {
            let renamed = try repository.rename(id: id, title: title)
            return (renamed, try? repository.list())
        } recover: {
            repository.fileURL(for: id)
        }
        if case .success = result { await beforeRenamePublication?() }
        guard generation == repositoryGeneration else { return nil }
        switch result {
        case .success(let payload):
            if let refreshed = payload.1 { summaries = refreshed }
            if pendingCreation?.id == id { pendingCreation = nil }
            if id == activeID {
                activeID = payload.0
                saveSelection(payload.0)
            }
            return payload.0
        case .failure(let failure):
            publish(.operation(failure))
            return nil
        }
    }

    struct TrashTarget {
        let id: NoteID
        fileprivate let repository: Int
    }

    func trashTarget(for id: NoteID) -> TrashTarget {
        TrashTarget(id: id, repository: repositoryGeneration)
    }

    @discardableResult
    func trash(_ target: TrashTarget) async -> Bool {
        let id = target.id
        let original = editorStamp
        let generation = renameGeneration
        guard target.repository == original.repository, !Task.isCancelled,
            await flush(), !Task.isCancelled, original == editorStamp,
            generation == renameGeneration, renamingID == nil,
            saveConflict == nil, !isDirty
        else { return false }
        let replacesActive = id == activeID
        let remaining = summaries.filter { $0.id != id }
        var succeeded = false
        // Hold the writer through trash publication so a concurrent rename cannot move a successor.
        let task = Task { @MainActor in
            defer { saveTask = nil }
            guard !Task.isCancelled else { return }
            succeeded = await performTrash(
                id, replacesActive: replacesActive, remaining: remaining, original: original)
        }
        saveTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return succeeded
    }

    private func performTrash(
        _ id: NoteID, replacesActive: Bool, remaining: [NoteSummary], original: EditorStamp
    ) async -> Bool {
        let repository = repository
        let result = await detached {
            try repository.trash(id: id)
            let summaries = (try? repository.list()) ?? remaining
            let successor = replacesActive ? summaries.first : nil
            return (try? successor.map { try repository.loadWithRevision($0.id) }, summaries)
        } recover: {
            repository.fileURL(for: id)
        }
        if case .success = result { await beforeTrashPublication?() }
        guard original.repository == repositoryGeneration else { return false }
        switch result {
        case .success(let payload):
            cancelSearch()
            if pendingCreation?.id == id { pendingCreation = nil }
            // An empty collection is a legal resting state; only creating brings a note back.
            if replacesActive {
                guard original == editorStamp else {
                    summaries = payload.1
                    return false
                }
                apply(payload.0?.document, revision: payload.0?.revision, summaries: payload.1)
            } else {
                summaries = payload.1
            }
            return true
        case .failure(let failure):
            publish(.operation(failure))
            return false
        }
    }

    func updateSearchQuery(_ updated: String) {
        searchQuery = updated
        searchTask?.cancel()
        searchWorker?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration
        let capturedRepositoryGeneration = repositoryGeneration
        let query = NoteSearch.Query(updated)
        guard !query.isEmpty else {
            searchResults = []
            isSearching = false
            searchTask = nil
            searchWorker = nil
            return
        }
        isSearching = true
        // The previous query's rows must not linger under the new query text.
        searchResults = []
        let repository = repository
        let summaries = summaries
        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, generation == self.searchGeneration,
                capturedRepositoryGeneration == self.repositoryGeneration
            else { return }
            let worker = Task.detached(priority: .userInitiated) {
                Signposts.interval("Notes.search") {
                    repository.search(query, summaries: summaries)
                }
            }
            self.searchWorker = worker
            let results = await worker.value
            if let beforePublish = self.beforeSearchPublication { await beforePublish() }
            guard !Task.isCancelled, generation == self.searchGeneration,
                capturedRepositoryGeneration == self.repositoryGeneration
            else { return }
            self.searchResults = results
            self.isSearching = false
            self.searchWorker = nil
            self.searchTask = nil
        }
    }

    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchWorker?.cancel()
        searchWorker = nil
        searchGeneration &+= 1
        searchQuery = ""
        searchResults = []
        isSearching = false
    }

    /// Never cancels an in-flight write; every caller flushes first.
    func stop() {
        saveDebounce?.cancel()
        saveDebounce = nil
        cancelSearch()
    }

    func readDocument(id: NoteID) -> NoteDocument? {
        try? repository.load(id)
    }

    func readDocumentWithRevision(id: NoteID) -> (document: NoteDocument, revision: NoteRevision)? {
        try? repository.loadWithRevision(id)
    }

    func createHeadless(title: String, source: String) throws -> NoteDocument {
        let doc = try repository.create(title: title, source: source)
        Task { _ = await self.reload() }
        return doc
    }

    func saveHeadless(
        id: NoteID,
        source: String,
        expectation: NotesRepository.WriteExpectation
    ) throws(NotesRepository.Failure) -> NoteRevision {
        let rev = try repository.save(id: id, source: source, expectation: expectation)
        Task { _ = await self.reload() }
        return rev
    }

    private func reload(preferredID: NoteID?) async -> Bool {
        guard renamingID == nil else { return isLoaded }
        let original = editorStamp
        let repository = repository
        let generation = renameGeneration
        let reloadSource = !isDirty
        let result = await detached {
            if reloadSource { return try repository.loadWithRevision(preferredID: preferredID) }
            return (try repository.list(), nil)
        } recover: {
            repository.notesDirectory
        }
        guard !Task.isCancelled else { return false }
        guard original == editorStamp, generation == renameGeneration else { return true }
        switch result {
        case .success(let (summaries, loaded)):
            if reloadSource, !isDirty, saveTask == nil,
                !isLoaded || loaded?.document.id != activeID || !(loaded?.document.source ?? "").utf8.elementsEqual(source.utf8)
            {
                apply(loaded?.document, revision: loaded?.revision, summaries: summaries)
            } else {
                if reloadSource, !isDirty, saveTask == nil, let loaded {
                    loadedRevision = loaded.revision
                }
                self.summaries = summaries
            }
            return true
        case .failure(let failure):
            publish(.load(failure))
            // Only a first load may keep the window shut; a loaded store can still show its draft.
            return isLoaded
        }
    }

    private func scheduleSave() {
        saveDebounce?.cancel()
        saveDebounce = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil, let self else { return }
            saveDebounce = nil
            await flush()
        }
    }

    private func write(expectation overrideExpectation: NotesRepository.WriteExpectation? = nil) async {
        guard isDirty, let activeID else { return }
        let capturedRepositoryGeneration = repositoryGeneration
        let capturedEpoch = editorEpoch
        let capturedRevision = sourceRevision
        let savedSource = source
        let repository = repository
        let expectation =
            overrideExpectation
            ?? loadedRevision.map(NotesRepository.WriteExpectation.matching)
            ?? .absent
        let refreshAfterSave = self.refreshAfterSave
        onWriteSnapshot?()
        let result = await detached {
            let nextRevision = try repository.save(
                id: activeID, source: savedSource, expectation: expectation)
            // A failed sidebar refresh cannot undo a committed write or invalidate its new baseline.
            return (refreshAfterSave(repository), nextRevision)
        } recover: {
            repository.fileURL(for: activeID)
        }
        guard repositoryGeneration == capturedRepositoryGeneration,
            self.activeID == activeID, self.editorEpoch == capturedEpoch
        else { return }
        switch result {
        case .success(let (summaries, nextRevision)):
            if let summaries { self.summaries = summaries }
            loadedRevision = nextRevision
            saveConflict = nil
            isDirty = sourceRevision != capturedRevision
            if !isDirty, let pending = pendingRelocation {
                Task { [weak self] in await self?.relocate(to: pending) }
            }
        case .failure(let failure):
            saveFailed = true
            if case .externalConflict(_, let currentRevision, let currentSource) = failure {
                saveConflict = NoteSaveConflict(
                    id: activeID,
                    externalRevision: currentRevision,
                    externalSource: currentSource)
            }
            publish(.save(failure))
        }
    }

    private func apply(
        _ document: NoteDocument?,
        revision: NoteRevision?,
        summaries: [NoteSummary]
    ) {
        pendingCreation = nil
        self.summaries = summaries
        activeID = document?.id
        source = document?.source ?? ""
        loadedRevision = document == nil ? nil : revision
        editorEpoch &+= 1
        isDirty = false
        saveFailed = false
        saveConflict = nil
        isLoaded = true
        saveSelection(document?.id)
    }

    private func publish(_ issue: Issue) {
        onIssue?(issue)
    }

    /// Every repository call is blocking IO, so it runs off-main and reports one typed failure.
    private func detached<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value,
        recover fileURL: @escaping @Sendable () -> URL
    ) async -> Result<Value, NotesRepository.Failure> {
        await Task.detached(priority: .utility) {
            do {
                return .success(try work())
            } catch let failure as NotesRepository.Failure {
                return .failure(failure)
            } catch {
                return .failure(.io(fileURL: fileURL(), message: error.localizedDescription))
            }
        }.value
    }
}
