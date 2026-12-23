import Foundation

enum BuiltInWidgetKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case weather
    case mySchedule = "my-schedule"
    case nextEvent = "next-event"
    case nowPlaying = "now-playing"
    case focus
    case flightTracker = "flight-tracker"
    case aiChatSessions = "ai-chat-sessions"
    case notes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .weather: return String(localized: "Weather")
        case .mySchedule: return String(localized: "My Schedule")
        case .nextEvent: return String(localized: "Next Event")
        case .nowPlaying: return String(localized: "Now Playing")
        case .focus: return String(localized: "Focus")
        case .flightTracker: return String(localized: "Flight Tracker")
        case .aiChatSessions: return String(localized: "AI Chat: Sessions")
        case .notes: return String(localized: "Notes")
        }
    }

    var description: String {
        switch self {
        case .weather:
            return String(localized: "Current conditions and the hourly forecast for your location.")
        case .mySchedule:
            return String(localized: "Upcoming events from your calendars, grouped by day.")
        case .nextEvent:
            return String(localized: "Your next event, with its time and meeting actions.")
        case .nowPlaying:
            return String(localized: "What's playing in any app, with playback controls.")
        case .focus:
            return String(localized: "Your current focus session, remaining time, and progress.")
        case .flightTracker:
            return String(localized: "A flight's status, gate information, and time remaining.")
        case .aiChatSessions:
            return String(localized: "Working chats, recent conversations, and chats that need attention.")
        case .notes:
            return String(localized: "Your pinned and recently opened notes.")
        }
    }

    var symbolName: String {
        switch self {
        case .weather: return "cloud.sun.fill"
        case .mySchedule: return "calendar"
        case .nextEvent: return "calendar.badge.clock"
        case .nowPlaying: return "play.circle.fill"
        case .focus: return "timer"
        case .flightTracker: return "airplane"
        case .aiChatSessions: return "bubble.left.and.bubble.right.fill"
        case .notes: return "note.text"
        }
    }

    /// Flight Tracker stays visible in the row as a disabled card when turned off in Calculator settings.
    var keepsDisabledCardWhenFeatureOff: Bool {
        self == .flightTracker
    }
}

enum WidgetDescriptor: Codable, Hashable, Identifiable, Sendable {
    case builtIn(BuiltInWidgetKind)
    case extensionWidget(extensionName: String, widgetName: String)

    var id: String {
        switch self {
        case .builtIn(let kind):
            return "builtin:\(kind.rawValue)"
        case .extensionWidget(let extensionName, let widgetName):
            return "ext:\(extensionName)/\(widgetName)"
        }
    }

    var builtInKind: BuiltInWidgetKind? {
        if case .builtIn(let kind) = self { return kind }
        return nil
    }

    var extensionRef: (extensionName: String, widgetName: String)? {
        if case .extensionWidget(let ext, let widget) = self { return (ext, widget) }
        return nil
    }
}

struct WidgetSlot: Codable, Equatable, Identifiable, Sendable {
    let descriptor: WidgetDescriptor
    /// Grid units in a 12-column row: 3 (1/4), 4 (1/3), 6 (1/2), 8 (2/3), 9 (3/4), 12 (full).
    var span: Int
    /// Built-in widget preference values keyed by preference name.
    var preferences: [String: String]

    var id: String { descriptor.id }

    init(descriptor: WidgetDescriptor, span: Int = 12, preferences: [String: String] = [:]) {
        self.descriptor = descriptor
        self.span = span
        self.preferences = preferences
    }

    private enum CodingKeys: String, CodingKey {
        case descriptor, span, preferences
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        descriptor = try container.decode(WidgetDescriptor.self, forKey: .descriptor)
        span = try container.decodeIfPresent(Int.self, forKey: .span) ?? 12
        preferences = try container.decodeIfPresent([String: String].self, forKey: .preferences) ?? [:]
    }
}

/// Pure 12-column slot layout math shared by Root Search, Manage Widgets, and unit tests.
enum WidgetRowLayoutEngine {
    static let maxSlots = 4
    static let totalUnits = 12
    static let allowedSpans: Set<Int> = [3, 4, 6, 8, 9, 12]

