import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Horizontal proportional 12-unit Root Search widget row with divider resizing, drag reordering,
/// keyboard selection, and shortcut badge overlays.
struct WidgetRowView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(RootWidgetStore.self) private var widgetStore
    @Environment(ExtensionManager.self) private var extensions
    @Environment(ExtensionWidgetManager.self) private var widgetManager
    @Environment(\.metrics) private var metrics

    let slots: [WidgetSlot]
    var compact: Bool = false
    let selectedIndex: Int?
    let pagesByID: [String: Int]
    let showSlotBadges: Bool
    let showItemBadgesForSelected: Bool
    let onSelectSlot: (Int) -> Void
    let onSetPage: (String, Int) -> Void
    let onConfigureSlot: (WidgetSlot) -> Void
    let onShowError: (String, String) -> Void
    var onRightClickSlot: ((Int) -> Void)? = nil

    @State private var draggedSlotID: String?
    @State private var dragStartSpans: (leftID: String, leftSpan: Double, rightSpan: Double)?

    var body: some View {
        let gutter = WidgetCardMetrics.gutterWidth(metrics: metrics)
        let cardHeight = WidgetCardMetrics.cardHeight(metrics: metrics)

        GeometryReader { geo in
            let count = slots.count
            let totalGutter = CGFloat(max(0, count - 1)) * gutter
            let usableWidth = max(0, geo.size.width - totalGutter)
            let totalUnits = CGFloat(max(WidgetRowLayoutEngine.totalUnits, slots.map(\.span).reduce(0, +)))

            HStack(spacing: 0) {
                ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                    let width = usableWidth * (CGFloat(slot.span) / totalUnits)

                    cardView(for: slot, at: index)
                        .frame(width: width, height: cardHeight)
                        .onDrag {
                            draggedSlotID = slot.id
                            return NSItemProvider(object: slot.id as NSString)
                        }
                        .onDrop(of: [UTType.utf8PlainText], isTargeted: nil) { _ in
                            guard let sourceID = draggedSlotID, sourceID != slot.id else {
                                draggedSlotID = nil
                                return false
                            }
                            widgetStore.move(fromID: sourceID, toID: slot.id)
                            if let newIndex = widgetStore.visibleSlots().firstIndex(where: { $0.id == sourceID }) {
                                onSelectSlot(newIndex)
                            }
                            draggedSlotID = nil
                            return true
                        }

                    if index + 1 < count {
                        let rightSlot = slots[index + 1]
                        WidgetDividerHandle(
                            gutter: gutter,
                            height: cardHeight,
                            onDragChanged: { translationX in
                                if dragStartSpans?.leftID != slot.id {
                                    dragStartSpans = (slot.id, Double(slot.span), Double(rightSlot.span))
                                }
                                guard let snapshot = dragStartSpans else { return }
                                let deltaUnits = (Double(translationX) / Double(max(usableWidth, 1)))
                                    * Double(WidgetRowLayoutEngine.totalUnits)
                                let combined = snapshot.leftSpan + snapshot.rightSpan
                                let clampedTarget = min(max(3.0, snapshot.leftSpan + deltaUnits), combined - 3.0)
                                widgetStore.resizeDivider(leftID: slot.id, targetLeftSpan: clampedTarget)
                            },
                            onDragEnded: {
                                dragStartSpans = nil
                            }
                        )
                    }
                }
            }
            .coordinateSpace(name: "widgetRow")
        }
        .frame(height: cardHeight)
    }

    @ViewBuilder
    private func cardView(for slot: WidgetSlot, at index: Int) -> some View {
        let isSelected = selectedIndex == index
        let page = pagesByID[slot.id] ?? 0
        let showItems = isSelected && showItemBadgesForSelected
        let outerRadius = compact ? max(
            WidgetCardMetrics.cornerRadius(metrics: metrics),
            metrics.radius.panel - metrics.spacing.md
        ) : nil
        let bottomLeading = index == 0 ? outerRadius : nil
        let bottomTrailing = index == slots.count - 1 ? outerRadius : nil

        Group {
            switch slot.descriptor {
            case .builtIn(let kind):
                BuiltInWidgetCardView(
                    slot: slot,
                    kind: kind,
                    slotIndex: index,
                    page: page,
                    isSelected: isSelected,
                    showSlotBadge: showSlotBadges,
                    showItemBadges: showItems,
                    bottomLeadingRadius: bottomLeading,
                    bottomTrailingRadius: bottomTrailing,
                    onSetPage: { onSetPage(slot.id, $0) },
                    onConfigure: { onConfigureSlot(slot) },
                    onActivateBuiltIn: {
                        onSelectSlot(index)
                        WidgetActionPanelBuilder.activatePrimaryAction(
                            slot: slot,
                            page: page,
                            itemIndex: nil,
                            core: core,
                            widgetManager: widgetManager,
                            onConfigure: { onConfigureSlot(slot) },
                            onShowError: { onShowError(slotTitle(slot), $0) })
                    })

            case .extensionWidget(let extensionName, let widgetName):
                ExtensionWidgetCardView(
                    slot: slot,
                    extensionName: extensionName,
                    widgetName: widgetName,
                    slotIndex: index,
                    page: page,
                    isSelected: isSelected,
                    showSlotBadge: showSlotBadges,
                    showItemBadges: showItems,
                    bottomLeadingRadius: bottomLeading,
                    bottomTrailingRadius: bottomTrailing,
                    onSetPage: { onSetPage(slot.id, $0) },
                    onConfigure: { onConfigureSlot(slot) },
                    onShowError: { message in onShowError(slotTitle(slot), message) },
                    onPrimaryActionFallback: {
                        onSelectSlot(index)
                    })
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                onSelectSlot(index)
            }
        )
        .onRightClick {
            onSelectSlot(index)
            onRightClickSlot?(index)
        }
    }

    private func slotTitle(_ slot: WidgetSlot) -> String {
        switch slot.descriptor {
        case .builtIn(let kind):
            return kind.title
        case .extensionWidget(let ext, let widget):
            return extensions.extensionNamed(ext)?.widget(named: widget)?.title ?? widget
        }
    }
}

