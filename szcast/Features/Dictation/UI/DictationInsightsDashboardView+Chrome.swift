import AppKit
import SwiftUI

// MARK: - Interactive Leaf Chrome Components

/// Shared card shell: flat baseline, 14pt radius, hairline border, and single-tier hover elevation.
struct DashboardInteractiveCard<Content: View>: View {
    var highlightBorderOnHover: Bool = false
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false

    var body: some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: DashboardPalette.cardCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DashboardPalette.cardCornerRadius, style: .continuous)
                    .stroke(
                        isHovered
                            ? (highlightBorderOnHover ? DashboardPalette.rauschGlowStroke : DashboardPalette.hairlineHover)
                            : DashboardPalette.hairline,
                        lineWidth: 1
                    )
            )
            .scaleEffect(isHovered ? 1.012 : 1.0)
            .offset(y: isHovered ? -2 : 0)
            .shadow(
                color: isHovered ? DashboardPalette.hoverShadow : .clear,
                radius: isHovered ? 10 : 0,
                x: 0,
                y: isHovered ? 5 : 0
            )
            .animation(DashboardMetricsMotion.pop, value: isHovered)
            .onHover { isHovered = $0 }
    }
}

struct EngineStatusChip: View {
    let isEnabled: Bool
    let summary: String
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isEnabled ? DashboardPalette.liveGreen : DashboardPalette.muted)
                .frame(width: 7, height: 7)
            Text(summary)
                .dashboardFont(size: 11, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(isHovered ? DashboardPalette.surfaceSoft : .clear)
        .clipShape(Capsule())
        .animation(DashboardMetricsMotion.gentle, value: isHovered)
        .onHover { isHovered = $0 }
        .help(isEnabled ? "Active pipeline: \(summary)" : "Dictation is currently disabled")
    }
}

struct TimeWindowPillButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .dashboardFont(size: 11, weight: .semibold)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(
                    isSelected
                        ? DashboardPalette.selectedSegmentInk
                        : (isHovered ? DashboardPalette.ink : DashboardPalette.muted)
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(
                        isSelected
                            ? DashboardPalette.selectedSegmentBg
                            : (isHovered ? DashboardPalette.surfaceStrong : .clear)
                    )
                )
                .scaleEffect(isHovered && !isSelected ? 1.04 : 1.0)
        }
        .buttonStyle(.plain)
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .animation(DashboardMetricsMotion.gentle, value: isSelected)
        .onHover { isHovered = $0 }
    }
}

struct RauschActionOrbButton: View {
    @Environment(\.paletteThemePreset) private var themePreset
    let copiedNotice: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        _ = themePreset
        return Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: copiedNotice ? "checkmark" : "square.and.arrow.up")
                    .dashboardFont(size: 10.5, weight: .bold)
                Text(copiedNotice ? "Copied" : "Report")
                    .dashboardFont(size: 11, weight: .semibold)
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(DashboardPalette.onAccent)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(isHovered ? DashboardPalette.rauschPressed : DashboardPalette.rausch)
            )
            .scaleEffect(isHovered ? 1.04 : 1.0)
        }
        .buttonStyle(.plain)
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
        .help("Copy formatted Dictation Intelligence summary")
    }
}

struct CircleOverflowMenuButton: View {
    let onReset: () -> Void
    @State private var isHovered = false

    var body: some View {
        Menu {
            Button(role: .destructive, action: onReset) {
                Label("Reset Dictation Analytics", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .dashboardFont(size: 12, weight: .semibold)
                .foregroundStyle(isHovered ? DashboardPalette.ink : DashboardPalette.muted)
                .frame(width: 30, height: 30)
                .background(isHovered ? DashboardPalette.surfaceStrong : DashboardPalette.surfaceCard)
                .clipShape(Circle())
                .overlay(Circle().stroke(isHovered ? DashboardPalette.hairlineHover : DashboardPalette.hairline, lineWidth: 1))
                .scaleEffect(isHovered ? 1.05 : 1.0)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
        .help("Dashboard actions")
        .accessibilityLabel(String(localized: "Dashboard actions"))
    }
}

/// Interactive telemetry row that lifts and highlights cleanly on pointer hover.
struct HoverableStatRow<Trailing: View>: View {
    let icon: String
    let iconColor: Color
    let label: String
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    @State private var isHovered = false

    init(
        icon: String,
        iconColor: Color,
        label: String,
        detail: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.label = label
        self.detail = detail
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .dashboardFont(size: 12, weight: .medium)
                .foregroundStyle(isHovered ? DashboardPalette.rausch : iconColor)
                .frame(width: 24, height: 24)
                .background(isHovered ? DashboardPalette.rauschSoft : DashboardPalette.surfaceSoft)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .dashboardFont(size: 12, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .dashboardFont(size: 10.5)
                        .foregroundStyle(DashboardPalette.muted)
                }
            }

            Spacer(minLength: 6)

            trailing()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? DashboardPalette.surfaceSoft : .clear)
        )
        .offset(x: isHovered ? 2 : 0)
        .animation(DashboardMetricsMotion.pop, value: isHovered)
        .onHover { isHovered = $0 }
    }
}
