import Foundation
import SQLite3

@main
@MainActor
struct ClipboardSearchTests {
    static var checks = 0
    static var metadata: [UUID: String] = [:]
    static let queries = [
        "", " ", "a", "al", "common", "invoice", "rare", "absent-value",
        "COMMON", "café", "日本語", "say \"yes\"", "  common  ", "pdf"
    ]

    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-search-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        store.maxAge = ClipboardRetention.forever.maxAge
        let now = Date()
        let entries = (0..<2500).map { index in
            let kind: ClipboardItem.Kind = index % 3 == 0 ? .text : index % 3 == 1 ? .file : .image
            let suffix = " \(index) café 日本語 say \"yes\"" + (index % 401 == 0 ? " rare" : "")
            let item = ClipboardItem(
                id: UUID(), kind: kind,
                text: kind == .text
                    ? "Common alphabet" + suffix : kind == .file ? "/fixture/common\(index).pdf" : nil,
                imagePath: kind == .image ? "/fixture/\(index).png" : nil,
                createdAt: now.addingTimeInterval(Double(-index)), sourceBundleID: nil,
                pinnedAt: index < 220 ? now.addingTimeInterval(Double(-index)) : nil)
            if kind != .text, index % 7 != 0 { metadata[item.id] = "Common invoice" + suffix }
            return item
        }
        precondition(ClipboardStore.importStoredItems(inDatabaseAt: store.dbURL, entries) == entries.count)
        store.load()
        try verifyExportThrowsWhenLocked(dbURL: store.dbURL)
        try await compare(store, phase: "disabled by default")
        precondition(store.setTextSearchEnabled(true))
        for entry in entries {
            if let text = metadata[entry.id] {
                precondition(store.setExtractedText(text, for: entry, generation: store.extractionGeneration))
            }
        }
        try await compare(store, phase: "enabled mixed history")
        let old = entries[224]
        metadata[old.id] = "common invoice rare"
        precondition(
            store.setExtractedText(metadata[old.id]!, for: old, generation: store.extractionGeneration))
        try await compare(store, phase: "late OCR outside window")
        store.promote(entries[400])
        store.togglePinned(entries[401])
        try await compare(store, phase: "promotion and pinning")
        store.setTextSearchEnabled(false)
        store.promote(entries[401])
        store.togglePinned(store.items.first { $0.id == entries[401].id }!)
        store.promote(entries[400])
        try await compare(store, phase: "disabled with populated OCR database")
        store.setTextSearchEnabled(true)
        try await compare(store, phase: "reenabled preserves historical text")
        store.remove(entries[400])
        metadata.removeValue(forKey: entries[400].id)
        try await compare(store, phase: "deleted indexed row")
        store.close()
        store.open()
        store.load()
        try await compare(store, phase: "reopened defaults off")
        store.setTextSearchEnabled(true)
        try await compare(store, phase: "reopened and enabled")
        _ = store.search("common", filter: .all)
        _ = store.search("common", filter: .image)
        _ = store.search("common", filter: .file)
        await store.pendingTextSearch?.value
        let files = store.search("common", filter: .file)
        precondition(files.contains { metadata[$0.id] != nil } && files.allSatisfy { $0.kind == .file })
        _ = store.search("", filter: .all)
        var publications: [String] = []
        store.onSearchResultsChanged = { query, _, _ in publications.append(query) }
        _ = store.search("invoice", filter: .all)
        let superseded = store.pendingTextSearch
        _ = store.search("raretoken-never-present", filter: .all)
        let hidden = store.pendingTextSearch
        store.setTextSearchActive(false)
        await superseded?.value
        await hidden?.value
        precondition(publications.isEmpty, "hidden palette accepts no superseded publications")
        precondition(
            store.search("invoice", filter: .all).isEmpty, "hidden palette cannot restart OCR search")
        store.setTextSearchActive(true)
        store.clearAll()
        // Pins outlive Clear History, and so does the OCR text recorded against them.
        let survivors = Set(store.items.map(\.id))
        metadata = metadata.filter { survivors.contains($0.key) }
        try await compare(store, phase: "cleared")
        store.close()
        for query in queries { precondition(store.search(query, filter: .all).isEmpty) }
        guard try await verifyCaptureOrdering() else { exit(1) }
        guard try await verifyClearRetiresPendingImageWithoutOrphan() else { exit(1) }
        guard try await verifyImportAndPromotePreservePendingOrder() else { exit(1) }
        guard try await verifyFilterSwitchAndGenerationGuards() else { exit(1) }
        verifyDerivedIndexRepair()
        await verifyOverflowEvictsOCR()
        if ProcessInfo.processInfo.environment["SZCAST_CLIPBOARD_MEASURE"] == "1" {
            try await measureSearchPerformance(recordCount: 1_000)
            try await measureSearchPerformance(recordCount: 10_000)
        }
        print("\(checks) search comparisons passed")
    }

    private static func verifyFailedPromotionOrdering(png: Data) async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ClipboardStore(directory: directory)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }
        store.addText("A", sourceBundleID: nil)
        guard let first = store.items.first else { preconditionFailure("missing promotion fixture") }
        let ticket = store.reserveCapture()
        var writer: OpaquePointer?
        precondition(sqlite3_open(store.dbURL.path, &writer) == SQLITE_OK)
        precondition(sqlite3_exec(writer, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        var changes = 0
        store.onItemsChanged = { changes += 1 }
        store.promote(first)
        store.onItemsChanged = nil
        precondition(sqlite3_exec(writer, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(writer) == SQLITE_OK)
        precondition(changes == 0, "a rejected promotion must not publish a change")
        precondition(
            store.items.first?.createdAt == first.createdAt, "a rejected promotion must not change recency")

        await store.addImage(png, sourceBundleID: nil, ticket: ticket)?.value
        let rows = store.items
        precondition(
            rows.map(\.kind) == [.image, .text] && rows.last?.id == first.id, "image retains its position")
        store.close()
        store.open()
        store.load()
        precondition(
            store.items.map(\.id) == rows.map(\.id), "failed promotion must not change order on reopen")
    }

    private static func verifyPromotionOrdering(imageFirst: Bool, png: Data) async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ClipboardStore(directory: directory)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }
        store.addText("A", sourceBundleID: nil)
        guard let first = store.items.first else { preconditionFailure("missing promotion fixture") }
        let pending = store.addImage(png, sourceBundleID: nil, ticket: store.reserveCapture())
        if imageFirst { await pending?.value }
        store.promote(first)
        await pending?.value
        let rows = store.items
        precondition(rows.map(\.kind) == [.text, .image] && rows.first?.id == first.id, "promotion must win")
        store.close()
        store.open()
        store.load()
        precondition(store.items.map(\.id) == rows.map(\.id), "promotion order must persist across reopen")
    }

    private static func verifyCaptureAdjacency(isFile: Bool, imageFirst: Bool, png: Data) async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ClipboardStore(directory: directory)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }
        let kind: ClipboardItem.Kind = isFile ? .file : .text
        @MainActor func copyA() {
            if isFile {
                store.addFiles(["/fixture/A.pdf"], sourceBundleID: nil)
            } else {
                store.addText("A", sourceBundleID: nil)
            }
        }
        copyA()
        copyA()
        precondition(store.items.count == 1, "adjacent copies must collapse")
        let firstID = store.items[0].id
        let pending = store.addImage(png, sourceBundleID: nil, ticket: store.reserveCapture())
        if imageFirst { await pending?.value }
        copyA()
        copyA()
        await pending?.value
        let rows = store.items
        precondition(rows.map(\.kind) == [kind, .image, kind], "capture order must not depend on image completion")
        precondition(rows[2].id == firstID && rows[0].id != firstID && rows[0].text == rows[2].text)
        store.close()
        store.open()
        store.load()
        precondition(store.items.map(\.id) == rows.map(\.id), "capture order must persist across reopen")
    }

    static func verifyCaptureOrdering() async throws -> Bool {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-order-\(UUID().uuidString)")
        let store = ClipboardStore(directory: directory)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }

        // Stay on the main actor until both copies of C arrive: B cannot publish its blob yet.
        let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        guard let png = Data(base64Encoded: encoded) else {
            print("FAIL: invalid clipboard image fixture")
            return false
        }
        await verifyPromotionOrdering(imageFirst: false, png: png)
        await verifyPromotionOrdering(imageFirst: true, png: png)
        await verifyFailedPromotionOrdering(png: png)
        for isFile in [false, true] {
            await verifyCaptureAdjacency(isFile: isFile, imageFirst: false, png: png)
            await verifyCaptureAdjacency(isFile: isFile, imageFirst: true, png: png)
        }
        store.addText("A", sourceBundleID: nil)
        let pending = store.addImage(png, sourceBundleID: nil, ticket: store.reserveCapture())
        store.addText("C", sourceBundleID: nil)
        store.addText("C", sourceBundleID: nil)

        await pending?.value

        let live = store.search("", filter: .all)
        let ordered = live.map(\.kind) == [.text, .image, .text] && live.map(\.text) == ["C", nil, "A"]
        store.close()
        store.open()
        store.load()
        let reopened = store.search("", filter: .all)
        let persisted = reopened.map(\.id) == live.map(\.id)
        if !ordered { print("FAIL: capture order or duplicate suppression after delayed image") }
        if !persisted { print("FAIL: clipboard order changed on reopen") }
        return ordered && persisted
    }

    static func verifyClearRetiresPendingImageWithoutOrphan() async throws -> Bool {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-clear-order-\(UUID().uuidString)")
        let store = ClipboardStore(directory: directory)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }
        let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        guard let png = Data(base64Encoded: encoded) else { return false }

        store.addText("PIN", sourceBundleID: nil)
        let pin = store.items[0]
        store.togglePinned(pin)
        store.addText("A", sourceBundleID: nil)
        let ticket = store.reserveCapture()
        let pending = store.addImage(png, sourceBundleID: nil, ticket: ticket)
        store.addText("C", sourceBundleID: nil)
        store.addText("C", sourceBundleID: nil)
        store.clearAll()

        await pending?.value
        let blobs = try FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)
        let survivors = store.search("", filter: .all)
        let pinPreserved = survivors.count == 1 && survivors[0].id == pin.id && survivors[0].isPinned
        let noOrphan = blobs.isEmpty
        if !pinPreserved { print("FAIL: clearAll lost pin or resurrected pending image") }
        if !noOrphan { print("FAIL: clearAll left orphan blob: \(blobs)") }
        return pinPreserved && noOrphan
    }

    static func verifyImportAndPromotePreservePendingOrder() async throws -> Bool {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-promote-order-\(UUID().uuidString)")
        let store = ClipboardStore(directory: directory)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }
        let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        guard let png = Data(base64Encoded: encoded) else { return false }

        store.addText("A", sourceBundleID: nil)
        let itemA = store.items[0]
        let ticket = store.reserveCapture()
        let pending = store.addImage(png, sourceBundleID: nil, ticket: ticket)
        store.addText("C", sourceBundleID: nil)
        store.promote(itemA)
        _ = store.importEntries([
            ClipboardItem(
                id: UUID(), kind: .text, text: "D", imagePath: nil,
                createdAt: Date().addingTimeInterval(1), sourceBundleID: nil)
        ])

        await pending?.value

        let live = store.search("", filter: .all)
        let expectedTexts: [String?] = ["D", "A", "C", nil]
        let ordered = live.map(\.text) == expectedTexts
        store.close()
        store.open()
        store.load()
        let reopened = store.search("", filter: .all)
        let persisted = reopened.map(\.id) == live.map(\.id)
        if !ordered { print("FAIL: expected \(expectedTexts) got \(live.map(\.text))") }
        if !persisted { print("FAIL: promote/import + delayed image order changed on reopen") }
        return ordered && persisted
    }

    static func verifyFilterSwitchAndGenerationGuards() async throws -> Bool {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-stamp-\(UUID().uuidString)")
        let store = ClipboardStore(directory: directory)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }
        store.maxAge = ClipboardRetention.forever.maxAge
        precondition(store.setTextSearchEnabled(true))
        store.addFiles(["/fixture/doc.pdf"], sourceBundleID: nil)
        let doc = store.items[0]
        precondition(
            store.setExtractedText("quartz invoice token", for: doc, generation: store.extractionGeneration))

        var published: [(String, [ClipboardItem])] = []
        store.onSearchResultsChanged = { query, _, current in published.append((query, current)) }
        _ = store.search("quartz", filter: .all)
        await store.pendingTextSearch?.value
        precondition(published.count == 1 && published[0].0 == "quartz" && published[0].1.map(\.id) == [doc.id])
        let imageRows = store.search("quartz", filter: .image)
        let superseded = store.pendingTextSearch
        let textRows = store.search("quartz", filter: .text)
        await superseded?.value
        let noLeakAcrossFilter = imageRows.isEmpty && textRows.isEmpty && published.count == 1
        _ = store.search("quartz", filter: .file)
        let pending = store.pendingTextSearch

        // Superseded extraction generation must not accept stale OCR writes.
        let staleGen = store.extractionGeneration
        store.clearAll()
        let staleAccepted = store.setExtractedText("quartz invoice token", for: doc, generation: staleGen)
        let postClear = store.search("quartz", filter: .all)
        await pending?.value
        await store.pendingTextSearch?.value
        precondition(published.count == 2 && published[1].0 == "quartz" && published[1].1.isEmpty)
        let postClearDelayed = store.search("quartz", filter: .all)
        store.onSearchResultsChanged = nil

        if !noLeakAcrossFilter { print("FAIL: filter switch leaked OCR rows from prior filter") }
        if staleAccepted || !postClear.isEmpty || !postClearDelayed.isEmpty {
            print("FAIL: post-clear stale extraction or search resurrection")
        }
        return noLeakAcrossFilter && !staleAccepted && postClear.isEmpty && postClearDelayed.isEmpty
    }

    static func verifyDerivedIndexRepair() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ClipboardStore(directory: dir)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        store.addText("retained invoice", sourceBundleID: nil)
        let original = store.items[0]
        store.togglePinned(original)
        store.addText("ordinary invoice", sourceBundleID: nil)
        let ids = store.items.map(\.id)
        store.close()
        var db: OpaquePointer?
        precondition(sqlite3_open(store.dbURL.path, &db) == SQLITE_OK)
        let damage = "DROP TABLE items_fts; CREATE TABLE items_fts(broken TEXT);"
        precondition(sqlite3_exec(db, damage, nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(db) == SQLITE_OK)
        store.open()
        store.load()
        precondition(store.items.map(\.id) == ids, "repair must not recreate history")
        let hits = store.search("invoice", filter: .all)
        precondition(hits.count == 2 && hits.first?.id == original.id && hits.first?.isPinned == true)
        store.close()
        db = nil
        precondition(sqlite3_open(store.dbURL.path, &db) == SQLITE_OK)
        let blocked = "DROP TABLE items_fts; CREATE VIEW items_fts AS SELECT text FROM items;"
        precondition(sqlite3_exec(db, blocked, nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(db) == SQLITE_OK)
        store.open()
        store.addText("must not be accepted", sourceBundleID: nil)
        precondition(store.items.isEmpty, "failed repair must leave the store unavailable")
        store.close()
        db = nil
        precondition(sqlite3_open(store.dbURL.path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, "DROP VIEW items_fts", nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_close(db) == SQLITE_OK)
        store.open()
        store.load()
        precondition(store.items.map(\.id) == ids, "failed repair must preserve history for retry")
    }

    static func verifyOverflowEvictsOCR() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ClipboardStore(directory: dir)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        store.maxAge = ClipboardRetention.forever.maxAge
        let oldest = ClipboardItem(filePath: "/fixture/old.pdf", createdAt: Date(), sourceBundleID: nil)
        let rows = [oldest] + (1..<5_000).map { ClipboardItem(text: "row \($0)", sourceBundleID: nil) }
        precondition(ClipboardStore.importStoredItems(inDatabaseAt: store.dbURL, rows) == rows.count)
        store.load()
        precondition(store.setTextSearchEnabled(true))
        _ = store.search("quartz", filter: .file)
        await store.pendingTextSearch?.value
        precondition(store.search("quartz", filter: .file).isEmpty)
        precondition(store.setExtractedText("quartz", for: oldest, generation: store.extractionGeneration))
        _ = store.search("quartz", filter: .file)
        await store.pendingTextSearch?.value
        precondition(store.search("quartz", filter: .file).map(\.id) == [oldest.id])
        store.addText("overflow", sourceBundleID: nil)
        precondition(store.search("quartz", filter: .file).isEmpty, "deleted OCR row exposed immediately")
        await store.pendingTextSearch?.value
        precondition(store.search("quartz", filter: .file).isEmpty, "deleted OCR row published late")
    }

    static func measureSearchPerformance(recordCount: Int) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-perf-\(recordCount)-\(UUID().uuidString)")
        let store = ClipboardStore(directory: directory)
        defer {
            store.close()
            try? FileManager.default.removeItem(at: directory)
        }
        store.maxAge = ClipboardRetention.forever.maxAge
        let now = Date()
        let entries = (0..<recordCount).map { index in
            let kind: ClipboardItem.Kind = index % 4 == 0 ? .file : index % 4 == 1 ? .image : .text
            return ClipboardItem(
                id: UUID(), kind: kind,
                text: kind == .text
                    ? "project alpha item \(index) invoice status"
                    : kind == .file ? "/fixture/file\(index).pdf" : nil,
                imagePath: kind == .image ? "/fixture/img\(index).png" : nil,
                createdAt: now.addingTimeInterval(Double(-index)),
                sourceBundleID: nil,
                pinnedAt: index % 200 == 0 ? now.addingTimeInterval(Double(-index)) : nil)
        }
        precondition(ClipboardStore.importStoredItems(inDatabaseAt: store.dbURL, entries.reversed()) == recordCount)
        store.load()
        precondition(store.setTextSearchEnabled(true))
        for entry in entries.prefix(min(recordCount, 500)) where entry.kind != .text {
            precondition(store.setExtractedText(
                "receipt gamma \(entry.id.uuidString.prefix(8))", for: entry, generation: store.extractionGeneration))
        }

        let clock = ContinuousClock()
        let captureStart = clock.now
        store.addText("fresh capture benchmark token", sourceBundleID: nil)
        let captureReadyMs = durationMs(captureStart.duration(to: clock.now))

        // Warm memo search p95 (repeating steady query).
        _ = store.search("invoice", filter: .all)
        var warmSamples: [Double] = []
        warmSamples.reserveCapacity(100)
        for _ in 0..<100 {
            let start = clock.now
            _ = store.search("invoice", filter: .all)
            warmSamples.append(durationMs(start.duration(to: clock.now)))
        }
        warmSamples.sort()
        let warmP95 = warmSamples[Int(Double(warmSamples.count - 1) * 0.95)]

        // Uncached FTS search p95 (distinct query terms hitting SQLite FTS each time).
        let uncachedQueries = (0..<40).map { "item \(4 * $0 + 2) invoice" }
        var observed: [(String, [ClipboardItem])] = []
        var ftsSamples: [Double] = []
        ftsSamples.reserveCapacity(uncachedQueries.count)
        for q in uncachedQueries {
            let start = clock.now
            let result = store.search(q, filter: .all)
            ftsSamples.append(durationMs(start.duration(to: clock.now)))
            observed.append((q, result))
        }
        ftsSamples.sort()
        let ftsP95 = ftsSamples[Int(Double(ftsSamples.count - 1) * 0.95)]

        var storedIDs = Set<UUID>()
        ClipboardStore.forEachStoredItem(inDatabaseAt: store.dbURL) { storedIDs.insert($0.id) }
        var staleRows = 0
        for (query, rows) in observed {
            precondition(rows.count == 1, "full-text timing must measure a retained matching item")
            staleRows += rows.filter { !storedIDs.contains($0.id) || !$0.matches(query) }.count
        }
        precondition(staleRows == 0, "stale rows returned by full-text search")
        print(String(
            format: "PERF generated=%d stored_after_limits=%d capture_to_ready_ms=%.3f "
                + "warm_search_p95_ms=%.6f uncached_fts_p95_ms=%.3f stale_rows=%d",
            recordCount, storedIDs.count, captureReadyMs, warmP95, ftsP95, staleRows))
        if recordCount == 1_000 {
            precondition(warmP95 < 16.0, "1k warm search p95 must stay under 16 ms (got \(warmP95) ms)")
        }
    }

    static func durationMs(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }

    static func sameResults(_ actual: [ClipboardItem], _ expected: [ClipboardItem]) -> Bool {
        actual.map(\.id) == expected.map(\.id) && actual.map(\.isPinned) == expected.map(\.isPinned)
    }

    static func compare(_ store: ClipboardStore, phase: String) async throws {
        var stored: [ClipboardItem] = []
        ClipboardStore.forEachStoredItem(inDatabaseAt: store.dbURL) { stored.append($0) }
        let all = Array(stored.reversed())
        let pins = store.items.filter(\.isPinned).sorted { $0.pinnedAt! < $1.pinnedAt! }
        for query in queries {
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            let candidates = trimmed.count < 3 ? store.items : all
            let normal =
                trimmed.isEmpty
                ? store.items.filter { !$0.isPinned }
                : Array(candidates.filter { $0.matches(trimmed) }.prefix(trimmed.count < 3 ? Int.max : 200))
                    .filter { !$0.isPinned }
            let normalPins = trimmed.isEmpty ? pins : pins.filter { $0.matches(trimmed) }
            for filter in ClipboardFilter.allCases {
                _ = store.search("", filter: .all)
                var completed = false
                store.onSearchResultsChanged = { _, _, _ in completed = true }
                let immediate = store.search(query, filter: filter)
                let expectedImmediate = filter.apply(to: normalPins + normal)
                precondition(
                    sameResults(immediate, expectedImmediate), "\(phase): immediate \(query) / \(filter)")
                var expected = expectedImmediate
                if store.textSearchEnabled, !trimmed.isEmpty,
                    filter == .all || filter == .image || filter == .file
                {
                    await store.pendingTextSearch?.value
                    precondition(completed, "missing query publication")
                    let recognized = filter.apply(to: candidates).filter {
                        metadata[$0.id]?.localizedCaseInsensitiveContains(trimmed) == true
                    }
                    let allPins = pins.filter { pin in
                        pin.matches(trimmed) || recognized.contains { $0.id == pin.id }
                    }
                    let ordinaryIDs = Set(normal.map(\.id))
                    let extra = recognized.filter { !$0.isPinned }.prefix(200)
                        .filter { !ordinaryIDs.contains($0.id) }
                    expected = filter.apply(
                        to: allPins + normal + extra.prefix(max(0, 200 - filter.apply(to: normal).count)))
                }
                let actual = store.search(query, filter: filter)
                if store.textSearchEnabled, !metadata.isEmpty, trimmed == "common", filter == .image {
                    precondition(!actual.isEmpty, "ordinary text and OCR files cannot starve image matches")
                }
                precondition(sameResults(actual, expected), "\(phase): settled \(query) / \(filter)")
                precondition(sameResults(store.search(query, filter: filter), expected), "memo differs")
                precondition(Set(actual.map(\.id)).count == actual.count, "duplicate result")
                checks += 1
            }
        }
        store.onSearchResultsChanged = nil
    }

    static func verifyExportThrowsWhenLocked(dbURL: URL) throws {
        var exported = 0
        try ClipboardStore.exportStoredItems(inDatabaseAt: dbURL, busyTimeoutMs: 500) { _ in exported += 1 }
        precondition(exported > 0, "exportStoredItems must succeed on healthy WAL database")

        // Verify a locked non-WAL DB throws SQLITE_BUSY rather than returning an empty backup.
        let lockedURL = dbURL.deletingLastPathComponent().appendingPathComponent("locked-export.sqlite3")
        var locker: OpaquePointer?
        precondition(sqlite3_open_v2(lockedURL.path, &locker, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        defer { sqlite3_close_v2(locker) }
        let createSQL = "PRAGMA journal_mode=DELETE; "
            + "CREATE TABLE items(id TEXT, kind TEXT, text TEXT, image_path TEXT, "
            + "created_at REAL, source_app TEXT, pinned_at REAL);"
        precondition(sqlite3_exec(locker, createSQL, nil, nil, nil) == SQLITE_OK)
        precondition(sqlite3_exec(locker, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)

        var threwOnBusy = false
        do {
            try ClipboardStore.exportStoredItems(inDatabaseAt: lockedURL, busyTimeoutMs: 50) { _ in }
        } catch {
            threwOnBusy = true
        }
        precondition(threwOnBusy, "exportStoredItems must throw instead of silently returning empty on SQLITE_BUSY")
        _ = sqlite3_exec(locker, "ROLLBACK", nil, nil, nil)

        // Verify a missing-schema DB throws instead of silently exporting zero clips.
        let emptySchemaURL = dbURL.deletingLastPathComponent().appendingPathComponent("empty-schema.sqlite3")
        var emptyDB: OpaquePointer?
        precondition(sqlite3_open_v2(emptySchemaURL.path, &emptyDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        sqlite3_close_v2(emptyDB)
        var threwOnBadSchema = false
        do {
            try ClipboardStore.exportStoredItems(inDatabaseAt: emptySchemaURL, busyTimeoutMs: 50) { _ in }
        } catch {
            threwOnBadSchema = true
        }
        precondition(threwOnBadSchema, "exportStoredItems must throw on missing schema")

        // Verify a future user_version DB is refused without altering its user_version.
        let futureDir = dbURL.deletingLastPathComponent().appendingPathComponent("future-clipboard")
        try FileManager.default.createDirectory(at: futureDir, withIntermediateDirectories: true)
        let futureURL = futureDir.appendingPathComponent("clipboard.sqlite3")
        var futureDB: OpaquePointer?
        precondition(sqlite3_open_v2(futureURL.path, &futureDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        precondition(sqlite3_exec(futureDB, "PRAGMA user_version = 999;", nil, nil, nil) == SQLITE_OK)
        sqlite3_close_v2(futureDB)
        let futureStore = ClipboardStore(directory: futureDir)
        futureStore.load()
        precondition(futureStore.items.isEmpty, "downgraded clipboard store stays empty/closed")
        var verifyDB: OpaquePointer?
        precondition(sqlite3_open_v2(futureURL.path, &verifyDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        var verStmt: OpaquePointer?
        var version: Int32 = -1
        if sqlite3_prepare_v2(verifyDB, "PRAGMA user_version;", -1, &verStmt, nil) == SQLITE_OK,
           sqlite3_step(verStmt) == SQLITE_ROW { version = sqlite3_column_int(verStmt, 0) }
        sqlite3_finalize(verStmt)
        sqlite3_close_v2(verifyDB)
        precondition(version == 999, "downgraded clipboard store must leave user_version untouched")
        checks += 4
    }
}
