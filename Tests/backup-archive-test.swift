import AppleArchive
import Foundation
import System

/// Compiles the shipped bundle and archive layer, so a `.szcast` can't quietly change shape.
@main
@MainActor
struct BackupArchiveTest {
    static var failures = 0

    static func check(_ description: String, _ condition: @autoclosure () -> Bool) {
        if condition() {
            print("PASS  \(description)")
        } else {
            print("FAIL  \(description)")
            failures += 1
        }
    }

    /// UUID-suffixed, per docs/testing.md: harnesses run in parallel against the real system.
    static func scratch() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("backup-archive-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func main() {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }

        roundTrip(in: root)
        clipboardLines(in: root)
        noAbsolutePathsEscape(in: root)
        formatGuard(in: root)
        rejectsGarbage(in: root)
        refusesTraversal(in: root)
        refusesSymbolicLinks(in: root)
        refusesHardLinksAndZipBombs(in: root)
        validatesManifestAndBundleFields(in: root)
        categoriesAreComplete()
        staging()
        nestedDocumentsAndSymlinkContainment(in: root)
        clipboardStreamingValidationAndSymlinks(in: root)
        learningRoundTripAndSymlinks(in: root)
        notesDocumentTitleFlattening()

        print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Round trip

    static func roundTrip(in root: URL) {
        let source = root.appendingPathComponent("seal")
        let bundle = BackupBundle(root: source)
        try? bundle.prepare(BackupCategory.all)

        // A binary blob, so a wrong keyset or a text-only path shows up as corruption.
        let png = Data((0..<200_000).map { UInt8($0 % 251) })
        try? bundle.write(png, to: bundle.clipboardImagesDirectory.appendingPathComponent("a.png"))
        _ = try? bundle.writeDocument(
            title: "Café — notes/with:separators", extension: "md", contents: "héllo\nwörld",
            in: bundle.notesDirectory)
        try? bundle.write(Data(), to: bundle.snippetsDirectory.appendingPathComponent("empty.md"))
        let manifest = BackupManifest(
            appVersion: "1.2.3", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            counts: ["clipboard": 1, "notes": 1])
        try? bundle.writeManifest(manifest)

        let archive = root.appendingPathComponent("out.szcast")
        let opened = root.appendingPathComponent("open")
        do {
            try BackupArchive.seal(directory: source, into: archive)
            try BackupArchive.open(file: archive, into: opened)
        } catch {
            check("seal and open succeed (\(error))", false)
            return
        }

        let reopened = BackupBundle(root: opened)
        check(
            "a binary blob survives the round trip",
            (try? Data(
                contentsOf: reopened.clipboardImagesDirectory.appendingPathComponent("a.png")))
                == png)
        let notes = reopened.documents(in: reopened.notesDirectory, extension: "md")
        check("a note with separators and non-ASCII survives", notes.first?.contents == "héllo\nwörld")
        check(
            "a title's path separators never become directories",
            notes.first.map { !$0.name.contains("/") } ?? false)
        check(
            "a zero-byte file survives",
            reopened.documents(
                in: reopened.snippetsDirectory, extension: "md"
            ).first?.contents == "")
        let decoded = try? reopened.readManifest()
        check("the manifest round trips", decoded == manifest)
        check("an absent category reads as absent", decoded?.categories == [.clipboard, .notes])
        check("a present category keeps its count", decoded?.count(.clipboard) == 1)
        check("an absent category counts zero", decoded?.count(.snippets) == 0)

        // Ownership must not travel: the extract belongs to whoever opened it.
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: reopened.clipboardImagesDirectory.appendingPathComponent("a.png").path)
        check(
            "the extracted file is owned by the current user",
            (attributes?[.ownerAccountID] as? NSNumber)?.uint32Value == getuid())
    }

    // MARK: - Clipboard

