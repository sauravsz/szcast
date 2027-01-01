import SwiftUI

private struct EmbeddedInTabbedSettingsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isEmbeddedInTabbedSettings: Bool {
        get { self[EmbeddedInTabbedSettingsKey.self] }
        set { self[EmbeddedInTabbedSettingsKey.self] = newValue }
    }
}

/// Soft horizontal rule separating rows inside a Settings card (`1px #EBEBEB` light).
struct DashboardDivider: View {
    @Environment(\.paletteThemePreset) private var themePreset

    var body: some View {
        _ = themePreset
        return Rectangle()
            .fill(DashboardPalette.hairlineSoft)
            .frame(height: 1)
    }
}

/// Unified scrolling page shell replacing stock macOS `.formStyle(.grouped)` panes.
struct DashboardSettingsPage<Content: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let tab: SettingsTab
    var spacing: CGFloat = 20
    @ViewBuilder let content: () -> Content

    var body: some View {
        _ = themePreset
        return ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: spacing) {
                content()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DashboardPalette.canvas)
        .labeledContentStyle(DashboardLabeledContentStyle())
        .settingsScrollTarget(tab)
    }
}

struct DashboardLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            configuration.label
            Spacer(minLength: 12)
            configuration.content
        }
    }
}

/// Editorial page header (`display-lg` 22pt medium, `-0.44` tracking, calm muted subtitle).
struct DashboardPageHeader<Trailing: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    @Environment(\.isEmbeddedInTabbedSettings) private var isEmbedded
    let title: LocalizedStringResource
    var subtitle: LocalizedStringResource?
    var badge: String?
    private let hasTrailing: Bool
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        badge: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.hasTrailing = true
        self.trailing = trailing
    }

    private init(
        _ title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        badge: String? = nil,
        hasTrailing: Bool,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.hasTrailing = hasTrailing
        self.trailing = trailing
    }

    var body: some View {
        _ = themePreset
        return Group {
            if isEmbedded {
                if subtitle != nil || badge != nil || hasTrailing {
                    HStack(alignment: .center, spacing: 12) {
                        if subtitle != nil || badge != nil {
                            VStack(alignment: .leading, spacing: 3) {
                                if let badge {
                                    DashboardStatusBadge(text: badge, style: .neutral)
                                }
                                if let subtitle {
                                    Text(subtitle)
                                        .dashboardFont(size: 13)
                                        .foregroundStyle(DashboardPalette.muted)
                                }
                            }
                        }
                        Spacer(minLength: 12)
                        trailing()
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(title)
                                .dashboardFont(size: 22, weight: .medium)
                                .tracking(-0.44)
                                .foregroundStyle(DashboardPalette.ink)
                            if let badge {
                                DashboardStatusBadge(text: badge, style: .neutral)
                            }
                        }
                        if let subtitle {
                            Text(subtitle)
                                .dashboardFont(size: 13)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                    }
                    Spacer(minLength: 12)
                    trailing()
                }
            }
        }
    }
}

extension DashboardPageHeader where Trailing == EmptyView {
    init(
        _ title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        badge: String? = nil
    ) {
        self.init(title, subtitle: subtitle, badge: badge, hasTrailing: false) { EmptyView() }
    }
}

