import Foundation
import os

/// Staged bundle → live stores. Everything merges except Launcher Learning, which replaces.
@MainActor
enum BackupApplier {
    struct Summary: Sendable {
        var settings: SettingsBackup.ApplySummary?
        var clipboard = 0
        var snippets = 0
        var snippetsNeedEnabling = false
        var notes = 0
        var learning = 0
        /// Reported rather than thrown: a failure here must not abort the categories after it.
        var problems: [String] = []
    }

    static func apply(
        _ categories: Set<BackupCategory>, from bundle: BackupBundle, to core: AppCore
    ) async -> Summary {
        var summary = Summary()
        if categories.contains(.configuration) {
            do {
                let data = try Data(contentsOf: bundle.settingsURL)
                let backup = try SettingsBackup(json: data)
                summary.settings = backup.apply(to: core)
            } catch {
                summary.problems.append(
                    "\(BackupCategory.configuration.descriptor.label): \(error.localizedDescription)"
                )
            }
        }
        if categories.contains(.clipboard) {
            let result = await importClipboard(bundle, into: core.clipboardStore)
            summary.clipboard = result.imported
            if summary.clipboard > 0 { core.clipboardStore.load() }
            if let problem = result.problem {
                summary.problems.append(
                    "\(BackupCategory.clipboard.descriptor.label): \(problem)")
            }
        }
        if categories.contains(.snippets) {
            let outcome = await applySnippets(bundle, to: core)
            summary.snippets = outcome.imported
            summary.snippetsNeedEnabling =
                summary.snippets > 0 && !core.settings.snippetsEnabled
            summary.problems.append(contentsOf: outcome.problems)
        }
        if categories.contains(.notes) {
            let outcome = await applyNotes(bundle, to: core)
            summary.notes = outcome.imported
            summary.problems.append(contentsOf: outcome.problems)
        }
        if categories.contains(.learning) {
            let outcome = applyLearning(bundle, to: core)
            summary.learning = outcome.applied
            summary.problems.append(contentsOf: outcome.problems)
        }
        return summary
    }

    // MARK: - Parts

    /// Off-main and streamed: a restored history runs to hundreds of thousands of clips.
    private nonisolated static func importClipboard(
        _ bundle: BackupBundle, into store: ClipboardStore
    ) async -> (imported: Int, problem: String?) {
        let firstProblem = OSAllocatedUnfairLock<String?>(initialState: nil)
        do {
            let items = try bundle.streamClipboardItems { error in
                firstProblem.withLock { current in
                    guard current == nil else { return }
                    current = error?.localizedDescription
                        ?? BackupFormatError.unreadable.localizedDescription
                }
            }
            let clips = items.lazy.compactMap { item -> ClipboardItem? in
                let clip = staged(item, in: bundle)
                // File references from another Mac are intentionally skipped.
                if clip == nil, item.kind != .file {
                    firstProblem.withLock { problem in
                        if problem == nil { problem = BackupFormatError.unreadable.localizedDescription }
                    }
                }
                return clip
            }
            let count = ClipboardStore.importStoredItems(
                inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir,
                sourceIsComplete: { firstProblem.withLock { $0 == nil } }, clips)
            guard let count else {
                return (0, firstProblem.withLock { $0 } ?? String(localized: "Import Failed"))
            }
            return (count, nil)
        } catch {
            return (0, error.localizedDescription)
        }
    }

    /// The row still points into staging; the store adopts the blob once it accepts the clip.
    private nonisolated static func staged(
        _ item: BackupClipboardItem, in bundle: BackupBundle
    ) -> ClipboardItem? {
        switch item.kind {
        case .text:
            guard let text = item.text else { return nil }
            return ClipboardItem(
                id: UUID(), kind: .text, text: text, imagePath: nil, createdAt: item.createdAt,
                sourceBundleID: item.sourceBundleID, pinnedAt: item.pinnedAt)
        case .image:
            guard let name = item.imageName, let url = bundle.clipboardImageURL(named: name) else {
                return nil
            }
            return ClipboardItem(
                id: UUID(), kind: .image, text: nil, imagePath: url.path,
                createdAt: item.createdAt, sourceBundleID: item.sourceBundleID,
                pinnedAt: item.pinnedAt)
        case .file:
            // A path from another Mac names nothing here, so the row is dropped rather than dead.
            guard let path = item.text, FileManager.default.fileExists(atPath: path) else {
                return nil
            }
            return ClipboardItem(
                id: UUID(), kind: .file, text: path, imagePath: nil, createdAt: item.createdAt,
                sourceBundleID: item.sourceBundleID, pinnedAt: item.pinnedAt)
        }
    }

