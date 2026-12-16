import CryptoKit
import Darwin
import Foundation
import SQLite3
import Synchronization

/// Rebuildable workspace evidence only. Never merge legacy aggregate counts or open the word store here.
/// Each instance owns one immutable consent snapshot. Close it before replacing that snapshot.
final class DictationContextIndex: Sendable {
    typealias Policy = DictationSourcePolicy
    typealias DocumentID = Policy.DocumentID

    enum Failure: Error, Equatable {
        case invalidInput, ineligible, unrelatedStore, unsupportedVersion, staleRevision, invalidLink
        case busy, closed, staleScan, sqlite(Int32)
    }

    enum Checkpoint: Sendable { case beforePublish, afterRemoval, afterFirstTerm, beforeCommit }
    enum WriteResult: Sendable { case stored, withdrawn }
    enum Lane: Sendable { case exact, phonetic, fullText }

    struct Term: Sendable {
        let spelling: String
        let weight: Int

        init(_ spelling: String, weight: Int = 1) {
            self.spelling = spelling
            self.weight = weight
        }
    }

    struct Snapshot: Sendable, Equatable {
        let generation: Int64
        let documents: Int64
        let terms: Int64
        let contributions: Int64
        let links: Int64
        let hasFTS: Bool
    }

    struct Configuration: Sendable {
        let url: URL
        let environment: Policy.Environment
        let settings: Policy.Settings
        let extractionVersion: Int64
        let phoneticKey: @Sendable (String) -> String
        var clock: @Sendable () -> Date = { Date() }
        var checkpoint: @Sendable (Checkpoint) throws -> Void = { _ in }
        var revisionIsCurrent: @Sendable (UInt64) -> Bool = { _ in true }
        var enableFTS = true
    }

    private let configuration: Configuration
    private let queue = DispatchQueue(label: "szcast.dictation.context-index", qos: .utility)
    private let admission = Mutex((closed: false, pending: 0))
    private let connection = Mutex<Store?>(nil)

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    func snapshot() async throws -> Snapshot {
        try await perform { store, ticket in
            try store.read(ticket) { try store.snapshot() }
        }
    }

    /// Metadata-only documents cannot contribute body terms or links.
    @discardableResult
    func replace(
        _ descriptor: Policy.SourceDescriptor, terms: [Term], scanID: Int64,
        links: [DocumentID] = []
    ) async throws -> WriteResult {
        guard scanID >= 0 else { throw Failure.invalidInput }
        // Don't queue oversized arrays, but still evaluate withdrawals before rejecting their payloads.
        let payload = terms.count <= 128 && links.count <= 128 ? Payload(terms: terms, links: links) : nil
        return try await perform { store, ticket in
            try store.replace(descriptor, payload: payload, scanID: scanID, ticket: ticket)
        }
    }

    fileprivate struct Payload: Sendable {
        let terms: [Term]
        let links: [DocumentID]
    }

    func remove(_ id: DocumentID, scanID: Int64) async throws {
        guard scanID >= 0, id.rawValue.utf8.count == 68, id.rawValue.hasPrefix("doc_"),
              id.rawValue.utf8.dropFirst(4).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw Failure.invalidInput
        }
        try await perform { store, ticket in try store.remove(id, ticket: ticket, scanID: scanID) }
    }

    /// Inputs are already selected words, not a transcript or user-supplied query expression.
    func lookup(_ words: [String], lane: Lane, limit: Int = 128) async throws -> [String] {
        guard words.count <= 64, (1...128).contains(limit) else { throw Failure.invalidInput }
        return try await perform { store, ticket in
            try store.read(ticket) { try store.lookup(words, lane: lane, limit: limit, ticket: ticket) }
        }
    }

    fileprivate final class Ticket: Sendable {
        let cancelled = Mutex(false)
        func check() throws {
            if cancelled.withLock({ $0 }) { throw CancellationError() }
        }
    }

    // A bounded serial queue keeps blocking SQLite calls off both the main actor and cooperative pool.
    // Only the queue enters the connection lock; no pointer, statement or mutable Store escapes it.
    private func perform<Value: Sendable>(
        _ operation: @escaping @Sendable (Store, Ticket) throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let ticket = Ticket()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                admission.withLock { state in
                    guard !state.closed else { return continuation.resume(throwing: Failure.closed) }
                    guard state.pending < 16 else { return continuation.resume(throwing: Failure.busy) }
                    state.pending += 1
                    queue.async { [self] in
                        let result = Result<Value, Error> {
                            try ticket.check()
                            guard !admission.withLock({ $0.closed }) else { throw Failure.closed }
                            return try connection.withLock { slot in
                                if slot == nil { slot = try Store.open(configuration, ticket: ticket) }
                                guard let store = slot else { throw Failure.closed }
                                defer { if !store.usable { slot = nil } }
                                try store.check(ticket)
                                return try operation(store, ticket)
                            }
                        }
                        admission.withLock { $0.pending -= 1 }
                        continuation.resume(with: result)
                    }
                }
            }
        } onCancel: {
            ticket.cancelled.withLock { $0 = true }
        }
    }

    func close() async {
        admission.withLock { $0.closed = true }
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                connection.withLock { $0 = nil }
                continuation.resume()
            }
        }
    }
}

