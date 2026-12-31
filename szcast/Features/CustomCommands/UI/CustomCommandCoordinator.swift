import AppKit
import Observation

/// Owns custom commands: the library, the one run funnel with its gates, and a deletion's cleanup.
@MainActor
@Observable
final class CustomCommandCoordinator {
    private(set) var editor: CustomCommandEditorSession?
    var workflowDraft: CustomCommand?
    private(set) var runningWorkflow: CustomCommand?
    private(set) var workflowStep = 0
    private(set) var workflowHistory: [WorkflowRunRecord]
    @ObservationIgnored private let historyStore: WorkflowRunHistoryStore
    @ObservationIgnored private var workflowTask: Task<Bool, Never>?
    @ObservationIgnored private var workflowCancellation: WorkflowCancellationToken?
    @ObservationIgnored private var workflowOutputRunID: UUID?
    private let store: CustomCommandStore
    private let settings: AppSettings
    private let appIndex: AppIndex
    private let paletteCoordinator: PaletteCoordinator
    private let settingsCoordinator: SettingsCoordinator
    private let hotKeys: HotKeyManager
    private let favorites: FavoritesStore
    private let visibility: VisibilityStore
    private let ranking: LauncherRankingStore
    private let aliases: AliasStore
    /// Dialog and message-HUD presentation only — never for state this type owns.
    private unowned let core: AppCore
    /// Built on first use; the window inside it waits for a run that actually shows output.
    @ObservationIgnored private lazy var outputPresenter = CommandOutputPresenter(
        activation: activationPolicy,
        rerun: { [unowned self] in self.rerunOutput(id: $0) },
        stop: { [unowned self] in self.stopOutputRun(id: $0) },
        openSettings: { [unowned self] in self.settingsCoordinator.showSettings(tab: .commands) })
    private let activationPolicy: ActivationPolicy
    /// Superseding never touches it — only the button ends a command.
    private var liveRun: (id: UUID, stop: @Sendable () -> Void)?
    /// The last fallback shell line, which has no library entry for the window's Rerun to find.
    private var lastShellCommand: (id: UUID, text: String)?

    init(
        store: CustomCommandStore,
        settings: AppSettings,
        appIndex: AppIndex,
        paletteCoordinator: PaletteCoordinator,
        settingsCoordinator: SettingsCoordinator,
        hotKeys: HotKeyManager,
        favorites: FavoritesStore,
        visibility: VisibilityStore,
        ranking: LauncherRankingStore,
        aliases: AliasStore,
        activationPolicy: ActivationPolicy,
        core: AppCore,
        historyStore: WorkflowRunHistoryStore? = nil
    ) {
        self.store = store
        self.settings = settings
        self.appIndex = appIndex
        self.paletteCoordinator = paletteCoordinator
        self.settingsCoordinator = settingsCoordinator
        self.hotKeys = hotKeys
        self.favorites = favorites
        self.visibility = visibility
        self.ranking = ranking
        self.aliases = aliases
        self.activationPolicy = activationPolicy
        self.core = core
        let resolvedHistory = historyStore ?? WorkflowRunHistoryStore(
            fileURL: AppPaths.applicationSupport().appendingPathComponent("workflow-history.json"))
        self.historyStore = resolvedHistory
        self.workflowHistory = resolvedHistory.entries
    }

    // MARK: - Feature presence

    func applyCustomCommandsPresence() {
        if let runningWorkflow, !settings.customCommandsEnabled || store.command(id: runningWorkflow.id) != runningWorkflow {
            cancelWorkflow()
        }
        if !settings.customCommandsEnabled {
            if core.palette.mode == .customCommandEditor { cancelCustomCommandEditing() }
            if core.palette.mode == .customCommands {
                core.palette.prepare(mode: .launcher)
            }
        }
        let visible = settings.customCommandsEnabled && settings.customCommandsShowInLauncher
        appIndex.setCustomCommands(visible ? store.commands : [])
        let commands = Set(SettingsTab.commands.ownedCommands)
        appIndex.setCommandsVisible(commands, settings.customCommandsEnabled)
        appIndex.setCommandsListed(commands, settings.customCommandsShowInLauncher)
    }

    // MARK: - Library

