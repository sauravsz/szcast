import AppKit
import Carbon.HIToolbox
import Foundation
import SwiftUI

@main
@MainActor
struct SnippetsTests {
    static var failures = 0
    static var passes = 0

    static func main() async throws {
        // The in-process delivery tier drives a real text view, which needs AppKit awake.
        _ = NSApplication.shared
        testIdentityAndRevision()
        testDefaultAction()
        testEditorSession()
        testRaycastImport()
        try testMarkdownCodec()
        try testRepositoryStorage()
        try await testRepositoryConcurrency()
        try await testDeliveryQueueAndPasteboard()
        await testCopySelectionFallback()
        await testDeliveryInvalidation()
        await testPostedPasteReadWindow()
        await testRestoreOwnershipReceipt()
        await testFailedRestoreRecoveryOwnership()
        await testQueuedExplicitCopyDuringPostedPaste()
        await testTerminationDrainPreservesPostedPaste()
        await testExplicitDestinationOwnership()
        await testAutomaticCopyOwnership()
        try await testStoreWatcher()
        testTemplateExpansion()
        testDynamicPlaceholders()
        testTemplateEncodingAndSelectionAlias()
        testArgumentsPrompt()
        testKeywordPolicy()
        testKeywordLifecycle()
        await testKeywordListenerLifecycle()
        await testDelayedKeywordRoutes(size: 100)
        await testDelayedKeywordRoutes(size: 1_000)
        testOwnEditorInjection()
        testSnippetSearchContentAndFuzzy()
        try await testNestedFoldersMetadataAndMove()

        print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    private static func testIdentityAndRevision() {
        let snippet = Snippet(name: "Same", text: "Body")
        let first = record("/tmp/one.md", snippet)
        let second = record("/tmp/two.md", snippet)

        check("stored identity is the standardized source path", first.id == "/tmp/one.md")
        check("identical snippets at different paths keep distinct identities", first.id != second.id)
        check(
            "a launcher entry id resolves back to its snippet",
            StoredSnippet.id(fromEntryID: first.entryID) == first.id)
        check(
            "another kind's entry id resolves to no snippet",
            StoredSnippet.id(fromEntryID: "quicklink:" + first.id) == nil)
        check(
            "source revision is deterministic",
            SnippetSourceRevision(content: "same") == SnippetSourceRevision(content: "same"))
        check(
            "source revision changes with source content",
            SnippetSourceRevision(content: "same") != SnippetSourceRevision(content: "same\n"))
    }

    private static func testDefaultAction() {
        check("default actions count is 3", SnippetDefaultAction.allCases.count == 3)
        check("paste raw value is paste", SnippetDefaultAction.paste.rawValue == "paste")
        check("copy raw value is copy", SnippetDefaultAction.copy.rawValue == "copy")
        check("copyAndPaste raw value is copyAndPaste", SnippetDefaultAction.copyAndPaste.rawValue == "copyAndPaste")
        check("paste id matches raw value", SnippetDefaultAction.paste.id == "paste")
        check("copy id matches raw value", SnippetDefaultAction.copy.id == "copy")
        check("copyAndPaste id matches raw value", SnippetDefaultAction.copyAndPaste.id == "copyAndPaste")
        check("paste title is non-empty", !SnippetDefaultAction.paste.title.isEmpty)
        check("copy title is non-empty", !SnippetDefaultAction.copy.title.isEmpty)
        check("copyAndPaste title is non-empty", !SnippetDefaultAction.copyAndPaste.title.isEmpty)
    }

    private static func testEditorSession() {
        let editor = SnippetEditorSession(record: nil)
        check(
            "new editor has no file and cannot save without a name", editor.record == nil && !editor.canSave)
        check(
            "new editor preserves the existing option defaults", editor.isEnabled && !editor.showsConfirmation
        )
        editor.name = "  Example \n"
        editor.keyword = "  !example  "
        editor.folder = "  Work \n"
        editor.text = "  First\nSecond\n"
        check("named draft can be saved", editor.canSave)
        check(
            "editor trims metadata without changing template whitespace",
            editor.snippet == Snippet(name: "Example", text: editor.text, keyword: "!example", folder: "Work"))
        editor.keyword = " \n"
        check("blank editor keyword is normalized to nil", editor.snippet.keyword == nil)
        editor.folder = " \n"
        check("blank editor folder is normalized to nil", editor.snippet.folder == nil)
        editor.isSaving = true
        check("a pending save cannot be submitted twice", !editor.canSave)
        editor.isSaving = false
        editor.name = " \n"
        check("whitespace-only name cannot be saved", !editor.canSave)

        let original = record(
            "/tmp/editor.md",
            Snippet(
                name: "Original", text: "Hello", keyword: "!hello", isEnabled: false,
                showsConfirmation: true, isPinned: true))
        let editing = SnippetEditorSession(record: original)
        check("editing keeps the loaded record and source revision", editing.record == original)
        check("editing starts with every original option", editing.snippet == original.snippet)
        editing.name = "Changed"
        check("draft changes do not modify the loaded record", editing.record?.snippet.name == "Original")
        let end = editing.text.index(editing.text.startIndex, offsetBy: 2)
        editing.selection = TextSelection(range: editing.text.startIndex..<end)
        editing.focusedField = .keyword
        editing.insert("{date}")
        check("placeholder replaces the selected text", editing.text == "{date}llo")
        check("placeholder returns focus to the template", editing.focusedField == .template)
        editing.insert("{time}")
        check("successive placeholders stay at the caret", editing.text == "{date}{time}llo")
        editing.selection = nil
        editing.insert("{cursor}")
        check("placeholder without a selection appends", editing.text == "{date}{time}llo{cursor}")
        editing.text = "Avant 👋 après"
        let cursor = editing.text.index(editing.text.startIndex, offsetBy: 7)
        editing.selection = TextSelection(range: cursor..<cursor)
        editing.insert("\n")
        check("Return inserts a line break at the Unicode caret", editing.text == "Avant 👋\n après")
        editing.advanceFocus(backwards: false)
        check("Tab advances to the name", editing.focusedField == .name)
        editing.advanceFocus(backwards: true)
        check("Shift-Tab returns to the template", editing.focusedField == .template)
        editing.advanceFocus(backwards: true)
        check("form focus wraps through the existing options", editing.focusedField == .confirmation)
    }

    private static func testRaycastImport() {
        let imported = RaycastSnippetImport.parse([
            ["title": "Email", "text": "person@example.com", "keyword": "  !email  "],
            ["title": "Multiline 雪", "text": "First\nSecond"],
            ["title": "Blank Keyword", "text": "Body", "keyword": "   "],
            ["title": "   ", "text": "Skipped"],
            ["title": "Missing Text"],
            ["name": "Retired Key", "text": "Skipped"]
        ])

        check(
            "Raycast import ignores an unrecognized container",
            RaycastSnippetImport.parse(["snippets": []]).isEmpty)
        check(
            "Raycast import keeps valid entries and source order",
            imported.map(\.name) == ["Email", "Multiline 雪", "Blank Keyword"])
        // The assertions index the result, so a wrong count must fail rather than trap.
        guard imported.count == 3 else { return }

        let replacements = TextReplacementSnippetImport.parse([
            ["shortcut": " omw ", "phrase": "On my way!", "on": true],
            ["shortcut": "off", "phrase": "Disabled", "on": false],
            ["shortcut": "  ", "phrase": "Ignored"],
            ["shortcut": "zero", "phrase": "Ignored", "on": 0]
        ])
        check(
            "macOS Text Replacements import keeps enabled entries and trims shortcut",
            replacements.count == 1
                && replacements[0].name == "omw"
                && replacements[0].keyword == "omw"
                && replacements[0].text == "On my way!"
                && replacements[0].folder == "Text Replacements")

        let alfredPayload = Data(
            #"{"alfredsnippet":{"name":"Sig","snippet":"Best,\nMe","keyword":"!sig","dontautoexpand":false}}"#
                .utf8)
        let alfredSnippet = AlfredSnippetImport.parseJSON(alfredPayload, fallbackFolder: "Work")
        check(
            "Alfred JSON import extracts name, text, keyword, and fallback folder",
            alfredSnippet == Snippet(name: "Sig", text: "Best,\nMe", keyword: "!sig", folder: "Work"))

        let alfredNoExpand = Data(
            #"{"alfredsnippet":{"name":"Manual","snippet":"Body","keyword":"!m","dontautoexpand":true}}"#
                .utf8)
        let manualSnippet = AlfredSnippetImport.parseJSON(alfredNoExpand)
        check(
            "Alfred JSON import drops keyword when dontautoexpand is true",
            manualSnippet?.name == "Manual" && manualSnippet?.keyword == nil)
        check("Raycast import preserves text and Unicode", imported[1].text == "First\nSecond")
        check(
            "Raycast import trims keywords and normalizes blanks",
            imported[0].keyword == "!email" && imported[2].keyword == nil)
        check(
            "Raycast import uses safe szcast defaults",
            imported.allSatisfy { $0.isEnabled && !$0.showsConfirmation })

        let withGroup = RaycastSnippetImport.parse([
            ["title": "Work Email", "text": "work@example.com", "group": "Work"]
        ])
        check("Raycast group imports as folder", withGroup.first?.folder == "Work")
    }

    private static func testMarkdownCodec() throws {
        let fileURL = URL(fileURLWithPath: "/tmp/codec.md")
        let snippet = Snippet(
            name: "Quote \" slash \\ line\nreturn\rtab\t雪",
            text: "\nFirst body line\n\nLast body line\r\n",
            keyword: "!\"\\\n\t",
            isEnabled: false,
            showsConfirmation: true)
        let serialized = SnippetMarkdownSerializer.serialize(snippet)
        let parsed = try SnippetMarkdownSerializer.parse(content: serialized, fileURL: fileURL)

        check("Markdown codec round-trips escaped quoted scalars", parsed == snippet)
        check(
            "serializer emits canonical key order",
            serialized.hasPrefix(
                "---\nname: \"Quote \\\" slash \\\\ line\\nreturn\\rtab\\t雪\"\n"
                    + "keyword: \"!\\\"\\\\\\n\\t\"\nenabled: false\nshow_confirmation: true\n---\n"
            ))
        check(
            "Markdown codec preserves leading, blank, CRLF, and trailing body boundaries",
            parsed.text == snippet.text)

        let withFolder = Snippet(name: "Categorized", text: "Hello", folder: "Engineering")
        let serializedWithFolder = SnippetMarkdownSerializer.serialize(withFolder)
        let parsedWithFolder = try SnippetMarkdownSerializer.parse(content: serializedWithFolder, fileURL: fileURL)
        check("folder parses and round-trips in frontmatter", parsedWithFolder.folder == "Engineering")

        let injection = Snippet(name: "Safe\"\nenabled: false", text: "Body")
        let injectionSource = SnippetMarkdownSerializer.serialize(injection)
        check(
            "quoted scalar encoding prevents frontmatter line injection",
            !injectionSource.contains("\nenabled: false\nenabled:"))
        let parsedInjection = try SnippetMarkdownSerializer.parse(
            content: injectionSource,
            fileURL: fileURL)
        check("injection-shaped scalar round-trips literally", parsedInjection == injection)

        let crlfInjection = Snippet(
            name: "Safe\r\nenabled: false",
            text: "Body",
            keyword: "!key\r\nshow_confirmation: false")
        let crlfInjectionSource = SnippetMarkdownSerializer.serialize(crlfInjection)
        let parsedCRLFInjection = try SnippetMarkdownSerializer.parse(
            content: crlfInjectionSource,
            fileURL: fileURL)
        check(
            "CRLF scalar graphemes are escaped and round-trip literally",
            parsedCRLFInjection == crlfInjection
                && !crlfInjectionSource.contains("Safe\r\nenabled"))
        expectParseError(
            "raw CRLF inside a quoted scalar is rejected",
            content: "---\r\nname: \"Safe\r\nenabled: false\"\r\n---\r\nBody",
            fileURL: fileURL)

        let crlf = "---\r\nname: \"CRLF\"\r\nshow_confirmation: true\r\n---\r\n\r\nBody\r\n"
        let crlfParsed = try SnippetMarkdownSerializer.parse(content: crlf, fileURL: fileURL)
        check("CRLF frontmatter parses its keys", crlfParsed.showsConfirmation)
        check("CRLF frontmatter consumes only its structural boundary", crlfParsed.text == "\r\nBody\r\n")
        let missingHUD = try SnippetMarkdownSerializer.parse(
            content: "---\nname: \"No HUD\"\n---\nBody",
            fileURL: fileURL)
        check("missing show_confirmation defaults false", !missingHUD.showsConfirmation)
        check("missing pinned defaults false", !missingHUD.isPinned)
        check(
            "serializer omits pinned while unset",
            !SnippetMarkdownSerializer.serialize(missingHUD).contains("pinned"))
        let pinned = Snippet(name: "Pinned", text: "Body", isPinned: true)
        let pinnedSource = SnippetMarkdownSerializer.serialize(pinned)
        check(
            "serializer writes pinned last",
            pinnedSource.hasPrefix(
                "---\nname: \"Pinned\"\nenabled: true\nshow_confirmation: false\npinned: true\n---\n"))
        let parsedPinned = try SnippetMarkdownSerializer.parse(content: pinnedSource, fileURL: fileURL)
        check("pinned round-trips", parsedPinned == pinned)
        expectParseError(
            "pinned uses strict booleans", content: "---\npinned: yes\n---\n", fileURL: fileURL)
        expectParseError(
            "show_confirmation uses strict booleans", content: "---\nshow_confirmation: TRUE\n---\n",
            fileURL: fileURL)

        let delimiterBody = "---\nname: \"Delimiter Body\"\nenabled: true\n---\nFirst\n---\nLast\n"
        let delimiterParsed = try SnippetMarkdownSerializer.parse(
            content: delimiterBody,
            fileURL: fileURL)
        check(
            "frontmatter delimiters inside the body remain literal",
            delimiterParsed.text == "First\n---\nLast\n")

        let bodyOnly = "--- not frontmatter\n\nBody"
        let bodyOnlyParsed = try SnippetMarkdownSerializer.parse(
            content: bodyOnly,
            fileURL: URL(fileURLWithPath: "/tmp/body-only-name.md"))
        check("content without an exact opening delimiter remains the body", bodyOnlyParsed.text == bodyOnly)
        check("filename fallback is deterministic", bodyOnlyParsed.name == "Body Only Name")

        let blankNameParsed = try SnippetMarkdownSerializer.parse(
            content: "---\nname: \" \\t \"\n---\nBody",
            fileURL: URL(fileURLWithPath: "/tmp/blank-name-file.md"))
        let emptyNameParsed = try SnippetMarkdownSerializer.parse(
            content: "---\nname: \"\"\n---\nBody",
            fileURL: URL(fileURLWithPath: "/tmp/blank-name-file.md"))
        check(
            "a blank frontmatter name falls back to the filename",
            blankNameParsed.name == "Blank Name File" && emptyNameParsed.name == "Blank Name File")

        expectParseError(
            "missing closing delimiter is rejected", content: "---\nname: \"Broken\"\n", fileURL: fileURL)
        expectParseError(
            "non-exact closing delimiter is rejected", content: "---\nname: \"Broken\"\n--- \n",
            fileURL: fileURL)
        expectParseError("unquoted scalar is rejected", content: "---\nname: Broken\n---\n", fileURL: fileURL)
        expectParseError(
            "invalid scalar escape is rejected", content: "---\nname: \"Bad\\q\"\n---\n", fileURL: fileURL)
        expectParseError(
            "non-strict boolean is rejected", content: "---\nenabled: FALSE\n---\n", fileURL: fileURL)
        expectParseError(
            "duplicate keys are rejected", content: "---\nname: \"A\"\nname: \"B\"\n---\n", fileURL: fileURL)
        expectParseError(
            "the removed showInLauncher alias is rejected", content: "---\nshowInLauncher: false\n---\n",
            fileURL: fileURL)
        expectParseError(
            "unknown frontmatter key is rejected", content: "---\nunknown: \"value\"\n---\n", fileURL: fileURL
        )
        // A file still carrying a removed key is reported, not silently half-loaded.
        expectParseError(
            "the removed category key is rejected", content: "---\ncategory: \"Work\"\n---\n",
            fileURL: fileURL)
        expectParseError(
            "the removed show_in_launcher key is rejected", content: "---\nshow_in_launcher: true\n---\n",
            fileURL: fileURL)
        expectParseError(
            "the renamed show_hud key is rejected", content: "---\nshow_hud: true\n---\n", fileURL: fileURL)
    }

    private static func testRepositoryStorage() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "szcast-snippets-tests-\(UUID().uuidString)",
            isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let channelRoot = root.appendingPathComponent("channels", isDirectory: true)
        let stable = SnippetRepository(
            bundleIdentifier: "com.sauravsz.szcast",
            applicationSupportRoot: channelRoot)
        let beta = SnippetRepository(
            bundleIdentifier: "com.sauravsz.szcast.beta",
            applicationSupportRoot: channelRoot)
        let dev = SnippetRepository(
            bundleIdentifier: "com.sauravsz.szcast.dev",
            applicationSupportRoot: channelRoot)

        check(
            "stable, beta, and dev repositories use isolated directories",
            Set([stable.snippetsDirectory, beta.snippetsDirectory, dev.snippetsDirectory]).count == 3)
        let firstLoad = try stable.load()
        check(
            "a fresh channel starts with an empty library",
            firstLoad.records.isEmpty && firstLoad.issues.isEmpty)
        check(
            "the first load creates the channel's snippets folder",
            fm.fileExists(atPath: stable.snippetsDirectory.path))
        check(
            "loading one channel does not create another",
            !fm.fileExists(atPath: dev.snippetsDirectory.path))
        let secondLoad = try stable.load()
        check("a repeated load of an empty library stays empty", secondLoad.records.isEmpty)

        let chosenFolder = root.appendingPathComponent("dotfiles/snippets", isDirectory: true)
        let chosen = SnippetRepository(
            bundleIdentifier: "com.sauravsz.szcast", applicationSupportRoot: channelRoot,
            snippetsDirectory: chosenFolder)
        let signOff = try chosen.create(Snippet(name: "Sign-off", text: "Thanks"))
        let stableAfter = try stable.load()
        let chosenAfter = try chosen.load()
        check(
            "a chosen folder holds the library instead of the channel's",
            signOff.fileURL.deletingLastPathComponent().standardizedFileURL.path
                == chosenFolder.standardizedFileURL.path
                && stableAfter.records.isEmpty && chosenAfter.records.count == 1)

        let corruptRoot = root.appendingPathComponent("partial-load", isDirectory: true)
        let corruptRepository = SnippetRepository(
            bundleIdentifier: "com.example.partial",
            applicationSupportRoot: corruptRoot)
        try fm.createDirectory(at: corruptRepository.snippetsDirectory, withIntermediateDirectories: true)
        let validURL = corruptRepository.snippetsDirectory.appendingPathComponent("valid.md")
        try SnippetMarkdownSerializer.serialize(Snippet(name: "Valid", text: "Body"))
            .write(to: validURL, atomically: true, encoding: .utf8)
        let invalidURL = corruptRepository.snippetsDirectory.appendingPathComponent("invalid.md")
        try "---\nname: unquoted\n---\nBody".write(
            to: invalidURL,
            atomically: true,
            encoding: .utf8)
        let partial = try corruptRepository.load()
        check(
            "a malformed file does not hide valid records", partial.records.map(\.snippet.name) == ["Valid"])
        check(
            "malformed files are returned as per-file issues",
            partial.issues.count == 1
                && partial.issues[0].fileURL.standardizedFileURL.path == invalidURL.standardizedFileURL.path)
        check(
            "a malformed file still counts as present on disk",
            partial.fileIDs == [validURL.standardizedFileURL.path, invalidURL.standardizedFileURL.path])

        let directoryEntryURL = corruptRepository.snippetsDirectory.appendingPathComponent(
            "folder.md",
            isDirectory: true)
        try fm.createDirectory(at: directoryEntryURL, withIntermediateDirectories: true)
        let linkedEntryURL = corruptRepository.snippetsDirectory.appendingPathComponent("linked.md")
        try fm.createSymbolicLink(at: linkedEntryURL, withDestinationURL: validURL)
        let nonRegularEntries = try corruptRepository.load()
        check(
            "a directory named like a snippet is neither loaded nor reported as an issue",
            !nonRegularEntries.records.contains {
                $0.id == directoryEntryURL.standardizedFileURL.path
            }
                && !nonRegularEntries.issues.contains {
                    $0.fileURL.standardizedFileURL.path == directoryEntryURL.standardizedFileURL.path
                })
        check(
            "a snippet file symlinked into the folder still loads",
            nonRegularEntries.records.contains {
                $0.id == linkedEntryURL.standardizedFileURL.path
            })

        let crudRoot = root.appendingPathComponent("crud", isDirectory: true)
        let crudRepository = SnippetRepository(
            bundleIdentifier: "com.example.crud",
            applicationSupportRoot: crudRoot)
        let imported = try crudRepository.create([
            Snippet(name: "Imported", text: "One"),
            Snippet(name: "Imported", text: "Two", keyword: "!two")
        ])
        check(
            "batch import creates every snippet without overwriting duplicate names",
            imported.map { $0.fileURL.lastPathComponent } == ["imported.md", "imported-2.md"])
        let importedReload = try crudRepository.load()
        check(
            "batch import round-trips through Markdown storage",
            importedReload.records.filter { $0.snippet.name == "Imported" }.count == 2)

        let first = try crudRepository.create(Snippet(name: "Same", text: "One"))
        let second = try crudRepository.create(Snippet(name: "Same", text: "Two"))
        check(
            "create never overwrites an existing slug",
            first.fileURL.lastPathComponent == "same.md" && second.fileURL.lastPathComponent == "same-2.md")
        let oddURL = crudRepository.snippetsDirectory.appendingPathComponent("unrelated-filename.md")
        try SnippetMarkdownSerializer.serialize(Snippet(name: "Frontmatter Name", text: "Odd"))
            .write(to: oddURL, atomically: true, encoding: .utf8)
        let withOddFilename = try crudRepository.load()
        check(
            "frontmatter names do not replace path identity",
            withOddFilename.records.contains { $0.id == oddURL.path && $0.snippet.name == "Frontmatter Name" }
        )

        var edited = first.snippet
        edited.name = "Renamed in Frontmatter"
        edited.text = "Saved"
        let saved = try crudRepository.save(
            edited,
            fileURL: first.fileURL,
            expectedRevision: first.sourceRevision)
        let afterSave = try crudRepository.load()
        check("save keeps the original file identity", saved.id == first.id)
        check(
            "save updates in place without creating duplicates",
            afterSave.records.filter { $0.id == first.id }.count == 1
                && !fm.fileExists(
                    atPath: crudRepository.snippetsDirectory.appendingPathComponent(
                        "renamed-in-frontmatter.md"
                    ).path)
        )

        let externallyRenamedURL = crudRepository.snippetsDirectory.appendingPathComponent(
            "external-rename.md")
        try fm.moveItem(at: second.fileURL, to: externallyRenamedURL)
        let afterRename = try crudRepository.load()
        check(
            "an external rename is modeled as delete plus create",
            !afterRename.records.contains { $0.id == second.id }
                && afterRename.records.contains { $0.id == externallyRenamedURL.path })

        try "External change".write(to: saved.fileURL, atomically: true, encoding: .utf8)
        do {
            _ = try crudRepository.save(
                saved.snippet,
                fileURL: saved.fileURL,
                expectedRevision: saved.sourceRevision)
            check("stale saves report a revision conflict", false)
        } catch SnippetRepository.RepositoryError.conflict {
            check("stale saves report a revision conflict", true)
        }
        do {
            try crudRepository.delete(
                fileURL: saved.fileURL,
                expectedRevision: saved.sourceRevision)
            check("stale deletes report a revision conflict", false)
        } catch SnippetRepository.RepositoryError.conflict {
            check("stale deletes report a revision conflict", true)
        }
        // Report the loss instead of trapping, and keep the later contracts running.
        if let currentSaved = try crudRepository.load().records.first(where: { $0.id == saved.id }) {
            try crudRepository.delete(
                fileURL: currentSaved.fileURL,
                expectedRevision: currentSaved.sourceRevision)
            check(
                "delete removes exactly the requested file",
                !fm.fileExists(atPath: currentSaved.fileURL.path)
                    && fm.fileExists(atPath: externallyRenamedURL.path))
            do {
                _ = try crudRepository.save(
                    currentSaved.snippet,
                    fileURL: root.appendingPathComponent("outside.md"),
                    expectedRevision: currentSaved.sourceRevision)
                check("repository rejects writes outside the channel directory", false)
            } catch SnippetRepository.RepositoryError.invalidFileLocation {
                check("repository rejects writes outside the channel directory", true)
            }
            do {
                try crudRepository.delete(
                    fileURL: currentSaved.fileURL,
                    expectedRevision: currentSaved.sourceRevision)
                check("deleting an already removed file reports file not found", false)
            } catch SnippetRepository.RepositoryError.fileNotFound {
                check("deleting an already removed file reports file not found", true)
            }
        } else {
            check("delete removes exactly the requested file", false)
            check("repository rejects writes outside the channel directory", false)
            check("deleting an already removed file reports file not found", false)
        }

    }

