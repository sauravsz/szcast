import CoreGraphics
import Foundation

@main
@MainActor
struct NotesTests {
    private static var failures = 0

    static func main() async throws {
        try testRepositoryAndSearch()
        testDerivedTitles()
        await testWordCount()
        testMarkdownParser()
        testMarkdownEditing()
        testMarkdownFormatting()
        testRevealPolicy()
        testRestingCaret()
        try testUnnamedNotesTitleThemselves()
        try testCreatedNoteHoldsItsSource()
        testSwitcherInteraction()
        testWindowPlacement()
        try await testStoreCollectionAndAutosave()
        try await testStoreRefreshesExternalEdits()
        try await testExternalConflictPreservesDraft()
        try await testDisabledConflictAndRecoveryRace()
        try await testStoreRefreshPreservesDrafts()
        try await testSwitchAndPostSaveRefresh()
        try await testRetryCommittedCreation()
        try await testRecoveryOwnership()
        try await testTrashConfirmationOwnership()
        try await testStoreRefreshRecoversFromFailures()
        try await testCollectionMutationsFlushTheDraft()
        try await testStoreRecoversFromFailures()
        try await testStoreRelocates()
        try await testFlushDuringActiveRename()
        try await testSelectionDuringInactiveRename()
        try await testRenameWaitsForTrashPublication()
        try await testDailyNoteRejectedAfterInactiveRename()
        try await testBatch73Reliability()
        try await testDailyNoteCreationAndReuse()
        try testImageAttachments()
        testObsidianSyntaxAndExport()

        print(failures == 0 ? "Notes tests passed" : "\(failures) tests failed")
        exit(failures == 0 ? 0 : 1)
    }

    private static func testRepositoryAndSearch() throws {
        let root = temporaryRoot("repository")
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("com.sauravsz.szcast")
        let stable = try repository(in: root, support: support)
        let development = try repository(
            in: root, support: root.appendingPathComponent("com.sauravsz.szcast.dev"))

        try FileManager.default.createDirectory(
            at: stable.notesDirectory, withIntermediateDirectories: true)
        let floatingID = NoteID(rawValue: "Floating Note.md")
        try "existing".write(
            to: stable.fileURL(for: floatingID), atomically: true, encoding: .utf8)
        let firstLoad = try stable.load(preferredID: nil)
        check("an existing Floating Note is discovered without migration", firstLoad.1?.id == floatingID)
        check("existing Markdown source is preserved", firstLoad.1?.source == "existing")
        check(
            "channels receive different Notes directories",
            stable.notesDirectory.standardizedFileURL != development.notesDirectory.standardizedFileURL)

        let untitled = try stable.create()
        let secondUntitled = try stable.create()
        check("first creation uses the plain default title", untitled.id.rawValue == "Untitled.md")
        check("duplicate titles receive a numeric suffix", secondUntitled.id.rawValue == "Untitled 2.md")

        let source = "# Heading\n\nLiteral **Markdown** and café snow\n"
        try stable.save(id: untitled.id, source: source)
        check("UTF-8 Markdown round-trips unchanged", try stable.load(untitled.id).source == source)

        try Data("external".utf8).write(to: stable.fileURL(for: untitled.id), options: .atomic)
        try stable.save(id: untitled.id, source: source)
        check(
            "szcast is the only writer, so a save replaces whatever is on disk",
            try stable.load(untitled.id).source == source)

        let plan = try stable.create(title: "Plan")
        let foldedCollision = try stable.create(title: "plán")
        check(
            "title collisions are case- and diacritic-insensitive",
            foldedCollision.id.rawValue == "plán 2.md")
        let renamed = try stable.rename(id: secondUntitled.id, title: "Plan")
        check("rename uses the same unique-title rule", renamed.rawValue == "Plan 3.md")

        let recased = try stable.rename(id: renamed, title: "PLAN 3")
        check("a rename that changes only case renames the file", recased.rawValue == "PLAN 3.md")
        let accented = try stable.rename(id: recased, title: "Plán 3")
        check("a rename that adds only accents renames the file", accented.rawValue == "Plán 3.md")
        check(
            "a rename to the identical title is a no-op",
            try stable.rename(id: accented, title: "Plán 3") == accented)
        check(
            "a renamed note leaves no copy under its old name",
            !(try stable.list()).contains { $0.id.rawValue == "Plan 3.md" })

        do {
            _ = try stable.create(title: "../escape")
            check("path-forming titles are rejected", false)
        } catch let failure {
            if case .invalidTitle = failure {
                check("path-forming titles are rejected", true)
            } else {
                check("an invalid title reports the title error", false)
            }
        }

        let bodyMatches = stable.search(
            NoteSearch.Query("cafe snow"), summaries: try stable.list(), limit: 10)
        check(
            "search matches Markdown bodies without transforming source",
            bodyMatches.contains { $0.id == untitled.id })
        let titleMatches = stable.search(
            NoteSearch.Query("Plan"), summaries: try stable.list(), limit: 1)
        check("search obeys its presentation limit", titleMatches.count == 1)
        check(
            "title matches outrank body-only matches",
            titleMatches.first?.summary.title.hasPrefix("Plan") == true)

        try stable.trash(id: plan.id)
        check(
            "deletion moves the file through the injected Trash operation",
            FileManager.default.fileExists(
                atPath: trashDirectory(in: root).appendingPathComponent(plan.id.rawValue).path))

        let outside = root.appendingPathComponent("outside.md")
        try Data("outside".utf8).write(to: outside)
        let symlinkID = NoteID(rawValue: "Linked.md")
        try FileManager.default.createSymbolicLink(
            at: stable.fileURL(for: symlinkID), withDestinationURL: outside)
        do {
            _ = try stable.load(symlinkID)
            check("a note cannot escape its channel through a symlink", false)
        } catch let failure {
            if case .invalidLocation = failure {
                check("a note cannot escape its channel through a symlink", true)
            } else {
                check("an escaping symlink reports its invalid location", false)
            }
        }
        check(
            "symlinked Markdown files are absent from enumeration",
            !(try stable.list()).contains { $0.id == symlinkID })

        let empty = try repository(
            in: root, support: root.appendingPathComponent("com.sauravsz.szcast.empty"))
        let emptyLoad = try empty.load(preferredID: nil)
        check("an empty collection loads no document", emptyLoad.0.isEmpty && emptyLoad.1 == nil)
        check(
            "loading an empty collection creates no file",
            (try FileManager.default.contentsOfDirectory(atPath: empty.notesDirectory.path)).isEmpty)
    }

    private static func testWordCount() async {
        let empty = await NoteWordCount.count(in: "")
        let blank = await NoteWordCount.count(in: "  \n\t \n")
        let markdown = await NoteWordCount.count(
            in: "# Plan\n- **bold** and _italic_ — don't stop.\n- [ ] task")
        let mixed = await NoteWordCount.count(in: "café naïve 42 3.14")
        let unspaced = await NoteWordCount.count(in: "我今天去商店买东西")
        check("an empty note has no words", empty == 0)
        check("whitespace alone has no words", blank == 0)
        check("Markdown markers and punctuation are not words", markdown == 7)
        check("numbers and accented words count", mixed == 4)
        check("text without spaces still splits into words", unspaced > 1)
    }

    private static func testDerivedTitles() {
        check(
            "an unnamed display title keeps its numeric suffix",
            NoteTitle.displayName("Untitled 12") == String(localized: "Untitled") + " 12")
        check(
            "display localization leaves user titles untouched",
            NoteTitle.displayName("Untitled notes") == "Untitled notes"
                && NoteTitle.displayName("Plan") == "Plan")
        check(
            "the names Create claims are unnamed",
            NoteTitle.isUnnamed("Untitled") && NoteTitle.isUnnamed("Untitled 12"))
        check(
            "a typed title is never unnamed",
            !NoteTitle.isUnnamed("Plan") && !NoteTitle.isUnnamed("untitled")
                && !NoteTitle.isUnnamed("Untitled notes") && !NoteTitle.isUnnamed("Untitled 2b"))

        check(
            "a heading marker is not part of the derived title",
            NoteTitle.firstLine(of: "#  Groceries \n\nmilk") == "Groceries")
        check(
            "task titles omit checkbox syntax",
            NoteTitle.firstLine(of: "- [ ] Groceries\n- [x] milk") == "Groceries")
        check(
            "leading blank lines are skipped",
            NoteTitle.firstLine(of: "\n \t \n  café snow\nmore") == "café snow")
        check(
            "a hashtag is literal text, not a heading",
            NoteTitle.firstLine(of: "####### seven\n") == "####### seven"
                && NoteTitle.firstLine(of: "#tag") == "#tag")
        check(
            "a blank note derives no title",
            NoteTitle.firstLine(of: "") == nil && NoteTitle.firstLine(of: "\n  \n\t\n") == nil)
        check(
            "a wall of text is capped to one row",
            NoteTitle.firstLine(of: String(repeating: "a", count: 400))?.count == 120)
        check("a task title drops its box", NoteTitle.firstLine(of: "- [ ] Buy milk") == "Buy milk")
        check("a bullet title drops its marker", NoteTitle.firstLine(of: "  * errands\n") == "errands")
        check("a quote title drops its marker", NoteTitle.firstLine(of: "> quoted words") == "quoted words")
        check(
            "a bold title drops its delimiters", NoteTitle.firstLine(of: "Buy **milk** now") == "Buy milk now"
        )
        check(
            "a link title keeps only its label",
            NoteTitle.firstLine(of: "[Plan](https://a.com) v2") == "Plan v2")
        check(
            "rules and fences carry no title",
            NoteTitle.firstLine(of: "---\n```swift\nlet x = 1\n```") == "let x = 1")
    }

    private static func testCreatedNoteHoldsItsSource() throws {
        let root = temporaryRoot("created-source")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)

