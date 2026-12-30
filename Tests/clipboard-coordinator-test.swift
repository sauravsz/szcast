import AppKit
import SQLite3
import Synchronization

@main
@MainActor
struct ClipboardCoordinatorTests {
    static var failures = 0
    static var passes = 0

    static func main() async throws {
        await followsEditedEntry()
        try await writeFailureKeepsHistoryAndClipboard()
        try await lockedClearPreservesHistoryUntilRetry()
        await closedStoreIsNotDeletion()
        await deletedEntryBecomesANewCopy()
        await tooLongEditIsRefused()
        await changedScreenKeepsItsSelection()
        await cancelledAndEmptyEditsChangeNothing()
        try await textExtractionCancelsOnDisable()
        try await textExtractionCancelsOnlyForDeletedItem()
        try await textExtractionCancelsOnClearAndStop()
        try await textExtractionReplacementIgnoresStaleResult()
        try await textExtractionIgnoresStaleError()
        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func followsEditedEntry() async {
        let cases: [(String, String, String, ClipboardFilter, String, ClipboardFilter)] = [
            ("draft selected", "final selected", "draft", .text, "", .text),
            ("draft selected", "draft revised", "draft", .text, "draft", .text),
            ("https://old.example", "https://new.example", "old", .link, "", .link),
            ("draft selected", "https://new.example", "", .text, "", .all),
            ("https://old.example", "plain final", "old", .link, "", .all),
            ("https://old.example", "old final", "old", .link, "old", .all)
        ]
        for pinned in [false, true] {
            for (original, replacement, query, filter, expectedQuery, expectedFilter) in cases {
                let fixture = Fixture(text: original, pinned: pinned)
                defer { fixture.cleanUp() }
                fixture.palette.query = query
                fixture.palette.clipboardFilter = filter
                fixture.core.editedText = replacement
                let follow = fixture.palette.followToken

                await fixture.coordinator.editClip(fixture.item)

                let rows = fixture.store.search(
                    fixture.palette.query, filter: fixture.palette.clipboardFilter)
                expect(
                    rows.indices.contains(fixture.palette.selection)
                        && rows[fixture.palette.selection].id == fixture.item.id,
                    "the edited entry stays selected, pinned=\(pinned), query=\(query), filter=\(filter)")
                expect(fixture.palette.query == expectedQuery, "only a hiding query is cleared")
                expect(
                    fixture.palette.clipboardFilter == expectedFilter, "only a hiding type filter is cleared")
                expect(
                    fixture.palette.restoredSelection == fixture.palette.selection,
                    "query and filter observers restore the edited row instead of landing on another")
                expect(fixture.palette.followToken != follow, "the selected row is scrolled into view")
                expect(
                    Paster.copies.count == 1 && Paster.copies.first?.text == replacement
                        && Paster.copies.first?.isPinned == pinned,
                    "the edited entry is copied with its pin intact")
                expect(Paster.plainCopies.isEmpty, "a successful edit never enters history as a new copy")
                expect(fixture.store.items.count == 3, "editing preserves the history count")
                expect(fixture.core.messages.isEmpty, "a saved edit reports no error")
            }
        }
    }

    static func lockedClearPreservesHistoryUntilRetry() async throws {
        let fixture = Fixture(text: "invoice")
        defer { fixture.cleanUp() }
        let store = fixture.store
        let original = store.items
        let pins = original.filter(\.isPinned).map(\.id)
        let ticket = store.reserveCapture()
        var writer: OpaquePointer?
        guard sqlite3_open(fixture.store.dbURL.path, &writer) == SQLITE_OK else {
            sqlite3_close(writer)
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_close(writer) }
        guard sqlite3_exec(writer, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        fixture.coordinator.clearHistory()
        guard sqlite3_exec(writer, "ROLLBACK", nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        expect(fixture.core.messages.count == 1, "a rejected clear reports the failure")
        expect(store.items == original, "a rejected clear leaves the visible history intact")
        let delayed = store.addImage(Data([1]), sourceBundleID: nil, ticket: ticket)
        await delayed?.value
        expect(delayed == nil && store.items == original, "clear retires pending captures even on failure")
        expect(store.search("invoice", filter: .all).map(\.id) == [fixture.item.id], "search retains the row")
        store.close()
        store.open()
        store.load()
        expect(store.items.map(\.id) == original.map(\.id), "reopening agrees with the failed clear")

        fixture.coordinator.clearHistory()
        expect(fixture.core.messages.count == 1, "retry succeeds without another warning")
        expect(store.items.map(\.id) == pins && pins.count == 1, "retry keeps only the pin")
        store.close()
        store.open()
        store.load()
        expect(store.search("invoice", filter: .all).isEmpty, "removed rows stay out of search")
        expect(store.items.map(\.id) == pins, "successful retry survives reopening")
    }

    static func writeFailureKeepsHistoryAndClipboard() async throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        fixture.palette.query = "draft"
        fixture.palette.clipboardFilter = .text
        fixture.palette.selection = 1
        let before = fixture.store.items
        let follow = fixture.palette.followToken
        var writer: OpaquePointer?
        guard sqlite3_open(fixture.store.dbURL.path, &writer) == SQLITE_OK else {
            sqlite3_close(writer)
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_close(writer) }
        expect(
            sqlite3_exec(writer, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK, "the fixture locks writes")

        await fixture.coordinator.editClip(fixture.item)

        expect(fixture.store.items == before, "a locked database leaves history unchanged")
        expect(
            Paster.copies.isEmpty && Paster.plainCopies.isEmpty, "a write failure leaves the clipboard alone")
        expect(
            fixture.core.messages == ["Couldn’t save the clipboard entry"],
            "a failed save is reported instead of being treated as deletion")
        expect(
            fixture.palette.query == "draft" && fixture.palette.clipboardFilter == .text
                && fixture.palette.selection == 1 && fixture.palette.followToken == follow,
            "a failed save leaves the search and selection alone")
        expect(sqlite3_exec(writer, "ROLLBACK", nil, nil, nil) == SQLITE_OK, "the fixture releases the lock")
        fixture.store.load()
        expect(
            fixture.store.items.map(\.id) == before.map(\.id)
                && fixture.store.items.compactMap(\.text) == before.compactMap(\.text),
            "no second row reaches disk after a failed save")
        fixture.core.messages = []
        await fixture.coordinator.editClip(fixture.item)
        expect(Paster.copies.count == 1 && fixture.core.messages.isEmpty, "saving works once the lock clears")
    }

    static func closedStoreIsNotDeletion() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        fixture.core.onEdit = { fixture.store.close() }
        await fixture.coordinator.editClip(fixture.item)
        expect(
            Paster.plainCopies.isEmpty && Paster.copies.isEmpty,
            "a closed store never copies a supposed deletion")
        expect(fixture.core.messages.count == 1, "an unavailable database reports the save failure")
        fixture.store.open()
        fixture.store.load()
        expect(
            fixture.store.items.first(where: { $0.id == fixture.item.id })?.text == fixture.item.text,
            "a closed store retains the original entry on disk")
    }

    static func deletedEntryBecomesANewCopy() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        fixture.core.onEdit = { fixture.store.remove(fixture.item) }
        await fixture.coordinator.editClip(fixture.item)
        expect(Paster.plainCopies == ["final selected"], "only a confirmed deletion takes the new-copy path")
        expect(
            Paster.copies.isEmpty && fixture.core.messages.isEmpty,
            "a deleted row is not saved or reported as failure")
        expect(!fixture.store.items.contains { $0.id == fixture.item.id }, "the deleted entry stays deleted")
    }

    static func tooLongEditIsRefused() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let before = fixture.store.items
        fixture.core.editedText = String(repeating: "a", count: ClipboardStore.maxTextLength + 1)
        await fixture.coordinator.editClip(fixture.item)
        expect(fixture.store.items == before, "an edit past the limit leaves history unchanged")
        expect(Paster.copies.isEmpty && Paster.plainCopies.isEmpty, "an edit past the limit never copies")
        expect(fixture.core.messages.count == 1, "an edit past the limit is reported")
    }