    private static func testRepositoryConcurrency() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "szcast-snippets-concurrency-\(UUID().uuidString)",
            isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        var initializationHeld = true
        for index in 0..<25 where initializationHeld {
            let iterationRoot = root.appendingPathComponent("init-\(index)", isDirectory: true)
            let repository = SnippetRepository(
                bundleIdentifier: "com.example.concurrent-init",
                applicationSupportRoot: iterationRoot)
            async let first = Task.detached {
                Result { try repository.create(Snippet(name: "First", text: "One")) }
            }.value
            async let second = Task.detached {
                Result { try repository.create(Snippet(name: "Second", text: "Two")) }
            }.value
            let results = await [first, second]
            let records = results.compactMap { try? $0.get() }
            initializationHeld =
                records.count == 2
                && records.allSatisfy { fm.fileExists(atPath: $0.fileURL.path) }
        }
        check(
            "concurrent initialization and creates preserve both committed files",
            initializationHeld)

        let saveRoot = root.appendingPathComponent("save", isDirectory: true)
        let repository = SnippetRepository(
            bundleIdentifier: "com.example.concurrent-save",
            applicationSupportRoot: saveRoot)
        let secondRepositoryOwner = SnippetRepository(
            bundleIdentifier: "com.example.concurrent-save",
            applicationSupportRoot: saveRoot)
        let stored = try repository.create(Snippet(name: "Race", text: "Original"))
        var firstEdit = stored.snippet
        firstEdit.text = "First"
        var secondEdit = stored.snippet
        secondEdit.text = "Second"
        async let firstSave = Task.detached {
            Result {
                try repository.save(
                    firstEdit,
                    fileURL: stored.fileURL,
                    expectedRevision: stored.sourceRevision)
            }
        }.value
        async let secondSave = Task.detached {
            Result {
                try secondRepositoryOwner.save(
                    secondEdit,
                    fileURL: stored.fileURL,
                    expectedRevision: stored.sourceRevision)
            }
        }.value
        let saveResults = await [firstSave, secondSave]
        let successCount = saveResults.filter {
            if case .success = $0 { return true }
            return false
        }.count
        let conflictCount = saveResults.filter {
            guard case .failure(let error) = $0,
                case SnippetRepository.RepositoryError.conflict = error
            else { return false }
            return true
        }.count
        check(
            "per-channel repository owners serialize revision validation with commit",
            successCount == 1 && conflictCount == 1)

        let physicalSupport = root.appendingPathComponent("physical-support", isDirectory: true)
        let symlinkedSupport = root.appendingPathComponent("symlinked-support", isDirectory: true)
        try fm.createDirectory(at: physicalSupport, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkedSupport, withDestinationURL: physicalSupport)
        var aliasCoordinationHeld = true
        for index in 0..<20 where aliasCoordinationHeld {
            let bundleIdentifier = "com.example.symlink-save-\(index)"
            let directRepository = SnippetRepository(
                bundleIdentifier: bundleIdentifier,
                applicationSupportRoot: physicalSupport)
            let symlinkedRepository = SnippetRepository(
                bundleIdentifier: bundleIdentifier,
                applicationSupportRoot: symlinkedSupport)
            let symlinkedRecord = try symlinkedRepository.create(
                Snippet(name: "Alias Race", text: "Original"))
            guard
                let directRecord = try directRepository.load().records.first(where: {
                    $0.fileURL.lastPathComponent == symlinkedRecord.fileURL.lastPathComponent
                })
            else {
                aliasCoordinationHeld = false
                continue
            }
            var directEdit = directRecord.snippet
            directEdit.text = "Direct \(index)"
            var symlinkedEdit = symlinkedRecord.snippet
            symlinkedEdit.text = "Symlinked \(index)"

            async let directSave = Task.detached {
                Result {
                    try directRepository.save(
                        directEdit,
                        fileURL: directRecord.fileURL,
                        expectedRevision: directRecord.sourceRevision)
                }
            }.value
            async let symlinkedSave = Task.detached {
                Result {
                    try symlinkedRepository.save(
                        symlinkedEdit,
                        fileURL: symlinkedRecord.fileURL,
                        expectedRevision: symlinkedRecord.sourceRevision)
                }
            }.value
            let results = await [directSave, symlinkedSave]
            let successes = results.filter {
                if case .success = $0 { return true }
                return false
            }.count
            let conflicts = results.filter {
                guard case .failure(let error) = $0,
                    case SnippetRepository.RepositoryError.conflict = error
                else { return false }
                return true
            }.count
            aliasCoordinationHeld = successes == 1 && conflicts == 1
        }
        check(
            "direct and symlinked channel aliases share revision coordination",
            aliasCoordinationHeld)