    static func clipboardLines(in root: URL) {
        let bundle = BackupBundle(root: root.appendingPathComponent("clips"))
        try? bundle.prepare([.clipboard])
        let items = [
            BackupClipboardItem(
                kind: .text, text: "one\ntwo\nthree", imageName: nil,
                createdAt: Date(timeIntervalSince1970: 10), sourceBundleID: "com.apple.Safari",
                pinnedAt: nil),
            BackupClipboardItem(
                kind: .text, text: "carriage\r\nreturn", imageName: nil,
                createdAt: Date(timeIntervalSince1970: 20), sourceBundleID: nil,
                pinnedAt: Date(timeIntervalSince1970: 25)),
            BackupClipboardItem(
                kind: .image, text: nil, imageName: "b.png",
                createdAt: Date(timeIntervalSince1970: 30), sourceBundleID: nil, pinnedAt: nil)
        ]
        if let writer = try? bundle.clipboardWriter() {
            for item in items { try? writer.write(item) }
        }

        check("every clip round trips through JSONL", Array(bundle.clipboardItems()) == items)

        // The invariant the line splitting rests on: a newline in a clip is escaped, never raw.
        let raw = (try? Data(contentsOf: bundle.clipboardItemsURL)) ?? Data()
        check(
            "one line per clip, whatever the clip contains",
            raw.split(separator: 0x0A, omittingEmptySubsequences: true).count == items.count)
    }

    /// The analogue of settings-backup-test's `snippetsEnabled` check: this file leaves the Mac.
    static func noAbsolutePathsEscape(in root: URL) {
        let bundle = BackupBundle(root: root.appendingPathComponent("paths"))
        try? bundle.prepare([.clipboard])
        let item = BackupClipboardItem(
            kind: .image, text: nil, imageName: "c.png", createdAt: Date(), sourceBundleID: nil,
            pinnedAt: nil)
        if let writer = try? bundle.clipboardWriter() { try? writer.write(item) }
        let raw = (try? Data(contentsOf: bundle.clipboardItemsURL)) ?? Data()
        let text = String(bytes: raw, encoding: .utf8) ?? ""
        check("no home directory leaks into the file", !text.contains("/Users"))
        check("no image path leaks into the file", !text.contains("/Library"))
    }

    // MARK: - Guards

    static func formatGuard(in root: URL) {
        for offset in [-1, 1] {
            let bundle = BackupBundle(root: root.appendingPathComponent("format\(offset)"))
            try? bundle.prepare([])
            var manifest = BackupManifest(appVersion: "1", createdAt: Date(), counts: [:])
            manifest.format = BackupManifest.currentFormat + offset
            try? bundle.writeManifest(manifest)
            do {
                _ = try bundle.readManifest()
                check("a format of \(manifest.format) is refused", false)
            } catch {
                check(
                    "a format of \(manifest.format) is refused by the same error",
                    error == .unsupportedFormat(found: manifest.format))
                check(
                    "the refusal names the format it found",
                    error.errorDescription?.contains("\(manifest.format)") == true)
            }
        }
    }

    static func rejectsGarbage(in root: URL) {
        let file = root.appendingPathComponent("garbage.szcast")
        try? Data("not an archive".utf8).write(to: file)
        let into = root.appendingPathComponent("garbage-out")
        do {
            try BackupArchive.open(file: file, into: into)
            check("a non-archive is refused", false)
        } catch {
            check("a non-archive is refused", true)
        }

        let empty = BackupBundle(root: root.appendingPathComponent("empty"))
        try? empty.prepare([])
        do {
            _ = try empty.readManifest()
            check("a bundle with no manifest is refused", false)
        } catch {
            check("a bundle with no manifest is refused", error == .unreadable)
        }
    }

