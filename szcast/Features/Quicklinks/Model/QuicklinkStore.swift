import Foundation
import SQLite3

// Spelled as the C macro in sqlite3.h, which isn't imported into Swift.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite library of authored quicklinks, never deleted. See docs/features/quicklinks.md#storage.
@MainActor
@Observable
final class QuicklinkStore {
    /// Display order is `Quicklink.precedes`: pinned first by pin time, then the rest by name.
    private(set) var quicklinks: [Quicklink] = []
    /// An incomplete library cannot authorize edits or shortcut pruning.
    private(set) var isAvailable = false
    var onChange: (([Quicklink]) -> Void)?

    private static let schema = """
        CREATE TABLE IF NOT EXISTS quicklinks(
          id TEXT PRIMARY KEY NOT NULL,
          name TEXT NOT NULL,
          link TEXT NOT NULL,
          open_with TEXT,
          icon TEXT,
          in_root_search INTEGER NOT NULL DEFAULT 1,
          pinned_at REAL,
          created_at REAL NOT NULL,
          is_enabled INTEGER NOT NULL DEFAULT 1,
          icon_path TEXT
        );
        """

    private let dbURL: URL
    @ObservationIgnored private var db: OpaquePointer?
    @ObservationIgnored private var upsertStmt: OpaquePointer?
    @ObservationIgnored private var loadStmt: OpaquePointer?
    @ObservationIgnored private var deleteStmt: OpaquePointer?

    /// `directory` defaults per channel; the harness passes a throwaway one.
    init(directory: URL? = nil) {
        let base = directory ?? Self.defaultDirectory
        dbURL = base.appendingPathComponent("quicklinks.sqlite3")
        try? FileManager.default.createDirectory(
            at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
        isAvailable = openDatabase()
        // A failed open leaves the file alone: this is authored data, so report, never delete.
        if !isAvailable { closeDatabase() }
    }

    /// Under Application Support, the same per-channel root snippets use.
    private static var defaultDirectory: URL {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.sauravsz.szcast"
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundleID, isDirectory: true)
    }

    // Isolated so teardown may touch the main-actor pointers; the release is already on main.
    isolated deinit {
        closeDatabase()
    }

    func load() {
        guard let stmt = loadStmt else {
            isAvailable = false
            return
        }
        var loaded: [Quicklink] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW, let row = Self.row(stmt) {
            loaded.append(row)
            status = sqlite3_step(stmt)
        }
        sqlite3_reset(stmt)
        isAvailable = status == SQLITE_DONE
        guard isAvailable else { return }
        quicklinks = loaded.sorted(by: Quicklink.precedes)
        ensureChatGPTQuicklinkIcons()
    }

    /// A disabled quicklink is offered nowhere, so every surface lists this, not `quicklinks`.
    var enabled: [Quicklink] { quicklinks.filter(\.isEnabled) }

