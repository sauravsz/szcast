// Standalone test for clipboard capture and paste, compiling the real sources rather than copies.
// Every case drives `NSPasteboard.withUniqueName()`: writing to `.general` would land in the
// reader's own running szcast as a genuine copy.
import AppKit

@main
@MainActor
struct PasteboardTests {
    static var failures = 0
    static var passes = 0
    static let cap = ClipboardManager.maxCapturedFiles

    static func main() async {
        finderCopyReadsAsAFileNotItsName()
        everyFileFlavourIsRead()
        multipleFilesReadNewestLast()
        linksAndTextAreNotFiles()
        volatileAndMissingFilesFallThrough()
        aContainerCopyBesidePixelsFallsThrough()
        theBatchIsCapped()
        rejectedFilesDoNotCountTowardTheCap()
        theBoundedReaderStopsAtItsLimit()
        aModernFileURLSuppressesTheLegacyFallback()
        richTextWithoutPlainTextReadsAsText()
        fileEntriesWriteBackAsFiles()
        aVanishedFileWritesNothing()
        imageEntriesWriteBackWithTheirFile()
        pasterHardeningAndLayoutLookup()
        deliveryOwnershipAndRestoreGuards()
        await mutationDuringDeliveryAndCapture()
        overlappingTransientPastes()
        await restorationDuringPreparation()
        anEditorBehindThePaletteReceivesPasteInsteadOfTheFrontmostApp()
        await aDirectPostRechecksBoardAndTarget()

        print("\(passes)/\(passes + failures) passed")
        if failures > 0 { exit(1) }
    }

    // MARK: - Reading
    /// One reader, every flavour: a board naming a file must never fall through to its name.
    static func everyFileFlavourIsRead() {
        withScratch { dir in
            let file = dir.appendingPathComponent("szcast-Settings-2026-08-20.json")
            try? Data("{}".utf8).write(to: file)

            // Finder's real shape: one item carrying the URL and the display name together.
            let item = NSPasteboardItem()
            item.setData(file.dataRepresentation, forType: .fileURL)
            item.setString(file.lastPathComponent, forType: .string)
            let single = board()
            single.writeObjects([item])
            expect(
                PasteboardFiles.urls(on: single) == [file],
                "a URL and a display name on one item reads as the file")

            // Some boards carry the URL as a string rather than as UTF-8 data.
            let asString = NSPasteboardItem()
            asString.setString(file.absoluteString, forType: .fileURL)
            let stringBoard = board()
            stringBoard.writeObjects([asString])
            expect(
                PasteboardFiles.urls(on: stringBoard) == [file],
                "and so does one carrying the URL as a string")

            // The pre-UTI flavour, still written by plenty of apps.
            let legacy = board()
            legacy.declareTypes([.init("NSFilenamesPboardType")], owner: nil)
            legacy.setPropertyList([file.path], forType: .init("NSFilenamesPboardType"))
            expect(
                PasteboardFiles.urls(on: legacy) == [file],
                "the legacy filenames flavour is read when no file URL is present")

            let text = board()
            text.declareTypes([.string], owner: nil)
            text.setString("szcast-Settings-2026-08-20.json", forType: .string)
            expect(
                PasteboardFiles.urls(on: text).isEmpty,
                "a bare file name is text, not a file")
        }
    }

    /// The reported bug: Finder puts the display name on `.string` beside `public.file-url`.
    static func finderCopyReadsAsAFileNotItsName() {
        withScratch { dir in
            let file = dir.appendingPathComponent("Screen Recording.mov")
            try? Data("movie".utf8).write(to: file)
            let pb = board()
            pb.declareTypes([.fileURL, .string], owner: nil)
            pb.setData(file.dataRepresentation, forType: .fileURL)
            pb.setString("Screen Recording.mov", forType: .string)

            expect(
                ClipboardManager.fileURLs(on: pb, volatileRoots: []) == [file.path],
                "a Finder copy reads as its path, never as its name")
        }
    }

    static func multipleFilesReadNewestLast() {
        withScratch { dir in
            let urls = ["a.txt", "b.txt", "c.txt"].map { name -> URL in
                let url = dir.appendingPathComponent(name)
                try? Data(name.utf8).write(to: url)
                return url
            }
            let pb = board()
            pb.writeObjects(urls as [NSURL])
            // Reversed, so inserting in order leaves the first file copied leading the history.
            expect(
                ClipboardManager.fileURLs(on: pb, volatileRoots: []) == urls.map(\.path).reversed(),
                "three files read back reversed")
        }
    }

