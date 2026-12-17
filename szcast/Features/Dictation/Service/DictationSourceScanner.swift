import CryptoKit
import Darwin
import Foundation
import Synchronization

final class DictationSourceScanner: Sendable {
    typealias Policy = DictationSourcePolicy
    typealias Index = DictationContextIndex

    static let defaultPageSize = 64
    static let defaultMaxExtractBytes = Int(Policy.defaultMaxExtractBytes)
    static let defaultMaxRetainedTerms = 128
    static let defaultMaxLinks = 128

    enum Failure: Error, Equatable, Sendable {
        case busy
        case invalidInput
        case ioFailure(Int32)
        case rootUnmounted
        case changedDuringRead
    }

    enum ScanCheckpoint: Sendable, Equatable {
        case afterRootOpen(Policy.RootID)
        case beforePage(Policy.RootID, Int)
        case afterPage(Policy.RootID, Int)
        case beforeRead(Policy.DocumentID)
        case afterRead(Policy.DocumentID)
        case beforeRetireMissing(Policy.RootID)
    }

    struct DiscoveryHint: Sendable, Hashable {
        let rootID: Policy.RootID
        let relativeComponents: [String]
        let modifiedAt: Date?

        static func fromHintedPaths(
            _ paths: [(path: String, modifiedAt: Date?)],
            for root: Policy.ApprovedRoot,
            limit: Int = 512
        ) -> [DiscoveryHint] {
            guard limit > 0, !paths.isEmpty else { return [] }
            let prefix = root.resolvedPath == "/" ? "/" : root.resolvedPath + "/"
            var hints: [DiscoveryHint] = []
            hints.reserveCapacity(min(limit, 128))
            for item in paths {
                if hints.count >= limit { break }
                guard item.path.hasPrefix(prefix) else { continue }
                let components = item.path.dropFirst(prefix.count)
                    .split(separator: "/", omittingEmptySubsequences: false)
                    .map { String($0).precomposedStringWithCanonicalMapping }
                guard !components.isEmpty,
                      components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }) else {
                    continue
                }
                hints.append(DiscoveryHint(rootID: root.id, relativeComponents: components, modifiedAt: item.modifiedAt))
            }
            return hints
        }
    }

    struct ContentCoverage: Sendable, Equatable {
        var extracted = 0
        var metadataOnly = 0
        var rejected = 0
    }

    struct ScanReport: Sendable, Equatable {
        let scanID: Int64
        let visitedCount: Int
        let readCount: Int
        let unchangedCount: Int
        let skippedCount: Int
        let changedCount: Int
        let deletedCount: Int
        let retriedCount: Int
        let deferredRetryCount: Int
        let linksAppliedCount: Int
        let coverageByContentClass: [Policy.ContentClass: ContentCoverage]
        let completedRoots: [Policy.RootID]
        let incompleteRoots: [Policy.RootID]
        let withdrawnRoots: [Policy.RootID]
        let cancelled: Bool
        let wallTimeMs: Double
        let peakMemoryBytes: UInt64
        let cancellationDelayMs: Double?
    }

    enum EnumerationOutcome: Sendable, Equatable {
        case completed
        case fileSystemComplete(Policy.FileIdentity)
        case cancelled
        case unmounted
        case unavailable
        case nonCanonical
        case ioError(Int32)
    }

    enum ReadOutcome: Sendable {
        case content(Data, verifiedDescriptor: Policy.SourceDescriptor)
        case exceedsLimit(verifiedDescriptor: Policy.SourceDescriptor)
        case changedDuringRead
        case unavailableOrRejected(Policy.SourceDescriptor)
        case unmounted
        case ioError(Int32)
    }

    struct SourceProvider: Sendable {
        typealias PageHandler = @Sendable ([Policy.SourceDescriptor], Policy.FileIdentity?) async throws -> Void
        typealias Enumerator = @Sendable (
            _ root: Policy.ApprovedRoot,
            _ policyRevision: UInt64,
            _ pageSize: Int,
            _ hints: [DiscoveryHint],
            _ onPage: PageHandler
        ) async throws -> EnumerationOutcome
        typealias Reader = @Sendable (
            _ descriptor: Policy.SourceDescriptor,
            _ root: Policy.ApprovedRoot,
            _ pinnedRoot: Policy.FileIdentity?,
            _ maxBytes: Int
        ) async throws -> ReadOutcome

        let enumerateRoot: Enumerator
        let readDocument: Reader

        static let fileSystem = observingFileSystem()

        static func observingFileSystem(
            onEntry: @escaping @Sendable () -> Void = {},
            beforeFinalStat: @escaping @Sendable () -> Void = {}
        ) -> SourceProvider {
            SourceProvider(
                enumerateRoot: { root, policyRevision, pageSize, hints, onPage in
                    try await FileSystemSource.enumerateRoot(
                        root: root, policyRevision: policyRevision, pageSize: pageSize,
                        hints: hints, onEntry: onEntry, onPage: onPage
                    )
                },
                readDocument: { descriptor, root, identity, maxBytes in
                    guard let identity else { return .unmounted }
                    return FileSystemSource.readDocument(
                        descriptor: descriptor, root: root, pinnedRoot: identity,
                        maxBytes: maxBytes, beforeFinalStat: beforeFinalStat
                    )
                }
            )
        }
    }

    struct Configuration: Sendable {
        let index: Index
        let environment: Policy.Environment
        let settings: Policy.Settings
        let extractionVersion: Int64
        var pageSize: Int = defaultPageSize
        var maxExtractBytes: Int = defaultMaxExtractBytes
        var maxRetainedTermsPerDocument: Int = defaultMaxRetainedTerms
        var maxLinksPerDocument: Int = defaultMaxLinks
        var maxRetriesPerDocument: Int = 1
        var isCommonEnglishWord: @Sendable (String) -> Bool = { _ in false }
        var phoneticKey: @Sendable (String) -> String
        var revisionIsCurrent: @Sendable (UInt64) -> Bool = { _ in true }
        var sourceProvider: SourceProvider = .fileSystem
        var checkpoint: @Sendable (ScanCheckpoint) async throws -> Void = { _ in }
    }

    private let configuration: Configuration
    private let scanActive = Mutex(false)

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    func scan(
        scanID: Int64,
        forceReevaluate: Set<Policy.DocumentID> = [],
        hints: [Policy.RootID: [DiscoveryHint]] = [:]
    ) async throws -> ScanReport {
        guard scanID >= 0,
              configuration.pageSize >= 1, configuration.pageSize <= Self.defaultPageSize,
              configuration.maxExtractBytes >= 1, configuration.maxExtractBytes <= Self.defaultMaxExtractBytes,
              configuration.maxRetainedTermsPerDocument >= 1,
              configuration.maxRetainedTermsPerDocument <= Self.defaultMaxRetainedTerms,
              configuration.maxLinksPerDocument >= 0, configuration.maxLinksPerDocument <= Self.defaultMaxLinks else {
            throw Failure.invalidInput
        }
        let acquired = scanActive.withLock { active -> Bool in
            guard !active else { return false }
            active = true
            return true
        }
        guard acquired else { throw Failure.busy }
        defer { scanActive.withLock { $0 = false } }

        let clockStart = ContinuousClock.now
        var state = ScanState()
        let cancelObservedAt = Mutex<ContinuousClock.Instant?>(nil)

        func recordCancellationIfNeeded() {
            cancelObservedAt.withLock { timestamp in
                if timestamp == nil { timestamp = ContinuousClock.now }
            }
        }

        let roots = deduplicatedRoots(configuration.environment.roots)
        let revoked = roots.filter(isRootRevoked).map(\.id)
        // Finish consent cleanup even if the caller cancelled before the first page.
        let cleanup = Task { [configuration] in
            guard configuration.revisionIsCurrent(configuration.environment.policyRevision) else {
                throw Index.Failure.staleRevision
            }
            try await configuration.index.enforceConsent(
                settings: configuration.settings, revision: configuration.environment.policyRevision,
                extractor: configuration.extractionVersion
            )
            var deleted = 0
            for id in revoked {
                deleted += try await configuration.index.withdrawRoot(id, scanID: scanID)
            }
            return deleted
        }
        state.deletedCount += try await cleanup.value
        state.withdrawnRoots = revoked
        if Task.isCancelled { recordCancellationIfNeeded() }
        for root in roots where !revoked.contains(root.id) {
            if Task.isCancelled {
                recordCancellationIfNeeded()
                state.incompleteRoots.append(root.id)
                continue
            }
            guard root.isAvailable, !root.isSymlink, root.rawPath == root.resolvedPath else {
                state.incompleteRoots.append(root.id)
                continue
            }
            guard configuration.revisionIsCurrent(configuration.environment.policyRevision) else {
                throw Index.Failure.staleRevision
            }
            if cancelObservedAt.withLock({ $0 != nil }) {
                state.incompleteRoots.append(root.id)
                continue
            }
            await scanEnabledRoot(
                root,
                scanID: scanID,
                forceReevaluate: forceReevaluate,
                hints: hints[root.id] ?? [],
                state: &state,
                onCancel: recordCancellationIfNeeded
            )
        }

        let wallMs = elapsedMilliseconds(since: clockStart)
        let observedCancel = cancelObservedAt.withLock { $0 }
        let cancelDelayMs = observedCancel.map { elapsedMilliseconds(since: $0) }
        return ScanReport(
            scanID: scanID,
            visitedCount: state.visitedCount,
            readCount: state.readCount,
            unchangedCount: state.unchangedCount,
            skippedCount: state.skippedCount,
            changedCount: state.changedCount,
            deletedCount: state.deletedCount,
            retriedCount: state.retriedCount,
            deferredRetryCount: state.deferredRetryCount,
            linksAppliedCount: state.linksAppliedCount,
            coverageByContentClass: state.coverage,
            completedRoots: state.completedRoots,
            incompleteRoots: state.incompleteRoots,
            withdrawnRoots: state.withdrawnRoots,
            cancelled: observedCancel != nil,
            wallTimeMs: wallMs,
            peakMemoryBytes: Self.currentPeakMemoryBytes(),
            cancellationDelayMs: cancelDelayMs
        )
    }

    private struct RetryCandidate: Sendable {
        let descriptor: Policy.SourceDescriptor
        let decision: Policy.Decision
        let previouslyStored: Bool
    }

    private struct ScanState {
        var visitedCount = 0
        var readCount = 0
        var unchangedCount = 0
        var skippedCount = 0
        var changedCount = 0
        var deletedCount = 0
        var retriedCount = 0
        var deferredRetryCount = 0
        var linksAppliedCount = 0
        var coverage: [Policy.ContentClass: ContentCoverage] = [:]
        var seenHardlinks = Set<Policy.FileIdentity>()
        var completedRoots: [Policy.RootID] = []
        var incompleteRoots: [Policy.RootID] = []
        var withdrawnRoots: [Policy.RootID] = []

        mutating func recordCoverage(_ contentClass: Policy.ContentClass, eligibility: Policy.Eligibility) {
            var entry = coverage[contentClass, default: ContentCoverage()]
            switch eligibility {
            case .extractText: entry.extracted += 1
            case .metadataOnly: entry.metadataOnly += 1
            case .reject: entry.rejected += 1
            }
            coverage[contentClass] = entry
        }

        mutating func merge(from root: RootScanSnapshot) {
            visitedCount += root.visitedCount
            readCount += root.readCount
            unchangedCount += root.unchangedCount
            skippedCount += root.skippedCount
            changedCount += root.changedCount
            deletedCount += root.deletedCount
            for (contentClass, cov) in root.coverage {
                var current = coverage[contentClass, default: ContentCoverage()]
                current.extracted += cov.extracted
                current.metadataOnly += cov.metadataOnly
                current.rejected += cov.rejected
                coverage[contentClass] = current
            }
        }
    }

    private func deduplicatedRoots(_ roots: [Policy.ApprovedRoot]) -> [Policy.ApprovedRoot] {
        var counts: [Policy.RootID: Int] = [:]
        for root in roots { counts[root.id, default: 0] += 1 }
        return roots.filter { counts[$0.id] == 1 }
    }

    private func isRootRevoked(_ root: Policy.ApprovedRoot) -> Bool {
        guard configuration.settings.isEnabled else { return true }
        switch root.kind {
        case .obsidianMirror:
            return !configuration.settings.includeObsidianMirror
                || !configuration.settings.enabledCategories.contains(.obsidianMirror)
        case .academicRoot:
            return !configuration.settings.enabledCategories.contains(.academic)
        case .researchRoot:
            return !configuration.settings.enabledCategories.contains(.research)
        case .repositoryRoot:
            return !configuration.settings.enabledCategories.contains(.repositories)
        case .customScoped:
            return !configuration.settings.enabledCategories.contains(.customScoped)
        case .aiosWorkspace:
            return false
        }
    }

    private func scanEnabledRoot(
        _ root: Policy.ApprovedRoot,
        scanID: Int64,
        forceReevaluate: Set<Policy.DocumentID>,
        hints: [DiscoveryHint],
        state: inout ScanState,
        onCancel: () -> Void
    ) async {
        let rootState = RootScanBox()
        var rootOutcome: EnumerationOutcome = .completed

        do {
            try await configuration.checkpoint(.afterRootOpen(root.id))
            rootOutcome = try await configuration.sourceProvider.enumerateRoot(
                root,
                configuration.environment.policyRevision,
                configuration.pageSize,
                hints
            ) { [self] page, identity in
                if Task.isCancelled { throw CancellationError() }
                if rootState.pageIndex == 0 { rootState.pinnedRoot = identity }
                guard rootState.pinnedRoot == identity else { throw Failure.rootUnmounted }
                let currentPage = rootState.nextPageIndex()
                try await configuration.checkpoint(.beforePage(root.id, currentPage))
                try Task.checkCancellation()
                try await processPage(
                    page,
                    root: root,
                    scanID: scanID,
                    forceReevaluate: forceReevaluate,
                    rootState: rootState
                )
                try await configuration.checkpoint(.afterPage(root.id, currentPage))
            }
        } catch is CancellationError {
            onCancel()
            rootOutcome = .cancelled
        } catch let failure as Index.Failure where failure == .staleRevision || failure == .closed {
            rootOutcome = .unavailable
        } catch {
            rootOutcome = .ioError(EIO)
        }

        defer { state.merge(from: rootState.snapshot()) }

        if rootOutcome == .cancelled || Task.isCancelled {
            onCancel()
            state.incompleteRoots.append(root.id)
            return
        }

        let scannedIdentity: Policy.FileIdentity?
        switch rootOutcome {
        case .completed: scannedIdentity = nil
        case .fileSystemComplete(let identity): scannedIdentity = identity
        default:
            state.incompleteRoots.append(root.id)
            return
        }

        // Retry transient read races before retiring missing IDs so survivors keep seen marks.
        if !rootState.retryQueue.isEmpty {
            let retries = rootState.takeRetries()
            let retryStats: RetrySummary
            do {
                retryStats = try await processRetries(retries, root: root, scanID: scanID, rootState: rootState)
            } catch {
                if error is CancellationError || Task.isCancelled { onCancel() }
                state.incompleteRoots.append(root.id)
                return
            }
            state.readCount += retryStats.readCount
            state.changedCount += retryStats.changedCount
            state.retriedCount += retryStats.retriedCount
            state.deferredRetryCount += retryStats.deferredCount
            state.deletedCount += retryStats.deletedCount
            if retryStats.cancelled || Task.isCancelled {
                onCancel()
                state.incompleteRoots.append(root.id)
                return
            }
        }

        do {
            try await configuration.checkpoint(.beforeRetireMissing(root.id))
            try Task.checkCancellation()
            guard configuration.revisionIsCurrent(configuration.environment.policyRevision) else {
                throw Index.Failure.staleRevision
            }
            if let scannedIdentity, !FileSystemSource.isCurrentRoot(root, identity: scannedIdentity) {
                throw Failure.rootUnmounted
            }
            let retired = try await configuration.index.retireMissing(inRoot: root.id, scanID: scanID)
            state.deletedCount += retired
            state.linksAppliedCount += try await configuration.index.resolveScanLinks(inRoot: root.id, scanID: scanID)
            state.completedRoots.append(root.id)
        } catch is CancellationError {
            onCancel()
            state.incompleteRoots.append(root.id)
        } catch {
            state.incompleteRoots.append(root.id)
        }
    }

    private final class RootScanBox: @unchecked Sendable {
        var pageIndex = 0
        var visitedCount = 0
        var readCount = 0
        var unchangedCount = 0
        var skippedCount = 0
        var changedCount = 0
        var deletedCount = 0
        var coverage: [Policy.ContentClass: ContentCoverage] = [:]
        var seenHardlinks = Set<Policy.FileIdentity>()
        var pinnedRoot: Policy.FileIdentity?
        var retryQueue: [RetryCandidate] = []

        func nextPageIndex() -> Int {
            let current = pageIndex
            pageIndex += 1
            return current
        }

        func takeRetries() -> [RetryCandidate] {
            let items = retryQueue
            retryQueue.removeAll()
            return items
        }

        func snapshot() -> RootScanSnapshot {
            RootScanSnapshot(
                visitedCount: visitedCount,
                readCount: readCount,
                unchangedCount: unchangedCount,
                skippedCount: skippedCount,
                changedCount: changedCount,
                deletedCount: deletedCount,
                coverage: coverage
            )
        }
    }

    private struct RootScanSnapshot {
        let visitedCount: Int
        let readCount: Int
        let unchangedCount: Int
        let skippedCount: Int
        let changedCount: Int
        let deletedCount: Int
        let coverage: [Policy.ContentClass: ContentCoverage]
    }

    private func processPage(
        _ descriptors: [Policy.SourceDescriptor],
        root: Policy.ApprovedRoot,
        scanID: Int64,
        forceReevaluate: Set<Policy.DocumentID>,
        rootState: RootScanBox
    ) async throws {
        var deduped: [Policy.SourceDescriptor] = []
        deduped.reserveCapacity(descriptors.count)
        for descriptor in descriptors {
            rootState.visitedCount += 1
            if descriptor.sourceKind == .regularFile,
               let identity = descriptor.fileIdentity,
               !rootState.seenHardlinks.insert(identity).inserted {
                // Skip duplicate hardlink entries in the same scan to prevent weight amplification.
                rootState.skippedCount += 1
                continue
            }
            deduped.append(descriptor)
        }
        guard !deduped.isEmpty else { return }

        let statuses = try await configuration.index.prepareScanPage(
            deduped,
            scanID: scanID,
            forceReevaluate: forceReevaluate
        )
        var extractionTargets: [(Policy.SourceDescriptor, Policy.Decision, Bool)] = []

        for (descriptor, status) in zip(deduped, statuses) {
            switch status {
            case .unchanged(_, let eligibility):
                let decision = Policy.evaluate(
                    descriptor, environment: configuration.environment, settings: configuration.settings
                )
                rootState.unchangedCount += 1
                if eligibility == .metadataOnly { rootState.skippedCount += 1 }
                recordCoverage(&rootState.coverage, decision.contentClass, eligibility: eligibility)
            case .storedMetadataOnly(_, let decision):
                rootState.skippedCount += 1
                rootState.changedCount += 1
                recordCoverage(&rootState.coverage, decision.contentClass, eligibility: .metadataOnly)
            case .needsExtraction(_, let decision, let previouslyStored):
                extractionTargets.append((descriptor, decision, previouslyStored))
            case .withdrawn:
                rootState.skippedCount += 1
                rootState.deletedCount += 1
                let decision = Policy.evaluate(
                    descriptor, environment: configuration.environment, settings: configuration.settings
                )
                recordCoverage(&rootState.coverage, decision.contentClass, eligibility: .reject)
            case .rejected:
                rootState.skippedCount += 1
                let decision = Policy.evaluate(
                    descriptor, environment: configuration.environment, settings: configuration.settings
                )
                recordCoverage(&rootState.coverage, decision.contentClass, eligibility: .reject)
            case .staleScan:
                rootState.skippedCount += 1
            }
        }

        guard !extractionTargets.isEmpty else { return }
        var commitItems: [Index.ScanItem] = []
        commitItems.reserveCapacity(extractionTargets.count)

        for (descriptor, decision, previouslyStored) in extractionTargets {
            try Task.checkCancellation()
            guard configuration.revisionIsCurrent(configuration.environment.policyRevision) else {
                throw Index.Failure.staleRevision
            }
            guard let docID = decision.documentID else { continue }
            try await configuration.checkpoint(.beforeRead(docID))
            let outcome = try await readAndExtract(descriptor, decision: decision, root: root, pin: rootState.pinnedRoot)
            try await configuration.checkpoint(.afterRead(docID))

            switch outcome {
            case .extracted(let item, let verifiedDecision):
                rootState.readCount += 1
                rootState.changedCount += 1
                recordCoverage(&rootState.coverage, verifiedDecision.contentClass, eligibility: .extractText)
                commitItems.append(item)
            case .metadataOnly(let verifiedDescriptor, let verifiedDecision):
                rootState.skippedCount += 1
                rootState.changedCount += 1
                recordCoverage(&rootState.coverage, verifiedDecision.contentClass, eligibility: .metadataOnly)
                commitItems.append(Index.ScanItem(descriptor: verifiedDescriptor, terms: [], links: []))
            case .withdrawn(let withdrawnDescriptor, let withdrawnClass, let wasRead):
                if wasRead { rootState.readCount += 1 }
                rootState.skippedCount += 1
                if previouslyStored { rootState.deletedCount += 1 }
                recordCoverage(&rootState.coverage, withdrawnClass, eligibility: .reject)
                commitItems.append(
                    Index.ScanItem(descriptor: withdrawnDescriptor, terms: [], links: [], forceWithdrawal: true)
                )
            case .retryLater:
                rootState.readCount += 1
                rootState.retryQueue.append(
                    RetryCandidate(descriptor: descriptor, decision: decision, previouslyStored: previouslyStored)
                )
            case .skipped:
                rootState.skippedCount += 1
            case .unmounted:
                throw Failure.rootUnmounted
            case .ioError(let code):
                throw Failure.ioFailure(code)
            }
        }

        if !commitItems.isEmpty {
            try Task.checkCancellation()
            try verifyRoot(root, pin: rootState.pinnedRoot)
            try await configuration.index.commitExtractedPage(commitItems, scanID: scanID)
        }
    }

    private struct RetrySummary {
        var readCount = 0
        var changedCount = 0
        var retriedCount = 0
        var deferredCount = 0
        var deletedCount = 0
        var cancelled = false
    }

    private func processRetries(
        _ retries: [RetryCandidate],
        root: Policy.ApprovedRoot,
        scanID: Int64,
        rootState: RootScanBox
    ) async throws -> RetrySummary {
        var summary = RetrySummary()
        for item in retries {
            if Task.isCancelled {
                summary.cancelled = true
                return summary
            }
            var attempt = 0
            var resolved = false
            while attempt < configuration.maxRetriesPerDocument {
                attempt += 1
                if Task.isCancelled {
                    summary.cancelled = true
                    return summary
                }
                guard configuration.revisionIsCurrent(configuration.environment.policyRevision) else {
                    throw Index.Failure.staleRevision
                }
                let refreshed: Policy.SourceDescriptor
                if let pin = rootState.pinnedRoot {
                    guard let current = FileSystemSource.statDescriptor(
                        matching: item.descriptor, root: root, pinnedRoot: pin,
                        policyRevision: configuration.environment.policyRevision
                    ) else { throw Failure.rootUnmounted }
                    refreshed = current
                } else {
                    refreshed = item.descriptor
                }
                let decision = Policy.evaluate(
                    refreshed, environment: configuration.environment, settings: configuration.settings
                )
                guard decision.eligibility == .extractText else {
                    try verifyRoot(root, pin: rootState.pinnedRoot)
                    try await configuration.index.commitExtractedPage(
                        [Index.ScanItem(descriptor: refreshed, terms: [], links: [])],
                        scanID: scanID
                    )
                    recordCoverage(&rootState.coverage, decision.contentClass, eligibility: decision.eligibility)
                    if decision.eligibility == .reject {
                        summary.deletedCount += 1
                    } else {
                        summary.changedCount += 1
                    }
                    resolved = true
                    break
                }
                let outcome = try await readAndExtract(
                    refreshed, decision: decision, root: root, pin: rootState.pinnedRoot
                )
                try verifyRoot(root, pin: rootState.pinnedRoot)
                summary.readCount += 1
                switch outcome {
                case .extracted(let scanItem, let verifiedDecision):
                    let committed = try await configuration.index.commitExtractedPage([scanItem], scanID: scanID)
                    if committed == [.stored] {
                        summary.changedCount += 1
                        summary.retriedCount += 1
                        recordCoverage(&rootState.coverage, verifiedDecision.contentClass, eligibility: .extractText)
                    }
                    resolved = true
                case .metadataOnly(let verifiedDescriptor, let verifiedDecision):
                    recordCoverage(&rootState.coverage, verifiedDecision.contentClass, eligibility: .metadataOnly)
                    try await configuration.index.commitExtractedPage(
                        [Index.ScanItem(descriptor: verifiedDescriptor, terms: [], links: [])],
                        scanID: scanID
                    )
                    summary.changedCount += 1
                    summary.retriedCount += 1
                    resolved = true
                case .withdrawn(let withdrawnDescriptor, let contentClass, _):
                    recordCoverage(&rootState.coverage, contentClass, eligibility: .reject)
                    try await configuration.index.commitExtractedPage(
                        [Index.ScanItem(descriptor: withdrawnDescriptor, terms: [], links: [], forceWithdrawal: true)],
                        scanID: scanID
                    )
                    if item.previouslyStored { summary.deletedCount += 1 }
                    resolved = true
                case .retryLater:
                    continue
                case .unmounted: throw Failure.rootUnmounted
                case .ioError(let code): throw Failure.ioFailure(code)
                case .skipped:
                    break
                }
                if resolved { break }
            }
            if !resolved {
                summary.deferredCount += 1
            }
        }
        return summary
    }

    private enum ExtractOutcome {
        case extracted(Index.ScanItem, Policy.Decision)
        case metadataOnly(Policy.SourceDescriptor, Policy.Decision)
        case withdrawn(Policy.SourceDescriptor, Policy.ContentClass, wasRead: Bool)
        case retryLater
        case skipped
        case unmounted
        case ioError(Int32)
    }

    private func verifyRoot(_ root: Policy.ApprovedRoot, pin: Policy.FileIdentity?) throws {
        try Task.checkCancellation()
        guard configuration.revisionIsCurrent(configuration.environment.policyRevision) else {
            throw Index.Failure.staleRevision
        }
        if let pin, !FileSystemSource.isCurrentRoot(root, identity: pin) { throw Failure.rootUnmounted }
    }

    private func readAndExtract(
        _ descriptor: Policy.SourceDescriptor, decision: Policy.Decision,
        root: Policy.ApprovedRoot, pin: Policy.FileIdentity?
    ) async throws -> ExtractOutcome {
        try verifyRoot(root, pin: pin)
        // No isolated, killable PDF helper is available; never reopen a verified file by URL.
        if decision.contentClass == .pdf { return .metadataOnly(descriptor, decision) }

        let readResult = try await configuration.sourceProvider.readDocument(
            descriptor, root, pin, configuration.maxExtractBytes
        )
        try Task.checkCancellation()
        guard configuration.revisionIsCurrent(configuration.environment.policyRevision) else {
            throw Index.Failure.staleRevision
        }
        switch readResult {
        case .content(let data, let verifiedDescriptor):
            let verifiedDecision = Policy.evaluate(
                verifiedDescriptor, environment: configuration.environment, settings: configuration.settings
            )
            guard verifiedDecision.eligibility != .reject else {
                return .withdrawn(verifiedDescriptor, verifiedDecision.contentClass, wasRead: true)
            }
            if verifiedDecision.eligibility == .metadataOnly {
                return .metadataOnly(verifiedDescriptor, verifiedDecision)
            }
            guard !data.contains(0), let text = String(bytes: data, encoding: .utf8) else {
                return .metadataOnly(verifiedDescriptor, verifiedDecision)
            }
            if DictationVocabularyExtractor.isSensitiveTextOrPath(text) {
                return .withdrawn(verifiedDescriptor, .sensitive, wasRead: true)
            }
            let filename = verifiedDescriptor.relativeComponents.last ?? ""
            let isFocused = verifiedDecision.priority == .focused
            let terms: [Index.Term]
            let rawLinks: [RawLink]
            switch verifiedDecision.contentClass {
            case .markdown:
                terms = extractMarkdownTerms(from: text, filename: filename, isFocused: isFocused)
                rawLinks = extractMarkdownLinks(from: text)
            case .plainText:
                let cleaned = isTeXOrBib(filename) ? stripLaTeXComments(text) : text
                terms = extractPlainTerms(from: cleaned, filename: filename, isFocused: isFocused)
                rawLinks = []
            case .repositorySource:
                terms = extractRepositoryTerms(from: text, filename: filename, isFocused: isFocused)
                rawLinks = []
            default:
                return .metadataOnly(verifiedDescriptor, verifiedDecision)
            }
            let sourceDir = Array(verifiedDescriptor.relativeComponents.dropLast())
            let selectors: [[String]] = verifiedDecision.projectID == nil ? [] : rawLinks.compactMap {
                linkSelectors($0, sourceDir: sourceDir)
            }
            return .extracted(
                Index.ScanItem(descriptor: verifiedDescriptor, terms: terms, selectors: selectors), verifiedDecision
            )
        case .exceedsLimit(let verifiedDescriptor):
            let updatedDecision = Policy.evaluate(
                verifiedDescriptor, environment: configuration.environment, settings: configuration.settings
            )
            return .metadataOnly(verifiedDescriptor, updatedDecision)
        case .changedDuringRead:
            return .retryLater
        case .unavailableOrRejected(let rejectedDescriptor):
            return .withdrawn(rejectedDescriptor, decision.contentClass, wasRead: false)
        case .unmounted:
            return .unmounted
        case .ioError(let code):
            return .ioError(code)
        }
    }

    private static let inlineMarkdownLinkRegex = try? NSRegularExpression(
        pattern: #"!?\[([^\[\]]*)\]\([^()\n]+\)"#
    )

    private func extractMarkdownTerms(from text: String, filename: String, isFocused: Bool) -> [Index.Term] {
        let focusBonus = isFocused ? 2 : 0
        var weighted: [(String, Int)] = []
        // Strip link destinations before extracting vocabulary.
        var proseText = text
        if let regex = Self.inlineMarkdownLinkRegex {
            let range = NSRange(proseText.startIndex..<proseText.endIndex, in: proseText)
            proseText = regex.stringByReplacingMatches(in: proseText, range: range, withTemplate: "$1")
        }
        let mdTerms = DictationVocabularyExtractor.extractMarkdownTerms(
            from: proseText,
            maxTerms: configuration.maxRetainedTermsPerDocument,
            isCommonEnglishWord: configuration.isCommonEnglishWord
        )
        for (idx, term) in mdTerms.enumerated() {
            let weight = (idx < 12 ? 8 : 4) + focusBonus
            weighted.append((term, weight))
        }
        let fileTerms = DictationVocabularyExtractor.extractFilenameTerms(
            from: filename,
            isDirectory: false,
            isCommonEnglishWord: configuration.isCommonEnglishWord
        )
        for term in fileTerms {
            weighted.append((term, 5 + focusBonus))
        }
        return normalizeIndexableTerms(weighted)
    }

    private func extractPlainTerms(from text: String, filename: String, isFocused: Bool) -> [Index.Term] {
        let focusBonus = isFocused ? 2 : 0
        var weighted: [(String, Int)] = []
        let chunkLimit = 12_000
        var offset = text.startIndex
        while offset < text.endIndex && weighted.count < configuration.maxRetainedTermsPerDocument * 2 {
            let end = text.index(offset, offsetBy: chunkLimit, limitedBy: text.endIndex) ?? text.endIndex
            let slice = String(text[offset..<end])
            let chunkTerms = DictationVocabularyExtractor.extractDistinctiveTerms(
                from: slice,
                maxTerms: configuration.maxRetainedTermsPerDocument,
                isCommonEnglishWord: configuration.isCommonEnglishWord
            )
            for term in chunkTerms { weighted.append((term, 4 + focusBonus)) }
            offset = end
        }
        for term in DictationVocabularyExtractor.extractFilenameTerms(
            from: filename, isDirectory: false, isCommonEnglishWord: configuration.isCommonEnglishWord
        ) {
            weighted.append((term, 5 + focusBonus))
        }
        return normalizeIndexableTerms(weighted)
    }

    private static let repoDeclRegex = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:(?:public|internal|private|fileprivate|open|final|nonisolated|export|async)\s+)*"#
            + #"(?:struct|class|enum|protocol|actor|typealias|extension|func|def|interface|type|trait|impl|fn|module|namespace)"#
            + #"\s+([A-Za-z_][A-Za-z0-9_]{1,64})(?:[^{;\n]*)?"#
    )
    private static let swiftStringLiteralRegex = try? NSRegularExpression(
        pattern: #"\"\"\"[\s\S]*?\"\"\"|\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#
    )
    private static let blockCommentRegex = try? NSRegularExpression(pattern: #"/\*[\s\S]*?\*/"#)
    private static let lineCommentRegex = try? NSRegularExpression(pattern: #"(?m)(?://|#).*$"#)

    private func extractRepositoryTerms(from text: String, filename: String, isFocused: Bool) -> [Index.Term] {
        let focusBonus = isFocused ? 2 : 0
        var weighted: [(String, Int)] = []
        for term in DictationVocabularyExtractor.extractFilenameTerms(
            from: filename, isDirectory: false, isCommonEnglishWord: configuration.isCommonEnglishWord
        ) {
            weighted.append((term, 6 + focusBonus))
        }

        // Strip string literals and comments so repo indexing retains declarations, never literals.
        var stripped = text
        for regex in [Self.swiftStringLiteralRegex, Self.blockCommentRegex, Self.lineCommentRegex] {
            if let regex {
                let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
                stripped = regex.stringByReplacingMatches(in: stripped, range: range, withTemplate: " ")
            }
        }
        if let regex = Self.repoDeclRegex {
            let ns = stripped as NSString
            let matches = regex.matches(in: stripped, range: NSRange(location: 0, length: ns.length))
            for match in matches {
                let identifier = ns.substring(with: match.range(at: 1))
                weighted.append((identifier, 7 + focusBonus))
                let lineText = ns.substring(with: match.range)
                for extra in DictationVocabularyExtractor.extractDistinctiveTerms(
                    from: lineText, maxTerms: 6, isCommonEnglishWord: configuration.isCommonEnglishWord
                ) {
                    weighted.append((extra, 5 + focusBonus))
                }
            }
        }
        return normalizeIndexableTerms(weighted)
    }

    private func normalizeIndexableTerms(_ candidates: [(String, Int)]) -> [Index.Term] {
        var bestByKey: [String: (spelling: String, weight: Int)] = [:]
        var orderedKeys: [String] = []
        let limit = configuration.maxRetainedTermsPerDocument

        func consider(_ raw: String, weight: Int) {
            let clean = DictationVocabularyExtractor.sanitizeTerm(raw)
            guard !clean.isEmpty, clean.utf8.count <= 128,
                  clean.contains(where: \.isLetter),
                  clean.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
                  !DictationVocabularyExtractor.isSensitiveTextOrPath(clean),
                  !DictationVocabularyExtractor.looksLikeSecretValue(clean),
                  !DictationVocabularyExtractor.looksLikeNoiseOrHashToken(clean),
                  !DictationVocabularyExtractor.isGenericEnglishTerm(
                      clean, isCommonEnglishWord: configuration.isCommonEnglishWord
                  ) else { return }
            let normalized = clean.lowercased().precomposedStringWithCanonicalMapping
            let key = configuration.phoneticKey(normalized)
            guard key.utf8.count <= 128, key.allSatisfy({ $0.isLetter || $0.isNumber }) else { return }
            let clampedWeight = min(100, max(1, weight))
            if var existing = bestByKey[normalized] {
                existing.spelling = DictationVocabularyExtractor.preferredSpelling(
                    existing: existing.spelling, incoming: clean
                )
                existing.weight = max(existing.weight, clampedWeight)
                bestByKey[normalized] = existing
            } else {
                guard orderedKeys.count < limit else { return }
                orderedKeys.append(normalized)
                bestByKey[normalized] = (clean, clampedWeight)
            }
        }

        for (raw, weight) in candidates {
            if raw.contains(" ") || raw.contains(".") {
                for part in raw.split(whereSeparator: { $0 == " " || $0 == "." }) {
                    consider(String(part), weight: weight)
                }
            } else {
                consider(raw, weight: weight)
            }
        }
        return orderedKeys.compactMap { key in
            bestByKey[key].map { Index.Term($0.spelling, weight: $0.weight) }
        }
    }

    private func isTeXOrBib(_ filename: String) -> Bool {
        let lower = filename.lowercased()
        return lower.hasSuffix(".tex") || lower.hasSuffix(".bib")
    }

    private func stripLaTeXComments(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let str = String(line)
            var escaped = false
            for idx in str.indices {
                let ch = str[idx]
                if escaped {
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    escaped = true
                    continue
                }
                if ch == "%" {
                    return String(str[..<idx])
                }
            }
            return str
        }.joined(separator: "\n")
    }

    private enum RawLinkKind: Sendable {
        case markdownRelative
        case wikiLink
    }

    private struct RawLink: Sendable {
        let kind: RawLinkKind
        let target: String
    }

    private static let fencedCodeRegex = try? NSRegularExpression(pattern: #"```[\s\S]*?```"#)
    private static let mdLinkRegex = try? NSRegularExpression(pattern: #"(?<!!)\[[^\[\]]*\]\(([^()\n]+)\)"#)
    private static let wikiLinkRegex = try? NSRegularExpression(pattern: #"(?<!!)\[\[([^\[\]\n]+)\]\]"#)

    private func extractMarkdownLinks(from content: String) -> [RawLink] {
        var cleaned = content
        if let fenced = Self.fencedCodeRegex {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = fenced.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
        }
        let ns = cleaned as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var links: [RawLink] = []
        if let mdRegex = Self.mdLinkRegex {
            for match in mdRegex.matches(in: cleaned, range: fullRange) {
                if links.count >= configuration.maxLinksPerDocument { break }
                let raw = ns.substring(with: match.range(at: 1))
                links.append(RawLink(kind: .markdownRelative, target: raw))
            }
        }
        if let wikiRegex = Self.wikiLinkRegex {
            for match in wikiRegex.matches(in: cleaned, range: fullRange) {
                if links.count >= configuration.maxLinksPerDocument { break }
                let raw = ns.substring(with: match.range(at: 1))
                links.append(RawLink(kind: .wikiLink, target: raw))
            }
        }
        return links
    }

    private func linkSelectors(_ raw: RawLink, sourceDir: [String]) -> [String]? {
        guard raw.target.utf8.count <= 2048 else { return nil }
        switch raw.kind {
        case .markdownRelative:
            var target = raw.target.trimmingCharacters(in: .whitespacesAndNewlines)
            if target.hasPrefix("<"), target.hasSuffix(">"), target.count >= 2 {
                target = String(target.dropFirst().dropLast())
            } else if let space = target.firstIndex(where: \.isWhitespace) {
                target = String(target[..<space])
            }
            if let hash = target.firstIndex(of: "#") { target = String(target[..<hash]) }
            guard !target.isEmpty,
                  !target.contains("://"), !target.lowercased().hasPrefix("mailto:"),
                  !target.lowercased().hasPrefix("tel:"), !target.lowercased().hasPrefix("javascript:"),
                  !target.hasPrefix("/"), !target.hasPrefix("~"),
                  !target.contains("\\"), !target.contains("\0"),
                  !target.lowercased().contains("%2f"),
                  let decoded = target.removingPercentEncoding else { return nil }
            guard let resolvedComponents = resolveRelativePath(decoded, from: sourceDir) else { return nil }
            return ["path:" + resolvedComponents.joined(separator: "/")]
        case .wikiLink:
            let beforeAlias = raw.target.split(separator: "|", maxSplits: 1).first.map(String.init) ?? raw.target
            let beforeAnchor = beforeAlias.split(separator: "#", maxSplits: 1).first.map(String.init) ?? beforeAlias
            let clean = beforeAnchor.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard !clean.isEmpty,
                  !clean.contains("://"), !clean.hasPrefix("/"), !clean.hasPrefix("~"),
                  !clean.contains("\\"), !clean.contains("\0"), !clean.contains("..") else { return nil }
            if clean.contains("/") {
                let parts = clean.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                guard !parts.isEmpty,
                      parts.allSatisfy({ !$0.isEmpty && $0 != "." && !$0.hasPrefix(".") }) else { return nil }
                return ["path:" + (sourceDir + parts).joined(separator: "/"), "path:" + clean]
            }
            guard !clean.hasPrefix(".") else { return nil }
            return ["name:" + clean]
        }
    }

    private func resolveRelativePath(_ relative: String, from base: [String]) -> [String]? {
        var stack = base
        for rawPart in relative.split(separator: "/", omittingEmptySubsequences: false) {
            let part = String(rawPart).precomposedStringWithCanonicalMapping
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
                continue
            }
            guard !part.hasPrefix(".") else { return nil }
            stack.append(part)
        }
        return stack.isEmpty ? nil : stack
    }

    private func recordCoverage(
        _ coverage: inout [Policy.ContentClass: ContentCoverage],
        _ contentClass: Policy.ContentClass,
        eligibility: Policy.Eligibility
    ) {
        var entry = coverage[contentClass, default: ContentCoverage()]
        switch eligibility {
        case .extractText: entry.extracted += 1
        case .metadataOnly: entry.metadataOnly += 1
        case .reject: entry.rejected += 1
        }
        coverage[contentClass] = entry
    }

    private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: .now).components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }

    private static func currentPeakMemoryBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        if info.ledger_phys_footprint_peak > 0 {
            return UInt64(info.ledger_phys_footprint_peak)
        }
        return info.phys_footprint > 0 ? UInt64(info.phys_footprint) : 0
    }
}

