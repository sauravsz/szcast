import AppKit
import Foundation
import Synchronization

@main
@MainActor
struct LifecycleStressTest {
    typealias Policy = DictationSourcePolicy
    typealias Rank = DictationContextRanking
    typealias Gate = DictationContextGate
    typealias ContextIndex = DictationContextIndex

    private enum StressFailure: Error, CustomStringConvertible {
        case failed(String)
        var description: String {
            if case .failed(let msg) = self { return msg }
            return ""
        }
    }

    private static var failures = 0
    private static var assertions = 0
    private static var firstFailureContext: String?

    private struct SplitMix64 {
        private var state: UInt64
        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func nextInt(upperBound: Int) -> Int {
            Int(next() % UInt64(max(1, upperBound)))
        }
    }

    private final class VirtualClockState: @unchecked Sendable {
        private let lock = Mutex<(date: Date, instant: ContinuousClock.Instant)>((
            date: Date(timeIntervalSince1970: 1_766_000_000),
            instant: ContinuousClock.now
        ))

        func currentDate() -> Date { lock.withLock { $0.date } }
        func currentInstant() -> ContinuousClock.Instant { lock.withLock { $0.instant } }

        func advance(seconds: TimeInterval, milliseconds: Int) {
            lock.withLock { state in
                state.date = state.date.addingTimeInterval(seconds)
                state.instant = state.instant.advanced(by: .milliseconds(milliseconds))
            }
        }
    }

    private actor GatedFileSearchProbe {
        private var active = 0
        private var maxActive = 0
        private var waiting: [String: CheckedContinuation<[FileSearchResult], Never>] = [:]
        private var failNext = false
        private let home = URL(fileURLWithPath: "/Users/fixture")

        func armFailure() { failNext = true }

        func search(query: String, filter: FileSearchFilter) async -> [FileSearchResult] {
            active += 1
            maxActive = max(maxActive, active)
            defer { active -= 1 }
            if failNext {
                failNext = false
                return []
            }
            if query.hasPrefix("slow-") {
                return await withCheckedContinuation { continuation in
                    waiting[query] = continuation
                }
            }
            let name = "\(query)-\(filter.title).txt"
            return [FileSearchResult(url: home.appending(path: name), isDirectory: false, homeDirectory: home)]
        }

        func isWaiting(_ query: String) -> Bool { waiting[query] != nil }

        func release(_ query: String, label: String) {
            guard let cont = waiting.removeValue(forKey: query) else { return }
            let row = FileSearchResult(url: home.appending(path: "\(label).txt"), isDirectory: false, homeDirectory: home)
            cont.resume(returning: [row])
        }

        func releaseAll(label: String) {
            let pending = waiting
            waiting.removeAll()
            let row = FileSearchResult(url: home.appending(path: "\(label).txt"), isDirectory: false, homeDirectory: home)
            for (_, cont) in pending { cont.resume(returning: [row]) }
        }

        func stats() -> (active: Int, maxActive: Int, waiting: Int) {
            (active, maxActive, waiting.count)
        }
    }

    private final class GatedBundleLoader: @unchecked Sendable {
        private let lock = Mutex<(armed: Bool, waiting: [CheckedContinuation<String, Error>])>((false, []))

        var waitingCount: Int { lock.withLock { $0.waiting.count } }

        func arm() { lock.withLock { $0.armed = true } }
        func disarm() { lock.withLock { $0.armed = false } }

        func load(_ url: URL) async throws -> String {
            let hold = lock.withLock { $0.armed }
            if hold {
                return try await withCheckedThrowingContinuation { cont in
                    lock.withLock { $0.waiting.append(cont) }
                }
            }
            return try String(contentsOf: url, encoding: .utf8)
        }

        func releaseLast(returning code: String) {
            let last: CheckedContinuation<String, Error>? = lock.withLock { state in
                guard !state.waiting.isEmpty else { return nil }
                return state.waiting.removeLast()
            }
            last?.resume(returning: code)
        }

        func releaseAll(returning code: String) {
            let all = lock.withLock { state -> [CheckedContinuation<String, Error>] in
                let copy = state.waiting
                state.waiting.removeAll()
                return copy
            }
            for cont in all { cont.resume(returning: code) }
        }
    }

    private final class ContextProbe: @unchecked Sendable {
        struct PendingEntry {
            let queryID: UUID
            let evidence: Rank.Evidence?
            let cont: CheckedContinuation<Rank.Evidence?, Error>
        }

        private let lock = Mutex<(
            active: Int,
            peak: Int,
            thrown: Int,
            holdNext: Bool,
            failNext: Bool,
            pending: [PendingEntry]
        )>((0, 0, 0, false, false, []))

