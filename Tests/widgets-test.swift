import Foundation

@main
@MainActor
struct WidgetsTests {
    static var passes = 0
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        builtInCatalogCountAndFlags()
        addingSlotsResetsEqualSpansUpToFour()
        removingResizesRemainingSlots()
        resizingStepsAcrossValidLayoutsAndDividerDrag()
        reorderingAndMovingPreservePreferences()
        visibleSlotsHideUnavailableWithoutMutatingStoredOrder()
        slotCodingRoundTrip()
        widgetStatusIconsAndHelpText()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func builtInCatalogCountAndFlags() {
        expect(BuiltInWidgetKind.allCases.count == 8, "Expected 8 built-in widgets")
        expect(BuiltInWidgetKind.flightTracker.keepsDisabledCardWhenFeatureOff, "Flight Tracker keeps disabled card")
        expect(!BuiltInWidgetKind.weather.keepsDisabledCardWhenFeatureOff, "Weather does not show disabled card")
        expect(WidgetDescriptor.builtIn(.weather).id == "builtin:weather", "Built-in ID format matches")
        expect(
            WidgetDescriptor.extensionWidget(extensionName: "gh", widgetName: "prs").id == "ext:gh/prs",
            "Extension ID format matches")
    }

    static func addingSlotsResetsEqualSpansUpToFour() {
        var slots: [WidgetSlot] = []
        slots = WidgetRowLayoutEngine.add(.builtIn(.weather), to: slots)
        expect(slots.map(\.span) == [12], "1 widget takes 12 units")

        slots = WidgetRowLayoutEngine.add(.builtIn(.nowPlaying), to: slots)
        expect(slots.map(\.span) == [6, 6], "2 widgets split 6/6")

        slots = WidgetRowLayoutEngine.add(.builtIn(.focus), to: slots)
        expect(slots.map(\.span) == [4, 4, 4], "3 widgets split 4/4/4")

        slots = WidgetRowLayoutEngine.add(.builtIn(.notes), to: slots)
        expect(slots.map(\.span) == [3, 3, 3, 3], "4 widgets split 3/3/3/3")

        // Duplicate ignored & 5th blocked.
        let dup = WidgetRowLayoutEngine.add(.builtIn(.weather), to: slots)
        expect(dup.count == 4, "Duplicate descriptor is ignored")
        let fifth = WidgetRowLayoutEngine.add(.builtIn(.nextEvent), to: slots)
        expect(fifth.count == 4, "5th widget is rejected above maxSlots")
    }

    static func removingResizesRemainingSlots() {
        var slots = [
            WidgetSlot(descriptor: .builtIn(.weather), span: 4),
            WidgetSlot(descriptor: .builtIn(.focus), span: 4),
            WidgetSlot(descriptor: .builtIn(.notes), span: 4),
        ]
        slots = WidgetRowLayoutEngine.remove(id: WidgetDescriptor.builtIn(.focus).id, from: slots)
        expect(slots.map(\.span) == [6, 6], "Removing 1 of 3 resets to 6/6")
        slots = WidgetRowLayoutEngine.remove(id: WidgetDescriptor.builtIn(.weather).id, from: slots)
        expect(slots.map(\.span) == [12], "Removing 1 of 2 resets to 12")
    }

