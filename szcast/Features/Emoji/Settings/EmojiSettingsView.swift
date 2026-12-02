import SwiftUI

struct EmojiSettingsView: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .emoji) {
            DashboardPageHeader(
                "Emoji & Symbols",
                subtitle: "Configure grid density, skin tone defaults, and keyword memory."
            )

            FeatureCommandsCard(owner: .emoji, anchor: .emojiCommands)

            DashboardSettingsCard(anchor: .emojiAppearance) {
                EmojiColumnCountPicker(selection: $settings.emojiGridColumns)

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.emojiAppearance, "Primary Action")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(settings.emojiPrimaryAction.subtitle)
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Picker("", selection: $settings.emojiPrimaryAction) {
                        ForEach(EmojiPrimaryAction.allCases) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }

                DashboardDivider()

                SettingsRow(title: "Emoji Skin Tone", anchor: .emojiAppearance) {
                    HStack(spacing: 6) {
                        ForEach(EmojiSkinTone.allCases) { tone in
                            let selected = settings.emojiSkinTone == tone
                            Button {
                                settings.emojiSkinTone = tone
                            } label: {
                                Text(tone.sample)
                                    .dashboardFont(size: Theme.Size.emojiSkinToneGlyph)
                                    .frame(width: 32, height: 32)
                                    .background(
                                        Circle().fill(
                                            selected ? DashboardPalette.selectedSegmentBg : DashboardPalette.surfaceSoft
                                        )
                                    )
                                    .overlay(
                                        Circle().strokeBorder(
                                            selected ? DashboardPalette.rausch : DashboardPalette.hairline,
                                            lineWidth: selected ? 1.5 : 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tone.title)
                            .accessibilityAddTraits(selected ? [.isSelected] : [])
                            .help(tone.title)
                        }
                    }
                }

                DashboardDivider()

                DashboardLabeledRow {
                    SettingsRowTitle(.emojiAppearance, "Save AI-generated custom keywords")
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                    Text("Stores your search terms as custom keywords on the emoji you copied or pasted.")
                        .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                        .foregroundStyle(DashboardPalette.muted)
                } control: {
                    Toggle("", isOn: $settings.emojiSaveAIKeywords)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                SettingsRowTitle(.emojiAppearance, "Replace System Emoji Picker")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Text(
                    """
                    To replace macOS's default Character Viewer (⌃⌘Space or Globe/Fn key), \
                    record your preferred shortcut directly on the 'Search Emoji & Symbols' \
                    command above in the Commands card.
                    """
                )
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
            }
            .dashboardSurfaceCard(
                padding: 16,
                alignment: .leading,
                background: DashboardPalette.surfaceSoft
            )
        }
    }
}

/// Five previews make the picker's starting density legible before the user opens it.
private struct EmojiColumnCountPicker: View {
    @Binding var selection: EmojiGridColumns
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            SettingsRowTitle(.emojiAppearance, "Column Count")
                .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                .foregroundStyle(DashboardPalette.ink)

            HStack(spacing: Theme.Spacing.xl) {
                ForEach(EmojiGridColumns.allCases) { columns in
                    option(columns)
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    private func option(_ columns: EmojiGridColumns) -> some View {
        let isSelected = selection == columns
        return Button {
            selection = columns
        } label: {
            VStack(spacing: Theme.Spacing.sm) {
                EmojiColumnCountPreview(columns: columns.rawValue, isSelected: isSelected)
                Text(columns.rawValue, format: .number)
                    .dashboardFont(size: 12, weight: isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? DashboardPalette.ink : DashboardPalette.muted)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(columns.rawValue) columns")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct EmojiColumnCountPreview: View {
    let columns: Int
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.subcardCornerRadius, style: .continuous)
        EmojiGridDots(columns: columns)
            .fill(isSelected ? DashboardPalette.ink : DashboardPalette.mutedSoft)
            .background(
                shape.fill(isSelected ? DashboardPalette.surfaceSoft : DashboardPalette.surfaceCard)
            )
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: Theme.Size.emojiSettingsGridPreview)
            .cardElevation(
                isHovered: isHovered,
                isSelected: isSelected,
                cornerRadius: DashboardPalette.subcardCornerRadius
            )
            .onHover { isHovered = $0 }
    }
}

/// Dots share one lattice, so horizontal and vertical runs meet on the exact same point.
private struct EmojiGridDots: Shape {
    let columns: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let count = CGFloat(columns)
        let step = rect.width / count
        let radius = step * 0.18
        for row in 0..<columns {
            for col in 0..<columns {
                let center = CGPoint(
                    x: (CGFloat(col) + 0.5) * step,
                    y: (CGFloat(row) + 0.5) * step)
                path.addEllipse(in: CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2))
            }
        }
        return path
    }
}