    /// Only a real file URL counts, so a copied link stays a link.
    static func linksAndTextAreNotFiles() {
        let pb = board()
        pb.declareTypes([.string], owner: nil)
        pb.setString("https://example.com/report.pdf", forType: .string)
        expect(ClipboardManager.fileURLs(on: pb) == nil, "an http URL is not a file")

        let plain = board()
        plain.declareTypes([.string], owner: nil)
        plain.setString("just some prose", forType: .string)
        expect(ClipboardManager.fileURLs(on: plain) == nil, "and neither is prose")

        expect(ClipboardManager.fileURLs(on: board()) == nil, "an empty pasteboard reads as nil")
    }

    /// An app that stages a temp file beside better inline content must keep the inline content.
    static func volatileAndMissingFilesFallThrough() {
        expect(ClipboardManager.volatileRoots.contains("/tmp/"), "shipped roots exclude temporary files")
        withScratch { dir in
            let temp = dir.appendingPathComponent("volatile.png")
            guard FileManager.default.createFile(atPath: temp.path, contents: Data("x".utf8)) else {
                expect(false, "volatile fixture created")
                return
            }
            var root = dir.resolvingSymlinksInPath().path
            if root.hasPrefix("/private/") { root.removeFirst("/private".count) }
            let pb = board()
            defer { pb.releaseGlobally() }
            pb.writeObjects([temp as NSURL])
            expect(ClipboardManager.fileURLs(on: pb, volatileRoots: []) == [temp.path], "fixture is readable")
            expect(
                ClipboardManager.fileURLs(on: pb, volatileRoots: [root + "/"]) == nil,
                "an existing file under a volatile root is not durable")

            let gone = board()
            defer { gone.releaseGlobally() }
            gone.writeObjects([dir.appendingPathComponent("missing.txt") as NSURL])
            expect(ClipboardManager.fileURLs(on: gone, volatileRoots: []) == nil, "missing files are rejected")
        }
    }