private extension DictationContextIndex {
    final class Store {
        private static let applicationID: Int64 = 0x535A4358 // SZCX
        private static let version: Int64 = 1
        private let config: Configuration
        private let db: OpaquePointer
        private var fts = false
        private(set) var usable = true
        private var searchGeneration: Int64?

        static func open(_ config: Configuration, ticket: Ticket) throws -> Store {
            let url = config.url
            guard url.isFileURL, url.host?.isEmpty != false, !url.hasDirectoryPath,
                  url.lastPathComponent == "dictation-context.sqlite", config.environment.namespace.isValid,
                  config.extractionVersion > 0, config.environment.policyRevision <= UInt64(Int64.max) else {
                throw Failure.invalidInput
            }
            try ticket.check()
            guard config.revisionIsCurrent(config.environment.policyRevision) else { throw Failure.staleRevision }
            // Publish a complete, closed database by atomic, exclusive rename in the same private directory.
            // Cancellation or disk failure must not strand an unrecognizable file at the real URL.
            var info = stat()
            if lstat(url.path, &info) != 0 {
                guard errno == ENOENT else { throw Failure.invalidInput }
                let stage = url.deletingLastPathComponent().appending(path: UUID().uuidString + ".sqlite")
                let fd = Darwin.open(stage.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw Failure.invalidInput }
                Darwin.close(fd)
                defer { unlink(stage.path) }
                try initialize(config, at: stage, ticket: ticket)
                try config.checkpoint(.beforePublish)
                try ticket.check()
                guard config.revisionIsCurrent(config.environment.policyRevision) else { throw Failure.staleRevision }
                guard renamex_np(stage.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw errno == EEXIST ? Failure.busy : Failure.invalidInput
                }
            } else {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Failure.invalidInput }
            }
            return try Store(config, at: url, fresh: false, ticket: ticket)
        }

        private static func initialize(_ config: Configuration, at url: URL, ticket: Ticket) throws {
            _ = try Store(config, at: url, fresh: true, ticket: ticket)
        }

        private init(_ config: Configuration, at url: URL, fresh: Bool, ticket: Ticket) throws {
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_PRIVATECACHE
            let code = sqlite3_open_v2(url.path, &handle, flags, nil)
            guard code == SQLITE_OK, let handle else {
                sqlite3_close_v2(handle)
                throw Failure.sqlite(code)
            }
            self.db = handle
            self.config = config
            try validate(sqlite3_busy_timeout(handle, 75))
            try execute("PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY; PRAGMA secure_delete=ON;")
            guard try number("PRAGMA foreign_keys") == 1 else { throw Failure.invalidInput }
            try transaction(ticket) {
                if fresh {
                    try execute(Self.schema)
                    try execute("PRAGMA application_id=\(Self.applicationID); PRAGMA user_version=\(Self.version);")
                    try run("INSERT INTO meta VALUES(1,?,?,?,?,0,0)", [
                        String(Self.version), String(config.extractionVersion), String(config.environment.policyRevision),
                        opaque("namespace:v1")
                    ])
                } else {
                    guard try number("PRAGMA application_id") == Self.applicationID else { throw Failure.unrelatedStore }
                    guard try number("PRAGMA user_version") == Self.version,
                          try number("SELECT schema_version FROM meta WHERE singleton=1") == Self.version else {
                        throw Failure.unsupportedVersion
                    }
                }
                guard try run("SELECT namespace FROM meta").first == opaque("namespace:v1") else {
                    throw Failure.unrelatedStore
                }
                let extractor = try number("SELECT extractor FROM meta")
                let policy = try number("SELECT policy FROM meta")
                guard extractor <= config.extractionVersion else { throw Failure.unsupportedVersion }
                guard policy <= Int64(config.environment.policyRevision) else { throw Failure.staleRevision }
                if extractor != config.extractionVersion || policy != Int64(config.environment.policyRevision) {
                    try execute("DELETE FROM documents; DELETE FROM projects; DELETE FROM terms; DELETE FROM withdrawals;")
                    try run("UPDATE meta SET extractor=?,policy=?", [
                        String(config.extractionVersion), String(config.environment.policyRevision)
                    ])
                    try advance()
                }
                if !fresh { try configureSearch() }
            }
        }

