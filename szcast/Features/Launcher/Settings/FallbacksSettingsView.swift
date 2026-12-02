import SwiftUI

struct FallbacksSectionContent: View {
    @Environment(AppCore.self) private var core
    /// Observed so a reorder or a checkbox redraws the list under the button that moved it.
    @Environment(FallbackStore.self) private var store

    private var fallbacks: [Fallback] { core.fallbackCoordinator.available }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardAnchorHeader(anchor: .generalFallbacks, trailingText: "\(fallbacks.count)")

            DashboardSettingsCard(
                footer: "Shown below every search as “Use … with”. Includes quicklinks with an {argument}."
            ) {
                let fallbacks = fallbacks
                if fallbacks.isEmpty {
                    Text("Nothing to offer — their features are off.")
                        .dashboardFont(size: 13)
                        .foregroundStyle(DashboardPalette.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                } else {
                    ForEach(Array(fallbacks.enumerated()), id: \.element) { index, fallback in
                        if index > 0 {
                            DashboardDivider()
                        }
                        FallbackRow(fallback: fallback, order: fallbacks, index: index)
                    }
                }
            }
        }
    }
}

private struct FallbackRow: View {
    let fallback: Fallback
    /// The visible order, so a move stores every id rather than only the two that swapped.
    let order: [Fallback]
    let index: Int

    @Environment(AppCore.self) private var core
    @Environment(FallbackStore.self) private var store

    var body: some View {
        if let entry = core.fallbackCoordinator.entry(for: fallback) {
            SettingsRow(title: entry.name, subtitle: entry.kindLabel) {
                AppIconView(app: entry)
                    .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
            } trailing: {
                DashboardCircleIconButton(
                    systemImage: "chevron.up",
                    helpText: "Move \(entry.name) up",
                    disabled: index == 0
                ) {
                    move(by: -1)
                }
                DashboardCircleIconButton(
                    systemImage: "chevron.down",
                    helpText: "Move \(entry.name) down",
                    disabled: index == order.count - 1
                ) {
                    move(by: 1)
                }
                Toggle("", isOn: enabledBinding)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .tint(DashboardPalette.switchTint)
                    .accessibilityLabel("Offer \(entry.name) as a fallback")
            }
        }
    }

    private func move(by delta: Int) {
        guard order.indices.contains(index + delta) else { return }
        store.exchange(fallback, with: order[index + delta], in: order)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { store.isEnabled(fallback) },
            set: { store.setEnabled($0, for: fallback) }
        )
    }
}