        func armHold() { lock.withLock { $0.holdNext = true } }
        func armFailure() { lock.withLock { $0.failNext = true } }
        func resetFlags() { lock.withLock { $0.holdNext = false; $0.failNext = false } }
        func throwCount() -> Int { lock.withLock { $0.thrown } }

        func lookup(
            index: ContextIndex,
            context: Policy.ActiveDocumentContext,
            tokens: [String],
            request: Rank.Request
        ) async throws -> Rank.Evidence? {
            let mode = lock.withLock { state -> (hold: Bool, fail: Bool) in
                state.active += 1
                state.peak = max(state.peak, state.active)
                let hold = state.holdNext
                let fail = state.failNext
                state.holdNext = false
                state.failNext = false
                return (hold, fail)
            }
            defer { lock.withLock { $0.active = max(0, $0.active - 1) } }
            if mode.fail {
                lock.withLock { $0.thrown += 1 }
                throw URLError(.cannotLoadFromNetwork)
            }
            let evidence = try await index.shadowEvidence(for: context, tokens: tokens, request: request)
            if mode.hold {
                return try await withCheckedThrowingContinuation { cont in
                    lock.withLock {
                        $0.pending.append(PendingEntry(queryID: request.query, evidence: evidence, cont: cont))
                    }
                }
            }
            return evidence
        }

        func waitingCount() -> Int { lock.withLock { $0.pending.count } }

        func releaseReverse() {
            let all = lock.withLock { state -> [PendingEntry] in
                let copy = state.pending
                state.pending.removeAll()
                return copy
            }
            for entry in all.reversed() {
                entry.cont.resume(returning: entry.evidence)
            }
        }

        func stats() -> (active: Int, peak: Int, waiting: Int, thrown: Int) {
            lock.withLock { ($0.active, $0.peak, $0.pending.count, $0.thrown) }
        }
    }

    private struct BlockSummary {
        let block: Int
        let settledFootprint: UInt64
        let peakFootprint: UInt64
        let fileMaxActive: Int
        let contextPeakActive: Int
        let samples: [ResourceDemandSample]
    }

    private static func expect(_ condition: Bool, _ label: String, cycle: Int, generation: Int64) {
        assertions += 1
        if !condition {
            failures += 1
            let fault = cycle % 6
            if firstFailureContext == nil {
                firstFailureContext = "cycle=\(cycle) fault=\(fault) lastGen=\(generation) failure=\(label)"
            }
            print("FAIL [cycle=\(cycle) fault=\(fault) gen=\(generation)]: \(label)")
        }
    }

