import SwiftUI

extension View {
    /// Extension-owned surface; the Settings shell only hosts it as an opaque box.
    func extensionSettingsEditorPanelSurface() -> some View {
        modifier(ExtensionSettingsEditorPanelSurface())
    }

    func extensionSettingsEditorTextField() -> some View {
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
        return textFieldStyle(.plain)
            .focusEffectDisabled()
            .dashboardFont(size: 14)
            .foregroundStyle(DashboardPalette.ink)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(shape.fill(DashboardPalette.surfaceCard))
            .overlay(shape.strokeBorder(DashboardPalette.hairline, lineWidth: 1))
    }
}

private struct ExtensionSettingsEditorPanelSurface: ViewModifier {
    @Environment(\.paletteThemePreset) private var themePreset

    func body(content: Content) -> some View {
        _ = themePreset
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.modalCornerRadius, style: .continuous)
        return content
            .background(DashboardPalette.surfaceCard, in: shape)
            .overlay(shape.strokeBorder(DashboardPalette.hairline, lineWidth: 1))
            .tint(DashboardPalette.rausch)
    }
}

struct ExtensionSettingsEditorHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .dashboardFont(size: 20, weight: .semibold)
                .tracking(-0.18)
                .foregroundStyle(DashboardPalette.ink)
            if let subtitle {
                Text(subtitle)
                    .dashboardFont(size: 14)
                    .foregroundStyle(DashboardPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ExtensionSettingsEditorButtonStyle: ButtonStyle {
    enum Role { case standard, primary, cancel }

    let role: Role
    var fillsWidth = true

    func makeBody(configuration: Configuration) -> some View {
        ExtensionSettingsEditorButtonBody(
            configuration: configuration, role: role, fillsWidth: fillsWidth)
    }
}

private struct ExtensionSettingsEditorButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let role: ExtensionSettingsEditorButtonStyle.Role
    let fillsWidth: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.settingsFontFamily) private var settingsFontFamily
    @Environment(\.paletteThemePreset) private var themePreset
    @State private var hovered = false

    var body: some View {
        _ = themePreset
        let shape = RoundedRectangle(cornerRadius: DashboardPalette.controlCornerRadius, style: .continuous)
        return configuration.label
            .font(
                DashboardFonts.font(
                    size: 14,
                    weight: role == .primary ? .semibold : .medium,
                    family: settingsFontFamily ?? Theme.settingsFontFamily
                )
            )
            .foregroundStyle(labelColor)
            .padding(.horizontal, 18)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: 38)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(borderColor, lineWidth: role == .primary ? 0 : 1))
            .clipShape(shape)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovered = $0 }
            .animation(DashboardCardMotion.gentle, value: hovered)
    }

    private var fill: Color {
        switch role {
        case .primary:
            if !isEnabled { return DashboardPalette.rauschDisabled }
            return isHighlighted ? DashboardPalette.rauschPressed : DashboardPalette.rausch
        case .standard, .cancel:
            return isHighlighted ? DashboardPalette.surfaceSoft : DashboardPalette.surfaceCard
        }
    }

    private var borderColor: Color {
        switch role {
        case .primary:
            return .clear
        case .standard:
            return isHighlighted ? DashboardPalette.ink : DashboardPalette.borderStrong
        case .cancel:
            return isHighlighted ? DashboardPalette.borderStrong : DashboardPalette.hairline
        }
    }

    private var labelColor: Color {
        switch role {
        case .primary: return DashboardPalette.onAccent
        case .standard: return DashboardPalette.ink
        case .cancel: return DashboardPalette.ink
        }
    }

    private var isHighlighted: Bool { hovered || configuration.isPressed }
}
