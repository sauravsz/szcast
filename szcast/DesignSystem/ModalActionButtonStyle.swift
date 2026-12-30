import SwiftUI

struct ModalActionButtonStyle: ButtonStyle {
    enum Role { case standard, primary, cancel, destructive }

    let role: Role
    var fillsWidth = true

    func makeBody(configuration: Configuration) -> some View {
        ButtonBody(configuration: configuration, role: role, fillsWidth: fillsWidth)
    }

    private struct ButtonBody: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.metrics) private var metrics
        let configuration: ButtonStyleConfiguration
        let role: Role
        let fillsWidth: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(metrics.typography.rowTrailing)
                .foregroundStyle(labelColor)
                .padding(.horizontal, metrics.spacing.xl)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: metrics.size.dialogButtonHeight)
                .contentShape(Capsule())
                .background(Capsule().fill(fill))
                .animation(.easeOut(duration: Theme.Duration.hover), value: hovered)
                .opacity((role == .primary || role == .destructive || isEnabled) ? 1 : 0.45)
                .onHover { hovered = $0 }
        }

        private var fill: Color {
            switch role {
            case .primary:
                if !isEnabled { return DashboardPalette.surfaceStrong }
                return (configuration.isPressed || hovered)
                    ? DashboardPalette.rauschPressed
                    : DashboardPalette.rausch
            case .destructive:
                if !isEnabled { return DashboardPalette.destructiveDisabledFill }
                return (configuration.isPressed || hovered)
                    ? DashboardPalette.destructiveFillPressed
                    : DashboardPalette.destructiveFill
            case .standard, .cancel:
                if configuration.isPressed {
                    return Theme.Colors.controlPressed
                } else if hovered {
                    return Theme.Colors.controlHover
                } else {
                    return Theme.Colors.controlSurface
                }
            }
        }

        private var labelColor: Color {
            switch role {
            case .standard: .primary
            case .primary: isEnabled ? DashboardPalette.onAccent : DashboardPalette.muted
            case .cancel: Theme.Colors.textSecondary
            case .destructive: isEnabled ? Color.white : DashboardPalette.errorText
            }
        }
    }
}

extension ButtonStyle where Self == ModalActionButtonStyle {
    static func modalAction(
        _ role: ModalActionButtonStyle.Role, fillsWidth: Bool = true
    ) -> ModalActionButtonStyle {
        ModalActionButtonStyle(role: role, fillsWidth: fillsWidth)
    }
}
