import SwiftUI

@MainActor
struct PaletteWidgetActions {
    let core: AppCore
    let vm: PaletteState
    let widgetStore: RootWidgetStore
    let widgetManager: ExtensionWidgetManager
    let settings: AppSettings
    let presentation: PalettePresentation

    private var isLauncherEmptyQuery: Bool {
        vm.mode == .launcher && vm.query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var visibleWidgetSlots: [WidgetSlot] {
        guard presentation != .compactBar, isLauncherEmptyQuery else { return [] }
        return widgetStore.visibleSlots()
    }

    var selectedWidgetSlot: (index: Int, slot: WidgetSlot)? {
        let slots = visibleWidgetSlots
        guard let idx = presentation.selectedWidgetIndex(vm.selectedWidgetIndex, count: slots.count) else {
            return nil
        }
        return (idx, slots[idx])
    }

    func activateWidgetSlot(_ slot: WidgetSlot, itemIndex: Int? = nil) {
        let page = vm.widgetPageByID[slot.id] ?? 0
        WidgetActionPanelBuilder.activatePrimaryAction(
            slot: slot,
            page: page,
            itemIndex: itemIndex,
            core: core,
            widgetManager: widgetManager,
            onConfigure: { configureWidgetSlot(slot) },
            onShowError: { message in
                Task {
                    _ = await core.reportFailure(
                        title: String(localized: "Widget Error"),
                        message: message,
                        symbol: "exclamationmark.triangle",
                        recovery: nil)
                }
            })
    }

    func configureWidgetSlot(_ slot: WidgetSlot) {
        vm.selectedWidgetIndex = nil
        core.paletteCoordinator.hidePalette(restoreFocus: false)
        core.settingsCoordinator.showManageWidgets(configuring: slot.id)
    }

    func stepWidgetHorizontal(index: Int, slot: WidgetSlot, delta: Int) {
        let slots = visibleWidgetSlots
        if slots.count <= 1 {
            let current = vm.widgetPageByID[slot.id] ?? 0
            vm.widgetPageByID[slot.id] = max(0, current + delta)
            return
        }
        let next = (index + delta + slots.count) % slots.count
        vm.selectedWidgetIndex = next
    }

    func reorderSelectedWidget(slot: WidgetSlot, index: Int, delta: Int) {
        widgetStore.reorder(id: slot.id, delta: delta)
        let updated = visibleWidgetSlots
        if let movedIndex = updated.firstIndex(where: { $0.id == slot.id }) {
            vm.selectedWidgetIndex = movedIndex
        } else {
            vm.selectedWidgetIndex = min(max(0, index + delta), max(0, updated.count - 1))
        }
    }

    func removeSelectedWidget() {
        guard let (index, slot) = selectedWidgetSlot else { return }
        widgetStore.remove(id: slot.id)
        let remaining = visibleWidgetSlots
        vm.selectedWidgetIndex = remaining.isEmpty ? nil : min(index, remaining.count - 1)
    }

    func handleCommand(landingSelection: @autoclosure () -> Int, menuOpen: Bool, openActions: () -> Void) {
        guard let action = vm.widgetCommandAction else { return }
        switch action {
        case .selectSlot(let index):
            if index < 0 {
                vm.selectedWidgetIndex = nil
                vm.selection = landingSelection()
                if presentation == .compactWidgets {
                    core.paletteCoordinator.expandFromCompact()
                }
            } else if visibleWidgetSlots.indices.contains(index) {
                vm.selectedWidgetIndex = index
            }
        case .activateItem(let itemIndex):
            if let (_, slot) = selectedWidgetSlot {
                activateWidgetSlot(slot, itemIndex: itemIndex)
            }
        case .resize(let delta):
            if let (_, slot) = selectedWidgetSlot {
                widgetStore.resize(id: slot.id, delta: delta)
            }
        case .reorder(let delta):
            if let (index, slot) = selectedWidgetSlot {
                reorderSelectedWidget(slot: slot, index: index, delta: delta)
            }
        case .configure:
            if let (_, slot) = selectedWidgetSlot {
                configureWidgetSlot(slot)
            }
        case .refresh:
            if let (_, slot) = selectedWidgetSlot {
                if case .extensionWidget = slot.descriptor {
                    widgetManager.refresh(widgetID: slot.id, forceRestart: true)
                } else if slot.descriptor == .builtIn(.weather) {
                    let cityPref = widgetStore.preference("city", for: slot.id)
                    let city = cityPref.isEmpty ? settings.weatherDefaultCity : cityPref
                    _ = WeatherService.shared.resolveWidgetWeather(defaultCity: city)
                } else if slot.descriptor == .builtIn(.flightTracker) {
                    let code = widgetStore.preference("flightCode", for: slot.id)
                    _ = FlightTrackerService.shared.resolveWidgetFlight(code: code)
                }
            }
        case .remove:
            removeSelectedWidget()
        case .openActions:
            if selectedWidgetSlot != nil, !menuOpen {
                openActions()
            }
        }
    }
}
