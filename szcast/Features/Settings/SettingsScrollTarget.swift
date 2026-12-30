import SwiftUI

extension View {
    /// A pane's `Form`: lets a search result scroll one of its sections into view and pulse it.
    /// The pane names itself because both panes are briefly alive across a swap, and by then
    /// `navigation.tab` already reads as the incoming one.
    func settingsScrollTarget(_ tab: SettingsTab) -> some View {
        modifier(SettingsScrollTarget(tab: tab))
    }

    /// A `Section` with no header of its own: still somewhere a result can scroll to, with no pulse
    /// to paint. Every section that *has* a header uses `SettingsSectionHeader` instead.
    func settingsAnchor(_ anchor: SettingsAnchor) -> some View {
        id(SettingsTarget.section(anchor))
    }

    /// Highlights a row title inside a nested scroller that manages its own scroll identity.
    func settingsSearchPill(_ target: SettingsTarget) -> some View {
        modifier(SearchPillAppearance(target: target))
    }
}

/// The pulse a search result leaves on arrival: a pill behind the name it matched, and nothing else.
/// A `Form` applies a `.background` to a row's whole *content* box, so lighting the row or the
/// section paints ragged blocks around every label, button and footer paragraph in it.
private struct SearchPillAppearance: ViewModifier {
    let target: SettingsTarget
    @Environment(SettingsNavigationState.self) private var navigation

    func body(content: Content) -> some View {
        let isFlashing = navigation.flashing == target
        content
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, Theme.Spacing.xxs)
            .background(
                Capsule()
                    .fill(isFlashing ? Theme.Colors.settingsAccent.opacity(0.18) : .clear)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isFlashing ? Theme.Colors.settingsAccent.opacity(0.6) : .clear,
                        lineWidth: 1)
            )
            .shadow(color: isFlashing ? Theme.Colors.settingsAccent.opacity(0.4) : .clear, radius: 4)
            // Given back, so the pill's own padding can't shift the label off its row's edge.
            .padding(.horizontal, -Theme.Spacing.sm)
            .padding(.vertical, -Theme.Spacing.xxs)
    }
}

private struct SearchPill: ViewModifier {
    let target: SettingsTarget

    func body(content: Content) -> some View {
        content
            .modifier(SearchPillAppearance(target: target))
            .id(target)
    }
}

/// A `Section`'s name, and where a result that matched the whole group lands.
struct SettingsSectionHeader<Label: View>: View {
    @Environment(AppSettings.self) private var settings
    let anchor: SettingsAnchor
    @ViewBuilder var label: Label

    var body: some View {
        label
            .dashboardFont(size: max(settings.settingsRowTitleFontSize - 2, 11), weight: .semibold)
            .modifier(SearchPill(target: .section(anchor)))
    }
}

extension SettingsSectionHeader where Label == Text {
    /// The title comes from the anchor, so a section's name and its search breadcrumb are one string.
    init(_ anchor: SettingsAnchor) {
        self.init(anchor: anchor) { Text(anchor.title) }
    }
}

/// One setting's own name, in place of the `Text` a row's label would otherwise hold. This is what
/// a row-level search result scrolls to and lights up.
struct SettingsRowTitle: View {
    @Environment(AppSettings.self) private var settings
    let anchor: SettingsAnchor
    let title: String

    init(_ anchor: SettingsAnchor, _ title: LocalizedStringResource) {
        self.init(anchor, verbatim: title.resolved())
    }

    init(_ anchor: SettingsAnchor, verbatim title: String) {
        self.anchor = anchor
        self.title = title
    }

    var body: some View {
        Text(title)
            .dashboardFont(size: settings.settingsRowTitleFontSize)
            .modifier(SearchPill(target: .row(anchor, title)))
    }
}

private struct SettingsScrollTarget: ViewModifier {
    let tab: SettingsTab
    @Environment(SettingsNavigationState.self) private var navigation

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                // Keyed on the request, so a second jump cancels the first mid-pulse.
                .task(id: navigation.scrollRequest) { await reveal(with: proxy) }
        }
    }

    private func reveal(with proxy: ScrollViewProxy) async {
        guard let request = navigation.scrollRequest, request.target.tab == tab else { return }
        // Retry briefly while sub-tabs, disclosures, or newly mounted panes attach the target ID.
        let retryDelays: [Duration] = [
            .milliseconds(20), .milliseconds(40), .milliseconds(60), .milliseconds(60)
        ]
        await Task.yield()
        guard !Task.isCancelled, navigation.scrollRequest == request else { return }
        withAnimation(Motion.isEnabled ? .easeOut(duration: Theme.Duration.settingsReveal) : nil) {
            proxy.scrollTo(request.target, anchor: .center)
            navigation.beginFlash(request.target)
        }
        for delay in retryDelays {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, navigation.scrollRequest == request else { return }
            withAnimation(Motion.isEnabled ? .easeOut(duration: Theme.Duration.settingsReveal) : nil) {
                proxy.scrollTo(request.target, anchor: .center)
            }
        }
        // Cancelled means a later jump replaced this one, and it owns the light now.
        do {
            try await Task.sleep(for: .seconds(Theme.Duration.settingsFlash))
        } catch {
            return
        }
        withAnimation(Motion.isEnabled ? .easeOut(duration: Theme.Duration.settingsFlashOut) : nil) {
            navigation.endFlash(request.target)
        }
        // Released last: it keys this task, so clearing it earlier would cancel the reveal itself.
        navigation.clear(request)
    }
}