    static func resizingStepsAcrossValidLayoutsAndDividerDrag() {
        var two = [
            WidgetSlot(descriptor: .builtIn(.weather), span: 6),
            WidgetSlot(descriptor: .builtIn(.focus), span: 6),
        ]
        two = WidgetRowLayoutEngine.resize(two, at: 0, delta: 1)
        expect(two.map(\.span) == [8, 4], "2-card grow moves [6,6] -> [8,4]")
        two = WidgetRowLayoutEngine.resize(two, at: 0, delta: 1)
        expect(two.map(\.span) == [9, 3], "2-card grow moves [8,4] -> [9,3]")
        expect(!WidgetRowLayoutEngine.canGrow(two, at: 0), "Cannot grow past 9")
        expect(!WidgetRowLayoutEngine.canShrink(two, at: 1), "Cannot shrink past 3")

        var three = [
            WidgetSlot(descriptor: .builtIn(.weather), span: 4),
            WidgetSlot(descriptor: .builtIn(.focus), span: 4),
            WidgetSlot(descriptor: .builtIn(.notes), span: 4),
        ]
        three = WidgetRowLayoutEngine.resize(three, at: 0, delta: 1)
        expect(three.map(\.span) == [6, 3, 3], "3-card grow moves [4,4,4] -> [6,3,3]")

        let snapped = WidgetRowLayoutEngine.resizeDivider(three, leftIndex: 0, targetLeftSpan: 3.1)
        expect(snapped.map(\.span) == [3, 6, 3], "Divider drag keeps right outer card fixed ([3,6,3])")

        let four = WidgetRowLayoutEngine.equalSpans(count: 4).enumerated().map { idx, span in
            WidgetSlot(descriptor: .builtIn(BuiltInWidgetKind.allCases[idx]), span: span)
        }
        expect(!WidgetRowLayoutEngine.canGrow(four, at: 0), "4-card row is locked to 3/3/3/3")
    }

    static func reorderingAndMovingPreservePreferences() {
        let slots = [
            WidgetSlot(descriptor: .builtIn(.weather), span: 6, preferences: ["city": "Tokyo"]),
            WidgetSlot(descriptor: .builtIn(.flightTracker), span: 6, preferences: ["flightCode": "NH10"]),
        ]
        let reordered = WidgetRowLayoutEngine.reorder(slots, at: 0, delta: 1)
        expect(reordered[0].preferences["flightCode"] == "NH10", "Reorder preserves flight preference")
        expect(reordered[1].preferences["city"] == "Tokyo", "Reorder preserves weather preference")

        let moved = WidgetRowLayoutEngine.move(reordered, fromIndex: 1, toIndex: 0)
        expect(moved.first?.descriptor == .builtIn(.weather), "Move shifts item to target index")
    }

    static func visibleSlotsHideUnavailableWithoutMutatingStoredOrder() {
        let slots = [
            WidgetSlot(descriptor: .builtIn(.weather), span: 3),
            WidgetSlot(descriptor: .builtIn(.notes), span: 6),
            WidgetSlot(descriptor: .builtIn(.focus), span: 3),
        ]
        let filtered = WidgetRowLayoutEngine.visibleSlots(from: slots) { slot in
            slot.descriptor != .builtIn(.notes)
        }
        expect(filtered.count == 2, "Hidden slot filtered out")
        expect(filtered.map(\.span) == [6, 6], "Invalid filtered spans normalize cleanly to [6,6]")
        expect(slots.count == 3, "Original stored list stays intact")
    }

    static func slotCodingRoundTrip() {
        let input = [
            WidgetSlot(descriptor: .builtIn(.weather), span: 4, preferences: ["city": "London"]),
            WidgetSlot(descriptor: .extensionWidget(extensionName: "spotify", widgetName: "player"), span: 8),
        ]
        guard let data = try? JSONEncoder().encode(input),
            let decoded = try? JSONDecoder().decode([WidgetSlot].self, from: data)
        else {
            expect(false, "Slot round-trip encoding failed")
            return
        }
        expect(decoded == input, "Encoded and decoded WidgetSlot arrays match")
    }

    static func widgetStatusIconsAndHelpText() {
        expect(WidgetStatus.idlePlayback.icon == .play, "Idle playback uses leading play symbol")
        expect(WidgetStatus.loading("Weather").icon == .none, "Loading omits corner/play icon")
        let cornerStatuses: [WidgetStatus] = [
            .chooseCity, .noFlight, .flightOff, .calendarAccess, .noEvents,
            .noNotes, .noChats, .noExtensionContent, .missingPreferences,
            .retry("Weather unavailable")
        ]
        for status in cornerStatuses {
            expect(status.icon == .corner, "\(status.title) uses corner icon semantics")
        }
        expect(
            WidgetStatus.chooseCity.helpText == "Weather unavailable · Choose a city",
            "Help text joins title and detail")
        expect(WidgetStatus.noNotes.helpText == "No notes yet", "Help text omits nil detail")
    }
}