        deinit { sqlite3_close_v2(db) }

        func checkRevision() throws {
            guard usable else { throw Failure.closed }
            guard config.revisionIsCurrent(config.environment.policyRevision) else { throw Failure.staleRevision }
        }

        func check(_ ticket: Ticket) throws {
            try ticket.check()
            try checkRevision()
        }

        func read<Value>(_ ticket: Ticket, _ body: () throws -> Value) throws -> Value {
            try transaction(ticket, writing: false) {
                try checkStoredRevision()
                return try body()
            }
        }

        private func transaction<Value>(
            _ ticket: Ticket, writing: Bool = true, _ body: () throws -> Value
        ) throws -> Value {
            try check(ticket)
            try execute(writing ? "BEGIN IMMEDIATE" : "BEGIN")
            do {
                let result = try body()
                let generation = fts ? try number("SELECT generation FROM meta") : nil
                try check(ticket)
                try execute("COMMIT")
                searchGeneration = generation
                return result
            } catch {
                let failure = error
                if sqlite3_get_autocommit(db) == 0 {
                    do { try execute("ROLLBACK") } catch { usable = false }
                }
                throw failure
            }
        }

        private func advance() throws {
            let timestamp = config.clock().timeIntervalSince1970
            guard timestamp.isFinite else { throw Failure.invalidInput }
            try run("UPDATE meta SET generation=generation+1, modified=?", [String(timestamp)])
            try config.checkpoint(.beforeCommit)
        }

        private func configureSearch() throws {
            // Connection-local FTS avoids extra persisted copies and keeps the main file portable without FTS5.
            guard config.enableFTS else { return }
            do {
                try execute("CREATE VIRTUAL TABLE temp.term_search USING fts5(normalized,preferred)")
            } catch {
                guard String(cString: sqlite3_errmsg(db)) == "no such module: fts5" else { throw error }
                return
            }
            fts = true
            try rebuildSearch()
        }

        private func rebuildSearch() throws {
            try execute("DELETE FROM term_search")
            try execute("INSERT INTO term_search(rowid,normalized,preferred) SELECT id,normalized,preferred FROM terms")
        }

        private static let schema = """
        CREATE TABLE meta(singleton INTEGER PRIMARY KEY CHECK(singleton=1),schema_version INTEGER NOT NULL,
            extractor INTEGER NOT NULL,policy INTEGER NOT NULL,namespace TEXT NOT NULL,
            generation INTEGER NOT NULL,modified REAL NOT NULL);
        CREATE TABLE projects(id TEXT PRIMARY KEY,root TEXT NOT NULL,kind TEXT NOT NULL,UNIQUE(id,root));
        CREATE TABLE documents(id TEXT PRIMARY KEY,root TEXT NOT NULL,project TEXT,kind TEXT NOT NULL,
            signature TEXT NOT NULL,seen INTEGER NOT NULL,FOREIGN KEY(project,root) REFERENCES projects(id,root));
        CREATE INDEX documents_seen ON documents(root,seen);
        CREATE INDEX documents_project ON documents(project);
        CREATE TABLE withdrawals(document TEXT PRIMARY KEY,through_scan INTEGER NOT NULL) WITHOUT ROWID;
        CREATE TABLE terms(id INTEGER PRIMARY KEY,normalized TEXT UNIQUE NOT NULL,preferred TEXT NOT NULL,phonetic TEXT NOT NULL);
        CREATE INDEX terms_phonetic ON terms(phonetic);
        CREATE TABLE evidence(document TEXT REFERENCES documents(id) ON DELETE CASCADE,
            term INTEGER REFERENCES terms(id) ON DELETE CASCADE,spelling TEXT NOT NULL,
            weight INTEGER NOT NULL CHECK(weight BETWEEN 1 AND 100),PRIMARY KEY(document,term)) WITHOUT ROWID;
        CREATE INDEX evidence_term ON evidence(term,weight DESC,spelling,document);
        CREATE TABLE links(source TEXT REFERENCES documents(id) ON DELETE CASCADE,
            target TEXT REFERENCES documents(id) ON DELETE CASCADE,relation TEXT NOT NULL,
            CHECK(source<>target),PRIMARY KEY(source,target,relation)) WITHOUT ROWID;
        CREATE INDEX links_target ON links(target);
        """