    /// A hostile archive must not write outside the directory the caller chose.
    static func refusesTraversal(in root: URL) {
        // Header-by-header: `writeDirectoryContents` refuses to emit the `..` path we need here.
        let archive = root.appendingPathComponent("evil.szcast")
        let payload = Data("escaped".utf8)
        guard
            let destination = ArchiveByteStream.fileStream(
                path: FilePath(archive.path), mode: .writeOnly, options: [.create, .truncate],
                permissions: FilePermissions(rawValue: 0o600)),
            let compressor = ArchiveByteStream.compressionStream(
                using: .lzfse, writingTo: destination)
        else {
            check("the traversal fixture can be built", false)
            return
        }
        do {
            try ArchiveStream.withEncodeStream(writingTo: compressor) { encoder in
                let header = ArchiveHeader()
                header.append(
                    .uint(
                        key: ArchiveHeader.FieldKey("TYP"),
                        value: UInt64(ArchiveHeader.EntryType.regularFile.rawValue)))
                header.append(
                    .string(key: ArchiveHeader.FieldKey("PAT"), value: "../escape.txt"))
                header.append(.uint(key: ArchiveHeader.FieldKey("MOD"), value: 0o644))
                header.append(
                    .blob(key: ArchiveHeader.FieldKey("DAT"), size: UInt64(payload.count)))
                try encoder.writeHeader(header)
                try payload.withUnsafeBytes { buffer in
                    try encoder.writeBlob(key: ArchiveHeader.FieldKey("DAT"), from: buffer)
                }
            }
            try compressor.close()
            try destination.close()
        } catch {
            check("the traversal fixture can be built (\(error))", false)
            return
        }

        let into = root.appendingPathComponent("evil-out", isDirectory: true)
        try? BackupArchive.open(file: archive, into: into)
        let escaped = root.appendingPathComponent("escape.txt")
        check(
            "an entry naming `..` never lands outside the destination",
            !FileManager.default.fileExists(atPath: escaped.path))
    }

    /// A link entry names no `..` at all, and reading through it would leave the extract.
    static func refusesSymbolicLinks(in root: URL) {
        let archive = root.appendingPathComponent("linked.szcast")
        guard
            let destination = ArchiveByteStream.fileStream(
                path: FilePath(archive.path), mode: .writeOnly, options: [.create, .truncate],
                permissions: FilePermissions(rawValue: 0o600)),
            let compressor = ArchiveByteStream.compressionStream(
                using: .lzfse, writingTo: destination)
        else {
            check("the symlink fixture can be built", false)
            return
        }
        do {
            try ArchiveStream.withEncodeStream(writingTo: compressor) { encoder in
                let header = ArchiveHeader()
                // 76 is `L`; the Swift overlay names no symbolic-link case to spell it with.
                header.append(.uint(key: ArchiveHeader.FieldKey("TYP"), value: 76))
                header.append(.string(key: ArchiveHeader.FieldKey("PAT"), value: "notes"))
                header.append(
                    .string(key: ArchiveHeader.FieldKey("LNK"), value: root.path))
                header.append(.uint(key: ArchiveHeader.FieldKey("MOD"), value: 0o777))
                try encoder.writeHeader(header)
            }
            try compressor.close()
            try destination.close()
        } catch {
            check("the symlink fixture can be built (\(error))", false)
            return
        }

        let into = root.appendingPathComponent("linked-out", isDirectory: true)
        do {
            try BackupArchive.open(file: archive, into: into)
            check("an archive carrying a symlink is refused", false)
        } catch {
            check(
                "an archive carrying a symlink is refused",
                error as? BackupArchive.ArchiveError == .cannotRead)
        }
    }

