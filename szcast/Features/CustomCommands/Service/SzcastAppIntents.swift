import AppIntents
import Foundation

enum SzcastAppIntentError: LocalizedError {
    case quicklinksUnavailable
    case windowLayoutsUnavailable
    case notetakerUnavailable
    case dictationUnavailable
    case dictationBusy

    var errorDescription: String? {
        switch self {
        case .quicklinksUnavailable:
            String(localized: "This quicklink isn’t available. Check Quicklinks in szcast.")
        case .windowLayoutsUnavailable:
            String(localized: "This window layout isn’t available. Check Window Management in szcast.")
        case .notetakerUnavailable:
            String(localized: "Notetaker is turned off. Enable it in szcast Settings.")
        case .dictationUnavailable:
            String(localized: "Dictation is turned off. Enable it in szcast Settings.")
        case .dictationBusy:
            String(localized: "Dictation couldn’t start right now. Check szcast.")
        }
    }
}

struct SzcastQuicklink: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Quicklink"
    static let defaultQuery = QuicklinkQuery()

    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct QuicklinkQuery: EntityStringQuery {
    @MainActor
    private func available() -> [SzcastQuicklink] {
        let core = AppCore.shared
        guard core.settings.quicklinksEnabled else { return [] }
        return core.quicklinks.quicklinks.compactMap { quicklink in
            guard quicklink.isEnabled else { return nil }
            return SzcastQuicklink(id: quicklink.id, name: quicklink.name)
        }
    }

    func entities(for identifiers: [UUID]) async throws -> [SzcastQuicklink] {
        let byID = Dictionary(uniqueKeysWithValues: await available().map { ($0.id, $0) })
        return identifiers.compactMap { byID[$0] }
    }

    func entities(matching string: String) async throws -> [SzcastQuicklink] {
        await available().filter { string.isEmpty || $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [SzcastQuicklink] { await available() }
}

struct OpenQuicklinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Open szcast Quicklink"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Quicklink") var quicklink: SzcastQuicklink
    @Parameter(title: "Input") var input: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        let core = AppCore.shared
        guard core.settings.quicklinksEnabled,
            let entry = core.quicklinks.quicklink(id: quicklink.id),
            entry.isEnabled
        else { throw SzcastAppIntentError.quicklinksUnavailable }
        if let input, !input.isEmpty {
            core.quicklinkCoordinator.openQuicklink(id: entry.id, filling: input)
        } else {
            core.quicklinkCoordinator.openQuicklink(id: entry.id)
        }
        return .result()
    }
}

struct SzcastWindowLayout: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Window Layout"
    static let defaultQuery = WindowLayoutQuery()

    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct WindowLayoutQuery: EntityStringQuery {
    @MainActor
    private func available() -> [SzcastWindowLayout] {
        let core = AppCore.shared
        guard core.settings.windowManagementEnabled else { return [] }
        return core.windowLayouts.layouts.map { SzcastWindowLayout(id: $0.id, name: $0.name) }
    }

    func entities(for identifiers: [UUID]) async throws -> [SzcastWindowLayout] {
        let byID = Dictionary(uniqueKeysWithValues: await available().map { ($0.id, $0) })
        return identifiers.compactMap { byID[$0] }
    }

    func entities(matching string: String) async throws -> [SzcastWindowLayout] {
        await available().filter { string.isEmpty || $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [SzcastWindowLayout] { await available() }
}

struct RunWindowLayoutIntent: AppIntent {
    static let title: LocalizedStringResource = "Run szcast Window Layout"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Window Layout") var layout: SzcastWindowLayout

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        let core = AppCore.shared
        guard core.settings.windowManagementEnabled,
            core.windowLayouts.layout(id: layout.id) != nil
        else { throw SzcastAppIntentError.windowLayoutsUnavailable }
        core.windowLayoutCoordinator.runWindowLayout(id: layout.id)
        return .result()
    }
}

struct ToggleNotetakerIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle szcast Notetaker"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        let core = AppCore.shared
        guard core.settings.notetakerEnabled else {
            throw SzcastAppIntentError.notetakerUnavailable
        }
        core.launcherCoordinator.runCommand(.recordMeeting)
        return .result()
    }
}

struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Start szcast Dictation"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        let core = AppCore.shared
        guard core.settings.dictationEnabled else {
            throw SzcastAppIntentError.dictationUnavailable
        }
        guard core.dictationCoordinator.startFromIntent() else {
            throw SzcastAppIntentError.dictationBusy
        }
        return .result()
    }
}

struct SzcastAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: [
                "Start dictation in \(.applicationName)",
                "Dictate with \(.applicationName)"
            ],
            shortTitle: "Start Dictation",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: ToggleNotetakerIntent(),
            phrases: [
                "Toggle notetaker in \(.applicationName)",
                "Record meeting in \(.applicationName)"
            ],
            shortTitle: "Toggle Notetaker",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: RunSzcastWorkflowIntent(),
            phrases: [
                "Run \(\.$workflow) in \(.applicationName)",
                "Run a workflow in \(.applicationName)"
            ],
            shortTitle: "Run Workflow",
            systemImageName: "point.3.connected.trianglepath.dotted"
        )
    }
}
