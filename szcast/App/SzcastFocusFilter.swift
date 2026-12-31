import AppIntents
import Foundation

/// Action applied to the built-in Focus timer when a macOS Focus mode activates this filter.
enum FocusFilterTimerAction: String, AppEnum, Sendable {
    case unchanged
    case startWork
    case pause

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Focus Timer Action")

    static let caseDisplayRepresentations: [FocusFilterTimerAction: DisplayRepresentation] = [
        .unchanged: "Leave Unchanged",
        .startWork: "Start Focus Timer",
        .pause: "Pause Focus Timer",
    ]
}

/// System Focus Filter allowing macOS Focus modes to steer the Focus timer.
struct SzcastFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Configure szcast"
    static let description: LocalizedStringResource? =
        "Control the Focus Timer while this macOS Focus is active."

    @Parameter(title: "Focus Timer", default: .unchanged)
    var timerAction: FocusFilterTimerAction

    var displayRepresentation: DisplayRepresentation {
        let subtitle: String
        switch timerAction {
        case .unchanged: subtitle = String(localized: "Default Focus Timer behavior")
        case .startWork: subtitle = String(localized: "Start Focus")
        case .pause: subtitle = String(localized: "Pause Focus")
        }
        return DisplayRepresentation(title: "Configure szcast", subtitle: "\(subtitle)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let core = AppCore.shared
        switch timerAction {
        case .unchanged:
            break
        case .startWork:
            if core.focusTimerCoordinator.status != .running {
                core.focusTimerCoordinator.start(mode: .work)
            }
        case .pause:
            if core.focusTimerCoordinator.status == .running {
                core.focusTimerCoordinator.pause()
            }
        }
        return .result()
    }
}
