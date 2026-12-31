import CryptoKit
import Darwin
import Foundation
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

struct NotesRepository: Sendable {
    typealias TrashOperation = @Sendable (URL) throws -> Void

    enum WriteExpectation: Sendable, Equatable {
        /// Unconditional replacement (for direct callers outside optimistic concurrency).
        case any
        /// Replace only when the on-disk bytes still match this exact revision.
        case matching(NoteRevision)
        /// Write only when no file currently exists at the destination.
        case absent
    }

    enum Failure: Error, LocalizedError, Sendable, Equatable {
        case invalidTitle(String)
        case unreadable(URL)
        case invalidLocation(URL)
        case externalConflict(
            fileURL: URL,
            currentRevision: NoteRevision?,
            currentSource: String?
        )
        case io(fileURL: URL, message: String)

        var errorDescription: String? {
            switch self {
            case .invalidTitle(let title):
                return String(localized: "“\(title)” can't be used as a note title.")
            case .unreadable(let fileURL):
                return String(localized: "The note isn't valid UTF-8. (\(fileURL.lastPathComponent))")
            case .invalidLocation(let fileURL):
                return String(localized: "The note file is outside the notes folder. (\(fileURL.path))")
            case .externalConflict(let fileURL, let currentRevision, _):
                if currentRevision == nil {
                    return String(
                        localized:
                            "“\(fileURL.lastPathComponent)” was removed on disk while you had unsaved changes."
                    )
                }
                return String(
                    localized:
                        "“\(fileURL.lastPathComponent)” was changed on disk while you had unsaved changes."
                )
            case .io(let fileURL, let message):
                return String(localized: "Could not access \(fileURL.path): \(message)")
            }
        }
    }

    static func revision(for data: Data) -> NoteRevision {
        NoteRevision(sha256: Data(SHA256.hash(data: data)))
    }

    let notesDirectory: URL
    private let trashOperation: TrashOperation
    private let beforeRecoveryPublication: @Sendable (URL) throws -> Void