    static func cancelledAndEmptyEditsChangeNothing() async {
        for text: String? in [nil, ""] {
            let fixture = Fixture()
            defer { fixture.cleanUp() }
            let before = fixture.store.items
            fixture.core.editedText = text
            await fixture.coordinator.editClip(fixture.item)
            expect(fixture.store.items == before, "cancel and empty save leave history unchanged")
            expect(Paster.copies.isEmpty && Paster.plainCopies.isEmpty, "cancel and empty save never copy")
        }
    }

    static func changedScreenKeepsItsSelection() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        fixture.core.onEdit = {
            fixture.palette.prepare(mode: .launcher)
            fixture.palette.query = "launcher query"
            fixture.palette.selection = 2
        }
        await fixture.coordinator.editClip(fixture.item)
        expect(Paster.copies.count == 1, "the confirmed edit is saved and copied")
        expect(
            fixture.palette.mode == .launcher && fixture.palette.query == "launcher query"
                && fixture.palette.selection == 2,
            "a screen opened during editing keeps its own query and selection")
    }

    static func textExtractionCancelsOnDisable() async throws {
        let fixture = Fixture()
        defer {
            ClipboardTextWorker.reset()
            fixture.cleanUp()
        }
        let fileItem = try fixture.addFileItem(named: "scan.png")
        let gate = ExtractionGate()
        ClipboardTextWorker.setHandler { _ in try await gate.wait() }

        fixture.coordinator.copyImageText(fileItem)
        expect(await gate.waitUntilStarted(), "disable test reaches extraction")
        fixture.settings.clipboardEnabled = false
        fixture.coordinator.applyEnabled()
        gate.resume(with: .success("stale disabled text"))
        await settle()

        expect(fixture.core.hideProgressCount == 1, "disabling dismisses active text progress")
        expect(Paster.plainCopies.isEmpty, "disabled extraction never copies stale text")
        expect(fixture.core.messages.isEmpty, "disabled extraction emits no stale message")
    }

    static func textExtractionCancelsOnlyForDeletedItem() async throws {
        let fixture = Fixture()
        defer {
            ClipboardTextWorker.reset()
            fixture.cleanUp()
        }
        let target = try fixture.addFileItem(named: "target.png")
        let other = try fixture.addFileItem(named: "other.png")
        let gate = ExtractionGate()
        ClipboardTextWorker.setHandler { _ in try await gate.wait() }

        fixture.coordinator.copyImageText(target)
        expect(await gate.waitUntilStarted(), "delete-other test reaches extraction")
        fixture.coordinator.delete(other)
        expect(fixture.core.hideProgressCount == 0, "deleting another item leaves active extraction running")
        gate.resume(with: .success("kept text"))
        await settle()
        expect(Paster.plainCopies == ["kept text"], "deleting another item lets extraction copy")
        expect(fixture.core.messages == ["Copied text"], "deleting another item reports success")

        Paster.plainCopies = []
        fixture.core.messages = []
        let secondGate = ExtractionGate()
        ClipboardTextWorker.setHandler { _ in try await secondGate.wait() }
        fixture.coordinator.copyImageText(target)
        expect(await secondGate.waitUntilStarted(), "delete-target test reaches extraction")
        fixture.coordinator.delete(target)
        secondGate.resume(with: .success("stale deleted text"))
        await settle()

        expect(fixture.core.hideProgressCount == 1, "deleting the active item dismisses progress")
        expect(Paster.plainCopies.isEmpty, "deleted item extraction never copies stale text")
        expect(fixture.core.messages.isEmpty, "deleted item extraction emits no stale message")
    }

    static func textExtractionCancelsOnClearAndStop() async throws {
        let fixture = Fixture()
        defer {
            ClipboardTextWorker.reset()
            fixture.cleanUp()
        }
        let fileItem = try fixture.addFileItem(named: "clear.png")
        let clearGate = ExtractionGate()
        ClipboardTextWorker.setHandler { _ in try await clearGate.wait() }
        fixture.coordinator.copyImageText(fileItem)
        expect(await clearGate.waitUntilStarted(), "clearHistory test reaches extraction")
        fixture.coordinator.clearHistory()
        clearGate.resume(with: .success("stale cleared text"))
        await settle()
        expect(fixture.core.hideProgressCount == 1, "clearHistory dismisses active text progress")
        expect(Paster.plainCopies.isEmpty, "clearHistory extraction never copies stale text")
        expect(fixture.core.messages.isEmpty, "clearHistory extraction emits no stale message")

        let stopItem = try fixture.addFileItem(named: "stop.png")
        let stopGate = ExtractionGate()
        ClipboardTextWorker.setHandler { _ in try await stopGate.wait() }
        fixture.coordinator.copyImageText(stopItem)
        expect(await stopGate.waitUntilStarted(), "stop test reaches extraction")
        fixture.coordinator.stop()
        stopGate.resume(with: .success("stale stopped text"))
        await settle()
        expect(fixture.core.hideProgressCount == 2, "stop dismisses active text progress")
        expect(Paster.plainCopies.isEmpty, "stopped extraction never copies stale text")
        expect(fixture.core.messages.isEmpty, "stopped extraction emits no stale message")
    }

    static func textExtractionReplacementIgnoresStaleResult() async throws {
        let fixture = Fixture()
        defer {
            ClipboardTextWorker.reset()
            fixture.cleanUp()
        }
        let first = try fixture.addFileItem(named: "first.png")
        let second = try fixture.addFileItem(named: "second.png")
        let firstGate = ExtractionGate()
        let secondGate = ExtractionGate()
        ClipboardTextWorker.setHandler { item in
            item.id == first.id ? try await firstGate.wait() : try await secondGate.wait()
        }

        fixture.coordinator.copyImageText(first)
        expect(await firstGate.waitUntilStarted(), "first extraction starts")
        fixture.coordinator.copyImageText(second)
        expect(await secondGate.waitUntilStarted(), "second extraction starts")
        expect(fixture.core.hideProgressCount == 0, "replacing extraction keeps progress visible")

        firstGate.resume(with: .success("stale first"))
        await settle()
        expect(Paster.plainCopies.isEmpty, "replaced extraction ignores stale first result")
        expect(fixture.core.messages.isEmpty, "replaced extraction emits no stale first message")

        secondGate.resume(with: .success("fresh second"))
        await settle()
        expect(Paster.plainCopies == ["fresh second"], "second extraction copies its result")
        expect(fixture.core.messages == ["Copied text"], "second extraction reports success")
    }

    static func textExtractionIgnoresStaleError() async throws {
        let fixture = Fixture()
        defer {
            ClipboardTextWorker.reset()
            fixture.cleanUp()
        }
        let fileItem = try fixture.addFileItem(named: "err.png")
        let gate = ExtractionGate()
        ClipboardTextWorker.setHandler { _ in try await gate.wait() }

        fixture.coordinator.copyImageText(fileItem)
        expect(await gate.waitUntilStarted(), "stale error test reaches extraction")
        fixture.coordinator.delete(fileItem)
        gate.resume(with: .failure(CocoaError(.fileReadCorruptFile)))
        await settle()

        expect(fixture.core.hideProgressCount == 1, "stale error cancellation dismisses progress")
        expect(fixture.core.messages.isEmpty, "stale extraction error is suppressed")
    }

    static func settle() async {
        for _ in 0..<10 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(30))
    }

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    @MainActor
    final class Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-clipboard-coordinator-\(UUID().uuidString)")
        let store: ClipboardStore
        let settings = AppSettings()
        let palette = PaletteState()
        let core: AppCore
        let item: ClipboardItem
        let coordinator: ClipboardCoordinator

        init(text: String = "draft selected", pinned: Bool = false) {
            Paster.copies = []
            Paster.plainCopies = []
            core = AppCore(databaseURL: directory.appendingPathComponent("learning.sqlite"))
            store = ClipboardStore(directory: directory)
            store.addText("other pin", sourceBundleID: nil)
            store.togglePinned(store.items[0])
            store.addText(text, sourceBundleID: "test.source")
            if pinned { store.togglePinned(store.items[0]) }
            item = store.items[0]
            store.addText("draft another row", sourceBundleID: nil)
            palette.prepare(mode: .clipboard)
            coordinator = ClipboardCoordinator(
                clipboardStore: store, clipboardManager: ClipboardManager(), settings: settings,
                appIndex: AppIndex(), palette: palette, windowController: PaletteWindowController(),
                paletteCoordinator: PaletteCoordinator(), core: core)
        }

        func addFileItem(named name: String) throws -> ClipboardItem {
            let url = directory.appendingPathComponent(name)
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: url)
            store.addFiles([url.path], sourceBundleID: "test.source")
            return store.items[0]
        }

        func cleanUp() {
            core.onEdit = nil
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

// Platform effects are recorded so the shipped coordinator cannot write to the user's clipboard.
final class PalettePanel: NSPanel {}

@MainActor
final class AppCore {
    let learningStore: BehaviorLearningStore
    var editedText: String? = "final selected"
    var onEdit: (() -> Void)?
    var messages: [String] = []
    var progressMessages: [String] = []
    var hideProgressCount = 0
    init(databaseURL: URL) { self.learningStore = BehaviorLearningStore(databaseURL: databaseURL) }
    func currentLearningContext() -> LearningContext { LearningContext() }
    func editClipboardText(_ text: String) async -> String? { onEdit?(); return editedText }
    func showMessage(_ text: String, tone: DialogTone = .neutral) { messages.append(text) }
    func showProgress(_ text: String) { progressMessages.append(text) }
    func hideProgress() { hideProgressCount += 1 }
    func applyClipboardTextSearch() {}
    func confirm(title: String, message: String, symbol: String, confirmTitle: String) async -> Bool { false }
}

enum DialogTone { case neutral, danger }
enum CommandID { case clipboardHistory, pasteSequentially }

@MainActor
final class AppSettings {
    var clipboardEnabled = true
    var clipboardRetention = ClipboardRetention.forever
    var clipboardDefaultAction = ClipboardDefaultAction.paste
}

@MainActor
final class AppIndex {
    func setCommandsVisible(_ commands: [CommandID], _ visible: Bool) {}
}

@MainActor
final class ClipboardManager {
    func start() {}
    func stop() {}
    func prepareForSzcastPasteboardMutation() {}
}

@MainActor
enum InjectionTarget {
    case external(NSRunningApplication)
    case ownEditor(AnyObject)

    static func current() -> InjectionTarget? { nil }
    var externalApp: NSRunningApplication? { nil }
    var ownEditor: AnyObject? { nil }
}

@MainActor
final class PaletteWindowController {
    var previousApp: NSRunningApplication? { nil }
    var previousTarget: InjectionTarget? { nil }
    func pasteKeepingWindowOpen(_ item: ClipboardItem, store: ClipboardStore) -> Bool { true }
}

@MainActor
final class PaletteCoordinator {
    var isVisible = true
    var targetApp: NSRunningApplication? { nil }
    func hidePalette(restoreFocus: Bool = true) {}
}

enum AppLauncher {
    static func showInFinder(_ url: URL) {}
    static func open(_ url: URL) {}
}

final class ExtractionGate: @unchecked Sendable {
    private let state = Mutex<(
        started: Bool,
        result: Result<String, any Error>?,
        waiter: CheckedContinuation<String, any Error>?,
        startWaiter: CheckedContinuation<Bool, Never>?
    )>((false, nil, nil, nil))

    func wait() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let immediate: Result<String, any Error>? = state.withLock { s in
                s.started = true
                let startWaiter = s.startWaiter
                s.startWaiter = nil
                if let result = s.result {
                    s.result = nil
                    startWaiter?.resume(returning: true)
                    return result
                }
                s.waiter = continuation
                startWaiter?.resume(returning: true)
                return nil
            }
            if let immediate {
                continuation.resume(with: immediate)
            }
        }
    }

    func waitUntilStarted() async -> Bool {
        await withCheckedContinuation { continuation in
            let alreadyStarted = state.withLock { s -> Bool in
                if s.started { return true }
                s.startWaiter = continuation
                return false
            }
            if alreadyStarted { continuation.resume(returning: true) }
        }
    }

    func resume(with result: Result<String, any Error>) {
        let waiter = state.withLock { s -> CheckedContinuation<String, any Error>? in
            if let waiter = s.waiter {
                s.waiter = nil
                return waiter
            }
            s.result = result
            return nil
        }
        waiter?.resume(with: result)
    }
}