private struct WidgetDividerHandle: View {
    let gutter: CGFloat
    let height: CGFloat
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        ZStack {
            Rectangle().fill(Color.clear)
            if isHovering || isDragging {
                Capsule()
                    .fill(isDragging ? Color.accentColor : Theme.Colors.border)
                    .frame(width: 2.5, height: min(44, height * 0.45))
            }
        }
        .frame(width: gutter, height: height)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("widgetRow"))
                .onChanged { value in
                    isDragging = true
                    onDragChanged(value.translation.width)
                }
                .onEnded { _ in
                    isDragging = false
                    onDragEnded()
                }
        )
    }
}

/// Builds `PopoverMenuContent` (`⌘K` Action Panel) and executes keyboard shortcuts (`↵`, `⌘1–0`,
/// `⌥⌘←/→`, `⌘+/−`, `⌃X`, `⇧⌘,`) consistently for both built-in and extension widgets.
@MainActor
enum WidgetActionPanelBuilder {
    static func menuContent(
        for slot: WidgetSlot,
        index: Int,
        page: Int,
        core: AppCore,
        widgetStore: RootWidgetStore,
        extensions: ExtensionManager,
        widgetManager: ExtensionWidgetManager,
        onConfigure: @escaping () -> Void,
        onShowError: @escaping (String) -> Void
    ) -> PopoverMenuContent {
        var items: [PopoverMenuItem] = []

        switch slot.descriptor {
        case .builtIn(let kind):
            items.append(contentsOf: builtInActions(
                kind: kind, slot: slot, core: core, onConfigure: onConfigure))
        case .extensionWidget(let extensionName, let widgetName):
            let widgetTitle = extensions.extensionNamed(extensionName)?.widget(named: widgetName)?.title ?? widgetName
            items.append(contentsOf: extensionActions(
                slot: slot,
                title: widgetTitle,
                widgetManager: widgetManager,
                onShowError: onShowError))
        }

        let layoutSectionTitle = String(localized: "Widget Layout")
        items.append(
            PopoverMenuItem(
                title: String(localized: "Configure Widget"),
                systemImage: "slider.horizontal.3",
                sectionTitle: layoutSectionTitle,
                startsSection: true,
                shortcut: "⇧⌘,",
                action: onConfigure))

        if widgetStore.canMove(id: slot.id, delta: -1) {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Move Left"),
                    systemImage: "arrow.left",
                    shortcut: "⌥⌘←",
                    action: { widgetStore.reorder(id: slot.id, delta: -1) }))
        }
        if widgetStore.canMove(id: slot.id, delta: 1) {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Move Right"),
                    systemImage: "arrow.right",
                    shortcut: "⌥⌘→",
                    action: { widgetStore.reorder(id: slot.id, delta: 1) }))
        }
        if widgetStore.canGrow(id: slot.id) {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Make Larger"),
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    shortcut: "⌘+",
                    action: { widgetStore.resize(id: slot.id, delta: 1) }))
        }
        if widgetStore.canShrink(id: slot.id) {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Make Smaller"),
                    systemImage: "arrow.down.right.and.arrow.up.left",
                    shortcut: "⌘-",
                    action: { widgetStore.resize(id: slot.id, delta: -1) }))
        }

        items.append(
            PopoverMenuItem(
                title: String(localized: "Manage Widgets…"),
                systemImage: "square.grid.2x2",
                startsSection: true,
                action: {
                    core.paletteCoordinator.hidePalette(restoreFocus: false)
                    core.settingsCoordinator.showManageWidgets(configuring: nil)
                }))

        items.append(
            PopoverMenuItem(
                title: String(localized: "Hide Widgets"),
                systemImage: "eye.slash",
                action: { widgetStore.setWidgetsEnabled(false) }))

        items.append(
            PopoverMenuItem(
                title: String(localized: "Remove Widget"),
                systemImage: "trash",
                shortcut: "⌃X",
                isDestructive: true,
                action: { widgetStore.remove(id: slot.id) }))

        let header = slotHeaderTitle(slot: slot, extensions: extensions)
        return PopoverMenuContent(header: header, items: items)
    }

    static func activatePrimaryAction(
        slot: WidgetSlot,
        page: Int,
        itemIndex: Int?,
        core: AppCore,
        widgetManager: ExtensionWidgetManager,
        onConfigure: @escaping () -> Void,
        onShowError: @escaping (String) -> Void
    ) {
        switch slot.descriptor {
        case .builtIn(let kind):
            activateBuiltIn(
                kind: kind, slot: slot, page: page, itemIndex: itemIndex,
                core: core, onConfigure: onConfigure)
        case .extensionWidget:
            if let root = widgetManager.renderTree(for: slot.id)?.activeRoot {
                if let itemIndex {
                    let perPage = extensionItemsPerPage(root: root, span: slot.span)
                    let targetIdx = page * perPage + itemIndex
                    let itemNodes = extensionSelectableItems(in: root)
                    if let targetNode = itemNodes[safe: targetIdx],
                        let panel = targetNode.node("actions"),
                        let handlerID = ExtensionWidgetCardView.flattenedActions(in: panel)
                            .compactMap({ $0.handler("onAction") }).first
                    {
                        widgetManager.dispatchAction(widgetID: slot.id, handlerID: handlerID)
                        return
                    }
                }
                if let panel = root.node("actions"),
                    let handlerID = ExtensionWidgetCardView.flattenedActions(in: panel)
                        .compactMap({ $0.handler("onAction") }).first
                {
                    widgetManager.dispatchAction(widgetID: slot.id, handlerID: handlerID)
                    return
                }
            }
            if case .failed(let message) = widgetManager.status(for: slot.id) {
                onShowError(message)
            } else {
                widgetManager.refresh(widgetID: slot.id, forceRestart: true)
            }
        }
    }

    // MARK: - Private Action Builders

    private static func builtInActions(
        kind: BuiltInWidgetKind,
        slot: WidgetSlot,
        core: AppCore,
        onConfigure: @escaping () -> Void
    ) -> [PopoverMenuItem] {
        switch kind {
        case .weather:
            return [
                PopoverMenuItem(
                    title: String(localized: "Refresh Weather"),
                    systemImage: "arrow.clockwise",
                    shortcut: "⌘R",
                    action: {
                        let cityPref = core.rootWidgetStore.preference("city", for: slot.id)
                        let city = cityPref.isEmpty ? core.settings.weatherDefaultCity : cityPref
                        _ = WeatherService.shared.resolveWidgetWeather(defaultCity: city)
                    }),
                PopoverMenuItem(
                    title: String(localized: "Change City…"),
                    systemImage: "mappin.and.ellipse",
                    action: onConfigure),
            ]
        case .mySchedule:
            return [
                PopoverMenuItem(
                    title: String(localized: "Open My Schedule"),
                    systemImage: "calendar",
                    shortcut: "↵",
                    action: { core.calendarCoordinator.showSchedule() }),
                PopoverMenuItem(
                    title: String(localized: "Create Event"),
                    systemImage: "calendar.badge.plus",
                    action: { core.calendarCoordinator.createEvent() }),
            ]
        case .nextEvent:
            return [
                PopoverMenuItem(
                    title: String(localized: "Join Next Meeting"),
                    systemImage: "video",
                    shortcut: "↵",
                    action: { core.calendarCoordinator.joinNextMeeting() }),
                PopoverMenuItem(
                    title: String(localized: "Copy Meeting Link"),
                    systemImage: "link",
                    shortcut: "⇧⌘C",
                    action: { core.calendarCoordinator.copyNextMeetingLink() }),
                PopoverMenuItem(
                    title: String(localized: "Open in Calendar"),
                    systemImage: "calendar",
                    action: { core.calendarCoordinator.openNextMeetingInCalendar() }),
            ]
        case .nowPlaying:
            let playing = core.nowPlayingService.currentTrack?.isPlaying == true
            return [
                PopoverMenuItem(
                    title: playing ? String(localized: "Pause") : String(localized: "Play"),
                    systemImage: playing ? "pause.fill" : "play.fill",
                    shortcut: "Space",
                    action: { core.nowPlayingService.togglePlayPause() }),
                PopoverMenuItem(
                    title: String(localized: "Next Track"),
                    systemImage: "forward.fill",
                    action: { core.nowPlayingService.nextTrack() }),
                PopoverMenuItem(
                    title: String(localized: "Previous Track"),
                    systemImage: "backward.fill",
                    action: { core.nowPlayingService.previousTrack() }),
                PopoverMenuItem(
                    title: String(localized: "Open Player"),
                    systemImage: "music.note",
                    action: { core.nowPlayingService.openPlayerApp() }),
            ]
        case .focus:
            let status = core.focusTimerCoordinator.status
            var list = [
                PopoverMenuItem(
                    title: status == .running
                        ? String(localized: "Pause Timer")
                        : (status == .paused ? String(localized: "Resume Timer") : String(localized: "Start Focus Session")),
                    systemImage: status == .running ? "pause.fill" : "play.fill",
                    shortcut: "↵",
                    action: { core.focusTimerCoordinator.toggle() }),
            ]
            if status != .idle {
                list.append(
                    PopoverMenuItem(
                        title: String(localized: "Reset Timer"),
                        systemImage: "arrow.counterclockwise",
                        action: { core.focusTimerCoordinator.reset() }))
            }
            list.append(
                PopoverMenuItem(
                    title: String(localized: "Open Focus Timer"),
                    systemImage: "timer",
                    action: { core.paletteCoordinator.navigate(to: .focusTimer) }))
            return list
        case .flightTracker:
            if core.rootWidgetStore.isDisabledCard(slot) {
                return [
                    PopoverMenuItem(
                        title: String(localized: "Open Calculator Settings"),
                        systemImage: "gearshape",
                        shortcut: "↵",
                        action: {
                            core.paletteCoordinator.hidePalette(restoreFocus: false)
                            core.settingsCoordinator.showSettings(
                                tab: .general,
                                revealing: .row(.generalCalculator, "Enable Flight Tracker"))
                        })
                ]
            }
            return [
                PopoverMenuItem(
                    title: String(localized: "Set Flight Number…"),
                    systemImage: "airplane",
                    shortcut: "↵",
                    action: onConfigure),
                PopoverMenuItem(
                    title: String(localized: "Refresh Flight"),
                    systemImage: "arrow.clockwise",
                    shortcut: "⌘R",
                    action: {
                        let code = core.rootWidgetStore.preference("flightCode", for: slot.id)
                        _ = FlightTrackerService.shared.resolveWidgetFlight(code: code)
                    }),
            ]
        case .aiChatSessions:
            return [
                PopoverMenuItem(
                    title: String(localized: "New AI Chat"),
                    systemImage: "square.and.pencil",
                    shortcut: "↵",
                    action: {
                        core.paletteCoordinator.hidePalette(restoreFocus: false)
                        core.aiChatCoordinator.newChat()
                        core.aiChatCoordinator.showWindow(captureSelection: false)
                    }),
                PopoverMenuItem(
                    title: String(localized: "Open AI Chat"),
                    systemImage: "bubble.left.and.bubble.right",
                    action: {
                        core.paletteCoordinator.hidePalette(restoreFocus: false)
                        core.aiChatCoordinator.showWindow(captureSelection: false)
                    }),
            ]
        case .notes:
            return [
                PopoverMenuItem(
                    title: String(localized: "New Note"),
                    systemImage: "square.and.pencil",
                    shortcut: "↵",
                    action: {
                        core.paletteCoordinator.hidePalette(restoreFocus: false)
                        core.notesCoordinator.createNote()
                    }),
                PopoverMenuItem(
                    title: String(localized: "Open Daily Note"),
                    systemImage: "calendar.day.timeline.left",
                    action: {
                        core.paletteCoordinator.hidePalette(restoreFocus: false)
                        core.notesCoordinator.openDailyNote()
                    }),
                PopoverMenuItem(
                    title: String(localized: "Toggle Notes Window"),
                    systemImage: "note.text",
                    action: {
                        core.paletteCoordinator.hidePalette(restoreFocus: false)
                        core.notesCoordinator.toggle()
                    }),
            ]
        }
    }

    private static func extensionActions(
        slot: WidgetSlot,
        title: String,
        widgetManager: ExtensionWidgetManager,
        onShowError: @escaping (String) -> Void
    ) -> [PopoverMenuItem] {
        var items: [PopoverMenuItem] = []

        if let root = widgetManager.renderTree(for: slot.id)?.activeRoot,
            let panel = root.node("actions")
        {
            for actionNode in ExtensionWidgetCardView.flattenedActions(in: panel) {
                let actionTitle = actionNode.string("title") ?? "Action"
                let handlerID = actionNode.handler("onAction")
                let destructive = actionNode.string("style") == "destructive"
                items.append(
                    PopoverMenuItem(
                        title: actionTitle,
                        systemImage: destructive ? "trash" : "bolt",
                        isDestructive: destructive,
                        action: {
                            if let handlerID {
                                widgetManager.dispatchAction(widgetID: slot.id, handlerID: handlerID)
                            }
                        }))
            }
        }

        if case .failed(let message) = widgetManager.status(for: slot.id) {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Show Widget Error"),
                    systemImage: "exclamationmark.triangle",
                    startsSection: !items.isEmpty,
                    action: { onShowError(message) }))
        }

        items.append(
            PopoverMenuItem(
                title: String(localized: "Refresh \(title)"),
                systemImage: "arrow.clockwise",
                startsSection: !items.isEmpty,
                shortcut: "⌘R",
                action: { widgetManager.refresh(widgetID: slot.id, forceRestart: true) }))
        return items
    }

    private static func activateBuiltIn(
        kind: BuiltInWidgetKind,
        slot: WidgetSlot,
        page: Int,
        itemIndex: Int?,
        core: AppCore,
        onConfigure: @escaping () -> Void
    ) {
        let widthClass = WidgetWidthClass(span: slot.span)
        switch kind {
        case .weather:
            let cityPref = core.rootWidgetStore.preference("city", for: slot.id)
            let city = cityPref.isEmpty ? core.settings.weatherDefaultCity : cityPref
            if city.isEmpty && WeatherService.shared.widgetMissingLocation {
                onConfigure()
            } else {
                _ = WeatherService.shared.resolveWidgetWeather(defaultCity: city)
            }
        case .mySchedule:
            let perPage = widthClass == .compact ? 2 : 3
            let agenda = core.calendarCoordinator.agenda
            if let itemIndex, let event = agenda[safe: page * perPage + itemIndex] {
                core.calendarCoordinator.activateMeeting(id: event.id)
            } else {
                core.calendarCoordinator.showSchedule()
            }
        case .nextEvent:
            if core.calendarStore.access != .granted {
                core.calendarCoordinator.setCalendarEnabled(true)
            } else if let event = core.calendarCoordinator.cardedMeeting ?? core.calendarCoordinator.agenda.first {
                core.calendarCoordinator.activateMeeting(id: event.id)
            } else {
                core.calendarCoordinator.showSchedule()
            }
        case .nowPlaying:
            if core.nowPlayingService.currentTrack != nil {
                core.nowPlayingService.togglePlayPause()
            } else {
                core.nowPlayingService.openPlayerApp()
            }
        case .focus:
            core.focusTimerCoordinator.toggle()
        case .flightTracker:
            if core.rootWidgetStore.isDisabledCard(slot) {
                core.paletteCoordinator.hidePalette(restoreFocus: false)
                core.settingsCoordinator.showSettings(
                    tab: .general,
                    revealing: .row(.generalCalculator, "Enable Flight Tracker"))
            } else {
                let code = core.rootWidgetStore.preference("flightCode", for: slot.id)
                if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    onConfigure()
                } else {
                    _ = FlightTrackerService.shared.resolveWidgetFlight(code: code)
                }
            }
        case .aiChatSessions:
            let perPage = widthClass == .compact ? 2 : 3
            let allChats = core.chatHistory.conversations.pinnedFirst
            if let itemIndex, let target = allChats[safe: page * perPage + itemIndex] {
                core.paletteCoordinator.hidePalette(restoreFocus: false)
                core.aiChatCoordinator.openChat(id: target.id)
                core.aiChatCoordinator.showWindow(captureSelection: false)
            } else {
                core.paletteCoordinator.hidePalette(restoreFocus: false)
                core.aiChatCoordinator.showWindow(captureSelection: false)
            }
        case .notes:
            let perPage = widthClass == .compact ? 2 : 3
            let pair = core.notesCoordinator.widgetNotes()
            let combined = pair.pinned + pair.recent
            if let itemIndex, let target = combined[safe: page * perPage + itemIndex] {
                core.paletteCoordinator.hidePalette(restoreFocus: false)
                core.notesCoordinator.open(target.id)
            } else {
                core.paletteCoordinator.hidePalette(restoreFocus: false)
                core.notesCoordinator.toggle()
            }
        }
    }

    private static func extensionItemsPerPage(root: RenderNode, span: Int) -> Int {
        let widthClass = WidgetWidthClass(span: span)
        switch root.type {
        case "Widget.Charts": return 1
        case "Widget.Gauges", "Widget.Stats": return widthClass == .compact ? 2 : (widthClass == .medium ? 3 : 4)
        case "Widget.List":
            return root.string("layout") == "rows" ? 3 : (widthClass == .compact ? 2 : (widthClass == .medium ? 4 : 6))
        default: return 1
        }
    }

    private static func extensionSelectableItems(in root: RenderNode) -> [RenderNode] {
        root.children.filter {
            $0.type == "Widget.Charts.Item"
                || $0.type == "Widget.Gauges.Item"
                || $0.type == "Widget.List.Item"
                || $0.type == "Widget.Stats.Item"
        }
    }

    private static func slotHeaderTitle(slot: WidgetSlot, extensions: ExtensionManager) -> String {
        switch slot.descriptor {
        case .builtIn(let kind):
            return kind.title
        case .extensionWidget(let ext, let widget):
            return extensions.extensionNamed(ext)?.widget(named: widget)?.title ?? widget
        }
    }
}