    private static func applySnippets(
        _ bundle: BackupBundle, to core: AppCore
    ) async -> (imported: Int, problems: [String]) {
        let (documents, readErrors) = bundle.readDocuments(
            in: bundle.snippetsDirectory, extension: "md")
        var problems = readErrors.map {
            String(localized: "Couldn't import snippets: \($0)")
        }
        guard !documents.isEmpty else { return (0, problems) }

        let existingRecords: [StoredSnippet]
        if core.settings.snippetsEnabled {
            // Started first, so imported snippets reach the launcher at once rather than on relaunch.
            await core.snippetsStore.start()
            if case .failed(let message) = core.snippetsStore.state {
                problems.append(String(localized: "Couldn't import snippets: \(message)"))
                return (0, problems)
            }
            existingRecords = core.snippetsStore.snippets
        } else {
            do {
                let repo = SnippetRepository(
                    snippetsDirectory: core.snippetsStore.snippetsDirectory)
                existingRecords = try repo.load().records
            } catch {
                problems.append(
                    String(localized: "Couldn't import snippets: \(error.localizedDescription)"))
                return (0, problems)
            }
        }

        let existing = Set(existingRecords.map { Pair($0.snippet.name, $0.snippet.text) })
        var incoming: [Snippet] = []
        for document in documents {
            do {
                var parsed = try SnippetMarkdownSerializer.parse(
                    content: document.contents,
                    fileURL: bundle.snippetsDirectory.appendingPathComponent(document.name))
                let folderDir = (document.name as NSString).deletingLastPathComponent
                if !folderDir.isEmpty, folderDir != "." {
                    parsed.folder = SnippetFolderPath.validated(folderDir) ?? parsed.folder
                }
                incoming.append(parsed)
            } catch {
                problems.append(
                    String(localized: "Couldn't import snippets: \(error.localizedDescription)"))
            }
        }
        // Copy bundled `_folder.json` metadata into matching subfolders only when absent locally.
        for item in bundle.readFolderMetadata(in: bundle.snippetsDirectory) {
            let target = core.snippetsStore.snippetsDirectory.appendingPathComponent(item.relativePath)
            guard !FileManager.default.fileExists(atPath: target.path) else { continue }
            do {
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try item.data.write(to: target, options: .atomic)
            } catch {
                problems.append(
                    String(localized: "Couldn't import snippet folder settings: \(error.localizedDescription)"))
            }
        }
        // Deduped, so importing the same backup twice doesn't leave a second copy of everything.
        let fresh = incoming.filter { !existing.contains(Pair($0.name, $0.text)) }
        guard !fresh.isEmpty else { return (0, problems) }
        do {
            let count = try await core.snippetsStore.importSnippets(fresh).count
            return (count, problems)
        } catch {
            problems.append(
                String(localized: "Couldn't import snippets: \(error.localizedDescription)"))
            return (0, problems)
        }
    }

    private static func applyNotes(
        _ bundle: BackupBundle, to core: AppCore
    ) async -> (imported: Int, problems: [String]) {
        let (documents, readErrors) = bundle.readDocuments(
            in: bundle.notesDirectory, extension: "md")
        var problems = readErrors.map {
            "\(BackupCategory.notes.descriptor.label): \($0)"
        }
        guard !documents.isEmpty else { return (0, problems) }

        var operationError: String?
        let previousOnIssue = core.notesStore.onIssue
        core.notesStore.onIssue = { issue in
            if case .operation(let failure) = issue, operationError == nil {
                operationError = failure.localizedDescription
            }
            previousOnIssue?(issue)
        }
        defer { core.notesStore.onIssue = previousOnIssue }

        let imported = await core.notesStore.importNotes(
            documents.map {
                NotesRepository.Incoming(
                    title: ($0.name as NSString).deletingPathExtension, source: $0.contents)
            })
        if let operationError {
            problems.append("\(BackupCategory.notes.descriptor.label): \(operationError)")
        }
        return (imported, problems)
    }

    private static func applyLearning(
        _ bundle: BackupBundle, to core: AppCore
    ) -> (applied: Int, problems: [String]) {
        var applied = 0
        var problems: [String] = []
        let label = BackupCategory.learning.descriptor.label

        var decodedVisits: [String: LauncherVisit]?
        var decodedEmoji: [FrequentEmoji]?
        var decodedCalc: [CalcHistoryEntry]?

        do {
            decodedVisits = try bundle.decodeLearningIfPresent(
                .ranking, as: [String: LauncherVisit].self)
        } catch {
            problems.append("\(label): \(error.localizedDescription)")
        }
        do {
            decodedEmoji = try bundle.decodeLearningIfPresent(
                .emoji, as: [FrequentEmoji].self)
        } catch {
            problems.append("\(label): \(error.localizedDescription)")
        }
        do {
            decodedCalc = try bundle.decodeLearningIfPresent(
                .calculator, as: [CalcHistoryEntry].self)
        } catch {
            problems.append("\(label): \(error.localizedDescription)")
        }

        if let decodedVisits {
            core.launcherRanking.replace(decodedVisits)
            applied += decodedVisits.count
        }
        if let decodedEmoji {
            core.frequentEmoji.replace(decodedEmoji)
            applied += decodedEmoji.count
        }
        if let decodedCalc {
            core.calcHistory.replace(decodedCalc)
            applied += decodedCalc.count
        }
        return (applied, problems)
    }

    /// Name and body together, so two snippets sharing one name still both survive an import.
    private struct Pair: Hashable {
        let name: String
        let text: String

        init(_ name: String, _ text: String) {
            self.name = name
            self.text = text
        }
    }
}
