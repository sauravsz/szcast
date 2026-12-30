import AppKit
import SwiftUI

/// Interactive widget management modal opened from `Settings -> Widgets` or Root Search `Manage Widgets`.
struct ManageWidgetsPanel: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(RootWidgetStore.self) private var store
    @Environment(ExtensionManager.self) private var extensions
    @Environment(ExtensionWidgetManager.self) private var widgetManager
    @Environment(\.paletteThemePreset) private var themePreset

    let initialConfiguringID: String?
    let onClose: () -> Void

    @State private var searchQuery = ""
    @State private var configuringID: String?
    @State private var localWeatherCity = ""
    @State private var localFlightCode = ""

    private var configuringSlot: WidgetSlot? {
        guard let configuringID else { return nil }
        return store.slots.first { $0.id == configuringID }
    }

    var body: some View {
        _ = themePreset

        return VStack(alignment: .leading, spacing: 0) {
            previewSection
                .padding(Theme.Spacing.xl)

            Divider()

            if let slot = configuringSlot {
                configurationBody(for: slot)
            } else {
                catalogBody
            }
        }
        .frame(width: 720, height: 540)
        .settingsEditorPanelSurface()
        .onAppear {
            configuringID = initialConfiguringID
            syncPreferenceDrafts()
        }
        .onChange(of: initialConfiguringID) { _, newValue in
            configuringID = newValue
        }
        .onChange(of: configuringID) { _, _ in
            syncPreferenceDrafts()
        }
        .onExitCommand {
            if configuringID != nil {
                configuringID = nil
            } else {
                onClose()
            }
        }
    }

    // MARK: - Top Preview Row

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack {
                SettingsEditorHeader(
                    title: "Manage Widgets",
                    subtitle: "\(store.slots.count) of \(WidgetRowLayoutEngine.maxSlots) slots"
                )
                Spacer()
                Button(String(localized: "Done")) {
                    onClose()
                }
                .buttonStyle(.brandPrimary(fillsWidth: false))
                .keyboardShortcut(.defaultAction)
            }

            if store.slots.isEmpty {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.Colors.border, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .frame(height: 82)
                    .overlay {
                        Text(String(localized: "No widgets pinned yet"))
                            .font(.subheadline)
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
            } else {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(Array(store.slots.enumerated()), id: \.element.id) { index, slot in
                        previewSlotCard(slot: slot, index: index)
                    }
                }
                .frame(height: 82)
            }
        }
    }

    private func previewSlotCard(slot: WidgetSlot, index: Int) -> some View {
        let isConfiguring = configuringID == slot.id
        let isDisabled = store.isDisabledCard(slot)

        return VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: symbolName(for: slot.descriptor))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isDisabled ? Theme.Colors.textTertiary : Color.accentColor)
                Text(title(for: slot.descriptor))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    if configuringID == slot.id { configuringID = nil }
                    store.remove(id: slot.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Remove \(title(for: slot.descriptor))"))
            }

            Text(WidgetRowLayoutEngine.spanLabel(for: slot.span))
                .font(.caption2)
                .foregroundStyle(Theme.Colors.textSecondary)
                .lineLimit(1)

            Spacer(minLength: 0)

            HStack(spacing: 3) {
                slotMiniButton("chevron.left", label: String(localized: "Move left"), enabled: index > 0) {
                    store.reorder(id: slot.id, delta: -1)
                }
                slotMiniButton(
                    "chevron.right",
                    label: String(localized: "Move right"),
                    enabled: index + 1 < store.slots.count
                ) {
                    store.reorder(id: slot.id, delta: 1)
                }
                slotMiniButton("minus", label: String(localized: "Shrink widget"), enabled: store.canShrink(id: slot.id)) {
                    store.resize(id: slot.id, delta: -1)
                }
                slotMiniButton("plus", label: String(localized: "Grow widget"), enabled: store.canGrow(id: slot.id)) {
                    store.resize(id: slot.id, delta: 1)
                }
                slotMiniButton("slider.horizontal.3", label: String(localized: "Configure widget"), enabled: true) {
                    configuringID = slot.id
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(Theme.Spacing.sm)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(isConfiguring ? Color.accentColor.opacity(0.14) : Theme.Colors.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(isConfiguring ? Color.accentColor : Theme.Colors.cardStroke, lineWidth: isConfiguring ? 1.5 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            configuringID = slot.id
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: String(localized: "Configure widget")) {
            configuringID = slot.id
        }
    }

    private func slotMiniButton(
        _ symbol: String,
        label: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(enabled ? Theme.Colors.textPrimary : Theme.Colors.textTertiary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Theme.Colors.controlSurface)
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: - Catalog Body

    private var catalogBody: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.Colors.textSecondary)
                TextField(String(localized: "Search widgets…"), text: $searchQuery)
                    .textFieldStyle(.plain)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, Theme.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.formField, style: .continuous)
                    .fill(Theme.Colors.controlSurface)
            )
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, Theme.Spacing.lg)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                    let builtIns = filteredBuiltInWidgets()
                    if !builtIns.isEmpty {
                        catalogSection(
                            title: String(localized: "Built-in Widgets"),
                            entries: builtIns.map { kind in
                                CatalogEntry(
                                    descriptor: .builtIn(kind),
                                    title: kind.title,
                                    description: kind.description,
                                    symbolName: kind.symbolName,
                                    extensionIconPath: nil,
                                    badgeText: nil,
                                    hasPreferences: kind == .weather || kind == .flightTracker)
                            })
                    }

                    let extEntries = filteredExtensionWidgets()
                    if !extEntries.isEmpty {
                        catalogSection(
                            title: String(localized: "Extension Widgets"),
                            entries: extEntries)
                    }

                    if builtIns.isEmpty && extEntries.isEmpty {
                        Text(String(localized: "No matching widgets found."))
                            .font(.subheadline)
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, Theme.Spacing.xxl)
                    }
                }
                .padding(.horizontal, Theme.Spacing.xl)
                .padding(.bottom, Theme.Spacing.xl)
            }
        }
    }

    private struct CatalogEntry: Identifiable {
        let descriptor: WidgetDescriptor
        let title: String
        let description: String
        let symbolName: String
        let extensionIconPath: String?
        let badgeText: String?
        let hasPreferences: Bool

        var id: String { descriptor.id }
    }

    private func catalogSection(title: String, entries: [CatalogEntry]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.Colors.textSecondary)
                .textCase(.uppercase)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Theme.Spacing.sm) {
                ForEach(entries) { entry in
                    catalogTile(entry)
                }
            }
        }
    }

    private func catalogTile(_ entry: CatalogEntry) -> some View {
        let isAdded = store.isAdded(entry.descriptor)
        let rowFull = !store.canAddMore && !isAdded

        return HStack(spacing: Theme.Spacing.md) {
            Group {
                if let iconPath = entry.extensionIconPath {
                    WidgetCatalogIconView(iconPath: iconPath, size: 22)
                } else {
                    Image(systemName: entry.symbolName)
                        .font(.title3)
                        .foregroundStyle(isAdded ? DashboardPalette.liveGreen : Theme.Colors.textPrimary)
                        .frame(width: 24, height: 24)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(entry.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    if let badge = entry.badgeText {
                        Text(badge)
                            .font(.caption2)
                            .foregroundStyle(Theme.Colors.textTertiary)
                            .lineLimit(1)
                    }
                }
                Text(entry.description)
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            if isAdded && entry.hasPreferences {
                Button {
                    configuringID = entry.descriptor.id
                } label: {
                    Image(systemName: "gearshape")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(String(localized: "Configure \(entry.title)"))
            }

            Button(isAdded ? String(localized: "Added") : String(localized: "Add")) {
                store.toggle(entry.descriptor)
            }
            .buttonStyle(.borderedProminent)
            .tint(isAdded ? .green : .accentColor)
            .controlSize(.small)
            .disabled(rowFull)
        }
        .padding(Theme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(isAdded ? Color.green.opacity(0.08) : Theme.Colors.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(isAdded ? Color.green.opacity(0.55) : Theme.Colors.cardStroke, lineWidth: 1)
        )
    }

    // MARK: - Widget Configuration Sub-View

    private func configurationBody(for slot: WidgetSlot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            HStack(spacing: Theme.Spacing.sm) {
                Button {
                    configuringID = nil
                } label: {
                    Label(String(localized: "All Widgets"), systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text(title(for: slot.descriptor))
                    .font(.headline)
                Spacer()

                if case .extensionWidget = slot.descriptor {
                    Button(String(localized: "Refresh")) {
                        widgetManager.refresh(widgetID: slot.id, forceRestart: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, Theme.Spacing.lg)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    switch slot.descriptor {
                    case .builtIn(let kind):
                        builtInConfigurationView(kind: kind, slot: slot)
                    case .extensionWidget(let extensionName, let widgetName):
                        extensionConfigurationView(
                            extensionName: extensionName, widgetName: widgetName, slot: slot)
                    }
                }
                .padding(.horizontal, Theme.Spacing.xl)
                .padding(.bottom, Theme.Spacing.xl)
            }
        }
    }

    @ViewBuilder
    private func builtInConfigurationView(kind: BuiltInWidgetKind, slot: WidgetSlot) -> some View {
        switch kind {
        case .weather:
            DashboardSettingsCard {
                DashboardLabeledRow {
                    Text(String(localized: "City override"))
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    TextField(
                        "",
                        text: $localWeatherCity,
                        prompt: Text(
                            settings.weatherDefaultCity.isEmpty
                                ? String(localized: "e.g. San Francisco")
                                : settings.weatherDefaultCity)
                    )
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 220)
                    .onChange(of: localWeatherCity) { _, value in
                        store.setPreference(value, key: "city", for: slot.id)
                        let effective = value.isEmpty ? settings.weatherDefaultCity : value
                        _ = WeatherService.shared.resolveWidgetWeather(defaultCity: effective)
                    }
                }
                .help(String(localized: "Leave blank to use your Default City."))
                DashboardDivider()
                DashboardLabeledRow {
                    Text(String(localized: "Use Fahrenheit"))
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { settings.weatherUseFahrenheit },
                            set: { settings.weatherUseFahrenheit = $0 }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
                }
            }

        case .flightTracker:
            DashboardSettingsCard {
                DashboardLabeledRow {
                    Text(String(localized: "Flight number"))
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    TextField("", text: $localFlightCode, prompt: Text(String(localized: "e.g. UA1")))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(width: 180)
                        .onChange(of: localFlightCode) { _, value in
                            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                            store.setPreference(clean, key: "flightCode", for: slot.id)
                            _ = FlightTrackerService.shared.resolveWidgetFlight(code: clean)
                        }
                }
                .help(String(localized: "Airline code and number, e.g. AA100."))
                if !settings.flightTrackerEnabled {
                    DashboardDivider()
                    DashboardLabeledRow {
                        Text(String(localized: "Flight Tracker is turned off"))
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text(String(localized: "Enable it in General Settings -> Calculator to show live data."))
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                    } control: {
                        Button(String(localized: "Enable")) {
                            settings.flightTrackerEnabled = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

        default:
            DashboardSettingsCard {
                DashboardLabeledRow {
                    Text(kind.title)
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(kind.description)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    if let tab = kind.owningSettingsTab, tab != .widgets {
                        Button(String(localized: "Open Settings")) {
                            onClose()
                            core.settingsCoordinator.showSettings(tab: tab)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Text(String(localized: "Ready"))
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func extensionConfigurationView(
        extensionName: String,
        widgetName: String,
        slot: WidgetSlot
    ) -> some View {
        ExtensionWidgetPreferencesView(
            extensionName: extensionName,
            widgetName: widgetName,
            onSave: {
                widgetManager.refresh(widgetID: slot.id, forceRestart: true)
            })

        if extensions.extensionNamed(extensionName)?.widget(named: widgetName) != nil,
            case .failed(let error) = widgetManager.status(for: slot.id)
        {
            DashboardSettingsCard {
                DashboardLabeledRow {
                    Text(String(localized: "Last Error"))
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(error)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DashboardPalette.errorText)
                }
            }
        }
    }

    // MARK: - Helpers

    private func syncPreferenceDrafts() {
        guard let slot = configuringSlot else { return }
        localWeatherCity = store.preference("city", for: slot.id)
        localFlightCode = store.preference("flightCode", for: slot.id)
    }

    private func filteredBuiltInWidgets() -> [BuiltInWidgetKind] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return BuiltInWidgetKind.allCases.filter { kind in
            guard !query.isEmpty else { return true }
            return kind.title.lowercased().contains(query)
                || kind.description.lowercased().contains(query)
        }
    }

    private func filteredExtensionWidgets() -> [CatalogEntry] {
        guard settings.extensionsEnabled else { return [] }
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var entries: [CatalogEntry] = []

        for owner in extensions.installed {
            for widget in owner.manifest.widgets {
                let matches =
                    query.isEmpty
                    || widget.title.lowercased().contains(query)
                    || widget.description.lowercased().contains(query)
                    || owner.title.lowercased().contains(query)
                guard matches else { continue }
                let iconPath = owner.iconPath(for: widget.icon)
                let schemas = widget.mergedPreferences(extensionPreferences: owner.manifest.preferences)
                entries.append(
                    CatalogEntry(
                        descriptor: .extensionWidget(
                            extensionName: owner.manifest.name,
                            widgetName: widget.name),
                        title: widget.title,
                        description: widget.description.isEmpty ? owner.title : widget.description,
                        symbolName: "puzzlepiece.extension",
                        extensionIconPath: iconPath,
                        badgeText: owner.title,
                        hasPreferences: !schemas.isEmpty))
            }
        }
        return entries
    }

    private func title(for descriptor: WidgetDescriptor) -> String {
        switch descriptor {
        case .builtIn(let kind):
            return kind.title
        case .extensionWidget(let ext, let widget):
            return extensions.extensionNamed(ext)?.widget(named: widget)?.title ?? widget
        }
    }

    private func symbolName(for descriptor: WidgetDescriptor) -> String {
        switch descriptor {
        case .builtIn(let kind): return kind.symbolName
        case .extensionWidget: return "puzzlepiece.extension"
        }
    }
}

private struct WidgetCatalogIconView: View {
    private struct DecodedImage: @unchecked Sendable {
        let image: NSImage?
    }

    @MainActor
    private enum Cache {
        static let images: NSCache<NSString, NSImage> = {
            let cache = NSCache<NSString, NSImage>()
            cache.countLimit = 64
            cache.totalCostLimit = 8 * 1024 * 1024
            return cache
        }()
    }

    let iconPath: String
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: size * 0.72))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous))
        .task(id: iconPath) {
            let key = iconPath as NSString
            if let cached = Cache.images.object(forKey: key) {
                image = cached
                return
            }
            image = nil
            let path = iconPath
            let decoded = await Task.detached(priority: .userInitiated) {
                DecodedImage(image: NSImage(contentsOfFile: path))
            }.value
            guard !Task.isCancelled else { return }
            if let loaded = decoded.image {
                let cost = loaded.representations.reduce(0) { sum, rep in
                    if let bitmap = rep as? NSBitmapImageRep {
                        return sum + max(0, bitmap.bytesPerRow * bitmap.pixelsHigh)
                    }
                    return sum
                }
                Cache.images.setObject(loaded, forKey: key, cost: max(1, cost))
                image = loaded
            }
        }
    }
}