    func enabled(matching query: String) -> [Quicklink] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return enabled }
        return enabled.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    func quicklink(id: UUID) -> Quicklink? {
        quicklinks.first { $0.id == id }
    }

    func quicklink(entryID: String) -> Quicklink? {
        Quicklink.id(fromEntryID: entryID).flatMap(quicklink)
    }

    private static let seededDefaultsKey = "szcastQuicklinksSeededDefaults"

    /// Seeds standard web search and fallback quicklinks on first run.
    func seedDefaultsIfNeeded() {
        let defaults = UserDefaults.standard
        defer { ensureChatGPTQuicklinkIcons() }
        guard !defaults.bool(forKey: Self.seededDefaultsKey) else { return }
        for quicklink in DefaultQuicklinks.all {
            if self.quicklink(id: quicklink.id) == nil && !quicklinks.contains(where: { $0.name == quicklink.name }) {
                _ = try? add(quicklink)
            }
        }
        defaults.set(true, forKey: Self.seededDefaultsKey)
    }

    /// Guarantees that ChatGPT quicklinks have the modern white-squircle OpenAI rosette favicon.
    func ensureChatGPTQuicklinkIcons(in directory: URL = QuicklinkFaviconService.iconsDirectory) {
        guard let pngData = ChatGPTIconProvider.generatePNGData() else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let chatGPTIDs = Set([
            DefaultQuicklinks.chatGPTWebSearchUUID,
            DefaultQuicklinks.chatGPTUUID
        ])
        for id in chatGPTIDs {
            syncChatGPTIcon(id: id, pngData: pngData, in: directory)
        }
        for link in quicklinks where !chatGPTIDs.contains(link.id) && isChatGPTHost(link.link) {
            syncChatGPTIcon(id: link.id, pngData: pngData, in: directory)
        }
    }

    private func isChatGPTHost(_ rawLink: String) -> Bool {
        guard let host = QuicklinkFaviconService.extractHost(from: rawLink) else { return false }
        return host == "chatgpt.com"
            || host.hasSuffix(".chatgpt.com")
            || host == "chat.openai.com"
    }

    private func syncChatGPTIcon(id: UUID, pngData: Data, in directory: URL) {
        let path = QuicklinkFaviconService.iconPath(for: id, in: directory)
        if let existing = quicklink(id: id) {
            if let existingPath = existing.iconPath, existingPath != path,
                FileManager.default.fileExists(atPath: existingPath)
            {
                return
            }
            if existing.iconSymbol != nil, existing.iconPath == nil {
                return
            }
        }
        let url = URL(fileURLWithPath: path)
        if (try? Data(contentsOf: url)) != pngData {
            try? pngData.write(to: url, options: .atomic)
        }
        if let link = quicklink(id: id), link.iconPath != path {
            var updated = link
            updated.iconPath = path
            try? update(updated)
        }
    }

    // Takes a whole draft, so adding an option doesn't churn every call site.
    @discardableResult
    func add(_ draft: Quicklink) throws(QuicklinkError) -> Quicklink {
        let value = try validated(draft, among: quicklinks)
        try write(value)
        return value
    }

    func update(_ draft: Quicklink) throws(QuicklinkError) {
        guard quicklinks.contains(where: { $0.id == draft.id }) else { return }
        try write(validated(draft, among: quicklinks))
    }

    func remove(id: UUID) throws(QuicklinkError) {
        guard isAvailable, let stmt = deleteStmt else { throw .storageUnavailable }
        sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
        let status = sqlite3_step(stmt)
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        guard status == SQLITE_DONE else { throw .storageUnavailable }
        if let removed = quicklink(id: id), let path = removed.iconPath {
            try? FileManager.default.removeItem(atPath: path)
        }
        commit(quicklinks.filter { $0.id != id })
    }

    func togglePinned(id: UUID) throws(QuicklinkError) {
        guard var value = quicklink(id: id) else { return }
        value.pinnedAt = value.isPinned ? nil : Date()
        try write(value)
    }

    func setEnabled(_ enabled: Bool, id: UUID) throws(QuicklinkError) {
        guard var value = quicklink(id: id), value.isEnabled != enabled else { return }
        value.isEnabled = enabled
        try write(value)
    }

    func setShowsInRootSearch(_ shows: Bool, id: UUID) throws(QuicklinkError) {
        guard var value = quicklink(id: id), value.showsInRootSearch != shows else { return }
        value.showsInRootSearch = shows
        try write(value)
    }

    /// "Duplicate": a new identity, so references stay with the original, plus a distinct name.
    @discardableResult
    func duplicate(id: UUID) throws(QuicklinkError) -> Quicklink {
        guard let source = quicklink(id: id) else { throw .storageUnavailable }
        let newID = UUID()
        var newIconPath: String?
        if let sourcePath = source.iconPath, FileManager.default.fileExists(atPath: sourcePath) {
            let sourceURL = URL(fileURLWithPath: sourcePath)
            let destURL = sourceURL.deletingLastPathComponent().appendingPathComponent("\(newID.uuidString.lowercased()).png")
            if (try? FileManager.default.copyItem(at: sourceURL, to: destURL)) != nil {
                newIconPath = destURL.path
            }
        }
        return try add(
            Quicklink(
                id: newID,
                name: Self.uniqueName(basedOn: source.name, taken: quicklinks.map(\.name)),
                link: source.link, openWithBundleID: source.openWithBundleID,
                iconSymbol: source.iconSymbol, iconPath: newIconPath, isEnabled: source.isEnabled,
                showsInRootSearch: source.showsInRootSearch))
    }

    @discardableResult
    func append(_ incoming: [Quicklink]) -> [Quicklink] {
        insert(incoming, replacing: false)
    }

    @discardableResult
    func replace(with incoming: [Quicklink]) -> Int {
        insert(Self.sanitized(incoming), replacing: true).count
    }

    private func insert(_ incoming: [Quicklink], replacing: Bool) -> [Quicklink] {
        guard isAvailable else { return [] }
        // Validate the whole batch before deleting on replace so an invalid row cannot wipe valid data.
        var preview = replacing ? [] : quicklinks
        var validatedBatch: [Quicklink] = []
        for candidate in incoming {
            do {
                let value = try validated(candidate, among: preview)
                preview.removeAll { $0.id == value.id }
                preview.append(value)
                validatedBatch.append(value)
            } catch .duplicateName {
                continue
            } catch {
                if replacing { return [] }
                continue
            }
        }
        guard execute("BEGIN IMMEDIATE") else { return [] }
        let oldIconPaths = replacing ? quicklinks.compactMap(\.iconPath) : []
        var library = replacing ? [] : quicklinks
        var added: [Quicklink] = []
        var succeeded = !replacing || execute("DELETE FROM quicklinks")
        for value in validatedBatch where succeeded {
            succeeded = upsert(value)
            library.removeAll { $0.id == value.id }
            library.append(value)
            added.append(value)
        }
        guard succeeded, execute("COMMIT") else {
            execute("ROLLBACK")
            return []
        }
        if replacing, !oldIconPaths.isEmpty {
            let keptPaths = Set(library.compactMap(\.iconPath))
            for path in oldIconPaths where !keptPaths.contains(path) {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        commit(library.sorted(by: Quicklink.precedes))
        return added
    }

    @discardableResult
    private func execute(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func write(_ value: Quicklink) throws(QuicklinkError) {
        guard isAvailable, upsert(value) else { throw .storageUnavailable }
        var updated = quicklinks.filter { $0.id != value.id }
        updated.append(value)
        commit(updated.sorted(by: Quicklink.precedes))
    }

    private func upsert(_ value: Quicklink) -> Bool {
        guard let stmt = upsertStmt else { return false }
        sqlite3_bind_text(stmt, 1, value.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, value.name, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, value.link, -1, SQLITE_TRANSIENT)
        bind(stmt, 4, value.openWithBundleID)
        bind(stmt, 5, value.iconSymbol)
        sqlite3_bind_int(stmt, 6, value.isEnabled ? 1 : 0)
        sqlite3_bind_int(stmt, 7, value.showsInRootSearch ? 1 : 0)
        if let pinnedAt = value.pinnedAt {
            sqlite3_bind_double(stmt, 8, pinnedAt.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 8)
        }
        sqlite3_bind_double(stmt, 9, value.createdAt.timeIntervalSince1970)
        bind(stmt, 10, value.iconPath)
        let status = sqlite3_step(stmt)
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        return status == SQLITE_DONE
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func commit(_ updated: [Quicklink]) {
        guard updated != quicklinks else { return }
        quicklinks = updated
        onChange?(updated)
    }

    private func validated(
        _ draft: Quicklink, among library: [Quicklink]
    ) throws(QuicklinkError) -> Quicklink {
        guard isAvailable else { throw .storageUnavailable }
        var value = draft
        value.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.link = draft.link.trimmingCharacters(in: .whitespacesAndNewlines)
        value.iconSymbol =
            draft.iconSymbol?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        value.iconPath =
            draft.iconPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        value.openWithBundleID =
            draft.openWithBundleID?
            .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        guard !value.name.isEmpty else { throw .emptyName }
        guard !value.link.isEmpty else { throw .emptyLink }
        guard !value.name.contains("\0"), !value.link.contains("\0") else {
            throw .invalidCharacter
        }
        // A templated link is only knowable once filled, so it is reported at open time.
        guard
            QuicklinkDestination.containsPlaceholder(value.link)
                || QuicklinkDestination.detect(value.link) != nil
        else { throw .unresolvableLink }
        guard
            !library.contains(where: {
                $0.id != value.id
                    && $0.name.compare(value.name, options: .caseInsensitive) == .orderedSame
            })
        else { throw .duplicateName }
        return value
    }

    private static func uniqueName(basedOn name: String, taken: [String]) -> String {
        let folded = Set(taken.map { $0.folding(options: [.caseInsensitive], locale: .current) })
        var candidate = name + " Copy"
        var suffix = 2
        while folded.contains(candidate.folding(options: [.caseInsensitive], locale: .current)) {
            candidate = "\(name) Copy \(suffix)"
            suffix += 1
        }
        return candidate
    }

    private static func sanitized(_ values: [Quicklink]) -> [Quicklink] {
        var ids = Set<UUID>()
        // Copy-and-clean rather than rebuild, so a new option can never be dropped on import.
        return values.filter { ids.insert($0.id).inserted }
    }

    // MARK: - SQLite

    private static let schemaApplicationID: Int32 = 0x535A_514C // "SZQL"
    private static let supportedSchemaVersion: Int32 = 1

    private static func readPragmaInt(_ pragma: String, in db: OpaquePointer) -> Int32? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA \(pragma);", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int(stmt, 0)
    }

    private static func isCompatibleSchema(in db: OpaquePointer) -> Bool {
        guard let appID = readPragmaInt("application_id", in: db),
              let version = readPragmaInt("user_version", in: db) else { return false }
        if appID != 0 && appID != schemaApplicationID { return false }
        return version <= supportedSchemaVersion
    }

    private func openDatabase() -> Bool {
        let existed = FileManager.default.fileExists(atPath: dbURL.path)
        var handle: OpaquePointer?
        guard
            sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
                == SQLITE_OK,
            let handle
        else {
            if let handle { sqlite3_close_v2(handle) }
            return false
        }
        if !existed {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dbURL.path)
        }
        sqlite3_busy_timeout(handle, 5_000)
        // Refuse newer schemas before touching journal mode or tables.
        guard Self.isCompatibleSchema(in: handle),
            sqlite3_exec(handle, "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;", nil, nil, nil)
                == SQLITE_OK,
            sqlite3_exec(handle, Self.schema, nil, nil, nil) == SQLITE_OK
        else {
            sqlite3_close_v2(handle)
            return false
        }
        self.db = handle
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dbURL.path)
        ensureColumn("is_enabled", definition: "INTEGER NOT NULL DEFAULT 1")
        ensureColumn("icon_path", definition: "TEXT")
        // After the schema, so a column added later can be indexed the same way.
        sqlite3_exec(
            handle,
            "CREATE INDEX IF NOT EXISTS quicklinks_pinned_at ON quicklinks(pinned_at) WHERE pinned_at IS NOT NULL",
            nil, nil, nil)
        guard sqlite3_exec(
            handle,
            "PRAGMA application_id = \(Self.schemaApplicationID); PRAGMA user_version = \(Self.supportedSchemaVersion);",
            nil, nil, nil) == SQLITE_OK
        else {
            sqlite3_close_v2(handle)
            self.db = nil
            return false
        }
        upsertStmt = prepare(
            """
            INSERT INTO quicklinks(id, name, link, open_with, icon, is_enabled, in_root_search, pinned_at, created_at, icon_path)
            VALUES(?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET
              name = excluded.name, link = excluded.link, open_with = excluded.open_with,
              icon = excluded.icon, is_enabled = excluded.is_enabled,
              in_root_search = excluded.in_root_search, pinned_at = excluded.pinned_at,
              icon_path = excluded.icon_path
            """
        )
        // Both statements name columns in struct order, which `is_enabled` was appended after.
        loadStmt = prepare(
            """
            SELECT id, name, link, open_with, icon, is_enabled, in_root_search, pinned_at, created_at, icon_path
            FROM quicklinks
            """
        )
        deleteStmt = prepare("DELETE FROM quicklinks WHERE id = ?")
        return upsertStmt != nil && loadStmt != nil && deleteStmt != nil
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        return stmt
    }

    private func ensureColumn(_ name: String, definition: String) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(quicklinks)", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        var exists = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let colName = sqlite3_column_text(stmt, 1), String(cString: colName) == name {
                exists = true
                break
            }
        }
        if !exists {
            sqlite3_exec(db, "ALTER TABLE quicklinks ADD COLUMN \(name) \(definition)", nil, nil, nil)
        }
    }

    private func closeDatabase() {
        [upsertStmt, loadStmt, deleteStmt].forEach { sqlite3_finalize($0) }
        upsertStmt = nil
        loadStmt = nil
        deleteStmt = nil
        sqlite3_close_v2(db)
        db = nil
    }

    private static func row(_ stmt: OpaquePointer?) -> Quicklink? {
        guard let idString = columnString(stmt, 0), let id = UUID(uuidString: idString),
            let name = columnString(stmt, 1), let link = columnString(stmt, 2)
        else { return nil }
        return Quicklink(
            id: id, name: name, link: link, openWithBundleID: columnString(stmt, 3),
            iconSymbol: columnString(stmt, 4),
            iconPath: columnString(stmt, 9),
            isEnabled: sqlite3_column_int(stmt, 5) != 0,
            showsInRootSearch: sqlite3_column_int(stmt, 6) != 0,
            pinnedAt: columnDate(stmt, 7),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)))
    }

    private static func columnDate(_ stmt: OpaquePointer?, _ index: Int32) -> Date? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    private static func columnString(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        return String(bytes: UnsafeBufferPointer(start: ptr, count: count), encoding: .utf8)
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
