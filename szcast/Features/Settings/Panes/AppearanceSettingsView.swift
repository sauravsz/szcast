import SwiftUI

struct AppearanceSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.paletteThemePreset) private var paletteThemePreset

    var body: some View {
        _ = paletteThemePreset
        @Bindable var settings = settings
        return DashboardSettingsPage(tab: .appearance) {
            DashboardPageHeader(
                "Appearance",
                subtitle: "Themes, interface scale, typography, and launcher window chrome."
            )

            DashboardSettingsCard(anchor: .appearanceAppearance) {
                DashboardLabeledRow {
                    SettingsRowTitle(.appearanceAppearance, "Appearance")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.appearance) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.appearanceAppearance, "Icon style")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Picker("", selection: $settings.iconStyle) {
                        ForEach(IconStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                ThemePresetSelectorRow()

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.appearanceAppearance, "Show animations")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.animationsEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()
                InterfaceSizeRow()
                DashboardDivider()
                LauncherTypographyRows()
                DashboardDivider()
                SettingsTypographyRows()
                DashboardDivider()

                WindowModeRow()
                    .background {
                        if !settings.compactMode {
                            Color.clear.settingsAnchor(.appearanceCompactShortcuts)
                        }
                    }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.appearanceAppearance, "Follow the cursor across displays")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                } control: {
                    Toggle("", isOn: $settings.openOnCursorScreen)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.appearanceAppearance, "Drag to move the launcher")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Move the launcher by dragging the search bar.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.paletteDraggable)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
            }

            if settings.compactMode { CompactShortcutsSection() }
        }
    }
}

private struct WindowModeRow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.paletteThemePreset) private var paletteThemePreset

    private static let preview = CGSize(width: 135, height: 80)

    var body: some View {
        _ = paletteThemePreset
        return SettingsRow(
            title: "Window mode",
            subtitle: String(localized: "Choose how the launcher opens."),
            subtitleLineLimit: 2, alignment: .top, anchor: .appearanceAppearance
        ) {
            HStack(spacing: Theme.Spacing.md) {
                option(String(localized: "Compact"), image: "WindowModeCompact", compact: true)
                option(String(localized: "Expanded"), image: "WindowModeExpanded", compact: false)
            }
        }
    }

    private func option(_ title: String, image: String, compact: Bool) -> some View {
        let selected = settings.compactMode == compact
        return Button {
            settings.compactMode = compact
        } label: {
            SettingsInteractiveCard(isActive: selected) {
                VStack(spacing: 8) {
                    Image(image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.preview.width, height: Self.preview.height)
                        .clipShape(
                            RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        )
                        .saturation(selected ? 1 : 0)
                    Text(title)
                        .dashboardFont(size: 12, weight: selected ? .semibold : .medium)
                        .foregroundStyle(selected ? DashboardPalette.ink : DashboardPalette.muted)
                }
            }
            .frame(width: Self.preview.width + 24)
        }
        .buttonStyle(WindowModeButtonStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

private struct WindowModeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressedLabel(configuration: configuration)
    }

    private struct PressedLabel: View {
        let configuration: ButtonStyle.Configuration
        @State private var showsPressed = false

        var body: some View {
            configuration.label
                .opacity(showsPressed ? 0.7 : 1)
                .task(id: configuration.isPressed) {
                    if configuration.isPressed {
                        try? await Task.sleep(for: .milliseconds(20))
                        guard !Task.isCancelled else { return }
                        showsPressed = true
                    } else {
                        showsPressed = false
                    }
                }
        }
    }
}