/// Shared title + scrollable horizontal underline tab bar used by grouped Settings pages.
struct DashboardTabbedSettingsHeader<Tab: Identifiable & Hashable>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let title: LocalizedStringResource
    let tabs: [Tab]
    let selected: Tab
    let label: (Tab) -> String
    let onSelect: (Tab) -> Void

    var body: some View {
        _ = themePreset
        return VStack(alignment: .leading, spacing: 14) {
            DashboardPageHeader(title)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(tabs) { tab in
                            DashboardUnderlineTab(
                                title: label(tab),
                                isSelected: selected == tab
                            ) {
                                withAnimation(DashboardCardMotion.gentle) {
                                    onSelect(tab)
                                }
                            }
                            .id(tab)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .overlay(alignment: .bottom) {
                    DashboardDivider()
                }
                .onChange(of: selected, initial: true) { _, tab in
                    withAnimation(DashboardCardMotion.gentle) {
                        proxy.scrollTo(tab, anchor: .center)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DashboardPalette.canvas)
    }
}

/// Rounded `14pt` white/dark-companion card container with optional Search/Anchor header and footer.
struct DashboardSettingsCard<Content: View>: View {
    @Environment(\.paletteThemePreset) private var themePreset
    var anchor: SettingsAnchor?
    var title: LocalizedStringResource?
    var trailingText: String?
    var footer: LocalizedStringResource?
    var padding: CGFloat = 16
    var spacing: CGFloat = 12
    var showsHeader: Bool = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        _ = themePreset
        return cardContent
    }

    @ViewBuilder private var cardContent: some View {
        if showsHeader || anchor == nil {
            bodyStack
        } else if let anchor {
            bodyStack.settingsAnchor(anchor)
        }
    }

    private var bodyStack: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeader {
                if let anchor {
                    DashboardAnchorHeader(anchor: anchor, trailingText: trailingText)
                } else if let title {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(title)
                            .dashboardFont(size: 16, weight: .semibold)
                            .foregroundStyle(DashboardPalette.ink)
                        Spacer(minLength: 0)
                        if let trailingText {
                            Text(trailingText)
                                .dashboardFont(size: 11, weight: .medium)
                                .foregroundStyle(DashboardPalette.muted)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: spacing) {
                content()
            }
            .dashboardSurfaceCard(padding: padding, alignment: .leading)

            if let footer {
                Text(footer)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
    }
}

/// Card of a feature toggle plus optional "Show in launcher" row.
struct DashboardFeatureSwitchCard: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let anchor: SettingsAnchor
    let enableTitle: LocalizedStringResource
    var enableSubtitle: LocalizedStringResource?
    @Binding var isEnabled: Bool
    var showsInLauncher: Binding<Bool>?
    var showsIcon = true
    var showsHeader = true
    var footer: LocalizedStringResource?

    var body: some View {
        _ = themePreset
        return anchoredContent
    }

    @ViewBuilder private var anchoredContent: some View {
        if showsHeader {
            cardContent
        } else {
            cardContent.settingsAnchor(anchor)
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeader {
                DashboardAnchorHeader(
                    anchor: anchor,
                    trailingText: isEnabled ? String(localized: "Enabled") : String(localized: "Disabled")
                )
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    if showsIcon {
                        SettingsTabIcon(
                            systemImage: anchor.tab.systemImage,
                            tint: isEnabled ? DashboardPalette.rausch : DashboardPalette.muted
                        )
                    }
                    if let enableSubtitle {
                        SettingsFeatureToggleLabel(
                            anchor: anchor,
                            title: enableTitle,
                            subtitle: enableSubtitle
                        )
                    } else {
                        SettingsRowTitle(anchor, enableTitle)
                            .foregroundStyle(DashboardPalette.ink)
                    }
                    Spacer(minLength: 12)
                    DashboardStatusBadge(
                        text: isEnabled ? String(localized: "Active") : String(localized: "Off"),
                        style: isEnabled ? .greenSoft : .neutral
                    )
                    Toggle("", isOn: $isEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(DashboardPalette.switchTint)
                        .accessibilityLabel(Text(enableTitle))
                }

                if let showsInLauncher {
                    DashboardDivider()
                    SettingsRow(title: "Show in launcher", anchor: anchor) {
                        Toggle("Show in launcher", isOn: showsInLauncher)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(DashboardPalette.switchTint)
                            .accessibilityLabel("Show in launcher")
                    }
                    .settingsEnabled(isEnabled)
                }
            }
            .dashboardSurfaceCard(padding: 16, alignment: .leading)

            if let footer {
                Text(footer)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.muted)
            }
        }
    }
}

/// Card of launcher command rows owned by a settings pane.
struct FeatureCommandsCard: View {
    let owner: SettingsTab
    let anchor: SettingsAnchor
    var excluding: Set<CommandID> = []
    var footer: LocalizedStringResource?

    var body: some View {
        let entries = CommandCatalog.entries(ownedBy: owner).filter { entry in
            !excluding.contains { $0.rawValue == entry.id }
        }
        DashboardSettingsCard(
            anchor: anchor,
            trailingText: "\(entries.count)",
            footer: footer,
            padding: 16,
            spacing: 0
        ) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    DashboardDivider()
                        .padding(.vertical, 8)
                }
                FeatureCommandRow(entry: entry, anchor: anchor)
            }
        }
    }
}