    static func refusesHardLinksAndZipBombs(in root: URL) {
        let hardlinkArchive = root.appendingPathComponent("hardlink.szcast")
        if let dest = ArchiveByteStream.fileStream(
            path: FilePath(hardlinkArchive.path), mode: .writeOnly,
            options: [.create, .truncate], permissions: FilePermissions(rawValue: 0o600)),
            let comp = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: dest)
        {
            try? ArchiveStream.withEncodeStream(writingTo: comp) { encoder in
                let header = ArchiveHeader()
                header.append(.uint(key: ArchiveHeader.FieldKey("TYP"), value: 70))
                header.append(.string(key: ArchiveHeader.FieldKey("PAT"), value: "a.txt"))
                header.append(.uint(key: ArchiveHeader.FieldKey("HLC"), value: 1))
                header.append(.uint(key: ArchiveHeader.FieldKey("MOD"), value: 0o644))
                try encoder.writeHeader(header)
            }
            try? comp.close()
            try? dest.close()
            let hardlinkOut = root.appendingPathComponent("hardlink-out", isDirectory: true)
            do {
                try BackupArchive.open(file: hardlinkArchive, into: hardlinkOut)
                check("an archive carrying a hardlink cluster is refused", false)
            } catch {
                check(
                    "an archive carrying a hardlink cluster is refused",
                    error as? BackupArchive.ArchiveError == .cannotRead)
            }
        }

