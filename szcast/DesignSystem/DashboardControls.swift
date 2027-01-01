import SwiftUI

enum DashboardCardMotion {
    static let pop = Animation.spring(response: 0.22, dampingFraction: 0.80)
    static let gentle = Animation.easeOut(duration: 0.16)
}

struct DashboardBentoStatCard: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let eyebrow: String
    let title: String
    let statusText: String
    let statusColor: Color
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        _ = themePreset
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(eyebrow)
                        .dashboardFont(size: 10, weight: .bold)
                        .tracking(0.4)
                        .foregroundStyle(DashboardPalette.muted)
                    Spacer()
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                }

                Text(title)
                    .dashboardFont(size: 14, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)

                Text(statusText)
                    .dashboardFont(size: 11)
                    .foregroundStyle(DashboardPalette.muted)
                    .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? DashboardPalette.rausch
                            : (isHovered ? DashboardPalette.hairlineHover : DashboardPalette.hairline),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .scaleEffect(isHovered ? 1.01 : 1.0)
            .shadow(
                color: isHovered ? DashboardPalette.hoverShadow : .clear,
                radius: isHovered ? 8 : 0,
                x: 0,
                y: isHovered ? 4 : 0
            )
        }
        .buttonStyle(.plain)
        .animation(DashboardCardMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
    }
}

struct DashboardUnderlineTab: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        _ = themePreset
        return Button(action: action) {
            VStack(spacing: 8) {
                Text(title)
                    .dashboardFont(size: 13, weight: isSelected ? .semibold : .medium)
                    .lineLimit(1)
                    .foregroundStyle(
                        isSelected ? DashboardPalette.ink : (isHovered ? DashboardPalette.body : DashboardPalette.muted)
                    )
                Rectangle()
                    .fill(isSelected ? DashboardPalette.ink : Color.clear)
                    .frame(height: 2)
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { isHovered = $0 }
    }
}

struct SettingsInteractiveCard<Content: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let isActive: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false

    var body: some View {
        _ = themePreset
        return content()
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isActive
                            ? DashboardPalette.rausch
                            : (isHovered ? DashboardPalette.hairlineHover : DashboardPalette.hairline),
                        lineWidth: isActive ? 1.5 : 1
                    )
            )
            .offset(y: isHovered ? -1.5 : 0)
            .shadow(
                color: isHovered ? DashboardPalette.hoverShadow : .clear,
                radius: isHovered ? 8 : 0,
                x: 0,
                y: isHovered ? 4 : 0
            )
            .animation(DashboardCardMotion.pop, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

struct DashboardSecondaryPillButton<Label: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let disabled: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false

    init(disabled: Bool = false, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.disabled = disabled
        self.action = action
        self.label = label
    }

    var body: some View {
        _ = themePreset
        return Button(action: action) {
            label()
                .dashboardFont(size: 12, weight: .medium)
                .foregroundStyle(disabled ? DashboardPalette.muted : DashboardPalette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(isHovered && !disabled ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceSoft)
                )
                .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .onHover { isHovered = $0 }
    }
}

extension DashboardSecondaryPillButton where Label == Text {
    init(_ title: String, disabled: Bool = false, action: @escaping () -> Void) {
        self.init(disabled: disabled, action: action) { Text(title) }
    }
}

struct DashboardPrimaryPillButton<Label: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let disabled: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false

    init(disabled: Bool = false, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.disabled = disabled
        self.action = action
        self.label = label
    }

    var body: some View {
        _ = themePreset
        return Button(action: action) {
            label()
                .dashboardFont(size: 12, weight: .semibold)
                .foregroundStyle(DashboardPalette.onAccent)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(
                        disabled
                            ? DashboardPalette.rausch.opacity(0.45)
                            : (isHovered ? DashboardPalette.rauschPressed : DashboardPalette.rausch)
                    )
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { isHovered = $0 }
    }
}

extension DashboardPrimaryPillButton where Label == Text {
    init(_ title: String, disabled: Bool = false, action: @escaping () -> Void) {
        self.init(disabled: disabled, action: action) { Text(title) }
    }
}

struct DashboardCircleIconButton: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let systemImage: String
    let helpText: String
    var tint: Color?
    var disabled = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        _ = themePreset
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(disabled ? DashboardPalette.muted : (tint ?? DashboardPalette.ink))
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(isHovered && !disabled ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceSoft)
                )
                .overlay(Circle().strokeBorder(DashboardPalette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .help(helpText)
        .accessibilityLabel(helpText)
        .onHover { isHovered = $0 }
    }
}