/// Desktop-scaled brand button styles (`8pt` radius, crisp Ink/Coral-Rose/Outline states).
enum DashboardButtonKind {
    case primary
    case secondary
    case ink
    case destructive
    case tertiaryLink
}

struct DashboardActionButtonStyle: ButtonStyle {
    let kind: DashboardButtonKind
    var compact = false
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        DashboardButtonBody(
            configuration: configuration,
            kind: kind,
            compact: compact,
            fillsWidth: fillsWidth
        )
    }
}

private struct DashboardButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: DashboardButtonKind
    let compact: Bool
    let fillsWidth: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.settingsFontFamily) private var settingsFontFamily
    @Environment(\.paletteThemePreset) private var themePreset
    @State private var isHovered = false

    var body: some View {
        _ = themePreset
        let height: CGFloat = compact ? 28 : (fillsWidth ? 38 : 34)
        let horizontalPadding: CGFloat = kind == .tertiaryLink ? 4 : (compact ? 12 : 16)
        return configuration.label
            .font(
                DashboardFonts.font(
                    size: compact ? 12 : (fillsWidth ? 14 : 13),
                    weight: fontWeight,
                    family: settingsFontFamily ?? Theme.settingsFontFamily
                )
            )
            .foregroundStyle(foreground)
            .underline(kind == .tertiaryLink && isHovered, color: DashboardPalette.ink)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: kind == .tertiaryLink ? nil : height)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .animation(DashboardCardMotion.gentle, value: isHovered)
    }

    private var fontWeight: Font.Weight {
        switch kind {
        case .primary, .ink, .destructive: .semibold
        case .secondary, .tertiaryLink: .medium
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary:
            return DashboardPalette.onAccent
        case .ink:
            return isEnabled ? DashboardPalette.selectedSegmentInk : DashboardPalette.muted
        case .destructive:
            return isEnabled ? Color.white : DashboardPalette.errorText
        case .secondary, .tertiaryLink:
            return isEnabled ? DashboardPalette.ink : DashboardPalette.mutedSoft
        }
    }

    private var background: Color {
        switch kind {
        case .primary:
            if !isEnabled { return DashboardPalette.rauschDisabled }
            return (configuration.isPressed || isHovered)
                ? DashboardPalette.rauschPressed
                : DashboardPalette.rausch
        case .ink:
            if !isEnabled { return DashboardPalette.surfaceStrong }
            return configuration.isPressed
                ? DashboardPalette.ink.opacity(0.85)
                : (isHovered ? DashboardPalette.selectedSegmentBg.opacity(0.9) : DashboardPalette.selectedSegmentBg)
        case .destructive:
            if !isEnabled { return DashboardPalette.destructiveDisabledFill }
            return (configuration.isPressed || isHovered)
                ? DashboardPalette.destructiveFillPressed
                : DashboardPalette.destructiveFill
        case .secondary:
            if !isEnabled { return DashboardPalette.surfaceSoft }
            return (configuration.isPressed || isHovered)
                ? DashboardPalette.surfaceSoft
                : DashboardPalette.surfaceCard
        case .tertiaryLink:
            return .clear
        }
    }

    private var borderColor: Color {
        switch kind {
        case .secondary:
            return isEnabled
                ? (isHovered ? DashboardPalette.ink : DashboardPalette.borderStrong)
                : DashboardPalette.hairline
        case .primary, .ink, .destructive, .tertiaryLink:
            return .clear
        }
    }

    private var borderWidth: CGFloat {
        kind == .secondary ? 1 : 0
    }
}