    func showCustomCommands(query: String = "") {
        guard settings.customCommandsEnabled else { return }
        paletteCoordinator.togglePalette(mode: .customCommands, seeding: query.isEmpty ? nil : query)
    }

    func editCustomCommand(_ command: CustomCommand?) {
        guard settings.customCommandsEnabled else { return }
        if let command, command.workflow != nil {
            if paletteCoordinator.isVisible { paletteCoordinator.hidePalette(restoreFocus: false) }
            workflowDraft = command
            settingsCoordinator.showSettings(tab: .commands, revealing: .section(.commandsCustomCommands))
            return
        }
        editor = CustomCommandEditorSession(command: command)
        paletteCoordinator.showPalette(mode: .customCommandEditor)
    }

    func saveCustomCommand() {
        guard settings.customCommandsEnabled, let editor, editor.canSave else { return }
        do {
            var draft = editor.draft()
            let confirmation: String
            if editor.original == nil {
                try addCustomCommand(draft)
                confirmation = String(localized: "Command created")
            } else {
                guard let current = store.command(id: editor.id) else {
                    editor.errorMessage = String(
                        localized: "This command was deleted. Copy your changes before closing.")
                    return
                }
                draft.isEnabled = current.isEnabled
                try updateCustomCommand(draft)
                confirmation = String(localized: "Command saved")
            }
            cancelCustomCommandEditing()
            core.showMessage(confirmation)
        } catch {
            editor.errorMessage = error.localizedDescription
        }
    }

    func cancelCustomCommandEditing() {
        guard core.palette.mode == .customCommandEditor else { return }
        if !core.palette.pop(preservingSelection: true) {
            paletteCoordinator.hidePalette()
            core.palette.prepare(mode: .launcher)
        }
        editor = nil
    }

    func editorDidClose(_ editor: CustomCommandEditorSession) {
        if self.editor === editor { self.editor = nil }
    }