    init(
        notesDirectory: URL,
        beforeRecoveryPublication: @escaping @Sendable (URL) throws -> Void = { _ in },
        trashOperation: @escaping TrashOperation = { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    ) {
        self.notesDirectory = notesDirectory
        self.trashOperation = trashOperation
        self.beforeRecoveryPublication = beforeRecoveryPublication
    }

    func list() throws(Failure) -> [NoteSummary] {
        try mappedError(at: notesDirectory) {
            try ensureDirectory()
            let keys: Set<URLResourceKey> = [
                .contentModificationDateKey, .isHiddenKey, .isRegularFileKey,
                .isSymbolicLinkKey
            ]
            return try FileManager.default.contentsOfDirectory(
                at: notesDirectory,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )
            // An unreadable entry is skipped: one bad file must not hide the rest.
            .compactMap { candidate -> NoteSummary? in
                guard candidate.pathExtension.caseInsensitiveCompare("md") == .orderedSame,
                    let values = try? candidate.resourceValues(forKeys: keys),
                    values.isRegularFile == true, values.isSymbolicLink != true,
                    values.isHidden != true,
                    let url = try? validatedFileURL(candidate)
                else { return nil }
                let title = url.deletingPathExtension().lastPathComponent
                return NoteSummary(
                    id: NoteID(rawValue: url.lastPathComponent),
                    title: title,
                    firstLine: NoteTitle.isUnnamed(title) ? firstLine(of: url) : nil,
                    modifiedAt: values.contentModificationDate ?? .distantPast)
            }
            .sorted(by: summaryPrecedes)
        }
    }

    /// A `nil` document is an empty collection, not a failure: creating is always the user's move.
    func load(preferredID: NoteID?) throws(Failure) -> ([NoteSummary], NoteDocument?) {
        let (summaries, loaded) = try loadWithRevision(preferredID: preferredID)
        return (summaries, loaded?.document)
    }

    func loadWithRevision(
        preferredID: NoteID?
    ) throws(Failure) -> ([NoteSummary], (document: NoteDocument, revision: NoteRevision)?) {
        let summaries = try list()
        if let preferredID, summaries.contains(where: { $0.id == preferredID }) {
            return (summaries, try loadWithRevision(preferredID))
        }
        guard let first = summaries.first else { return (summaries, nil) }
        return (summaries, try loadWithRevision(first.id))
    }

    func load(_ id: NoteID) throws(Failure) -> NoteDocument {
        try loadWithRevision(id).document
    }

    /// A discard decision applies only to the disk version shown when the user chose it.
    func loadConflictVersion(
        _ id: NoteID, matching expected: NoteRevision?
    ) throws(Failure) -> (document: NoteDocument, revision: NoteRevision)? {
        let candidate = fileURL(for: id)
        return try mappedError(at: candidate) {
            let url = try validatedFileURL(candidate)
            let data = try readExistingData(at: url)
            let revision = data.map { Self.revision(for: $0) }
            let source = data.flatMap { String(data: $0, encoding: .utf8) }
            guard revision == expected else {
                throw Failure.externalConflict(fileURL: url, currentRevision: revision, currentSource: source)
            }
            guard let revision else { return nil }
            guard let source else { throw Failure.unreadable(url) }
            return (NoteDocument(id: id, source: source), revision)
        }
    }

    func loadWithRevision(_ id: NoteID) throws(Failure) -> (document: NoteDocument, revision: NoteRevision) {
        let candidate = fileURL(for: id)
        return try mappedError(at: candidate) {
            let url = try validatedFileURL(candidate)
            let data = try Data(contentsOf: url)
            guard let source = String(data: data, encoding: .utf8) else {
                throw Failure.unreadable(url)
            }
            return (
                document: NoteDocument(id: NoteID(rawValue: url.lastPathComponent), source: source),
                revision: Self.revision(for: data)
            )
        }
    }

    func create(title: String = "Untitled", source: String = "") throws(Failure) -> NoteDocument {
        try createWithRevision(title: title, source: source).document
    }

    func createWithRevision(
        title: String = "Untitled",
        source: String = ""
    ) throws(Failure) -> (document: NoteDocument, revision: NoteRevision) {
        try mappedError(at: notesDirectory) {
            let url = try claimUniqueURL(base: try validatedTitle(title)) {
                try writeNewFileAtomically(Data(source.utf8), to: $0)
            }
            return try loadWithRevision(NoteID(rawValue: url.lastPathComponent))
        }
    }

    /// One note as a backup carries it, before it has a file to live in.
    struct Incoming: Sendable, Equatable {
        let title: String
        let source: String
    }

    /// Beside the existing notes, never over them; an unusable title is skipped, not fatal.
    func importNotes(_ notes: [Incoming]) throws(Failure) -> Int {
        try mappedError(at: notesDirectory) {
            var imported = 0
            for note in notes {
                guard let base = try? validatedTitle(note.title) else { continue }
                _ = try claimUniqueURL(base: base) {
                    try writeNewFileAtomically(Data(note.source.utf8), to: $0)
                }
                imported += 1
            }
            return imported
        }
    }

    func save(id: NoteID, source: String) throws(Failure) {
        _ = try save(id: id, source: source, expectation: .any)
    }

    @discardableResult
    func save(
        id: NoteID,
        source: String,
        expectation: WriteExpectation
    ) throws(Failure) -> NoteRevision {
        let candidate = fileURL(for: id)
        return try mappedError(at: candidate) {
            let url = try validatedFileURL(candidate)
            let data = Data(source.utf8)
            let nextRevision = Self.revision(for: data)
            try coordinatedWrite(at: url, options: .forReplacing) { coordinatedURL in
                let targetURL = try validatedFileURL(coordinatedURL)
                switch expectation {
                case .any:
                    break
                case .matching(let expected):
                    guard let existingData = try readExistingData(at: targetURL) else {
                        throw Failure.externalConflict(
                            fileURL: targetURL,
                            currentRevision: nil,
                            currentSource: nil)
                    }
                    let actual = Self.revision(for: existingData)
                    guard actual == expected else {
                        throw Failure.externalConflict(
                            fileURL: targetURL,
                            currentRevision: actual,
                            currentSource: String(data: existingData, encoding: .utf8))
                    }
                case .absent:
                    try writeNewFileAtomically(data, to: targetURL, publish: publishRecoveredNote)
                    return
                }
                try data.write(to: targetURL, options: .atomic)
            }
            return nextRevision
        }
    }

    func rename(id: NoteID, title: String) throws(Failure) -> NoteID {
        let candidate = fileURL(for: id)
        return try mappedError(at: candidate) {
            let sourceURL = try validatedFileURL(candidate)
            let base = try validatedTitle(title)
            // Exact, not folded: a change of case or accents alone is a rename the user asked for.
            guard base + ".md" != id.rawValue else { return id }
            let destination = try claimUniqueURL(base: base, renaming: id) { destination in
                try coordinatedWrite(at: sourceURL, options: .forMoving) { coordinatedURL in
                    try FileManager.default.moveItem(
                        at: try validatedFileURL(coordinatedURL), to: destination)
                }
            }
            return NoteID(rawValue: destination.lastPathComponent)
        }
    }

    func trash(id: NoteID) throws(Failure) {
        let candidate = fileURL(for: id)
        try mappedError(at: candidate) {
            let url = try validatedFileURL(candidate)
            try coordinatedWrite(at: url, options: .forDeleting) { coordinatedURL in
                try trashOperation(try validatedFileURL(coordinatedURL))
            }
        }
    }

    func search(
        _ query: NoteSearch.Query,
        summaries: [NoteSummary],
        limit: Int = 200
    ) -> [NoteSearchResult] {
        guard !query.isEmpty, limit > 0 else { return [] }
        var results: [NoteSearchResult] = []
        for summary in summaries {
            if Task.isCancelled { break }
            let source = try? load(summary.id).source
            if let result = NoteSearch.match(query: query, summary: summary, source: source) {
                results.append(result)
            }
        }
        return Array(results.sorted(by: NoteSearch.precedes).prefix(limit))
    }

    func fileURL(for id: NoteID) -> URL {
        notesDirectory.appendingPathComponent(id.rawValue)
    }

    /// Only an unnamed note pays for this, and only for the head of its file.
    private func firstLine(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: NoteTitle.headByteCount), !head.isEmpty
        else { return nil }
        // A fixed-size read can land mid-character, so back off to the last complete one.
        for dropped in 0...3 where head.count > dropped {
            if let text = String(bytes: head.dropLast(dropped), encoding: .utf8) {
                return NoteTitle.firstLine(of: text)
            }
        }
        return nil
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(
            at: notesDirectory, withIntermediateDirectories: true)
    }