private enum FileSystemSource {
    typealias Policy = DictationSourcePolicy
    private static let datalessFlag: UInt32 = 0x4000_0000

    private struct DirectoryEntry {
        let name: String
        let statInfo: stat
        let isSymlinkOrAlias: Bool
        let isPackage: Bool
        let isDirectory: Bool
        let isRegularFile: Bool
        let isReadable: Bool
        let isDataless: Bool
    }

    /// Keep the thread-local I/O policy on one thread across synchronous traversal.
    private static func withoutDatalessMaterialization<T>(_ body: () -> T) -> T {
        let policyType = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(policyType, IOPOL_SCOPE_THREAD)
        setiopolicy_np(policyType, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { if previous >= 0 { setiopolicy_np(policyType, IOPOL_SCOPE_THREAD, previous) } }
        return body()
    }

    static func enumerateRoot(
        root: Policy.ApprovedRoot,
        policyRevision: UInt64,
        pageSize: Int,
        hints: [DictationSourceScanner.DiscoveryHint],
        onEntry: @Sendable () -> Void,
        onPage: DictationSourceScanner.SourceProvider.PageHandler
    ) async throws -> DictationSourceScanner.EnumerationOutcome {
        let openResult = withoutDatalessMaterialization { openVerifiedRoot(root) }
        let rootFD: Int32
        let rootStat: stat
        switch openResult {
        case .opened(let fd, let st):
            rootFD = fd
            rootStat = st
        case .failed(let outcome):
            return outcome
        }
        defer { Darwin.close(rootFD) }

        let pin = Policy.FileIdentity(volumeID: String(rootStat.st_dev), fileNumber: UInt64(rootStat.st_ino))
        let hintedTopLevel = Set(hints.prefix(512).compactMap { $0.relativeComponents.first })
        guard let initial = DirectoryCursor(fd: Darwin.dup(rootFD), components: [], hints: hintedTopLevel) else {
            return .ioError(EIO)
        }
        var stack = [initial]
        var pageBuffer: [Policy.SourceDescriptor] = []
        pageBuffer.reserveCapacity(pageSize)

        while let frame = stack.last {
            if Task.isCancelled { return .cancelled }
            let listing = withoutDatalessMaterialization {
                nextEntry(frame, rootDevice: rootStat.st_dev, onEntry: onEntry)
            }
            switch listing {
            case .finished:
                stack.removeLast()
            case .failed(let outcome):
                return outcome
            case .entry(let entry):
                if Task.isCancelled { return .cancelled }
                let components = frame.components + [entry.name]
                let kind: Policy.SourceKind = if entry.isSymlinkOrAlias {
                    .symlink
                } else if entry.isDirectory {
                    .directory
                } else if entry.isRegularFile {
                    .regularFile
                } else {
                    .specialFile
                }
                let evidence = Policy.PathEvidence(
                    hasSymlinkComponent: entry.isSymlinkOrAlias,
                    hasPackageComponent: entry.isPackage,
                    isDatalessPlaceholder: entry.isDataless
                )
                let modified = dateFromTimespec(entry.statInfo.st_mtimespec)
                let identity = Policy.FileIdentity(
                    volumeID: String(entry.statInfo.st_dev),
                    fileNumber: UInt64(entry.statInfo.st_ino)
                )
                let descriptor = Policy.SourceDescriptor(
                    sourceKind: kind,
                    rootID: root.id,
                    relativeComponents: components,
                    fileIdentity: identity,
                    size: entry.isRegularFile ? Int64(entry.statInfo.st_size) : nil,
                    modifiedAt: modified,
                    policyRevision: policyRevision,
                    accessState: entry.isReadable ? .readable : .unreadable,
                    pathEvidence: evidence
                )

                pageBuffer.append(descriptor)
                if pageBuffer.count >= pageSize {
                    let page = pageBuffer
                    pageBuffer.removeAll(keepingCapacity: true)
                    try await onPage(page, pin)
                }

                if entry.isDirectory, !entry.isSymlinkOrAlias, !entry.isPackage, !entry.isDataless,
                   !shouldPruneDirectory(descriptor) {
                    guard entry.isReadable else { return .ioError(EACCES) }
                    guard stack.count < 64 else { return .ioError(EOVERFLOW) }
                    let child = withoutDatalessMaterialization {
                        openDirectoryChain(
                            from: rootFD, rootResolvedPath: root.resolvedPath,
                            rootDevice: rootStat.st_dev, components: components
                        )
                    }
                    guard let child, let cursor = DirectoryCursor(fd: child, components: components) else {
                        return .ioError(EIO)
                    }
                    stack.append(cursor)
                }
            }
        }

        if !pageBuffer.isEmpty {
            try await onPage(pageBuffer, pin)
        }
        return .fileSystemComplete(pin)
    }

    static func isCurrentRoot(_ root: Policy.ApprovedRoot, identity: Policy.FileIdentity) -> Bool {
        withoutDatalessMaterialization {
            guard case .opened(let fd, let info) = openVerifiedRoot(root) else { return false }
            defer { Darwin.close(fd) }
            return identity.volumeID == String(info.st_dev) && identity.fileNumber == UInt64(info.st_ino)
        }
    }

    private static func shouldPruneDirectory(_ descriptor: Policy.SourceDescriptor) -> Bool {
        guard let last = descriptor.relativeComponents.last else { return false }
        if last.hasPrefix(".") || DictationVocabularyExtractor.isIgnoredVocabularyDirectoryName(last) {
            return true
        }
        return DictationVocabularyExtractor.isSensitiveTextOrPath(last)
    }

    static func statDescriptor(
        matching descriptor: Policy.SourceDescriptor,
        root: Policy.ApprovedRoot, pinnedRoot: Policy.FileIdentity,
        policyRevision: UInt64
    ) -> Policy.SourceDescriptor? {
        withoutDatalessMaterialization {
            guard case .opened(let rootFD, let rootStat) = openVerifiedRoot(root) else { return nil }
            defer { Darwin.close(rootFD) }
            guard String(rootStat.st_dev) == pinnedRoot.volumeID,
                  UInt64(rootStat.st_ino) == pinnedRoot.fileNumber else { return nil }
            guard let parentComponents = descriptor.relativeComponents.dropLast() as ArraySlice<String>?,
                  let filename = descriptor.relativeComponents.last else { return nil }
            let dirFD: Int32
            if parentComponents.isEmpty {
                dirFD = Darwin.dup(rootFD)
            } else if let opened = openDirectoryChain(
                from: rootFD,
                rootResolvedPath: root.resolvedPath,
                rootDevice: rootStat.st_dev,
                components: Array(parentComponents)
            ) {
                dirFD = opened
            } else {
                return nil
            }
            guard dirFD >= 0 else { return nil }
            defer { Darwin.close(dirFD) }
            var st = stat()
            guard fstatat(dirFD, filename, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            let isSym = (st.st_mode & S_IFMT) == S_IFLNK
            let isReg = (st.st_mode & S_IFMT) == S_IFREG
            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            let isDataless = (st.st_flags & datalessFlag) != 0
            let readable = !isSym && faccessat(dirFD, filename, R_OK, AT_EACCESS) == 0
            if !isSym && !readable && errno != EACCES && errno != EPERM { return nil }
            let flags = isSym ? (isAlias: true, isPackage: false) : inspectAliasAndPackage(dirFD: dirFD, name: filename)
            let evidence = Policy.PathEvidence(
                hasSymlinkComponent: isSym || flags.isAlias,
                hasPackageComponent: flags.isPackage,
                isDatalessPlaceholder: isDataless
            )
            let kind: Policy.SourceKind = if isSym || flags.isAlias {
                .symlink
            } else if isReg {
                .regularFile
            } else if isDir {
                .directory
            } else {
                .specialFile
            }
            return Policy.SourceDescriptor(
                sourceKind: kind,
                rootID: root.id,
                relativeComponents: descriptor.relativeComponents,
                fileIdentity: Policy.FileIdentity(volumeID: String(st.st_dev), fileNumber: UInt64(st.st_ino)),
                size: isReg ? Int64(st.st_size) : nil,
                modifiedAt: dateFromTimespec(st.st_mtimespec),
                policyRevision: policyRevision,
                accessState: readable ? .readable : .unreadable,
                pathEvidence: evidence
            )
        }
    }

    static func readDocument(
        descriptor: Policy.SourceDescriptor,
        root: Policy.ApprovedRoot, pinnedRoot: Policy.FileIdentity,
        maxBytes: Int,
        beforeFinalStat: @Sendable () -> Void
    ) -> DictationSourceScanner.ReadOutcome {
        withoutDatalessMaterialization {
            let rootOpen = openVerifiedRoot(root)
            guard case .opened(let rootFD, let rootStat) = rootOpen else {
                if case .failed(let outcome) = rootOpen {
                    switch outcome {
                    case .unmounted: return .unmounted
                    case .ioError(let code): return .ioError(code)
                    case .unavailable, .nonCanonical: return .ioError(EIO)
                    default: return .unavailableOrRejected(descriptor)
                    }
                }
                return .unavailableOrRejected(descriptor)
            }
            defer { Darwin.close(rootFD) }
            guard String(rootStat.st_dev) == pinnedRoot.volumeID,
                  UInt64(rootStat.st_ino) == pinnedRoot.fileNumber else { return .unmounted }

            guard let filename = descriptor.relativeComponents.last, !filename.isEmpty else {
                return .unavailableOrRejected(descriptor)
            }
            let parentComponents = Array(descriptor.relativeComponents.dropLast())
            let dirFD: Int32
            if parentComponents.isEmpty {
                dirFD = Darwin.dup(rootFD)
            } else if let opened = openDirectoryChain(
                from: rootFD,
                rootResolvedPath: root.resolvedPath,
                rootDevice: rootStat.st_dev,
                components: parentComponents
            ) {
                dirFD = opened
            } else {
                return .ioError(EIO)
            }
            guard dirFD >= 0 else { return .ioError(EBADF) }
            defer { Darwin.close(dirFD) }

            let flags = inspectAliasAndPackage(dirFD: dirFD, name: filename)
            if flags.isAlias {
                let symDesc = Policy.SourceDescriptor(
                    sourceKind: .symlink,
                    rootID: root.id,
                    relativeComponents: descriptor.relativeComponents,
                    fileIdentity: descriptor.fileIdentity,
                    size: nil,
                    modifiedAt: descriptor.modifiedAt,
                    policyRevision: descriptor.policyRevision,
                    accessState: .readable,
                    pathEvidence: Policy.PathEvidence(
                        hasSymlinkComponent: true, hasPackageComponent: flags.isPackage, isDatalessPlaceholder: false
                    )
                )
                return .unavailableOrRejected(symDesc)
            }

            let fileFD = openat(dirFD, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fileFD < 0 {
                let code = errno
                if code == ELOOP || code == EACCES || code == EPERM {
                    let failed = Policy.SourceDescriptor(
                        sourceKind: code == ELOOP ? .symlink : descriptor.sourceKind,
                        rootID: root.id,
                        relativeComponents: descriptor.relativeComponents,
                        fileIdentity: descriptor.fileIdentity,
                        size: descriptor.size,
                        modifiedAt: descriptor.modifiedAt,
                        policyRevision: descriptor.policyRevision,
                        accessState: .unreadable,
                        pathEvidence: Policy.PathEvidence(
                            hasSymlinkComponent: code == ELOOP,
                            hasPackageComponent: flags.isPackage,
                            isDatalessPlaceholder: false
                        )
                    )
                    return .unavailableOrRejected(failed)
                }
                if code == ENXIO || code == ENODEV { return .unmounted }
                return .ioError(code)
            }
            defer { Darwin.close(fileFD) }

            var openStat = stat()
            guard fstat(fileFD, &openStat) == 0 else {
                let code = errno
                return (code == ENXIO || code == ENODEV) ? .unmounted : .ioError(code)
            }
            guard (openStat.st_mode & S_IFMT) == S_IFREG else {
                let special = Policy.SourceDescriptor(
                    sourceKind: .specialFile,
                    rootID: root.id,
                    relativeComponents: descriptor.relativeComponents,
                    fileIdentity: nil,
                    size: nil,
                    modifiedAt: descriptor.modifiedAt,
                    policyRevision: descriptor.policyRevision,
                    accessState: .readable,
                    pathEvidence: descriptor.pathEvidence
                )
                return .unavailableOrRejected(special)
            }
            guard openStat.st_dev == rootStat.st_dev else { return .unmounted }
            if (openStat.st_flags & datalessFlag) != 0 {
                let dataless = Policy.SourceDescriptor(
                    sourceKind: .regularFile,
                    rootID: root.id,
                    relativeComponents: descriptor.relativeComponents,
                    fileIdentity: descriptor.fileIdentity,
                    size: Int64(openStat.st_size),
                    modifiedAt: dateFromTimespec(openStat.st_mtimespec),
                    policyRevision: descriptor.policyRevision,
                    accessState: .readable,
                    pathEvidence: Policy.PathEvidence(
                        hasSymlinkComponent: false, hasPackageComponent: flags.isPackage, isDatalessPlaceholder: true
                    )
                )
                return .unavailableOrRejected(dataless)
            }

            guard let verifiedPath = canonicalFDPath(fileFD) else { return .unavailableOrRejected(descriptor) }
            let expectedPath = (root.resolvedPath == "/" ? "/" : root.resolvedPath + "/")
                + descriptor.relativeComponents.joined(separator: "/")
            guard verifiedPath.precomposedStringWithCanonicalMapping
                == expectedPath.precomposedStringWithCanonicalMapping else {
                return .unavailableOrRejected(descriptor)
            }

            let openIdentity = Policy.FileIdentity(
                volumeID: String(openStat.st_dev), fileNumber: UInt64(openStat.st_ino)
            )
            let openModified = dateFromTimespec(openStat.st_mtimespec)
            let verifiedDescriptor = Policy.SourceDescriptor(
                sourceKind: .regularFile,
                rootID: root.id,
                relativeComponents: descriptor.relativeComponents,
                fileIdentity: openIdentity,
                size: Int64(openStat.st_size),
                modifiedAt: openModified,
                policyRevision: descriptor.policyRevision,
                accessState: .readable,
                pathEvidence: Policy.PathEvidence(
                    hasSymlinkComponent: false, hasPackageComponent: flags.isPackage, isDatalessPlaceholder: false
                )
            )

            if let expectedID = descriptor.fileIdentity, expectedID != openIdentity {
                return .changedDuringRead
            }
            if let expectedSize = descriptor.size, expectedSize != Int64(openStat.st_size) {
                return .changedDuringRead
            }
            if Int64(openStat.st_size) > Int64(maxBytes) {
                return .exceedsLimit(verifiedDescriptor: verifiedDescriptor)
            }
            if verifiedPath.lowercased().hasSuffix(".pdf") {
                return .exceedsLimit(verifiedDescriptor: verifiedDescriptor)
            }

            var buffer = [UInt8](repeating: 0, count: 32_768)
            var data = Data()
            data.reserveCapacity(min(maxBytes, Int(openStat.st_size)))

            while true {
                if Task.isCancelled { return .unavailableOrRejected(verifiedDescriptor) }
                let readCount = buffer.withUnsafeMutableBytes { ptr -> ssize_t in
                    guard let base = ptr.baseAddress else { return -1 }
                    return Darwin.read(fileFD, base, ptr.count)
                }
                if readCount < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    return (code == ENXIO || code == ENODEV) ? .unmounted : .ioError(code)
                }
                if readCount == 0 { break }
                data.append(contentsOf: buffer[0..<readCount])
                if data.count > maxBytes {
                    return .exceedsLimit(verifiedDescriptor: verifiedDescriptor)
                }
            }

            beforeFinalStat()
            var afterStat = stat()
            guard fstat(fileFD, &afterStat) == 0 else {
                let code = errno
                return (code == ENXIO || code == ENODEV) ? .unmounted : .ioError(code)
            }
            if afterStat.st_ino != openStat.st_ino
                || afterStat.st_size != openStat.st_size
                || afterStat.st_mtimespec.tv_sec != openStat.st_mtimespec.tv_sec
                || afterStat.st_mtimespec.tv_nsec != openStat.st_mtimespec.tv_nsec {
                return .changedDuringRead
            }

            // A descriptor survives rename; check the path again from the approved root.
            guard Int64(data.count) == Int64(openStat.st_size),
                  canonicalFDPath(fileFD)?.precomposedStringWithCanonicalMapping
                    == expectedPath.precomposedStringWithCanonicalMapping,
                  let current = statDescriptor(
                    matching: verifiedDescriptor, root: root, pinnedRoot: pinnedRoot,
                    policyRevision: descriptor.policyRevision
                  ), current == verifiedDescriptor else { return .changedDuringRead }
            return .content(data, verifiedDescriptor: verifiedDescriptor)
        }
    }

    private enum RootOpenResult {
        case opened(Int32, stat)
        case failed(DictationSourceScanner.EnumerationOutcome)
    }

    private static func openVerifiedRoot(_ root: Policy.ApprovedRoot) -> RootOpenResult {
        let fd = Darwin.open(root.rawPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            let code = errno
            if code == ELOOP || code == ENOTDIR { return .failed(.nonCanonical) }
            if code == ENOENT || code == EACCES || code == EPERM { return .failed(.unavailable) }
            if code == ENXIO || code == ENODEV { return .failed(.unmounted) }
            return .failed(.ioError(code))
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let code = errno
            Darwin.close(fd)
            return .failed((code == ENXIO || code == ENODEV) ? .unmounted : .ioError(code))
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR, (st.st_flags & datalessFlag) == 0 else {
            Darwin.close(fd)
            return .failed(.nonCanonical)
        }
        guard let actual = canonicalFDPath(fd),
              actual.precomposedStringWithCanonicalMapping == root.resolvedPath.precomposedStringWithCanonicalMapping else {
            Darwin.close(fd)
            return .failed(.nonCanonical)
        }
        return .opened(fd, st)
    }

    private enum ListingResult {
        case entry(DirectoryEntry)
        case finished
        case failed(DictationSourceScanner.EnumerationOutcome)
    }

    // Owned by one traversal. A second root pass handles hints without collecting a directory.
    private final class DirectoryCursor {
        let stream: UnsafeMutablePointer<DIR>
        let fd: Int32
        let components: [String]
        let hints: Set<String>
        var hintedPass: Bool

        init?(fd: Int32, components: [String], hints: Set<String> = []) {
            guard fd >= 0 else { return nil }
            guard let stream = fdopendir(fd) else {
                Darwin.close(fd)
                return nil
            }
            self.stream = stream
            self.fd = fd
            self.components = components
            self.hints = hints
            hintedPass = !hints.isEmpty
        }

        deinit { closedir(stream) }
    }

    private static func nextEntry(
        _ cursor: DirectoryCursor, rootDevice: dev_t, onEntry: @Sendable () -> Void
    ) -> ListingResult {
        let dirFD = cursor.fd
        while true {
            if Task.isCancelled { return .failed(.cancelled) }
            errno = 0
            guard let entry = readdir(cursor.stream) else {
                let code = errno
                if code != 0 {
                    return .failed((code == ENXIO || code == ENODEV) ? .unmounted : .ioError(code))
                }
                guard cursor.hintedPass else { return .finished }
                cursor.hintedPass = false
                rewinddir(cursor.stream)
                continue
            }
            var ent = entry.pointee
            let maxNameBytes = MemoryLayout.size(ofValue: ent.d_name)
            let name = withUnsafePointer(to: &ent.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: maxNameBytes) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            onEntry()
            if cursor.hints.contains(name) != cursor.hintedPass { continue }
            var st = stat()
            if fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                let code = errno
                if code == ENXIO || code == ENODEV { return .failed(.unmounted) }
                return .failed(.ioError(code))
            }
            if st.st_dev != rootDevice {
                // Skip foreign mount points instead of crossing volumes during workspace scan.
                let crossVolume = DirectoryEntry(
                    name: name, statInfo: st, isSymlinkOrAlias: false, isPackage: false,
                    isDirectory: false, isRegularFile: false, isReadable: false, isDataless: false
                )
                return .entry(crossVolume)
            }
            let fmt = st.st_mode & S_IFMT
            let isSym = fmt == S_IFLNK
            let isDir = fmt == S_IFDIR
            let isReg = fmt == S_IFREG
            let isDataless = (st.st_flags & datalessFlag) != 0
            let readable = !isSym && faccessat(dirFD, name, R_OK, AT_EACCESS) == 0
            if !isSym && !readable && errno != EACCES && errno != EPERM { return .failed(.ioError(errno)) }
            let flags = isSym ? (isAlias: true, isPackage: false) : inspectAliasAndPackage(dirFD: dirFD, name: name)
            return .entry(DirectoryEntry(
                name: name,
                statInfo: st,
                isSymlinkOrAlias: isSym || flags.isAlias,
                isPackage: flags.isPackage,
                isDirectory: isDir,
                isRegularFile: isReg,
                isReadable: readable,
                isDataless: isDataless
            ))
        }
    }

    private static func openDirectoryChain(
        from rootFD: Int32,
        rootResolvedPath: String,
        rootDevice: dev_t,
        components: [String]
    ) -> Int32? {
        var currentFD = Darwin.dup(rootFD)
        guard currentFD >= 0 else { return nil }
        for component in components {
            let nextFD = openat(currentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            Darwin.close(currentFD)
            guard nextFD >= 0 else { return nil }
            var st = stat()
            guard fstat(nextFD, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR,
                  st.st_dev == rootDevice,
                  (st.st_flags & datalessFlag) == 0 else {
                Darwin.close(nextFD)
                return nil
            }
            currentFD = nextFD
        }
        let prefix = rootResolvedPath == "/" ? "/" : rootResolvedPath + "/"
        guard let actualPath = canonicalFDPath(currentFD), actualPath.hasPrefix(prefix) else {
            Darwin.close(currentFD)
            return nil
        }
        return currentFD
    }

    private static func inspectAliasAndPackage(dirFD: Int32, name: String) -> (isAlias: Bool, isPackage: Bool) {
        guard let parentPath = canonicalFDPath(dirFD) else { return (false, false) }
        let childURL = URL(filePath: parentPath, directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .notDirectory)
        let values = try? childURL.resourceValues(forKeys: [.isAliasFileKey, .isPackageKey])
        return (values?.isAliasFile ?? false, values?.isPackage ?? false)
    }

    private static func canonicalFDPath(_ fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        let raw = buffer.withUnsafeBufferPointer { ptr -> String in
            guard let base = ptr.baseAddress else { return "" }
            return String(cString: base)
        }
        return raw.isEmpty ? nil : raw
    }

    private static func dateFromTimespec(_ ts: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1_000_000_000.0)
    }
}
