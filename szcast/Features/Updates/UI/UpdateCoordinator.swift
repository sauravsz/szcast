import Foundation
import os

@MainActor
@Observable
final class UpdateCoordinator {
    enum Stage: Equatable {
        case idle
        case checking
        case available(AvailableRelease)
        case installing(AvailableRelease, UpdateInstaller.Phase)
        case readyToRelaunch
        case failed(UpdateFailure)
    }

    private(set) var stage: Stage = .idle

    private let store: UpdateCheckStore
    /// For other features only — never for state this type owns.
    private unowned let core: AppCore
    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var installGeneration = 0
    @ObservationIgnored private var staged: UpdateInstaller.Staged?
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "Updates")

    init(store: UpdateCheckStore, core: AppCore) {
        self.store = store
        self.core = core
    }

    /// A local build has no release stream, so it does not advertise the command either.
    func applyEnabled() {
        core.appIndex.setCommandsVisible([.checkForUpdates], store.channel.updatesItself)
    }

    func applyAutomaticChecking() {
        if core.settings.automaticallyCheckForUpdates {
            store.start()
        } else {
            store.stop()
        }
    }

    // MARK: - Entry points

    /// Never re-offers an update under way: that would discard it.
    func checkForUpdates() {
        guard store.channel.updatesItself else {
            core.showMessage(
                String(localized: "This is a local build — rebuild it to move it forward."),
                tone: .neutral)
            return
        }
        if staged != nil { stage = .readyToRelaunch }
        switch stage {
        case .installing, .readyToRelaunch:
            showPill()
        case .checking:
            break
        case .idle, .available, .failed:
            check()
        }
    }

    /// The automatic path: the pill waits for the next palette open and never interrupts.
    func offer(_ release: AvailableRelease) {
        guard core.settings.automaticallyCheckForUpdates, staged == nil else { return }
        switch stage {
        case .checking, .installing, .readyToRelaunch:
            break
        case .idle, .available, .failed:
            stage = .available(release)
        }
    }

    // MARK: - Actions

    func install() {
        guard let release = pendingRelease else { return }
        installTask?.cancel()
        installGeneration += 1
        let generation = installGeneration
        discardStagedBundle()
        stage = .installing(release, .downloading(received: 0, expected: release.assetSize))
        let installer = self.installer
        // Hoisted: nesting the hop inside the task body would re-capture its weak `self`.
        let onProgress: @Sendable (UpdateInstaller.Phase) -> Void = { [weak self] phase in
            Task { @MainActor in self?.report(phase, for: release, generation: generation) }
        }
        installTask = Task { [weak self] in
            do {
                let prepared = try await installer.prepare(release, onProgress: onProgress)
                guard let self, !Task.isCancelled, self.installGeneration == generation else {
                    try? FileManager.default.removeItem(
                        at: prepared.app.deletingLastPathComponent())
                    return
                }
                self.staged = prepared
                self.store.recordInstall(of: release.version)
                self.stage = .readyToRelaunch
            } catch is CancellationError {
                guard let self, self.installGeneration == generation else { return }
                self.stage = .idle
            } catch let failure as UpdateFailure {
                guard let self, !Task.isCancelled, self.installGeneration == generation else { return }
                self.stage = .failed(failure)
            } catch {
                guard let self, !Task.isCancelled, self.installGeneration == generation else { return }
                self.stage = .failed(.downloadFailed(error.localizedDescription))
            }
        }
    }

    func dismiss() {
        switch stage {
        case .installing:
            installGeneration += 1
            installTask?.cancel()
            installTask = nil
            stage = .idle
        case .readyToRelaunch:
            discardStagedBundle()
            stage = .idle
        case .available, .failed:
            stage = .idle
        case .idle, .checking:
            break
        }
    }

    private func discardStagedBundle() {
        guard let discarded = staged else { return }
        staged = nil
        try? FileManager.default.removeItem(at: discarded.app.deletingLastPathComponent())
    }

    func showFailure() {
        guard case .failed(let failure) = stage else { return }
        let message = [failure.errorDescription, failure.recoverySuggestion]
            .compactMap(\.self)
            .joined(separator: " ")
        Task {
            let retry = await core.reportFailure(
                title: String(localized: "Update failed"), message: message,
                symbol: "arrow.down.circle", recovery: String(localized: "Try Again"))
            if retry, case .failed = stage { install() }
        }
    }

    func relaunch() {
        core.relaunch()
    }

    func installStagedUpdate() {
        guard let staged else { return }
        self.staged = nil
        do {
            try installer.install(staged)
        } catch {
            Self.logger.error(
                "Installing the staged update failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Private

    private func check() {
        stage = .checking
        core.showProgress(String(localized: "Checking for updates…"))
        Task { [weak self] in
            guard let self else { return }
            let answered = await store.check()
            if let release = store.update {
                core.hideProgress()
                stage = .available(release)
                showPill()
                return
            }
            stage = .idle
            if answered {
                core.showMessage(
                    String(localized: "\(Bundle.main.appDisplayName) is up to date"))
            } else {
                core.showMessage(
                    String(localized: "szcast could not reach GitHub."), tone: .danger)
            }
        }
    }

    private func showPill() {
        guard !core.paletteCoordinator.isVisible else { return }
        core.paletteCoordinator.showPalette(mode: .launcher, restoreAnyMode: true)
    }

    private func report(
        _ phase: UpdateInstaller.Phase, for release: AvailableRelease, generation: Int
    ) {
        guard installGeneration == generation, case .installing = stage else { return }
        stage = .installing(release, phase)
    }

    private var pendingRelease: AvailableRelease? {
        switch stage {
        case .available(let release), .installing(let release, _):
            return release
        case .idle, .checking, .readyToRelaunch, .failed:
            return store.update
        }
    }

    private var installer: UpdateInstaller {
        UpdateInstaller(
            bundleURL: Bundle.main.bundleURL,
            stagingDirectory: AppPaths.caches().appendingPathComponent("Updates", isDirectory: true))
    }
}