        func snapshot() throws -> Snapshot {
            return try Snapshot(
                generation: number("SELECT generation FROM meta"), documents: number("SELECT count(*) FROM documents"),
                terms: number("SELECT count(*) FROM terms"), contributions: number("SELECT count(*) FROM evidence"),
                links: number("SELECT count(*) FROM links"), hasFTS: fts
            )
        }

        private func checkStoredRevision() throws {
            guard try number("PRAGMA application_id") == Self.applicationID else { throw Failure.unrelatedStore }
            guard try number("PRAGMA user_version") == Self.version,
                  try number("SELECT schema_version FROM meta WHERE singleton=1") == Self.version else {
                throw Failure.unsupportedVersion
            }
            guard try number("SELECT count(*) FROM meta WHERE singleton=1 AND policy=? AND extractor=? AND namespace=?", [
                String(config.environment.policyRevision), String(config.extractionVersion), opaque("namespace:v1")
            ]) == 1 else { throw Failure.staleRevision }
            if fts, try number("SELECT generation FROM meta") != searchGeneration { try rebuildSearch() }
        }

        private func opaque(_ value: String) -> String {
            let key = SymmetricKey(data: config.environment.namespace.bytes)
            let digest = HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: key)
            return Data(digest).base64EncodedString()
        }

        private func signature(_ descriptor: Policy.SourceDescriptor, _ decision: Policy.Decision) -> String {
            let identity = descriptor.fileIdentity.map { "\($0.fileNumber):\($0.volumeID)" } ?? ""
            let time = descriptor.modifiedAt?.timeIntervalSince1970.bitPattern ?? 0
            let key = "\(config.extractionVersion):\(decision.eligibility.rawValue):\(descriptor.size ?? 0):\(time)"
            return opaque("signature:\(key):\(identity)")
        }

        private static func validWord(_ word: String) -> Bool {
            guard !word.isEmpty, word.utf8.count <= 128, word.contains(where: \.isLetter),
                  word.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return false }
            return !DictationVocabularyExtractor.isSensitiveTextOrPath(word)
                && !DictationVocabularyExtractor.looksLikeSecretValue(word)
        }

        func replace(
            _ descriptor: Policy.SourceDescriptor, payload: Payload?, scanID: Int64, ticket: Ticket
        ) throws -> WriteResult {
            let decision = Policy.evaluate(descriptor, environment: config.environment, settings: config.settings)
            guard decision.eligibility != .reject, let doc = decision.documentID?.rawValue else {
                guard descriptor.policyRevision == config.environment.policyRevision,
                      [.deniedByPolicy, .categoryDisabled, .mirrorDisabled, .policyDisabled, .sensitiveContent,
                       .packageOrBundle, .symlinkDetected, .datalessPlaceholder, .unsupportedSpecialFile,
                       .unreadableOrUnknown, .missingRequiredMetadata, .emptyFile].contains(decision.reason),
                      config.environment.roots.contains(where: { $0.id == descriptor.rootID }),
                      !descriptor.rootID.rawValue.utf8.contains(0),
                      !descriptor.relativeComponents.contains(where: { $0.utf8.contains(0) }) else { throw Failure.ineligible }
                let id = Policy.deriveDocumentID(namespace: config.environment.namespace, rootID: descriptor.rootID,
                                                 relativeComponents: descriptor.relativeComponents)
                try remove(id, ticket: ticket, scanID: scanID)
                return .withdrawn
            }
            if decision.eligibility == .metadataOnly, payload?.terms.isEmpty != true || payload?.links.isEmpty != true {
                // A downgrade must retire the previous body even if extraction finished with stale inputs.
                try remove(DocumentID(rawValue: doc), ticket: ticket, scanID: scanID)
                return .withdrawn
            }
            guard let payload else { throw Failure.invalidInput }
            let terms = payload.terms
            let links = payload.links
            let root = opaque("root:" + descriptor.rootID.rawValue.precomposedStringWithCanonicalMapping)
            let project = decision.projectID?.rawValue
            let fingerprint = signature(descriptor, decision)
            try transaction(ticket) {
                try checkStoredRevision()
                try checkScan(doc, scanID: scanID)
                guard try number("SELECT count(*) FROM withdrawals WHERE document=? AND through_scan>=?", [
                    doc, String(scanID)
                ]) == 0 else { throw Failure.staleScan }
                try run("DELETE FROM withdrawals WHERE document=?", [doc])
                var affected = try detach(doc)
                try config.checkpoint(.afterRemoval)
                if let project, let kind = decision.projectKind {
                    try run("INSERT OR IGNORE INTO projects VALUES(?,?,?)", [project, root, kind.rawValue])
                }
                try run("""
                    INSERT INTO documents(id,root,project,kind,signature,seen) VALUES(?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET root=excluded.root,project=excluded.project,
                        kind=excluded.kind,signature=excluded.signature,seen=excluded.seen
                    """, [doc, root, project, descriptor.sourceKind.rawValue, fingerprint, String(scanID)])
                // Reclassification invalidates incoming edges that no longer belong to this project.
                try run("""
                    DELETE FROM links WHERE target=? AND source NOT IN
                        (SELECT id FROM documents WHERE root=? AND project=?)
                    """, [doc, root, project])
                for (offset, term) in terms.enumerated() {
                    try check(ticket)
                    let id = try add(term, to: doc)
                    affected.insert(id)
                    if offset == 0 { try config.checkpoint(.afterFirstTerm) }
                }
                for target in Set(links) {
                    try check(ticket)
                    guard let project, target.rawValue != doc,
                          try number("SELECT count(*) FROM documents WHERE id=? AND root=? AND project=?", [
                              target.rawValue, root, project
                          ]) == 1 else { throw Failure.invalidLink }
                    try run("INSERT INTO links VALUES(?,?,'internal')", [doc, target.rawValue])
                }
                try reconcile(affected, ticket: ticket)
                try advance()
            }
            return .stored
        }

        private func checkScan(_ id: String, scanID: Int64) throws {
            guard try number("SELECT count(*) FROM documents WHERE id=? AND seen>?", [id, String(scanID)]) == 0 else {
                throw Failure.staleScan
            }
        }

        private func add(_ term: Term, to document: String) throws -> String {
            guard Self.validWord(term.spelling), (1...100).contains(term.weight) else { throw Failure.invalidInput }
            let spelling = term.spelling.precomposedStringWithCanonicalMapping
            let normalized = spelling.lowercased().precomposedStringWithCanonicalMapping
            let key = config.phoneticKey(normalized)
            guard key.utf8.count <= 128, key.allSatisfy({ $0.isLetter || $0.isNumber }) else { throw Failure.invalidInput }
            try run("INSERT OR IGNORE INTO terms(normalized,preferred,phonetic) VALUES(?,?,?)", [normalized, spelling, key])
            let id = String(try number("SELECT id FROM terms WHERE normalized=?", [normalized]))
            try run("""
                INSERT INTO evidence VALUES(?,?,?,?) ON CONFLICT(document,term) DO UPDATE SET
                    spelling=excluded.spelling,weight=excluded.weight
                    WHERE excluded.weight>weight OR (excluded.weight=weight AND excluded.spelling<spelling)
                """, [document, id, spelling, String(term.weight)])
            return id
        }

        private func detach(_ doc: String) throws -> Set<String> {
            let old = try run("SELECT term FROM evidence WHERE document=?", [doc])
            try run("DELETE FROM links WHERE source=?", [doc])
            try run("DELETE FROM evidence WHERE document=?", [doc])
            return Set(old)
        }

        func remove(_ id: DocumentID, ticket: Ticket, scanID: Int64) throws {
            try transaction(ticket) {
                try checkStoredRevision()
                try checkScan(id.rawValue, scanID: scanID)
                let through = try number("SELECT coalesce(max(through_scan),-1) FROM withdrawals WHERE document=?",
                                         [id.rawValue])
                guard scanID > through else { return }
                // A delayed job must not resurrect a withdrawal, even if no row existed when revoked.
                try run("""
                    INSERT INTO withdrawals(document,through_scan) VALUES(?,?) ON CONFLICT(document) DO UPDATE SET
                        through_scan=max(withdrawals.through_scan,excluded.through_scan)
                    """, [id.rawValue, String(scanID)])
                let affected = try detach(id.rawValue)
                try run("DELETE FROM documents WHERE id=?", [id.rawValue])
                try reconcile(affected, ticket: ticket)
                try advance()
            }
        }

        private func reconcile(_ ids: Set<String>, ticket: Ticket) throws {
            for id in ids {
                try check(ticket)
                if fts { try run("DELETE FROM term_search WHERE rowid=?", [id]) }
                let spelling = try run("""
                    SELECT spelling FROM evidence WHERE term=? ORDER BY weight DESC,spelling,document LIMIT 1
                    """, [id]).first
                if let spelling {
                    try run("UPDATE terms SET preferred=? WHERE id=?", [spelling, id])
                    if fts {
                        try run("""
                            INSERT INTO term_search(rowid,normalized,preferred)
                            SELECT id,normalized,preferred FROM terms WHERE id=?
                            """, [id])
                    }
                } else {
                    try run("DELETE FROM terms WHERE id=?", [id])
                }
            }
            try execute("DELETE FROM projects WHERE NOT EXISTS(SELECT 1 FROM documents WHERE project=projects.id)")
        }

        func lookup(_ words: [String], lane: Lane, limit: Int, ticket: Ticket) throws -> [String] {
            var hits: [String] = []
            var seen = Set<String>()
            for word in words where Self.validWord(word) {
                try check(ticket)
                let normalized = word.lowercased().precomposedStringWithCanonicalMapping
                let sql: String
                let key: String
                switch lane {
                case .fullText where fts:
                    sql = "SELECT preferred FROM term_search WHERE term_search MATCH ? ORDER BY rowid LIMIT ?"
                    key = "\"" + normalized.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                case .phonetic:
                    sql = "SELECT preferred FROM terms WHERE phonetic=? ORDER BY normalized LIMIT ?"
                    key = config.phoneticKey(normalized)
                case .exact, .fullText:
                    sql = "SELECT preferred FROM terms WHERE normalized=? LIMIT ?"
                    key = normalized
                }
                guard !key.isEmpty else { continue }
                for hit in try run(sql, [key, String(limit)]) where seen.insert(hit).inserted {
                    hits.append(hit)
                    if hits.count == limit { return hits }
                }
            }
            try check(ticket)
            return hits
        }

        private func validate(_ code: Int32) throws {
            switch code {
            case SQLITE_OK: break
            case SQLITE_BUSY, SQLITE_LOCKED: throw Failure.busy
            default: throw Failure.sqlite(code)
            }
        }

        // Only constant schema and control SQL goes through exec. Values always use bound parameters.
        private func execute(_ sql: String) throws {
            try validate(sqlite3_exec(db, sql, nil, nil, nil))
        }

        private func number(_ sql: String, _ values: [String?] = []) throws -> Int64 {
            guard let first = try run(sql, values).first, let number = Int64(first) else { throw Failure.invalidInput }
            return number
        }

        @discardableResult
        private func run(_ sql: String, _ values: [String?] = []) throws -> [String] {
            var statement: OpaquePointer?
            try validate(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
            guard let statement else { throw Failure.invalidInput }
            defer { sqlite3_finalize(statement) }
            guard Int(sqlite3_bind_parameter_count(statement)) == values.count else { throw Failure.invalidInput }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (offset, value) in values.enumerated() {
                let index = Int32(offset + 1)
                if let value {
                    guard !value.utf8.contains(0) else { throw Failure.invalidInput }
                    try validate(sqlite3_bind_text(statement, index, value, -1, transient))
                } else {
                    try validate(sqlite3_bind_null(statement, index))
                }
            }
            var result: [String] = []
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return result }
                guard code == SQLITE_ROW else { try validate(code); throw Failure.invalidInput }
                guard result.count < 128, let text = sqlite3_column_text(statement, 0) else { throw Failure.invalidInput }
                result.append(String(cString: text))
            }
        }
    }
}
