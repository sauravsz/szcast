import Foundation
import Observation

@MainActor
@Observable
final class RootWidgetStore {
    private let settings: AppSettings
    private let extensions: ExtensionManager
    @ObservationIgnored private weak var appIndex: AppIndex?

    private(set) var slots: [WidgetSlot] = []
    /// Temporary override applied by macOS Focus Filters without overwriting the user's saved switch.
    var focusFilterHiddenOverride: Bool?

    var isEnabled: Bool {
        get { settings.widgetsEnabled }
        set {
            guard settings.widgetsEnabled != newValue else { return }
            settings.widgetsEnabled = newValue
            syncCommandVisibility()
        }
    }

    var effectivelyVisible: Bool {
        if let override = focusFilterHiddenOverride, override {
            return false
        }
        return isEnabled
    }

    var canAddMore: Bool {
        slots.count < WidgetRowLayoutEngine.maxSlots
    }

    init(settings: AppSettings, extensions: ExtensionManager) {
        self.settings = settings
        self.extensions = extensions
        self.slots = Self.decodeSlots(from: settings.rootWidgetSlotsJSON)
    }

    func attach(appIndex: AppIndex) {
        self.appIndex = appIndex
        // Keep Toggle Widget Visibility configurable in Settings without cluttering root search.
        appIndex.setCommandsListed([.toggleWidgetVisibility], false)
        syncCommandVisibility()
    }

    func syncCommandVisibility() {
        guard let appIndex else { return }
        let hasAny = !slots.isEmpty
        appIndex.setCommandsVisible([.hideWidgets], hasAny && isEnabled)
        appIndex.setCommandsVisible([.showWidgets], hasAny && !isEnabled)
        appIndex.setCommandsVisible([.toggleWidgetVisibility], hasAny)
    }

    func isAdded(_ descriptor: WidgetDescriptor) -> Bool {
        slots.contains { $0.descriptor == descriptor }
    }

    func visibleSlots() -> [WidgetSlot] {
        guard effectivelyVisible else { return [] }
        return WidgetRowLayoutEngine.visibleSlots(from: slots) { slot in
            isSlotAvailableInRow(slot)
        }
    }

    /// Built-in widgets hide when their parent feature is off (except Flight Tracker, which shows a disabled card).
    func isSlotAvailableInRow(_ slot: WidgetSlot) -> Bool {
        switch slot.descriptor {
        case .builtIn(let kind):
            return kind.keepsDisabledCardWhenFeatureOff || kind.isParentFeatureEnabled(settings)
        case .extensionWidget(let extensionName, let widgetName):
            guard settings.extensionsEnabled else { return false }
            guard let owner = extensions.extensionNamed(extensionName) else { return false }
            return owner.manifest.widgets.contains { $0.name == widgetName }
        }
    }

    func isDisabledCard(_ slot: WidgetSlot) -> Bool {
        guard case .builtIn(let kind) = slot.descriptor else { return false }
        return !kind.isParentFeatureEnabled(settings)
    }

    func add(_ descriptor: WidgetDescriptor) {
        let updated = WidgetRowLayoutEngine.add(descriptor, to: slots)
        guard updated != slots else { return }
        slots = updated
        persistSlots()
    }

    func remove(id: String) {
        let updated = WidgetRowLayoutEngine.remove(id: id, from: slots)
        guard updated != slots else { return }
        slots = updated
        persistSlots()
    }

    func toggle(_ descriptor: WidgetDescriptor) {
        if isAdded(descriptor) {
            remove(id: descriptor.id)
        } else {
            add(descriptor)
        }
    }

    func reorder(id: String, delta: Int) {
        guard let index = slots.firstIndex(where: { $0.id == id }) else { return }
        let updated = WidgetRowLayoutEngine.reorder(slots, at: index, delta: delta)
        guard updated != slots else { return }
        slots = updated
        persistSlots()
    }

    func move(fromID: String, toID: String) {
        guard let fromIndex = slots.firstIndex(where: { $0.id == fromID }),
            let toIndex = slots.firstIndex(where: { $0.id == toID })
        else { return }
        let updated = WidgetRowLayoutEngine.move(slots, fromIndex: fromIndex, toIndex: toIndex)
        guard updated != slots else { return }
        slots = updated
        persistSlots()
    }