    func chooseWorkingDirectory() {
        guard let editor else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the folder this command runs in.")
        if !editor.workingDirectory.isEmpty {
            panel.directoryURL = URL(
                fileURLWithPath: (editor.workingDirectory as NSString).expandingTildeInPath)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self, weak editor] response in
            MainActor.assumeIsolated {
                guard let self, let editor, self.editor === editor, response == .OK,
                    let url = panel.url
                else { return }
                editor.workingDirectory = (url.path as NSString).abbreviatingWithTildeInPath
            }
        }
    }

    @discardableResult
    func addCustomCommand(_ draft: CustomCommand) throws -> CustomCommand {
        try store.add(draft)
    }

    func updateCustomCommand(_ draft: CustomCommand) throws {
        try store.update(draft)
    }

    /// Keeps the command and its shortcut, but takes it out of every surface that could run it.
    func setCustomCommandEnabled(_ enabled: Bool, id: UUID) {
        store.setEnabled(enabled, id: id)
    }

    func setCustomCommandShowsInRootSearch(_ shows: Bool, id: UUID) {
        store.setShowsInRootSearch(shows, id: id)
    }

    func deleteCustomCommand(id: UUID) async {
        guard let command = store.command(id: id) else { return }
        guard
            await core.confirm(
                title: String(localized: "Delete “\(command.name)”?"),
                message: String(localized: "Its shortcut, favorite slot and learned ranking go with it."),
                symbol: command.iconSymbol ?? CustomCommand.sfSymbol,
                confirmTitle: String(localized: "Delete"))
        else { return }
        removeCustomCommandReferences(ids: [id], entryIDs: [command.entryID])
        store.remove(id: id)
    }

    @discardableResult
    func replaceCustomCommands(_ commands: [CustomCommand]) -> Int {
        let previous = Dictionary(uniqueKeysWithValues: store.commands.map { ($0.id, $0) })
        let count = store.replace(with: commands)
        let liveIDs = Set(store.commands.map(\.id))
        let removed = Set(previous.keys).subtracting(liveIDs)
        let removedEntryIDs = Set(removed.compactMap { previous[$0]?.entryID })
        removeCustomCommandReferences(ids: removed, entryIDs: removedEntryIDs)
        return count
    }

    // MARK: - Importing

    /// Adds a folder of Raycast script commands, skipping any name already in the library.
    func importScriptDirectory() async {
        guard let directory = await chooseScriptDirectory() else { return }
        let drafts = await Task.detached(priority: .userInitiated) {
            RaycastScriptImport.scan(directory: directory)
        }.value
        guard !drafts.isEmpty else {
            await core.showNotice(
                title: String(localized: "Nothing to Import"),
                message: String(localized: "No Raycast script commands were found in this folder."),
                symbol: CustomCommand.sfSymbol, tone: .neutral)
            return
        }
        guard await confirmScriptImport(count: drafts.count) else { return }
        let added = store.add(contentsOf: drafts)
        // Everything offered was already here, so say so rather than "0 imported".
        guard added > 0 else {
            await core.showNotice(
                title: String(localized: "Nothing to Import"),
                message: String(localized: "Every script in this folder is already in your library."),
                symbol: CustomCommand.sfSymbol, tone: .neutral)
            return
        }
        await core.showNotice(
            title: String(localized: "Scripts Imported"),
            message: importSummary(added: added, offered: drafts.count),
            symbol: CustomCommand.sfSymbol, tone: .success)
    }

    /// An accessory app must activate first, or the panel opens behind the frontmost app.
    private func chooseScriptDirectory() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Import")
        panel.message = String(localized: "Choose a folder of Raycast script commands.")
        NSApp.activate(ignoringOtherApps: true)
        return await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
    }

    /// Scripts run arbitrary code, so this warns the way a backup of custom commands does.
    private func confirmScriptImport(count: Int) async -> Bool {
        await core.confirm(
            title: String(localized: "Import \(count) scripts?"),
            message: String(
                localized: """
                    Imported commands run these files with your user account. Only import scripts you \
                    trust.
                    """),
            symbol: CustomCommand.sfSymbol, confirmTitle: String(localized: "Import"),
            confirmRole: .standard)
    }

    private func importSummary(added: Int, offered: Int) -> String {
        guard offered > added else { return String(localized: "Imported \(added) commands.") }
        return String(
            localized: """
                Imported \(added) commands. Skipped \(offered - added) already in your library.
                """)
    }

    // MARK: - Running

    /// The one funnel, so no entry point skips a required value or the confirmation.
    func runCustomCommand(id: UUID, values: [String: String] = [:]) {
        // Also the feature switch: with it off a registered hotkey must run nothing.
        guard settings.customCommandsEnabled else { return }
        guard let command = store.command(id: id), command.isEnabled else { return }
        if let steps = command.workflow {
            startWorkflow(command, steps: steps)
            return
        }
        guard let arguments = command.positionalValues(from: values) else {
            paletteCoordinator.showArguments(of: AppEntry(command), values: values)
            return
        }
        perform(command, arguments: arguments)
    }

    func runWorkflowFromShortcuts(id: UUID) async throws {
        guard settings.customCommandsEnabled, store.command(id: id)?.isShortcutWorkflow == true else {
            throw WorkflowIntentError.unavailable
        }
        guard runningWorkflow == nil else { throw WorkflowIntentError.busy }
        runCustomCommand(id: id)
        guard let task = workflowTask else { throw WorkflowIntentError.unavailable }
        let completed = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        if !completed { throw WorkflowIntentError.incomplete }
    }

    enum WorkflowIntentError: LocalizedError {
        case unavailable, busy, incomplete

        var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "This workflow isn’t available. Check Commands in szcast.")
            case .busy: String(localized: "Another workflow is running.")
            case .incomplete: String(localized: "Workflow cancelled or finished with errors. Check recent runs in szcast.")
            }
        }
    }

    func cancelWorkflow() {
        workflowCancellation?.cancel()
        workflowTask?.cancel()
    }

    func clearWorkflowHistory() {
        try? historyStore.clear()
        workflowHistory = historyStore.entries
    }

    static func snippetRelativePath(for record: StoredSnippet, root: URL) -> String {
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let filePath = record.fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        if filePath.hasPrefix(prefix) {
            return String(filePath.dropFirst(prefix.count))
        }
        return record.fileURL.lastPathComponent
    }

    private func startWorkflow(_ command: CustomCommand, steps: [WorkflowStep]) {
        if paletteCoordinator.isVisible { paletteCoordinator.hidePalette(restoreFocus: false) }
        guard runningWorkflow == nil else {
            core.showMessage(String(localized: "A workflow is already running. See Settings → Commands."), tone: .neutral)
            return
        }
        let cancellation = WorkflowCancellationToken()
        runningWorkflow = command
        workflowStep = 0
        workflowCancellation = cancellation
        workflowTask = Task { [weak self] in
            guard let self else { return false }
            var outputRunID: UUID?
            defer {
                runningWorkflow = nil
                workflowTask = nil
                workflowCancellation = nil
                if let outputRunID {
                    if liveRun?.id == outputRunID { liveRun = nil }
                    if workflowOutputRunID == outputRunID { workflowOutputRunID = nil }
                }
            }
            do {
                try cancellation.checkCancellation()
                if command.requiresConfirmation {
                    guard await core.confirm(
                        title: command.name, message: String(localized: "Run this workflow?"),
                        symbol: command.symbol, confirmTitle: String(localized: "Run"), tone: .neutral, confirmRole: .standard
                    ) else { throw CancellationError() }
                }
                try cancellation.checkCancellation()
                if command.showsOutput {
                    let runID = outputPresenter.begin(
                        commandID: command.id,
                        name: command.name,
                        commandText: String(localized: "Workflow · \(steps.count) steps"),
                        symbol: command.symbol)
                    outputRunID = runID
                    workflowOutputRunID = runID
                    liveRun = (runID, { cancellation.cancel() })
                }
                core.showProgress(command.name, onCancel: { [weak self] in self?.cancelWorkflow() })
                let handlers = makeWorkflowStepHandlers(cancellation: cancellation)
                let failures = try await CommandWorkflow.run(
                    steps,
                    progress: { [weak self] stepNumber in
                        guard let self else { return }
                        self.workflowStep = stepNumber
                        if let outputRunID, steps.indices.contains(stepNumber - 1) {
                            let step = steps[stepNumber - 1]
                            self.outputPresenter.append("\(stepNumber). \(step.kind.title)\n", to: outputRunID)
                        }
                    },
                    handlers: handlers,
                    cancellation: cancellation,
                    workflowID: command.id,
                    workflowName: command.name,
                    historyStore: historyStore
                ) { step in
                    try await self.performWorkflowStep(step, cancellation: cancellation)
                }
                try cancellation.checkCancellation()
                let summary = failures == 0
                    ? String(localized: "Completed") : String(localized: "Finished with errors: \(failures)")
                finishWorkflow(command, summary, success: failures == 0, outputRunID: outputRunID)
                return failures == 0
            } catch {
                let cancelled = Task.isCancelled || cancellation.isCancelled || error is CancellationError
                let summary = cancelled
                    ? String(localized: "Cancelled")
                    : String(localized: "Stopped at step \(workflowStep): \(error.localizedDescription)")
                finishWorkflow(command, summary, success: false, outputRunID: outputRunID)
                return false
            }
        }
    }

    private func finishWorkflow(
        _ command: CustomCommand, _ summary: String, success: Bool, outputRunID: UUID?
    ) {
        workflowHistory = historyStore.entries
        if let outputRunID {
            outputPresenter.finish(
                CommandOutcome(summary: summary, hint: nil, succeeded: success, finishedAt: Date()),
                for: outputRunID)
        }
        core.hideProgress()
        core.showMessage("\(command.name): \(summary)", tone: success ? .success : .neutral)
    }

    private func makeWorkflowStepHandlers(
        cancellation: WorkflowCancellationToken
    ) -> CommandWorkflow.StepHandlers {
        CommandWorkflow.StepHandlers(
            quicklink: { [weak self] step in
                guard let self else { throw CancellationError() }
                return try await self.runWorkflowQuicklink(step, cancellation: cancellation)
            },
            snippet: { [weak self] step in
                guard let self else { throw CancellationError() }
                return try self.runWorkflowSnippet(step, cancellation: cancellation)
            },
            quickAction: { [weak self] step in
                guard let self else { throw CancellationError() }
                return try await self.runWorkflowQuickAction(step, cancellation: cancellation)
            },
            windowManagement: { [weak self] step in
                guard let self else { throw CancellationError() }
                return try self.runWorkflowWindowManagement(step, cancellation: cancellation)
            },
            ai: { [weak self] step in
                guard let self else { throw CancellationError() }
                return try await self.runWorkflowAI(step, cancellation: cancellation)
            })
    }

    private func runCancellable<T: Sendable>(
        _ cancellation: WorkflowCancellationToken,
        operation: @MainActor @Sendable @escaping () async throws -> T
    ) async throws -> T {
        try cancellation.checkCancellation()
        let inner = Task { @MainActor in
            try await operation()
        }
        let handlerID = cancellation.onCancel { inner.cancel() }
        defer { cancellation.removeHandler(handlerID) }
        return try await withTaskCancellationHandler {
            try await inner.value
        } onCancel: {
            inner.cancel()
        }
    }

    private func runWorkflowQuicklink(
        _ step: WorkflowStep, cancellation: WorkflowCancellationToken
    ) async throws -> String {
        try cancellation.checkCancellation()
        guard settings.customCommandsEnabled else { throw CancellationError() }
        guard settings.quicklinksEnabled,
            let id = UUID(uuidString: step.value),
            let quicklink = core.quicklinks.quicklink(id: id),
            quicklink.isEnabled
        else {
            throw CommandWorkflow.Failure(
                String(localized: "This quicklink isn’t available. Check Quicklinks in szcast."))
        }
        let declared = SnippetTemplateEngine.declaredArguments(in: quicklink.link)
        var values: [String: String] = [:]
        for (position, argument) in declared.enumerated() where step.arguments.indices.contains(position) {
            let value = step.arguments[position]
            if !value.isEmpty { values[argument.name] = value }
        }
        let context = SnippetTemplateEngine.ExpansionContext(
            clipboard: NSPasteboard.general.string(forType: .string) ?? "",
            selection: "",
            now: Date(),
            calendar: .current,
            locale: .current,
            timeZone: .current)
        let encoding: SnippetTemplateEngine.ValueEncoding =
            QuicklinkDestination.usesURLEncoding(quicklink.link) ? .percentEncoding : .none
        let expansion = SnippetTemplateEngine.expand(
            text: quicklink.link, context: context, userArguments: values, encoding: encoding)
        guard expansion.missingArguments.isEmpty else {
            throw CommandWorkflow.Failure(String(localized: "Missing command input."))
        }
        let targetURL = expansion.text
        let openWithBundleID = quicklink.openWithBundleID
        let inNewWindow = settings.quicklinkOpensNewWindow
        try await runCancellable(cancellation) {
            try await QuicklinkLauncher.open(
                targetURL, openWithBundleID: openWithBundleID,
                inNewWindow: inNewWindow)
        }
        return ""
    }

    private func runWorkflowSnippet(
        _ step: WorkflowStep, cancellation: WorkflowCancellationToken
    ) throws -> String {
        try cancellation.checkCancellation()
        guard settings.customCommandsEnabled else { throw CancellationError() }
        let root = core.snippetsStore.snippetsDirectory
        let records: [StoredSnippet]
        if !core.snippetsStore.snippets.isEmpty {
            records = core.snippetsStore.snippets
        } else {
            records = (try? SnippetRepository(snippetsDirectory: root).load().records) ?? []
        }
        let key = step.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let record = records.first(where: {
            $0.snippet.isEnabled && (
                $0.id == key
                || Self.snippetRelativePath(for: $0, root: root) == key
                || $0.fileURL.lastPathComponent == key
                || $0.snippet.name == key)
        }) else {
            throw CommandWorkflow.Failure(String(localized: "Choose a snippet."))
        }
        let declared = SnippetTemplateEngine.declaredArguments(in: record.snippet.text)
        var values: [String: String] = [:]
        for (position, argument) in declared.enumerated() where step.arguments.indices.contains(position) {
            let value = step.arguments[position]
            if !value.isEmpty { values[argument.name] = value }
        }
        let context = SnippetTemplateEngine.ExpansionContext(
            clipboard: NSPasteboard.general.string(forType: .string) ?? "",
            selection: "",
            now: Date(),
            calendar: .current,
            locale: .current,
            timeZone: .current)
        let expansion = SnippetTemplateEngine.expand(
            record, snippets: records, context: context, userArguments: values)
        guard expansion.missingArguments.isEmpty else {
            throw CommandWorkflow.Failure(String(localized: "Missing command input."))
        }
        return expansion.text
    }

    private func runWorkflowQuickAction(
        _ step: WorkflowStep, cancellation: WorkflowCancellationToken
    ) async throws -> String {
        try cancellation.checkCancellation()
        guard settings.customCommandsEnabled else { throw CancellationError() }
        guard settings.quickActionsEnabled else {
            throw CommandWorkflow.Failure(
                String(localized: "Quick Actions is turned off. Enable it in szcast Settings."))
        }
        let key = step.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAction: QuickAction?
        if let builtIn = BuiltInQuickAction(rawValue: key) {
            resolvedAction = .builtIn(builtIn)
        } else if let id = UUID(uuidString: key) ?? CustomQuickAction.id(fromEntryID: key),
            let custom = core.customQuickActions.action(id: id)
        {
            resolvedAction = .custom(custom)
        } else {
            resolvedAction = nil
        }
        guard let action = resolvedAction else {
            throw CommandWorkflow.Failure(String(localized: "Choose a quick action."))
        }
        let rawInput = step.arguments.first.flatMap { $0.isEmpty ? nil : $0 }
            ?? (NSPasteboard.general.string(forType: .string) ?? "")
        let input = try QuickActionRunner.accepted(rawInput)
        let targetLanguageIdentifier = core.quickActionSettings.settings.targetLanguage
        let language = targetLanguageIdentifier.isEmpty
            ? Locale.current.language : Locale.Language(identifier: targetLanguageIdentifier)
        let instructionOverride = core.quickActionSettings.settings.instructionOverride(for: action)
        return try await runCancellable(cancellation) { [weak self] in
            guard let self else { throw CancellationError() }
            if action.usesTranslationFramework {
                return try await TextTranslator.translate(input, to: language)
            }
            let provider = try self.core.quickActionProvider(for: action)
            return try await QuickActionRunner.run(
                action, selection: input, using: provider,
                instructionOverride: instructionOverride)
        }
    }

    private func runWorkflowWindowManagement(
        _ step: WorkflowStep, cancellation: WorkflowCancellationToken
    ) throws -> String {
        try cancellation.checkCancellation()
        guard settings.customCommandsEnabled else { throw CancellationError() }
        guard settings.windowManagementEnabled else {
            throw CommandWorkflow.Failure(
                String(localized: "This window layout isn’t available. Check Window Management in szcast."))
        }
        let key = step.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let commandID = WindowCommand.ID(rawValue: key) {
            core.windowCommandCoordinator.runWindowCommand(id: commandID)
            return ""
        }
        if let uuid = UUID(uuidString: key) {
            if core.windowLayouts.layout(id: uuid) != nil {
                core.windowLayoutCoordinator.runWindowLayout(id: uuid)
                return ""
            }
            if core.customWindowSizes.size(id: uuid) != nil {
                core.windowCommandCoordinator.runCustomWindowSize(id: uuid)
                return ""
            }
        }
        throw CommandWorkflow.Failure(String(localized: "Choose a window action."))
    }

    private func runWorkflowAI(
        _ step: WorkflowStep, cancellation: WorkflowCancellationToken
    ) async throws -> String {
        try cancellation.checkCancellation()
        guard settings.customCommandsEnabled else { throw CancellationError() }
        let extras = step.arguments.filter { !$0.isEmpty }
        let prompt = extras.isEmpty ? step.value : ([step.value] + extras).joined(separator: "\n\n")
        return try await runCancellable(cancellation) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.core.runWorkflowAIPrompt(prompt)
        }
    }

    private func performWorkflowStep(
        _ step: WorkflowStep, cancellation: WorkflowCancellationToken
    ) async throws -> String {
        try cancellation.checkCancellation()
        guard settings.customCommandsEnabled else { throw CancellationError() }
        switch step.kind {
        case .command:
            return try await runWorkflowCommand(step, cancellation: cancellation)
        case .application:
            guard let entry = appIndex.apps.first(where: { $0.kind == .application && $0.id == step.value }),
                entry.url.isFileURL, entry.url.pathExtension == "app" else {
                throw CommandWorkflow.Failure(String(localized: "App unavailable."))
            }
            do {
                _ = try await NSWorkspace.shared.openApplication(at: entry.url, configuration: .init())
            } catch {
                throw CommandWorkflow.Failure(String(localized: "Could not open the app."))
            }
        case .web:
            guard let url = URL(string: step.value), NSWorkspace.shared.open(url) else {
                throw CommandWorkflow.Failure(String(localized: "Could not open the website."))
            }
        case .shortcut:
            guard settings.appleShortcutsEnabled, let id = UUID(uuidString: step.value) else {
                throw CommandWorkflow.Failure(String(localized: "Apple Shortcuts is unavailable."))
            }
            do {
                return try await AppleShortcutRunner.workflowOutput(id: id)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw CommandWorkflow.Failure(String(localized: "Shortcut failed or is missing."))
            }
        default: throw CommandWorkflow.Failure(String(localized: "Unsupported step."))
        }
        return ""
    }

    private func runWorkflowCommand(
        _ step: WorkflowStep, cancellation: WorkflowCancellationToken
    ) async throws -> String {
        guard let id = UUID(uuidString: step.value), let command = store.command(id: id),
            command.isEnabled, command.workflow == nil, step.arguments.count == command.arguments.count
        else { throw CommandWorkflow.Failure(String(localized: "Command unavailable or changed. Check its inputs.")) }
        let fields = Dictionary(uniqueKeysWithValues: step.arguments.enumerated().map {
            (CustomCommandArgument.fieldID(at: $0.offset), $0.element)
        })
        guard let arguments = command.positionalValues(from: fields) else {
            throw CommandWorkflow.Failure(String(localized: "Missing command input."))
        }
        if command.requiresConfirmation {
            guard await core.confirm(
                title: command.name, message: command.command, symbol: command.symbol,
                confirmTitle: String(localized: "Run"), tone: .neutral, confirmRole: .standard
            ) else { throw CancellationError() }
        }
        try cancellation.checkCancellation()
        guard settings.customCommandsEnabled, store.command(id: id) == command else { throw CancellationError() }
        let session = ShellCommandRunner.stream(
            command.command, arguments: arguments, loadingShellEnvironment: command.loadsShellEnvironment,
            workingDirectory: command.workingDirectory)
        let cancelID = cancellation.onCancel { session.stop() }
        defer { cancellation.removeHandler(cancelID) }
        return try await withTaskCancellationHandler {
            var output = ""
            for await event in session.events {
                try cancellation.checkCancellation()
                switch event {
                case .output(let chunk):
                    guard output.utf8.count + chunk.utf8.count <= CommandWorkflow.maxBytes else {
                        session.stop()
                        throw CommandWorkflow.Failure(String(localized: "Command output exceeds 16 KB."))
                    }
                    output += chunk
                case .finished(let result):
                    guard result.succeeded else { throw CommandWorkflow.Failure(String(localized: "Command failed.")) }
                    return output.trimmingCharacters(in: .newlines)
                }
            }
            throw CancellationError()
        } onCancel: {
            session.stop()
        }
    }

    /// The launcher fallback: a one-off shell line, streamed into the window every run uses.
    func runShellCommand(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if paletteCoordinator.isVisible { paletteCoordinator.hidePalette(restoreFocus: false) }
        // Its shell config is sourced: someone typing `ll` in the launcher means their own alias.
        // No working directory, which the runner reads as home — the only sane cwd for a launcher.
        let command = CustomCommand(
            name: CommandID.runShellCommand.name, command: text, loadsShellEnvironment: true,
            showsOutput: true)
        lastShellCommand = (command.id, text)
        Task { await streamOutput(of: command, arguments: []) }
    }

    /// The window's Rerun. An ad-hoc shell line is not in the store, so it is repeated from here.
    private func rerunOutput(id: UUID) {
        guard let last = lastShellCommand, last.id == id else { return runCustomCommand(id: id) }
        runShellCommand(last.text)
    }

    /// A Dock click while a command is running belongs to its window, not to a fresh launcher.
    func focusOutputWindow() -> Bool {
        outputPresenter.focusExisting()
    }

    private func perform(_ command: CustomCommand, arguments: [String]) {
        guard settings.customCommandsEnabled else { return }
        if paletteCoordinator.isVisible { paletteCoordinator.hidePalette(restoreFocus: false) }
        Task {
            if command.requiresConfirmation {
                guard
                    // Neutral, not destructive: their own command just wants a second tap.
                    await core.confirm(
                        title: command.name,
                        message: String(
                            localized: "Are you sure you want to run this command?\n\n\(command.command)"),
                        symbol: command.symbol, confirmTitle: String(localized: "Run"),
                        tone: .neutral, confirmRole: .standard)
                else { return }
            }
            guard !command.showsOutput else {
                await streamOutput(of: command, arguments: arguments)
                return
            }
            let result = await ShellCommandRunner.run(
                command.command, arguments: arguments,
                loadingShellEnvironment: command.loadsShellEnvironment,
                workingDirectory: command.workingDirectory)
            await report(command, result: result)
        }
    }

    /// Opens the window before the first byte, so a long command is visible while it works.
    private func streamOutput(of command: CustomCommand, arguments: [String]) async {
        let session = ShellCommandRunner.stream(
            command.command, arguments: arguments,
            loadingShellEnvironment: command.loadsShellEnvironment,
            workingDirectory: command.workingDirectory)
        let runID = outputPresenter.begin(
            commandID: command.id, name: command.name, commandText: command.command,
            symbol: command.symbol)
        liveRun = (runID, session.stop)
        defer { if liveRun?.id == runID { liveRun = nil } }

        for await event in session.events {
            switch event {
            case .output(let text):
                outputPresenter.append(text, to: runID)
            case .finished(let result):
                outputPresenter.finish(
                    CommandOutcome(
                        summary: summary(of: result),
                        hint: shellEnvironmentHint(command: command, result: result),
                        succeeded: result.succeeded, finishedAt: Date()),
                    for: runID)
            }
        }
    }

    private func stopOutputRun(id: UUID) {
        guard let liveRun, liveRun.id == id else { return }
        liveRun.stop()
    }

    private func removeCustomCommandReferences(ids: Set<UUID>, entryIDs: Set<String>) {
        for id in ids {
            let action = HotKeyAction.customCommand(id: id)
            if hotKeys.recordingAction == action { hotKeys.recordingAction = nil }
            hotKeys.setBinding(nil, for: action)
        }
        favorites.remove(keys: entryIDs)
        visibility.removeItemKeys(entryIDs)
        aliases.removeKeys(entryIDs)
        for entryID in entryIDs {
            ranking.reset(itemKey: entryID)
        }
    }

    // MARK: - Reporting

    /// A window that already says how the run ended must not raise a dialog saying it again.
    private func report(_ command: CustomCommand, result: ShellCommandResult) async {
        guard !result.succeeded else {
            // What the command said beats a bare "it ran"; on finish, so a slow one reports late.
            if command.showsConfirmation {
                core.showMessage(result.lastOutputLine ?? String(localized: "Ran \(command.name)"))
            }
            return
        }
        let hint = shellEnvironmentHint(command: command, result: result)
        guard
            await core.reportFailure(
                title: String(localized: "“\(command.name)” Failed"),
                message: failureMessage(command: command, result: result),
                symbol: command.symbol, recovery: hint == nil ? nil : String(localized: "Open Settings…"))
        else { return }
        settingsCoordinator.showSettings(tab: .commands)
    }

    private func summary(of result: ShellCommandResult) -> String {
        switch result.termination {
        case .launchFailed: return String(localized: "The shell could not be started.")
        case .stopped: return String(localized: "Stopped")
        case .exited(let status):
            return status == 0
                ? String(localized: "Finished successfully.")
                : String(localized: "The command exited with status \(status).")
        }
    }

    private func failureMessage(command: CustomCommand, result: ShellCommandResult) -> String {
        var parts = [summary(of: result)]
        if case .launchFailed(let detail) = result.termination { parts.append(detail) }
        if let standardError = result.standardError { parts.append(standardError) }
        if let hint = shellEnvironmentHint(command: command, result: result) { parts.append(hint) }
        return parts.joined(separator: "\n\n")
    }

    /// `127` is also a plain typo, so this is gated on the status rather than on stderr.
    private func shellEnvironmentHint(
        command: CustomCommand, result: ShellCommandResult
    ) -> String? {
        guard case .exited(status: 127) = result.termination, !command.loadsShellEnvironment else {
            return nil
        }
        return String(
            localized: """
                If this is a shell alias or function, turn on Load Shell Environment for this command.
                """)
    }
}