struct DashboardStatusBadge: View {
    @Environment(\.paletteThemePreset) private var themePreset

    enum Style {
        case rausch
        case rauschSoft
        case greenSoft
        case amberSoft
        case neutral
    }

    let text: String
    let style: Style
    let backgroundOverride: Color?

    init(text: String, style: Style, backgroundOverride: Color? = nil) {
        self.text = text
        self.style = style
        self.backgroundOverride = backgroundOverride
    }

    var body: some View {
        _ = themePreset
        return Text(text)
            .dashboardFont(size: 10, weight: .semibold)
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(backgroundOverride ?? background))
    }

    private var foreground: Color {
        switch style {
        case .rausch: DashboardPalette.onAccent
        case .rauschSoft: DashboardPalette.rausch
        case .greenSoft: DashboardPalette.liveGreen
        case .amberSoft: DashboardPalette.rawAmber
        case .neutral: DashboardPalette.muted
        }
    }

    private var background: Color {
        switch style {
        case .rausch: DashboardPalette.rausch
        case .rauschSoft: DashboardPalette.rauschSoft
        case .greenSoft: DashboardPalette.liveGreen.opacity(0.14)
        case .amberSoft: DashboardPalette.rawAmber.opacity(0.14)
        case .neutral: DashboardPalette.surfaceSoft
        }
    }
}

struct DashboardAnchorHeader<Trailing: View>: View {
    let anchor: SettingsAnchor
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            SettingsSectionHeader(anchor)
                .dashboardFont(size: 18, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
            Spacer()
            trailing()
        }
    }
}

struct DashboardAnchorTrailingText: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
        }
    }
}

extension DashboardAnchorHeader where Trailing == DashboardAnchorTrailingText {
    init(anchor: SettingsAnchor, trailingText: String?) {
        self.init(anchor: anchor) {
            DashboardAnchorTrailingText(text: trailingText)
        }
    }
}

struct DashboardSearchPill<Accessory: View>: View {
    let placeholder: String
    @Binding var text: String
    var clearAccessibilityLabel: String = String(localized: "Clear search")
    @ViewBuilder let accessory: () -> Accessory

    init(
        _ placeholder: String,
        text: Binding<String>,
        clearAccessibilityLabel: String = String(localized: "Clear search"),
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.placeholder = placeholder
        _text = text
        self.clearAccessibilityLabel = clearAccessibilityLabel
        self.accessory = accessory
    }

    @Environment(\.paletteThemePreset) private var themePreset
    @FocusState private var isFocused: Bool

    var body: some View {
        _ = themePreset
        return HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DashboardPalette.muted)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .focusEffectDisabled()
                .dashboardFont(size: 13)
                .foregroundStyle(DashboardPalette.ink)

            accessory()

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(DashboardPalette.onAccent)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(DashboardPalette.rausch))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(clearAccessibilityLabel)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(DashboardPalette.surfaceCard)
        .clipShape(Capsule())
        .overlay(
            Capsule().strokeBorder(
                isFocused ? DashboardPalette.ink : DashboardPalette.hairline,
                lineWidth: isFocused ? 2 : 1
            )
        )
    }
}

extension DashboardSearchPill where Accessory == EmptyView {
    init(
        _ placeholder: String,
        text: Binding<String>,
        clearAccessibilityLabel: String = String(localized: "Clear search")
    ) {
        self.init(placeholder, text: text, clearAccessibilityLabel: clearAccessibilityLabel) {
            EmptyView()
        }
    }
}

struct DashboardToggleRow<Title: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    @Binding var isOn: Bool
    let subtitle: String?
    @ViewBuilder let title: () -> Title

    init(isOn: Binding<Bool>, subtitle: String? = nil, @ViewBuilder title: @escaping () -> Title) {
        _isOn = isOn
        self.subtitle = subtitle
        self.title = title
    }

    var body: some View {
        _ = themePreset
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                title()
                    .dashboardFont(size: 13, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                if let subtitle {
                    Text(subtitle)
                        .dashboardFont(size: 11)
                        .foregroundStyle(DashboardPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(DashboardPalette.switchTint)
                .controlSize(.small)
        }
        .accessibilityElement(children: .combine)
    }
}

struct DashboardLabeledRow<Label: View, Control: View>: View {
    @ViewBuilder let label: () -> Label
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                label()
            }
            Spacer(minLength: 12)
            control()
        }
    }
}