        let created = try repository.create(source: "Call Sam ☎️\n")
        check(
            "a note created with text starts out holding it",
            try repository.load(created.id).source == "Call Sam ☎️\n")
    }

    private static func testUnnamedNotesTitleThemselves() throws {
        let root = temporaryRoot("derived")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)

        let unnamed = try repository.create()
        try repository.save(id: unnamed.id, source: "# Groceries\n\nmilk\n")
        let named = try repository.create(title: "Plan")
        try repository.save(id: named.id, source: "# Ignored heading\n")

        let summaries = try repository.list()
        let unnamedSummary = try require(summaries.first { $0.id == unnamed.id })
        check("an unnamed note shows its first line", unnamedSummary.displayTitle == "Groceries")
        check("an unnamed note keeps its filename as its title", unnamedSummary.title == "Untitled")
        let namedSummary = try require(summaries.first { $0.id == named.id })
        check(
            "a named note ignores its first line",
            namedSummary.firstLine == nil && namedSummary.displayTitle == "Plan")

        let fuzzy = repository.search(NoteSearch.Query("Grcrs"), summaries: summaries, limit: 10)
        check(
            "search matches a derived title the body never spells out",
            fuzzy.count == 1 && fuzzy.first?.id == unnamed.id)

        let renamed = try repository.rename(id: unnamed.id, title: "Shopping")
        let afterRename = try require((try repository.list()).first { $0.id == renamed })
        check("naming a note retires its derived title", afterRename.firstLine == nil)
    }

    private static func testSwitcherInteraction() {
        let id = NoteID(rawValue: "Project.md")
        var rename = NoteSwitcherRenameState()
        check("switcher rename starts inactive", !rename.isActive)
        rename.begin(id: id, title: "Project")
        check("switcher rename captures identity and title", rename.id == id && rename.draft == "Project")
        rename.updateDraft("Project plan")
        let committed = rename.commit()
        check(
            "switcher rename commits once and clears its state",
            committed?.id == id && committed?.title == "Project plan" && !rename.isActive)
        check("an inactive rename cannot commit", rename.commit() == nil)

        let first = NoteID(rawValue: "First.md")
        let second = NoteID(rawValue: "Second.md")
        let third = NoteID(rawValue: "Third.md")
        let fallback = NoteID(rawValue: "Untitled.md")
        check(
            "Trash selects the next switcher row",
            NoteSwitcherSelection.replacement(
                afterRemoving: second,
                from: [first, second, third],
                fallback: fallback) == third)
        check(
            "Trash selects the previous row when removing the last one",
            NoteSwitcherSelection.replacement(
                afterRemoving: third,
                from: [first, second, third],
                fallback: fallback) == second)
        check(
            "Trash uses the post-operation fallback when no row remains",
            NoteSwitcherSelection.replacement(
                afterRemoving: first,
                from: [first],
                fallback: fallback) == fallback)
    }

    private static func testWindowPlacement() {
        let visible = CGRect(x: 0, y: 50, width: 1440, height: 850)
        let window = CGRect(x: 100, y: 100, width: 440, height: 312)
        check(
            "corner placement respects menu bar and Dock insets",
            NoteWindowPlacement.topRight(window, in: visible, inset: 40)
                == CGRect(x: 960, y: 548, width: 440, height: 312))

        let external = CGRect(x: -1920, y: 30, width: 1880, height: 1020)
        check(
            "corner placement respects another display's origin",
            NoteWindowPlacement.topRight(window, in: external, inset: 40)
                == CGRect(x: -520, y: 698, width: 440, height: 312))

        let nearlyFull = CGRect(x: 0, y: 0, width: 1420, height: 830)
        check(
            "corner placement reduces the inset rather than pushing a fitting window offscreen",
            NoteWindowPlacement.topRight(nearlyFull, in: visible, inset: 40)
                == CGRect(x: 0, y: 50, width: 1420, height: 830))

        let oversized = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        check(
            "oversized notes retain their size and align the top-right corner",
            NoteWindowPlacement.topRight(oversized, in: visible, inset: 40)
                == CGRect(x: -160, y: -100, width: 1600, height: 1000))

        let highWindow = CGRect(x: 100, y: 500, width: 440, height: 180)
        let heights: ClosedRange<CGFloat> = 180...860
        check(
            "fitting grows downward and preserves width and the top edge",
            NoteWindowPlacement.fitting(highWindow, toHeight: 300, within: heights, in: visible)
                == CGRect(x: 100, y: 380, width: 440, height: 300))
        check(
            "fitting moves the window up when it reaches the Dock",
            NoteWindowPlacement.fitting(window, toHeight: 500, within: heights, in: visible)
                == CGRect(x: 100, y: 50, width: 440, height: 500))
        check(
            "fitting stops at the screen's usable height",
            NoteWindowPlacement.fitting(highWindow, toHeight: 2000, within: heights, in: visible)
                == CGRect(x: 100, y: 50, width: 440, height: 850))
        let tall = CGRect(x: 0, y: 0, width: 2560, height: 1400)
        let tallWindow = CGRect(x: 100, y: 1000, width: 440, height: 312)
        check(
            "fitting stops at the height limit on a tall display",
            NoteWindowPlacement.fitting(tallWindow, toHeight: 2000, within: heights, in: tall)
                == CGRect(x: 100, y: 452, width: 440, height: 860))
        check(
            "fitting shrinks shorter content and preserves the top edge",
            NoteWindowPlacement.fitting(window, toHeight: 200, within: heights, in: visible)
                == CGRect(x: 100, y: 212, width: 440, height: 200))
        check(
            "fitting never shrinks below the minimum height",
            NoteWindowPlacement.fitting(window, toHeight: 40, within: heights, in: visible)
                == CGRect(x: 100, y: 232, width: 440, height: 180))
        let externalWindow = CGRect(x: -900, y: 700, width: 500, height: 180)
        check(
            "fitting uses the current display's origin and rounds up fractional heights",
            NoteWindowPlacement.fitting(externalWindow, toHeight: 300.2, within: heights, in: external)
                == CGRect(x: -900, y: 579, width: 500, height: 301))
    }

    private static func testStoreCollectionAndAutosave() async throws {
        let root = temporaryRoot("store")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)
        let selection = SelectionBox()
        let store = NotesStore(
            repository: repository,
            loadSelection: { selection.id },
            saveSelection: { selection.id = $0 })
        let started = await store.create()
        check(
            "Create Note is one file when it is the first action",
            started && store.activeTitle == "Untitled" && store.summaries.count == 1)
        check("active selection is persisted separately from note files", selection.id == store.activeID)

        store.updateSource("# Draft heading\nbody")
        check(
            "an unnamed note titles itself from the live draft",
            store.activeTitle == "Draft heading")

        store.updateSource("first")
        store.updateSource("latest searchable body")
        await waitUntil { !store.isDirty }
        let firstID = try require(store.activeID)
        check(
            "debounced autosave writes only the latest source",
            try String(contentsOf: repository.fileURL(for: firstID), encoding: .utf8)
                == "latest searchable body")

        let created = await store.create()
        check("store creates another note", created)
        let secondID = try require(store.activeID)
        check("the new note becomes active", secondID != firstID)
        let renamedID = await store.rename(secondID, to: "Project")
        check(
            "rename updates active identity and title",
            renamedID == store.activeID && store.activeTitle == "Project")

        store.updateSearchQuery("searchable")
        await waitUntil { !store.isSearching }
        check(
            "on-demand search finds body text in another note",
            store.searchResults.contains { $0.id == firstID })
        store.cancelSearch()
        let selectionBeforeRejection = selection.id
        let activeBeforeRejection = store.activeID
        let rejectedSelection = await store.select(firstID, permitsApply: { false })
        check(
            "a superseded selection cannot change or persist the active note",
            !rejectedSelection && store.activeID == activeBeforeRejection
                && selection.id == selectionBeforeRejection)
        let selected = await store.select(firstID)
        check(
            "select flushes and changes the active document",
            selected && store.source == "latest searchable body")

        let activeURL = repository.fileURL(for: firstID)
        store.updateSource("draft that outlives a switch")
        let switched = await store.select(try require(renamedID))
        let flushedOnSwitch = try String(contentsOf: activeURL, encoding: .utf8)
        check(
            "switching flushes the draft before it loads another note",
            switched && flushedOnSwitch == "draft that outlives a switch")
        _ = await store.select(firstID)

        let projectID = try require(renamedID)
        let trashed = await store.trash(store.trashTarget(for: projectID))
        check("a non-active note moves to Trash", trashed)
        check(
            "trashing another note moves it through the injected Trash operation",
            FileManager.default.fileExists(
                atPath: trashDirectory(in: root).appendingPathComponent(projectID.rawValue).path))
        check("trashing another note keeps the active note", store.activeID == firstID)

        for summary in store.summaries {
            _ = await store.trash(store.trashTarget(for: summary.id))
        }
        check(
            "deleting the last note leaves the collection empty",
            store.summaries.isEmpty && store.activeID == nil && store.source.isEmpty)
        check("an empty collection is still loaded", store.isLoaded)
        store.updateSource("ignored with no active note")
        check("editing does nothing while no note is active", store.source.isEmpty)
        let recreated = await store.create()
        check("creating restores an active note", recreated && store.activeID != nil)
        store.stop()
    }

    private static func testStoreRefreshesExternalEdits() async throws {
        let root = temporaryRoot("external-edits")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)
        let selection = SelectionBox()
        let store = NotesStore(
            repository: repository, saveSelection: { selection.id = $0 })
        defer { store.stop() }

        _ = await store.create()
        let activeID = try require(store.activeID)
        let activeURL = repository.fileURL(for: activeID)
        let unchecked = "- [ ] First task\n- [ ] Second task\n"
        store.updateSource("- [x] First task\n- [x] Second task\n")
        _ = await store.flush()
        let epoch = store.editorEpoch
        let modifiedAt = try activeURL.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        try unchecked.write(to: activeURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: try require(modifiedAt)], ofItemAtPath: activeURL.path)

        let refreshed = await store.start()
        check(
            "reopening reloads externally reset checkboxes even with an unchanged modification date",
            refreshed && store.activeID == activeID && store.source == unchecked && !store.isDirty)
        check("an external edit resets the editor history", store.editorEpoch == epoch + 1)

        let refreshedEpoch = store.editorEpoch
        let unchanged = await store.start()
        check(
            "reopening unchanged contents preserves editor history",
            unchanged && store.source == unchecked && store.editorEpoch == refreshedEpoch)

        let other = try repository.create(title: "Other")
        try repository.save(id: other.id, source: "Another note")
        _ = await store.start()
        check(
            "externally added notes appear without replacing the active note or its history",
            store.summaries.contains { $0.id == other.id }
                && store.activeID == activeID && store.editorEpoch == refreshedEpoch)

        let externalText = "# Updated elsewhere\n🧑🏽‍💻 Plain text\n"
        try externalText.write(to: activeURL, atomically: true, encoding: .utf8)
        _ = await store.start()
        check(
            "external text edits refresh both the source and the derived title",
            store.source == externalText && store.activeTitle == "Updated elsewhere")

        try FileManager.default.removeItem(at: activeURL)
        _ = await store.start()
        check(
            "an externally deleted active note selects a remaining note",
            store.activeID == other.id && store.source == "Another note" && selection.id == other.id)

        try FileManager.default.removeItem(at: repository.fileURL(for: other.id))
        _ = await store.start()
        check(
            "deleting the last note externally clears the editor and persisted selection",
            store.summaries.isEmpty && store.activeID == nil && store.source.isEmpty && selection.id == nil)
        let emptyEpoch = store.editorEpoch
        _ = await store.start()
        check("reopening an empty collection leaves the editor alone", store.editorEpoch == emptyEpoch)
    }

    private static func testDisabledConflictAndRecoveryRace() async throws {
        let root = temporaryRoot("disabled-recovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let external = Data("Recreated externally".utf8)
        let repo = try repository(
            in: root,
            beforeRecoveryPublication: { destination in
                // A writer outside NSFileCoordinator wins after our temporary file is ready.
                try external.write(to: destination, options: .withoutOverwriting)
            })
        let id = try repo.create(title: "Draft", source: "Initial").id
        let url = repo.fileURL(for: id)
        let store = NotesStore(repository: repo, loadSelection: { id })
        defer { store.stop() }
        guard await store.start(), store.activeID == id else {
            check("disabled recovery fixture opens", false)
            return
        }
        var lastFailure: NotesRepository.Failure?
        store.onIssue = { issue in
            if case .save(let failure) = issue { lastFailure = failure }
        }
        store.updateSource("Local draft")
        try FileManager.default.removeItem(at: url)
        let flushed = await store.flush()
        store.stop()
        let deleted = try require(store.saveConflict)
        let deletionIssue = try require(lastFailure)
        let retry = await store.retrySave()
        check("disable flush preserves the draft and quit veto", !flushed && !retry && store.isDirty)
        check("disable flush reports deletion", deleted.isExternallyDeleted && store.source == "Local draft")
        check(
            "disabled editor stays hidden", !store.shouldPresentConflict(deletionIssue, notesEnabled: false))
        check(
            "enabled conflict can be presented",
            store.shouldPresentConflict(deletionIssue, notesEnabled: true))

        lastFailure = nil
        let kept = await store.keepLocalDraft(confirming: deleted)
        let collision = try require(store.saveConflict)
        let collisionIssue = try require(lastFailure)
        check("recreation wins publication", try Data(contentsOf: url) == external)
        check("failed recovery retains draft", !kept && store.isDirty && store.source == "Local draft")
        check(
            "collision refreshes the conflict",
            collision.externalRevision == NotesRepository.revision(for: external)
                && collision.externalSource == "Recreated externally")
        check(
            "superseded deletion is not presented",
            !store.shouldPresentConflict(deletionIssue, notesEnabled: true))
        check(
            "disabled collision stays hidden",
            !store.shouldPresentConflict(collisionIssue, notesEnabled: false))
        check(
            "new conflict can be presented", store.shouldPresentConflict(collisionIssue, notesEnabled: true))
        let stale = await store.keepLocalDraft(confirming: deleted)
        check("old consent is invalid", !stale && store.isDirty)
        check("stale consent preserves external bytes", try Data(contentsOf: url) == external)
        let confirmed = await store.keepLocalDraft(confirming: collision)
        check("fresh consent resolves the conflict", confirmed && !store.isDirty && !store.hasConflict)
        check("fresh consent persists the local draft", try Data(contentsOf: url) == Data("Local draft".utf8))
        check(
            "resolved conflict stays hidden", !store.shouldPresentConflict(collisionIssue, notesEnabled: true)
        )
    }

    private static func testExternalConflictPreservesDraft() async throws {
        let root = temporaryRoot("external-conflict")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)
        let primaryID = try repository.create(title: "Primary").id
        let otherID = try repository.create(title: "Other").id
        let url = repository.fileURL(for: primaryID)
        let store = NotesStore(repository: repository, loadSelection: { primaryID })
        defer { store.stop() }

        let started = await store.start()
        guard started, store.activeID == primaryID else {
            check("conflict fixture opens the selected note", false)
            return
        }
        let saved = "Body: saved\n"
        store.updateSource(saved)
        let baseline = await store.flush()
        let original = try Data(contentsOf: url)
        guard baseline, !store.isDirty, original == Data(saved.utf8) else {
            check("conflict fixture saves the initial draft", false)
            return
        }

        // Neither file size nor modification time distinguishes this external edit.
        let attributes = try url.resourceValues(forKeys: [.contentModificationDateKey])
        let modified = try require(attributes.contentModificationDate)
        let draft = "Body: local draft\n"
        store.updateSource(draft)
        let external = Data("Body: other\n".utf8)
        try external.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)

        let flushed = await store.flush()
        let afterFlush = try Data(contentsOf: url)
        check("conflicting save refuses to replace external bytes", !flushed && afterFlush == external)
        check(
            "conflicting save keeps the local draft dirty",
            store.activeID == primaryID && store.isDirty && store.source == draft)
        check(
            "conflicting save records conflict metadata",
            store.saveConflict?.id == primaryID
                && store.saveConflict?.externalSource == "Body: other\n"
                && store.saveConflict?.isExternallyDeleted == false)

        let switched = await store.select(otherID)
        let afterSwitch = try Data(contentsOf: url)
        check(
            "switching notes cannot discard either version of an unresolved conflict",
            !switched && store.activeID == primaryID && store.isDirty && store.source == draft
                && afterSwitch == external)
        let renamedWhileConflict = await store.rename(primaryID, to: "Renamed")
        check("renaming is blocked while conflict is unresolved", renamedWhileConflict == nil)
        let trashedWhileConflict = await store.trash(store.trashTarget(for: otherID))
        check("trashing is blocked while conflict is unresolved", !trashedWhileConflict)
        let createdWhileConflict = await store.create(source: "new")
        check("creating is blocked while conflict is unresolved", !createdWhileConflict)

        let secondRoot = temporaryRoot("external-conflict-relocate")
        defer { try? FileManager.default.removeItem(at: secondRoot) }
        let secondRepo = try Self.repository(in: secondRoot)
        await store.relocate(to: secondRepo)
        check("relocating is blocked while conflict is unresolved", store.notesDirectory == repository.notesDirectory)

        // Continued typing while conflicted must not auto-overwrite the external file.
        let editedDraft = "Body: typed later\n"
        store.updateSource(editedDraft)
        try await Task.sleep(for: .milliseconds(380))
        let afterTyping = try Data(contentsOf: url)
        check(
            "typing during an unresolved conflict never auto-overwrites disk",
            store.isDirty && store.hasConflict && afterTyping == external)

        // A third external change before explicit Keep My Draft must re-surface instead of overwriting silently.
        let thirdExternal = Data("Body: third\n".utf8)
        try thirdExternal.write(to: url, options: .atomic)
        let staleKeep = await store.keepLocalDraft()
        let afterStaleKeep = try Data(contentsOf: url)
        check(
            "Keep My Draft refuses to overwrite an unseen third external edit",
            !staleKeep && afterStaleKeep == thirdExternal
                && store.saveConflict?.externalSource == "Body: third\n" && store.isDirty)

        // Once the user confirms against the latest conflict snapshot, Keep My Draft persists and updates baseline.
        let kept = await store.keepLocalDraft()
        let afterKeep = try Data(contentsOf: url)
        for _ in 0..<100 where store.notesDirectory != secondRepo.notesDirectory {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(
            "Keep My Draft resolves conflict, persists draft, and relocates pending folder",
            kept && !store.hasConflict && !store.isDirty
                && afterKeep == Data(editedDraft.utf8)
                && store.notesDirectory == secondRepo.notesDirectory)

        // Reload Disk Version path.
        let reloadStore = NotesStore(repository: repository, loadSelection: { primaryID })
        defer { reloadStore.stop() }
        _ = await reloadStore.start()
        let beforeReloadEpoch = reloadStore.editorEpoch
        reloadStore.updateSource("Body: discard me\n")
        try Data("Body: disk wins\n".utf8).write(to: url, options: .atomic)
        let reloadConflictFlush = await reloadStore.flush()
        check("conflict triggers before reload recovery", !reloadConflictFlush && reloadStore.hasConflict)
        let clicked = try require(reloadStore.reloadRequest)
        let queued = Task { await reloadStore.reloadExternalVersion(clicked) }
        reloadStore.updateSource("Typed before the queued task starts")
        let applied = await queued.value
        check(
            "an edit between the click and scheduled reload invalidates consent",
            !applied && reloadStore.isDirty && reloadStore.hasConflict
                && reloadStore.source == "Typed before the queued task starts"
                && reloadStore.editorEpoch == beforeReloadEpoch)
        let next = try require(reloadStore.reloadRequest)
        let staleReload = await reloadStore.reloadExternalVersion(next) {
            // Simulate a keystroke after the disk read, just before applying the result.
            reloadStore.updateSource("Newer draft during reload")
            return true
        }
        check(
            "discarding a draft cannot also discard edits made while the disk version loads",
            !staleReload && reloadStore.hasConflict && reloadStore.isDirty
                && reloadStore.source == "Newer draft during reload"
                && reloadStore.editorEpoch == beforeReloadEpoch)
        let reloaded = await reloadStore.reloadExternalVersion(try require(reloadStore.reloadRequest))
        check(
            "Reload Disk Version resolves conflict, loads external bytes, and resets dirty state",
            reloaded && !reloadStore.hasConflict && !reloadStore.isDirty
                && reloadStore.source == "Body: disk wins\n"
                && reloadStore.editorEpoch == beforeReloadEpoch + 1)
    }

    private static func testRecoveryOwnership() async throws {
        let root = temporaryRoot("recovery-ownership")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root)
        let a = try repo.create(title: "First", source: "caf\u{e9}").id
        let b = try repo.create(title: "Second", source: "unchanged").id
        let url = repo.fileURL(for: a)
        let store = NotesStore(repository: repo, loadSelection: { a })
        defer { store.stop() }
        _ = await store.start()
        let decomposed = "cafe\u{301}"
        store.updateSource(decomposed)
        check("canonical equivalence does not suppress a different source encoding", store.isDirty)
        _ = await store.flush()
        check("source bytes survive save", try Data(contentsOf: url) == Data(decomposed.utf8))
        try Data("caf\u{e9}".utf8).write(to: url, options: .atomic)
        _ = await store.reload()
        check("clean reload installs the exact bytes", store.source.utf8.elementsEqual("caf\u{e9}".utf8))

        store.updateSource("uncommitted")
        try Data("X".utf8).write(to: url, options: .atomic)
        _ = await store.flush()
        guard let confirmed = store.saveConflict else {
            check("external X produced a conflict", false)
            return
        }
        try Data("Y".utf8).write(to: url, options: .atomic)
        let first = Task { await store.keepLocalDraft(confirming: confirmed) }
        let second = Task { await store.keepLocalDraft(confirming: confirmed) }
        let results = await (first.value, second.value)
        let external = try repo.load(a).source
        check("a double confirmation of X cannot overwrite Y", !results.0 && !results.1 && external == "Y")
        try FileManager.default.removeItem(at: url)
        let loaded = await store.reloadExternalVersion(try require(store.reloadRequest))
        check(
            "Load Disk Version is not consent to discard after a deletion",
            !loaded && store.activeID == a && store.isDirty && store.source == "uncommitted"
                && store.saveConflict?.isExternallyDeleted == true)
        _ = await store.keepLocalDraft()

        store.updateSource("save before rename")
        let rename = Task { await store.rename(b, to: "Cancelled") }
        store.onWriteSnapshot = { rename.cancel() }
        let renamed = await rename.value
        store.onWriteSnapshot = nil
        check("cancelled rename stops after flush", renamed == nil && FileManager.default.fileExists(
            atPath: repo.fileURL(for: b).path))
        store.updateSource("save before trash")
        let target = store.trashTarget(for: b)
        let trash = Task { await store.trash(target) }
        store.onWriteSnapshot = { trash.cancel() }
        let removed = await trash.value
        store.onWriteSnapshot = nil
        check("cancelled trash stops after flush", !removed && FileManager.default.fileExists(
            atPath: repo.fileURL(for: b).path))
    }

    private static func testSwitchAndPostSaveRefresh() async throws {
        let root = temporaryRoot("switch-during-load")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root)
        let a = try repo.create(title: "First", source: "Original").id
        let b = try repo.create(title: "Second", source: "Untouched").id
        let store = NotesStore(repository: repo, refreshAfterSave: { _ in nil }, loadSelection: { a })
        defer { store.stop() }
        _ = await store.start()
        let epoch = store.editorEpoch
        var checks = 0
        let switched = await store.select(b) {
            checks += 1
            // The second check is after the read and before the editor is replaced.
            if checks == 2 { store.updateSource("Typed during switch") }
            return true
        }
        check(
            "a late selection cannot replace newer typing",
            !switched && store.activeID == a && store.editorEpoch == epoch
                && store.isDirty && store.source == "Typed during switch")
        let saved = await store.flush()
        let firstSave = try repo.load(a).source
        check(
            "a failed folder refresh after a committed write does not veto saving",
            saved && !store.isDirty && !store.hasConflict && firstSave == "Typed during switch")
        store.updateSource("Next revision")
        let retried = await store.select(b)
        let secondSave = try repo.load(a).source
        check(
            "a second write uses the committed revision even without a folder refresh",
            retried && !store.hasConflict && secondSave == "Next revision"
                && store.activeID == b && store.source == "Untouched")
    }

    private static func testRetryCommittedCreation() async throws {
        let root = temporaryRoot("retry-committed-creation")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root)
        let first = try repo.create(title: "First", source: "Initial").id
        let store = NotesStore(repository: repo, loadSelection: { first })
        defer { store.stop() }
        _ = await store.start()
        store.beforeCreationPublication = { [weak store] in store?.updateSource("Late edit") }
        let switched = await store.create(source: "New draft")
        store.beforeCreationPublication = nil
        check("a late edit stays in the original editor", !switched && store.activeID == first && store.isDirty)
        let retried = await store.create(source: "New draft")
        check("retry selects the committed file", retried && store.source == "New draft")
        check("retry never creates a duplicate", try repo.list().count == 2)
        check("retry saves the original draft", try repo.load(first).source == "Late edit")
    }

    private static func testStoreRefreshPreservesDrafts() async throws {
        let root = temporaryRoot("refresh-draft")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)
        let store = NotesStore(repository: repository)
        defer { store.stop() }
        _ = await store.create()
        let activeID = try require(store.activeID)
        let epoch = store.editorEpoch

        store.updateSource("Unsaved draft")
        store.stop()
        let reopened = await store.start()
        check(
            "refreshing the collection preserves an unsaved draft and its history",
            reopened && store.source == "Unsaved draft" && store.isDirty && store.editorEpoch == epoch)
        let flushed = await store.flush()
        let savedSource = try repository.load(activeID).source
        check(
            "the preserved draft still saves to its original note",
            flushed && savedSource == "Unsaved draft")

        store.updateSource("Draft being saved")
        async let save = store.flush()
        async let refresh = store.start()
        let completed = await [save, refresh]
        check(
            "reopening during a save preserves the saved draft and editor history",
            completed.allSatisfy { $0 } && !store.isDirty
                && store.source == "Draft being saved" && store.editorEpoch == epoch)
        check(
            "reopening during a save leaves the file consistent with the editor",
            try repository.load(activeID).source == store.source)
    }

    private static func testStoreRefreshRecoversFromFailures() async throws {
        let root = temporaryRoot("refresh-recovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)
        let store = NotesStore(repository: repository)
        defer { store.stop() }
        _ = await store.create()
        let activeID = try require(store.activeID)
        let activeURL = repository.fileURL(for: activeID)
        store.updateSource("Saved draft")
        _ = await store.flush()
        let epoch = store.editorEpoch
        var loadFailures = 0
        store.onIssue = { issue in
            if case .load = issue { loadFailures += 1 }
        }

        try Data([0xFF]).write(to: activeURL, options: .atomic)
        let unreadable = await store.start()
        check(
            "an unreadable external edit reports a load failure and retains the previous contents",
            unreadable && loadFailures == 1 && store.source == "Saved draft" && store.editorEpoch == epoch)
        try "Repaired externally".write(to: activeURL, atomically: true, encoding: .utf8)
        let repaired = await store.start()
        check("reopening retries a failed external reload", repaired && store.source == "Repaired externally")

        try "Cancelled external edit".write(to: activeURL, atomically: true, encoding: .utf8)
        let repairedEpoch = store.editorEpoch
        let cancelledRefresh = Task { await store.start() }
        cancelledRefresh.cancel()
        let cancelled = await cancelledRefresh.value
        check(
            "a cancelled refresh leaves the current note and its history intact",
            !cancelled && store.source == "Repaired externally" && store.editorEpoch == repairedEpoch)

        store.updateSource("Draft after a failed save")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: repository.notesDirectory.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: repository.notesDirectory.path)
        }
        let failedSave = await store.flush()
        let failedEpoch = store.editorEpoch
        let reopened = await store.start()
        check(
            "reopening preserves a draft whose save failed",
            !failedSave && reopened && store.isDirty
                && store.source == "Draft after a failed save" && store.editorEpoch == failedEpoch)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: repository.notesDirectory.path)
        let unlisted = await store.start()
        check(
            "an unreadable folder still reopens on the retained draft",
            unlisted && store.isDirty && store.source == "Draft after a failed save")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: repository.notesDirectory.path)
        let retried = await store.retrySave()
        let diskAfterRetry = try repository.load(activeID).source
        check(
            "retrySave after storage recovery refuses to overwrite the un-reloaded external edit",
            !retried && store.hasConflict && diskAfterRetry == "Cancelled external edit")
        let kept = await store.keepLocalDraft()
        let retriedSource = try repository.load(activeID).source
        check(
            "the retained draft can still be saved explicitly after reopening",
            kept && retriedSource == "Draft after a failed save")
    }

    private static func testCollectionMutationsFlushTheDraft() async throws {
        let root = temporaryRoot("mutation-flush")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)
        let store = NotesStore(repository: repository)

        _ = await store.create()
        let renameTarget = try require(store.activeID)
        _ = await store.create()
        let trashTarget = try require(store.activeID)
        _ = await store.create()
        let activeID = try require(store.activeID)
        let activeURL = repository.fileURL(for: activeID)

        store.updateSource("draft before rename")
        let renamed = await store.rename(renameTarget, to: "Renamed")
        check("renaming another note succeeds", renamed?.rawValue == "Renamed.md")
        check(
            "renaming another note writes the active draft first",
            try String(contentsOf: activeURL, encoding: .utf8) == "draft before rename")

        store.updateSource("draft before trash")
        let trashed = await store.trash(store.trashTarget(for: trashTarget))
        check("trashing another note succeeds", trashed)
        check(
            "trashing another note writes the active draft first",
            try String(contentsOf: activeURL, encoding: .utf8) == "draft before trash")
        check("the active note survives another note's deletion", store.activeID == activeID)

        store.updateSource("draft before self-rename")
        let selfRenamed = await store.rename(activeID, to: "Self")
        let selfRenamedID = try require(selfRenamed)
        check("renaming the active note re-points identity", store.activeID == selfRenamedID)
        check(
            "renaming the active note carries its draft into the new file",
            try String(contentsOf: repository.fileURL(for: selfRenamedID), encoding: .utf8)
                == "draft before self-rename")
        store.stop()
    }

    private static func testStoreRecoversFromFailures() async throws {
        let root = temporaryRoot("recovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)
        try FileManager.default.createDirectory(
            at: repository.notesDirectory, withIntermediateDirectories: true)
        let unreadable = repository.fileURL(for: NoteID(rawValue: "Unreadable.md"))
        try Data([0xFF]).write(to: unreadable, options: .atomic)

        let failingStore = NotesStore(repository: repository)
        let firstStart = await failingStore.start()
        check("a store whose first load fails does not report itself loaded", !firstStart)
        try Data("repaired".utf8).write(to: unreadable, options: .atomic)
        let secondStart = await failingStore.start()
        check(
            "a failed start can be retried in the same session",
            secondStart && failingStore.source == "repaired")
        failingStore.stop()

        let store = NotesStore(repository: repository)
        _ = await store.start()
        let activeID = try require(store.activeID)
        let activeURL = repository.fileURL(for: activeID)

        store.updateSource("concurrent draft")
        async let firstFlush = store.flush()
        async let secondFlush = store.flush()
        let flushed = await [firstFlush, secondFlush]
        check("overlapping flushes agree on one save", flushed.allSatisfy { $0 })
        check("overlapping flushes leave no unsaved draft", !store.isDirty)
        check(
            "overlapping flushes write the draft once",
            try String(contentsOf: activeURL, encoding: .utf8) == "concurrent draft")

        store.updateSource("first edit")
        async let slowFlush = store.flush()
        store.updateSource("edit during the write")
        _ = await slowFlush
        _ = await store.flush()
        check(
            "an edit that lands during a write is not lost",
            try String(contentsOf: activeURL, encoding: .utf8) == "edit during the write")
        store.stop()
    }

    private static func testTrashConfirmationOwnership() async throws {
        let root = temporaryRoot("trash-confirmation")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try repository(in: root.appendingPathComponent("A"))
        let second = try repository(in: root.appendingPathComponent("B"))
        let a = try first.create(title: "Plan", source: "first folder").id
        let b = try second.create(title: "Plan", source: "second folder").id
        let store = NotesStore(repository: first)
        defer { store.stop() }
        _ = await store.start()
        let pending = store.trashTarget(for: a)
        await store.relocate(to: second)
        check("the other folder contains the same filename", a == b && store.activeID == b)
        let crossed = await store.trash(pending)
        check("confirmation cannot cross folders", !crossed)
        check("the first note survives", try first.load(a).source == "first folder")
        check("the second note survives", try second.load(b).source == "second folder")
        await store.relocate(to: first)
        let reused = await store.trash(pending)
        check("returning to the original folder cannot revive an old confirmation", !reused)
        let confirmed = await store.trash(store.trashTarget(for: a))
        check("a fresh confirmation removes only the intended note", confirmed)
        check("the other folder is untouched", try second.load(b).source == "second folder")
    }

    private static func testStoreRelocates() async throws {
        let root = temporaryRoot("relocation")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try repository(in: root, support: root.appendingPathComponent("first"))
        let second = try repository(in: root, support: root.appendingPathComponent("second"))
        let fm = FileManager.default
        try fm.createDirectory(at: first.notesDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: second.notesDirectory, withIntermediateDirectories: true)
        let firstURL = first.fileURL(for: NoteID(rawValue: "Plan.md"))
        try Data("plan".utf8).write(to: firstURL, options: .atomic)
        let unreadable = second.fileURL(for: NoteID(rawValue: "Broken.md"))
        try Data([0xFF]).write(to: unreadable, options: .atomic)

        let store = NotesStore(repository: first)
        _ = await store.start()
        store.updateSource("unsaved plan")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: first.notesDirectory.path)
        await store.relocate(to: second)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: first.notesDirectory.path)
        check(
            "a draft the old folder can't take keeps the store there",
            store.notesDirectory == first.notesDirectory && store.source == "unsaved plan")

        _ = await store.retrySave()
        for _ in 0..<100 where store.notesDirectory != second.notesDirectory {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(
            "the draft is saved where it was, then the move goes ahead",
            try String(contentsOf: firstURL, encoding: .utf8) == "unsaved plan"
                && store.notesDirectory == second.notesDirectory)
        check("a folder that fails to load leaves no old note open", store.activeID == nil)
        store.stop()
    }

    private static func testFlushDuringActiveRename() async throws {
        let root = temporaryRoot("active-rename")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root)
        let oldID = try repo.create(title: "Before", source: "Initial").id
        let newID = NoteID(rawValue: "After.md")
        let selection = SelectionBox()
        let store = NotesStore(
            repository: repo, loadSelection: { oldID }, saveSelection: { selection.id = $0 })
        defer { store.stop() }
        guard await store.start(), store.activeID == oldID else {
            check("rename fixture opens the original note", false)
            return
        }
        let epoch = store.editorEpoch
        var moved = false
        var release = false
        var waiting = false
        var writes: [NoteID] = []
        store.beforeRenamePublication = {
            moved = true
            let released = await waitUntil(timeout: .seconds(10)) { release }
            check("rename fixture releases the moved note", released)
        }
        store.onSaveWait = { waiting = true }
        store.onWriteSnapshot = { [weak store] in
            if let id = store?.activeID { writes.append(id) }
        }
        let rename = Task { await store.rename(oldID, to: "After") }
        guard await waitUntil({ moved }) else {
            release = true
            _ = await rename.value
            check("rename reaches the publication barrier", false)
            return
        }
        let oldURL = repo.fileURL(for: oldID)
        let newURL = repo.fileURL(for: newID)
        check("rename moved the original file", !FileManager.default.fileExists(atPath: oldURL.path))
        check("destination starts with the old bytes", try Data(contentsOf: newURL) == Data("Initial".utf8))
        store.updateSource("Edited after the move")
        let flush = Task { await store.flush() }
        let blocked = await waitUntil { waiting || !writes.isEmpty }
        check("flush waits for publication", blocked && waiting && writes.isEmpty && store.isDirty)
        let latest = "Latest draft · café"
        store.updateSource(latest)
        rename.cancel()
        release = true
        let renamed = await rename.value
        let saved = await flush.value
        check("committed rename survives cancellation", renamed == newID && store.activeID == newID)
        check(
            "selection follows the move without replacing the editor",
            selection.id == newID && store.editorEpoch == epoch)
        check("only the final identity was written", saved && writes == [newID])
        check("old path stays absent", !FileManager.default.fileExists(atPath: oldURL.path))
        check("renamed file contains the latest draft", try Data(contentsOf: newURL) == Data(latest.utf8))
        check(
            "draft is clean with no stranded conflict",
            !store.hasConflict && !store.isDirty && store.source == latest)
        let canQuit = await store.retrySave()
        check("quit retry is no longer vetoed", canQuit)
    }

    private static func testSelectionDuringInactiveRename() async throws {
        let root = temporaryRoot("inactive-rename")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root)
        let a = try repo.create(title: "A", source: "Active").id
        let b = try repo.create(title: "B", source: "Original B").id
        let c = NoteID(rawValue: "C.md")
        let store = NotesStore(repository: repo, loadSelection: { a })
        defer { store.stop() }
        guard await store.start(), store.activeID == a else {
            check("inactive rename fixture opens A", false)
            return
        }

        // Hold a successful B read until after B has been renamed. The editor stamp for A
        // will not change, so the read must be rejected by the rename itself.
        var read = false
        var releaseRead = false
        store.beforeSelectionPublication = {
            read = true
            let released = await waitUntil(timeout: .seconds(10)) { releaseRead }
            check("release B read", released)
        }
        let selection = Task { await store.select(b) }
        guard await waitUntil({ read }) else {
            releaseRead = true
            _ = await selection.value
            check("B read reaches the barrier", false)
            return
        }
        store.beforeSelectionPublication = nil
        var moved = false
        var releaseMove = false
        store.beforeRenamePublication = {
            moved = true
            let released = await waitUntil(timeout: .seconds(10)) { releaseMove }
            check("release B move", released)
        }
        let rename = Task { await store.rename(b, to: "C") }
        let atMove = await waitUntil { moved }
        check("inactive rename reaches publication", atMove)
        let duringMove = await store.select(b)
        check("cannot select B while it moves", !duringMove && store.activeID == a)
        var waiting = false
        store.onSaveWait = { waiting = true }
        let flush = Task { await store.flush() }
        let writerHeld = await waitUntil { waiting }
        check("inactive rename holds the writer through publication", writerHeld)
        releaseMove = true
        let renamed = await rename.value
        let drained = await flush.value
        check("flush resumes after publication", drained)
        releaseRead = true
        let stale = await selection.value
        check("late B read cannot replace A", renamed == c && !stale && store.activeID == a)
        check("A stays unchanged", store.source == "Active" && !store.hasConflict)
        let movedBytes = try Data(contentsOf: repo.fileURL(for: c))
        check("move preserves B's bytes", movedBytes == Data("Original B".utf8))

        let selected = await store.select(c)
        guard selected, store.activeID == c else {
            check("new identity is selectable", false)
            return
        }
        store.updateSource("Latest C · café")
        let saved = await store.flush()
        let canQuit = await store.retrySave()
        check("save and quit succeed", saved && canQuit && !store.hasConflict && !store.isDirty)
        let bytes = try Data(contentsOf: repo.fileURL(for: c))
        check("draft persists at C", bytes == Data("Latest C · café".utf8))
        check("B stays absent", !FileManager.default.fileExists(atPath: repo.fileURL(for: b).path))
    }

    private static func testRenameWaitsForTrashPublication() async throws {
        let root = temporaryRoot("trash-rename")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root)
        let a = try repo.create(title: "A", source: "Active A").id
        let b = try repo.create(title: "B", source: "Original B").id
        let c = NoteID(rawValue: "C.md")
        let store = NotesStore(repository: repo, loadSelection: { a })
        defer { store.stop() }
        guard await store.start(), store.activeID == a else {
            check("trash-rename fixture opens A", false)
            return
        }

        var trashReady = false
        var releaseTrash = false
        store.beforeTrashPublication = {
            trashReady = true
            let released = await waitUntil(timeout: .seconds(10)) { releaseTrash }
            check("release trash publication", released)
        }
        let target = store.trashTarget(for: a)
        let trashTask = Task { await store.trash(target) }
        guard await waitUntil({ trashReady }) else {
            releaseTrash = true
            _ = await trashTask.value
            check("trash reaches publication barrier", false)
            return
        }

        var renameWaited = false
        store.onSaveWait = { renameWaited = true }
        let renameTask = Task { await store.rename(b, to: "C") }
        let blocked = await waitUntil { renameWaited }
        check("inactive rename waits on trash writer ownership", blocked)
        releaseTrash = true
        let trashed = await trashTask.value
        let earlyRename = await renameTask.value
        check(
            "trash promotes B cleanly and rejects pre-trash rename",
            trashed && earlyRename == nil && store.activeID == b && !store.hasConflict)
        check(
            "B bytes remain intact and A is absent",
            (try? Data(contentsOf: repo.fileURL(for: b))) == Data("Original B".utf8)
                && !FileManager.default.fileExists(atPath: repo.fileURL(for: c).path))

        store.updateSource("Edited B")
        let saved = await store.flush()
        let canQuit = await store.retrySave()
        check("editing promoted B and quitting succeed", saved && canQuit && !store.isDirty)
        let finalRename = await store.rename(b, to: "C")
        check("post-trash rename of B to C succeeds", finalRename == c && store.activeID == c)
    }

    private static func testDailyNoteRejectedAfterInactiveRename() async throws {
        let root = temporaryRoot("daily-rename")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root)
        let a = try repo.create(title: "A", source: "Active A").id
        let store = NotesStore(repository: repo, loadSelection: { a })
        defer { store.stop() }
        guard await store.start(), store.activeID == a else {
            check("daily-rename fixture opens A", false)
            return
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let today = Date()
        let dailyTitle = formatter.string(from: today)
        let dailyID = try repo.create(title: dailyTitle, source: "Daily body").id

        var dailyReady = false
        var releaseDaily = false
        store.beforeDailyNotePublication = {
            dailyReady = true
            let released = await waitUntil(timeout: .seconds(10)) { releaseDaily }
            check("release daily note publication", released)
        }
        let dailyTask = Task { await store.openOrCreateDailyNote(on: today) }
        guard await waitUntil({ dailyReady }) else {
            releaseDaily = true
            _ = await dailyTask.value
            check("daily note reaches publication barrier", false)
            return
        }

        let renamed = await store.rename(dailyID, to: "RenamedDaily")
        check("inactive daily rename succeeds", renamed == NoteID(rawValue: "RenamedDaily.md"))
        releaseDaily = true
        let openedStale = await dailyTask.value
        check(
            "stale daily read cannot install obsolete identity",
            !openedStale && store.activeID == a && !store.hasConflict)
        check(
            "summaries keep RenamedDaily instead of old daily ID",
            store.summaries.contains { $0.id == NoteID(rawValue: "RenamedDaily.md") }
                && !store.summaries.contains { $0.id == dailyID })
    }

    private static func testBatch73Reliability() async throws {
        // 1. Coordinated in-flight pause: type B while A is paused in write -> B is persisted.
        let root = temporaryRoot("batch73")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root)
        let noteID = try repo.create(title: "Race", source: "base").id
        let otherID = try repo.create(title: "Other", source: "other").id
        let noteURL = repo.fileURL(for: noteID)
        let attachment = try repo.saveImageAttachment(data: Data([0x01, 0x02, 0x03]), originalName: "keep.png")

        let store = NotesStore(repository: repo, loadSelection: { noteID })
        defer { store.stop() }
        _ = await store.start()

        let release = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let coordinator = NSFileCoordinator(filePresenter: nil)
                var coordError: NSError?
                coordinator.coordinate(writingItemAt: noteURL, options: .forReplacing, error: &coordError) { _ in
                    continuation.resume()
                    release.wait()
                }
            }
        }
        store.updateSource("edit A")
        var capturedA = false
        store.onWriteSnapshot = { capturedA = true }
        let flushTask = Task { await store.flush() }
        let inFlight = await waitUntil { capturedA }
        store.onWriteSnapshot = nil
        check("A snapshot captured before editing B", inFlight)
        store.updateSource("edit B")
        let dirtyWhileSaving = store.isDirty
        release.signal()
        let flushResult = await flushTask.value
        let afterEditB = try repo.load(noteID).source
        check(
            "typing B while A is blocked in save keeps B dirty and persists B",
            dirtyWhileSaving && flushResult && !store.isDirty && store.source == "edit B"
                && afterEditB == "edit B")

        // 2. Coordinated external change while A is blocked in write refuses overwrite and keeps B.
        let release2 = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let coordinator = NSFileCoordinator(filePresenter: nil)
                var coordError: NSError?
                coordinator.coordinate(writingItemAt: noteURL, options: .forReplacing, error: &coordError) { url in
                    continuation.resume()
                    release2.wait()
                    try? Data("external during save".utf8).write(to: url, options: .atomic)
                }
            }
        }
        store.updateSource("local A2")
        var capturedA2 = false
        store.onWriteSnapshot = { capturedA2 = true }
        let conflictFlush = Task { await store.flush() }
        let conflictInFlight = await waitUntil { capturedA2 }
        store.onWriteSnapshot = nil
        check("A2 snapshot captured before editing B2", conflictInFlight)
        store.updateSource("local B2")
        release2.signal()
        let conflictResult = await conflictFlush.value
        let diskAfterInFlightConflict = try repo.load(noteID).source
        check(
            "external modification during in-flight write preserves both disk and latest draft B2",
            !conflictResult && store.hasConflict && store.isDirty && store.source == "local B2"
                && diskAfterInFlightConflict == "external during save")
        let keptB2 = await store.keepLocalDraft()
        let diskAfterKeepB2 = try repo.load(noteID).source
        check(
            "explicit Keep My Draft writes latest draft B2 after in-flight conflict",
            keptB2 && diskAfterKeepB2 == "local B2")

        // 3. External deletion while locally dirty is treated as a conflict.
        store.updateSource("draft after delete")
        try FileManager.default.removeItem(at: noteURL)
        let deletedFlush = await store.flush()
        check(
            "external deletion while dirty refuses silent recreation",
            !deletedFlush && !FileManager.default.fileExists(atPath: noteURL.path)
                && store.saveConflict?.isExternallyDeleted == true && store.isDirty)
        let recreatedDeleted = await store.keepLocalDraft()
        let diskAfterRecreate = try repo.load(noteID).source
        check(
            "Keep My Draft recreates an externally deleted note",
            recreatedDeleted && diskAfterRecreate == "draft after delete" && !store.hasConflict)

        // 4. Unreadable external bytes while dirty preserve raw bytes; reload reports unreadable without dropping draft.
        var loadIssues = 0
        store.onIssue = { issue in if case .load(.unreadable) = issue { loadIssues += 1 } }
        store.updateSource("draft over corrupt")
        let corrupt = Data([0xFF, 0xFE])
        try corrupt.write(to: noteURL, options: .atomic)
        let corruptFlush = await store.flush()
        let diskAfterCorruptFlush = try Data(contentsOf: noteURL)
        check(
            "non-UTF-8 external edit triggers conflict without replacing raw bytes",
            !corruptFlush && diskAfterCorruptFlush == corrupt
                && store.hasConflict && store.saveConflict?.externalSource == nil)
        let corruptReload = await store.reloadExternalVersion(try require(store.reloadRequest))
        check(
            "reloadExternalVersion refuses unreadable external file and preserves draft and conflict",
            !corruptReload && loadIssues == 1
                && store.source == "draft over corrupt" && store.hasConflict && store.isDirty)
        let corruptKeep = await store.keepLocalDraft()
        let diskAfterCorruptKeep = try repo.load(noteID).source
        check(
            "Keep My Draft resolves conflict over unreadable external bytes",
            corruptKeep && diskAfterCorruptKeep == "draft over corrupt")

        // 5. Write failure vetoes switch/rename/trash/relocate/create; retry succeeds.
        store.updateSource("failed draft")
        let fm = FileManager.default
        let secondRoot = temporaryRoot("batch73-reloc")
        defer { try? fm.removeItem(at: secondRoot) }
        let secondRepo = try repository(in: secondRoot)
        let needle = try secondRepo.create(title: "SecondNeedle", source: "needle in second folder")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: repo.notesDirectory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.notesDirectory.path) }
        let failedFlush = await store.flush()
        let failedSelect = await store.select(otherID)
        let failedRename = await store.rename(noteID, to: "Blocked")
        let failedTrash = await store.trash(store.trashTarget(for: otherID))
        let failedCreate = await store.create(source: "blocked")
        check("write failure blocks flush", !failedFlush)
        check("write failure blocks select", !failedSelect)
        check("write failure blocks rename", failedRename == nil)
        check("write failure blocks trash", !failedTrash)
        check("write failure blocks create", !failedCreate)
        await store.relocate(to: secondRepo)
        check("write failure blocks relocate", store.notesDirectory == repo.notesDirectory)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.notesDirectory.path)
        _ = await store.retrySave()
        let ready = await waitUntil {
            store.notesDirectory == secondRepo.notesDirectory && store.summaries.contains { $0.id == needle.id }
        }
        check(
            "retry after storage recovery persists draft and completes pending relocation",
            (try repo.load(noteID).source) == "failed draft" && ready)

        // 6. Search generation & repository change isolation.
        var relocatedDuringSearch = false
        store.beforeSearchPublication = { [weak store] in
            guard let store else { return }
            store.beforeSearchPublication = nil
            // Relocation cancels the search task, not the independent caller changing folders.
            await Task { @MainActor in await store.relocate(to: repo) }.value
            relocatedDuringSearch = true
        }
        store.updateSearchQuery("needle")
        let switchedDuringSearch = await waitUntil { relocatedDuringSearch }
        check("old folder worker finished before relocation", switchedDuringSearch)
        check(
            "relocation loaded both search candidates",
            store.notesDirectory == repo.notesDirectory
                && store.summaries.contains { $0.id == noteID }
                && store.summaries.contains { $0.id == otherID })
        check(
            "search superseded by relocate publishes nothing from the old folder",
            store.searchResults.isEmpty && !store.isSearching)

        var replacedDuringSearch = false
        store.beforeSearchPublication = { [weak store] in
            store?.beforeSearchPublication = nil
            replacedDuringSearch = true
            store?.updateSearchQuery("other")
        }
        store.updateSearchQuery("draft")
        let completed = await waitUntil { replacedDuringSearch && !store.isSearching }
        check("A returned from its worker before B replaced it", completed)
        check(
            "superseded search A cannot overwrite search B results",
            store.searchResults.contains { $0.id == otherID }
                && !store.searchResults.contains { $0.id == noteID })
        store.cancelSearch()

        // 7. 100 edit/switch/reopen transitions preserve exact reopened contents and attachments.
        var expected: [NoteID: String] = [
            noteID: "failed draft",
            otherID: "other"
        ]
        let thirdID = try repo.create(title: "Third", source: "third").id
        expected[thirdID] = "third"
        let ids = [noteID, otherID, thirdID]
        _ = await store.start()
        var allExact = true
        for step in 0..<100 {
            let target = ids[step % ids.count]
            let content = "Step \(step) · café · \(target.rawValue)\n"
            if !(await store.select(target)) { allExact = false; break }
            store.updateSource(content)
            expected[target] = content
            let flushedStep = await store.flush()
            let reopened = try repo.load(target)
            let disk = try Data(contentsOf: repo.fileURL(for: target))
            if !flushedStep || !reopened.source.utf8.elementsEqual(content.utf8) || disk != Data(content.utf8) {
                allExact = false
                break
            }
        }
        if !(await store.flush()) { allExact = false }
        for (id, text) in expected where (try repo.load(id).source) != text {
            allExact = false
            break
        }
        check(
            "100 edit/switch/reopen transitions preserve exact reopened contents",
            allExact)
        check(
            "attachments remain intact across 100 transitions",
            (try Data(contentsOf: attachment.url)) == Data([0x01, 0x02, 0x03]))
    }

    private static func testDailyNoteCreationAndReuse() async throws {
        let root = temporaryRoot("daily-note")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(in: root, support: root.appendingPathComponent("support"))
        try FileManager.default.createDirectory(at: repo.notesDirectory, withIntermediateDirectories: true)

        let store = NotesStore(repository: repo)
        _ = await store.start()
        defer { store.stop() }

        let fixedDate = Date(timeIntervalSince1970: 1_785_000_000)
        let firstOpened = await store.openOrCreateDailyNote(on: fixedDate)
        check("openOrCreateDailyNote creates daily note", firstOpened && store.activeID != nil)
        let createdID = store.activeID

        store.updateSource("# Daily Note Entry")
        _ = await store.flush()

        let countBefore = store.summaries.count
        let reopened = await store.openOrCreateDailyNote(on: fixedDate)
        check("openOrCreateDailyNote reuses existing daily note", reopened && store.activeID == createdID)
        check("openOrCreateDailyNote does not create duplicate", store.summaries.count == countBefore)
    }

    private static func testImageAttachments() throws {
        let root = temporaryRoot("image-attachments")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try repository(in: root)

        let sampleData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let (relativePath, fileURL) = try repository.saveImageAttachment(data: sampleData, originalName: "screenshot.png")

        check("image attachment relative path starts with assets/", relativePath.hasPrefix("assets/image-"))
        check("image attachment ends with .png", relativePath.hasSuffix(".png"))
        check("image file exists on disk", FileManager.default.fileExists(atPath: fileURL.path))

        let savedBytes = try Data(contentsOf: fileURL)
        check("saved image bytes match original data", savedBytes == sampleData)

        let markdown = "Note with image:\n![\(relativePath)](\(relativePath))"
        let parsed = NoteMarkdownParser.parse(markdown)
        let inlines = parsed.lines.count > 1 ? parsed.inlines(of: parsed.lines[1]) : []
        check("inline image parsed from note markdown", inlines.contains(where: {
            if case .image(let dest, _) = $0.kind {
                return dest == relativePath
            }
            return false
        }))
    }

    private static func testMarkdownParser() {
        let tiled = ["a\nb\n", "a\r\nb", "\n\n", "x", "a\u{2029}b\rc"]
        check("an empty source is one empty line", NoteMarkdownParser.parse("").lines.map(\.kind) == [.blank])
        for source in tiled {
            let lines = NoteMarkdownParser.parse(source).lines
            let string = source as NSString
            var location = 0
            var agrees = true
            for line in lines {
                agrees = agrees && line.range == string.lineRange(for: NSRange(location: location, length: 0))
                location = NSMaxRange(line.range)
            }
            check("lines tile \(source.debugDescription) like NSString", agrees && location == string.length)
        }
        check(
            "a final terminator makes the empty row a real line",
            NoteMarkdownParser.parse("a\n").lines.map(\.kind) == [.paragraph, .blank])
        let crlf = NoteMarkdownParser.parse("# Hi\r\nnext").lines
        check(
            "a CRLF terminator belongs to the range, never the content",
            crlf[0].range == NSRange(location: 0, length: 6)
                && crlf[0].contentRange == NSRange(location: 2, length: 2))

        check(
            "each line kind is recognised",
            kinds("para\n\n# One\n###### Six\n- a\n* b\n+ c\n1. d\n12) e\n- [ ] f\n- [x] g\n> q\n>> r\n---")
                == [
                    .paragraph, .blank, .heading(level: 1), .heading(level: 6), .bullet, .bullet, .bullet,
                    .ordered(number: 1), .ordered(number: 12), .task(checked: false),
                    .task(checked: true), .quote(depth: 1), .quote(depth: 2), .rule
                ])
        check(
            "rules win over lists, and hashtags stay paragraphs",
            kinds("- - -\n***\n___\n#hashtag\n####### seven\n3.14 pi\n-\n#")
                == [.rule, .rule, .rule, .paragraph, .paragraph, .paragraph, .paragraph, .heading(level: 1)])
        check(
            "list markers become lists only after a separator",
            kinds("-\n- \n*\n* \n+\n+ \n1.\n1. \n12)\n12) ")
                == [
                    .paragraph, .bullet, .paragraph, .bullet, .paragraph, .bullet,
                    .paragraph, .ordered(number: 1), .paragraph, .ordered(number: 12)
                ])
        check(
            "four spaces keep a rule literal, as they already do a heading and a quote",
            kinds("   ---\n    ---\n    # not a heading\n    > not a quote")
                == [.rule, .paragraph, .paragraph, .paragraph])
        check("quote nesting counts every marker", kinds("> > nested") == [.quote(depth: 2)])

        let heading = NoteMarkdownParser.parse("## Title ##").lines[0]
        check(
            "a heading marker covers the hashes and one space; a closing run stays content",
            heading.markerRange == NSRange(location: 0, length: 3)
                && substring("## Title ##", heading.contentRange) == "Title ##")

        let tasks = "- [ ] a\n- [x] b\n- [X] c\n-[ ] d\n- [y] e\n  - [ ]"
        let taskLines = NoteMarkdownParser.parse(tasks).lines
        check(
            "task checkboxes cover the bracket triple",
            taskLines[0].checkboxRange == NSRange(location: 2, length: 3)
                && substring(tasks, taskLines[1].checkboxRange) == "[x]"
                && substring(tasks, taskLines[2].checkboxRange) == "[X]"
                && taskLines[5].checkboxRange == NSRange(location: 43, length: 3))
        check(
            "malformed boxes are not tasks",
            taskLines[3].kind == .paragraph && taskLines[4].kind == .bullet
                && taskLines[4].checkboxRange == nil)
        check(
            "a task marker runs through the space after the box",
            substring(tasks, taskLines[0].markerRange) == "- [ ] "
                && substring(tasks, taskLines[0].contentRange) == "a")

        check(
            "two-space, four-space and tab indentation nest by the indent stack",
            levels("- a\n  - b\n    - c\n- d") == [0, 1, 2, 0]
                && levels("1. a\n    1. b\n\t- c") == [0, 1, 1])
        check("a blank line keeps list depth", levels("- a\n  - b\n\n  - c") == [0, 1, 0, 1])
        check("a paragraph resets list depth", levels("- a\n  - b\npara\n  - c") == [0, 1, 0, 0])

        let fenced = "```swift\n# not heading\n**x**\n````\nafter\n~~~\ncode"
        let fence = NoteMarkdownParser.parse(fenced)
        check(
            "fences mark their lines as code with no inlines",
            fence.lines.map(\.kind) == [
                .fenceOpen(language: "swift"), .code, .code, .fenceClose, .paragraph,
                .fenceOpen(language: nil), .code
            ] && fence.inlines(of: fence.lines[2]).isEmpty)
        check(
            "fence blocks list open through close, and an unclosed one runs to the end",
            fence.fenceBlocks == [0...3, 5...6])
        check(
            "a backtick fence never closes on tildes or a shorter run",
            kinds("````\n~~~~\n```\n````") == [.fenceOpen(language: nil), .code, .code, .fenceClose])
        check(
            "a backtick info string may not contain a backtick",
            kinds("``` a`b") == [.paragraph] && kinds("~~~ a`b") == [.fenceOpen(language: "a`b")])
        check(
            "fence lines hide whole, with an empty content range",
            fence.lines[0].markerRange == NSRange(location: 0, length: 8)
                && fence.lines[0].contentRange.length == 0)

        check(
            "emphasis, strong, both and strikethrough",
            spans("**a** _b_ ***c*** ~~d~~") == [
                .init(.strong, "a"), .init(.emphasis, "b"), .init(.strongEmphasis, "c"),
                .init(.strikethrough, "d")
            ])
        check(
            "nested spans are separate values, outer first",
            spans("**bold _both_**") == [.init(.strong, "bold _both_"), .init(.emphasis, "both")])
        check("unmatched delimiters stay text", spans("**open and * alone ~~no").isEmpty)
        check("intraword underscores stay text", spans("snake_case_name").isEmpty)
        check("whitespace-flanked delimiters do not open", spans("a * b * c").isEmpty)
        check("an escape stops a delimiter", spans("\\*not\\* *yes*") == [.init(.emphasis, "yes")])
        let strongLine = NoteMarkdownParser.parse("x **a** y")
        let strong = strongLine.inlines(of: strongLine.lines[0])[0]
        check(
            "delimiter markers are hidden runs",
            strong.markerRanges == [NSRange(location: 2, length: 2), NSRange(location: 5, length: 2)]
                && strong.range == NSRange(location: 2, length: 5))

        check(
            "code spans match runs of equal length and are not parsed further",
            spans("``a ` **b**`` `c`") == [.init(.code, "a ` **b**"), .init(.code, "c")])
        check("an unclosed backtick is text", spans("`open **b**") == [.init(.strong, "b")])

        let linkSource = "see [**a** b](https://x.com/(y)) now"
        check(
            "a link parses its label and keeps balanced parentheses",
            spans(linkSource) == [
                .init(.link(destination: "https://x.com/(y)"), "**a** b"), .init(.strong, "a")
            ])
        let linkLine = NoteMarkdownParser.parse(linkSource)
        let link = linkLine.inlines(of: linkLine.lines[0])[0]
        check(
            "a link hides its bracket and its destination",
            link.markerRanges.map { substring(linkSource, $0) } == ["[", "](https://x.com/(y))"])
        check(
            "an image parses as an image inline",
            spans("![alt **x**](a.png)") == [.init(.image(destination: "a.png", alt: "alt **x**"), "alt **x**")])
        check("a destination with a space is not a link", spans("[a](b c)").isEmpty)

        check(
            "bare URLs link with trailing punctuation trimmed",
            spans("go https://a.com/x. or (http://b.org/p_(1)), ok")
                == [.init(.autolink, "https://a.com/x"), .init(.autolink, "http://b.org/p_(1)")])
        check(
            "bare URLs never link inside code, a link or a word",
            spans("`https://a.com` [https://b.com](https://c.com) xhttps://d.com")
                == [
                    .init(.code, "https://a.com"), .init(.link(destination: "https://c.com"), "https://b.com")
                ])

        let table = "| Folder | Holds |\n| --- | :---: |\n| `App/` | **root** |\nnot | a row\n\n| after |"
        check(
            "a table is a header, a matching delimiter row and the pipe rows after it",
            kinds(table) == [.table, .table, .table, .table, .blank, .paragraph])
        let tableMarkdown = NoteMarkdownParser.parse(table)
        check(
            "table rows stay literal, with no inline spans",
            tableMarkdown.lines.allSatisfy { tableMarkdown.inlines(of: $0).isEmpty })
        check(
            "outer pipes are optional and alignment colons are allowed",
            kinds("a | b\n:-- | --:\nc | d") == [.table, .table, .table])
        check(
            "a pipe row without a delimiter row, or with the wrong cell count, is a paragraph",
            kinds("| a | b |\n| c | d |") == [.paragraph, .paragraph]
                && kinds("| a | b |\n| --- |") == [.paragraph, .paragraph])
        check(
            "a table inside a fence stays code, and a list line never starts one",
            kinds("```\n| a |\n| --- |\n```") == [.fenceOpen(language: nil), .code, .code, .fenceClose]
                && kinds("- | a |\n| --- |") == [.bullet, .paragraph])

        let emoji = "🧑🏽‍💻 **e\u{301}** 👍🏻"
        let emojiLine = NoteMarkdownParser.parse(emoji)
        let emojiSpan = emojiLine.inlines(of: emojiLine.lines[0])[0]
        check(
            "surrogate pairs and combining marks keep exact UTF-16 ranges",
            substring(emoji, emojiSpan.range) == "**e\u{301}**"
                && substring(emoji, emojiSpan.contentRange) == "e\u{301}")

        let index = NoteMarkdownParser.parse("ab\ncd\n")
        check(
            "line lookup covers the start, a terminator and the end of the source",
            index.lineIndex(at: 0) == 0 && index.lineIndex(at: 2) == 0 && index.lineIndex(at: 3) == 1
                && index.lineIndex(at: 6) == 2 && index.lineIndex(at: 7) == nil)
        check(
            "an empty range touches its line; a range ending at a line start does not reach it",
            index.lineIndexes(intersecting: NSRange(location: 2, length: 0)) == 0..<1
                && index.lineIndexes(intersecting: NSRange(location: 0, length: 3)) == 0..<1
                && index.lineIndexes(intersecting: NSRange(location: 1, length: 3)) == 0..<2)
    }

    private static func testMarkdownEditing() {
        check("Return continues a bullet", edit(.newline, "- item|") == "- item\n- |")
        check("Return continues an ordered item", edit(.newline, "1. one|") == "1. one\n2. |")
        check("Return keeps a parenthesis delimiter", edit(.newline, "3) c|") == "3) c\n4) |")
        check("Return continues a task unchecked", edit(.newline, "* [x] done|") == "* [x] done\n* [ ] |")
        check("Return moves text after the caret", edit(.newline, "- ab|cd") == "- ab\n- |cd")
        check("Return keeps indentation", edit(.newline, "- a\n    - b|") == "- a\n    - b\n    - |")
        check("Return on an empty item leaves the list", edit(.newline, "- a\n- |") == "- a\n|")
        check("Return on an empty nested item outdents", edit(.newline, "- a\n    - |") == "- a\n- |")
        check("Return continues a quote", edit(.newline, "> quote|") == "> quote\n> |")
        check("Return on an empty quote leaves it", edit(.newline, "> a\n> |") == "> a\n|")
        check(
            "Return is native in a paragraph, in code and over a selection",
            edit(.newline, "plain|") == nil && edit(.newline, "```\n- a|\n```") == nil
                && edit(.newline, "- «item»") == nil)
        check("Return is native inside a marker", edit(.newline, "-| item") == nil)

        check(
            "Backspace at content start outdents a nested item",
            edit(.deleteBackward, "- a\n  - |b") == "- a\n- |b")
        check("Backspace at content start removes a top marker", edit(.deleteBackward, "- [ ] |b") == "|b")
        check("Backspace removes a heading marker", edit(.deleteBackward, "# |Title") == "|Title")
        check("Backspace removes an empty heading marker", edit(.deleteBackward, "# |") == "|")
        check("Backspace removes a callout header marker", edit(.deleteBackward, "> [!NOTE] |Title") == "|Title")
        check("Backspace removes a quote marker", edit(.deleteBackward, "> |q") == "|q")
        check("Backspace is native past content start", edit(.deleteBackward, "- b|c") == nil)

        check("Tab nests a list item", edit(.indent, "- a\n- b|") == "- a\n    - b|")
        check(
            "Tab nests every selected item and keeps the selection on its text",
            edit(.indent, "- a\n- «b\n- c»") == "- a\n    - «b\n    - c»")
        check(
            "Tab nests under a sibling at the same depth",
            edit(.indent, "- a\n    - b\n    - c|") == "- a\n    - b\n        - c|")
        check(
            "Tab refuses a first item and a level jump",
            edit(.indent, "- a|") == nil && edit(.indent, "- a\n- b\n    - c\n- d\n        - e|") == nil)
        check("Tab is native in a paragraph", edit(.indent, "- a\npara|") == nil)
        check("Shift-Tab removes one indent step", edit(.outdent, "- a\n    - b|") == "- a\n- b|")
        check("Shift-Tab removes a tab", edit(.outdent, "- a\n\t- b|") == "- a\n- b|")
        check("Shift-Tab with nothing to remove is native", edit(.outdent, "- a|") == nil)

        check(
            "inserting an item renumbers the run",
            edit(.newline, "1. a|\n2. b\n3. c") == "1. a\n2. |\n3. b\n4. c")
        check("a run keeps its first number", edit(.newline, "5. a|\n6. b") == "5. a\n6. |\n7. b")
        check(
            "nesting an item renumbers the run it leaves",
            edit(.indent, "1. a\n2. b\n3. c|\n4. d") == "1. a\n2. b\n    3. c|\n3. d")
        check(
            "nested runs restart from their own first number under a shallower item",
            edit(.newline, "1. a|\n    1. x\n    2. y\n2. b\n    5. z\n    9. w")
                == "1. a\n2. |\n    1. x\n    2. y\n3. b\n    5. z\n    6. w")
        check(
            "a paragraph ends a run",
            edit(.newline, "1. a|\npara\n7. b") == "1. a\n2. |\npara\n7. b")
        check(
            "renumbering keeps each item's delimiter",
            edit(.deleteBackward, "1. a\n2) |b\n3) c") == "1. a\n|b\n3) c")
        check(
            "renumbering crosses blank lines",
            edit(.newline, "1. a|\n\n2. b") == "1. a\n2. |\n\n3. b")
        check(
            "a leading-zero marker continues from its own delimiter",
            edit(.newline, "007. a|") == "007. a\n8. |")
        check(
            "renumbering replaces a leading-zero marker whole",
            edit(.newline, "1. a|\n007. b") == "1. a\n2. |\n3. b")

        check("⌘B wraps a selection", edit(.toggleInline(.bold), "a «bold» b") == "a **«bold»** b")
        check(
            "⌘B trims whitespace before wrapping",
            edit(.toggleInline(.bold), "a« bold »b") == "a **«bold»** b")
        check("⌘B unwraps exact content", edit(.toggleInline(.bold), "a **«bold»** b") == "a «bold» b")
        check("⌘B unwraps a selected span", edit(.toggleInline(.bold), "a «**bold**» b") == "a «bold» b")
        check("⌘B unwraps from the caret", edit(.toggleInline(.bold), "**bo|ld**") == "bo|ld")
        check(
            "⌘I wraps the word at the caret",
            edit(.toggleInline(.italic), "say wo|rd now") == "say _wo|rd_ now")
        check("⌘E inserts a pair", edit(.toggleInline(.code), "a | b") == "a `|` b")
        check("⇧⌘X strikes through", edit(.toggleInline(.strikethrough), "«gone»") == "~~«gone»~~")
        check(
            "unwrapping bold from bold italic keeps the italic",
            edit(.toggleInline(.bold), "***«both»***") == "*«both»*"
                && edit(.toggleInline(.italic), "***«both»***") == "**«both»**")
        check("⌘E pads a span holding a backtick", edit(.toggleInline(.code), "«a`b»") == "`` «a`b» ``")
        check("⌘B across lines does nothing", edit(.toggleInline(.bold), "«a\nb»") == nil)
        check("⌘B on an empty note inserts a pair", edit(.toggleInline(.bold), "|") == "**|**")
        check("⌘B again inside an empty bold pair removes it", edit(.toggleInline(.bold), "a **|** b") == "a | b")
        check("⇧⌘H again inside an empty highlight pair removes it", edit(.toggleInline(.highlight), "==|==") == "|")
        check(
            "⌘B on the row after a final newline stays there",
            edit(.toggleInline(.bold), "# T\n|") == "# T\n**|**")
        check("⌘B inside a code block does nothing", edit(.toggleInline(.bold), "```\nco|de\n```") == nil)
        check(
            "⌘B inside a table does nothing",
            plan(.toggleInline(.bold), "a | b\n--- | ---\nc | d", caret: 17) == nil)

        check("⌘K wraps text and selects the URL", edit(.toggleLink, "see «docs»") == "see [docs](«url»)")
        check(
            "⌘K on a selected URL puts the caret in the label",
            edit(.toggleLink, "«https://a.com»") == "[|](https://a.com)")
        check("⌘K inside a link unwraps it", edit(.toggleLink, "[do|cs](https://a.com)") == "do|cs")
        check("⌘K with nothing selected inserts a link", edit(.toggleLink, "a |") == "a [|](url)")

        check("⌥⌘1 sets a heading", edit(.setHeading(level: 1), "Tit|le") == "# Tit|le")
        check("⌥⌘1 on an empty line sets a heading", edit(.setHeading(level: 1), "|") == "# |")
        check("⌥⌘2 changes the level", edit(.setHeading(level: 2), "# Tit|le") == "## Tit|le")
        check("repeating the level removes it", edit(.setHeading(level: 2), "## Tit|le") == "Tit|le")
        check("⌥⌘0 makes a paragraph", edit(.setHeading(level: 0), "### «Title»") == "«Title»")
        check(
            "headings apply per line and skip lists",
            edit(.setHeading(level: 1), "«a\n- b\nc»") == "# «a\n- b\n# c»")
        check("headings skip every non-text line", edit(.setHeading(level: 1), "- a|") == nil)

        check("⇧⌘8 adds a bullet", edit(.toggleList(.bullet), "item|") == "- item|")
        check("⇧⌘8 removes a bullet", edit(.toggleList(.bullet), "  - item|") == "  item|")
        check("⇧⌘9 swaps a bullet for a task", edit(.toggleList(.task), "* item|") == "* [ ] item|")
        check("⇧⌘8 on an empty line starts a list", edit(.toggleList(.bullet), "a\n|") == "a\n- |")
        check(
            "⇧⌘7 numbers a mixed selection and skips blank lines",
            edit(.toggleList(.ordered), "«a\n\n- b\n> c»") == "1. «a\n\n2. b\n> c»")
        check("⇧⌘8 on a quote does nothing", edit(.toggleList(.bullet), "> q|") == nil)

        let tasks = "- [ ] a\n- [x] b"
        check("a task toggles on", plan(.toggleTask(lineIndex: 0), tasks, caret: 12)?.replacement == "x")
        check(
            "a task toggles off without moving the selection",
            edit(.toggleTask(lineIndex: 1), "- [ ] a|\n- [x] b") == "- [ ] a|\n- [ ] b")
        check("only a task line toggles", plan(.toggleTask(lineIndex: 0), "- a", caret: 0) == nil)
        let nestedTasks = "- [ ] p|\n    - [ ] c1\n        - [x] g1\n    - [x] c2\n- [ ] sibling"
        check(
            "Cmd+click parent task checks all nested child tasks and skips siblings",
            edit(.toggleTaskWithChildren(lineIndex: 0), nestedTasks)
                == "- [x] p|\n    - [x] c1\n        - [x] g1\n    - [x] c2\n- [ ] sibling")
        let checkedParent = "- [x] p|\n    - [x] c1\n    - [ ] c2\nHeading\n    - [x] outside"
        check(
            "Cmd+click checked parent unchecks nested children and stops at non-list lines",
            edit(.toggleTaskWithChildren(lineIndex: 0), checkedParent)
                == "- [ ] p|\n    - [ ] c1\n    - [ ] c2\nHeading\n    - [x] outside")
        check(
            "Cmd+click leaf task toggles only itself",
            edit(.toggleTaskWithChildren(lineIndex: 0), "- [ ] leaf|\n- [ ] next")
                == "- [x] leaf|\n- [ ] next")

        check("[] and a space make a task", edit(.typedSpace, "[]|") == "- [ ] |")
        check("[ ] and a space make a task", edit(.typedSpace, "  [ ]|") == "  - [ ] |")
        check("- [] and a space make a task", edit(.typedSpace, "- []|") == "- [ ] |")
        check("* [] and a space make a task", edit(.typedSpace, "  * []|") == "  * [ ] |")
        check(
            "the task rule only fires at line or bullet start",
            edit(.typedSpace, "a []|") == nil && edit(.typedSpace, "a - []|") == nil
                && edit(.typedSpace, "[x]|") == nil)

        let url = NoteEditAction.pasteURL(" https://a.com/x \n")
        check(
            "pasting a URL over text links it",
            edit(url, "see «docs» now") == "see [docs](https://a.com/x)| now")
        check(
            "pasting links only a URL over a one-line selection",
            edit(.pasteURL("not a url"), "«docs»") == nil && edit(url, "«a\nb»") == nil
                && edit(url, "docs|") == nil)
        check(
            "pasting a URL inside code or a link is plain",
            edit(url, "`«code»`") == nil && edit(url, "[«label»](https://b.com)") == nil)

        check("⌥⌘C fences the caret's line", edit(.toggleCodeBlock, "a|b") == "```\na|b\n```")
        check(
            "⌥⌘C fences whole selected lines",
            edit(.toggleCodeBlock, "x «one\ntw»o") == "```\n«x one\ntwo»\n```")
        check("⌥⌘C in an empty note opens a block", edit(.toggleCodeBlock, "|") == "```\n|\n```")
        check("⌥⌘C on the last empty line opens a block", edit(.toggleCodeBlock, "a\n|") == "a\n```\n|\n```")
        check("⌥⌘C inside a block removes both fences", edit(.toggleCodeBlock, "```\nco|de\n```") == "co|de")
        check(
            "⌥⌘C keeps text after the block",
            edit(.toggleCodeBlock, "```swift\nx|\n```\nafter") == "x|\nafter")
        check("⌥⌘C on an unclosed block removes its fence", edit(.toggleCodeBlock, "```\nco|de") == "co|de")
        check("⌥⌘C on an empty block removes it", edit(.toggleCodeBlock, "a\n```|\n```") == "a\n|")
        check("⌥⌘C across a fence does nothing", edit(.toggleCodeBlock, "«a\n```\nb»\n```") == nil)

        check("⇧⌘B quotes the caret's line", edit(.toggleQuote, "a|") == "> a|")
        check("⇧⌘B quotes every selected line", edit(.toggleQuote, "«a\nb»") == "> «a\n> b»")
        check("⇧⌘B skips blank lines in a selection", edit(.toggleQuote, "«a\n\nb»") == "> «a\n\n> b»")
        check("⇧⌘B quotes an empty line", edit(.toggleQuote, "|") == "> |")
        check("⇧⌘B unquotes one level", edit(.toggleQuote, "> > a|") == "> a|")
        check("⇧⌘B unquotes a line", edit(.toggleQuote, "> a|") == "a|")
        check("⇧⌘B completes a mixed selection", edit(.toggleQuote, "«> a\nb»") == "«> a\n> b»")
        check("⇧⌘B keeps indentation", edit(.toggleQuote, "  a|") == "  > a|")
        check("⇧⌘B leaves code alone", edit(.toggleQuote, "```\nx|\n```") == nil)
    }

    private static func testMarkdownFormatting() {
        check("an empty note carries nothing", formatting("|") == .plain)
        var paragraph = NoteFormatting.plain
        paragraph.headingLevel = 0
        check("a paragraph reports only its level", formatting("pl|ain") == paragraph)
        check("a heading reports its level", formatting("## Ti|tle").headingLevel == 2)
        check("a heading and a paragraph share no level", formatting("«# a\nb»").headingLevel == nil)
        check("a caret in bold reports bold", formatting("**bo|ld**").inlineStyles == [.bold])
        check("bold italic reports both", formatting("***b|i***").inlineStyles == [.bold, .italic])
        check(
            "a selection of the whole span or its content reports bold",
            formatting("a «**bold**» b").inlineStyles == [.bold]
                && formatting("a **«bold»** b").inlineStyles == [.bold])
        check("part of a bold span is not bold", formatting("a **b«ol»d** b").inlineStyles == [])
        check("strikethrough reports", formatting("~~st|rike~~").inlineStyles == [.strikethrough])
        check("inline code reports", formatting("`co|de`").inlineStyles == [.code])
        check("a link reports", formatting("[la|bel](https://example.com)").isLink)
        check(
            "a bullet reports its list and no level",
            formatting("- item|").list == .bullet && formatting("- item|").headingLevel == nil)
        check("a list with a blank line between reports", formatting("«- a\n\n- b»").list == .bullet)
        check("mixed lists report none", formatting("«- a\n1. b»").list == nil)
        check("a task reports", formatting("- [ ] t|").list == .task)
        check("a quote reports", formatting("> q|").isQuote)
        check("a partly quoted selection is not a quote", !formatting("«> a\nb»").isQuote)
        check(
            "a code line reports the block and no inline styles",
            formatting("```\nc|\n```").isCodeBlock && formatting("```\nc|\n```").inlineStyles == [])

        let lit = [
            "**bo|ld**", "_it|al_", "~~st|rike~~", "`co|de`", "[la|bel](https://example.com)", "- it|em",
            "1. it|em", "- [ ] ta|sk", "> quo|te", "```\nco|de\n```", "## hea|ding"
        ]
        for marked in lit {
            let (source, selection) = unmark(marked)
            let actions = litActions(formatting(marked))
            check("\(marked) lights something", !actions.isEmpty)
            for action in actions {
                check(
                    "a lit \(action) removes syntax from \(marked)",
                    apply(action, source, selection: selection).map { $0.0.utf16.count < source.utf16.count }
                        == true)
            }
        }

        let plain = "plain wo|rd"
        let (source, selection) = unmark(plain)
        check("plain text lights nothing", litActions(formatting(plain)).isEmpty)
        let adding: [NoteEditAction] =
            NoteEditAction.InlineStyle.allCases.map { .toggleInline($0) }
            + [.toggleLink, .toggleList(.bullet), .toggleList(.ordered), .toggleList(.task)]
            + [.toggleQuote, .toggleCodeBlock, .setHeading(level: 1)]
        for action in adding {
            check(
                "an unlit \(action) adds syntax to plain text",
                apply(action, source, selection: selection).map { $0.0.utf16.count > source.utf16.count }
                    == true)
        }
    }

    private static func testRevealPolicy() {
        let source = "# a\nb **c**\n```\ncode\n```\nd\n"
        let markdown = NoteMarkdownParser.parse(source)
        func revealed(_ location: Int, _ length: Int = 0, focused: Bool = true) -> [Int] {
            Array(
                NoteRevealPolicy.revealedLines(
                    selection: NSRange(location: location, length: length), markdown: markdown,
                    isFocused: focused))
        }
        check("the caret reveals its line", revealed(5) == [1])
        check("a caret at the end of a line reveals that line", revealed(3) == [0])
        check("a selection reveals every line it touches", revealed(1, 5) == [0, 1])
        check("a caret inside a code block reveals both fences", revealed(17) == [2, 3, 4])
        check(
            "the row after a final newline reveals its own empty line",
            revealed((source as NSString).length) == [6])
        check(
            "a caret at the end of an unterminated note reveals the last line",
            Array(
                NoteRevealPolicy.revealedLines(
                    selection: NSRange(location: 3, length: 0), markdown: NoteMarkdownParser.parse("a\nb"),
                    isFocused: true)) == [1])
        check("an unfocused editor reveals nothing", revealed(5, focused: false).isEmpty)

        let revealedSet = IndexSet([1, 4])
        check(
            "a line inserted above shifts the revealed lines",
            NoteRevealPolicy.shifted(revealedSet, editedOldLines: 0..<1, editedNewLines: 0..<2)
                == IndexSet([0, 1, 2, 5]))
        check(
            "deleted lines drop out",
            NoteRevealPolicy.shifted(revealedSet, editedOldLines: 1..<3, editedNewLines: 1..<2)
                == IndexSet([1, 3]))
        check(
            "one line replaced by three reveals all three",
            NoteRevealPolicy.shifted(IndexSet([1]), editedOldLines: 1..<2, editedNewLines: 1..<4)
                == IndexSet([1, 2, 3]))
    }

    private static func testRestingCaret() {
        let markdown = NoteMarkdownParser.parse("a\n- b\n1. c\n# d\n")
        func caret(
            _ proposed: Int, from previous: Int, stepping: Bool = false, revealed: IndexSet = []
        ) -> Int {
            NoteRevealPolicy.restingCaret(
                proposed, from: previous, steppingByCharacter: stepping, markdown: markdown,
                revealed: revealed)
        }
        check("a click before a hidden bullet lands on its content", caret(2, from: 0) == 4)
        check("a click inside a hidden bullet lands on its content", caret(3, from: 0) == 4)
        check(
            "a bullet stays hidden under the caret, so its line snaps too",
            caret(2, from: 5, revealed: [1]) == 4)
        check(
            "← from a bullet's content crosses to the line above",
            caret(3, from: 4, stepping: true, revealed: [1]) == 1)
        check(
            "a second click before a bullet's content stays on it",
            caret(3, from: 4, revealed: [1]) == 4)
        check("→ from the line above skips a hidden bullet", caret(2, from: 1, stepping: true) == 4)
        check(
            "← from a bullet's content stops before the line above's CRLF",
            NoteRevealPolicy.restingCaret(
                4, from: 5, steppingByCharacter: true, markdown: NoteMarkdownParser.parse("a\r\n- b"),
                revealed: [1]) == 1)
        check(
            "a revealed number keeps its marker hidden, so its line snaps to content too",
            caret(6, from: 9, revealed: [2]) == 9)
        check("a hidden number keeps the caret out", caret(7, from: 0) == 9)
        check("a hidden heading marker keeps the caret out", caret(11, from: 0) == 13)
        check("content is never moved", caret(5, from: 0) == 5)
        check(
            "← from the first line's content stays put",
            NoteRevealPolicy.restingCaret(
                1, from: 2, steppingByCharacter: true, markdown: NoteMarkdownParser.parse("- x"),
                revealed: [0]) == 2)
        let inline = NoteMarkdownParser.parse("a\nTry **bold** text\n")
        func inlineCaret(_ proposed: Int, revealed: IndexSet = []) -> Int {
            NoteRevealPolicy.restingCaret(
                proposed, from: 0, steppingByCharacter: false, markdown: inline, revealed: revealed)
        }
        check("a click inside a hidden opening delimiter lands on the bold text", inlineCaret(7) == 8)
        check("a click inside a hidden closing delimiter lands after the bold text", inlineCaret(13) == 12)
        check("a caret before an opening delimiter stays outside it", inlineCaret(6) == 6)
        check(
            "revealed delimiters are visible, so the caret may enter them", inlineCaret(7, revealed: [1]) == 7
        )
        let lines = markdown.lines
        check(
            "a revealed bullet still hides its marker",
            NoteRevealPolicy.hidesMarker(of: lines[1], isRevealed: true))
        check(
            "a revealed number keeps its marker hidden",
            NoteRevealPolicy.hidesMarker(of: lines[2], isRevealed: true))
        check(
            "a paragraph has no marker to hide",
            !NoteRevealPolicy.hidesMarker(of: lines[0], isRevealed: false))
        check(
            "Obsidian Live Preview keeps callout and task markers hidden under the caret",
            NoteRevealPolicy.hidesMarker(
                of: NoteMarkdownParser.parse("- [ ] item\n> [!NOTE] body").lines[0], isRevealed: true)
                && NoteRevealPolicy.hidesMarker(
                    of: NoteMarkdownParser.parse("- [ ] item\n> [!NOTE] body").lines[1], isRevealed: true))
    }

    /// Applies an action to a source whose selection is marked `|` or `«…»`; marks the result.
    private static func edit(_ action: NoteEditAction, _ marked: String) -> String? {
        let (source, selection) = unmark(marked)
        guard case let (result, after)? = apply(action, source, selection: selection) else { return nil }
        let text = NSMutableString(string: result)
        if after.length == 0 {
            text.insert("|", at: after.location)
        } else {
            text.insert("»", at: NSMaxRange(after))
            text.insert("«", at: after.location)
        }
        return text as String
    }

    private static func unmark(_ marked: String) -> (String, NSRange) {
        var source = marked
        var selection = NSRange(location: 0, length: 0)
        if let caret = source.range(of: "|") {
            selection.location = source.utf16.distance(from: source.startIndex, to: caret.lowerBound)
            source.removeSubrange(caret)
        } else if let open = source.range(of: "«") {
            selection.location = source.utf16.distance(from: source.startIndex, to: open.lowerBound)
            source.removeSubrange(open)
            if let close = source.range(of: "»") {
                selection.length =
                    source.utf16.distance(from: source.startIndex, to: close.lowerBound) - selection.location
                source.removeSubrange(close)
            }
        }
        return (source, selection)
    }

    private static func formatting(_ marked: String) -> NoteFormatting {
        let (source, selection) = unmark(marked)
        return NoteMarkdownEditing.formatting(
            source: source, selection: selection, markdown: NoteMarkdownParser.parse(source))
    }

    /// The toggles a formatting's lit flags promise to undo.
    private static func litActions(_ formatting: NoteFormatting) -> [NoteEditAction] {
        var actions = NoteEditAction.InlineStyle.allCases
            .filter(formatting.inlineStyles.contains)
            .map { NoteEditAction.toggleInline($0) }
        if formatting.isLink { actions.append(.toggleLink) }
        if let list = formatting.list { actions.append(.toggleList(list)) }
        if formatting.isQuote { actions.append(.toggleQuote) }
        if formatting.isCodeBlock { actions.append(.toggleCodeBlock) }
        if let level = formatting.headingLevel, (1...6).contains(level) {
            actions.append(.setHeading(level: level))
        }
        return actions
    }

    private static func plan(_ action: NoteEditAction, _ source: String, caret: Int) -> NoteEditPlan? {
        NoteMarkdownEditing.plan(
            action, source: source, selection: NSRange(location: caret, length: 0),
            markdown: NoteMarkdownParser.parse(source))
    }

    private static func apply(
        _ action: NoteEditAction, _ source: String, selection: NSRange
    ) -> (String, NSRange)? {
        let markdown = NoteMarkdownParser.parse(source)
        guard
            let plan = NoteMarkdownEditing.plan(
                action, source: source, selection: selection, markdown: markdown)
        else { return nil }
        let result = (source as NSString).replacingCharacters(in: plan.range, with: plan.replacement)
        return (result, plan.selection)
    }

    private struct Span: Equatable {
        let kind: NoteMarkdown.Inline.Kind
        let text: String

        init(_ kind: NoteMarkdown.Inline.Kind, _ text: String) {
            self.kind = kind
            self.text = text
        }
    }

    private static func kinds(_ source: String) -> [NoteMarkdown.Line.Kind] {
        NoteMarkdownParser.parse(source).lines.map(\.kind)
    }

    private static func levels(_ source: String) -> [Int] {
        NoteMarkdownParser.parse(source).lines.map(\.level)
    }

    private static func spans(_ source: String) -> [Span] {
        let markdown = NoteMarkdownParser.parse(source)
        let inlines = markdown.lines.first.map(markdown.inlines(of:)) ?? []
        return inlines.map { Span($0.kind, (source as NSString).substring(with: $0.contentRange)) }
    }

    private static func substring(_ source: String, _ range: NSRange?) -> String? {
        range.map { (source as NSString).substring(with: $0) }
    }

    /// Deleting trashes for real, so every harness repository redirects that inside the root.
    private static func repository(
        in root: URL, support: URL? = nil,
        beforeRecoveryPublication: @escaping @Sendable (URL) throws -> Void = { _ in }
    ) throws -> NotesRepository {
        let trash = trashDirectory(in: root)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return NotesRepository(
            notesDirectory: (support ?? root).appendingPathComponent("Notes", isDirectory: true),
            beforeRecoveryPublication: beforeRecoveryPublication,
            trashOperation: { url in
                try FileManager.default.moveItem(
                    at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            })
    }

    private static func trashDirectory(in root: URL) -> URL {
        root.appendingPathComponent("Trash", isDirectory: true)
    }

    private static func temporaryRoot(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "szcast-notes-\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    private static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw TestFailure.missingValue }
        return value
    }

    @discardableResult
    private static func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private static func check(_ message: String, _ condition: @autoclosure () throws -> Bool) {
        do {
            if try condition() { return }
        } catch {
            print("FAIL: \(message) (\(error))")
            failures += 1
            return
        }
        print("FAIL: \(message)")
        failures += 1
    }

    private static func testObsidianSyntaxAndExport() {
        let sample =
            "---\ntitle: MBA Plan\n---\n\n> [!WARNING] Deadline\n"
            + "> Submit ==Friday== and link [[Supply Chain|SC]].\n\n"
            + "$$\na^2 + b^2 = c^2\n$$\n\nPrice is $10 and $20 but formula is $x_1 + y_2$."
        let front = NoteMarkdownParser.parse(sample)
        check("YAML frontmatter parses as frontmatter band", {
            if case .frontmatter = front.lines[0].kind, case .frontmatter = front.lines[2].kind { return true }
            return false
        }())
        let calloutIdx = front.lines.firstIndex {
            if case .callout(kind: .warning, edge: .top, isHeader: true, _) = $0.kind { return true }
            return false
        }
        check("callout header and body parse", calloutIdx != nil)
        if let bodyLineIdx = calloutIdx.map({ $0 + 1 }) {
            let inlines = front.inlines(of: front.lines[bodyLineIdx])
            check("highlight inline parses", inlines.contains { $0.kind == .highlight })
            check("wikilink alias parses", inlines.contains {
                if case .wikilink(target: "Supply Chain", alias: "SC") = $0.kind { return true }
                return false
            })
        }
        check("math block parses", front.lines.contains {
            if case .mathBlock = $0.kind { return true }
            return false
        })
        if let last = front.lines.last(where: { $0.kind == .paragraph }) {
            let inlines = front.inlines(of: last)
            let maths = inlines.filter { $0.kind == .math }
            check("inline math ignores currency prices and captures formula", maths.count == 1)
        }

        let foldMD = NoteMarkdownParser.parse("# Top\nSub\n## Child\nDetail\n# Next")
        var foldState = NoteFoldState()
        let noteID = NoteID(rawValue: "Fold.md")
        check("heading fold range spans until next same-level heading",
            foldState.foldableRange(startingAt: 0, in: foldMD) == 1...3)
        _ = foldState.toggle(lineIndex: 0, noteID: noteID, in: foldMD)
        check("folding hides inner heading lines", foldState.hiddenLines(for: noteID, in: foldMD) == IndexSet(1...3))

        let slash = NoteSlashCommand.matching("call")
        check("slash search finds callout commands", !slash.isEmpty)

        let units = Array("hello".utf16)
        let wrapped = NoteAutoPair.planTyping("*", selection: NSRange(location: 0, length: 5), in: units, markdown: .empty)
        check("auto-pair wraps selection without dropping text", wrapped?.replacement == "*hello*")

        let bulletLine = "- "
        let bulletMD = NoteMarkdownParser.parse(bulletLine)
        check(
            "opening bracket after a bullet marker does not auto-insert a closing bracket",
            NoteAutoPair.planTyping(
                "[", selection: NSRange(location: 2, length: 0), in: bulletMD.units, markdown: bulletMD) == nil)
        check(
            "opening bracket at line start does not auto-insert a closing bracket",
            NoteAutoPair.planTyping(
                "[", selection: NSRange(location: 0, length: 0), in: [], markdown: NoteMarkdownParser.parse("")) == nil)
        let wikiSecond = NoteMarkdownParser.parse("- [")
        let wikiPlan = NoteAutoPair.planTyping(
            "[", selection: NSRange(location: 3, length: 0), in: wikiSecond.units, markdown: wikiSecond)
        check("second opening bracket still completes a wikilink pair", wikiPlan?.replacement == "[]]")
        let midLine = NoteMarkdownParser.parse("see ")
        check(
            "opening bracket mid-line still auto-pairs",
            NoteAutoPair.planTyping(
                "[", selection: NSRange(location: 4, length: 0), in: midLine.units, markdown: midLine)?.replacement == "[]")
        let twoBackticks = NoteMarkdownParser.parse("``")
        check(
            "third backtick does not auto-pair a stray fourth backtick",
            NoteAutoPair.planTyping(
                "`", selection: NSRange(location: 2, length: 0), in: twoBackticks.units, markdown: twoBackticks) == nil)
        let boldPair = Array("a **** b".utf16)
        check(
            "backspace inside an empty bold pair removes both delimiters",
            NoteAutoPair.planBackspace(selection: NSRange(location: 4, length: 0), in: boldPair)?.replacement == "")

        let html = NoteMarkdownExport.html(title: "Demo", from: "# Title\n\n==Hi== and [[Plan|P]]")
        check("HTML export includes title, mark, and escaped body",
            html.contains("<title>Demo</title>") && html.contains("<mark>Hi</mark>") && html.contains("<h1>Title</h1>"))
        let plain = NoteMarkdownExport.plainText(from: "- [x] ==Done== with [[Note]]")
        check("Plain export strips highlight and wikilink delimiters", plain == "[x] Done with Note")
    }
}

private final class SelectionBox: @unchecked Sendable {
    var id: NoteID?
}

private enum TestFailure: Error {
    case missingValue
}
