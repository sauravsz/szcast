import SwiftUI

struct WidgetsSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(RootWidgetStore.self) private var store
    @State private var managingWidgets = false
    @State private var initialConfigureWidgetID: String?

    var body: some View {
        let _ = settings.appThemePreset
        DashboardSettingsPage(tab: .widgets) {
            DashboardPageHeader(
                "Widgets",
                subtitle: "Pin up to four live cards above Root Search when the search bar is empty."
            )

            DashboardSettingsCard(
                anchor: .widgetsWidgets,
                trailingText: store.slots.isEmpty
                    ? String(localized: "Empty")
                    : String(localized: "\(store.slots.count) of \(WidgetRowLayoutEngine.maxSlots)")
            ) {
                DashboardLabeledRow {
                    SettingsRowTitle(.widgetsWidgets, "Show widgets")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        store.slots.isEmpty
                            ? "Add a widget below to show it in Root Search. Your layout stays saved when hidden."
                            : "Display your widgets above Root Search results. Turning this off keeps your layout saved."
                    )
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { store.isEnabled },
                            set: { store.setWidgetsEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
                    .disabled(store.slots.isEmpty)
                }
                .settingsEnabled(!store.slots.isEmpty)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.widgetsWidgets, "Manage Widgets")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(
                        store.slots.isEmpty
                            ? "Add built-in or extension widgets, resize cards, and configure preferences."
                            : activeSummary
                    )
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Button("Manage…") {
                        initialConfigureWidgetID = nil
                        managingWidgets = true
                    }
                    .buttonStyle(.brandPrimary(compact: true))
                }
            }

            FeatureCommandsCard(
                owner: .widgets,
                anchor: .widgetsCommands,
                excluding: [.hideWidgets, .showWidgets]
            )
        }
        .settingsEditorPanel(isPresented: $managingWidgets) {
            ManageWidgetsPanel(
                initialConfiguringID: initialConfigureWidgetID,
                onClose: {
                    initialConfigureWidgetID = nil
                    managingWidgets = false
                }
            )
        }
        .onChange(of: core.pendingManageWidgets, initial: true) { _, pending in
            guard pending else { return }
            initialConfigureWidgetID = core.pendingConfigureWidgetID
            core.pendingManageWidgets = false
            core.pendingConfigureWidgetID = nil
            managingWidgets = true
        }
    }

    private var activeSummary: String {
        store.slots.map { slot in
            switch slot.descriptor {
            case .builtIn(let kind):
                return kind.title
            case .extensionWidget(let extName, let widgetName):
                return core.extensions.extensionNamed(extName)?
                    .widget(named: widgetName)?.title ?? widgetName
            }
        }.joined(separator: " · ")
    }
}
