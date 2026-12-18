import Foundation

@main
@MainActor
struct ExtensionCommandMetadataTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            failures += 1
            print("FAIL: \(message)")
        } else {
            print("PASS  \(message)")
        }
    }

    /// Scratch state of its own, never the machine's extension files.
    static func makeFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-metadata-test-\(UUID().uuidString).json")
    }

    // MARK: - Cases

    /// Writes round-trip through a second store over the same file.
    static func writesRoundTrip() {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let first = ExtensionCommandMetadataStore(fileURL: file)
        first.setSubtitle("Tick 1", extension: "ticklab", command: "tick")
        first.setBackgroundEnabled(true, extension: "ticklab", command: "tick")
        first.flush()

        let second = ExtensionCommandMetadataStore(fileURL: file)
        let metadata = second.metadata(extension: "ticklab", command: "tick")
        expect(metadata.subtitle == "Tick 1", "the subtitle round-trips")
        expect(metadata.backgroundEnabled, "the flag round-trips")
        expect(
            second.metadata(extension: "ticklab", command: "other") == ExtensionCommandMetadata(),
            "an unwritten command reads as defaults")
    }

    /// A failure counts up so the policy can back off; a success retires the error with the count.
    static func resultsTrackTheFailureRun() {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ExtensionCommandMetadataStore(fileURL: file)
        let now = Date()
        store.recordBackgroundResult(
            extension: "ticklab", command: "tick", success: false, error: "Boom.", now: now)
        store.recordBackgroundResult(
            extension: "ticklab", command: "tick", success: false, error: "Boom.", now: now)
        var metadata = store.metadata(extension: "ticklab", command: "tick")
        expect(metadata.consecutiveFailures == 2, "consecutive failures accumulate")
        expect(metadata.lastError == "Boom.", "the last error is kept")

        store.recordBackgroundResult(
            extension: "ticklab", command: "tick", success: true, error: nil, now: now)
        metadata = store.metadata(extension: "ticklab", command: "tick")
        expect(metadata.consecutiveFailures == 0, "a success resets the count")
        expect(metadata.lastError == nil, "a success clears the error")
        expect(metadata.lastRun == now, "the run is stamped")
    }

    /// Disabling retires the warning, so it cannot outlive the schedule that caused it.
    static func clearingTheErrorRetiresTheBackoff() {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ExtensionCommandMetadataStore(fileURL: file)
        store.recordBackgroundResult(
            extension: "ticklab", command: "tick", success: false, error: "Boom.", now: Date())
        store.clearBackgroundError(extension: "ticklab", command: "tick")
        let metadata = store.metadata(extension: "ticklab", command: "tick")
        expect(metadata.lastError == nil, "the error is gone")
        expect(metadata.consecutiveFailures == 0, "the backoff is gone with it")
    }

    /// Uninstalling takes the extension's records with it, and only its own.
    static func removeAllDropsOneExtension() {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ExtensionCommandMetadataStore(fileURL: file)
        store.activateBackgroundRefresh(extension: "ticklab", command: "tick", now: Date())
        store.activateBackgroundRefresh(extension: "coffee", command: "status", now: Date())
        store.removeAll(extension: "ticklab")
        store.flush()

        let reloaded = ExtensionCommandMetadataStore(fileURL: file)
        expect(
            !reloaded.metadata(extension: "ticklab", command: "tick").backgroundEnabled,
            "the uninstalled extension's record is gone")
        expect(
            reloaded.metadata(extension: "coffee", command: "status").backgroundEnabled,
            "the other extension keeps its own")
    }

    /// Garbage stays a fresh store rather than a crash; the next flush heals the file.
    static func garbageStaysSafe() {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try? "not json at all".write(to: file, atomically: true, encoding: .utf8)

        let store = ExtensionCommandMetadataStore(fileURL: file)
        expect(
            store.metadata(extension: "broken", command: "x") == ExtensionCommandMetadata(),
            "a corrupt file reads as defaults")
    }

    static func grantPolicyEnforcesProvenanceAndCapabilities() {
        let storeSource = ExtensionSourceIdentity.store(handle: "alice", listingID: "coffee")
        let base = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: storeSource,
            commandID: "status",
            unattendedMode: .background,
            capabilityRevision: ExtensionCapabilityRevision(modeRaw: "no-view", intervalSeconds: 60))
        expect(
            ExtensionGrantPolicy.canReuseApproval(stored: base, incoming: base),
            "store-to-store matching capability reuses approval")

        let toLocal = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: .localUnverified,
            commandID: "status",
            unattendedMode: .background,
            capabilityRevision: base.capabilityRevision)
        expect(
            !ExtensionGrantPolicy.canReuseApproval(stored: base, incoming: toLocal),
            "store-to-local provenance change invalidates approval")

        let changedHandle = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: .store(handle: "mallory", listingID: "coffee"),
            commandID: "status",
            unattendedMode: .background,
            capabilityRevision: base.capabilityRevision)
        expect(
            !ExtensionGrantPolicy.canReuseApproval(stored: base, incoming: changedHandle),
            "store handle change invalidates approval")

        let changedInterval = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: storeSource,
            commandID: "status",
            unattendedMode: .background,
            capabilityRevision: ExtensionCapabilityRevision(modeRaw: "no-view", intervalSeconds: 120))
        expect(
            !ExtensionGrantPolicy.canReuseApproval(stored: base, incoming: changedInterval),
            "interval change invalidates approval")

        let changedMode = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: storeSource,
            commandID: "status",
            unattendedMode: .menuBar,
            capabilityRevision: ExtensionCapabilityRevision(modeRaw: "menu-bar", intervalSeconds: 60))
        expect(
            !ExtensionGrantPolicy.canReuseApproval(stored: base, incoming: changedMode),
            "mode change invalidates approval")

        let unverifiedIncoming = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: .unverified,
            commandID: "status",
            unattendedMode: .background,
            capabilityRevision: base.capabilityRevision)
        expect(
            !ExtensionGrantPolicy.canReuseApproval(stored: unverifiedIncoming, incoming: unverifiedIncoming),
            "unverified provenance never reuses approval")
    }

    static func legacyPersistenceFailsClosedOnReopen() {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let legacyJSON = #"{"ticklab":{"tick":{"backgroundEnabled":true,"backgroundAsked":true,"menuBarEnabled":true}}}"#
        try? Data(legacyJSON.utf8).write(to: file)

        let reopened = ExtensionCommandMetadataStore(fileURL: file)
        let entry = reopened.metadata(extension: "ticklab", command: "tick")
        expect(!entry.backgroundEnabled, "legacy background grant without key fails closed")
        expect(!entry.menuBarEnabled, "legacy menu-bar grant without key fails closed")
        expect(!entry.backgroundAsked, "legacy fail-closed resets consent question")
        expect(entry.provenanceNeedsReapproval, "legacy fail-closed marks reapproval needed")

        let unverifiedJSON = #"""
            {
              "ticklab": {
                "tick": {
                  "backgroundEnabled": true,
                  "backgroundGrantKey": {
                    "ownerID": "ticklab",
                    "sourceIdentity": { "unverified": {} },
                    "commandID": "tick",
                    "unattendedMode": "background",
                    "capabilityRevision": { "modeRaw": "no-view" }
                  }
                }
              }
            }
            """#
        try? Data(unverifiedJSON.utf8).write(to: file)
        let reopenedUnverified = ExtensionCommandMetadataStore(fileURL: file)
        let badEntry = reopenedUnverified.metadata(extension: "ticklab", command: "tick")
        expect(
            !badEntry.backgroundEnabled && badEntry.backgroundGrantKey == nil
                && badEntry.provenanceNeedsReapproval,
            "persisted grant key with unverified source fails closed")
    }

    static func ownerNamespaceAndDeclineSurviveRestart() {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let first = ExtensionCommandMetadataStore(fileURL: file)
        let storeSource = ExtensionSourceIdentity.store(handle: "alice", listingID: "cmd")
        let keyA = ExtensionGrantKey(
            ownerID: "@alice/cmd",
            sourceIdentity: storeSource,
            commandID: "run",
            unattendedMode: .background,
            capabilityRevision: ExtensionCapabilityRevision(modeRaw: "no-view", intervalSeconds: 60))
        first.activateBackgroundRefresh(
            extension: "@alice/cmd", command: "run", now: Date(), grantKey: keyA)
        first.markBackgroundAsked(extension: "alice-cmd", command: "run", sourceIdentity: .localUnverified)
        first.flush()

        let reloaded = ExtensionCommandMetadataStore(fileURL: file)
        let entryA = reloaded.metadata(extension: "@alice/cmd", command: "run")
        let entryB = reloaded.metadata(extension: "alice-cmd", command: "run")
        expect(entryA.backgroundEnabled && entryA.backgroundGrantKey == keyA, "owner @alice/cmd keeps grant")
        expect(!entryB.backgroundEnabled && entryB.backgroundAsked, "owner alice-cmd keeps decline state")
        expect(entryB.sourceIdentity == .localUnverified, "owner alice-cmd preserves its own provenance")
    }

    static func reconcileProvenanceRevokesOnChange() {
        let file = makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ExtensionCommandMetadataStore(fileURL: file)
        let storeSource = ExtensionSourceIdentity.store(handle: "alice", listingID: "coffee")
        let bgKey = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: storeSource,
            commandID: "status",
            unattendedMode: .background,
            capabilityRevision: ExtensionCapabilityRevision(modeRaw: "no-view", intervalSeconds: 60))
        let mbKey = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: storeSource,
            commandID: "status",
            unattendedMode: .menuBar,
            capabilityRevision: ExtensionCapabilityRevision(modeRaw: "menu-bar", intervalSeconds: 60))

        store.setBackgroundEnabled(true, extension: "coffee", command: "status", grantKey: bgKey)
        store.setMenuBarEnabled(true, extension: "coffee", command: "status", grantKey: mbKey)
        store.reconcileProvenance(
            extension: "coffee",
            sourceIdentity: storeSource,
            commandKeys: ["status": (background: bgKey, menuBar: mbKey)])
        expect(
            store.metadata(extension: "coffee", command: "status").backgroundEnabled
                && store.metadata(extension: "coffee", command: "status").menuBarEnabled,
            "matching provenance preserves both grants")

        let expandedBg = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: storeSource,
            commandID: "status",
            unattendedMode: .background,
            capabilityRevision: ExtensionCapabilityRevision(modeRaw: "no-view", intervalSeconds: 120))
        store.reconcileProvenance(
            extension: "coffee",
            sourceIdentity: storeSource,
            commandKeys: ["status": (background: expandedBg, menuBar: mbKey)])
        let afterInterval = store.metadata(extension: "coffee", command: "status")
        expect(!afterInterval.backgroundEnabled && afterInterval.backgroundGrantKey == nil,
               "interval expansion revokes background grant")
        expect(afterInterval.provenanceNeedsReapproval && afterInterval.menuBarEnabled,
               "menu-bar grant stays intact when only background capability changed")

        let githubSource = ExtensionSourceIdentity.github(
            owner: "alice", repository: "coffee", path: "", ref: "main")
        let githubBg = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: githubSource,
            commandID: "status",
            unattendedMode: .background,
            capabilityRevision: expandedBg.capabilityRevision)
        let githubMb = ExtensionGrantKey(
            ownerID: "coffee",
            sourceIdentity: githubSource,
            commandID: "status",
            unattendedMode: .menuBar,
            capabilityRevision: mbKey.capabilityRevision)
        store.reconcileProvenance(
            extension: "coffee",
            sourceIdentity: githubSource,
            commandKeys: ["status": (background: githubBg, menuBar: githubMb)],
            resetConsentOnSourceChange: true)
        let afterSourceChange = store.metadata(extension: "coffee", command: "status")
        expect(!afterSourceChange.menuBarEnabled && !afterSourceChange.backgroundAsked,
               "source change revokes unattended grants and resets consent question")
        expect(afterSourceChange.sourceIdentity == githubSource, "provenance updates to new source")
    }

    static func main() {
        writesRoundTrip()
        resultsTrackTheFailureRun()
        clearingTheErrorRetiresTheBackoff()
        removeAllDropsOneExtension()
        garbageStaysSafe()
        grantPolicyEnforcesProvenanceAndCapabilities()
        legacyPersistenceFailsClosedOnReopen()
        ownerNamespaceAndDeclineSurviveRestart()
        reconcileProvenanceRevokesOnChange()

        print(failures == 0 ? "Extension command metadata tests passed" : "\(failures) tests failed")
        exit(failures == 0 ? 0 : 1)
    }
}
