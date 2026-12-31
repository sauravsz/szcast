import AppKit
import SwiftUI
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

/// Renders any of the 8 built-in Root Search widgets with adaptive span layouts and inline actions.
struct BuiltInWidgetCardView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(RootWidgetStore.self) private var widgetStore
    @Environment(NowPlayingService.self) private var nowPlaying
    @Environment(CalendarStore.self) private var calendarStore
    @Environment(MeetingClock.self) private var meetingClock
    @Environment(\.metrics) private var metrics

    let slot: WidgetSlot
    let kind: BuiltInWidgetKind
    let slotIndex: Int?
    let page: Int
    let isSelected: Bool
    let showSlotBadge: Bool
    let showItemBadges: Bool
    var bottomLeadingRadius: CGFloat?
    var bottomTrailingRadius: CGFloat?
    let onSetPage: (Int) -> Void
    let onConfigure: () -> Void
    let onActivateBuiltIn: () -> Void

    var body: some View {
        switch kind {
        case .weather:
            weatherCard
        case .mySchedule:
            myScheduleCard
        case .nextEvent:
            nextEventCard
        case .nowPlaying:
            nowPlayingCard
        case .focus:
            focusCard
        case .flightTracker:
            flightTrackerCard
        case .aiChatSessions:
            aiChatSessionsCard
        case .notes:
            notesCard
        }
    }

    // MARK: - Weather

    private var weatherCard: some View {
        let cityPref = widgetStore.preference("city", for: slot.id)
        let effectiveCity = cityPref.isEmpty ? settings.weatherDefaultCity : cityPref
        let weather = WeatherService.shared.widgetResult
        let missing = effectiveCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && WeatherService.shared.widgetMissingLocation

        return WidgetCardChrome(
            title: weather?.locationName ?? String(localized: "Weather"),
            symbolName: "cloud.sun.fill",
            span: slot.span,
            slotIndex: slotIndex,
            isSelected: isSelected,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onHeaderTap: onActivateBuiltIn
        ) { widthClass in
            if missing {
                WidgetPlaceholder(
                    status: .chooseCity,
                    buttonTitle: String(localized: "Choose City"),
                    action: onConfigure)
            } else if let weather {
                HStack(alignment: .center, spacing: metrics.spacing.md) {
                    VStack(alignment: .leading, spacing: metrics.scaled(2)) {
                        HStack(spacing: metrics.spacing.xs) {
                            Image(systemName: weather.symbolName)
                                .font(.system(size: metrics.scaled(18), weight: .medium))
                                .symbolRenderingMode(.multicolor)
                            Text(formattedTemperature(weather.currentTemp, fahrenheit: weather.isFahrenheit))
                                .font(.system(size: metrics.scaled(22), weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.Colors.textPrimary)
                        }
                        Text(weather.conditionText)
                            .font(metrics.typography.rowTrailing)
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                        Text(
                            """
                            H:\(formattedTemperature(weather.highTemp, fahrenheit: weather.isFahrenheit))  L:\
                            \(formattedTemperature(weather.lowTemp, fahrenheit: weather.isFahrenheit))
                            """
                        )
                        .font(.system(size: metrics.scaled(10)).monospacedDigit())
                        .foregroundStyle(Theme.Colors.textTertiary)
                    }
                    if widthClass != .compact, !weather.hourly.isEmpty {
                        Spacer(minLength: metrics.spacing.sm)
                        let hourCount = widthClass == .wide ? 5 : 3
                        HStack(spacing: metrics.spacing.sm) {
                            ForEach(Array(weather.hourly.prefix(hourCount).enumerated()), id: \.offset) { _, hour in
                                VStack(spacing: metrics.scaled(4)) {
                                    Text(hour.time)
                                        .font(.system(size: metrics.scaled(10)).monospacedDigit())
                                        .foregroundStyle(Theme.Colors.textTertiary)
                                    Image(systemName: hour.symbol)
                                        .font(.system(size: metrics.scaled(13)))
                                        .symbolRenderingMode(.multicolor)
                                    Text(formattedTemperature(hour.temperature, fahrenheit: weather.isFahrenheit))
                                        .font(.system(size: metrics.scaled(11), weight: .medium).monospacedDigit())
                                        .foregroundStyle(Theme.Colors.textPrimary)
                                }
                                .frame(minWidth: metrics.scaled(32))
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onActivateBuiltIn)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onActivateBuiltIn() }
            } else {
                WidgetPlaceholder(
                    status: .loading(String(localized: "Weather")),
                    buttonTitle: String(localized: "Refresh"),
                    action: {
                        _ = WeatherService.shared.resolveWidgetWeather(defaultCity: effectiveCity)
                    })
            }
        }
    }

    private func formattedTemperature(_ celsius: Double, fahrenheit: Bool) -> String {
        let value = fahrenheit ? (celsius * 9.0 / 5.0 + 32.0) : celsius
        return "\(Int(value.rounded()))°"
    }

    // MARK: - My Schedule

    private var myScheduleCard: some View {
        let agenda = core.calendarCoordinator.agenda
        let perPage = WidgetWidthClass(span: slot.span) == .compact ? 2 : 3
        let pageCount = max(1, Int(ceil(Double(agenda.count) / Double(perPage))))
        let clampedPage = min(max(0, page), pageCount - 1)
        let start = clampedPage * perPage
        let pageItems = agenda.isEmpty ? [] : Array(agenda[start..<min(agenda.count, start + perPage)])

        return WidgetCardChrome(
            title: String(localized: "My Schedule"),
            symbolName: "calendar",
            span: slot.span,
            slotIndex: slotIndex,
            pageCount: pageCount,
            currentPage: clampedPage,
            isSelected: isSelected,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onSelectPage: onSetPage,
            onHeaderTap: { core.calendarCoordinator.showSchedule() }
        ) { _ in
            if calendarStore.access != .granted {
                WidgetPlaceholder(
                    status: .calendarAccess,
                    buttonTitle: String(localized: "Enable"),
                    action: { core.calendarCoordinator.setCalendarEnabled(true) })
            } else if pageItems.isEmpty {
                WidgetPlaceholder(
                    status: .noEvents,
                    buttonTitle: String(localized: "Open Schedule"),
                    action: { core.calendarCoordinator.showSchedule() })
            } else {
                VStack(alignment: .leading, spacing: metrics.scaled(4)) {
                    ForEach(Array(pageItems.enumerated()), id: \.element.id) { index, event in
                        Button {
                            core.calendarCoordinator.activateMeeting(id: event.id)
                        } label: {
                            HStack(spacing: metrics.spacing.sm) {
                                CalendarBar(color: event.calendarColor)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(event.title)
                                        .font(.system(size: metrics.scaled(11.5), weight: .medium))
                                        .foregroundStyle(Theme.Colors.textPrimary)
                                        .lineLimit(1)
                                    Text(MeetingTimeFormat.range(of: event))
                                        .font(.system(size: metrics.scaled(10)).monospacedDigit())
                                        .foregroundStyle(Theme.Colors.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                                if showItemBadges {
                                    WidgetKeyBadge(label: "\(index + 1)")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Next Event

    private var nextEventCard: some View {
        let next = core.calendarCoordinator.cardedMeeting ?? core.calendarCoordinator.agenda.first
        return WidgetCardChrome(
            title: String(localized: "Next Event"),
            symbolName: "calendar.badge.clock",
            span: slot.span,
            slotIndex: slotIndex,
            isSelected: isSelected,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onHeaderTap: onActivateBuiltIn
        ) { widthClass in
            if calendarStore.access != .granted {
                WidgetPlaceholder(
                    status: .calendarAccess,
                    buttonTitle: String(localized: "Enable"),
                    action: { core.calendarCoordinator.setCalendarEnabled(true) })
            } else if let event = next {
                let pill = UpcomingWindow.rowPill(
                    for: event, now: meetingClock.now, calendar: .current, locale: .current)
                HStack(spacing: metrics.spacing.md) {
                    VStack(alignment: .leading, spacing: metrics.scaled(4)) {
                        HStack(spacing: metrics.spacing.xs) {
                            CalendarBar(color: event.calendarColor)
                            Text(event.title)
                                .font(.system(size: metrics.scaled(13), weight: .semibold))
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .lineLimit(2)
                        }
                        HStack(spacing: metrics.spacing.sm) {
                            Text(MeetingTimeFormat.range(of: event))
                                .font(.system(size: metrics.scaled(11)).monospacedDigit())
                                .foregroundStyle(Theme.Colors.textSecondary)
                            if let pill {
                                Text(pill.text)
                                    .font(.system(size: metrics.scaled(10.5), weight: .medium).monospacedDigit())
                                    .foregroundStyle(pill.isImminent ? .primary : .secondary)
                                    .padding(.horizontal, metrics.scaled(5))
                                    .padding(.vertical, metrics.scaled(1.5))
                                    .background(
                                        Capsule().fill(Theme.Colors.controlSurface)
                                    )
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    if event.link != nil && widthClass != .compact {
                        Button(String(localized: "Join")) {
                            core.calendarCoordinator.activateMeeting(id: event.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    core.calendarCoordinator.activateMeeting(id: event.id)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    core.calendarCoordinator.activateMeeting(id: event.id)
                }
            } else {
                WidgetPlaceholder(
                    status: .noEvents,
                    buttonTitle: String(localized: "Open Schedule"),
                    action: { core.calendarCoordinator.showSchedule() })
            }
        }
    }

    // MARK: - Now Playing

    private var nowPlayingCard: some View {
        let track = nowPlaying.currentTrack
        return WidgetCardChrome(
            title: track?.appName ?? String(localized: "Now Playing"),
            symbolName: "play.circle.fill",
            span: slot.span,
            slotIndex: slotIndex,
            isSelected: isSelected,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onHeaderTap: { nowPlaying.openPlayerApp() }
        ) { widthClass in
            if let track {
                VStack(alignment: .leading, spacing: metrics.scaled(6)) {
                    HStack(spacing: metrics.spacing.sm) {
                        nowPlayingArtwork(track: track)
                        VStack(alignment: .leading, spacing: metrics.scaled(1)) {
                            Text(track.title)
                                .font(.system(size: metrics.scaled(12.5), weight: .semibold))
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .lineLimit(1)
                            if let artist = track.artist, !artist.isEmpty {
                                Text(artist)
                                    .font(.system(size: metrics.scaled(11)))
                                    .foregroundStyle(Theme.Colors.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 2)
                        HStack(spacing: metrics.scaled(6)) {
                            Button {
                                nowPlaying.previousTrack()
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: metrics.scaled(11)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Previous track")

                            Button {
                                nowPlaying.togglePlayPause()
                            } label: {
                                Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: metrics.scaled(12)))
                                    .frame(width: metrics.scaled(22), height: metrics.scaled(22))
                                    .background(Circle().fill(Theme.Colors.controlSurface))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(track.isPlaying ? String(localized: "Pause") : String(localized: "Play"))

                            Button {
                                nowPlaying.nextTrack()
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: metrics.scaled(11)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Next track")
                        }
                    }

                    if track.duration != nil || widthClass != .compact {
                        NowPlayingProgressLeaf(track: track)
                    }
                }
            } else {
                WidgetPlaceholder(
                    status: .idlePlayback,
                    buttonTitle: String(localized: "Open Music"),
                    action: { nowPlaying.openPlayerApp() })
            }
        }
    }

    @ViewBuilder
    private func nowPlayingArtwork(track: NowPlayingTrack) -> some View {
        if let data = track.artworkData, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable().scaledToFill()
                .frame(width: metrics.scaled(36), height: metrics.scaled(36))
                .clipShape(RoundedRectangle(cornerRadius: metrics.radius.thumbnail, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: metrics.radius.thumbnail, style: .continuous)
                    .fill(Theme.Colors.controlSurface)
                Image(systemName: "music.note")
                    .font(.system(size: metrics.scaled(14)))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            .frame(width: metrics.scaled(36), height: metrics.scaled(36))
        }
    }

    // MARK: - Focus

    private var focusCard: some View {
        let coordinator = core.focusTimerCoordinator
        let subtitle: String = {
            switch coordinator.mode {
            case .work: return String(localized: "Focus")
            case .shortBreak: return String(localized: "Short Break")
            case .longBreak: return String(localized: "Long Break")
            }
        }()

        return WidgetCardChrome(
            title: String(localized: "Focus"),
            subtitle: subtitle,
            symbolName: coordinator.mode.sfSymbol,
            span: slot.span,
            slotIndex: slotIndex,
            isSelected: isSelected,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onHeaderTap: onActivateBuiltIn
        ) { _ in
            VStack(alignment: .leading, spacing: metrics.scaled(6)) {
                HStack(alignment: .center) {
                    Text(coordinator.formattedRemaining)
                        .font(.system(size: metrics.scaled(22), weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Spacer(minLength: 4)
                    HStack(spacing: metrics.spacing.xs) {
                        Button {
                            coordinator.toggle()
                        } label: {
                            Label(
                                coordinator.status == .running
                                    ? String(localized: "Pause")
                                    : (coordinator.status == .paused
                                        ? String(localized: "Resume")
                                        : String(localized: "Start")),
                                systemImage: coordinator.status == .running ? "pause.fill" : "play.fill"
                            )
                            .labelStyle(.iconOnly)
                            .frame(width: metrics.scaled(24), height: metrics.scaled(24))
                            .background(Circle().fill(Theme.Colors.controlSurface))
                        }
                        .buttonStyle(.plain)

                        if coordinator.status != .idle {
                            Button {
                                coordinator.reset()
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: metrics.scaled(11)))
                                    .frame(width: metrics.scaled(24), height: metrics.scaled(24))
                                    .background(Circle().fill(Theme.Colors.controlSurface))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Reset")
                        }
                    }
                }
                ProgressView(value: coordinator.progress)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
            }
        }
    }

    // MARK: - Flight Tracker

    private var flightTrackerCard: some View {
        let disabled = widgetStore.isDisabledCard(slot)
        let code = widgetStore.preference("flightCode", for: slot.id)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let flight = FlightTrackerService.shared.widgetResult

        return WidgetCardChrome(
            title: flight?.flightNumber ?? String(localized: "Flight Tracker"),
            subtitle: disabled ? String(localized: "Disabled") : flight?.airlineName,
            symbolName: "airplane",
            span: slot.span,
            slotIndex: slotIndex,
            isSelected: isSelected,
            isDisabled: disabled,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onHeaderTap: disabled
                ? {
                    core.settingsCoordinator.showSettings(
                        tab: .general,
                        revealing: .row(.generalCalculator, "Enable Flight Tracker"))
                }
                : onConfigure
        ) { widthClass in
            if disabled {
                WidgetPlaceholder(
                    status: .flightOff,
                    buttonTitle: String(localized: "Enable"),
                    action: {
                        core.settingsCoordinator.showSettings(
                            tab: .general,
                            revealing: .row(.generalCalculator, "Enable Flight Tracker"))
                    })
            } else if code.isEmpty {
                WidgetPlaceholder(
                    status: .noFlight,
                    buttonTitle: String(localized: "Add Flight"),
                    action: onConfigure)
            } else if let flight {
                VStack(alignment: .leading, spacing: metrics.scaled(5)) {
                    HStack {
                        Text("\(flight.departureAirport) → \(flight.arrivalAirport)")
                            .font(.system(size: metrics.scaled(15), weight: .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                        Spacer(minLength: 4)
                        Text(flight.status.title)
                            .font(.system(size: metrics.scaled(10.5), weight: .medium))
                            .foregroundStyle(flightStatusColor(flight.status))
                            .padding(.horizontal, metrics.scaled(5))
                            .padding(.vertical, metrics.scaled(1.5))
                            .background(Capsule().fill(Theme.Colors.controlSurface))
                    }
                    Text("\(flight.departureTime) – \(flight.arrivalTime)")
                        .font(.system(size: metrics.scaled(11)).monospacedDigit())
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                    if widthClass != .compact {
                        let gateSummary = [
                            flight.departureGate.map { "Dep Gate \($0)" },
                            flight.arrivalGate.map { "Arr Gate \($0)" },
                        ].compactMap { $0 }.joined(separator: " • ")
                        if !gateSummary.isEmpty {
                            Text(gateSummary)
                                .font(.system(size: metrics.scaled(10)))
                                .foregroundStyle(Theme.Colors.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onActivateBuiltIn)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onActivateBuiltIn() }
            } else {
                WidgetPlaceholder(
                    status: .loading(String(localized: "Looking up flight…"), detail: code),
                    buttonTitle: String(localized: "Change"),
                    action: onConfigure)
            }
        }
    }

    private func flightStatusColor(_ status: FlightStatus) -> Color {
        switch status {
        case .active, .landed: return .green
        case .delayed: return .orange
        case .cancelled: return .red
        case .scheduled, .unknown: return Theme.Colors.textSecondary
        }
    }

    // MARK: - AI Chat: Sessions

    private var aiChatSessionsCard: some View {
        let items = aiSessionDisplayItems()
        let perPage = WidgetWidthClass(span: slot.span) == .compact ? 2 : 3
        let pageCount = max(1, Int(ceil(Double(items.count) / Double(perPage))))
        let clampedPage = min(max(0, page), pageCount - 1)
        let start = clampedPage * perPage
        let pageItems = items.isEmpty ? [] : Array(items[start..<min(items.count, start + perPage)])

        return WidgetCardChrome(
            title: String(localized: "AI Chat: Sessions"),
            symbolName: "bubble.left.and.bubble.right.fill",
            span: slot.span,
            slotIndex: slotIndex,
            pageCount: pageCount,
            currentPage: clampedPage,
            isSelected: isSelected,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onSelectPage: onSetPage,
            onHeaderTap: {
                core.aiChatCoordinator.showWindow(captureSelection: false)
            }
        ) { _ in
            if pageItems.isEmpty {
                WidgetPlaceholder(
                    status: .noChats,
                    buttonTitle: String(localized: "New Chat"),
                    action: {
                        core.aiChatCoordinator.newChat()
                        core.aiChatCoordinator.showWindow(captureSelection: false)
                    })
            } else {
                VStack(alignment: .leading, spacing: metrics.scaled(4)) {
                    ForEach(Array(pageItems.enumerated()), id: \.element.id) { index, item in
                        Button {
                            core.paletteCoordinator.hidePalette(restoreFocus: false)
                            core.aiChatCoordinator.openChat(id: item.id)
                            core.aiChatCoordinator.showWindow(captureSelection: false)
                        } label: {
                            HStack(spacing: metrics.spacing.sm) {
                                Circle()
                                    .fill(item.indicatorColor)
                                    .frame(width: metrics.scaled(6), height: metrics.scaled(6))
                                Text(item.title)
                                    .font(.system(size: metrics.scaled(11.5), weight: .medium))
                                    .foregroundStyle(Theme.Colors.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                if let statusLabel = item.statusLabel {
                                    Text(statusLabel)
                                        .font(.system(size: metrics.scaled(9.5)))
                                        .foregroundStyle(Theme.Colors.textSecondary)
                                }
                                if showItemBadges {
                                    WidgetKeyBadge(label: "\(index + 1)")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private struct AISessionRowItem: Identifiable {
        let id: UUID
        let title: String
        let statusLabel: String?
        let indicatorColor: Color
    }

    private func aiSessionDisplayItems() -> [AISessionRowItem] {
        var rows: [AISessionRowItem] = []
        var seen: Set<UUID> = []

        for live in core.aiChats.live where !live.session.messages.isEmpty || live.isStreaming {
            guard seen.insert(live.session.id).inserted else { continue }
            let needsAttention = live.agentPendingQuestion != nil
            rows.append(
                AISessionRowItem(
                    id: live.session.id,
                    title: live.session.title,
                    statusLabel: needsAttention
                        ? String(localized: "Needs attention")
                        : (live.isStreaming ? String(localized: "Working") : nil),
                    indicatorColor: needsAttention
                        ? .orange
                        : (live.isStreaming ? .green : Theme.Colors.textTertiary)))
        }

        for conv in core.chatHistory.conversations.pinnedFirst where seen.insert(conv.id).inserted {
            rows.append(
                AISessionRowItem(
                    id: conv.id,
                    title: conv.displayTitle,
                    statusLabel: conv.isPinned ? String(localized: "Pinned") : nil,
                    indicatorColor: conv.isPinned ? .accentColor : Theme.Colors.textTertiary.opacity(0.6)))
        }
        return rows
    }

    // MARK: - Notes

    private var notesCard: some View {
        let pair = core.notesCoordinator.widgetNotes()
        let combined: [(summary: NoteSummary, pinned: Bool)] =
            pair.pinned.map { ($0, true) } + pair.recent.map { ($0, false) }
        let perPage = WidgetWidthClass(span: slot.span) == .compact ? 2 : 3
        let pageCount = max(1, Int(ceil(Double(combined.count) / Double(perPage))))
        let clampedPage = min(max(0, page), pageCount - 1)
        let start = clampedPage * perPage
        let pageItems = combined.isEmpty ? [] : Array(combined[start..<min(combined.count, start + perPage)])

        return WidgetCardChrome(
            title: String(localized: "Notes"),
            symbolName: "note.text",
            span: slot.span,
            slotIndex: slotIndex,
            pageCount: pageCount,
            currentPage: clampedPage,
            isSelected: isSelected,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onSelectPage: onSetPage,
            onHeaderTap: { core.notesCoordinator.toggle() }
        ) { _ in
            if pageItems.isEmpty {
                WidgetPlaceholder(
                    status: .noNotes,
                    buttonTitle: String(localized: "New Note"),
                    action: { core.notesCoordinator.createNote() })
            } else {
                VStack(alignment: .leading, spacing: metrics.scaled(4)) {
                    ForEach(Array(pageItems.enumerated()), id: \.element.summary.id) { index, item in
                        Button {
                            core.paletteCoordinator.hidePalette(restoreFocus: false)
                            core.notesCoordinator.open(item.summary.id)
                        } label: {
                            HStack(spacing: metrics.spacing.sm) {
                                Image(systemName: item.pinned ? "pin.fill" : "doc.text")
                                    .font(.system(size: metrics.scaled(10)))
                                    .foregroundStyle(item.pinned ? Color.accentColor : Theme.Colors.textTertiary)
                                Text(item.summary.displayTitle)
                                    .font(.system(size: metrics.scaled(11.5), weight: .medium))
                                    .foregroundStyle(Theme.Colors.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                if showItemBadges {
                                    WidgetKeyBadge(label: "\(index + 1)")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

}

/// Leaf-isolated `TimelineView` so Now Playing updates only its progress bar every second while playing.
private struct NowPlayingProgressLeaf: View {
    @Environment(\.metrics) private var metrics
    let track: NowPlayingTrack

    var body: some View {
        TimelineView(.periodic(from: .now, by: track.isPlaying ? 1 : 60)) { context in
            let position = track.interpolatedPosition(at: context.date)
            VStack(spacing: metrics.scaled(2)) {
                if let duration = track.duration, duration > 0 {
                    ProgressView(value: min(position, duration), total: duration)
                        .progressViewStyle(.linear)
                        .tint(Theme.Colors.textSecondary)
                    HStack {
                        Text(WidgetDurationFormat.clock(position))
                        Spacer(minLength: 2)
                        Text(WidgetDurationFormat.clock(duration))
                    }
                    .font(.system(size: metrics.scaled(9.5)).monospacedDigit())
                    .foregroundStyle(Theme.Colors.textTertiary)
                }
            }
        }
    }
}