    static func equalSpans(count: Int) -> [Int] {
        switch count {
        case 1: return [12]
        case 2: return [6, 6]
        case 3: return [4, 4, 4]
        case 4: return [3, 3, 3, 3]
        default: return []
        }
    }

    static func validLayouts(count: Int) -> [[Int]] {
        switch count {
        case 1:
            return [[12]]
        case 2:
            return [[3, 9], [4, 8], [6, 6], [8, 4], [9, 3]]
        case 3:
            return [[3, 3, 6], [3, 6, 3], [4, 4, 4], [6, 3, 3]]
        case 4:
            return [[3, 3, 3, 3]]
        default:
            return []
        }
    }

    static func normalized(_ slots: [WidgetSlot]) -> [WidgetSlot] {
        let capped = Array(slots.prefix(maxSlots))
        guard !capped.isEmpty else { return [] }
        let spans = capped.map(\.span)
        let valid = validLayouts(count: capped.count)
        if valid.contains(spans) {
            return capped
        }
        let defaults = equalSpans(count: capped.count)
        return zip(capped, defaults).map { slot, span in
            var updated = slot
            updated.span = span
            return updated
        }
    }

    static func add(_ descriptor: WidgetDescriptor, to slots: [WidgetSlot]) -> [WidgetSlot] {
        guard slots.count < maxSlots, !slots.contains(where: { $0.descriptor == descriptor }) else {
            return normalized(slots)
        }
        var updated = slots
        updated.append(WidgetSlot(descriptor: descriptor))
        return resetEqualSpans(updated)
    }

    static func remove(id: String, from slots: [WidgetSlot]) -> [WidgetSlot] {
        let filtered = slots.filter { $0.id != id }
        return resetEqualSpans(filtered)
    }

    static func resetEqualSpans(_ slots: [WidgetSlot]) -> [WidgetSlot] {
        let capped = Array(slots.prefix(maxSlots))
        let defaults = equalSpans(count: capped.count)
        return zip(capped, defaults).map { slot, span in
            var updated = slot
            updated.span = span
            return updated
        }
    }

    static func reorder(_ slots: [WidgetSlot], at index: Int, delta: Int) -> [WidgetSlot] {
        let target = index + delta
        guard slots.indices.contains(index), slots.indices.contains(target), index != target else {
            return slots
        }
        var updated = slots
        updated.swapAt(index, target)
        return updated
    }

    static func move(_ slots: [WidgetSlot], fromIndex: Int, toIndex: Int) -> [WidgetSlot] {
        guard slots.indices.contains(fromIndex), slots.indices.contains(toIndex), fromIndex != toIndex else {
            return slots
        }
        var updated = slots
        let item = updated.remove(at: fromIndex)
        updated.insert(item, at: toIndex)
        return updated
    }

    /// Steps the widget at `index` larger (`delta > 0`) or smaller (`delta < 0`) across valid presets.
    static func resize(_ slots: [WidgetSlot], at index: Int, delta: Int) -> [WidgetSlot] {
        guard slots.indices.contains(index), delta != 0 else { return slots }
        let normalizedSlots = normalized(slots)
        let currentSpans = normalizedSlots.map(\.span)
        let layouts = validLayouts(count: normalizedSlots.count)
        guard layouts.count > 1 else { return normalizedSlots }

        let currentSpan = currentSpans[index]
        let candidates = layouts
            .filter { delta > 0 ? $0[index] > currentSpan : $0[index] < currentSpan }
            .sorted { lhs, rhs in
                if lhs[index] != rhs[index] {
                    return delta > 0 ? lhs[index] < rhs[index] : lhs[index] > rhs[index]
                }
                // Prefer preserving spans of non-adjacent cards first.
                let lhsDiffs = zip(lhs, currentSpans).filter { $0.0 != $0.1 }.count
                let rhsDiffs = zip(rhs, currentSpans).filter { $0.0 != $0.1 }.count
                return lhsDiffs < rhsDiffs
            }

        guard let chosen = candidates.first else { return normalizedSlots }
        return zip(normalizedSlots, chosen).map { slot, span in
            var updated = slot
            updated.span = span
            return updated
        }
    }

    static func canGrow(_ slots: [WidgetSlot], at index: Int) -> Bool {
        resize(slots, at: index, delta: 1) != normalized(slots)
    }