extension ButtonStyle where Self == DashboardActionButtonStyle {
    static var brandPrimary: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .primary)
    }

    static var brandSecondary: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .secondary)
    }

    static var brandInk: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .ink)
    }

    static var brandDestructive: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .destructive)
    }

    static var brandTertiaryLink: DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .tertiaryLink)
    }

    static func brandPrimary(compact: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .primary, compact: compact)
    }

    static func brandSecondary(compact: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .secondary, compact: compact)
    }

    static func brandInk(compact: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .ink, compact: compact)
    }

    static func brandDestructive(compact: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .destructive, compact: compact)
    }

    static func brandPrimary(fillsWidth: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .primary, fillsWidth: fillsWidth)
    }

    static func brandSecondary(fillsWidth: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .secondary, fillsWidth: fillsWidth)
    }

    static func brandInk(fillsWidth: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .ink, fillsWidth: fillsWidth)
    }

    static func brandDestructive(fillsWidth: Bool) -> DashboardActionButtonStyle {
        DashboardActionButtonStyle(kind: .destructive, fillsWidth: fillsWidth)
    }
}

/// Clean input chrome: `8pt` radius, `1px` resting stroke, `2px` ink focus border.
private struct DashboardTextInputModifier: ViewModifier {
    @Environment(\.paletteThemePreset) private var themePreset
    let isFocused: Bool
    let height: CGFloat

    func body(content: Content) -> some View {
        _ = themePreset
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
        return content
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(shape.fill(DashboardPalette.surfaceCard))
            .overlay(
                shape.strokeBorder(
                    isFocused ? DashboardPalette.ink : DashboardPalette.hairline,
                    lineWidth: isFocused ? 2 : 1
                )
            )
    }
}

extension View {
    func dashboardTextInput(isFocused: Bool = false, compact: Bool = false) -> some View {
        modifier(DashboardTextInputModifier(isFocused: isFocused, height: compact ? 32 : 36))
    }

    func dashboardFont(size: CGFloat, weight: Font.Weight = .regular) -> some View {
        modifier(DashboardFontModifier(size: size, weight: weight))
    }
}

@MainActor
enum DashboardFonts {
    static func font(
        size: CGFloat,
        weight: Font.Weight = .regular,
        family: String? = Theme.settingsFontFamily
    ) -> Font {
        if let family, !family.isEmpty {
            return .custom(family, size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }
}

private struct DashboardFontModifier: ViewModifier {
    @Environment(\.settingsFontFamily) private var settingsFontFamily
    let size: CGFloat
    let weight: Font.Weight

    func body(content: Content) -> some View {
        content.font(
            DashboardFonts.font(
                size: size,
                weight: weight,
                family: settingsFontFamily ?? Theme.settingsFontFamily
            )
        )
    }
}

extension EnvironmentValues {
    @Entry var settingsFontFamily: String?
}

/// Shared picker menu options keeping System Default first and bundled optional fonts featured.
struct BundledFontPickerOptions: View {
    var systemDefaultTitle: String = String(localized: "System Default")

    var body: some View {
        Text(systemDefaultTitle).tag(nil as String?)
        let featured = BundledFontCatalog.featuredAvailableFamilies()
        if !featured.isEmpty {
            Divider()
            ForEach(featured, id: \.self) { family in
                Text("\(family) (Bundled)").tag(Optional(family))
            }
        }
        Divider()
        ForEach(BundledFontCatalog.systemAvailableFamilies(), id: \.self) { family in
            Text(family).tag(Optional(family))
        }
    }
}