    static func aContainerCopyBesidePixelsFallsThrough() {
        withScratch { dir in
            let containers = dir.appendingPathComponent("Containers", isDirectory: true)
            let staged = containers.appendingPathComponent("com.example.chat/temp/photo.jpg")
            let elsewhere = dir.appendingPathComponent("photo.jpg")
            do {
                try FileManager.default.createDirectory(
                    at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("jpg".utf8).write(to: staged)
                try Data("jpg".utf8).write(to: elsewhere)
            } catch {
                fail("cannot create container fixtures: \(error)")
                return
            }
            var root = containers.resolvingSymlinksInPath().path
            if root.hasPrefix("/private/") { root.removeFirst("/private".count) }

            @MainActor func capture(_ file: URL, pixels: Bool, from bundleID: String?) -> [String]? {
                let item = NSPasteboardItem()
                item.setData(file.dataRepresentation, forType: .fileURL)
                if pixels { item.setData(Data("tiff".utf8), forType: .tiff) }
                let pb = board()
                defer { pb.releaseGlobally() }
                pb.writeObjects([item])
                let roots = ClipboardManager.volatileRoots(
                    on: pb, copiedFrom: bundleID, containers: root + "/", roots: [])
                return ClipboardManager.fileURLs(on: pb, volatileRoots: roots)
            }

            expect(
                capture(staged, pixels: true, from: "com.example.chat") == nil,
                "a file staged in the copying app's container falls through to its pixels")
            expect(
                capture(staged, pixels: false, from: "com.example.chat") == [staged.path],
                "without pixels beside it, the container file stays a file")
            expect(
                capture(staged, pixels: true, from: "com.apple.finder") == [staged.path],
                "copied by another app, the container file stays a file")
            expect(
                capture(staged, pixels: true, from: nil) == [staged.path],
                "and so does one with no known source")
            expect(
                capture(elsewhere, pixels: true, from: "com.example.chat") == [elsewhere.path],
                "a file outside the copying app's container stays a file beside pixels")
        }

        let pixels = board()
        defer { pixels.releaseGlobally() }
        pixels.declareTypes([.png], owner: nil)
        pixels.setData(Data("png".utf8), forType: .png)
        expect(
            ClipboardManager.volatileRoots(on: pixels, copiedFrom: "com.example.chat")
                == ClipboardManager.volatileRoots
                + [NSHomeDirectory() + "/Library/Containers/com.example.chat/"],
            "the shipped roots gain only the copying app's own container")
        expect(
            ClipboardManager.volatileRoots(on: board(), copiedFrom: "com.example.chat")
                == ClipboardManager.volatileRoots,
            "and nothing without pixels")
    }

    static func theBatchIsCapped() {
        withScratch { dir in
            let urls = (0..<40).map { index -> URL in
                let url = dir.appendingPathComponent("f\(index).txt")
                try? Data("x".utf8).write(to: url)
                return url
            }
            for legacy in [false, true] {
                for count in [1, cap - 1, cap, cap + 1, 40] {
                    let pb = fileBoard(Array(urls.prefix(count)), legacy: legacy)
                    defer { pb.releaseGlobally() }
                    expect(
                        ClipboardManager.fileURLs(on: pb, volatileRoots: [])
                            == Array(urls.prefix(min(count, cap)).map(\.path).reversed()),
                        "the first durable files stay reversed at the \(count)-file boundary (legacy: \(legacy))"
                    )
                }
            }
        }
    }

    static func rejectedFilesDoNotCountTowardTheCap() {
        withScratch { dir in
            let volatile = dir.appendingPathComponent("volatile", isDirectory: true)
            let staged = volatile.appendingPathComponent("staged.txt")
            let missing = dir.appendingPathComponent("missing.txt")
            let durableLink = dir.appendingPathComponent("durable-link")
            let volatileLink = dir.appendingPathComponent("volatile-link")
            let brokenLink = dir.appendingPathComponent("broken-link")
            let files = (0..<40).map { dir.appendingPathComponent("f\($0).txt") }
            do {
                try FileManager.default.createDirectory(at: volatile, withIntermediateDirectories: true)
                try Data("staged".utf8).write(to: staged)
                for file in files { try Data("file".utf8).write(to: file) }
                try FileManager.default.createSymbolicLink(at: durableLink, withDestinationURL: files[0])
                try FileManager.default.createSymbolicLink(at: volatileLink, withDestinationURL: staged)
                try FileManager.default.createSymbolicLink(at: brokenLink, withDestinationURL: missing)
            } catch {
                fail("cannot create file capture fixtures: \(error)")
                return
            }
            var root = volatile.resolvingSymlinksInPath().path
            if root.hasPrefix("/private/") { root.removeFirst("/private".count) }
            let rejected = [missing, staged, volatileLink, brokenLink]
            let accepted = [durableLink, files[0]] + files
            let mixed = Array(repeating: missing, count: 40) + rejected + accepted
            for legacy in [false, true] {
                let empty = fileBoard(rejected, legacy: legacy)
                defer { empty.releaseGlobally() }
                expect(
                    ClipboardManager.fileURLs(on: empty, volatileRoots: [root + "/"]) == nil,
                    "missing, volatile and broken targets fall through (legacy: \(legacy))")
                let pb = fileBoard(mixed, legacy: legacy)
                defer { pb.releaseGlobally() }
                expect(
                    ClipboardManager.fileURLs(on: pb, volatileRoots: [root + "/"])
                        == Array(accepted.prefix(cap).map(\.standardizedFileURL.path).reversed()),
                    "rejected files do not consume the cap; links and duplicates keep their order (legacy: \(legacy))"
                )
            }
        }
    }

    /// Bounding lives in the reader now, so both the limit and the predicate must stop exactly.
    static func theBoundedReaderStopsAtItsLimit() {
        let urls = (0..<100).map { URL(fileURLWithPath: "/fixture/\($0).txt") }
        let pb = fileBoard(urls, legacy: false)
        defer { pb.releaseGlobally() }
        expect(PasteboardFiles.urls(on: pb) == urls, "the attachment reader stays uncapped")
        for limit in [-1, 0, 1, cap - 1, cap, cap + 1, 100, Int.max] {
            var visited: [URL] = []
            let matched = PasteboardFiles.urls(on: pb, limit: limit) { url in
                visited.append(url)
                return true
            }
            let expected = Array(urls.prefix(max(0, limit)))
            expect(matched == expected, "a limit of \(limit) bounds the result in board order")
            expect(visited == expected, "and nothing is decoded past a limit of \(limit)")
        }
        var visited: [URL] = []
        let afterRejections = PasteboardFiles.urls(on: pb, limit: cap) { url in
            visited.append(url)
            return visited.count > 40
        }
        expect(
            afterRejections == Array(urls[40..<(40 + cap)]),
            "rejected URLs do not consume the limit")
        expect(
            visited == Array(urls.prefix(40 + cap)),
            "and every URL is tested once, with testing stopping at the limit")
    }

    /// A board naming a file in the modern flavour must never fall back, even when we reject it.
    static func aModernFileURLSuppressesTheLegacyFallback() {
        withScratch { dir in
            let legacy = dir.appendingPathComponent("legacy.txt")
            let modern = dir.appendingPathComponent("modern.txt")
            let missing = dir.appendingPathComponent("missing.txt")
            try? Data("legacy".utf8).write(to: legacy)
            try? Data("modern".utf8).write(to: modern)
            for url in [modern, missing, URL(string: "https://example.com/file")!] {
                let type = NSPasteboard.PasteboardType("NSFilenamesPboardType")
                let pb = board()
                defer { pb.releaseGlobally() }
                pb.declareTypes([type, .fileURL], owner: nil)
                pb.setPropertyList([legacy.path], forType: type)
                pb.setData(url.dataRepresentation, forType: .fileURL)

                let named = url.isFileURL ? [url] : [legacy]
                expect(
                    PasteboardFiles.urls(on: pb) == named,
                    "a modern file URL outranks the legacy paths beside it")
                var visited: [URL] = []
                let rejected = PasteboardFiles.urls(on: pb, limit: cap) { candidate in
                    visited.append(candidate)
                    return false
                }
                expect(rejected.isEmpty, "rejecting every candidate names no file")
                expect(visited == named, "and a rejected modern URL still suppresses the fallback")
                expect(
                    ClipboardManager.fileURLs(on: pb, volatileRoots: [])
                        == (url == missing ? nil : named.map(\.path)),
                    "so a missing modern file never captures the legacy path instead")
            }
        }
    }

    static func fileBoard(_ urls: [URL], legacy: Bool) -> NSPasteboard {
        let pb = board()
        if legacy {
            let type = NSPasteboard.PasteboardType("NSFilenamesPboardType")
            pb.declareTypes([type], owner: nil)
            expect(pb.setPropertyList(urls.map(\.path), forType: type), "legacy fixture is written")
        } else {
            expect(pb.writeObjects(urls as [NSURL]), "file URL fixture is written")
        }
        return pb
    }

    static func richTextWithoutPlainTextReadsAsText() {
        let html = board()
        html.declareTypes([.html], owner: nil)
        html.setString("<style>p{}</style><p>brew update</p><div>ls &amp;&amp; pwd</div>", forType: .html)
        expect(
            ClipboardManager.plainText(fromRichTextOn: html) == "brew update\nls && pwd\n",
            "HTML reads as its text, without its style")

        let source = NSAttributedString(string: "from rtf")
        let rtf = board()
        rtf.declareTypes([.rtf], owner: nil)
        rtf.setData(
            source.rtf(from: NSRange(location: 0, length: source.length), documentAttributes: [:]),
            forType: .rtf)
        expect(ClipboardManager.plainText(fromRichTextOn: rtf) == "from rtf", "RTF reads as its text")

        let huge = board()
        huge.declareTypes([.html], owner: nil)
        huge.setString(String(repeating: "<p>x</p>", count: 40_000), forType: .html)
        expect(ClipboardManager.plainText(fromRichTextOn: huge) == nil, "oversized HTML is skipped")

        expect(ClipboardManager.plainText(fromRichTextOn: board()) == nil, "an empty board is nil")
    }

    // MARK: - Writing

    /// The round trip: what Finder handed us goes back out as a file, plus the path as text.
    static func fileEntriesWriteBackAsFiles() {
        withScratch { dir in
            let file = dir.appendingPathComponent("report.pdf")
            try? Data("pdf".utf8).write(to: file)
            let store = ClipboardStore(directory: dir.appendingPathComponent("store"))
            store.addFiles([file.path], sourceBundleID: nil)
            let pb = board()

            expect(Paster.write(store.items[0], store: store, to: pb), "a present file writes")
            let read = pb.readObjects(forClasses: [NSURL.self]) as? [URL]
            expect(read?.first?.path == file.path, "and reads back as the same file URL")
            expect(pb.string(forType: .string) == file.path, "with the path as text, not the name")
            expect(
                pb.types?.contains(ClipboardManager.internalType) == true,
                "marked, so the poller skips our own write")
        }
    }

    static func aVanishedFileWritesNothing() {
        withScratch { dir in
            let store = ClipboardStore(directory: dir.appendingPathComponent("store"))
            store.addFiles(["/nowhere/\(UUID().uuidString).txt"], sourceBundleID: nil)
            let pb = board()
            pb.declareTypes([.string], owner: nil)
            pb.setString("untouched", forType: .string)

            expect(!Paster.write(store.items[0], store: store, to: pb), "a vanished file refuses")
            expect(pb.string(forType: .string) == "untouched", "and leaves the pasteboard alone")
        }
    }

    /// A text-only receiver ignores image data, so the stored file goes out beside it.
    static func imageEntriesWriteBackWithTheirFile() {
        withScratch { dir in
            let image = dir.appendingPathComponent("shot.png")
            let bytes = Data("png".utf8)
            try? bytes.write(to: image)
            let store = ClipboardStore(directory: dir.appendingPathComponent("store"))
            store.importEntries([ClipboardItem(imagePath: image.path, sourceBundleID: nil)])
            let pb = board()

            expect(Paster.write(store.items[0], store: store, to: pb), "a present image writes")
            expect(pb.data(forType: .png) == bytes, "as its image data")
            let read = pb.readObjects(forClasses: [NSURL.self]) as? [URL]
            expect(read?.first?.path == image.path, "and as its stored file")
            expect(
                pb.string(forType: .string) == nil,
                "but not as text, which a rich text field would take over the image")
            expect(
                pb.types?.contains(ClipboardManager.internalType) == true,
                "marked, so the poller skips our own write")
        }
    }

    static func pasterHardeningAndLayoutLookup() {
        expect(
            !Paster.shouldConvertMarkdownToRTF("[TODO] fix bug #123 and 2 * 3")
                && !Paster.shouldConvertMarkdownToRTF("Check [[WikiLink]] in Obsidian")
                && !Paster.shouldConvertMarkdownToRTF("```swift\nlet x = [0]\n```")
                && Paster.shouldConvertMarkdownToRTF("Please check **bold** emphasis")
                && Paster.shouldConvertMarkdownToRTF("Read [the docs](https://example.com)")
                && Paster.shouldConvertMarkdownToRTF("# Weekly Status"),
            "RTF conversion only triggers on explicit balanced Markdown, never literal brackets or hashes"
        )
        expect(
            Paster.pasteboardRestoreDelay(for: "md.obsidian") >= 0.35
                && Paster.pasteboardRestoreDelay(for: "com.microsoft.VSCode") >= 0.35
                && Paster.pasteboardRestoreDelay(for: "com.apple.TextEdit") < 0.35
                && Paster.pasteboardRestoreDelay(for: "com.apple.TextEdit") >= 0.25,
            "Electron and Chromium bundles receive calibrated longer pasteboard restore delays"
        )
        let vKey = Paster.commandVirtualKeyCode(for: "v", fallback: 9)
        let cKey = Paster.commandVirtualKeyCode(for: "c", fallback: 8)
        expect(vKey < 54 && cKey < 54, "Keyboard layout command key lookup resolves valid ANSI keycodes")
    }

    static func restorationDuringPreparation() async {
        let pb = board()
        defer { pb.releaseGlobally() }

        @MainActor func copy(_ text: String) {
            pb.declareTypes([.string], owner: nil)
            expect(pb.setString(text, forType: .string), "fixture copy succeeds")
        }
        copy("original")

        @MainActor func startPaste(_ text: String) -> Paster.DeliveryStamp? {
            Paster.writeForPaste(
                text, requestID: Paster.beginDelivery(), targetPID: 1234, restoring: true,
                plainTextOnly: true, replacing: pb.changeCount, to: pb)
        }

        for externalCopy in [false, true] {
            guard let a = startPaste("A") else { expect(false, "A started"); return }
            let b = Paster.beginDelivery()
            let initial = pb.changeCount
            Paster.beginPastePreparation(b, replacing: initial, on: pb)
            await Task { @MainActor in
                expect(!Paster.restorePendingPaste(a, to: pb), "A waits while B prepares")
                expect(pb.changeCount == initial, "a due restore cannot invalidate B")
                if externalCopy { copy("external") }
            }.value
            let stamp = Paster.writeForPaste(
                "B", requestID: b, targetPID: 1234, restoring: true,
                plainTextOnly: true, replacing: initial, to: pb)
            Paster.endPastePreparation(b, on: pb)
            if externalCopy {
                expect(
                    stamp == nil && pb.string(forType: .string) == "external",
                    "external copy beats both requests")
            } else if let stamp {
                expect(pb.string(forType: .string) == "B", "B publishes after preparation")
                expect(Paster.restorePendingPaste(stamp, to: pb), "B restores once")
                expect(pb.string(forType: .string) == "original", "B inherits the original snapshot")
            } else {
                expect(false, "B must not be suppressed by A's restore")
            }
        }

        guard let a = startPaste("temporary") else { expect(false, "temporary paste started"); return }
        let b = Paster.beginDelivery()
        Paster.beginPastePreparation(b, replacing: pb.changeCount, on: pb)
        expect(!Paster.restorePendingPaste(a, to: pb), "defer restore until preparation ends")
        let c = Paster.beginDelivery()
        Paster.beginPastePreparation(c, replacing: pb.changeCount, on: pb)
        Paster.endPastePreparation(b, on: pb)
        expect(pb.string(forType: .string) == "temporary", "superseded B cannot release C's reservation")
        Paster.endPastePreparation(c, on: pb)
        expect(pb.string(forType: .string) == "external", "cancelled preparation releases the due restore")
    }

    static func overlappingTransientPastes() {
        let pb = board()
        defer { pb.releaseGlobally() }

        @MainActor func copy(_ text: String) {
            pb.declareTypes([.string], owner: nil)
            expect(pb.setString(text, forType: .string), "fixture copy succeeds")
        }

        @MainActor func paste(_ text: String, restoring: Bool = true) -> Paster.DeliveryStamp? {
            Paster.writeForPaste(
                text, requestID: Paster.beginDelivery(), targetPID: 1234, restoring: restoring,
                plainTextOnly: true, replacing: pb.changeCount, to: pb)
        }

        copy("original")
        guard let a = paste("A"), let b = paste("B") else {
            expect(false, "overlapping pastes started")
            return
        }
        expect(!Paster.restorePendingPaste(a, to: pb), "A cannot consume B's pending restoration")
        expect(pb.string(forType: .string) == "B", "B remains available to the target")
        expect(Paster.restorePendingPaste(b, to: pb), "B restores the original")
        expect(pb.string(forType: .string) == "original", "the temporary A value was not restored")
        expect(!Paster.restorePendingPaste(b, to: pb), "restoration is consumed once")

        guard let c = paste("C") else { expect(false, "C started"); return }
        copy("external")
        guard let d = paste("D") else { expect(false, "D started"); return }
        expect(Paster.restorePendingPaste(d, to: pb), "D has its own snapshot")
        expect(!Paster.restorePendingPaste(c, to: pb), "C cannot restore after D")
        expect(pb.string(forType: .string) == "external", "an intervening copy starts a new chain")

        guard let e = paste("E") else { expect(false, "E started"); return }
        copy("newer")
        expect(!Paster.restorePendingPaste(e, to: pb), "a later copy wins over a scheduled restore")
        expect(pb.string(forType: .string) == "newer", "the later copy is preserved")

        guard let f = paste("F") else { expect(false, "F started"); return }
        let failed = Paster.writeForPaste(
            "rejected", requestID: Paster.beginDelivery(), targetPID: 1234, restoring: true,
            plainTextOnly: true, replacing: f.expectedChangeCount - 1, to: pb)
        expect(failed == nil && Paster.restorePendingPaste(f, to: pb), "failed handoff retains the old restore")
        expect(pb.string(forType: .string) == "newer", "failed publication cannot strand temporary text")

        guard let g = paste("G"), let h = paste("permanent", restoring: false) else {
            expect(false, "permanent handoff started")
            return
        }
        expect(!Paster.restorePendingPaste(g, to: pb), "a permanent paste retires its predecessor")
        expect(!Paster.restorePendingPaste(h, to: pb), "a permanent paste has no restore")
        expect(pb.string(forType: .string) == "permanent", "the permanent write survives")
    }

    static func mutationDuringDeliveryAndCapture() async {
        let pb = board()
        defer { pb.releaseGlobally() }
        let write = Paster.publish([(.string, Data("pending".utf8))], to: pb, replacing: pb.changeCount) {
            pb.declareTypes([.string], owner: nil)
            pb.setString("replacement", forType: .string)
        }
        expect(write == nil && pb.string(forType: .string) == "replacement", "a replacement never becomes our write")
        let change = pb.changeCount
        let capture = ClipboardManager.readCapture(from: pb, change: change, source: nil) {
            pb.declareTypes([.string, .init("org.nspasteboard.TransientType")], owner: nil)
            pb.setString("excluded fixture", forType: .string)
        }
        expect(capture == nil, "a replacement during inspection cannot enter history")
        expect(
            ClipboardManager.readCapture(from: pb, change: pb.changeCount, source: nil) == nil,
            "a marked replacement stays excluded on the next poll")
        pb.declareTypes([.string], owner: nil)
        pb.setString("prior", forType: .string)
        guard let stamp = Paster.writeForPaste(
            "temporary", requestID: Paster.beginDelivery(), targetPID: 1234, restoring: true,
            plainTextOnly: true, replacing: pb.changeCount, to: pb)
        else { expect(false, "fixture declaration failed"); return }
        let cancelled = Task { @MainActor in
            await Paster.finishPostedPaste(stamp: stamp, delay: 0, to: pb) {
                withUnsafeCurrentTask { $0?.cancel() }
                guard !Task.isCancelled else { return }
                expect(false, "cancelled delivery reached completion")
            }
        }
        await cancelled.value
        expect(pb.string(forType: .string) == "prior", "restoration survives cancelled delivery")
    }

    static func deliveryOwnershipAndRestoreGuards() {
        let pb = board()
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.declareTypes([.string], owner: nil)
        pb.setString("original user copy", forType: .string)
        let snapshot = Paster.snapshotPasteboard(from: pb)

        let reqA = Paster.beginDelivery()
        pb.clearContents()
        pb.declareTypes([.string, ClipboardManager.internalType], owner: nil)
        pb.setString("dictated text A", forType: .string)
        pb.setData(Data(), forType: ClipboardManager.internalType)
        let countA = pb.changeCount
        let stampA = Paster.DeliveryStamp(requestID: reqA, targetPID: 1234, expectedChangeCount: countA)

        expect(
            Paster.isStampCurrent(
                stampA, currentChangeCount: countA, targetPID: 1234,
                targetIsTerminated: false, targetIsActive: true),
            "matching delivery stamp stays valid")
        expect(
            !Paster.isStampCurrent(
                stampA, currentChangeCount: countA, targetPID: 1234,
                targetIsTerminated: false, targetIsActive: false),
            "inactive target rejects delayed key")
        expect(
            !Paster.isStampCurrent(
                stampA, currentChangeCount: countA, targetPID: 1234,
                targetIsTerminated: true, targetIsActive: true),
            "terminated target rejects delayed key")
        expect(
            !Paster.isStampCurrent(
                stampA, currentChangeCount: countA, targetPID: 5678,
                targetIsTerminated: false, targetIsActive: true),
            "changed target pid rejects delayed key")
        expect(
            !Paster.isStampCurrent(
                stampA, currentChangeCount: countA, targetPID: nil,
                targetIsTerminated: false, targetIsActive: true),
            "a missing target cannot authorize a delayed paste or Return")
        expect(
            !Paster.isStampCurrent(
                stampA, currentChangeCount: countA, targetPID: 1234,
                targetIsTerminated: false, targetIsActive: true, isValid: { false }),
            "a cancelled dictation cannot move the cursor")

        pb.clearContents()
        pb.declareTypes([.string], owner: nil)
        pb.setString("external user copy", forType: .string)
        let externalCount = pb.changeCount
        expect(externalCount > countA, "external write bumps changeCount")
        expect(
            !Paster.isStampCurrent(
                stampA, currentChangeCount: externalCount, targetPID: 1234,
                targetIsTerminated: false, targetIsActive: true),
            "external write blocks delayed key")
        expect(
            !Paster.canRestorePasteboard(
                requestID: reqA, expectedChangeCount: countA, currentChangeCount: externalCount),
            "external write blocks restore guard")
        expect(
            !Paster.restorePasteboardIfUnchanged(
                snapshot, expectedChangeCount: countA, requestID: reqA, to: pb),
            "external write prevents pasteboard overwrite on restore")
        expect(pb.string(forType: .string) == "external user copy", "external copy preserved")

        var syntheticCount = countA
        var arrows = 0
        Paster.postCursorSteps(3, whileCurrent: {
            Paster.isStampCurrent(
                stampA, currentChangeCount: syntheticCount, targetPID: 1234,
                targetIsTerminated: false, targetIsActive: true)
        }) {
            arrows += 1
            syntheticCount = externalCount
        }
        expect(arrows == 1, "a copy between cursor steps stops all remaining keys")

        let reqB = Paster.beginDelivery()
        expect(reqB != reqA, "new request gets a distinct id")
        expect(!Paster.isDeliveryCurrent(reqA), "request B invalidates request A")
        var outcomes: [DictationPasteOutcome] = []
        let stale = Paster.canContinueDictation(reqA, isValid: { true }) { outcomes.append($0) }
        expect(
            !stale && outcomes == [.fallback(.suppressedByNewerWrite)],
            "superseded delivery notifies the still-live coordinator exactly once")
        let cancelled = Paster.canContinueDictation(reqA, isValid: { false }) { outcomes.append($0) }
        let current = Paster.canContinueDictation(reqB, isValid: { true }) { outcomes.append($0) }
        expect(
            !cancelled && current && outcomes.count == 1,
            "a retired coordinator stays silent and the new request can proceed")
        expect(
            !Paster.isStampCurrent(
                stampA, currentChangeCount: countA, targetPID: 1234,
                targetIsTerminated: false, targetIsActive: true),
            "request B rejects request A stamp even at same changeCount")
        expect(
            !Paster.restorePasteboardIfUnchanged(
                snapshot, expectedChangeCount: externalCount, requestID: reqA, to: pb),
            "request B blocks request A restore even if changeCount matches")
        expect(pb.string(forType: .string) == "external user copy", "pasteboard untouched by stale request A")

        expect(
            Paster.restorePasteboardIfUnchanged(
                snapshot, expectedChangeCount: externalCount, requestID: reqB, to: pb),
            "owning request B restores unchanged pasteboard")
        expect(pb.string(forType: .string) == "original user copy", "original user copy restored")
        expect(
            pb.types?.contains(ClipboardManager.internalType) == true,
            "restored copy carries internal marker")
        expect(
            Paster.pasteboardRestoreDelay(for: "com.apple.ScreenSharing") >= 0.35,
            "remote Screen Sharing delay preserved")
    }

    static func anEditorBehindThePaletteReceivesPasteInsteadOfTheFrontmostApp() {
        for delivery in [Paster.Delivery.activate(), .inPlace] {
            let pb = board()
            pb.clearContents()
            pb.setString("staged", forType: .string)
            let window = PasteWindow(
                contentRect: NSRect(x: 0, y: 0, width: 300, height: 120),
                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let editor = PasteEditor()
            window.contentView = editor
            expect(window.makeFirstResponder(editor), "editor becomes first responder")
            let target = InjectionTarget.behindPalette(ownWindow: window, app: .current)
            var results: [Bool] = []
            func paste() {
                Paster.pasteContents(
                    into: target, delivery: delivery, on: pb,
                    post: { _ in
                        fail("paste for own editor must never post to another process")
                        return false
                    },
                    completion: { delivered, count in
                        expect(count == pb.changeCount, "completion reports board count")
                        results.append(delivered)
                    })
            }
            paste()
            expect(editor.pastes == 1 && results == [true], "own editor receives native paste")
            expect(window.makeFirstResponder(nil), "editor loses first responder")
            paste()
            expect(editor.pastes == 1 && results == [true, false], "unfocused editor rejects paste")
        }
    }

    static func aDirectPostRechecksBoardAndTarget() async {
        for hasTarget in [true, false] {
            let pb = board()
            pb.clearContents()
            pb.setString("staged", forType: .string)
            let count = pb.changeCount
            let target = hasTarget ? InjectionTarget.external(.current) : nil
            let result = await withCheckedContinuation { (continuation: CheckedContinuation<(Bool, Int), Never>) in
                Paster.pasteContents(
                    into: target, delivery: .inPlace, on: pb,
                    post: { _ in
                        fail("blocked direct post must not invoke post")
                        return true
                    },
                    completion: { continuation.resume(returning: ($0, $1)) })
                if hasTarget {
                    pb.clearContents()
                    pb.setString("new copy", forType: .string)
                }
            }
            expect(!result.0, "blocked direct post reports failure")
            expect(result.1 == count, "blocked direct post reports staged count")
            expect((pb.changeCount != count) == hasTarget, "board changed only when mutated")
            expect(
                pb.string(forType: .string) == (hasTarget ? "new copy" : "staged"),
                "board retains expected content")
        }
    }

    private final class PasteWindow: NSWindow {
        override var isVisible: Bool { true }
    }

    private final class PasteEditor: NSTextView, InjectableTextView {
        var pastes = 0
        override func paste(_ sender: Any?) { pastes += 1 }
    }

    // MARK: - Harness

    static func board() -> NSPasteboard { NSPasteboard.withUniqueName() }

    static func withScratch(_ body: (URL) -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-pasteboard-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        body(dir)
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            fail(message)
        }
    }

    static func fail(_ message: String) {
        failures += 1
        print("FAIL: \(message)")
    }
}

// MARK: - Stubs for what the shipped sources reach that this harness does not exercise

@MainActor
final class AppSettings {
    var clipboardDisabledApps: Set<String> = []
    var clipboardFetchLinkPreviews = true
}

enum Permissions {
    static func ensureAccessibility() -> Bool { false }
}

@MainActor
protocol InjectableTextView where Self: NSTextView {}

enum InjectionTarget {
    case external(NSRunningApplication)
    case ownEditor(any InjectableTextView)

    @MainActor
    static func behindPalette(
        ownWindow: NSWindow?, app: NSRunningApplication?
    ) -> InjectionTarget? {
        if let editor = ownWindow?.firstResponder as? any InjectableTextView {
            return .ownEditor(editor)
        }
        return app.map(InjectionTarget.external)
    }

    var externalApp: NSRunningApplication? {
        guard case .external(let app) = self else { return nil }
        return app
    }

    var ownEditor: (any InjectableTextView)? {
        guard case .ownEditor(let editor) = self else { return nil }
        return editor
    }
}

final class NotificationToken {
    init(_ observer: Any, center: NotificationCenter) {}
}