    func resize(id: String, delta: Int) {
        // Resize relative to currently visible slots so hidden widgets don't block valid row snaps.
        let visible = visibleSlots()
        guard let visibleIndex = visible.firstIndex(where: { $0.id == id }) else { return }
        let resizedVisible = WidgetRowLayoutEngine.resize(visible, at: visibleIndex, delta: delta)
        applyVisibleSpans(resizedVisible)
    }

    func resizeDivider(leftID: String, targetLeftSpan: Double) {
        let visible = visibleSlots()
        guard let leftIndex = visible.firstIndex(where: { $0.id == leftID }) else { return }
        let resizedVisible = WidgetRowLayoutEngine.resizeDivider(
            visible, leftIndex: leftIndex, targetLeftSpan: targetLeftSpan)
        applyVisibleSpans(resizedVisible)
    }

    func canGrow(id: String) -> Bool {
        let visible = visibleSlots()
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return false }
        return WidgetRowLayoutEngine.canGrow(visible, at: index)
    }

    func canShrink(id: String) -> Bool {
        let visible = visibleSlots()
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return false }
        return WidgetRowLayoutEngine.canShrink(visible, at: index)
    }

    func canMove(id: String, delta: Int) -> Bool {
        guard let index = slots.firstIndex(where: { $0.id == id }) else { return false }
        return slots.indices.contains(index + delta)
    }

    func preference(_ key: String, for id: String) -> String {
        slots.first(where: { $0.id == id })?.preferences[key] ?? ""
    }

    func setPreference(_ value: String, key: String, for id: String) {
        guard let index = slots.firstIndex(where: { $0.id == id }) else { return }
        if slots[index].preferences[key] == value { return }
        if value.isEmpty {
            slots[index].preferences.removeValue(forKey: key)
        } else {
            slots[index].preferences[key] = value
        }
        persistSlots()
    }

    func toggleVisibility() {
        isEnabled.toggle()
    }

    func setWidgetsEnabled(_ enabled: Bool) {
        isEnabled = enabled
    }

    func reloadFromSettings() {
        slots = Self.decodeSlots(from: settings.rootWidgetSlotsJSON)
        syncCommandVisibility()
    }

    func purgeRemovedExtensionWidgets(extensionName: String) {
        let updated = slots.filter { slot in
            guard case .extensionWidget(let owner, _) = slot.descriptor else { return true }
            return owner != extensionName
        }
        guard updated != slots else { return }
        slots = WidgetRowLayoutEngine.resetEqualSpans(updated)
        persistSlots()
    }

    private func applyVisibleSpans(_ resizedVisible: [WidgetSlot]) {
        let byID = Dictionary(uniqueKeysWithValues: resizedVisible.map { ($0.id, $0.span) })
        var updated = slots
        for idx in updated.indices {
            if let span = byID[updated[idx].id] {
                updated[idx].span = span
            }
        }
        if updated.count == resizedVisible.count {
            updated = WidgetRowLayoutEngine.normalized(updated)
        }
        guard updated != slots else { return }
        slots = updated
        persistSlots()
    }

    private func persistSlots() {
        guard let data = try? JSONEncoder().encode(slots),
            let json = String(data: data, encoding: .utf8)
        else { return }
        if settings.rootWidgetSlotsJSON != json {
            settings.rootWidgetSlotsJSON = json
        }
        syncCommandVisibility()
    }

    private static func decodeSlots(from json: String) -> [WidgetSlot] {
        guard !json.isEmpty, let data = json.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([WidgetSlot].self, from: data)
        else { return [] }
        return WidgetRowLayoutEngine.normalized(decoded)
    }
}

extension BuiltInWidgetKind {
    @MainActor
    func isParentFeatureEnabled(_ settings: AppSettings) -> Bool {
        switch self {
        case .weather, .nowPlaying, .focus:
            return true
        case .mySchedule, .nextEvent:
            return settings.calendarEnabled
        case .flightTracker:
            return settings.flightTrackerEnabled
        case .aiChatSessions:
            return settings.aiEnabled
        case .notes:
            return settings.notesEnabled
        }
    }

    var owningSettingsTab: SettingsTab? {
        switch self {
        case .weather, .flightTracker: return .general
        case .mySchedule, .nextEvent: return .calendar
        case .nowPlaying, .focus: return .widgets
        case .aiChatSessions: return .ai
        case .notes: return .notes
        }
    }
}
