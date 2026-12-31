import AppKit
import Foundation

extension ExtensionManager {
    // MARK: - ExtensionRuntimeDelegate

    func runtime(_ runtime: ExtensionRuntime, session: String, didRender tree: RenderTree) {
        guard let foregroundLease, isCurrent(foregroundLease), session == foregroundLease.sessionID else {
            return
        }
        if let current = coordinator?.extensionSearch,
            let search = searchState.navigate(to: tree.depth, current: current)
        {
            coordinator?.showExtensionSearch(search, tree: tree)
        }
        state = .rendered(tree)
        navigationDepth = tree.depth
        seedSearchBarAccessory(in: tree)
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, didFail message: String) {
        if let backgroundLease, isCurrent(backgroundLease), session == backgroundLease.sessionID {
            backgroundFailure = message
            resumeBackground(forSession: session, with: false)
            return
        }
        guard let foregroundLease, isCurrent(foregroundLease), session == foregroundLease.sessionID else {
            return
        }
        state = .failed(message)
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, navigationDepth depth: Int) {
        guard let foregroundLease, isCurrent(foregroundLease), session == foregroundLease.sessionID else {
            return
        }
        navigationDepth = depth
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, didFinish: Void) {
        if let backgroundLease, isCurrent(backgroundLease), session == backgroundLease.sessionID {
            resumeBackground(forSession: session, with: true)
            return
        }
        guard let foregroundLease, isCurrent(foregroundLease), session == foregroundLease.sessionID else {
            return
        }
        // A no-view command is done: the palette is already closing, so just release the session.
        state = .finished
        let capturedRunGeneration = runGeneration
        Task { [weak self] in
            guard let self, self.sessionID == session, self.runGeneration == capturedRunGeneration else { return }
            await self.stop()
        }
    }

    func runtime(_ runtime: ExtensionRuntime, log level: String, message: String) {
        #if DEBUG
            print("[extension \(level)] \(message)")
        #endif
    }

    // MARK: - ExtensionHostContext

    var activeExtensionName: String? { backgroundRef?.extensionName ?? running?.extensionName }
    var activeLaunchType: ExtensionLaunchType {
        backgroundSessionID != nil ? .background : .userInitiated
    }
    var pasteTarget: NSRunningApplication? { coordinator?.pasteTarget }
    var applicationURLs: [URL] { coordinator?.applicationURLs ?? [] }

    func closeMainWindow(clearRootSearch: Bool) {
        coordinator?.closeMainWindow()
    }

    func reopenPalette() {
        coordinator?.reopenPalette(hasRunningCommand: running != nil)
    }

    func popToRoot() {
        coordinator?.popExtensionToRoot()
    }

    func clearSearchBar() {
        coordinator?.clearSearchBar()
    }

    func openPreferences(scope: String) {
        guard let running, let owner = extensionNamed(running.extensionName) else { return }
        coordinator?.showExtensionSettings(for: owner)
    }

    /// The running command's row metadata; a missing key leaves the subtitle alone.
    func updateCommandMetadata(subtitle: String?) {
        guard let reference = backgroundRef ?? running else { return }
        updateCommandMetadata(subtitle: subtitle, for: reference)
    }

    func updateCommandMetadata(subtitle: String?, for reference: ExtensionCommandRef) {
        commandMetadata.setSubtitle(
            subtitle, extension: reference.extensionName, command: reference.commandName)
        publishLauncherEntries()
    }

    func present(toast: ExtensionToast) -> Int {
        var stamped = toast
        stamped.id = nextToastID
        nextToastID += 1
        // A no-view command's toast has no palette to appear in, so show a HUD.
        guard coordinator?.isPaletteVisible == true else {
            coordinator?.showHUD(
                [toast.title, toast.message].compactMap { $0 }.joined(separator: " — "))
            return stamped.id
        }
        toasts = [stamped]
        // Non-animated toasts self-dismiss; an animated one stays until the command hides it.
        if stamped.style != .animated { scheduleToastDismissal(id: stamped.id) }
        return stamped.id
    }

    func update(toast id: Int, with toast: ExtensionToast) {
        guard let index = toasts.firstIndex(where: { $0.id == id }) else { return }
        var stamped = toast
        stamped.id = id
        toasts[index] = stamped
        if stamped.style != .animated { scheduleToastDismissal(id: id) }
    }

    func hide(toast id: Int) {
        toasts.removeAll { $0.id == id }
    }

    private func scheduleToastDismissal(id: Int) {
        toastDismissTasks[id]?.cancel()
        let token = UUID()
        toastDismissTokens[id] = token
        toastDismissTasks[id] = Task { [weak self] in
            defer {
                if let self, self.toastDismissTokens[id] == token {
                    self.toastDismissTokens.removeValue(forKey: id)
                    self.toastDismissTasks.removeValue(forKey: id)
                }
            }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.toastDismissTokens[id] == token else { return }
            self.hide(toast: id)
        }
    }

    func showHUD(_ text: String) {
        coordinator?.showHUD(text)
    }

    func confirmAlert(_ alert: ExtensionAlert) async -> Bool {
        await coordinator?.confirmExtensionAlert(alert) ?? false
    }

    func openWithPicker(path: String) async {
        await openWithPicker(path: path, lease: nil)
    }

