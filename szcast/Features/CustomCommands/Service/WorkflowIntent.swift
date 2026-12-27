import AppIntents
import Foundation

struct SzcastWorkflow: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Workflow"
    static let defaultQuery = WorkflowQuery()

    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct WorkflowQuery: EntityStringQuery {
    @MainActor
    private func available() -> [SzcastWorkflow] {
        let core = AppCore.shared
        guard core.settings.customCommandsEnabled else { return [] }
        return core.customCommands.commands.compactMap { command in
            guard command.isShortcutWorkflow else { return nil }
            return SzcastWorkflow(id: command.id, name: command.name)
        }
    }

    func entities(for identifiers: [UUID]) async throws -> [SzcastWorkflow] {
        let byID = Dictionary(uniqueKeysWithValues: await available().map { ($0.id, $0) })
        return identifiers.compactMap { byID[$0] }
    }

    func entities(matching string: String) async throws -> [SzcastWorkflow] {
        await available().filter { string.isEmpty || $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [SzcastWorkflow] { await available() }
}

struct RunSzcastWorkflowIntent: AppIntent {
    static let title: LocalizedStringResource = "Run szcast Workflow"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Workflow") var workflow: SzcastWorkflow

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        try await AppCore.shared.customCommandCoordinator.runWorkflowFromShortcuts(id: workflow.id)
        return .result()
    }
}