    /// Claims the first free `<base>.md`, `<base> 2.md`, …; a lost race only advances the suffix.
    private func claimUniqueURL(
        base: String,
        renaming id: NoteID? = nil,
        _ claim: (URL) throws -> Void
    ) throws -> URL {
        let occupied = Set(try list().lazy.filter { $0.id != id }.map { folded($0.id.rawValue) })
        var suffix = 1
        while true {
            let candidate = uniqueCandidate(base: base, suffix: suffix)
            let name = folded(candidate.lastPathComponent)
            // A case-only rename collides with its own file, which the move then replaces in place.
            let isSelf = id.map { name == folded($0.rawValue) } ?? false
            guard !occupied.contains(name),
                isSelf || !FileManager.default.fileExists(atPath: candidate.path)
            else {
                suffix += 1
                continue
            }
            do {
                try claim(candidate)
                return candidate
            } catch {
                guard !isSelf, FileManager.default.fileExists(atPath: candidate.path) else {
                    throw error
                }
                suffix += 1
            }
        }
    }

    private func validatedFileURL(_ candidate: URL) throws -> URL {
        let standardized = candidate.standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath()
        let expectedParent = notesDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.deletingLastPathComponent().path == expectedParent.path,
            standardized.lastPathComponent == candidate.lastPathComponent,
            standardized.pathExtension.caseInsensitiveCompare("md") == .orderedSame
        else { throw Failure.invalidLocation(candidate) }
        return standardized
    }