    func openWithPicker(path: String, lease: SessionLease?) async {
        let target = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let candidates = NSWorkspace.shared.urlsForApplications(toOpen: target)
        guard candidates.count > 1 else {
            NSWorkspace.shared.open(target)
            return
        }
        let options = Array(candidates.prefix(4))
        let appNames = options.map { $0.deletingPathExtension().lastPathComponent }
        guard let choice = await coordinator?.chooseOpenWithOption(
            fileName: target.lastPathComponent,
            appNames: appNames
        ),
            isEnabled,
            lease.map({ isCurrent($0) }) ?? true,
            options.indices.contains(choice)
        else { return }
        NSWorkspace.shared.open(
            [target], withApplicationAt: options[choice],
            configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// `launchCommand` from a running command: same extension unless it names another.
    func launch(
        command name: String, extensionName: String?, arguments: [String: String],
        fallbackText: String?, launchType: ExtensionLaunchType, launchContext: [String: RenderValue]
    ) throws {
        let owningName = extensionName ?? activeExtensionName
        guard let owningName, let owner = extensionNamed(owningName),
            let command = owner.command(named: name)
        else { throw ExtensionLaunchError.unknownCommand(name) }
        guard isEnabled else { throw ExtensionLaunchError.unsupported("Extensions are disabled.") }
        guard launchType != .background || command.mode != .view else {
            throw ExtensionLaunchError.unsupported("A view command cannot run in the background.")
        }
        if launchType == .background && command.mode == .noView {
            let metadata = commandMetadata.metadata(
                extension: owner.manifest.name, command: command.name)
            let expected = grantKey(for: owner, command: command, mode: .background)
            guard metadata.backgroundEnabled,
                ExtensionGrantPolicy.canReuseApproval(
                    stored: metadata.backgroundGrantKey, incoming: expected)
            else {
                throw ExtensionLaunchError.unsupported(
                    "Background execution requires explicit permission for \(command.title).")
            }
        }
        coordinator?.runExtensionCommand(
            entry(for: command, in: owner), arguments: arguments, fallbackText: fallbackText,
            launchType: launchType, launchContext: launchContext)
    }

    func launch(_ link: ExtensionDeepLink) throws {
        guard let (owner, command) = resolve(link) else {
            throw ExtensionLaunchError.unknownCommand(link.commandName)
        }
        coordinator?.runExtensionCommand(
            entry(for: command, in: owner), arguments: link.arguments,
            fallbackText: link.fallbackText, launchType: link.launchType,
            launchContext: link.launchContext)
    }
}

/// Binds each `ExtensionManager` session to an immutable `SessionLease`, preventing stale
/// host callbacks from mutating or re-triggering a successor session.
@MainActor
final class ManagerSessionHostContext: ExtensionHostContext {
    private let lease: ExtensionManager.SessionLease
    private weak var manager: ExtensionManager?
    let storage: ExtensionStorage

    init(lease: ExtensionManager.SessionLease, manager: ExtensionManager, storage: ExtensionStorage) {
        self.lease = lease
        self.manager = manager
        self.storage = storage
    }

    private var currentManager: ExtensionManager? {
        guard let manager, manager.isCurrent(lease) else { return nil }
        return manager
    }

    var activeExtensionName: String? { currentManager != nil ? lease.ownerID : nil }
    var activeLaunchType: ExtensionLaunchType {
        if case .background = lease.lane { return .background }
        return .userInitiated
    }
    var pasteTarget: NSRunningApplication? { currentManager?.pasteTarget }
    var applicationURLs: [URL] { currentManager?.applicationURLs ?? [] }

    func closeMainWindow(clearRootSearch: Bool) {
        currentManager?.closeMainWindow(clearRootSearch: clearRootSearch)
    }

    func reopenPalette() {
        currentManager?.reopenPalette()
    }

    func popToRoot() {
        currentManager?.popToRoot()
    }

    func clearSearchBar() {
        currentManager?.clearSearchBar()
    }

    func openPreferences(scope: String) {
        currentManager?.openPreferences(scope: scope)
    }

    func updateCommandMetadata(subtitle: String?) {
        currentManager?.updateCommandMetadata(subtitle: subtitle)
    }

    func present(toast: ExtensionToast) -> Int {
        currentManager?.present(toast: toast) ?? 0
    }

    func update(toast id: Int, with toast: ExtensionToast) {
        currentManager?.update(toast: id, with: toast)
    }

    func hide(toast id: Int) {
        currentManager?.hide(toast: id)
    }

    func showHUD(_ text: String) {
        currentManager?.showHUD(text)
    }

    func confirmAlert(_ alert: ExtensionAlert) async -> Bool {
        guard let manager = currentManager else { return false }
        let confirmed = await manager.confirmAlert(alert)
        return currentManager != nil && confirmed
    }

    func openWithPicker(path: String) async {
        guard let manager = currentManager else { return }
        await manager.openWithPicker(path: path, lease: lease)
    }

    func launch(
        command: String, extensionName: String?, arguments: [String: String],
        fallbackText: String?, launchType: ExtensionLaunchType, launchContext: [String: RenderValue]
    ) throws {
        guard let manager = currentManager else {
            throw ExtensionHostError.noActiveExtension
        }
        try manager.launch(
            command: command, extensionName: extensionName, arguments: arguments,
            fallbackText: fallbackText, launchType: launchType, launchContext: launchContext)
    }

    func launch(_ link: ExtensionDeepLink) throws {
        guard let manager = currentManager else {
            throw ExtensionHostError.noActiveExtension
        }
        try manager.launch(link)
    }
}