        let boundaryRoot = root.appendingPathComponent("mutation-boundary", isDirectory: true)
        let boundaryBundle = "com.example.mutation-boundary"
        let boundaryRepository = SnippetRepository(
            bundleIdentifier: boundaryBundle,
            applicationSupportRoot: boundaryRoot)
        let boundaryRecord = try boundaryRepository.create(
            Snippet(name: "Boundary", text: "Original"))
        let racingRepository = SnippetRepository(
            bundleIdentifier: boundaryBundle,
            applicationSupportRoot: boundaryRoot,
            mutationHooks: .init(beforeRevalidation: { mutation, fileURL in
                let text =
                    switch mutation {
                    case .save: "External before save"
                    case .delete: "External before delete"
                    }
                try? Data(text.utf8).write(to: fileURL, options: .atomic)
            }))
        var boundaryEdit = boundaryRecord.snippet
        boundaryEdit.text = "szcast edit"
        do {
            _ = try racingRepository.save(
                boundaryEdit,
                fileURL: boundaryRecord.fileURL,
                expectedRevision: boundaryRecord.sourceRevision)
            check("save revalidates inside coordinated access at the mutation boundary", false)
        } catch SnippetRepository.RepositoryError.conflict {
            let content = try String(contentsOf: boundaryRecord.fileURL, encoding: .utf8)
            check(
                "save revalidates inside coordinated access at the mutation boundary",
                content == "External before save")
        }
        if let deleteRecord = try boundaryRepository.load().records.first(where: {
            $0.id == boundaryRecord.id
        }) {
            do {
                try racingRepository.delete(
                    fileURL: deleteRecord.fileURL,
                    expectedRevision: deleteRecord.sourceRevision)
                check("delete revalidates inside coordinated access at the mutation boundary", false)
            } catch SnippetRepository.RepositoryError.conflict {
                let content = try String(contentsOf: deleteRecord.fileURL, encoding: .utf8)
                check(
                    "delete revalidates inside coordinated access at the mutation boundary",
                    fm.fileExists(atPath: deleteRecord.fileURL.path)
                        && content == "External before delete")
            }
        } else {
            check("delete revalidates inside coordinated access at the mutation boundary", false)
        }
    }

    /// The dangerous case is a copy that never lands, returning what the reader last copied.
    private static func testCopySelectionFallback() async {
        let injector = TextInjector(clipboardManager: ClipboardManager(), settings: AppSettings())
        let backing = NSPasteboard(name: .init("szcast-copy-tests-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let pasteboard = StubPasteboard(backing: backing)

        func seed(_ text: String) {
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            backing.clearContents()
            _ = backing.writeObjects([item])
        }

        seed("Something the reader copied earlier")
        let unchanged = await injector.copySelection(from: nil, pasteboard: pasteboard)
        check("a copy that never lands returns nothing, not the stale clipboard", unchanged == nil)
        check(
            "the reader's clipboard survives a failed copy",
            backing.string(forType: .string) == "Something the reader copied earlier")

        seed("Original")
        let writer = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            let item = NSPasteboardItem()
            item.setString("the selection", forType: .string)
            backing.clearContents()
            _ = backing.writeObjects([item])
        }
        let copied = await injector.copySelection(from: nil, pasteboard: pasteboard)
        _ = await writer.result
        check("a copy that lands is read back: \(copied ?? "nil")", copied == "the selection")
        check(
            "the reader's clipboard is restored afterwards",
            backing.string(forType: .string) == "Original")

        let manager = ClipboardManager()
        let paused = TextInjector(clipboardManager: manager, settings: AppSettings())
        seed("Original")
        let probe = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            let pausesAtCopy = manager.pauses
            let item = NSPasteboardItem()
            item.setString("the selection", forType: .string)
            backing.clearContents()
            _ = backing.writeObjects([item])
            return pausesAtCopy
        }
        _ = await paused.copySelection(from: nil, pasteboard: pasteboard)
        let pausesAtCopy = await probe.value
        check("history is paused while the borrowed copy lands", pausesAtCopy == 1)
        check("the restore is baselined before history resumes", manager.syncedWhilePaused)
        check("a landed copy resumes history", manager.pauses == 0)
        _ = await paused.copySelection(from: nil, pasteboard: pasteboard)
        check("a copy that never lands resumes history", manager.pauses == 0)

        // Two borrows in flight: the later one must not read the earlier one's restore as a copy.
        seed("Secret")
        let first = Task { @MainActor in
            await injector.copySelection(from: nil, pasteboard: pasteboard)
        }
        try? await Task.sleep(for: .milliseconds(100))
        let second = await injector.copySelection(from: nil, pasteboard: pasteboard)
        let earlier = await first.value
        check(
            "overlapping borrows never return the clipboard as a selection: "
                + "\(earlier ?? "nil"), \(second ?? "nil")",
            earlier == nil && second == nil)
        check(
            "overlapping borrows leave the clipboard as it was",
            backing.string(forType: .string) == "Secret")
    }

    /// Our panels never activate, so the frontmost app is not where the typist's caret is.
    private static func testOwnEditorInjection() {
        let editor = HarnessEditor(frame: NSRect(x: 0, y: 0, width: 320, height: 120))

        // The tap sees the keystroke first, so the view is a character behind at match time.
        editor.string = "!si"
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        check(
            "a document shorter than the keyword reads as pending, not absent",
            editor.keywordReplacementState(expectedKeyword: "!sig", keywordLength: 4) == .pending)

        editor.string = "Regards, !si"
        editor.setSelectedRange(NSRange(location: 12, length: 0))
        check(
            "the same stale view behind existing text reads as a mismatch, not a lag",
            editor.keywordReplacementState(expectedKeyword: "!sig", keywordLength: 4) == .rejected)

        editor.string = "Regards, !sig"
        editor.setSelectedRange(NSRange(location: 13, length: 0))
        check(
            "the keyword resolves once AppKit has delivered the keystroke",
            editor.keywordReplacementState(expectedKeyword: "!sig", keywordLength: 4)
                == .matched(NSRange(location: 9, length: 4)))

        editor.inject(InjectedText("Ada Lovelace"), over: NSRange(location: 9, length: 4))
        check(
            "a converged keyword is replaced in place",
            editor.string == "Regards, Ada Lovelace")
        check(
            "the caret lands after the text the snippet inserted",
            editor.selectedRange() == NSRange(location: 21, length: 0))

        editor.string = "Regards, !xyz"
        editor.setSelectedRange(NSRange(location: 13, length: 0))
        check(
            "enough text that is not the keyword is a mismatch, never a wait",
            editor.keywordReplacementState(expectedKeyword: "!sig", keywordLength: 4) == .rejected)

        editor.string = "wrap me"
        editor.setSelectedRange(NSRange(location: 0, length: 7))
        check(
            "a zero-length keyword takes the selection as its replacement range",
            editor.keywordReplacementState(expectedKeyword: nil, keywordLength: 0)
                == .matched(NSRange(location: 0, length: 7)))

        editor.inject(
            InjectedText("<b></b>", cursorOffsetFromEnd: 4), over: NSRange(location: 0, length: 7))
        check(
            "the selection is replaced and the caret honours the template's cursor offset",
            editor.string == "<b></b>" && editor.selectedRange() == NSRange(location: 3, length: 0))

        check(
            "the caret offset counts UTF-16 units, not characters",
            InjectedText("\u{1F1F3}\u{1F1F1} done", cursorOffsetFromEnd: 5).caretPrefixLength == 4)
    }

    private static func testDeliveryQueueAndPasteboard() async throws {
        let queue = DeliveryQueue()
        var order: [String] = []
        queue.enqueue(isAutomatic: false) {
            order.append("first-start")
            try? await Task.sleep(for: .milliseconds(30))
            order.append("first-end")
        }
        queue.enqueue(isAutomatic: false) {
            order.append("second")
        }
        await queue.drain()
        check(
            "interactive deliveries are retained and serialized",
            order == ["first-start", "first-end", "second"] && queue.isIdle)

        var automaticRan = false
        queue.enqueue(isAutomatic: false) {
            try? await Task.sleep(for: .milliseconds(30))
        }
        queue.enqueue(isAutomatic: true) {
            automaticRan = true
        }
        queue.cancelAutomatic()
        await queue.drain()
        check("automatic cancellation cannot run a queued stale delivery", !automaticRan)

        var completionCount = 0
        var failureCount = 0
        let completion = DeliveryCompletion(
            onDelivered: { completionCount += 1 }, onFailed: { failureCount += 1 })
        completion.confirm()
        completion.confirm()
        completion.settle()
        check(
            "delivery completion invokes its callback exactly once after confirmation",
            completion.isConfirmed && completionCount == 1 && failureCount == 0)

        var unconfirmedFailures = 0
        let unconfirmed = DeliveryCompletion(onFailed: { unconfirmedFailures += 1 })
        unconfirmed.settle()
        unconfirmed.settle()
        unconfirmed.confirm()
        check(
            "a delivery that returned early reports failure exactly once and stays unconfirmed",
            !unconfirmed.isConfirmed && unconfirmedFailures == 1)

        check(
            "unavailable AX text attributes use the event delivery fallback",
            AccessibilityReplacement.unavailable.fallsBackToEvents)
        check(
            "a rejected AX keyword replacement fails closed instead of deleting by events",
            !AccessibilityReplacement.rejected.fallsBackToEvents)

        check(
            "an AX keyword one character behind the event stream remains pending",
            TextReplacementPolicy.keywordState(
                value: "!tcaxprob",
                selectedRange: NSRange(location: 9, length: 0),
                keyword: "!tcaxprobe") == .pending)
        check(
            "a converged AX keyword resolves to its exact replacement range",
            TextReplacementPolicy.keywordState(
                value: "prefix !tcaxprobe",
                selectedRange: NSRange(location: 17, length: 0),
                keyword: "!tcaxprobe") == .matched(NSRange(location: 7, length: 10)))
        check(
            "an AX state with enough text but the wrong suffix is a genuine rejection",
            TextReplacementPolicy.keywordState(
                value: "prefix !tcaxwrong",
                selectedRange: NSRange(location: 17, length: 0),
                keyword: "!tcaxprobe") == .rejected)
        check(
            "an empty editor AX snapshot remains pending instead of becoming a false mismatch",
            TextReplacementPolicy.keywordState(
                value: "",
                selectedRange: NSRange(location: 0, length: 0),
                keyword: "!tcaxprobe") == .pending)
        check(
            "a non-empty selection is a mismatch rather than a lagging caret",
            TextReplacementPolicy.keywordState(
                value: "prefix !tcaxprobe",
                selectedRange: NSRange(location: 7, length: 10),
                keyword: "!tcaxprobe") == .rejected)
        check(
            "AX replacement confirmation requires the observable text to actually change",
            TextReplacementPolicy.confirmsReplacement(
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: "PROBE_OK"))
        check(
            "an AX setter success with unchanged text is not accepted as delivery",
            !TextReplacementPolicy.confirmsReplacement(
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: "!tcprobe"))
        check(
            "an AX write that lands somewhere unexpected is not accepted as delivery",
            !TextReplacementPolicy.confirmsReplacement(
                originalValue: "keep !tcprobe",
                replacementRange: NSRange(location: 5, length: 8),
                insertedText: "PROBE_OK",
                observedValue: "PROBE_OK !tcprobe"))
        check(
            "an unreadable value after the write is not accepted as delivery",
            !TextReplacementPolicy.confirmsReplacement(
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: nil))
        check(
            "a .failure setter error whose field holds our text counts as delivered",
            TextReplacementPolicy.accessibilityWriteDisposition(
                setterError: .failure,
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: "PROBE_OK") == .delivered)
        check(
            "a setter refusal whose field stays identical falls back to events",
            TextReplacementPolicy.accessibilityWriteDisposition(
                setterError: .notImplemented,
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: "!tcprobe") == .fallbackToEvents)
        check(
            "an unreadable value after .failure refuses a second paste",
            TextReplacementPolicy.accessibilityWriteDisposition(
                setterError: .failure,
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: nil) == .rejectWithoutFallback)
        check(
            "an unreadable value after an explicit refusal keeps the event fallback",
            TextReplacementPolicy.accessibilityWriteDisposition(
                setterError: .notImplemented,
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: nil) == .fallbackToEvents)
        check(
            ".invalidUIElement keeps the event fallback",
            TextReplacementPolicy.accessibilityWriteDisposition(
                setterError: .invalidUIElement,
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: nil) == .fallbackToEvents)
        check(
            ".cannotComplete refuses a second paste",
            TextReplacementPolicy.accessibilityWriteDisposition(
                setterError: .cannotComplete,
                originalValue: "!tcprobe",
                replacementRange: NSRange(location: 0, length: 8),
                insertedText: "PROBE_OK",
                observedValue: nil) == .rejectWithoutFallback)

        check(
            "a Unicode keystroke never carries more than Blink's four-unit cap",
            UnicodeTypingChunk.split(String(repeating: "a", count: 30))
                .allSatisfy { $0.count <= UnicodeTypingChunk.maxUTF16Units })
        check(
            "chunked Unicode keystrokes reassemble into the original text",
            UnicodeTypingChunk.split("Fix this sentence, 雪が降る 👨‍👩‍👧 — done.")
                .flatMap { $0 } == Array("Fix this sentence, 雪が降る 👨‍👩‍👧 — done.".utf16))
        check(
            "a surrogate pair is never split across two keystrokes",
            UnicodeTypingChunk.split("ab👩🏽‍🚀").allSatisfy { chunk in
                String(decoding: chunk, as: UTF16.self).unicodeScalars.allSatisfy { $0.value != 0xFFFD }
            })
        check("empty text produces no keystrokes", UnicodeTypingChunk.split("").isEmpty)
        check(
            "unreadable AX state accepts a posted paste after the conservative delay",
            PasteConfirmationPolicy.acceptsUnconfirmedDelivery(
                attempt: 15,
                hadPreviousState: true,
                readStateAfterPaste: false))
        check(
            "readable unchanged AX state is not treated as a confirmed paste",
            !PasteConfirmationPolicy.acceptsUnconfirmedDelivery(
                attempt: 79,
                hadPreviousState: true,
                readStateAfterPaste: true))

        let backingPasteboard = NSPasteboard(
            name: .init("szcast-snippets-tests-\(UUID().uuidString)"))
        let pasteboard = StubPasteboard(backing: backingPasteboard)
        defer { backingPasteboard.releaseGlobally() }
        let customType = NSPasteboard.PasteboardType("com.example.custom")
        let firstItem = NSPasteboardItem()
        firstItem.setString("Original", forType: .string)
        firstItem.setData(Data([0, 1, 2, 3]), forType: customType)
        let secondType = NSPasteboard.PasteboardType("com.example.second")
        let secondItem = NSPasteboardItem()
        secondItem.setData(Data([4, 5, 6]), forType: secondType)
        check(
            "pasteboard fixture writes multiple items and types",
            pasteboard.replaceObjects([firstItem, secondItem]))

        let lease = TemporaryPasteboardLease.begin(
            text: "Temporary",
            pasteboard: pasteboard)
        check(
            "the lent pasteboard carries the text and no representation of the original",
            lease?.isOwned == true
                && pasteboard.string(forType: .string) == "Temporary"
                && pasteboard.pasteboardItems?.count == 1
                && pasteboard.pasteboardItems?[0].data(forType: customType) == nil
                && pasteboard.pasteboardItems?[0].data(forType: secondType) == nil
        )
        let restoreResult = lease?.restoreIfOwned()
        let restoredItems = pasteboard.pasteboardItems
        check(
            "pasteboard restoration preserves every item, type, and payload",
            restoreResult != nil
                && restoredItems?.count == 2
                && restoredItems?[0].string(forType: .string) == "Original"
                && restoredItems?[0].data(forType: customType) == Data([0, 1, 2, 3])
                && restoredItems?[1].data(forType: secondType) == Data([4, 5, 6]))
        check(
            "pasteboard restoration leaves no szcast marker on the restored clipboard",
            restoredItems?.allSatisfy {
                !$0.types.contains(ClipboardManager.internalType)
            } == true)

        pasteboard.writeFailuresRemaining = 1
        var recoveredMutationCount: Int?
        let failedLease = TemporaryPasteboardLease.begin(
            text: "Temporary failure",
            pasteboard: pasteboard,
            onMutation: { recoveredMutationCount = $0 })
        check(
            "a failed temporary write restores the original clipboard before falling back",
            failedLease == nil
                && pasteboard.string(forType: .string) == "Original"
                && pasteboard.pasteboardItems?.count == 2
                && recoveredMutationCount == pasteboard.changeCount)

        let supersededLease = TemporaryPasteboardLease.begin(
            text: "Temporary again",
            pasteboard: pasteboard)
        let newerItem = NSPasteboardItem()
        newerItem.setString("Newer copy", forType: .string)
        _ = pasteboard.replaceObjects([newerItem])
        check(
            "pasteboard restoration never overwrites a newer copy",
            supersededLease?.restoreIfOwned() == .superseded
                && pasteboard.string(forType: .string) == "Newer copy")

        _ = pasteboard.replaceObjects([])
        let emptyLease = TemporaryPasteboardLease.begin(
            text: "Temporary from empty",
            pasteboard: pasteboard)
        check(
            "an empty clipboard still lends a temporary string to paste",
            emptyLease?.isOwned == true
                && pasteboard.string(forType: .string) == "Temporary from empty")
        check(
            "restoring a borrowed empty clipboard leaves it empty again",
            emptyLease?.restoreIfOwned() != nil
                && pasteboard.pasteboardItems?.isEmpty != false)

        let imageOnlyItem = NSPasteboardItem()
        imageOnlyItem.setData(Data([9, 8, 7]), forType: .png)
        _ = pasteboard.replaceObjects([imageOnlyItem])
        let imageLease = TemporaryPasteboardLease.begin(
            text: "Temporary over image",
            pasteboard: pasteboard)
        check(
            "a non-text clipboard still lends a temporary string to paste",
            imageLease?.isOwned == true
                && pasteboard.string(forType: .string) == "Temporary over image")
        check(
            "restoring a borrowed image clipboard returns the original payload",
            imageLease?.restoreIfOwned() != nil
                && pasteboard.pasteboardItems?.count == 1
                && pasteboard.data(forType: .png) == Data([9, 8, 7])
                && pasteboard.string(forType: .string) == nil)
    }

    private static func testStoreWatcher() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "szcast-snippets-watcher-\(UUID().uuidString)",
            isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let repository = SnippetRepository(
            bundleIdentifier: "com.example.watcher",
            applicationSupportRoot: root)
        let store = SnippetsStore(repository: repository)
        var snapshotCount = 0
        store.onSnapshot = { _ in snapshotCount += 1 }

        await store.start()
        check(
            "store initialization publishes a ready snapshot",
            store.state == .ready && store.snippets.isEmpty && snapshotCount == 1)

        let externalURL = repository.snippetsDirectory.appendingPathComponent("external.md")
        try SnippetMarkdownSerializer.serialize(Snippet(name: "External", text: "One"))
            .write(to: externalURL, atomically: true, encoding: .utf8)
        await settle { store.snippets.contains { $0.id == externalURL.path && $0.snippet.text == "One" } }
        check(
            "watcher reloads an externally created file",
            store.snippets.contains { $0.id == externalURL.path && $0.snippet.text == "One" })

        try SnippetMarkdownSerializer.serialize(Snippet(name: "External", text: "Two"))
            .write(to: externalURL, atomically: true, encoding: .utf8)
        await settle { store.record(id: externalURL.path)?.snippet.text == "Two" }
        check(
            "watcher observes atomic file replacement",
            store.record(id: externalURL.path)?.snippet.text == "Two")

        let inPlaceSource = SnippetMarkdownSerializer.serialize(
            Snippet(name: "External", text: "Three"))
        let handle = try FileHandle(forWritingTo: externalURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(inPlaceSource.utf8))
        try handle.close()
        await settle { store.record(id: externalURL.path)?.snippet.text == "Three" }
        check(
            "watcher observes same-inode truncate and write",
            store.record(id: externalURL.path)?.snippet.text == "Three")

        let replacementDirectory = repository.channelDirectory.appendingPathComponent(
            ".watcher-replacement",
            isDirectory: true)
        try fm.createDirectory(at: replacementDirectory, withIntermediateDirectories: true)
        let replacementURL = replacementDirectory.appendingPathComponent("replacement.md")
        try SnippetMarkdownSerializer.serialize(Snippet(name: "Replacement", text: "Directory"))
            .write(to: replacementURL, atomically: true, encoding: .utf8)
        _ = try fm.replaceItemAt(
            repository.snippetsDirectory,
            withItemAt: replacementDirectory,
            backupItemName: nil,
            options: [])
        let installedReplacementURL = repository.snippetsDirectory.appendingPathComponent("replacement.md")
        await settle(within: .milliseconds(700)) {
            store.snippets.count == 1 && store.snippets.first?.id == installedReplacementURL.path
        }
        check(
            "watcher rearms after directory replacement",
            store.snippets.count == 1 && store.snippets.first?.id == installedReplacementURL.path)

        let renamedDirectory = repository.channelDirectory.appendingPathComponent(
            ".watcher-renamed-away",
            isDirectory: true)
        try fm.moveItem(at: repository.snippetsDirectory, to: renamedDirectory)
        try fm.createDirectory(at: repository.snippetsDirectory, withIntermediateDirectories: true)
        let recreatedURL = repository.snippetsDirectory.appendingPathComponent("recreated.md")
        try SnippetMarkdownSerializer.serialize(Snippet(name: "Recreated", text: "Newest"))
            .write(to: recreatedURL, atomically: true, encoding: .utf8)
        await settle(within: .milliseconds(700)) {
            store.snippets.count == 1 && store.record(id: recreatedURL.path)?.snippet.text == "Newest"
        }
        check(
            "watcher rearms after an explicit rename-away and recreation",
            store.snippets.count == 1
                && store.record(id: recreatedURL.path)?.snippet.text == "Newest")
        try fm.removeItem(at: renamedDirectory)

        try fm.removeItem(at: repository.snippetsDirectory)
        await settle(within: .milliseconds(700)) {
            store.state == .ready && store.snippets.isEmpty
                && fm.fileExists(atPath: repository.snippetsDirectory.path)
        }
        check(
            "watcher recreates a deleted initialized directory without samples",
            store.state == .ready && store.snippets.isEmpty
                && fm.fileExists(atPath: repository.snippetsDirectory.path))
        let afterDeleteURL = repository.snippetsDirectory.appendingPathComponent("after-delete.md")
        try SnippetMarkdownSerializer.serialize(Snippet(name: "After Delete", text: "Rearmed"))
            .write(to: afterDeleteURL, atomically: true, encoding: .utf8)
        // Not a settle: the burst below counts snapshots, so this reload must be fully quiet first.
        try await Task.sleep(for: .milliseconds(500))
        check(
            "watcher continues after deleted-directory recovery",
            store.record(id: afterDeleteURL.path)?.snippet.text == "Rearmed")

        let beforeBurst = snapshotCount
        for index in 0..<3 {
            let fileURL = repository.snippetsDirectory.appendingPathComponent("burst-\(index).md")
            try SnippetMarkdownSerializer.serialize(
                Snippet(name: "Burst \(index)", text: "\(index)")
            )
            .write(to: fileURL, atomically: true, encoding: .utf8)
        }
        // A poll would stop at the first snapshot and miss a second one arriving.
        try await Task.sleep(for: .milliseconds(500))
        check(
            "watcher debounces a burst into one published reload",
            snapshotCount == beforeBurst + 1
                && store.snippets.filter { $0.snippet.name.hasPrefix("Burst ") }.count == 3)

        if var pinned = store.snippets.first(where: { $0.snippet.name == "Burst 2" }) {
            pinned.snippet.isPinned = true
            try await store.save(pinned)
        }
        check(
            "browser rows lead with pins and keep name order within each block",
            store.browserRows(matching: "").map(\.snippet.name)
                == ["Burst 2", "After Delete", "Burst 0", "Burst 1"])
        check(
            "browser rows filter before ordering pins first",
            store.browserRows(matching: " burst ").map(\.snippet.name) == ["Burst 2", "Burst 0", "Burst 1"])

        let corruptURL = repository.snippetsDirectory.appendingPathComponent("corrupt.md")
        try "---\nname: invalid\n---\n".write(
            to: corruptURL,
            atomically: true,
            encoding: .utf8)
        await settle { store.issues.contains { $0.fileURL.lastPathComponent == "corrupt.md" } }
        check(
            "watcher publishes corrupt-file issues without dropping valid files",
            store.issues.contains { $0.fileURL.lastPathComponent == "corrupt.md" }
                && store.record(id: afterDeleteURL.path) != nil)

        store.stop()
        let stoppedSnapshotCount = snapshotCount
        store.retry()
        try SnippetMarkdownSerializer.serialize(Snippet(name: "Stopped", text: "Ignored"))
            .write(
                to: repository.snippetsDirectory.appendingPathComponent("stopped.md"),
                atomically: true,
                encoding: .utf8)
        try await Task.sleep(for: .milliseconds(400))
        check(
            "retry after stop cannot restart loading or watchers",
            snapshotCount == stoppedSnapshotCount)
        store.stop()
    }

    private static func testTemplateExpansion() {
        var calendar = Calendar(identifier: .gregorian)
        let timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = timeZone
        let now = calendar.date(
            from: DateComponents(
                year: 2026, month: 7, day: 24, hour: 13, minute: 5))!
        let context = SnippetTemplateEngine.ExpansionContext(
            clipboard: "{date} 📋",
            selection: "{cursor} selected",
            now: now,
            calendar: calendar,
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: timeZone)

        let dateValues = record(
            "/tmp/date-values.md",
            Snippet(name: "Date Values", text: "{date}|{time}"))
        let expandedDateValues = SnippetTemplateEngine.expand(
            dateValues,
            snippets: [dateValues],
            context: context)
        check(
            "default date and time tokens use the injected locale, calendar, and time zone",
            expandedDateValues.text == "Jul 24, 2026|1:05\u{202F}PM")

        let values = record(
            "/tmp/values.md",
            Snippet(
                name: "Values",
                text:
                    "C:{clipboard}|S:{selection}|D:{date format=\"yyyy-MM-dd HH:mm\"}"
                    + "|{argument name=\"First\"}|{argument}|{argument name=\"First\"}"
            ))
        let missing = SnippetTemplateEngine.expand(values, snippets: [values], context: context)
        check(
            "missing arguments are unique and ordered by appearance",
            missing.missingArguments.map(\.name) == ["First", "Argument"])
        check(
            "missing argument tokens stay visible until values are supplied",
            missing.text.hasSuffix("{argument name=\"First\"}|{argument}|{argument name=\"First\"}"))

        let expandedValues = SnippetTemplateEngine.expand(
            values,
            snippets: [values],
            context: context,
            userArguments: ["First": "{clipboard}", "Argument": "{cursor}"])
        check(
            "clipboard, selection, and arguments insert token-shaped text literally",
            expandedValues.text
                == "C:{date} 📋|S:{cursor} selected|D:2026-07-24 13:05|{clipboard}|{cursor}|{clipboard}")
        check(
            "injected cursor-shaped text does not set cursor position",
            expandedValues.cursorOffsetFromEnd == nil)
        check("all supplied arguments clear the missing list", expandedValues.missingArguments.isEmpty)

        let literalBraces = record(
            "/tmp/literal-braces.md",
            Snippet(name: "Literal Braces", text: "{\"generated\":\"{date}\"}|struct { value: {time} }"))
        let literalBraceResult = SnippetTemplateEngine.expand(
            literalBraces,
            snippets: [literalBraces],
            context: context)
        check(
            "literal JSON and code braces do not mask nested valid tokens",
            literalBraceResult.text == "{\"generated\":\"Jul 24, 2026\"}|struct { value: 1:05\u{202F}PM }")

        let promptContextSnippet = record(
            "/tmp/prompt-context.md",
            Snippet(
                name: "Prompt Context",
                text: "{clipboard}|{selection}|{date format=\"HH:mm\"}|{argument name=\"Value\"}"))
        let beforePrompt = SnippetTemplateEngine.expand(
            promptContextSnippet,
            snippets: [promptContextSnippet],
            context: context)
        let afterPrompt = SnippetTemplateEngine.expand(
            promptContextSnippet,
            snippets: [promptContextSnippet],
            context: context,
            userArguments: ["Value": "Done"])
        check(
            "argument prompts reuse the captured expansion context",
            beforePrompt.text.replacingOccurrences(
                of: "{argument name=\"Value\"}",
                with: "Done") == afterPrompt.text)

        let duplicateZ = record("/tmp/z-child.md", Snippet(name: "Child", text: "Z"))
        let duplicateA = record("/tmp/a-child.md", Snippet(name: "Child", text: "A", keyword: "!CHILD"))
        let keywordTarget = record("/tmp/keyword.md", Snippet(name: "Other", text: "K", keyword: "!Key"))
        let references = record(
            "/tmp/references.md",
            Snippet(name: "References", text: "{snippet:cHiLd}|{snippet:!kEy}|{snippet:missing}"))
        let referenced = SnippetTemplateEngine.expand(
            references,
            snippets: [duplicateZ, keywordTarget, references, duplicateA],
            context: context)
        check(
            "duplicate name references resolve by stable path identity",
            referenced.text == "A|K|{snippet:missing}")

        let disabledChild = record(
            "/tmp/disabled-child.md",
            Snippet(name: "Disabled", text: "Secret", keyword: "!disabled", isEnabled: false))
        let disabledReferences = record(
            "/tmp/disabled-references.md",
            Snippet(name: "Disabled References", text: "{snippet:Disabled}|{snippet:!disabled}"))
        let disabledResult = SnippetTemplateEngine.expand(
            disabledReferences,
            snippets: [disabledChild, disabledReferences],
            context: context)
        check(
            "a disabled snippet cannot be expanded by name or keyword reference",
            disabledResult.text == "{snippet:Disabled}|{snippet:!disabled}")

        let cursorChild = record(
            "/tmp/cursor-child.md",
            Snippet(name: "Cursor Child", text: "👨‍👩‍👧‍👦{cursor}é{cursor}"))
        let cursorRoot = record(
            "/tmp/cursor-root.md",
            Snippet(name: "Cursor Root", text: "🙂{snippet:Cursor Child}終{cursor}"))
        let cursorResult = SnippetTemplateEngine.expand(
            cursorRoot,
            snippets: [cursorRoot, cursorChild],
            context: context)
        check("all cursor tokens are removed from final text", cursorResult.text == "🙂👨‍👩‍👧‍👦é終")
        check("first final cursor includes nested cursors", cursorResult.cursorOffsetFromEnd == 2)

        let nestedArguments = record(
            "/tmp/nested-arguments.md",
            Snippet(name: "Nested Arguments", text: "{argument name=\"Nested\"}|{argument name=\"Root\"}"))
        let argumentRoot = record(
            "/tmp/argument-root.md",
            Snippet(
                name: "Argument Root",
                text: "{argument name=\"Root\"}|{snippet:Nested Arguments}|{argument name=\"Last\"}"))
        let argumentResult = SnippetTemplateEngine.expand(
            argumentRoot,
            snippets: [argumentRoot, nestedArguments],
            context: context)
        check(
            "nested arguments follow final appearance order",
            argumentResult.missingArguments.map(\.name) == ["Root", "Nested", "Last"])

        let cycleA = record("/tmp/cycle-a.md", Snippet(name: "A", text: "{snippet:B}"))
        let cycleB = record("/tmp/cycle-b.md", Snippet(name: "B", text: "{snippet:A}"))
        let cycleResult = SnippetTemplateEngine.expand(cycleA, snippets: [cycleA, cycleB], context: context)
        check(
            "cycles are detected with stable record IDs and remain visible", cycleResult.text == "{snippet:A}"
        )

        let depthRecords = (0...6).map { index in
            record(
                "/tmp/depth-\(index).md",
                Snippet(name: "S\(index)", text: index == 6 ? "End" : "{snippet:S\(index + 1)}"))
        }
        let depthResult = SnippetTemplateEngine.expand(
            depthRecords[0],
            snippets: depthRecords,
            context: context)
        check("reference depth limit leaves the unexpanded token visible", depthResult.text == "{snippet:S6}")
    }

    /// Every token, parameter and modifier, against injected clock, locale and UUIDs.
    private static func testDynamicPlaceholders() {
        var calendar = Calendar(identifier: .gregorian)
        let timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = timeZone
        let now = calendar.date(
            from: DateComponents(
                year: 2026, month: 7, day: 24, hour: 13, minute: 5))!
        let uuids = UUIDSequence()
        let context = SnippetTemplateEngine.ExpansionContext(
            clipboardHistory: ["  newest  ", "older", "oldest"],
            selection: "picked",
            now: now,
            calendar: calendar,
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: timeZone,
            makeUUID: { uuids.next() })

        func expand(
            _ text: String, arguments: [String: String] = [:]
        )
            -> SnippetTemplateEngine
            .ExpansionResult
        {
            let subject = record("/tmp/placeholders.md", Snippet(name: "Subject", text: text))
            return SnippetTemplateEngine.expand(
                subject, snippets: [subject], context: context, userArguments: arguments)
        }

        check(
            "datetime combines the date and time styles",
            expand("{datetime}").text == "Jul 24, 2026 at 1:05\u{202F}PM")
        check("day renders the weekday name", expand("{day}").text == "Friday")

        check(
            "a single signed offset shifts the date",
            expand("{date offset=\"+1d\"}").text == "Jul 25, 2026")
        check("offsets accept a bare unquoted value", expand("{day offset=-3d}").text == "Tuesday")
        check(
            "multiple offsets apply in order",
            expand("{date offset=\"+2y +5M\"}").text == "Dec 24, 2028")
        check(
            "minute and hour offsets shift the time",
            expand("{time offset=\"+3h +30m\"}").text == "4:35\u{202F}PM")
        check(
            "an unknown offset unit leaves the token literal",
            expand("{date offset=\"+1w\"}").text == "{date offset=\"+1w\"}")
        check(
            "an offset without an amount leaves the token literal",
            expand("{date offset=\"d\"}").text == "{date offset=\"d\"}")

        check(
            "locale overrides the context locale",
            expand("{date locale=\"fr-FR\"}").text == "24 juil. 2026")
        check(
            "format and locale together are rejected as ambiguous",
            expand("{date format=\"yyyy\" locale=\"fr-FR\"}").text
                == "{date format=\"yyyy\" locale=\"fr-FR\"}")
        check(
            "format still applies with an offset",
            expand("{date offset=\"-1d\" format=\"yyyy-MM-dd\"}").text == "2026-07-23")
        check(
            "a bare format needs no quotes",
            expand("{date format=yyyy-MM-dd}").text == "2026-07-24")
        check(
            "a bare format keeps its spaces",
            expand("{date format=MMMM d, yyyy}").text == "July 24, 2026")
        check(
            "a bare value ends at the next parameter",
            expand("{date format=MMM d offset=+1d}").text == "Jul 25")
        check(
            "a bare value trailing another parameter keeps its spaces",
            expand("{date offset=+1d format=MMM d}").text == "Jul 25")
        check(
            "a bare format with no value leaves the token literal",
            expand("{date format=}").text == "{date format=}")

        // UUID comes from the injected source, once per token.
        check("each uuid token draws a fresh value", expand("{uuid}|{uuid}").text == "uuid-1|uuid-2")

        check(
            "clipboard offset zero is the current clipboard",
            expand("{clipboard}").text == "  newest  ")
        check(
            "clipboard offset reaches back through history",
            expand("{clipboard offset=1}|{clipboard offset=2}").text == "older|oldest")
        check(
            "a clipboard offset past the end expands to nothing",
            expand("{clipboard offset=9}").text.isEmpty)
        check(
            "a negative clipboard offset leaves the token literal",
            expand("{clipboard offset=-1}").text == "{clipboard offset=-1}")

        check(
            "uppercase and lowercase modifiers apply",
            expand("{selection | uppercase}|{selection | lowercase}").text == "PICKED|picked")
        check("trim strips surrounding whitespace", expand("{clipboard | trim}").text == "newest")
        check(
            "modifiers chain left to right",
            expand("{clipboard | trim | uppercase}").text == "NEWEST")
        check(
            "percent-encode escapes everything outside the unreserved set",
            expand("{argument name=\"U\" | percent-encode}", arguments: ["U": "a b/c?d&e=f~g-h"]).text
                == "a%20b%2Fc%3Fd%26e%3Df~g-h")
        check(
            "json-stringify escapes without adding quotes",
            expand("{argument name=\"J\" | json-stringify}", arguments: ["J": "a\"b\\c\nd"]).text
                == "a\\\"b\\\\c\\nd")
        check(
            "raw is accepted and changes nothing",
            expand("{clipboard | raw}").text == "  newest  ")
        check(
            "an unknown modifier leaves the token literal",
            expand("{clipboard | shout}").text == "{clipboard | shout}")
        check(
            "a modifier on a structural token leaves it literal",
            expand("{cursor | uppercase}").text == "{cursor | uppercase}")
        check(
            "a pipe inside a quoted value is not a modifier separator",
            expand("{date format=\"yyyy|MM\"}").text == "2026|07")

        let defaulted = expand("{argument name=\"Tone\" default=\"happy\"}")
        check(
            "an argument default expands without prompting",
            defaulted.text == "happy" && defaulted.missingArguments.isEmpty)
        check(
            "a supplied value beats the default",
            expand("{argument name=\"Tone\" default=\"happy\"}", arguments: ["Tone": "sad"]).text
                == "sad")
        let optioned = expand("{argument name=\"Tone\" options=\"happy, sad, professional\"}")
        check(
            "options travel with the missing argument",
            optioned.missingArguments == [
                .init(name: "Tone", options: ["happy", "sad", "professional"])
            ])
        check(
            "an empty options list leaves the token literal",
            expand("{argument name=\"Tone\" options=\", \"}").text
                == "{argument name=\"Tone\" options=\", \"}")
        check(
            "curly quotes delimit a value as straight ones do",
            expand("{argument options=\u{201C}a@x.dev, b@x.dev\u{201D}}").missingArguments == [
                .init(name: SnippetTemplateEngine.defaultArgumentName, options: ["a@x.dev", "b@x.dev"])
            ])
        check(
            "a straight quote inside curly ones is literal",
            expand("{argument name=\u{201C}Say \"hi\"\u{201D} default=x}").text == "x"
                && SnippetTemplateEngine.declaredArguments(
                    in: "{argument name=\u{201C}Say \"hi\"\u{201D}}"
                ).map(\.name) == ["Say \"hi\""])
        check(
            "a pipe inside curly quotes is not a modifier separator",
            expand("{date format=\u{201C}yyyy|MM\u{201D}}").text == "2026|07")
        check(
            "an unterminated curly quote leaves the token literal",
            expand("{date format=\u{201C}yyyy}").text == "{date format=\u{201C}yyyy}")

        // What the header's argument fields are built from, without expanding anything else.
        check(
            "declared arguments are listed in written order, once each",
            SnippetTemplateEngine.declaredArguments(
                in: "{argument name=\"Repo\"}/{argument name=\"Branch\"}?q={argument name=\"Repo\"}"
            ).map(\.name) == ["Repo", "Branch"])
        check(
            "an argument with a default is still offered, but optional",
            SnippetTemplateEngine.declaredArguments(
                in: "{argument name=\"Tone\" default=\"happy\"}")
                == [.init(name: "Tone", options: [], isOptional: true)])
        check(
            "an occurrence without a default leaves the argument owed",
            SnippetTemplateEngine.declaredArguments(
                in: "{argument name=\"Tone\" default=\"happy\"}/{argument name=\"Tone\"}")
                == [.init(name: "Tone", options: [], isOptional: false)])
        check(
            "options travel with a declared argument as they do with a missing one",
            SnippetTemplateEngine.declaredArguments(
                in: "{argument name=\"Tone\" options=\"happy, sad\"}")
                == [.init(name: "Tone", options: ["happy", "sad"], isOptional: false)])
        check(
            "a template that reads only the clipboard declares no arguments",
            SnippetTemplateEngine.declaredArguments(in: "https://x.dev/?q={clipboard}").isEmpty)

        // Raycast's snippet spelling resolves like szcast's.
        let child = record("/tmp/ph-child.md", Snippet(name: "Child", text: "nested"))
        let byName = record("/tmp/ph-name.md", Snippet(name: "ByName", text: "{snippet name=\"Child\"}"))
        let byColon = record("/tmp/ph-colon.md", Snippet(name: "ByColon", text: "{snippet:Child}"))
        let pool = [child, byName, byColon]
        check(
            "snippet name= resolves identically to snippet:",
            SnippetTemplateEngine.expand(byName, snippets: pool, context: context).text == "nested"
                && SnippetTemplateEngine.expand(byColon, snippets: pool, context: context).text
                    == "nested"
        )
        let disabledChild = record(
            "/tmp/ph-disabled.md", Snippet(name: "Off", text: "secret", isEnabled: false))
        let referencesDisabled = record(
            "/tmp/ph-ref-off.md", Snippet(name: "Ref", text: "{snippet name=\"Off\"}"))
        check(
            "snippet name= cannot reach a disabled snippet",
            SnippetTemplateEngine.expand(
                referencesDisabled,
                snippets: [disabledChild, referencesDisabled],
                context: context
            ).text == "{snippet name=\"Off\"}")

        // Malformed tokens stay literal rather than vanishing.
        check("an unknown placeholder stays literal", expand("{weather}").text == "{weather}")
        check(
            "an unknown parameter leaves the token literal",
            expand("{date style=\"long\"}").text == "{date style=\"long\"}")
        check(
            "a duplicated parameter leaves the token literal",
            expand("{date offset=\"+1d\" offset=\"+2d\"}").text
                == "{date offset=\"+1d\" offset=\"+2d\"}")
        check(
            "an unterminated quote leaves the token literal",
            expand("{date format=\"yyyy}").text == "{date format=\"yyyy}")
        check(
            "a parameter on a token that takes none leaves it literal",
            expand("{uuid offset=1}").text == "{uuid offset=1}")
        check(
            "an empty clipboard history expands the clipboard to nothing",
            SnippetTemplateEngine.expand(
                record("/tmp/ph-empty.md", Snippet(name: "E", text: "[{clipboard}]")),
                snippets: [],
                context: SnippetTemplateEngine.ExpansionContext(
                    clipboardHistory: [],
                    selection: "",
                    now: now,
                    calendar: calendar,
                    locale: Locale(identifier: "en_US_POSIX"),
                    timeZone: timeZone)
            ).text == "[]")
    }

    private static func testArgumentsPrompt() {
        let emails = SnippetTemplateEngine.MissingArgument(
            name: SnippetTemplateEngine.defaultArgumentName,
            options: ["personal@x.dev", "company@x.dev", "third@x.dev"])
        let single = SnippetArgumentsState(arguments: [emails])
        check("an options list starts on its first choice", single.values == [emails.name: "personal@x.dev"])
        check("a lone choice list is a compact prompt", single.asksOnlyForChoices)
        check("a lone unnamed argument shows no label", !single.showsNames)
        check("nothing is focused before the dialog turns key", single.focusedIndex == nil)

        single.moveChoice(at: 0, by: -1)
        check("moving up from the first choice stays put", single.choices == [0])
        single.moveChoice(at: 0, by: 1)
        check("moving down picks the next choice", single.values[emails.name] == "company@x.dev")
        single.moveChoice(at: 0, by: 1)
        single.moveChoice(at: 0, by: 1)
        check("moving down stops on the last choice", single.choices == [2])

        let repeated = SnippetArgumentsState(arguments: [
            .init(name: "Tone", options: ["same", "other", "same"])
        ])
        repeated.moveChoice(at: 0, by: 2)
        check("a repeated option is chosen by position", repeated.choices == [2])
        check("a named lone argument keeps its label", repeated.showsNames)

        let form = SnippetArgumentsState(arguments: [
            .init(name: "Tone", options: ["happy", "sad"]),
            .init(name: "Recipient", options: []),
            .init(name: "Sign-off", options: ["Best", "Cheers"])
        ])
        form.texts[1] = "Sam"
        form.choices[2] = 1
        check(
            "values read the typed field and each list's choice",
            form.values == ["Tone": "happy", "Recipient": "Sam", "Sign-off": "Cheers"])
        check("a typed field makes it a form", !form.asksOnlyForChoices)
        form.moveChoice(at: 1, by: 1)
        check("a typed field has no choice to move", form.choices == [0, 0, 1])

        form.moveFocus(backwards: false)
        check("tab before focus lands on the first argument", form.focusedIndex == 0)
        form.moveFocus(backwards: false)
        form.moveFocus(backwards: false)
        form.moveFocus(backwards: false)
        check("tab wraps from the last argument to the first", form.focusedIndex == 0)
        form.moveFocus(backwards: true)
        check("shift-tab wraps from the first argument to the last", form.focusedIndex == 2)

        let untouched = SnippetArgumentsState(arguments: [.init(name: "Recipient", options: [])])
        check("an untouched field expands to nothing", untouched.values == ["Recipient": ""])
    }

    /// Shared with Quicklinks: bare strings, encoding, and Raycast's `{selectedText}`.
    private static func testTemplateEncodingAndSelectionAlias() {
        var calendar = Calendar(identifier: .gregorian)
        let timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = timeZone
        let context = SnippetTemplateEngine.ExpansionContext(
            clipboardHistory: ["a b&c"],
            selection: "a b&c",
            now: calendar.date(from: DateComponents(year: 2026, month: 7, day: 24))!,
            calendar: calendar,
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: timeZone)

        func expand(
            _ text: String,
            encoding: SnippetTemplateEngine.ValueEncoding = .none,
            arguments: [String: String] = [:]
        ) -> SnippetTemplateEngine.ExpansionResult {
            SnippetTemplateEngine.expand(
                text: text, context: context, userArguments: arguments, encoding: encoding)
        }

        check(
            "a bare template expands without a snippet record",
            expand("q={clipboard}").text == "q=a b&c")
        check(
            "a snippet reference has nothing to resolve against and stays literal",
            expand("{snippet:Child}").text == "{snippet:Child}")
        check(
            "missing arguments are reported from the text entry point too",
            expand("{argument name=\"Repository\"}").missingArguments
                == [.init(name: "Repository", options: [])])

        check(
            "percent encoding escapes a value substituted into a URL",
            expand("https://x.com/?q={clipboard}", encoding: .percentEncoding).text
                == "https://x.com/?q=a%20b%26c")
        check(
            "the literal parts of the template are never encoded",
            expand("https://x.com/a b?q={selection}", encoding: .percentEncoding).text
                == "https://x.com/a b?q=a%20b%26c")
        check(
            "encoding runs after the pipeline, so uppercase cannot rewrite the hex",
            expand("{clipboard | uppercase}", encoding: .percentEncoding).text == "A%20B%26C")
        check(
            "raw opts a value out of automatic encoding",
            expand("{clipboard | raw}", encoding: .percentEncoding).text == "a b&c")
        check(
            "an explicit percent-encode is not applied twice",
            expand("{clipboard | percent-encode}", encoding: .percentEncoding).text
                == "a%20b%26c")
        check(
            "encoding reaches every value-producing token",
            expand("{argument name=\"A\"}", encoding: .percentEncoding, arguments: ["A": "x y"]).text
                == "x%20y")
        check(
            "snippets ask for no encoding, so their expansion is unchanged",
            expand("{clipboard}").text == "a b&c")

        check(
            "selectedText resolves to the selection",
            expand("{selectedText}").text == expand("{selection}").text)
        check(
            "the alias is case-insensitive like every other token name",
            expand("{SelectedText}").text == "a b&c")
        check(
            "the alias takes the same modifier pipeline",
            expand("{selectedText | trim | uppercase}").text == "A B&C")
        check(
            "the alias is encoded like the canonical spelling",
            expand("{selectedText}", encoding: .percentEncoding).text == "a%20b%26c")
        check(
            "the alias rejects parameters, exactly as selection does",
            expand("{selectedText offset=1}").text == "{selectedText offset=1}")
        let aliasSnippet = record(
            "/tmp/alias.md", Snippet(name: "Alias", text: "[{selectedText}]"))
        check(
            "a snippet may use the alias too — it is not quicklink-only",
            SnippetTemplateEngine.expand(aliasSnippet, snippets: [], context: context).text
                == "[a b&c]")

        check(
            "readsSelection sees both spellings",
            expand("a {selection} b").readsSelection && expand("a {selectedText} b").readsSelection)
        check(
            "readsSelection is false for a template that reads no selection",
            !expand("{clipboard} {date}").readsSelection)
        check(
            "readsSelection parses rather than searches, so a malformed token does not count",
            !expand("{selection offset=1}").readsSelection)
        let quoting = record("/tmp/quoting.md", Snippet(name: "Quoting", text: "> {selection}"))
        let quoted = record("/tmp/quoted.md", Snippet(name: "Quoted", text: "{snippet:Quoting}"))
        check(
            "readsSelection reaches into a nested snippet",
            SnippetTemplateEngine.expand(quoted, snippets: [quoting, quoted], context: context)
                .readsSelection)

        // {query} is Raycast's spelling of {argument}.
        check(
            "query resolves as an argument named Argument",
            expand("{query}", arguments: ["Argument": "hi"]).text == "hi")
        check(
            "the query alias is case-insensitive like every other token name",
            expand("{Query}", arguments: ["Argument": "hi"]).text == "hi")
        check(
            "the query alias keeps named parameters",
            expand("{query name=\"Keyword\"}", arguments: ["Keyword": "x"]).text == "x")
        check(
            "a parameter named query is still an argument, not the alias",
            expand("{argument name=\"query\"}", arguments: ["query": "kept"]).text == "kept")

        check(
            "expandPrompt expands selection and clipboard placeholders",
            SnippetTemplateEngine.expandPrompt(
                "Translate {selection} with context {clipboard}",
                selection: "Hello",
                clipboard: "World"
            ) == "Translate Hello with context World")
        check(
            "expandPrompt resolves arguments",
            SnippetTemplateEngine.expandPrompt(
                "Tone: {argument name=\"tone\" default=\"formal\"}",
                userArguments: ["tone": "direct"]
            ) == "Tone: direct")
    }

    private static func testKeywordPolicy() {
        let base = Date(timeIntervalSince1970: 1_000)
        var policy = SnippetKeywordPolicy(keywords: [
            .init(snippetID: "/tmp/short.md", value: "bc"),
            .init(snippetID: "/tmp/long.md", value: "abc"),
            .init(snippetID: "/tmp/z-duplicate.md", value: "!dup"),
            .init(snippetID: "/tmp/a-duplicate.md", value: "!DUP"),
            .init(snippetID: "/tmp/trimmed.md", value: "  !trim  "),
            .init(
                snippetID: "/tmp/too-long.md",
                value: String(repeating: "x", count: SnippetKeywordPolicy.maximumBufferLength + 1))
        ])

        let longest = policy.process(.text("abc"), at: base)
        check("keyword matching prefers the longest suffix", longest?.snippetID == "/tmp/long.md")
        let duplicate = policy.process(.text("!DuP"), at: base.addingTimeInterval(1))
        check(
            "duplicate keywords resolve by stable snippet identity",
            duplicate?.snippetID == "/tmp/a-duplicate.md")
        let trimmed = policy.process(.text("!trim"), at: base.addingTimeInterval(1.5))
        check(
            "keyword matching trims surrounding whitespace and deletes only the trigger",
            trimmed
                == .init(
                    snippetID: "/tmp/trimmed.md",
                    keyword: "!trim",
                    deletionCount: 5))
        check(
            "keywords longer than the buffer cap are excluded",
            !policy.keywords.contains { $0.snippetID == "/tmp/too-long.md" })

        let syntheticInput = SnippetKeywordPolicy.classifyInput(
            text: "p",
            isSynthetic: true,
            secureEventInputEnabled: false,
            isFlagsChanged: false,
            isKeyDown: true,
            hasCommandOrControl: false,
            isResetKey: false,
            isDeleteBackward: false)
        check("synthetic szcast events are classified as ignored", syntheticInput == .ignored)
        _ = policy.process(.text("!du"), at: base.addingTimeInterval(2))
        _ = policy.process(syntheticInput, at: base.addingTimeInterval(2.5))
        let afterSynthetic = policy.process(.text("p"), at: base.addingTimeInterval(3))
        check(
            "ignored synthetic events do not alter the keyword buffer",
            afterSynthetic?.snippetID == "/tmp/a-duplicate.md")

        let secureInput = SnippetKeywordPolicy.classifyInput(
            text: "x",
            isSynthetic: false,
            secureEventInputEnabled: true,
            isFlagsChanged: false,
            isKeyDown: true,
            hasCommandOrControl: false,
            isResetKey: false,
            isDeleteBackward: false)
        check("Secure Event Input classifies keystrokes as a buffer reset", secureInput == .reset)
        let modifiedInput = SnippetKeywordPolicy.classifyInput(
            text: "x",
            isSynthetic: false,
            secureEventInputEnabled: false,
            isFlagsChanged: false,
            isKeyDown: true,
            hasCommandOrControl: true,
            isResetKey: false,
            isDeleteBackward: false)
        check("command and control shortcuts classify as buffer resets", modifiedInput == .reset)

        let shiftTransition = SnippetKeywordPolicy.classifyInput(
            text: nil,
            isSynthetic: false,
            secureEventInputEnabled: false,
            isFlagsChanged: true,
            isKeyDown: false,
            hasCommandOrControl: false,
            isResetKey: false,
            isDeleteBackward: false)
        var shiftedKeywordPolicy = SnippetKeywordPolicy(keywords: [
            .init(snippetID: "/tmp/notes.md", value: "!notes")
        ])
        _ = shiftedKeywordPolicy.process(.text("!"), at: base.addingTimeInterval(10))
        _ = shiftedKeywordPolicy.process(shiftTransition, at: base.addingTimeInterval(10.1))
        let shiftedKeywordMatch = shiftedKeywordPolicy.process(
            .text("notes"),
            at: base.addingTimeInterval(10.2))
        check(
            "Shift and Option flag transitions preserve modifier-produced keywords",
            shiftTransition == .ignored
                && shiftedKeywordMatch?.snippetID == "/tmp/notes.md")

        _ = policy.process(.text("a"), at: base.addingTimeInterval(40))
        let afterTimeout = policy.process(.text("bc"), at: base.addingTimeInterval(56))
        check(
            "keyword buffer resets after the inactivity timeout", afterTimeout?.snippetID == "/tmp/short.md")

        _ = policy.process(.text("!dux"), at: base.addingTimeInterval(60))
        _ = policy.process(.deleteBackward, at: base.addingTimeInterval(61))
        let afterDelete = policy.process(.text("p"), at: base.addingTimeInterval(62))
        check(
            "backspace updates the buffered suffix deterministically",
            afterDelete?.snippetID == "/tmp/a-duplicate.md")

        _ = policy.process(
            .text(String(repeating: "x", count: SnippetKeywordPolicy.maximumBufferLength + 20)),
            at: base.addingTimeInterval(70))
        check("keyword buffer is capped", policy.buffer.count == SnippetKeywordPolicy.maximumBufferLength)
        _ = policy.process(.reset, at: base.addingTimeInterval(71))
        check("navigation and session resets clear the complete buffer", policy.buffer.isEmpty)

    }

    private static func testKeywordLifecycle() {
        typealias Lifecycle = SnippetKeywordLifecyclePolicy

        let consentOff = Lifecycle.decide(
            isRequested: false,
            isSessionActive: true,
            hasAccessibility: true,
            tapState: .absent)
        check(
            "listener remains off without consent",
            consentOff == .init(status: .off, tapAction: .none))

        let stopWithTap = Lifecycle.decide(
            isRequested: false,
            isSessionActive: true,
            hasAccessibility: true,
            tapState: .active)
        check(
            "stop tears down an installed tap synchronously",
            stopWithTap == .init(status: .off, tapAction: .tearDown))

        let waiting = Lifecycle.decide(
            isRequested: true,
            isSessionActive: true,
            hasAccessibility: false,
            tapState: .absent)
        check(
            "consent waits without the Accessibility grant and does not install a tap",
            waiting == .init(status: .needsAccessibility, tapAction: .none))

        let grantsArrived = Lifecycle.decide(
            isRequested: true,
            isSessionActive: true,
            hasAccessibility: true,
            tapState: .absent)
        check(
            "a later health check installs the tap after the grant arrives",
            grantsArrived == .init(status: .needsAccessibility, tapAction: .install))

        let active = Lifecycle.decide(
            isRequested: true,
            isSessionActive: true,
            hasAccessibility: true,
            tapState: .active)
        check(
            "listener reports active only with the grant and a live tap",
            active == .init(status: .active, tapAction: .none))

        let revoked = Lifecycle.decide(
            isRequested: true,
            isSessionActive: true,
            hasAccessibility: false,
            tapState: .active)
        check(
            "permission revocation moves to waiting and tears down the tap",
            revoked == .init(status: .needsAccessibility, tapAction: .tearDown))

        let disabled = Lifecycle.decide(
            isRequested: true,
            isSessionActive: true,
            hasAccessibility: true,
            tapState: .disabled)
        check(
            "a disabled tap is re-enabled before the listener can be active",
            disabled == .init(status: .needsAccessibility, tapAction: .reenable))

        let inactiveSession = Lifecycle.decide(
            isRequested: true,
            isSessionActive: false,
            hasAccessibility: true,
            tapState: .active)
        check(
            "session resignation tears down the tap and leaves consent waiting",
            inactiveSession == .init(status: .needsAccessibility, tapAction: .tearDown))

        let rapidOff = Lifecycle.decide(
            isRequested: false,
            isSessionActive: true,
            hasAccessibility: true,
            tapState: .active)
        let rapidOn = Lifecycle.decide(
            isRequested: true,
            isSessionActive: true,
            hasAccessibility: true,
            tapState: .absent)
        check(
            "rapid off then on cannot preserve a stale active tap",
            rapidOff.tapAction == .tearDown
                && rapidOff.status == .off
                && rapidOn.tapAction == .install
                && rapidOn.status == .needsAccessibility)
    }

    @MainActor
    private final class KeywordFixture {
        let editor = HarnessEditor(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        var composing = false
        var focused = true
        var delivered = 0
        var matched: [StoredSnippet.ID] = []
    }

    @MainActor
    private final class DeliveryProbe {
        var valid = true
        var duringDelay: ((Duration) -> Void)?
        var deletes = 0
        var pastes = 0
        var arrows = 0
        var reads = 0
        var copies: [String] = []
        var deliveries = 0
    }

    private static func testDeliveryInvalidation() async {
        let backing = NSPasteboard(name: .init("szcast-ownership-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let board = StubPasteboard(backing: backing)
        let probe = DeliveryProbe()
        let injector = TextInjector(
            clipboardManager: ClipboardManager(), settings: AppSettings(), pasteboard: board,
            delay: { probe.duringDelay?($0) })
        func seed(_ text: String) {
            backing.clearContents()
            check("seed private board", backing.setString(text, forType: .string))
        }
        func attemptPaste() async -> Bool? {
            await injector.withTemporaryPaste(
                "fixture\nmultiline", keywordLength: 1, isValid: { probe.valid },
                delete: { _ in
                    probe.deletes += 1; return true
                },
                paste: { _ in
                    probe.pastes += 1; return true
                })
        }
        seed("original")
        let checkpoint = injector.capturePasteboard()
        probe.duringDelay = { if $0 == .milliseconds(80) { probe.valid = false } }
        let cancelled = await attemptPaste()
        check(
            "cancel during loan prevents posts", cancelled == false && probe.deletes == 0 && probe.pastes == 0
        )
        check(
            "cancelled loan restores only its own write",
            checkpoint.isCurrent && board.string(forType: .string) == "original" && !injector.isDelivering)
        probe.valid = true
        probe.duringDelay = { if $0 == .milliseconds(40) { probe.valid = false } }
        let interrupted = await attemptPaste()
        check(
            "no paste after cancellation between posts",
            interrupted == false && probe.deletes == 1 && probe.pastes == 0)
        probe.valid = true
        probe.duringDelay = nil
        let completed = await attemptPaste()
        check("one valid paste", completed == true && probe.deletes == 2 && probe.pastes == 1)
        check(
            "own restore preserves checkpoint",
            checkpoint.isCurrent && board.string(forType: .string) == "original")
        probe.duringDelay = { if $0 == .milliseconds(8) { probe.valid = false } }
        let moved = await injector.moveCursor(3, isValid: { probe.valid }) {
            probe.arrows += 1
            return true
        }
        check("no further cursor movement after invalidation", !moved && probe.arrows == 1)

        probe.valid = true
        probe.duringDelay = { _ in seed("newer") }
        let superseded = await attemptPaste()
        check("new copy supersedes pending loan", superseded == false && !checkpoint.isCurrent)
        check("new copy survives cleanup", board.string(forType: .string) == "newer" && probe.pastes == 1)
        probe.duringDelay = { _ in seed("unrelated") }
        let unavailable = await injector.readSelection(attempts: 2, isValid: { probe.valid }) { nil }
        check(
            "an intervening copy is neither a selection nor a restore target",
            unavailable == nil && board.string(forType: .string) == "unrelated")
        probe.duringDelay = { _ in probe.valid = false }
        let stale = await injector.readSelection(attempts: 2, isValid: { probe.valid }) {
            probe.reads += 1
            return nil
        }
        check("selection retry revalidates before reading", stale == nil && probe.reads == 1)
        probe.valid = true
        probe.duringDelay = nil
        let selected = await injector.readSelection(attempts: 2, isValid: { probe.valid }) {
            probe.reads += 1
            return probe.reads == 3 ? "selection" : nil
        }
        check("a delayed selection is read from the target", selected == "selection")
        let empty = await injector.readSelection(attempts: 2, isValid: { probe.valid }) { "" }
        check("a verified empty selection is distinct from unreadable text", empty == "")
        let invalidated = await injector.readSelection(attempts: 2, isValid: { probe.valid }) {
            probe.valid = false
            return "stale"
        }
        check("an invalidated selection is discarded", invalidated == nil)
    }

    private static func testExplicitDestinationOwnership() async {
        @MainActor final class Focus {
            var field: NSString? = "A"
            var checks = 0
        }
        let focus = Focus()
        let target = InjectionTarget.external(.current)
        let probe = DeliveryProbe()
        let backing = NSPasteboard(name: .init("szcast-destination-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let injector = TextInjector(
            clipboardManager: ClipboardManager(), settings: AppSettings(),
            pasteboard: StubPasteboard(backing: backing), delay: { probe.duringDelay?($0) })
        let listener = SnippetKeywordListener(
            tapController: FakeSnippetKeywordTapController(), accessibilityTrusted: { true },
            secureEventInputEnabled: { false }, currentTarget: { target },
            focusedElement: { _ in
                focus.checks += 1
                return focus.field
            }, isComposing: { false }, syntheticEventTag: 123, logsTapFailures: false)
        listener.start(onUserActivity: { injector.cancelAutomaticExpansion() }, onMatch: { _, _, _, _ in })
        defer {
            probe.duringDelay = nil
            listener.stop()
        }
        func event(
            _ type: CGEventType, key: Int = 0, flags: CGEventFlags = [], text: String? = nil,
            tag: Int64 = 0, timestamp: CGEventTimestamp = .max
        ) {
            listener.processEvent(
                typeRaw: type.rawValue, keyCode: key, flagsRaw: flags.rawValue, text: text,
                eventUserData: tag, secureEventInputEnabled: false, timestamp: timestamp)
        }
        func paste(_ request: SnippetExpansionRequest) async -> Bool? {
            await injector.withTemporaryPaste(
                "first\nsecond", keywordLength: request.keywordLength,
                isValid: { listener.isCurrent(request) }, delete: { _ in true },
                paste: { _ in
                    probe.pastes += 1
                    return true
                })
        }
        func selection(_ request: SnippetExpansionRequest) async -> String? {
            probe.reads = 0
            return await injector.readSelection(attempts: 2, isValid: { listener.isCurrent(request) }) {
                probe.reads += 1
                return probe.reads == 1 ? nil : "selected"
            }
        }

        event(.keyDown, flags: .maskCommand, text: "k")
        let first = listener.beginExpansion(route: .hotKey, target: target)
        let checks = focus.checks
        event(.keyDown, flags: .maskCommand, text: "k", timestamp: 1)
        event(.flagsChanged, flags: .maskCommand)
        listener.isPromptingForArguments = true
        event(.keyDown, key: kVK_Tab)
        event(.leftMouseDown)
        listener.isPromptingForArguments = false
        probe.duringDelay = { _ in event(.leftMouseDown, tag: 123) }
        check(
            "hotkey echo, modifier release, prompt and tagged events do not query external focus",
            focus.checks == checks)
        let delivered = await paste(first)
        check(
            "hotkey echo, modifier release, prompt and tagged events preserve delivery",
            delivered == true && probe.pastes == 1)

        let plainEarly = listener.beginExpansion(route: .hotKey, target: target)
        event(.keyDown, text: "a", timestamp: 1)
        check("plain typing before explicitStart still invalidates", !listener.isCurrent(plainEarly))

        let deleteEarly = listener.beginExpansion(route: .hotKey, target: target)
        event(.keyDown, key: kVK_Delete, timestamp: 1)
        check("Backspace before explicitStart still invalidates", !listener.isCurrent(deleteEarly))

        let clickEarly = listener.beginExpansion(route: .hotKey, target: target)
        event(.leftMouseDown, timestamp: 1)
        check("mouse click before explicitStart still invalidates", !listener.isCurrent(clickEarly))

        let secureEarly = listener.beginExpansion(route: .hotKey, target: target)
        listener.processEvent(
            typeRaw: CGEventType.keyDown.rawValue, keyCode: kVK_ANSI_K,
            flagsRaw: CGEventFlags.maskCommand.rawValue, text: "k",
            eventUserData: 0, secureEventInputEnabled: true, timestamp: 1)
        check("secure-input chord before explicitStart still invalidates", !listener.isCurrent(secureEarly))

        let typedPaste = listener.beginExpansion(route: .hotKey, target: target)
        let typedChecks = focus.checks
        event(.keyDown, text: "x")
        check("ordinary typing does not query external focus", focus.checks == typedChecks)
        probe.duringDelay = nil
        let typedPasteResult = await paste(typedPaste)
        check(
            "ordinary typing invalidates pending explicit delivery",
            typedPasteResult == false && probe.pastes == 1 && !listener.isCurrent(typedPaste))

        let typedRetry = listener.beginExpansion(route: .palette, target: target)
        probe.duringDelay = { _ in event(.keyDown, text: "x") }
        let typedSelection = await selection(typedRetry)
        check(
            "ordinary typing invalidates pending explicit selection retry",
            typedSelection == nil && probe.reads == 1 && !listener.isCurrent(typedRetry))

        let deletePaste = listener.beginExpansion(route: .hotKey, target: target)
        let deleteChecks = focus.checks
        event(.keyDown, key: kVK_Delete)
        check("Backspace does not query external focus", focus.checks == deleteChecks)
        probe.duringDelay = nil
        let deletePasteResult = await paste(deletePaste)
        check(
            "Backspace invalidates pending explicit delivery",
            deletePasteResult == false && probe.pastes == 1 && !listener.isCurrent(deletePaste))

        let deleteRetry = listener.beginExpansion(route: .palette, target: target)
        probe.duringDelay = { _ in event(.keyDown, key: kVK_Delete) }
        let deleteSelection = await selection(deleteRetry)
        check(
            "Backspace invalidates pending explicit selection retry",
            deleteSelection == nil && probe.reads == 1 && !listener.isCurrent(deleteRetry))

        let clicked = listener.beginExpansion(route: .hotKey, target: target)
        probe.duringDelay = { if $0 == .milliseconds(80) { event(.leftMouseDown) } }
        let cancelled = await paste(clicked)
        check(
            "a click during the paste delay cancels even before AX reports a different field",
            cancelled == false && probe.pastes == 1 && !listener.isCurrent(clicked))

        let switched = listener.beginExpansion(route: .palette, target: target)
        probe.duringDelay = { _ in focus.field = "B" }
        let moved = await paste(switched)
        check(
            "a same-PID focus change without a tap event stops palette paste",
            moved == false && probe.pastes == 1)

        let auto = listener.beginExpansion(
            route: .keyword("!go", length: 3, generation: 1), target: target)
        let capturedAutoField = auto.focusedElement.map { CFEqual($0, "B" as NSString) } == true
        probe.duringDelay = { if $0 == .milliseconds(80) { focus.field = "A" } }
        let autoMoved = await paste(auto)
        check(
            "automatic keyword expansion captures AX field identity and cancels on same-PID switch",
            capturedAutoField && autoMoved == false && probe.pastes == 1 && !listener.isCurrent(auto))

        let retry = listener.beginExpansion(route: .hotKey, target: target)
        probe.duringDelay = { _ in focus.field = "B" }
        let stale = await selection(retry)
        check("a selection retry cannot read another field in the same PID", stale == nil && probe.reads == 1)
        let missing = listener.beginExpansion(route: .palette, target: target)
        focus.field = nil
        check("a captured field cannot degrade to PID-only validation", !listener.isCurrent(missing))

        let tabbed = listener.beginExpansion(route: .palette, target: target)
        probe.duringDelay = { _ in event(.keyDown, key: kVK_Tab) }
        let abandoned = await selection(tabbed)
        check(
            "Tab cancels a palette selection retry even without an AX identity",
            abandoned == nil && probe.reads == 1)
        let next = listener.beginExpansion(route: .palette, target: target)
        probe.duringDelay = { _ in event(.keyDown, key: kVK_Tab, tag: 123) }
        let selected = await selection(next)
        check(
            "the next request can retry in place without reviving its predecessor",
            selected == "selected" && probe.reads == 2 && !listener.isCurrent(tabbed))
    }

    private static func testPostedPasteReadWindow() async {
        let backing = NSPasteboard(name: .init("szcast-posted-paste-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let board = StubPasteboard(backing: backing)
        backing.clearContents()
        check("seed posted-paste fixture", backing.setString("original", forType: .string))
        let probe = DeliveryProbe()
        defer { probe.duringDelay = nil }
        let injector = TextInjector(
            clipboardManager: ClipboardManager(), settings: AppSettings(), pasteboard: board,
            delay: { duration in
                try Task.checkCancellation()
                probe.duringDelay?(duration)
            })
        probe.duringDelay = { duration in
            guard duration == .milliseconds(25) else { return }
            probe.reads += 1
            if board.string(forType: .string) == "loan" { probe.pastes += 1 }
        }
        func post(cancelTask: Bool, readable: Bool) async -> Bool? {
            await injector.withTemporaryPaste(
                "loan", keywordLength: 0, isValid: { probe.valid }, delete: { _ in true },
                paste: { lease in
                    // The recipient has a queued paste but has not consumed the board yet.
                    if cancelTask {
                        withUnsafeCurrentTask { task in task?.cancel() }
                    } else {
                        probe.valid = false
                    }
                    return await injector.waitForPostedPaste(
                        lease, hadPreviousState: readable, isValid: { probe.valid }
                    ) {
                        check("invalidated paste cannot query a different field", false)
                        return true
                    }
                })
        }
        let confirmed = await injector.withTemporaryPaste(
            "loan", keywordLength: 0, isValid: { probe.valid }, delete: { _ in true },
            paste: { lease in
                await injector.waitForPostedPaste(lease, hadPreviousState: true, isValid: { probe.valid }) {
                    probe.reads == 1
                }
            })
        check(
            "confirmed paste releases the loan immediately after observed landing",
            confirmed == true && probe.reads == 1 && board.string(forType: .string) == "original")
        probe.reads = 0
        probe.pastes = 0
        let stale = await post(cancelTask: false, readable: false)
        check("stale paste cannot authorize cursor work", stale == false)
        check(
            "unreadable recipient keeps its full 375 ms loan",
            probe.reads == 15 && probe.pastes == 15 && board.string(forType: .string) == "original")
        probe.valid = true
        probe.reads = 0
        probe.pastes = 0
        let task = Task { @MainActor in await post(cancelTask: true, readable: true) }
        let cancelled = await task.value
        check("cancelled delivery never confirms", task.isCancelled && cancelled == false)
        check(
            "cancelling the caller preserves the bounded read window and then restores",
            probe.reads == 80 && probe.pastes == 80 && board.string(forType: .string) == "original")
        probe.reads = 0
        probe.duringDelay = { duration in
            guard duration == .milliseconds(25) else { return }
            probe.reads += 1
            backing.clearContents()
            _ = backing.setString("foreign", forType: .string)
        }
        let lost = await post(cancelTask: false, readable: true)
        check(
            "competing copy ends the read window immediately and is never restored over",
            lost == false && probe.reads == 1 && board.string(forType: .string) == "foreign")
    }

    private static func testRestoreOwnershipReceipt() async {
        let backing = NSPasteboard(name: .init("szcast-restore-race-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let board = StubPasteboard(backing: backing)
        let injector = TextInjector(
            clipboardManager: ClipboardManager(), settings: AppSettings(), pasteboard: board,
            delay: { _ in })
        for replacement in ["new copy", "original"] {
            backing.clearContents()
            check("seed restore race", backing.setString("original", forType: .string))
            let checkpoint = injector.capturePasteboard()
            let pasted = await injector.withTemporaryPaste(
                "loan", keywordLength: 0, isValid: { checkpoint.isCurrent }, delete: { _ in true },
                paste: { _ in
                    board.afterWrite = {
                        // Competing writer runs after restore wrote, before writeObjects returns.
                        backing.clearContents()
                        _ = backing.setString(replacement, forType: .string)
                    }
                    return true
                })
            check(
                "late external write cannot authorize automatic copy, even with identical text",
                pasted == true && !checkpoint.isCurrent && board.afterWrite == nil
                    && board.string(forType: .string) == replacement)
        }
    }

    private static func testFailedRestoreRecoveryOwnership() async {
        let backing = NSPasteboard(name: .init("szcast-restore-recovery-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let board = StubPasteboard(backing: backing)
        let injector = TextInjector(
            clipboardManager: ClipboardManager(), settings: AppSettings(), pasteboard: board,
            delay: { _ in })

        backing.clearContents()
        check("seed failed-restore fixture", backing.setString("original", forType: .string))
        let lease = TemporaryPasteboardLease.begin(text: "loan", pasteboard: board)
        let clearsAfterBegin = board.clearCount
        board.writeFailuresRemaining = 1
        let firstRestore = lease?.restoreIfOwned()
        check(
            "first failed restore retains verified clear receipt and ownership",
            firstRestore == .failed && lease?.isOwned == true
                && board.clearCount == clearsAfterBegin + 1)
        let secondRestore = lease?.restoreIfOwned()
        check(
            "retry reuses verified clear receipt and restores original",
            secondRestore == .restored(changeCount: board.changeCount)
                && board.clearCount == clearsAfterBegin + 1
                && lease?.isOwned == false
                && board.string(forType: .string) == "original")

        backing.clearContents()
        check("seed bounded-retry fixture", backing.setString("original", forType: .string))
        let retryCheckpoint = injector.capturePasteboard()
        let retried = await injector.withTemporaryPaste(
            "loan", keywordLength: 0, isValid: { retryCheckpoint.isCurrent }, delete: { _ in true },
            paste: { _ in
                board.writeFailuresRemaining = 1
                return true
            })
        check(
            "transient restore write failure retries within withTemporaryPaste and advances checkpoint",
            retried == true && retryCheckpoint.isCurrent
                && board.string(forType: .string) == "original" && !injector.isDelivering)

        backing.clearContents()
        check("seed abandoned-recovery fixture", backing.setString("original", forType: .string))
        let abandonedCheckpoint = injector.capturePasteboard()
        let exhausted = await injector.withTemporaryPaste(
            "loan", keywordLength: 0, isValid: { abandonedCheckpoint.isCurrent },
            delete: { _ in true },
            paste: { _ in
                board.writeFailuresRemaining = 3
                return true
            })
        check(
            "exhausted restore retries leave the owned lease active",
            exhausted == true && injector.isDelivering && !abandonedCheckpoint.isCurrent)
        backing.clearContents()
        check("seed competing copy after failed restore", backing.setString("foreign", forType: .string))
        injector.prepareForTermination()
        check(
            "competing write after failed restore supersedes recovery without touching foreign item",
            !injector.isDelivering && !abandonedCheckpoint.isCurrent
                && board.string(forType: .string) == "foreign")
    }

    private static func testQueuedExplicitCopyDuringPostedPaste() async {
        let backing = NSPasteboard(name: .init("szcast-queued-copy-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let board = StubPasteboard(backing: backing)
        let queue = DeliveryQueue()
        let probe = DeliveryProbe()
        let settings = AppSettings()
        settings.snippetsEnabled = true
        let injector = TextInjector(
            clipboardManager: ClipboardManager(), settings: settings, deliveryQueue: queue,
            pasteboard: board,
            delay: { duration in
                if duration == .milliseconds(25) {
                    try await Task.sleep(for: .milliseconds(5))
                    probe.duringDelay?(duration)
                }
            })
        let editor = HarnessEditor(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        let target = InjectionTarget.ownEditor(editor)
        let listener = SnippetKeywordListener(
            tapController: FakeSnippetKeywordTapController(), accessibilityTrusted: { true },
            secureEventInputEnabled: { false }, currentTarget: { target }, isComposing: { false },
            syntheticEventTag: 123, logsTapFailures: false)
        listener.start(onUserActivity: { injector.cancelAutomaticExpansion() }, onMatch: { _, _, _, _ in })
        defer { listener.stop() }
        let snippet = record("/fixture/explicit.md", Snippet(name: "Explicit", text: "copied"))
        let context = SnippetTemplateEngine.ExpansionContext(
            clipboard: "fixture", selection: "", now: Date(timeIntervalSince1970: 1_000),
            calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX"),
            timeZone: .gmt)
        let result = SnippetTemplateEngine.expand(snippet, snippets: [snippet], context: context)

        backing.clearContents()
        check("seed queued-copy fixture", backing.setString("original", forType: .string))
        let staleCheckpoint = injector.capturePasteboard()
        backing.clearContents()
        check("seed post-foreign baseline", backing.setString("baseline", forType: .string))
        var boardBeforeCopy: String?
        var copyRanWhileLoanActive = false
        probe.duringDelay = { _ in
            probe.reads += 1
            if !probe.copies.isEmpty { copyRanWhileLoanActive = true }
        }
        queue.enqueue(isAutomatic: false) {
            _ = await injector.withTemporaryPaste(
                "loan", keywordLength: 0, isValid: { true }, delete: { _ in true },
                paste: { lease in
                    let checkpointB = injector.capturePasteboard()
                    let requestB = listener.beginExpansion(
                        route: .palette, target: target, copyCheckpoint: checkpointB)
                    requestB.deliver(
                        result, action: .copy, injector: injector,
                        isValid: { listener.isCurrent(requestB) },
                        copy: { text in
                            boardBeforeCopy = board.string(forType: .string)
                            probe.copies.append(text)
                            let receipt = backing.clearContents()
                            return backing.setString(text, forType: .string) ? receipt : nil
                        }, onDelivered: { probe.deliveries += 1 })
                    return await injector.waitForPostedPaste(
                        lease, hadPreviousState: true, isValid: { true }
                    ) {
                        probe.reads >= 2
                    }
                })
        }
        await injector.drain()
        check(
            "explicit copy waits for posted paste restore and advances its checkpoint",
            !copyRanWhileLoanActive && boardBeforeCopy == "baseline"
                && !staleCheckpoint.isCurrent
                && probe.copies == ["copied"] && probe.deliveries == 1
                && board.string(forType: .string) == "copied")

        backing.clearContents()
        check("seed back-to-back copy fixture", backing.setString("baseline", forType: .string))
        var sequenceCopies: [String] = []
        var sequenceDeliveries = 0
        probe.reads = 0
        queue.enqueue(isAutomatic: false) {
            _ = await injector.withTemporaryPaste(
                "loan", keywordLength: 0, isValid: { true }, delete: { _ in true },
                paste: { lease in
                    let cpB = injector.capturePasteboard()
                    let cpC = injector.capturePasteboard()
                    injector.copyThenDeliver(
                        nil, target: target, expectedKeyword: nil, keywordLength: 0,
                        isValid: { true },
                        copy: {
                            guard cpB.isCurrent else { return nil }
                            sequenceCopies.append("first")
                            let receipt = backing.clearContents()
                            return backing.setString("first", forType: .string) ? receipt : nil
                        },
                        onDelivered: { sequenceDeliveries += 1 })
                    injector.copyThenDeliver(
                        nil, target: target, expectedKeyword: nil, keywordLength: 0,
                        isValid: { true },
                        copy: {
                            guard cpC.isCurrent else { return nil }
                            sequenceCopies.append("second")
                            let receipt = backing.clearContents()
                            return backing.setString("second", forType: .string) ? receipt : nil
                        },
                        onDelivered: { sequenceDeliveries += 1 })
                    return await injector.waitForPostedPaste(
                        lease, hadPreviousState: true, isValid: { true }
                    ) {
                        probe.reads >= 2
                    }
                })
        }
        await injector.drain()
        check(
            "back-to-back queued explicit copies advance checkpoints and keep newest",
            sequenceCopies == ["first", "second"] && sequenceDeliveries == 2
                && board.string(forType: .string) == "second")

        backing.clearContents()
        check("seed foreign-after-receipt fixture", backing.setString("baseline", forType: .string))
        let receiptCpB = injector.capturePasteboard()
        let receiptCpC = injector.capturePasteboard()
        var receiptCopies: [String] = []
        injector.copyThenDeliver(
            nil, target: target, expectedKeyword: nil, keywordLength: 0,
            isValid: { true },
            copy: {
                guard receiptCpB.isCurrent else { return nil }
                receiptCopies.append("first")
                let owned = backing.clearContents()
                guard backing.setString("first", forType: .string) else { return nil }
                backing.clearContents()
                _ = backing.setString("foreign-after-copy", forType: .string)
                return owned
            })
        injector.copyThenDeliver(
            nil, target: target, expectedKeyword: nil, keywordLength: 0,
            isValid: { true },
            copy: {
                guard receiptCpC.isCurrent else { return nil }
                receiptCopies.append("second")
                let owned = backing.clearContents()
                return backing.setString("second", forType: .string) ? owned : nil
            })
        await injector.drain()
        check(
            "receipt-based advancement never adopts a foreign write racing after copy",
            receiptCopies == ["first"] && !receiptCpC.isCurrent
                && board.string(forType: .string) == "foreign-after-copy")

        backing.clearContents()
        check("seed lingering-lease copy fixture", backing.setString("original", forType: .string))
        board.writeFailuresRemaining = 0
        var lingeringCopies: [String] = []
        _ = await injector.withTemporaryPaste(
            "loan", keywordLength: 0, isValid: { true }, delete: { _ in true },
            paste: { _ in
                board.writeFailuresRemaining = 3
                return true
            })
        let lingerCpB = injector.capturePasteboard()
        let lingerCpC = injector.capturePasteboard()
        board.writeFailuresRemaining = 0
        injector.copyThenDeliver(
            nil, target: target, expectedKeyword: nil, keywordLength: 0,
            isValid: { true },
            copy: {
                guard lingerCpB.isCurrent else { return nil }
                lingeringCopies.append("first")
                let owned = backing.clearContents()
                return backing.setString("first", forType: .string) ? owned : nil
            })
        injector.copyThenDeliver(
            nil, target: target, expectedKeyword: nil, keywordLength: 0,
            isValid: { true },
            copy: {
                guard lingerCpC.isCurrent else { return nil }
                lingeringCopies.append("second")
                let owned = backing.clearContents()
                return backing.setString("second", forType: .string) ? owned : nil
            })
        await injector.drain()
        check(
            "copyThenDeliver captures beforeCopy after lingering failed restore completes",
            lingeringCopies == ["first", "second"] && board.string(forType: .string) == "second")

        backing.clearContents()
        check("seed queued copyAndPaste fixture", backing.setString("original", forType: .string))
        editor.string = ""
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        probe.reads = 0
        probe.copies = []
        probe.deliveries = 0
        boardBeforeCopy = nil
        copyRanWhileLoanActive = false
        queue.enqueue(isAutomatic: false) {
            _ = await injector.withTemporaryPaste(
                "loan", keywordLength: 0, isValid: { true }, delete: { _ in true },
                paste: { lease in
                    let checkpointC = injector.capturePasteboard()
                    let requestC = listener.beginExpansion(
                        route: .palette, target: target, copyCheckpoint: checkpointC)
                    requestC.deliver(
                        result, action: .copyAndPaste, injector: injector,
                        isValid: { listener.isCurrent(requestC) },
                        copy: { text in
                            boardBeforeCopy = board.string(forType: .string)
                            probe.copies.append(text)
                            let receipt = backing.clearContents()
                            return backing.setString(text, forType: .string) ? receipt : nil
                        }, onDelivered: { probe.deliveries += 1 })
                    return await injector.waitForPostedPaste(
                        lease, hadPreviousState: true, isValid: { true }
                    ) {
                        probe.reads >= 2
                    }
                })
        }
        await injector.drain()
        check(
            "explicit copyAndPaste waits for posted paste restore before copying and pasting",
            !copyRanWhileLoanActive && boardBeforeCopy == "original"
                && probe.copies == ["copied"] && probe.deliveries == 1
                && editor.string == "copied" && board.string(forType: .string) == "copied")

        backing.clearContents()
        check("seed foreign-intervening fixture", backing.setString("original", forType: .string))
        probe.reads = 0
        probe.copies = []
        probe.deliveries = 0
        var foreignCheckpoint: PasteboardCheckpoint?
        probe.duringDelay = { _ in
            probe.reads += 1
            if probe.reads == 1 {
                backing.clearContents()
                _ = backing.setString("foreign", forType: .string)
            }
        }
        queue.enqueue(isAutomatic: false) {
            _ = await injector.withTemporaryPaste(
                "loan", keywordLength: 0, isValid: { true }, delete: { _ in true },
                paste: { lease in
                    let checkpointD = injector.capturePasteboard()
                    foreignCheckpoint = checkpointD
                    let requestD = listener.beginExpansion(
                        route: .palette, target: target, copyCheckpoint: checkpointD)
                    requestD.deliver(
                        result, action: .copy, injector: injector,
                        isValid: { listener.isCurrent(requestD) },
                        copy: { text in
                            probe.copies.append(text)
                            let receipt = backing.clearContents()
                            return backing.setString(text, forType: .string) ? receipt : nil
                        }, onDelivered: { probe.deliveries += 1 })
                    return await injector.waitForPostedPaste(
                        lease, hadPreviousState: true, isValid: { true }
                    ) {
                        nil
                    }
                })
        }
        await injector.drain()
        check(
            "foreign write during posted paste prevents queued explicit copy from overwriting",
            probe.copies.isEmpty && probe.deliveries == 0
                && foreignCheckpoint?.isCurrent == false
                && board.string(forType: .string) == "foreign")
    }

    private static func testTerminationDrainPreservesPostedPaste() async {
        let backing = NSPasteboard(name: .init("szcast-termination-drain-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let board = StubPasteboard(backing: backing)
        let queue = DeliveryQueue()
        var windowTicks = 0
        var loanHeldDuringWindow = true
        var pastePosted = false
        var unpostedRan = false
        let injector = TextInjector(
            clipboardManager: ClipboardManager(), settings: AppSettings(), deliveryQueue: queue,
            pasteboard: board,
            delay: { duration in
                try Task.checkCancellation()
                if duration == .milliseconds(25) {
                    windowTicks += 1
                    if board.string(forType: .string) != "loan" { loanHeldDuringWindow = false }
                    try await Task.sleep(for: .milliseconds(5))
                }
            })

        backing.clearContents()
        check("seed termination-drain fixture", backing.setString("original", forType: .string))
        queue.enqueue(isAutomatic: false) {
            _ = await injector.withTemporaryPaste(
                "loan", keywordLength: 0, isValid: { true }, delete: { _ in true },
                paste: { lease in
                    pastePosted = true
                    return await injector.waitForPostedPaste(
                        lease, hadPreviousState: false, isValid: { true }
                    ) {
                        nil
                    }
                })
        }
        queue.enqueue(isAutomatic: false) {
            unpostedRan = true
        }
        var midQuitFailed = 0
        var midQuitCopied = 0
        var midQuitAutoAllowed = true
        await settle { pastePosted && windowTicks >= 1 }
        var drainStarted = false
        let drainTask = Task { @MainActor in
            drainStarted = true
            await injector.prepareForTerminationAndDrain()
        }
        await settle { drainStarted }
        midQuitAutoAllowed = injector.beginAutomaticExpansion(target: nil) != nil
        injector.copyThenDeliver(
            nil, target: nil, expectedKeyword: nil, keywordLength: 0,
            isValid: { true },
            copy: {
                midQuitCopied += 1
                let receipt = backing.clearContents()
                return backing.setString("mid-quit", forType: .string) ? receipt : nil
            },
            onFailed: { midQuitFailed += 1 })
        injector.deliver(
            InjectedText("mid-quit"), target: nil, expectedKeyword: nil, keywordLength: 0,
            automaticGeneration: nil, isValid: { true },
            onFailed: { midQuitFailed += 1 })
        await drainTask.value
        check(
            "termination drain preserves posted paste read window, restores, and cancels unposted work",
            loanHeldDuringWindow
                && (PasteConfirmationPolicy.minimumPolls...PasteConfirmationPolicy.minimumPolls + 1)
                    .contains(windowTicks)
                && !unpostedRan && board.string(forType: .string) == "original"
                && !injector.isDelivering)
        check(
            "mid-quit enqueue is rejected without bypassing termination drain",
            !midQuitAutoAllowed && midQuitCopied == 0 && midQuitFailed == 2)

        injector.cancelTerminationDrain()
        var resumedCopied = false
        injector.copyThenDeliver(
            nil, target: nil, expectedKeyword: nil, keywordLength: 0,
            isValid: { true },
            copy: {
                resumedCopied = true
                let receipt = backing.clearContents()
                return backing.setString("resumed", forType: .string) ? receipt : nil
            })
        await injector.drain()
        check(
            "cancelling termination drain re-enables copy delivery",
            resumedCopied && board.string(forType: .string) == "resumed")
    }

    private static func testAutomaticCopyOwnership() async {
        let backing = NSPasteboard(name: .init("szcast-auto-copy-\(UUID().uuidString)"))
        defer { backing.releaseGlobally() }
        let board = StubPasteboard(backing: backing)
        let probe = DeliveryProbe()
        let settings = AppSettings()
        settings.snippetsEnabled = true
        let injector = TextInjector(
            clipboardManager: ClipboardManager(), settings: settings, pasteboard: board,
            delay: { probe.duringDelay?($0) })
        let editor = HarnessEditor(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        let target = InjectionTarget.ownEditor(editor)
        let listener = SnippetKeywordListener(
            tapController: FakeSnippetKeywordTapController(), accessibilityTrusted: { true },
            secureEventInputEnabled: { false }, currentTarget: { target }, isComposing: { false },
            syntheticEventTag: 123, logsTapFailures: false)
        listener.start(onUserActivity: { injector.cancelAutomaticExpansion() }, onMatch: { _, _, _, _ in })
        defer { listener.stop() }
        let snippet = record("/fixture/auto.md", Snippet(name: "Auto", text: "result", keyword: "!go"))
        let context = SnippetTemplateEngine.ExpansionContext(
            clipboard: "fixture", selection: "", now: Date(timeIntervalSince1970: 1_000),
            calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX"),
            timeZone: .gmt)
        let result = SnippetTemplateEngine.expand(snippet, snippets: [snippet], context: context)
        func expand(_ action: SnippetDefaultAction, input: String = "!go") async {
            editor.string = input
            editor.setSelectedRange(NSRange(location: input.utf16.count, length: 0))
            guard let generation = injector.beginAutomaticExpansion(target: target) else {
                check("automatic copy starts", false)
                return
            }
            let request = listener.beginExpansion(
                route: .keyword("!go", length: 3, generation: generation), target: target,
                copyCheckpoint: injector.capturePasteboard())
            let before = probe.copies.count
            request.deliver(
                result, action: action, injector: injector, isValid: { listener.isCurrent(request) },
                copy: { text in
                    probe.copies.append(text)
                    let receipt = backing.clearContents()
                    return backing.setString(text, forType: .string) ? receipt : nil
                }, onDelivered: { probe.deliveries += 1 })
            check("no eager automatic copy", probe.copies.count == before)
            await injector.drain()
        }
        await expand(.copy, input: "!no")
        check("unmatched trigger cannot copy", probe.copies.isEmpty && editor.string == "!no")
        probe.duringDelay = { _ in listener.userActivity() }
        await expand(.copyAndPaste)
        check(
            "typing during convergence cancels both effects", probe.copies.isEmpty && editor.string == "!go")
        probe.duringDelay = { _ in
            backing.clearContents()
            _ = backing.setString("newer", forType: .string)
        }
        await expand(.copy)
        check(
            "a competing copy wins before trigger deletion",
            probe.copies.isEmpty && editor.string == "!go" && board.string(forType: .string) == "newer")
        probe.duringDelay = nil
        await expand(.copy)
        check("copy only removes the trigger", editor.string.isEmpty && probe.copies == ["result"])
        await expand(.copyAndPaste)
        check(
            "copy and paste delivers exactly once",
            editor.string == "result" && probe.copies == ["result", "result"] && probe.deliveries == 2)
    }

    private static func testDelayedKeywordRoutes(size: Int) async {
        let fixture = KeywordFixture()
        let editor = fixture.editor
        let fixed = Date(timeIntervalSince1970: 1_000)
        let listener = SnippetKeywordListener(
            tapController: FakeSnippetKeywordTapController(), accessibilityTrusted: { true },
            secureEventInputEnabled: { false }, now: { fixed },
            currentTarget: { fixture.focused ? .ownEditor(editor) : nil },
            isComposing: { fixture.composing }, syntheticEventTag: 123, logsTapFailures: false)
        defer { listener.stop() }
        let records = (0..<size).map { index in
            record(
                "/fixture/keyword-\(index).md",
                Snippet(name: "Entry \(index)", text: "A{cursor}e\u{301}", keyword: "!k\(index)."))
        }
        listener.update(records)
        let settings = AppSettings()
        settings.snippetsEnabled = true
        let injector = TextInjector(clipboardManager: ClipboardManager(), settings: settings)
        listener.start(
            onUserActivity: { injector.cancelAutomaticExpansion() },
            onMatch: { id, _, _, _ in fixture.matched.append(id) })
        func type(_ text: String) {
            listener.processEvent(
                typeRaw: CGEventType.keyDown.rawValue, keyCode: 0, flagsRaw: 0, text: text,
                eventUserData: 0, secureEventInputEnabled: false)
        }
        var samples: [Double] = []
        var expected: [StoredSnippet.ID] = []
        for step in 0..<100 {
            let index = size - 1 - step
            let trigger = "!K\(index)."
            for character in trigger.dropLast() { type(String(character)) }
            let start = DispatchTime.now().uptimeNanoseconds
            type(".")
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            let pending = listener.matchTask
            check("deferred, not consumed synchronously", pending != nil && fixture.matched == expected)
            switch step % 5 {
            case 0: expected.append(records[index].id)
            case 1: type("x")
            case 2: fixture.focused = false
            case 3: fixture.composing = true
            default: listener.invalidateExpansion()
            }
            await pending?.value
            fixture.focused = true
            fixture.composing = false
            check("only eligible delayed matches fire", fixture.matched == expected)
        }
        print("keywords=\(size) events=100 matches=\(expected.count) match_p95_ms=\(samples.sorted()[94])")
        check("exactly one in five delayed requests survives", fixture.matched.count == 20)
        type("!k0.")
        check("multi-character input is not a typed trigger", listener.matchTask == nil)
        for character in "!k0." { type(String(character)) }
        let queued = listener.matchTask
        listener.update([])
        await queued?.value
        check("removing a trigger cancels a queued callback", queued != nil && fixture.matched == expected)
        let disabled = record(
            "/fixture/off/entry.md", Snippet(name: "Off", text: "never", keyword: "!off", folder: "off"))
        listener.update([disabled], folders: [SnippetFolder(path: "off", metadata: .init(isEnabled: false))])
        for character in "!off" { type(String(character)) }
        check("disabled folders never schedule expansion", listener.matchTask == nil)
        listener.update(records)
        guard let snippet = records.first else { return }
        let target = InjectionTarget.ownEditor(editor)
        let context = SnippetTemplateEngine.ExpansionContext(
            clipboard: "fixture", selection: "", now: fixed, calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt)
        let expansion = SnippetTemplateEngine.expand(snippet, snippets: records, context: context)
        check("cursor measures a decomposed grapheme once", expansion.cursorOffsetFromEnd == 1)
        func deliver(_ request: SnippetExpansionRequest) {
            request.deliver(
                expansion, action: .paste, injector: injector,
                isValid: { listener.isCurrent(request) },
                copy: { _ in
                    check("paste must not invoke the copy route", false); return nil
                },
                onDelivered: { fixture.delivered += 1 })
        }
        func automatic() -> SnippetExpansionRequest? {
            guard let generation = injector.beginAutomaticExpansion(target: target) else { return nil }
            return listener.beginExpansion(
                route: .keyword("!k0.", length: 4, generation: generation), target: target)
        }
        func seed() {
            editor.string = "বাংলা\nहिन्दी !k0."
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        }
        seed()
        guard let keyword = automatic() else { check("automatic route starts", false); return }
        deliver(keyword)
        await injector.drain()
        let prefix = "বাংলা\nहिन्दी "
        check("only the trigger is replaced", editor.string.utf8.elementsEqual((prefix + "Ae\u{301}").utf8))
        check(
            "cursor lands before the final grapheme",
            editor.selectedRange().location == prefix.utf16.count + 1)
        seed()
        guard let stale = automatic() else { check("second keyword starts", false); return }
        deliver(stale)
        let hotKey = listener.beginExpansion(route: .hotKey, target: target)
        deliver(hotKey)
        await injector.drain()
        check(
            "hotkey cancels the queued delete",
            editor.string == prefix + "!k0.Ae\u{301}" && fixture.delivered == 2)
        seed()
        let palette = listener.beginExpansion(route: .palette, target: target)
        deliver(palette)
        await injector.drain()
        check(
            "palette never deletes a trigger",
            editor.string == prefix + "!k0.Ae\u{301}" && fixture.delivered == 3)
        seed()
        guard let queuedDelivery = automatic() else { check("queued route starts", false); return }
        deliver(queuedDelivery)
        fixture.focused = false
        await injector.drain()
        fixture.focused = true
        check(
            "losing the editor after enqueue cancels deletion and insertion",
            editor.string == prefix + "!k0." && fixture.delivered == 3)

        guard let prompt = automatic() else { check("prompt route starts", false); return }
        listener.isPromptingForArguments = true
        type("x")
        listener.isPromptingForArguments = false
        check("prompt typing does not cancel a valid request", listener.isCurrent(prompt))
        injector.cancelArgumentPrompt(automaticGeneration: prompt.automaticGeneration, target: target)
        deliver(prompt)
        await injector.drain()
        check(
            "a late result after Cancel cannot erase the trigger",
            editor.string == prefix + "!k0." && fixture.delivered == 3)

        guard let cancelled = automatic() else { check("session route starts", false); return }
        listener.isPromptingForArguments = true
        type("x")
        listener.sessionDidResign()
        listener.isPromptingForArguments = false
        listener.sessionDidBecomeActive()
        deliver(cancelled)
        await injector.drain()
        check(
            "session loss preserves the trigger",
            editor.string == prefix + "!k0." && fixture.delivered == 3)
    }

    private static func testKeywordListenerLifecycle() async {
        let permissions = FakeSnippetPermissions()
        let tap = FakeSnippetKeywordTapController()
        tap.installFailuresRemaining = 1
        let editor = HarnessEditor(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        let listener = SnippetKeywordListener(
            tapController: tap,
            accessibilityTrusted: { permissions.accessibility },
            secureEventInputEnabled: { false },
            now: { Date(timeIntervalSince1970: 1_000) },
            currentTarget: { .ownEditor(editor) }, isComposing: { false },
            syntheticEventTag: 123,
            logsTapFailures: false)
        var activityCount = 0

        listener.start(onUserActivity: { activityCount += 1 }, onMatch: { _, _, _, _ in })
        check(
            "real listener waits without permissions and does not install",
            listener.status == .needsAccessibility && tap.installCount == 0)

        permissions.accessibility = true
        listener.healthCheck()
        check(
            "real listener keeps a failed tap installation retryable",
            listener.status == .needsAccessibility
                && tap.installCount == 1
                && tap.state == .absent)
        listener.healthCheck()
        check(
            "real listener applies installation after grants arrive",
            listener.status == .active
                && tap.installCount == 2
                && tap.state == .active)

        listener.processEvent(
            typeRaw: CGEventType.keyDown.rawValue,
            keyCode: 0,
            flagsRaw: 0,
            text: "x",
            eventUserData: 0,
            secureEventInputEnabled: false)
        listener.processEvent(
            typeRaw: CGEventType.keyDown.rawValue,
            keyCode: 0,
            flagsRaw: 0,
            text: "x",
            eventUserData: 123,
            secureEventInputEnabled: false)
        check(
            "real user input invalidates pending automatic delivery while szcast events do not",
            activityCount == 1)

        listener.isPromptingForArguments = true
        for text in ["a", "b", "c", "d", "\r"] {
            listener.processEvent(
                typeRaw: CGEventType.keyDown.rawValue,
                keyCode: 0,
                flagsRaw: 0,
                text: text,
                eventUserData: 0,
                secureEventInputEnabled: false)
        }
        listener.userActivity()
        check("argument typing and Expand clicks preserve pending delivery", activityCount == 1)
        listener.isPromptingForArguments = false
        listener.userActivity()
        check("user activity cancels delivery again after the prompt", activityCount == 2)

        listener.start(onUserActivity: { activityCount += 1 }, onMatch: { _, _, _, _ in })
        check(
            "real listener repeated start does not install a second tap",
            listener.status == .active && tap.installCount == 2)

        let snippet = record(
            "/tmp/argument-listener.md", Snippet(name: "Test", text: "{argument}", keyword: "#test"))
        listener.update([snippet])
        var matches = 0
        listener.start(onUserActivity: { activityCount += 1 }, onMatch: { _, _, _, _ in matches += 1 })
        func typeKeyword() {
            for character in "#test" {
                listener.processEvent(
                    typeRaw: CGEventType.keyDown.rawValue, keyCode: 0, flagsRaw: 0,
                    text: String(character), eventUserData: 0, secureEventInputEnabled: false)
            }
        }
        typeKeyword()
        check("keyword callbacks run after the triggering event returns", matches == 0)
        try? await Task.sleep(for: .milliseconds(10))
        check("a queued keyword match is delivered", matches == 1)
        typeKeyword()
        listener.userActivity()
        try? await Task.sleep(for: .milliseconds(10))
        check("activity cancels a match before its callback runs", matches == 1)
        listener.isPromptingForArguments = true
        typeKeyword()
        listener.isPromptingForArguments = false
        try? await Task.sleep(for: .milliseconds(10))
        check("argument text cannot trigger nested expansion", matches == 1)

        tap.state = .disabled
        listener.healthCheck()
        check(
            "real listener applies tap re-enable and returns active",
            listener.status == .active
                && tap.reenableCount == 1
                && tap.state == .active)

        tap.reenableSucceeds = false
        tap.state = .disabled
        listener.healthCheck()
        check(
            "real listener recreates a tap when re-enable fails",
            listener.status == .active
                && tap.tearDownCount >= 1
                && tap.installCount == 3)
        tap.reenableSucceeds = true

        permissions.accessibility = false
        listener.healthCheck()
        check(
            "real listener tears down synchronously on permission revocation",
            listener.status == .needsAccessibility && tap.state == .absent)

        permissions.accessibility = true
        listener.healthCheck()
        check(
            "real listener reinstalls after permission regrant",
            listener.status == .active && tap.state == .active)

        listener.stop()
        check(
            "real listener stop is authoritative",
            listener.status == .off && tap.state == .absent)
        listener.start(onUserActivity: { activityCount += 1 }, onMatch: { _, _, _, _ in })
        listener.stop()
        check(
            "real listener rapid on and off leaves no tap",
            listener.status == .off && tap.state == .absent)

        permissions.accessibility = false
        listener.start(onUserActivity: { activityCount += 1 }, onMatch: { _, _, _, _ in matches += 1 })
        typeKeyword()
        permissions.accessibility = true
        listener.healthCheck()
        typeKeyword()
        await listener.matchTask?.value
        let afterGrant = matches
        typeKeyword()
        let pendingMatch = listener.matchTask
        permissions.accessibility = false
        listener.healthCheck()
        permissions.accessibility = true
        listener.healthCheck()
        await pendingMatch?.value
        check(
            "only fresh keywords expand after grant and regrant",
            afterGrant == 2 && matches == 2)
        listener.stop()
    }

    private static func record(_ path: String, _ snippet: Snippet) -> StoredSnippet {
        let source = SnippetMarkdownSerializer.serialize(snippet)
        return StoredSnippet(
            fileURL: URL(fileURLWithPath: path),
            snippet: snippet,
            sourceRevision: SnippetSourceRevision(content: source))
    }

    private static func expectParseError(_ description: String, content: String, fileURL: URL) {
        do {
            _ = try SnippetMarkdownSerializer.parse(content: content, fileURL: fileURL)
            check(description, false)
        } catch let error as SnippetMarkdownSerializer.ParseError {
            check(description, error.localizedDescription.contains(fileURL.path))
        } catch {
            check(description, false)
        }
    }

    // The same budget a fixed sleep spent, but a prompt watcher costs milliseconds of it.
    private static func settle(
        within timeout: Duration = .milliseconds(500),
        until condition: () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func testSnippetSearchContentAndFuzzy() {
        let s1 = record(
            "/tmp/s1.md",
            Snippet(
                name: "Meeting Notes",
                text: "Team sync notes and action items for Friday.",
                keyword: "!meet", folder: "Work"))
        let s2 = record("/tmp/s2.md", Snippet(name: "Shrug Emoji", text: "¯\\_(ツ)_/¯", keyword: "!shrug"))
        let s3 = record(
            "/tmp/s3.md",
            Snippet(
                name: "API Request",
                text:
                    "curl -X POST https://api.service.com/v1/auth -H 'Content-Type: application/json'"
                    + " -d '{\"token\": \"secret\"}'",
                keyword: "!curl", folder: "Development"))
        let s4 = record(
            "/tmp/s4.md",
            Snippet(
                name: "Diet Plan",
                text: "Eat a banana and drink green tea every morning.",
                isPinned: true))
        let s5 = record(
            "/tmp/s5.md",
            Snippet(
                name: "Architecture Blueprint",
                text: "Microservices design and database sharding principles.",
                isPinned: false))

        let all = [s1, s2, s3, s4, s5]

        // 1. Empty or whitespace query returns original order
        check("empty query returns all records", SnippetSearch.rank(all, for: "").count == 5)
        check("whitespace query returns all records", SnippetSearch.rank(all, for: "   ").count == 5)

        // 2. Exact and prefix name search
        let matchMeeting = SnippetSearch.rank(all, for: "Meeting Notes")
        check("exact name match finds s1 first", matchMeeting.first?.id == s1.id)

        let matchMeet = SnippetSearch.rank(all, for: "Meet")
        check("prefix name match finds s1", matchMeet.contains(where: { $0.id == s1.id }))

        // 3. Substring name search (fuzzy subsequence removed)
        let matchMtg = SnippetSearch.rank(all, for: "mtg")
        check("fuzzy name match 'mtg' yields empty results", matchMtg.isEmpty)

        let matchArch = SnippetSearch.rank(all, for: "arch")
        check("prefix name match 'arch' matches 'Architecture Blueprint'", matchArch.first?.id == s5.id)

        // 4. Keyword exact and substring search
        let matchShrug = SnippetSearch.rank(all, for: "!shrug")
        check("exact keyword match finds s2", matchShrug.first?.id == s2.id)

        let matchShrugFuzzy = SnippetSearch.rank(all, for: "shrg")
        check("fuzzy keyword match 'shrg' yields empty results", matchShrugFuzzy.isEmpty)

        // 5. Snippet content / body search
        // Query "banana" is only in s4 text (name is "Diet Plan")
        let matchBanana = SnippetSearch.rank(all, for: "banana")
        check("content search finds snippet by body word", matchBanana.first?.id == s4.id)

        // Query "action items" is in s1 body text
        let matchActionItems = SnippetSearch.rank(all, for: "action items")
        check("content search finds snippet by body phrase", matchActionItems.contains(where: { $0.id == s1.id }))

        // Query "sharding" is only in s5 body
        let matchSharding = SnippetSearch.rank(all, for: "sharding")
        check("content search finds snippet by technical keyword in body", matchSharding.first?.id == s5.id)

        // Query "curl -X POST" is in s3 body
        let matchCurlPost = SnippetSearch.rank(all, for: "curl -X POST")
        check("content search finds snippet by code content", matchCurlPost.contains(where: { $0.id == s3.id }))

        // 6. Multi-term cross search (one term in title, one term in body)
        let matchCross = SnippetSearch.rank(all, for: "Meeting Friday")
        check("multi-term cross search matches title and body", matchCross.first?.id == s1.id)

        // 7. Fuzzy word search in content body
        // "microserv" is a prefix/fuzzy match of "Microservices" in s5 body
        let matchMicro = SnippetSearch.rank(all, for: "microserv")
        check("fuzzy content search matches word prefix in body", matchMicro.contains(where: { $0.id == s5.id }))

        // 8. Ranking priority: Exact name match ranks above content match
        let sContentMeeting = record("/tmp/s6.md", Snippet(name: "Random Note", text: "Discussed in yesterday's meeting."))
        let rankedPriority = SnippetSearch.rank([sContentMeeting, s1], for: "Meeting")
        check("name match ranks above body content match", rankedPriority.first?.id == s1.id)

        // 9. Pinned items partitioned at the top
        // s4 is pinned. Searching a term that matches s4 body keeps pinned at top
        let pinnedSearch = SnippetSearch.rank(all, for: "banana")
        check("pinned snippet remains at top of result group", pinnedSearch.first?.snippet.isPinned == true)

        // 10. Non-matching query returns empty results
        let noMatch = SnippetSearch.rank(all, for: "nonexistent_term_987654321")
        check("unmatched query yields empty results", noMatch.isEmpty)

        // 11. Non-substring queries do not match (fuzzy search removed)
        // "bnn" is not a substring of "banana", so it must return empty
        let matchBnn = SnippetSearch.rank(all, for: "bnn")
        check("fuzzy subsequence 'bnn' yields empty results", matchBnn.isEmpty)

        // "shrdng" is not a substring of "sharding", so it must return empty
        let matchShrdng = SnippetSearch.rank(all, for: "shrdng")
        check("fuzzy subsequence 'shrdng' yields empty results", matchShrdng.isEmpty)

        // Fuzzy subsequence on title ('dtpln' for 'Diet Plan') is also rejected
        let matchTitleFuzzy = SnippetSearch.rank(all, for: "dtpln")
        check("fuzzy title subsequence 'dtpln' yields empty results", matchTitleFuzzy.isEmpty)

        // 12. Symbol and unicode content body matching
        let matchTsu = SnippetSearch.rank(all, for: "ツ")
        check("unicode symbol search 'ツ' finds shrug emoji s2", matchTsu.first?.id == s2.id)

        // 13. Multi-term fuzzy body matching
        let matchMultiBody = SnippetSearch.rank(all, for: "green banana")
        check("multi-term body search finds s4", matchMultiBody.first?.id == s4.id)

        let matchCurlAuth = SnippetSearch.rank(all, for: "curl auth")
        check("multi-term code body search finds s3", matchCurlAuth.first?.id == s3.id)

        // 14. Snippet excerpt extraction
        let excerptSingle = SnippetSearch.excerpt(for: "  Hello World\nLine 2")
        check("excerpt captures first non-empty line trimmed", excerptSingle == "Hello World")
        let excerptMulti = SnippetSearch.excerpt(for: "\n\n   curl -X POST   https://api.com  \nLine 2")
        check("excerpt collapses consecutive spaces", excerptMulti == "curl -X POST https://api.com")
    }

    private static func testNestedFoldersMetadataAndMove() async throws {
        // 1. Path normalization & 3-level depth limit
        check("validated allows 3 folder levels", SnippetFolderPath.validated("Work/Clients/Q4") == "Work/Clients/Q4")
        check("validated rejects 4 folder levels", SnippetFolderPath.validated("A/B/C/D") == nil)
        check("validated rejects dot components", SnippetFolderPath.validated("Work/.hidden") == nil)
        check("validated rejects traversal", SnippetFolderPath.validated("Work/../Etc") == nil)
        check("sanitized caps imported groups to 3 levels", SnippetFolderPath.sanitized("A/B/C/D") == "A/B/C")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "szcast-snippet-folders-\(UUID().uuidString)",
            isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let repo = SnippetRepository(
            bundleIdentifier: "com.example.folders",
            applicationSupportRoot: root)

        // 2. Create 3-level nested folders & metadata
        let work = try repo.createFolder(
            path: "Work",
            metadata: SnippetFolderMetadata(isEnabled: true, keywordPrefix: "!", icon: "briefcase"))
        let dev = try repo.createFolder(
            path: "Work/Dev",
            metadata: SnippetFolderMetadata(isEnabled: true, keywordPrefix: "g", icon: "terminal"))
        let git = try repo.createFolder(
            path: "Work/Dev/Git",
            metadata: SnippetFolderMetadata(isEnabled: true, keywordPrefix: nil, icon: nil))
        check("created 3-level folder paths match", work.depth == 1 && dev.depth == 2 && git.depth == 3)

        do {
            _ = try repo.createFolder(path: "Work/Dev/Git/TooDeep")
            check("creating level 4 folder is rejected", false)
        } catch SnippetRepository.RepositoryError.invalidFolderPath {
            check("creating level 4 folder is rejected", true)
        }

        // 3. Create snippet inside level-3 folder & verify directory-first storage
        let commit = try repo.create(
            Snippet(name: "Git Commit", text: "git commit -m \"{argument name=Message}\"", keyword: "co", folder: "Work/Dev/Git"))
        check(
            "snippet file lands inside nested level-3 directory",
            commit.fileURL.path.hasSuffix("/Work/Dev/Git/git-commit.md"))

        let snapshot1 = try repo.load()
        check("load discovers all 3 folders and nested snippet", snapshot1.folders.count == 3 && snapshot1.records.count == 1)
        let foldersByPath = SnippetFolderPolicy.foldersByPath(from: snapshot1.folders)
        check(
            "ancestor keyword prefixes compose top-down",
            SnippetFolderPolicy.effectiveKeyword(for: commit.snippet, foldersByPath: foldersByPath) == "!gco")

        // 4. Search matches effective prefixed keyword & raw keyword
        let prefixHits = SnippetSearch.rank(snapshot1.records, foldersByPath: foldersByPath, for: "!gco")
        check("search matches composed folder prefix + keyword", prefixHits.map(\.id) == [commit.id])

        // 5. Moving snippet to another folder migrates path and removes old file
        var movedSnippet = commit.snippet
        movedSnippet.folder = "Work"
        let moved = try repo.save(
            movedSnippet,
            fileURL: commit.fileURL,
            expectedRevision: commit.sourceRevision)
        check(
            "saving with a new folder moves the file on disk",
            moved.id != commit.id && moved.fileURL.path.hasSuffix("/Work/git-commit.md")
                && !fm.fileExists(atPath: commit.fileURL.path))

        // 6. Store tracks moved IDs, effective disablement, rename, and folder deletion
        let store = SnippetsStore(repository: repo)
        var recordedMoves: [(oldID: StoredSnippet.ID, newID: StoredSnippet.ID)] = []
        store.onSnippetIDsMoved = { moves in recordedMoves.append(contentsOf: moves) }
        await store.start()
        defer { store.stop() }

        check("store loads 3 folders", store.folders.count == 3)
        check("store reports 1 enabled snippet in Work subtree", store.snippetCount(in: "Work") == 1)
        check("store reports 2 subfolders under Work", store.subfolderCount(in: "Work") == 2)

        _ = try await store.updateFolderMetadata(
            SnippetFolderMetadata(isEnabled: false, keywordPrefix: "!", icon: "briefcase"),
            at: "Work")
        check(
            "disabling parent folder disables child folders and snippets",
            !store.isFolderEffectivelyEnabled("Work/Dev/Git")
                && !store.isSnippetEffectivelyEnabled(moved))
        check("disabled folder snippets vanish from browser search", store.browserRows(matching: "Git").isEmpty)

        _ = try await store.updateFolderMetadata(
            SnippetFolderMetadata(isEnabled: true, keywordPrefix: "!", icon: "briefcase"),
            at: "Work")
        check("re-enabling parent folder restores browser visibility", store.browserRows(matching: "Git").count == 1)

        _ = try await store.renameFolder(from: "Work", to: "Company")
        check(
            "renaming folder migrates snippet IDs",
            recordedMoves.count == 1 && recordedMoves[0].oldID == moved.id
                && recordedMoves[0].newID.hasSuffix("/Company/git-commit.md"))
        check("renamed folder preserves child folders", store.folder(at: "Company/Dev/Git") != nil)

        try await store.deleteFolder(at: "Company")
        check("deleting folder removes folder and all nested snippets", store.folders.isEmpty && store.snippets.isEmpty)
    }

    private static func check(_ description: String, _ condition: @autoclosure () -> Bool) {
        if condition() {
            print("PASS  \(description)")
            passes += 1
        } else {
            print("FAIL  \(description)")
            failures += 1
        }
    }
}

@MainActor
private final class StubPasteboard: PasteboardAccess {
    let backing: NSPasteboard
    var writeFailuresRemaining = 0
    var afterWrite: (() -> Void)?
    private(set) var clearCount = 0

    init(backing: NSPasteboard) {
        self.backing = backing
    }

    var changeCount: Int { backing.changeCount }
    var pasteboardItems: [NSPasteboardItem]? { backing.pasteboardItems }

    @discardableResult
    func clearContents() -> Int {
        clearCount += 1
        return backing.clearContents()
    }

    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        if writeFailuresRemaining > 0 {
            writeFailuresRemaining -= 1
            return false
        }
        guard backing.writeObjects(objects) else { return false }
        let hook = afterWrite
        afterWrite = nil
        hook?()
        return true
    }

    func replaceObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        clearContents()
        return objects.isEmpty || writeObjects(objects)
    }

    func string(forType type: NSPasteboard.PasteboardType) -> String? {
        backing.string(forType: type)
    }

    func data(forType type: NSPasteboard.PasteboardType) -> Data? {
        backing.data(forType: type)
    }
}

@MainActor
final class ClipboardManager {
    static let internalType = NSPasteboard.PasteboardType("com.sauravsz.szcast.internal")
    func prepareForSzcastPasteboardMutation() {}
    private(set) var pauses = 0
    private(set) var syncedWhilePaused = false
    func synchronizeAfterSzcastPasteboardMutation(changeCount: Int) {
        syncedWhilePaused = pauses > 0
    }
    func pauseCapture() { pauses += 1 }
    func resumeCapture() { pauses -= 1 }
}

@MainActor
final class AppSettings {
    var snippetsEnabled = false
    var dictationPasteMode = DictationPasteMode.allAtOnce
}

enum Permissions {
    static func ensureAccessibility() -> Bool { false }
    static func isAccessibilityTrusted() -> Bool { false }
}

enum Paster {
    static let szcastEventTag: Int64 = 0x54494E59
    @MainActor static func postCommandV(toPid pid: pid_t? = nil) {}
    @MainActor static func postCommandC(toPid pid: pid_t? = nil) {}
}

/// Deterministic `{uuid}` source; the lock is why it is `@unchecked Sendable`.
private final class UUIDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> String {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return "uuid-\(count)"
    }
}

@MainActor
private final class FakeSnippetPermissions {
    var accessibility = false
}

@MainActor
private final class FakeSnippetKeywordTapController: SnippetKeywordTapControlling {
    var state: SnippetKeywordLifecyclePolicy.TapState = .absent
    var installFailuresRemaining = 0
    var reenableSucceeds = true
    private(set) var installCount = 0
    private(set) var reenableCount = 0
    private(set) var tearDownCount = 0

    func install(listener: SnippetKeywordListener) -> Bool {
        installCount += 1
        if installFailuresRemaining > 0 {
            installFailuresRemaining -= 1
            state = .absent
            return false
        }
        state = .active
        return true
    }

    func reenable() -> Bool {
        reenableCount += 1
        state = reenableSucceeds ? .active : .disabled
        return reenableSucceeds
    }

    func tearDown() {
        tearDownCount += 1
        state = .absent
    }
}

/// Stands in for `NoteTextView`: the conformance is the whole opt-in.
private final class HarnessEditor: NSTextView, InjectableTextView {}