        let overflowArchive = root.appendingPathComponent("overflow.szcast")
        if let dest = ArchiveByteStream.fileStream(
            path: FilePath(overflowArchive.path), mode: .writeOnly,
            options: [.create, .truncate], permissions: FilePermissions(rawValue: 0o600)),
            let comp = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: dest)
        {
            try? ArchiveStream.withEncodeStream(writingTo: comp) { encoder in
                let header = ArchiveHeader()
                header.append(.uint(key: ArchiveHeader.FieldKey("TYP"), value: 70))
                header.append(.string(key: ArchiveHeader.FieldKey("PAT"), value: "bomb.bin"))
                header.append(.uint(key: ArchiveHeader.FieldKey("MOD"), value: 0o644))
                header.append(.uint(key: ArchiveHeader.FieldKey("SIZ"), value: UInt64.max))
                try encoder.writeHeader(header)
            }
            try? comp.close()
            try? dest.close()
            let overflowOut = root.appendingPathComponent("overflow-out", isDirectory: true)
            do {
                try BackupArchive.open(file: overflowArchive, into: overflowOut)
                check("an archive claiming UInt64.max bytes is refused overflow-safely", false)
            } catch {
                check(
                    "an archive claiming UInt64.max bytes is refused overflow-safely",
                    error as? BackupArchive.ArchiveError == .cannotRead)
            }
        }

        let validArchive = root.appendingPathComponent("out.szcast")
        let tightOut = root.appendingPathComponent("tight-out", isDirectory: true)
        do {
            try BackupArchive.open(file: validArchive, into: tightOut, maxExtractedBytes: 1024)
            check("an archive exceeding maxExtractedBytes is refused", false)
        } catch {
            check(
                "an archive exceeding maxExtractedBytes is refused",
                error as? BackupArchive.ArchiveError == .cannotRead)
        }
    }

    static func validatesManifestAndBundleFields(in root: URL) {
        let negBundle = BackupBundle(root: root.appendingPathComponent("neg-counts"))
        try? negBundle.prepare([])
        try? negBundle.writeManifest(
            BackupManifest(appVersion: "1", createdAt: Date(), counts: ["clipboard": -1]))
        do {
            _ = try negBundle.readManifest()
            check("a manifest with negative counts is refused", false)
        } catch {
            check("a manifest with negative counts is refused", error == .unreadable)
        }

        let corruptLearning = BackupBundle(root: root.appendingPathComponent("corrupt-learning"))
        try? corruptLearning.prepare([.learning])
        try? corruptLearning.write(Data("{bad json".utf8), to: corruptLearning.learningURL(.ranking))
        do {
            _ = try corruptLearning.decodeLearningIfPresent(
                .ranking, as: [String: String].self)
            check("corrupt learning JSON throws instead of silently returning nil", false)
        } catch {
            check("corrupt learning JSON throws instead of silently returning nil", true)
        }

        check("dot-prefixed unsafe names are rejected", !BackupBundle.isSafeName(".hidden"))
        check("sanitized strips leading dots and whitespace", BackupBundle.sanitized(".. foo") == "foo")
    }

    // MARK: - Declarations

    /// The tripwire for adding a case and forgetting the layout or the picker.
    static func categoriesAreComplete() {
        var subpaths: Set<String> = []
        for category in BackupCategory.allCases {
            let descriptor = category.descriptor
            check("\(category.rawValue) has a label", !descriptor.label.isEmpty)
            check("\(category.rawValue) has a symbol", !descriptor.symbol.isEmpty)
            if !descriptor.subpath.isEmpty {
                check(
                    "\(category.rawValue)'s subpath is its own",
                    subpaths.insert(descriptor.subpath)
                        .inserted)
            }
        }
        check("every case is offered", BackupCategory.all.count == BackupCategory.allCases.count)
        check(
            "ordering follows declaration order",
            BackupCategory.ordered(BackupCategory.all) == BackupCategory.allCases)
    }

    static func staging() {
        let base = scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        guard let staging = try? BackupStaging(base: base) else {
            check("staging is created on init", false)
            return
        }
        check(
            "staging is created on init",
            FileManager.default.fileExists(atPath: staging.root.path))
        staging.discard()
        check(
            "discard removes the tree",
            !FileManager.default.fileExists(atPath: staging.root.path))
        staging.discard()
        check("discard is idempotent", true)
    }

    static func nestedDocumentsAndSymlinkContainment(in root: URL) {
        let base = scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        let src = base.appendingPathComponent("src", isDirectory: true)
        let nested = src.appendingPathComponent("Work/Templates", isDirectory: true)
        let outside = base.appendingPathComponent("outside.md")
        try? FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try? Data("# Root".utf8).write(to: src.appendingPathComponent("root.md"))
        try? Data("# Nested".utf8).write(to: nested.appendingPathComponent("standup.md"))
        try? Data("{\"icon\":\"briefcase\"}".utf8).write(to: nested.appendingPathComponent("_folder.json"))
        try? Data("SECRET".utf8).write(to: outside)
        try? FileManager.default.createSymbolicLink(
            at: src.appendingPathComponent("escape.md"), withDestinationURL: outside)

        let bundle = BackupBundle(root: base.appendingPathComponent("bundle"))
        let docs = bundle.documents(in: src, extension: "md")
        check(
            "readDocuments returns nested relative paths",
            docs.map(\.name) == ["Work/Templates/standup.md", "root.md"])
        let meta = bundle.readFolderMetadata(in: src)
        check(
            "readFolderMetadata returns nested _folder.json",
            meta.map(\.relativePath) == ["Work/Templates/_folder.json"])

        let copiedDest = base.appendingPathComponent("copied", isDirectory: true)
        let copiedCount = (try? BackupBundle.copyDocuments(
            from: src, to: copiedDest, includeFolderMetadata: true)) ?? -1
        check("copyDocuments copies root + nested md only", copiedCount == 2)
        check(
            "copyDocuments preserves _folder.json",
            FileManager.default.fileExists(
                atPath: copiedDest.appendingPathComponent("Work/Templates/_folder.json").path))
        check(
            "copyDocuments blocks symlink escaping source dir",
            !FileManager.default.fileExists(atPath: copiedDest.appendingPathComponent("escape.md").path))
    }

    static func clipboardStreamingValidationAndSymlinks(in root: URL) {
        let base = scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        let bundle = BackupBundle(root: base.appendingPathComponent("stream-bundle"))
        try? bundle.prepare([.clipboard])

        // Corrupt JSONL line triggers onLineError while still yielding valid entries.
        let goodLine = """
        {"createdAt":"2026-01-01T00:00:00Z","kind":"text","text":"valid"}
        """
        let badJSON = "{broken"
        let traversalImage = """
        {"createdAt":"2026-01-01T00:00:00Z","kind":"image","imageName":"../escape.png"}
        """
        let nullFilePath = """
        {"createdAt":"2026-01-01T00:00:00Z","kind":"file","text":"/tmp/a\\u0000b"}
        """
        let payload = [goodLine, badJSON, traversalImage, nullFilePath].joined(separator: "\n") + "\n"
        try? bundle.write(Data(payload.utf8), to: bundle.clipboardItemsURL)

        final class LockedCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let errorCounter = LockedCounter()
        let decoded = (try? Array(bundle.streamClipboardItems { _ in errorCounter.increment() })) ?? []
        check("streamClipboardItems yields only valid items", decoded.count == 1 && decoded[0].text == "valid")
        check("streamClipboardItems reports corrupt and invalid lines", errorCounter.count == 3)

        // Symlinked clipboard image is refused.
        let outsideImg = base.appendingPathComponent("outside.png")
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: outsideImg)
        let imgLink = bundle.clipboardImagesDirectory.appendingPathComponent("linked.png")
        try? FileManager.default.createSymbolicLink(at: imgLink, withDestinationURL: outsideImg)
        check("clipboardImageURL refuses symlink", bundle.clipboardImageURL(named: "linked.png") == nil)
        check("clipboardImageURL refuses traversal", bundle.clipboardImageURL(named: "../outside.png") == nil)

        // Symlinked items.jsonl is refused.
        let linkBundle = BackupBundle(root: base.appendingPathComponent("link-stream"))
        try? linkBundle.prepare([.clipboard])
        try? FileManager.default.createSymbolicLink(
            at: linkBundle.clipboardItemsURL, withDestinationURL: bundle.clipboardItemsURL)
        do {
            _ = try linkBundle.streamClipboardItems(onLineError: nil)
            check("streamClipboardItems refuses symlink items.jsonl", false)
        } catch {
            check(
                "streamClipboardItems refuses symlink items.jsonl",
                error as? BackupFormatError == .unreadable)
        }
    }

    static func learningRoundTripAndSymlinks(in root: URL) {
        let base = scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        let bundle = BackupBundle(root: base.appendingPathComponent("learning-bundle"))
        try? bundle.prepare([.learning])

        for part in BackupBundle.LearningPart.allCases {
            let expected = ["part": part.rawValue]
            try? bundle.encode(expected, to: bundle.learningURL(part))
            let actual = try? bundle.decodeLearningIfPresent(part, as: [String: String].self)
            check("learning part \(part.rawValue) round trips", actual == expected)
        }

        // Absent learning file returns nil cleanly instead of throwing.
        let emptyBundle = BackupBundle(root: base.appendingPathComponent("learning-empty"))
        try? emptyBundle.prepare([.learning])
        let missing = try? emptyBundle.decodeLearningIfPresent(.ranking, as: [String: String].self)
        check("absent learning file returns nil", missing == nil)

        // Symlinked learning file is refused.
        let target = base.appendingPathComponent("target.json")
        try? Data("{\"k\":\"v\"}".utf8).write(to: target)
        let symlinkBundle = BackupBundle(root: base.appendingPathComponent("learning-link"))
        try? symlinkBundle.prepare([.learning])
        try? FileManager.default.createSymbolicLink(
            at: symlinkBundle.learningURL(.emoji), withDestinationURL: target)
        do {
            _ = try symlinkBundle.decodeLearningIfPresent(.emoji, as: [String: String].self)
            check("decodeLearningIfPresent refuses symlink", false)
        } catch {
            check(
                "decodeLearningIfPresent refuses symlink",
                error as? BackupFormatError == .unreadable)
        }
    }

    static func notesDocumentTitleFlattening() {
        check(
            "nested note path flattens to leaf title",
            BackupBundle.documentTitle(from: "Work/Templates/standup.md") == "standup")
        check(
            "flat note path keeps base title",
            BackupBundle.documentTitle(from: "quick-note.md") == "quick-note")
        check(
            "dot-only note title falls back to Untitled",
            BackupBundle.documentTitle(from: "Folder/...md") == "Untitled")
    }
}