/// Three glyph steps read as a legend; a true-to-scale "Aa" would look identical at 1.1.
private struct InterfaceSizeRow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.paletteThemePreset) private var paletteThemePreset

    private static let glyph: [InterfaceSize: CGFloat] = [
        .standard: 11, .large: 14, .larger: 17
    ]

    var body: some View {
        _ = paletteThemePreset
        return SettingsRow(
            title: "Interface size",
            subtitle: String(localized: "Resizes the launcher and its panels, but not Settings."),
            anchor: .appearanceAppearance
        ) {
            HStack(spacing: Theme.Spacing.xs) {
                ForEach(InterfaceSize.allCases) { size in
                    segment(size)
                }
            }
        }
    }

    private func segment(_ size: InterfaceSize) -> some View {
        let selected = settings.interfaceSize == size
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
        return Button {
            settings.interfaceSize = size
        } label: {
            Text(verbatim: "Aa")
                .dashboardFont(size: Self.glyph[size] ?? 13, weight: .semibold)
                .foregroundStyle(selected ? DashboardPalette.ink : DashboardPalette.muted)
                .frame(width: 42, height: 32)
                .background(shape.fill(selected ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceSoft))
                .overlay(
                    shape.strokeBorder(
                        selected ? DashboardPalette.rausch : DashboardPalette.hairline,
                        lineWidth: selected ? 1.5 : 1
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(size.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(size.title)
    }
}

private struct LauncherTypographyRows: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.paletteThemePreset) private var paletteThemePreset

    var body: some View {
        _ = paletteThemePreset
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 12) {
            DashboardLabeledRow {
                SettingsRowTitle(.appearanceAppearance, "Result title font size")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("\(Int(settings.launcherRowTitleFontSize)) pt (default: 14 pt)")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Stepper("", value: $settings.launcherRowTitleFontSize, in: 11...24, step: 1)
                    .labelsHidden()
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.appearanceAppearance, "Subtitle font size")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("\(Int(settings.launcherRowSubtitleFontSize)) pt (default: 12 pt)")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Stepper("", value: $settings.launcherRowSubtitleFontSize, in: 10...20, step: 1)
                    .labelsHidden()
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.appearanceAppearance, "Custom font")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("Applies to launcher search results and menus.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: $settings.launcherFontFamily) {
                    BundledFontPickerOptions()
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("PREVIEW")
                    .dashboardFont(size: 10, weight: .bold)
                    .tracking(0.4)
                    .foregroundStyle(DashboardPalette.muted)
                HStack(spacing: Theme.Spacing.md) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(DashboardPalette.rausch)
                        .frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Generate Password by Strength")
                            .font(previewFont(size: settings.launcherRowTitleFontSize, weight: .regular))
                            .foregroundStyle(DashboardPalette.ink)
                        Text("Passphrase Generator")
                            .font(previewFont(size: settings.launcherRowSubtitleFontSize, weight: .regular))
                            .foregroundStyle(DashboardPalette.muted)
                    }
                    Spacer()
                    Text("Quick AI ⇥")
                        .font(previewFont(size: settings.launcherRowSubtitleFontSize, weight: .medium))
                        .foregroundStyle(DashboardPalette.muted)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .fill(DashboardPalette.surfaceSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairlineSoft, lineWidth: 1)
                )
            }
            .padding(.top, 2)
        }
    }

    private func previewFont(size: CGFloat, weight: Font.Weight) -> Font {
        if let family = settings.launcherFontFamily, !family.isEmpty {
            return .custom(family, size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }
}

private struct SettingsTypographyRows: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.paletteThemePreset) private var paletteThemePreset

    var body: some View {
        _ = paletteThemePreset
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 12) {
            DashboardLabeledRow {
                SettingsRowTitle(.appearanceAppearance, "Settings font")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("The built-in typeface across Settings panes. Choose System Default to use your Mac's own.")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Picker("", selection: $settings.settingsFontFamily) {
                    BundledFontPickerOptions()
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.appearanceAppearance, "Settings title font size")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("\(Int(settings.settingsRowTitleFontSize)) pt (default: 13 pt)")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Stepper("", value: $settings.settingsRowTitleFontSize, in: 11...22, step: 1)
                    .labelsHidden()
            }

            DashboardDivider()

            DashboardLabeledRow {
                SettingsRowTitle(.appearanceAppearance, "Settings subtitle font size")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Text("\(Int(settings.settingsRowSubtitleFontSize)) pt (default: 11 pt)")
                    .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                    .foregroundStyle(DashboardPalette.muted)
            } control: {
                Stepper("", value: $settings.settingsRowSubtitleFontSize, in: 9...18, step: 1)
                    .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("SETTINGS PREVIEW")
                    .dashboardFont(size: 10, weight: .bold)
                    .tracking(0.4)
                    .foregroundStyle(DashboardPalette.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open in a new window")
                        .font(settingsPreviewFont(size: settings.settingsRowTitleFontSize, weight: .medium))
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Where the app supports it.")
                        .font(settingsPreviewFont(size: settings.settingsRowSubtitleFontSize, weight: .regular))
                        .foregroundStyle(DashboardPalette.muted)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .fill(DashboardPalette.surfaceSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                        .strokeBorder(DashboardPalette.hairlineSoft, lineWidth: 1)
                )
            }
            .padding(.top, 2)
        }
    }

    private func settingsPreviewFont(size: CGFloat, weight: Font.Weight) -> Font {
        DashboardFonts.font(size: size, weight: weight, family: settings.settingsFontFamily)
    }
}

private struct ThemePresetSelectorRow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AISettingsStore.self) private var aiSettings

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SettingsRowTitle(.appearanceAppearance, "Theme preset")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                Spacer()
                DashboardStatusBadge(text: settings.appThemePreset.title, style: .neutral)
            }
            Text(settings.appThemePreset.subtitle)
                .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                .foregroundStyle(DashboardPalette.muted)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                spacing: 10
            ) {
                ForEach(PaletteThemePreset.allCases) { preset in
                    ThemePresetTile(
                        preset: preset,
                        isSelected: settings.appThemePreset == preset
                    ) {
                        settings.appThemePreset = preset
                        if preset == .funUs {
                            settings.applyFunThemeTypography()
                            aiSettings.chatFontFamily = BundledFontDefaults.family
                        }
                    }
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 2)
    }
}

private struct ThemePresetTile: View {
    let preset: PaletteThemePreset
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.paletteThemePreset) private var paletteThemePreset
    @State private var isHovered = false

    var body: some View {
        _ = paletteThemePreset
        let swatchShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let tileShape = RoundedRectangle(cornerRadius: DashboardPalette.subcardCornerRadius, style: .continuous)
        return Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    swatchShape
                        .fill(preset.swatchPreviewColor)
                        .frame(height: 34)
                        .overlay(
                            swatchShape.strokeBorder(
                                isSelected ? preset.swatchAccentColor : DashboardPalette.hairline,
                                lineWidth: isSelected ? 2 : 1
                            )
                        )
                    Circle()
                        .fill(preset.swatchAccentColor)
                        .frame(width: 9, height: 9)
                }
                Text(preset.title)
                    .dashboardFont(size: 11.5, weight: isSelected ? .semibold : .medium)
                    .foregroundStyle(isSelected ? DashboardPalette.ink : DashboardPalette.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(8)
            .background(
                tileShape.fill(isSelected ? DashboardPalette.surfaceSoft : DashboardPalette.surfaceCard)
            )
            .cardElevation(
                isHovered: isHovered,
                isSelected: isSelected,
                cornerRadius: DashboardPalette.subcardCornerRadius
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
