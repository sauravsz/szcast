import Foundation

/// Every command's row metadata in one small file, deliberately not in `extension-data`: drawing a
/// launcher row must never fault in an extension's whole `LocalStorage` and `Cache`.
@MainActor
@Observable
final class ExtensionCommandMetadataStore {
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    private var records: [String: [String: ExtensionCommandMetadata]]
    private var canWrite = true

    init(fileURL: URL) {
        self.fileURL = fileURL
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            records = [:]
            return
        }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(
                [String: [String: ExtensionCommandMetadata]].self, from: data)
        else {
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("\(fileURL.lastPathComponent).corrupt-\(Int(Date().timeIntervalSince1970))")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try? FileManager.default.copyItem(at: fileURL, to: backup)
            }
            canWrite = false
            records = [:]
            return
        }
        records = decoded
    }

    func metadata(extension name: String, command: String) -> ExtensionCommandMetadata {
        records[name]?[command] ?? ExtensionCommandMetadata()
    }

    func setSubtitle(_ subtitle: String?, extension name: String, command: String) {
        mutate(name, command) { $0.subtitle = subtitle }
    }

    func setBackgroundEnabled(
        _ enabled: Bool,
        extension name: String,
        command: String,
        grantKey: ExtensionGrantKey? = nil
    ) {
        mutate(name, command) {
            $0.backgroundEnabled = enabled
            // An explicit choice in Settings answers the question too.
            $0.backgroundAsked = true
            if enabled {
                let effectiveKey =
                    grantKey
                    ?? ExtensionGrantKey(
                        ownerID: name,
                        sourceIdentity: $0.sourceIdentity ?? .localUnverified,
                        commandID: command,
                        unattendedMode: .background,
                        capabilityRevision: ExtensionCapabilityRevision(
                            modeRaw: "no-view", intervalSeconds: nil)
                    )
                $0.sourceIdentity = effectiveKey.sourceIdentity
                $0.backgroundGrantKey = effectiveKey
                $0.provenanceNeedsReapproval = false
            } else {
                $0.backgroundGrantKey = nil
            }
        }
    }

    /// Records that the user has answered, so a decline is not asked again every run.
    func markBackgroundAsked(
        extension name: String,
        command: String,
        sourceIdentity: ExtensionSourceIdentity? = nil
    ) {
        mutate(name, command) {
            $0.backgroundAsked = true
            if let sourceIdentity { $0.sourceIdentity = sourceIdentity }
        }
    }

    func menuBarCommands() -> [(extension: String, command: String)] {
        records.flatMap { name, commands in
            commands.filter(\.value.menuBarEnabled).keys.map { (extension: name, command: $0) }
        }
    }

    /// Switching the item off drops its render too: a stale one would come back at next launch.
    func setMenuBarEnabled(
        _ enabled: Bool,
        extension name: String,
        command: String,
        grantKey: ExtensionGrantKey? = nil
    ) {
        mutate(name, command) {
            $0.menuBarEnabled = enabled
            if enabled {
                let effectiveKey =
                    grantKey
                    ?? ExtensionGrantKey(
                        ownerID: name,
                        sourceIdentity: $0.sourceIdentity ?? .localUnverified,
                        commandID: command,
                        unattendedMode: .menuBar,
                        capabilityRevision: ExtensionCapabilityRevision(
                            modeRaw: "menu-bar", intervalSeconds: nil)
                    )
                $0.sourceIdentity = effectiveKey.sourceIdentity
                $0.menuBarGrantKey = effectiveKey
                $0.provenanceNeedsReapproval = false
            } else {
                $0.menuBarSnapshot = nil
                $0.menuBarGrantKey = nil
            }
        }
    }

    func setMenuBarSnapshot(
        _ snapshot: ExtensionMenuBarSnapshot?, extension name: String, command: String
    ) {
        mutate(name, command) { $0.menuBarSnapshot = snapshot }
    }

    /// A menu-bar run is its own refresh, so the next one is measured from the launch.
    func recordMenuBarRun(
        extension name: String,
        command: String,
        now: Date,
        grantKey: ExtensionGrantKey? = nil
    ) {
        mutate(name, command) {
            $0.menuBarEnabled = true
            $0.lastRun = now
            let effectiveKey =
                grantKey
                ?? ExtensionGrantKey(
                    ownerID: name,
                    sourceIdentity: $0.sourceIdentity ?? .localUnverified,
                    commandID: command,
                    unattendedMode: .menuBar,
                    capabilityRevision: ExtensionCapabilityRevision(
                        modeRaw: "menu-bar", intervalSeconds: nil)
                )
            $0.sourceIdentity = effectiveKey.sourceIdentity
            $0.menuBarGrantKey = effectiveKey
            $0.provenanceNeedsReapproval = false
        }
    }

    /// Disabling retires the last error with the schedule; a stale warning would outlive its cause.
    func clearBackgroundError(extension name: String, command: String) {
        mutate(name, command) {
            $0.lastError = nil
            $0.consecutiveFailures = 0
        }
    }

    /// A manual run counts as a refresh, so the scheduler doesn't re-fire right behind it.
    func activateBackgroundRefresh(
        extension name: String,
        command: String,
        now: Date,
        grantKey: ExtensionGrantKey? = nil
    ) {
        mutate(name, command) {
            $0.backgroundEnabled = true
            $0.backgroundAsked = true
            $0.lastRun = now
            let effectiveKey =
                grantKey
                ?? ExtensionGrantKey(
                    ownerID: name,
                    sourceIdentity: $0.sourceIdentity ?? .localUnverified,
                    commandID: command,
                    unattendedMode: .background,
                    capabilityRevision: ExtensionCapabilityRevision(
                        modeRaw: "no-view", intervalSeconds: nil)
                )
            $0.sourceIdentity = effectiveKey.sourceIdentity
            $0.backgroundGrantKey = effectiveKey
            $0.provenanceNeedsReapproval = false
        }
    }

    /// Reconciles stored grants against authoritative incoming provenance and capabilities; mismatches revoke.
    func reconcileProvenance(
        extension name: String,
        sourceIdentity: ExtensionSourceIdentity,
        commandKeys: [String: (background: ExtensionGrantKey?, menuBar: ExtensionGrantKey?)],
        resetConsentOnSourceChange: Bool = true
    ) {
        guard var commands = records[name] else { return }
        var changed = false
        for (commandName, var entry) in commands {
            let incoming = commandKeys[commandName]
            let priorSource = entry.sourceIdentity
            let sourceChanged = priorSource != nil && priorSource != sourceIdentity

            if entry.backgroundEnabled {
                let valid =
                    incoming?.background.map {
                        ExtensionGrantPolicy.canReuseApproval(
                            stored: entry.backgroundGrantKey, incoming: $0)
                    } ?? false
                if !valid {
                    entry.backgroundEnabled = false
                    entry.backgroundGrantKey = nil
                    entry.lastError = nil
                    entry.consecutiveFailures = 0
                    entry.provenanceNeedsReapproval = true
                    if resetConsentOnSourceChange && sourceChanged {
                        entry.backgroundAsked = false
                    }
                    changed = true
                }
            } else if sourceChanged && resetConsentOnSourceChange && entry.backgroundAsked {
                entry.backgroundAsked = false
                changed = true
            }

            if entry.menuBarEnabled {
                let valid =
                    incoming?.menuBar.map {
                        ExtensionGrantPolicy.canReuseApproval(
                            stored: entry.menuBarGrantKey, incoming: $0)
                    } ?? false
                if !valid {
                    entry.menuBarEnabled = false
                    entry.menuBarGrantKey = nil
                    entry.menuBarSnapshot = nil
                    entry.provenanceNeedsReapproval = true
                    changed = true
                }
            }

            if entry.sourceIdentity != sourceIdentity {
                entry.sourceIdentity = sourceIdentity
                changed = true
            }
            commands[commandName] = entry
        }
        guard changed else { return }
        records[name] = commands
        flush()
    }

    func recordBackgroundResult(
        extension name: String, command: String, success: Bool, error: String?, now: Date
    ) {
        mutate(name, command) {
            $0.lastRun = now
            $0.lastError = success ? nil : error
            $0.consecutiveFailures = success ? 0 : $0.consecutiveFailures + 1
        }
    }

    func removeAll(extension name: String) {
        guard records.removeValue(forKey: name) != nil else { return }
        scheduleFlush()
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard canWrite, isDirty, let data = try? JSONEncoder().encode(records) else { return }
        isDirty = false
        try? data.write(to: fileURL, options: .atomic)
    }

    private func mutate(
        _ name: String, _ command: String, _ body: (inout ExtensionCommandMetadata) -> Void
    ) {
        var record = records[name]?[command] ?? ExtensionCommandMetadata()
        body(&record)
        // A menu redraws its rows on every commit; an unchanged one must not cost a write.
        guard records[name]?[command] != record else { return }
        records[name, default: [:]][command] = record
        scheduleFlush()
    }

    /// Ticks write on a timer, so the file is coalesced the way `ExtensionStorage` coalesces its own.
    private func scheduleFlush() {
        isDirty = true
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.flush()
        }
    }
}