    private func validatedTitle(_ raw: String) throws -> String {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.lowercased().hasSuffix(".md") { title.removeLast(3) }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != ".", title != "..", !title.hasPrefix("."),
            !title.contains("/"), !title.contains("\0")
        else { throw Failure.invalidTitle(raw) }
        return title
    }

    private func uniqueCandidate(base: String, suffix: Int) -> URL {
        let suffixText = suffix == 1 ? "" : " \(suffix)"
        return notesDirectory.appendingPathComponent("\(base)\(suffixText).md")
    }

    private func summaryPrecedes(_ lhs: NoteSummary, _ rhs: NoteSummary) -> Bool {
        if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
        return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
    }

    private func folded(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Saves an image attachment into the `assets` subdirectory of the notes directory.
    /// Returns the relative path (e.g. `assets/image-timestamp.png`) and the full file URL.
    @discardableResult
    func saveImageAttachment(
        data: Data,
        originalName: String? = nil,
        preferredExtension: String = "png"
    ) throws(Failure) -> (relativePath: String, url: URL) {
        try mappedError(at: notesDirectory) {
            let assetsDir = notesDirectory.appendingPathComponent("assets", isDirectory: true)
            try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

            let ext = (originalName as NSString?)?.pathExtension.lowercased()
            let finalExt = (ext != nil && !ext!.isEmpty) ? ext! : preferredExtension
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
            let timeString = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let shortID = String(UUID().uuidString.prefix(8)).lowercased()
            let filename = "image-\(timeString)-\(shortID).\(finalExt)"

            let destination = assetsDir.appendingPathComponent(filename)
            try writeNewFileAtomically(data, to: destination)
            return ("assets/\(filename)", destination)
        }
    }

    private func readExistingData(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch let error as NSError
            where error.domain == NSPOSIXErrorDomain && error.code == ENOENT
        {
            return nil
        }
    }

    // A non-coordinating editor can recreate a deleted note at any time. Check absence and publish
    // in one filesystem operation, never falling back to a replacing rename.
    private func publishRecoveredNote(_ temporary: URL, to destination: URL) throws {
        try beforeRecoveryPublication(destination)
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let code = errno
        guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        let current = try readExistingData(at: validatedFileURL(destination))
        throw Failure.externalConflict(
            fileURL: destination,
            currentRevision: current.map { Self.revision(for: $0) },
            currentSource: current.flatMap { String(data: $0, encoding: .utf8) })
    }

    private func writeNewFileAtomically(
        _ data: Data, to destination: URL,
        publish: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    ) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(
            ".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary, options: .atomic)
            try publish(temporary, destination)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private func coordinatedWrite<Value>(
        at fileURL: URL,
        options: NSFileCoordinator.WritingOptions,
        _ mutation: (URL) throws -> Value
    ) throws -> Value {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<Value, Swift.Error>?
        coordinator.coordinate(
            writingItemAt: fileURL,
            options: options,
            error: &coordinationError
        ) { coordinatedURL in
            result = Result { try mutation(coordinatedURL) }
        }
        if let result { return try result.get() }
        if let coordinationError { throw coordinationError }
        throw CocoaError(.fileWriteUnknown)
    }

    private func mappedError<Value>(
        at fileURL: URL,
        _ operation: () throws -> Value
    ) throws(Failure) -> Value {
        do {
            return try operation()
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .io(fileURL: fileURL, message: error.localizedDescription)
        }
    }
}