    static func canShrink(_ slots: [WidgetSlot], at index: Int) -> Bool {
        resize(slots, at: index, delta: -1) != normalized(slots)
    }

    /// Resolves divider drag between `leftIndex` and `leftIndex + 1` to the closest valid layout.
    static func resizeDivider(
        _ slots: [WidgetSlot],
        leftIndex: Int,
        targetLeftSpan: Double
    ) -> [WidgetSlot] {
        let normalizedSlots = normalized(slots)
        guard leftIndex >= 0, leftIndex + 1 < normalizedSlots.count else { return normalizedSlots }
        let currentSpans = normalizedSlots.map(\.span)
        let layouts = validLayouts(count: normalizedSlots.count)
        guard layouts.count > 1 else { return normalizedSlots }

        // Keep cards outside the pair unchanged when possible (applicable for 2 or 3 widgets).
        let matchingOuter = layouts.filter { layout in
            for idx in layout.indices where idx != leftIndex && idx != leftIndex + 1 {
                if layout[idx] != currentSpans[idx] { return false }
            }
            return true
        }
        let pool = matchingOuter.isEmpty ? layouts : matchingOuter
        guard let best = pool.min(by: {
            abs(Double($0[leftIndex]) - targetLeftSpan) < abs(Double($1[leftIndex]) - targetLeftSpan)
        }) else {
            return normalizedSlots
        }
        return zip(normalizedSlots, best).map { slot, span in
            var updated = slot
            updated.span = span
            return updated
        }
    }

    /// Filters down to currently visible slots without mutating stored slot order or spans.
    static func visibleSlots(
        from slots: [WidgetSlot],
        isVisible: (WidgetSlot) -> Bool
    ) -> [WidgetSlot] {
        let active = slots.filter(isVisible)
        guard !active.isEmpty else { return [] }
        if active.count == slots.count {
            return normalized(active)
        }
        let spans = active.map(\.span)
        if validLayouts(count: active.count).contains(spans) {
            return active
        }
        return resetEqualSpans(active)
    }

    static func spanLabel(for span: Int) -> String {
        switch span {
        case 12: return String(localized: "Full width")
        case 9: return String(localized: "Three-quarters")
        case 8: return String(localized: "Two-thirds")
        case 6: return String(localized: "Half")
        case 4: return String(localized: "Third")
        case 3: return String(localized: "Quarter")
        default: return "\(span)/12"
        }
    }
}

/// Concise status copy shown inside empty, loading, disabled, or failed launcher widgets.
struct WidgetStatus: Equatable, Sendable {
    enum Icon: Equatable, Sendable { case corner, play, none }

    let title: String
    let detail: String?
    var icon: Icon = .corner

    var helpText: String {
        guard let detail, !detail.isEmpty else { return title }
        return "\(title) · \(detail)"
    }

    static func loading(
        _ title: String, detail: String? = String(localized: "Loading…")
    ) -> Self {
        Self(title: title, detail: detail, icon: .none)
    }

    static func retry(_ title: String) -> Self {
        Self(title: title, detail: String(localized: "Refresh to retry"))
    }

    static func disabled(_ title: String) -> Self {
        Self(title: title, detail: String(localized: "Turn on in Settings"))
    }

    static let chooseCity = Self(
        title: String(localized: "Weather unavailable"),
        detail: String(localized: "Choose a city"))

    static let noFlight = Self(title: String(localized: "No flight added"), detail: nil)
    static let flightOff = disabled(String(localized: "Flight Tracker off"))

    static let calendarAccess = Self(
        title: String(localized: "Calendar access needed"),
        detail: String(localized: "Allow access in Settings"))

    static let noEvents = Self(title: String(localized: "No upcoming events"), detail: nil)

    static let idlePlayback = Self(
        title: String(localized: "Nothing playing"),
        detail: String(localized: "Play in any app"),
        icon: .play)

    static let noNotes = Self(title: String(localized: "No notes yet"), detail: nil)
    static let noChats = Self(title: String(localized: "No chats yet"), detail: nil)
    static let noExtensionContent = Self(title: String(localized: "Nothing here yet"), detail: nil)
    static let missingPreferences = Self(title: String(localized: "Preferences required"), detail: nil)
}