enum ClipboardTextWorker {
    private static let handler = Mutex<(@Sendable (ClipboardItem) async throws -> String)?>(nil)

    static func setHandler(_ block: @escaping @Sendable (ClipboardItem) async throws -> String) {
        handler.withLock { $0 = block }
    }

    static func reset() {
        handler.withLock { $0 = nil }
    }

    static func extract(_ item: ClipboardItem) async throws -> String {
        let current = handler.withLock { $0 }
        guard let current else { return "" }
        return try await current(item)
    }
}

@MainActor
enum Paster {
    enum Delivery {
        case activate(delay: TimeInterval = 0.08)
        case inPlace
    }

    static var copies: [ClipboardItem] = []
    static var plainCopies: [String] = []
    @discardableResult
    static func copy(_ item: ClipboardItem, store: ClipboardStore) -> Bool {
        copies.append(item)
        store.promote(item)
        return true
    }
    @discardableResult
    static func write(_ item: ClipboardItem, store: ClipboardStore) -> Bool { true }
    @discardableResult
    static func copyPlainText(_ text: String) -> Bool { plainCopies.append(text); return true }
    static func paste(
        _ item: ClipboardItem, store: ClipboardStore, into target: InjectionTarget?
    ) -> Bool { true }
    static func pastePlainText(
        _ item: ClipboardItem, store: ClipboardStore, into target: InjectionTarget?
    ) -> Bool { true }
    static func pasteContents(
        into target: InjectionTarget?, delivery: Delivery = .activate(),
        completion: (@MainActor (Bool, Int) -> Void)? = nil
    ) {}
}
