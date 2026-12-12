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

/// System Focus Filter allowing macOS Focus modes to hide Root Search widgets and steer the Focus timer.
struct SzcastFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Configure szcast"
    static let description: LocalizedStringResource? =
        "Hide Root Search widgets or control the Focus Timer while this macOS Focus is active."

    @Parameter(title: "Hide Root Search Widgets", default: false)
    var hideWidgets: Bool

    @Parameter(title: "Focus Timer", default: .unchanged)
    var timerAction: FocusFilterTimerAction

    var displayRepresentation: DisplayRepresentation {
        var parts: [String] = []
        if hideWidgets { parts.append(String(localized: "Hide Widgets")) }
        switch timerAction {
        case .unchanged: break
        case .startWork: parts.append(String(localized: "Start Focus"))
        case .pause: parts.append(String(localized: "Pause Focus"))
        }
        let subtitle = parts.isEmpty
            ? String(localized: "Default Root Search behavior")
            : parts.joined(separator: " • ")
        return DisplayRepresentation(title: "Configure szcast", subtitle: "\(subtitle)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let core = AppCore.shared
        core.rootWidgetStore.focusFilterHiddenOverride = hideWidgets ? true : nil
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