    private static func waitUntil(
        timeoutMs: Int = 2_000,
        _ condition: @MainActor () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            await Task.yield()
        }
        return await condition()
    }

    private static func runtimeURL() -> URL {
        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("szcast/Resources/RaycastRuntime.generated.js"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("szcast/Resources/RaycastRuntime.generated.js")
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)

        // Resolve TMPDIR since DictationContextIndex rejects symlink parents.
        let rawTmp = ProcessInfo.processInfo.environment["TMPDIR"] ?? FileManager.default.temporaryDirectory.path
        guard let resolvedCStr = realpath(rawTmp, nil) else {
            throw StressFailure.failed("could not resolve TMPDIR \(rawTmp)")
        }
        let resolvedTmp = String(cString: resolvedCStr)
        free(resolvedCStr)

        let rootDir = URL(filePath: resolvedTmp, directoryHint: .isDirectory)
            .appending(path: "szcast-lifecycle-stress-\(UUID().uuidString)")
        let notesDir = rootDir.appending(path: "Notes", directoryHint: .isDirectory)
        let trashDir = rootDir.appending(path: "Trash", directoryHint: .isDirectory)
        let extDir = rootDir.appending(path: "extensions/stress", directoryHint: .isDirectory)
        let dbURL = rootDir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory)

        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notesDir.path)
            try? FileManager.default.removeItem(at: rootDir)
        }

        let viewACode = #"""
            const React = require("react");
            const { Detail } = require("@raycast/api");
            module.exports.default = () => {
              React.useEffect(() => {
                const id = setInterval(() => {}, 100);
                return () => clearInterval(id);
              }, []);
              return React.createElement(Detail, { markdown: "STRESS_VIEW_A" });
            };
            """#
        let viewBCode = #"""
            const React = require("react");
            const { Detail } = require("@raycast/api");
            module.exports.default = () => React.createElement(Detail, { markdown: "STRESS_VIEW_B" });
            """#
        let bgCode = #"""
            const { showHUD } = require("@raycast/api");
            module.exports.default = async () => { await showHUD("stress-bg"); };
            """#
        try Data(viewACode.utf8).write(to: extDir.appendingPathComponent("view-a.js"))
        try Data(viewBCode.utf8).write(to: extDir.appendingPathComponent("view-b.js"))
        try Data(bgCode.utf8).write(to: extDir.appendingPathComponent("bg.js"))

        guard let manifest = ExtensionManifest(json: [
            "name": "stress",
            "title": "Stress",
            "commands": [
                ["name": "view-a", "title": "View A", "mode": "view"],
                ["name": "view-b", "title": "View B", "mode": "view"],
                ["name": "bg", "title": "BG", "mode": "no-view", "interval": "1m"]
            ]
        ]) else {
            throw StressFailure.failed("extension manifest did not parse")
        }
        let owner = InstalledExtension(manifest: manifest, directory: extDir)
        let cmdA = owner.manifest.commands[0]
        let cmdB = owner.manifest.commands[1]
        let cmdBG = owner.manifest.commands[2]

        let clock = VirtualClockState()
        var rng = SplitMix64(seed: 9501)
        let displays: [CGRect] = [
            CGRect(x: 0, y: 0, width: 1440, height: 900),
            CGRect(x: 0, y: 0, width: 1280, height: 720),
            CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        ]

        let fileProbe = GatedFileSearchProbe()
        let fileSession = FileSearchSession(searchOperation: { query, filter in
            await fileProbe.search(query: query, filter: filter)
        })

        let approvedRoot = Policy.ApprovedRoot(
            id: .init(rawValue: "StressRoot"), kind: .aiosWorkspace,
            rawPath: "/example/StressWorkspace", resolvedPath: "/example/StressWorkspace")
        let policyEnv = Policy.Environment(
            namespace: .init(bytes: Data(repeating: 95, count: 32)),
            policyRevision: 1, roots: [approvedRoot])
        let descriptor = Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: approvedRoot.id,
            relativeComponents: ["AIOS — 1. Projects", "Stress", "Doc.md"],
            fileIdentity: .init(volumeID: "StressVol", fileNumber: 17), size: 64,
            modifiedAt: clock.currentDate(), policyRevision: 1, accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false))
        let initialDocContext = Policy.ActiveDocumentContext(
            documentURLString: approvedRoot.rawPath + "/" + descriptor.relativeComponents.joined(separator: "/"),
            descriptor: descriptor)
        var currentDocContext = initialDocContext
        let contextIndex = ContextIndex(configuration: .init(
            url: dbURL, environment: policyEnv, settings: .init(),
            extractionVersion: 1, phoneticKey: { $0 }, clock: { clock.currentDate() }))
        let contextProbe = ContextProbe()
        let contextLookup = DictationContextLookup(now: { clock.currentInstant() }) { ctx, tokens, req in
            try await contextProbe.lookup(index: contextIndex, context: ctx, tokens: tokens, request: req)
        }
        try await contextIndex.replace(descriptor, terms: [.init("CedarSeed0")], scanID: 1)
        var lastGeneration = try await contextIndex.snapshot().generation

        let notesRepo = NotesRepository(
            notesDirectory: notesDir,
            trashOperation: { url in
                try FileManager.default.moveItem(at: url, to: trashDir.appendingPathComponent(url.lastPathComponent))
            })
        let notesStore = NotesStore(repository: notesRepo)
        var recordedSaveFailures = 0
        notesStore.onIssue = { (issue: NotesStore.Issue) in
            if case .save = issue { recordedSaveFailures += 1 }
        }
        let startedNotes = await notesStore.start()
        expect(startedNotes, "notes store started", cycle: 0, generation: lastGeneration)
        let createdNote = await notesStore.create(source: "initial-draft")
        expect(createdNote, "initial disposable note created", cycle: 0, generation: lastGeneration)

        let bundleGate = GatedBundleLoader()
        let extManager = ExtensionManager(
            clipboardStore: ClipboardStore(),
            runtimeURL: runtimeURL(),
            storageDirectory: rootDir.appendingPathComponent("storage"),
            commandMetadataFile: rootDir.appendingPathComponent("commands.json"),
            storeVersionsFile: rootDir.appendingPathComponent("versions.json"),
            supportDirectory: rootDir.appendingPathComponent("support"),
            catalogScanner: { [owner] },
            bundleLoader: { url in try await bundleGate.load(url) },
            now: { clock.currentDate() },
            backgroundTimeoutOverride: 0.25)
        let appIndex = AppIndex()
        let extCoordinator = ExtensionCoordinator()
        extManager.start(appIndex: appIndex, coordinator: extCoordinator)
        await extManager.setEnabled(true)
        let bgEntry = extManager.entry(for: cmdBG, in: owner)

        let counters: [ResourceDemandCounter] = [
            ResourceDemandCounter(sourceKind: .paletteCycle),
            ResourceDemandCounter(sourceKind: .fileSearchQuery),
            ResourceDemandCounter(sourceKind: .dictationContextScan),
            ResourceDemandCounter(sourceKind: .extensionWidget)
        ]
        let paletteCounter = counters[0]
        let fileCounter = counters[1]
        let contextCounter = counters[2]
        let extCounter = counters[3]

        let recordingID = UUID()
        let targetID = UUID()
        var pendingNoteDraft: String?
        var notesReadOnly = false
        var activeTerm = "CedarSeed0"
        var blockSummaries: [BlockSummary] = []

        for block in 1...2 {
            guard let preBlockFootprint = Signposts.residentFootprintBytes() else {
                throw StressFailure.failed("residentFootprintBytes returned nil before block \(block)")
            }
            var peakFootprint = preBlockFootprint
            var blockSamples: [ResourceDemandSample] = []

            for offset in 0..<100 {
                let cycle = (block - 1) * 100 + offset
                let fault = cycle % 6
                let jitterMs = 10 + rng.nextInt(upperBound: 40)
                clock.advance(seconds: 1, milliseconds: jitterMs)

                let display = displays[fault == 2 ? (cycle % displays.count) : 0]
                let homeAnchor = PalettePlacement.defaultAnchor(in: display, width: 680, topMarginFraction: 0.22)
                let clamped = PalettePlacement.clampedExpandedAnchor(homeAnchor, panelHeight: 520, in: display)
                expect(clamped.y <= display.maxY && clamped.y >= display.minY + 520,
                       "expanded anchor stays within virtual display", cycle: cycle, generation: lastGeneration)
                paletteCounter.recordStart()

                if fault == 2 {
                    let offscreen = CGPoint(x: 5_000, y: 5_000)
                    let restored = PalettePlacement.restored(
                        offscreen, graspable: CGSize(width: 680, height: 56),
                        visibleFrame: display, minimumVisible: 40)
                    expect(restored == nil, "offscreen anchor rejected after display change",
                           cycle: cycle, generation: lastGeneration)
                }

                // Query A waits behind B and post-dismiss release proves stale rows never surface.
                let queryA = "slow-a-\(cycle)"
                let queryB = "fast-b-\(cycle)"
                let filter: FileSearchFilter = (cycle % 2 == 0) ? .all : .documents
                fileCounter.recordStart()
                fileSession.search(queryA, filter: filter)
                let aWaiting = await waitUntil { await fileProbe.isWaiting(queryA) }
                expect(aWaiting, "query A entered delayed gate", cycle: cycle, generation: lastGeneration)

                if fault == 1 { await fileProbe.armFailure() }
                let releaseAfterDismiss = (cycle % 2 == 1)
                if releaseAfterDismiss {
                    fileSession.cancel()
                    await fileProbe.release(queryA, label: "stale-after-dismiss-\(cycle)")
                    let postDismissClean = await waitUntil { await fileProbe.stats().active == 0 }
                    expect(postDismissClean && fileSession.state == .idle && fileSession.results.isEmpty,
                           "delayed query A after dismiss left idle empty state",
                           cycle: cycle, generation: lastGeneration)
                    fileSession.search(queryB, filter: filter)
                } else {
                    fileSession.search(queryB, filter: filter)
                    await fileProbe.release(queryA, label: "stale-\(cycle)")
                }
                let settledB = await waitUntil { fileSession.state == .ready }
                expect(settledB, "file search settled ready after query B", cycle: cycle, generation: lastGeneration)
                expect(fileSession.results(for: queryA, filter: filter).isEmpty,
                       "stale query A never exposed rows", cycle: cycle, generation: lastGeneration)
                let rowsForB = fileSession.results(for: queryB, filter: filter)
                if fault == 1 {
                    expect(rowsForB.isEmpty, "failed file worker returned empty rows for B",
                           cycle: cycle, generation: lastGeneration)
                } else {
                    let expectedName = "\(queryB)-\(filter.title).txt"
                    expect(rowsForB.count == 1 && rowsForB[0].url.lastPathComponent == expectedName,
                           "query B preserved exact filter and result", cycle: cycle, generation: lastGeneration)
                    fileCounter.recordPublish()
                }
                fileSession.cancel()
                expect(fileSession.state == .idle && fileSession.results.isEmpty,
                       "dismiss cleared file search state", cycle: cycle, generation: lastGeneration)
                if fault == 1 {
                    fileCounter.requestCancel()
                    fileCounter.recordTerminalCancel()
                } else {
                    fileCounter.recordCompletion()
                }

                let nextTerm = "CedarCycle\(cycle)"
                let updatedDescriptor = Policy.SourceDescriptor(
                    sourceKind: .regularFile, rootID: approvedRoot.id,
                    relativeComponents: descriptor.relativeComponents,
                    fileIdentity: descriptor.fileIdentity, size: Int64(64 + cycle),
                    modifiedAt: clock.currentDate(), policyRevision: 1, accessState: .readable,
                    pathEvidence: descriptor.pathEvidence)
                try await contextIndex.replace(
                    updatedDescriptor, terms: [.init(nextTerm)], scanID: Int64(cycle + 2))
                let nextGen = try await contextIndex.snapshot().generation
                expect(nextGen > lastGeneration, "context index generation advanced monotonically",
                       cycle: cycle, generation: lastGeneration)
                lastGeneration = nextGen
                activeTerm = nextTerm
                currentDocContext = Policy.ActiveDocumentContext(
                    documentURLString: approvedRoot.rawPath + "/" + updatedDescriptor.relativeComponents.joined(separator: "/"),
                    descriptor: updatedDescriptor)

                // Reset probe flags after drain so cancelled cycles cannot leak state.
                contextCounter.recordStart()
                contextProbe.resetFlags()
                let req = Rank.Request(
                    recording: recordingID, target: targetID, query: UUID(),
                    policyRevision: 1, generation: lastGeneration)
                let gate = Gate(
                    request: req, enabled: true, instant: false, raw: false, secure: false,
                    sensitive: false, screenAllowed: true, usedOCR: false, ocrAllowed: false,
                    deadline: clock.currentInstant().advanced(by: .milliseconds(300)))
                contextLookup.update(gate)
                if fault == 1 {
                    let throwsBefore = contextProbe.throwCount()
                    contextProbe.armFailure()
                    contextLookup.startLookup(req, context: currentDocContext, tokens: Rank.tokens(from: activeTerm))
                    await contextLookup.drain()
                    expect(contextProbe.throwCount() == throwsBefore + 1,
                           "failed worker actually threw inside context lookup",
                           cycle: cycle, generation: lastGeneration)
                    expect(contextLookup.takeReady(req) == nil,
                           "failed worker yielded zero hints",
                           cycle: cycle, generation: lastGeneration)
                    contextCounter.recordTerminalCancel()
                } else if fault == 3 {
                    contextProbe.armHold()
                    contextLookup.startLookup(req, context: currentDocContext, tokens: Rank.tokens(from: activeTerm))
                    let held = await waitUntil { contextProbe.waitingCount() > 0 }
                    expect(held, "revoked-scope lookup entered held gate before revocation",
                           cycle: cycle, generation: lastGeneration)
                    var revoked = gate
                    revoked.enabled = false
                    revoked.screenAllowed = false
                    contextLookup.update(revoked)
                    contextProbe.releaseReverse()
                    await contextLookup.drain()
                    expect(contextLookup.takeReady(req) == nil,
                           "in-flight lookup yielded zero hints after revocation",
                           cycle: cycle, generation: lastGeneration)
                    var restored = gate
                    restored.enabled = true
                    restored.screenAllowed = true
                    contextLookup.update(restored)
                    expect(contextLookup.takeReady(req) == nil,
                           "re-enabling scope did not revive revoked evidence",
                           cycle: cycle, generation: lastGeneration)
                    contextCounter.requestCancel()
                    contextCounter.recordTerminalCancel()
                } else {
                    contextProbe.armHold()
                    contextLookup.startLookup(req, context: currentDocContext, tokens: Rank.tokens(from: activeTerm))
                    let held = await waitUntil { contextProbe.waitingCount() > 0 }
                    expect(held, "dictation lookup entered held gate before cancel",
                           cycle: cycle, generation: lastGeneration)
                    contextLookup.cancel(req)
                    contextProbe.releaseReverse()
                    await contextLookup.drain()
                    expect(contextLookup.takeReady(req) == nil,
                           "cancelled dictation lookup yielded zero hints",
                           cycle: cycle, generation: lastGeneration)
                    contextCounter.requestCancel()
                    contextCounter.recordTerminalCancel()
                }
                contextProbe.resetFlags()

                let draft = "draft-b\(block)-c\(cycle)-\(rng.next() % 10_000)"
                if fault == 0 {
                    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: notesDir.path)
                    notesReadOnly = true
                    let beforeFailures = recordedSaveFailures
                    notesStore.updateSource(draft)
                    let saved = await notesStore.flush()
                    expect(!saved && recordedSaveFailures > beforeFailures,
                           "storage-full simulation failed save without silent loss",
                           cycle: cycle, generation: lastGeneration)
                    expect(notesStore.source == draft && notesStore.isDirty,
                           "failed save retained dirty draft in memory",
                           cycle: cycle, generation: lastGeneration)
                    pendingNoteDraft = draft
                } else if fault == 4 {
                    if notesReadOnly {
                        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notesDir.path)
                        notesReadOnly = false
                    }
                    if let expected = pendingNoteDraft {
                        let retried = await notesStore.retrySave()
                        expect(retried && !notesStore.isDirty && notesStore.source == expected,
                               "retry persisted previously failed draft verbatim",
                               cycle: cycle, generation: lastGeneration)
                        if let fileURL = notesStore.activeFileURL,
                           let diskText = try? String(contentsOf: fileURL, encoding: .utf8) {
                            expect(diskText == expected, "retried draft matches disk byte-for-byte",
                                   cycle: cycle, generation: lastGeneration)
                        } else {
                            expect(false, "retried note file readable on disk",
                                   cycle: cycle, generation: lastGeneration)
                        }
                        pendingNoteDraft = nil
                    }
                    let staleReq = Rank.Request(
                        recording: recordingID, target: targetID, query: UUID(),
                        policyRevision: 1, generation: lastGeneration)
                    let staleGate = Gate(
                        request: staleReq, enabled: true, instant: false, raw: false, secure: false,
                        sensitive: false, screenAllowed: true, usedOCR: false, ocrAllowed: false,
                        deadline: clock.currentInstant().advanced(by: .milliseconds(300)))
                    contextLookup.update(staleGate)
                    contextLookup.startLookup(staleReq, context: initialDocContext, tokens: Rank.tokens(from: activeTerm))
                    await contextLookup.drain()
                    expect(contextLookup.takeReady(staleReq) == nil,
                           "stale document signature returned zero hints",
                           cycle: cycle, generation: lastGeneration)

                    let freshReq = Rank.Request(
                        recording: recordingID, target: targetID, query: UUID(),
                        policyRevision: 1, generation: lastGeneration)
                    let freshGate = Gate(
                        request: freshReq, enabled: true, instant: false, raw: false, secure: false,
                        sensitive: false, screenAllowed: true, usedOCR: false, ocrAllowed: false,
                        deadline: clock.currentInstant().advanced(by: .milliseconds(300)))
                    contextLookup.update(freshGate)
                    contextLookup.startLookup(freshReq, context: currentDocContext, tokens: Rank.tokens(from: activeTerm))
                    await contextLookup.drain()
                    let freshEvidence = contextLookup.takeReady(freshReq)
                    expect(freshEvidence?.hits.contains { $0.spelling == activeTerm } == true,
                           "fresh authorized lookup recovered after retry",
                           cycle: cycle, generation: lastGeneration)
                    expect(contextLookup.takeReady(freshReq) == nil,
                           "fresh authorized evidence is single-use",
                           cycle: cycle, generation: lastGeneration)
                } else if !notesReadOnly {
                    notesStore.updateSource(draft)
                    let saved = await notesStore.flush()
                    expect(saved && !notesStore.isDirty,
                           "normal cycle persisted note draft",
                           cycle: cycle, generation: lastGeneration)
                } else {
                    notesStore.updateSource(draft)
                    pendingNoteDraft = draft
                    expect(notesStore.isDirty && notesStore.source == draft,
                           "dirty draft preserved while storage remains read-only",
                           cycle: cycle, generation: lastGeneration)
                }

                extCounter.recordStart()
                if cycle % 5 == 0 {
                    bundleGate.disarm()
                    let isViewA = (cycle % 10 == 0)
                    let selectedCmd = isViewA ? cmdA : cmdB
                    let expectedMarkdown = isViewA ? "STRESS_VIEW_A" : "STRESS_VIEW_B"
                    await extManager.run(owner, command: selectedCmd)
                    let rendered = await waitUntil {
                        if case .rendered(let tree) = extManager.state {
                            return tree.activeRoot?.string("markdown") == expectedMarkdown
                        }
                        return false
                    }
                    expect(rendered, "real JSC extension rendered expected view",
                           cycle: cycle, generation: lastGeneration)
                    if isViewA {
                        let sawTimer = await waitUntil { extManager.diagnosticsRuntimeCounts.timers >= 1 }
                        expect(sawTimer, "view A registered JS interval before teardown",
                               cycle: cycle, generation: lastGeneration)
                    }
                    await extManager.stop()
                    let drained = await waitUntil { !extManager.isDrainingSession }
                    expect(drained && extManager.diagnosticsRuntimeCounts == (0, 0, 0),
                           "real JSC teardown cleared timers/calls/waiters",
                           cycle: cycle, generation: lastGeneration)
                } else {
                    bundleGate.arm()
                    let runA = Task { await extManager.run(owner, command: cmdA) }
                    let aHeld = await waitUntil { bundleGate.waitingCount == 1 }
                    expect(aHeld, "extension A suspended at bundle load",
                           cycle: cycle, generation: lastGeneration)
                    let runB = Task { await extManager.run(owner, command: cmdB) }
                    let bHeld = await waitUntil { bundleGate.waitingCount == 2 }
                    expect(bHeld, "extension B preempted A at bundle load",
                           cycle: cycle, generation: lastGeneration)
                    await extManager.stop()
                    bundleGate.disarm()
                    bundleGate.releaseLast(returning: viewBCode)
                    bundleGate.releaseLast(returning: viewACode)
                    await runB.value
                    await runA.value
                    let drained = await waitUntil { !extManager.isDrainingSession }
                    let isIdle: Bool = if case .idle = extManager.state { true } else { false }
                    expect(drained && isIdle && extManager.diagnosticsRuntimeCounts == (0, 0, 0),
                           "preempted extension callbacks released in reverse left idle state",
                           cycle: cycle, generation: lastGeneration)
                }
                extCounter.recordCompletion()

                if fault == 5 {
                    let priorRun = extManager.backgroundInfo(extension: "stress", command: "bg").lastRun
                    clock.advance(seconds: 60, milliseconds: 0)
                    bundleGate.disarm()
                    extManager.refreshNow(bgEntry)
                    let bgCompleted = await waitUntil {
                        let info = extManager.backgroundInfo(extension: "stress", command: "bg")
                        return info.lastRun != priorRun
                            && extManager.pendingRefreshNowCount == 0
                            && !extManager.hasActiveBackgroundSession
                    }
                    let info = extManager.backgroundInfo(extension: "stress", command: "bg")
                    expect(bgCompleted && info.lastError == nil && info.consecutiveFailures == 0,
                           "wake background command executed and drained cleanly",
                           cycle: cycle, generation: lastGeneration)

                    fileSession.cancel()
                    contextLookup.invalidateContext()
                    await contextLookup.drain()
                    await extManager.stop()
                    let extClean = await waitUntil {
                        !extManager.isDrainingSession
                            && !extManager.hasActiveBackgroundSession
                            && extManager.pendingRefreshNowCount == 0
                            && extManager.diagnosticsRuntimeCounts == (0, 0, 0)
                    }
                    let fStats = await fileProbe.stats()
                    let cStats = contextProbe.stats()
                    expect(extClean && fStats.active == 0 && fStats.waiting == 0
                           && cStats.active == 0 && cStats.waiting == 0,
                           "shutdown rotation drained all workers to zero",
                           cycle: cycle, generation: lastGeneration)
                }

                paletteCounter.recordCompletion()
                guard let nowFootprint = Signposts.residentFootprintBytes() else {
                    throw StressFailure.failed("residentFootprintBytes returned nil at cycle \(cycle)")
                }
                if nowFootprint > peakFootprint { peakFootprint = nowFootprint }

                if (offset + 1) % 10 == 0 {
                    for counter in counters {
                        let sample = counter.sample(tick: cycle + 1, residentBytes: nowFootprint)
                        blockSamples.append(sample)
                        expect(sample.isBalanced && sample.inFlight == 0,
                               "sample \(sample.sourceKind.rawValue) balanced with zero in-flight",
                               cycle: cycle, generation: lastGeneration)
                    }
                }
            }

            if notesReadOnly {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notesDir.path)
                notesReadOnly = false
            }
            if let expected = pendingNoteDraft {
                let flushed = await notesStore.retrySave()
                expect(flushed && !notesStore.isDirty && notesStore.source == expected,
                       "block \(block) drain saved pending draft",
                       cycle: block * 100 - 1, generation: lastGeneration)
                pendingNoteDraft = nil
            }
            fileSession.cancel()
            await fileProbe.releaseAll(label: "drain-\(block)")
            contextLookup.invalidateContext()
            contextProbe.releaseReverse()
            contextProbe.resetFlags()
            await contextLookup.drain()
            await extManager.stop()
            let extBlockClean = await waitUntil {
                !extManager.isDrainingSession
                    && !extManager.hasActiveBackgroundSession
                    && extManager.pendingRefreshNowCount == 0
            }
            let fStats = await fileProbe.stats()
            let cStats = contextProbe.stats()
            expect(fStats.active == 0 && fStats.waiting == 0,
                   "block \(block) file search drained",
                   cycle: block * 100 - 1, generation: lastGeneration)
            expect(fStats.maxActive == 1,
                   "block \(block) file search kept single worker (maxActive=\(fStats.maxActive))",
                   cycle: block * 100 - 1, generation: lastGeneration)
            expect(cStats.active == 0 && cStats.waiting == 0 && cStats.peak == 1,
                   "block \(block) context lookup drained with single worker (peak=\(cStats.peak))",
                   cycle: block * 100 - 1, generation: lastGeneration)
            expect(extBlockClean && extManager.diagnosticsRuntimeCounts == (0, 0, 0),
                   "block \(block) extension runtime drained",
                   cycle: block * 100 - 1, generation: lastGeneration)

            guard let settled = Signposts.residentFootprintBytes() else {
                throw StressFailure.failed("residentFootprintBytes returned nil at block \(block) drain")
            }
            for counter in counters {
                let s = counter.sample(tick: block * 100, residentBytes: settled)
                blockSamples.append(s)
                expect(s.isBalanced && s.inFlight == 0,
                       "block \(block) drain counter \(s.sourceKind.rawValue) balanced",
                       cycle: block * 100 - 1, generation: lastGeneration)
            }
            blockSummaries.append(BlockSummary(
                block: block, settledFootprint: settled, peakFootprint: peakFootprint,
                fileMaxActive: fStats.maxActive, contextPeakActive: cStats.peak,
                samples: blockSamples))
            print(String(
                format: "BLOCK %d: cycles=100 gen=%lld settled_mb=%.2f peak_mb=%.2f file_max=%d ctx_peak=%d ext_counts=%@",
                block, lastGeneration,
                Double(settled) / 1_048_576.0, Double(peakFootprint) / 1_048_576.0,
                fStats.maxActive, cStats.peak, "\(extManager.diagnosticsRuntimeCounts)"))
        }

        await contextIndex.close()
        notesStore.stop()
        extManager.prepareForTermination()

        let growthBytes = Int64(blockSummaries[1].settledFootprint) - Int64(blockSummaries[0].settledFootprint)
        let growthMB = Double(growthBytes) / 1_048_576.0
        print(String(format: "DELTA block2-block1 settled_mb=%.2f", growthMB))
        expect(growthBytes <= 5 * 1_048_576,
               String(format: "second-loop settled footprint growth %.2f MB exceeds 5 MB", growthMB),
               cycle: 200, generation: lastGeneration)

        if failures == 0 {
            print("PASSED: lifecycle-stress-test (\(assertions) assertions, seed=9501, 2x100 cycles)")
        } else {
            throw StressFailure.failed(
                "\(failures) of \(assertions) assertions failed; first=\(firstFailureContext ?? "unknown")")
        }
    }
}

// MARK: - Minimal External Coordinator & System Stubs (matches ext-session-test)

struct RaycastImportCandidate: Identifiable {
    let installed: InstalledExtension
    let isInstalled: Bool
    var id: String { installed.id }
}

struct AppEntry: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case extensionCommand }
    let id: String
    let name: String
    let url: URL
    let bundleID: String?
    let kind: Kind
    let subtitle: String?
    let backgroundRefresh: ExtensionRefreshState?
    let keywords: [String]
    let iconOverride: EntryIcon?
    let ownerName: String?
    let installedAt: Date?
    let acceptsArguments: Bool
}

@MainActor
final class AppIndex {
    func setExtensionCommands(_ entries: [AppEntry]) {}
}

@MainActor
final class ExtensionCoordinator {
    var extensionSearch: ExtensionSearchState.Screen?
    var isPaletteVisible = false
    var pasteTarget: NSRunningApplication?
    var applicationURLs: [URL] = []

    func showHUD(_ text: String) {}
    func showExtensionSettings(for owner: InstalledExtension) {}
    func showExtensionSearch(_ screen: ExtensionSearchState.Screen, tree: RenderTree) {}
    func closeMainWindow() {}
    func reopenPalette(hasRunningCommand: Bool) {}
    func popExtensionToRoot() {}
    func clearSearchBar() {}
    func confirmExtensionAlert(_ alert: ExtensionAlert) async -> Bool { false }
    func chooseOpenWithOption(fileName: String, appNames: [String]) async -> Int? { nil }
    func runExtensionCommand(
        _ entry: AppEntry, arguments: [String: String] = [:], fallbackText: String? = nil,
        launchType: ExtensionLaunchType = .userInitiated, launchContext: [String: RenderValue] = [:]
    ) {}
}

final class ClipboardStore {}

enum Paster {
    @MainActor static func copyPlainText(_ text: String) {}
    @MainActor static func pasteString(_ text: String, previousApp: NSRunningApplication?) {}
    static func postCommandV(toPid pid: pid_t) {}
}

enum Permissions {
    static func ensureAccessibility() -> Bool { false }
}

enum AccessibilityText {
    static func selection(in app: NSRunningApplication) -> String? { nil }
}

enum AppLauncher {
    static func showInFinder(_ url: URL) {}
}
