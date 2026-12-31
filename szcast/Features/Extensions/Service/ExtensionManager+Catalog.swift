import Foundation

extension ExtensionManager {
    // MARK: - Installed set

    func refresh() async {
        guard isEnabled else { return }
        let scanner = catalogScanner
        let found = await Task.detached(priority: .utility) { scanner() }.value
        guard isEnabled else { return }
        for owner in found {
            reconcileProvenance(for: owner, sourceIdentity: sourceIdentity(for: owner))
        }
        if found != installed {
            installed = found
            publishLauncherEntries()
            restartBackgroundLoop()
        }
        menuBars?.synchronize(found)
        prewarmRuntimeIfNeeded()
    }

    func extensionNamed(_ name: String) -> InstalledExtension? {
        installed.first { $0.manifest.name == name }
    }

    /// Built from the installed set, not `AppIndex`: a shortcut can fire before a row ever exists.
    func launcherEntry(forEntryID entryID: String) -> AppEntry? {
        guard let reference = ExtensionCommandRef(entryID: entryID),
            let owner = extensionNamed(reference.extensionName),
            let command = owner.command(named: reference.commandName)
        else { return nil }
        return entry(for: command, in: owner)
    }

    func publishLauncherEntries() {
        guard isEnabled, showsInLauncher else {
            appIndex?.setExtensionCommands([])
            return
        }
        let entries =
            installed
            .flatMap { owner in owner.manifest.commands.map { entry(for: $0, in: owner) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        appIndex?.setExtensionCommands(entries)
    }

    /// One command as a row; a chosen appearance replaces the shipped icon for all of them.
    func entry(for command: ExtensionCommand, in owner: InstalledExtension) -> AppEntry {
        let appearance = appearances.appearance(for: owner.manifest.name)
        let reference = ExtensionCommandRef(
            extensionName: owner.manifest.name, commandName: command.name)
        let metadata = commandMetadata.metadata(
            extension: owner.manifest.name, command: command.name)
        // A dropped `interval` retires the dot with it, however stale the stored flag is.
        let schedulable = ExtensionRefreshPolicy.isSchedulable(
            mode: command.mode, interval: command.interval)
        return AppEntry(
            id: reference.entryID,
            name: command.title,
            url: owner.directory,
            bundleID: nil,
            kind: .extensionCommand,
            subtitle: ExtensionRefreshPolicy.displaySubtitle(
                manifest: command.subtitle, override: metadata.subtitle, ownerTitle: owner.title),
            backgroundRefresh: ExtensionRefreshPolicy.indicator(
                schedulable: schedulable, backgroundEnabled: metadata.backgroundEnabled,
                lastError: metadata.lastError),
            keywords: command.keywords,
            iconOverride: icon(for: command, in: owner, appearance: appearance),
            ownerName: owner.title, installedAt: owner.installedAt,
            acceptsArguments: !command.arguments.isEmpty)
    }

    /// Persist and re-publish, so rows change under the user rather than on the next scan.
    func setAppearance(_ appearance: ExtensionAppearance?, for extensionName: String) {
        appearances.set(appearance, for: extensionName)
        publishLauncherEntries()
    }

    private func icon(
        for command: ExtensionCommand, in owner: InstalledExtension,
        appearance: ExtensionAppearance?
    ) -> EntryIcon {
        if let appearance {
            return .tintedSymbol(name: appearance.symbol, tint: appearance.tint.symbolTint)
        }
        guard let path = commandIconPath(command, in: owner) ?? owner.iconPath else {
            return .symbol("puzzlepiece.extension")
        }
        return .artwork(path: path, extent: ExtensionIconCache.extent)
    }

    private func commandIconPath(_ command: ExtensionCommand, in owner: InstalledExtension) -> String? {
        guard let icon = command.icon else { return nil }
        let candidate = owner.directory.appendingPathComponent("assets").appendingPathComponent(icon)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate.path : nil
    }

    // MARK: - Install / uninstall

    func install(from source: URL) async throws {
        try requireUnreviewedSourceAllowed()
        if let candidate = try? ExtensionManifest.load(directory: source) {
            await stopActiveWork(forExtensionNamed: candidate.name)
        }
        let installedExtension = try ExtensionCatalog.install(from: source)
        ExtensionBundleCache.shared.clear()
        storeVersions.record(nil, for: installedExtension.manifest.name, sourceKind: .localUnverified)
        updates[installedExtension.manifest.name] = nil
        reconcileProvenance(for: installedExtension, sourceIdentity: .localUnverified)
        await refresh()
    }

    /// Store-only is the default: any other source needs the user to have turned it on.
    private func requireUnreviewedSourceAllowed() throws {
        guard ExtensionInstallPolicy.allowsUnreviewedSources() else {
            throw ExtensionInstallPolicyError.storeOnly
        }
    }

    /// Scanned off-main: it reads a manifest per directory, and a full Raycast install is dozens.
    func raycastImportCandidates() async -> [RaycastImportCandidate] {
        let candidates = await Task.detached(priority: .userInitiated) {
            ExtensionCatalog.importableFromRaycast()
        }.value
        let have = Set(installed.map(\.manifest.name))
        return candidates.map {
            RaycastImportCandidate(installed: $0, isInstalled: have.contains($0.manifest.name))
        }
    }

    func install(
        _ listing: ExtensionListing,
        onProgress: @Sendable @escaping (ExtensionInstaller.Progress) -> Void
    ) async throws {
        try await installFromStore(listing, onProgress: onProgress)
        await refresh()
    }

    /// Progress is reported per step: building from source can take minutes.
    @discardableResult
    func install(
        _ source: ExtensionGitHubSource, packageManager: ExtensionPackageManager,
        additionalSearchPaths: [String],
        onProgress: @Sendable @escaping (ExtensionInstaller.Progress) -> Void
    ) async throws -> InstalledExtension {
        try requireUnreviewedSourceAllowed()
        let installer = ExtensionInstaller(
            packageManager: packageManager, additionalSearchPaths: additionalSearchPaths)
        let installed = try await installer.install(source, onProgress: onProgress)
        ExtensionBundleCache.shared.clear()
        let identity = ExtensionSourceIdentity.github(
            owner: source.owner, repository: source.repository, path: source.path, ref: source.ref)
        storeVersions.record(
            nil, for: installed.manifest.name, sourceKind: .github,
            sourceHandle: "\(source.owner)/\(source.repository)",
            githubPath: source.path, githubRef: source.ref)
        updates[installed.manifest.name] = nil
        reconcileProvenance(for: installed, sourceIdentity: identity)
        await refresh()
        return installed
    }

    /// Refreshes once at the end, and returns what failed so the pane can name it.
    @discardableResult
    func importAllFromRaycast(
        _ candidates: [InstalledExtension], onProgress: (Int) -> Void = { _ in }
    ) async -> [String] {
        // Whatever sits in Raycast's folder is not necessarily from its store: dev builds and
        // GitHub installs land there too, so it takes the unreviewed path.
        guard ExtensionInstallPolicy.allowsUnreviewedSources() else {
            return candidates.map(\.title)
        }
        var failed: [String] = []
        for (index, candidate) in candidates.enumerated() {
            do {
                await stopActiveWork(forExtensionNamed: candidate.manifest.name)
                let imported = try ExtensionCatalog.install(from: candidate.directory)
                ExtensionBundleCache.shared.clear()
                storeVersions.record(
                    nil, for: imported.manifest.name, sourceKind: .raycastImport)
                updates[imported.manifest.name] = nil
                reconcileProvenance(for: imported, sourceIdentity: .localUnverified)
            } catch {
                failed.append(candidate.title)
            }
            onProgress(index + 1)
        }
        await refresh()
        return failed
    }

    // MARK: - Updates

    /// Asked when Settings opens; a lookup that fails is skipped rather than reported.
    func checkForUpdates() async {
        guard isEnabled else { return }
        let tracked = storeVersions.tracked
        let lookups = installed.map(\.manifest).filter { tracked.contains($0.name) }
        let client = ExtensionStoreClient()
        let latest = await withTaskGroup(of: ExtensionListing?.self) { group in
            for manifest in lookups {
                let handle =
                    storeVersions.provenance(for: manifest.name)?.sourceHandle
                    ?? manifest.storeHandle
                let name = manifest.name
                group.addTask { try? await client.lookup(handle: handle, name: name) }
            }
            var found: [ExtensionListing] = []
            for await listing in group {
                if let listing { found.append(listing) }
            }
            return found
        }
        guard isEnabled, !Task.isCancelled else { return }
        updates = Dictionary(
            storeVersions.reconcile(with: latest).map { ($0.name, $0) }, uniquingKeysWith: { $1 })
    }

    /// One at a time, like an import; returns the titles that failed so the pane can name them.
    func update(_ names: [String]) async -> [String] {
        guard isEnabled else { return [] }
        updating.formUnion(names)
        var failed: [String] = []
        for name in names {
            defer { updating.remove(name) }
            guard isEnabled, let listing = updates[name] else { continue }
            do {
                try await installFromStore(listing, onProgress: { _ in })
            } catch {
                failed.append(listing.title)
            }
        }
        await refresh()
        return failed
    }

    /// Replaces only the extension's directory after staging and stops active sessions first.
    private func installFromStore(
        _ listing: ExtensionListing,
        onProgress: @Sendable @escaping (ExtensionInstaller.Progress) -> Void
    ) async throws {
        // The URL comes back from a remote response; store-only means it must name the store.
        guard ExtensionInstallPolicy.isTrustedDownloadURL(listing.downloadURL) else {
            throw ExtensionInstallPolicyError.untrustedDownloadHost(listing.downloadURL.host ?? "")
        }
        await stopActiveWork(forExtensionNamed: listing.name)
        let installed = try await ExtensionInstaller().install(listing, onProgress: onProgress)
        ExtensionBundleCache.shared.clear()
        let handle = installed.manifest.storeHandle
        let identity = ExtensionSourceIdentity.store(handle: handle, listingID: listing.id)
        storeVersions.record(
            listing.commitSHA, for: installed.manifest.name, sourceKind: .store,
            sourceHandle: handle, listingID: listing.id)
        updates[installed.manifest.name] = nil
        reconcileProvenance(for: installed, sourceIdentity: identity)
    }

    /// A folder or GitHub install is the user's own copy, so the store has nothing to offer it.
    private func untrack(_ name: String) {
        storeVersions.forget(name)
        updates[name] = nil
    }

    /// Takes everything keyed to it: files, storage, icon, and its shortcuts.
    func uninstall(_ installedExtension: InstalledExtension) async {
        let name = installedExtension.manifest.name
        let entryIDs = installedExtension.manifest.commands.map {
            ExtensionCommandRef(extensionName: name, commandName: $0.name).entryID
        }
        installed.removeAll { $0.manifest.name == name }
        for entryID in entryIDs {
            refreshNowTasks.removeValue(forKey: entryID)?.cancel()
        }
        await stopActiveWork(forExtensionNamed: name)
        try? ExtensionCatalog.uninstall(installedExtension)
        ExtensionBundleCache.shared.clear()
        storage.removeAll(extension: name)
        commandMetadata.removeAll(extension: name)
        commandMetadata.flush()
        untrack(name)
        appearances.set(nil, for: name)
        onDidUninstall?(entryIDs)
        onDidUninstallExtension?(name)
        await refresh()
    }

    private func stopActiveWork(forExtensionNamed name: String) async {
        menuBars?.remove(extensionName: name)
        if running?.extensionName == name { await stop() }
        if backgroundRef?.extensionName == name {
            await abortBackgroundRun(revoked: true)
        }
    }

    func sourceIdentity(for owner: InstalledExtension) -> ExtensionSourceIdentity {
        guard let provenance = storeVersions.provenance(for: owner.manifest.name) else {
            return .localUnverified
        }
        switch provenance.sourceKind {
        case .store:
            return .store(
                handle: provenance.sourceHandle ?? owner.manifest.storeHandle,
                listingID: provenance.listingID)
        case .github:
            let parts = (provenance.sourceHandle ?? "").split(separator: "/").map(String.init)
            guard parts.count >= 2 else { return .localUnverified }
            return .github(
                owner: parts[0],
                repository: parts[1],
                path: provenance.githubPath ?? "",
                ref: provenance.githubRef ?? "")
        case .localUnverified, .raycastImport, .legacyUnverified:
            return .localUnverified
        }
    }

    func grantKey(
        for owner: InstalledExtension,
        command: ExtensionCommand,
        mode: ExtensionUnattendedMode,
        sourceIdentity override: ExtensionSourceIdentity? = nil
    ) -> ExtensionGrantKey {
        ExtensionGrantKey(
            ownerID: owner.manifest.name,
            sourceIdentity: override ?? sourceIdentity(for: owner),
            commandID: command.name,
            unattendedMode: mode,
            capabilityRevision: ExtensionCapabilityRevision(
                modeRaw: command.mode.rawValue, intervalSeconds: command.interval)
        )
    }

    private func reconcileProvenance(
        for owner: InstalledExtension,
        sourceIdentity: ExtensionSourceIdentity
    ) {
        var keys: [String: (background: ExtensionGrantKey?, menuBar: ExtensionGrantKey?)] = [:]
        for command in owner.manifest.commands {
            let bgKey =
                ExtensionRefreshPolicy.isSchedulable(mode: command.mode, interval: command.interval)
                ? grantKey(
                    for: owner, command: command, mode: .background, sourceIdentity: sourceIdentity)
                : nil
            let menuKey =
                command.mode == .menuBar
                ? grantKey(
                    for: owner, command: command, mode: .menuBar, sourceIdentity: sourceIdentity)
                : nil
            keys[command.name] = (background: bgKey, menuBar: menuKey)
        }
        commandMetadata.reconcileProvenance(
            extension: owner.manifest.name, sourceIdentity: sourceIdentity, commandKeys: keys)
    }
}
