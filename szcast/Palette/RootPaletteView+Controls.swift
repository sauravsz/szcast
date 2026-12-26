import SwiftUI

extension RootPaletteView {
    struct CompactNextMeetingPill: View {
        @Environment(AppCore.self) private var core
        @Environment(MeetingClock.self) private var clock
        @Environment(\.metrics) private var metrics
        let meeting: MeetingEvent

        var body: some View {
            let pill = UpcomingWindow.rowPill(
                for: meeting, now: clock.now, calendar: .current, locale: .current)
            Button {
                core.calendarCoordinator.activateMeeting(id: meeting.id)
            } label: {
                HStack(spacing: metrics.spacing.xs) {
                    CalendarBar(color: meeting.calendarColor)
                    Text(meeting.title)
                        .font(metrics.typography.rowTrailing.weight(.medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: metrics.scaled(120))
                    if let pill {
                        Text(pill.text)
                            .font(metrics.typography.rowTrailing.weight(.medium).monospacedDigit())
                            .foregroundStyle(pill.isImminent ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                    }
                }
                .padding(.horizontal, metrics.spacing.sm)
                .padding(.vertical, metrics.spacing.xs)
                .background(
                    Capsule().fill(Theme.Colors.controlSurface)
                )
            }
            .buttonStyle(.plain)
            .padding(.trailing, metrics.spacing.xs)
            .accessibilityLabel(meeting.title)
            .tooltip(meeting.title, alignment: .trailing, edge: .bottom)
        }
    }

    /// The footer's menu circle; hover lives here, so a sweep never re-renders the body.
    struct MenuCircleButton: View {
        let action: () -> Void
        @State private var hovered = false
        @Environment(\.metrics) private var metrics

        var body: some View {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().frame(width: 14, height: 1.5)
                    Capsule().frame(width: 8, height: 1.5)
                }
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: metrics.size.menuButton, height: metrics.size.menuButton)
                .background(Circle().fill(hovered ? Theme.Colors.rowHover : Color.clear))
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityLabel(String(localized: "Menu"))
            .frosted(in: Circle())
        }
    }

    /// Hover state lives here, so lighting the chevron never re-renders the header around it.
    struct HeaderBackButton: View {
        let label: String
        let help: String
        let action: () -> Void
        @State private var hovered = false
        @Environment(\.metrics) private var metrics
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button(action: action) {
                Image(systemName: "chevron.left")
                    .font(metrics.typography.headerIcon)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(hovered ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                    .frame(width: metrics.size.headerIconSlot)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: Theme.Duration.hover), value: hovered)
            .accessibilityLabel(label)
            .accessibilityHint(help)
            .tooltip(help, alignment: .leading, edge: .bottom)
        }
    }

    struct SnippetFolderBreadcrumbButton: View {
        let path: String
        let action: () -> Void
        @State private var hovered = false
        @Environment(\.metrics) private var metrics

        private var displayPath: String {
            path.split(separator: "/").joined(separator: " / ")
        }

        var body: some View {
            Button(action: action) {
                HStack(spacing: metrics.spacing.xs) {
                    Image(systemName: "folder.fill")
                        .font(metrics.typography.bar)
                        .accessibilityHidden(true)
                    Text(displayPath)
                        .font(metrics.typography.bar)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(hovered ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .padding(.horizontal, metrics.spacing.sm)
                .padding(.vertical, metrics.spacing.xs)
                .background(
                    Capsule()
                        .fill(hovered ? Theme.Colors.rowHover : Theme.Colors.controlSurface)
                )
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityLabel(displayPath)
            .accessibilityHint(String(localized: "Return to all snippets"))
            .tooltip(String(localized: "Return to all snippets"), edge: .bottom)
        }
    }

    struct EmojiAISearchButton: View {
        let isActive: Bool
        let isSearching: Bool
        let modelName: String?
        let action: () -> Void
        @Environment(\.metrics) private var metrics

        var body: some View {
            BarButton(chrome: .rounded, isSelected: isActive, action: action) {
                HStack(spacing: metrics.spacing.xs) {
                    if isSearching {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "sparkles")
                            .font(metrics.typography.bar)
                            .foregroundStyle(isActive ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                    }
                    Text(verbatim: "AI")
                        .font(metrics.typography.bar)
                        .foregroundStyle(isActive ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                    KeyCapChip(text: "⇥", style: .outline)
                        .accessibilityHidden(true)
                }
            }
            .tooltip(helpText, alignment: .trailing, edge: .bottom)
        }

        private var helpText: String {
            if let modelName {
                return String(localized: "Search with \(modelName)  ⇥")
            }
            return String(localized: "Search with AI  ⇥")
        }
    }
}
