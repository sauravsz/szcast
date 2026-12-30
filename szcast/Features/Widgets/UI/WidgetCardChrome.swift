import SwiftUI

/// Horizontal width bucket derived from a widget's 12-unit grid span.
enum WidgetWidthClass: Sendable {
    case compact   // 3-4 units
    case medium    // 6 units
    case wide      // 8-12 units

    init(span: Int) {
        if span >= 8 {
            self = .wide
        } else if span >= 6 {
            self = .medium
        } else {
            self = .compact
        }
    }
}

/// Shared layout geometry for every card inside the Root Search widget row.
enum WidgetCardMetrics {
    static func cardHeight(metrics: InterfaceMetrics) -> CGFloat {
        metrics.size.widgetRowHeight
    }

    static func gutterWidth(metrics: InterfaceMetrics) -> CGFloat {
        metrics.scaled(8)
    }

    static func cornerRadius(metrics: InterfaceMetrics) -> CGFloat {
        metrics.radius.card
    }
}

/// Shared visual frame around every built-in and extension widget card.
struct WidgetCardChrome<Content: View>: View {
    @Environment(\.metrics) private var metrics
    let title: String
    let subtitle: String?
    let symbolName: String?
    let span: Int
    let slotIndex: Int?
    let pageCount: Int
    let currentPage: Int
    let isSelected: Bool
    let isDisabled: Bool
    let isLoading: Bool
    let errorMessage: String?
    let showSlotBadge: Bool
    let showPageControls: Bool
    let cornerRadii: (bottomLeading: CGFloat?, bottomTrailing: CGFloat?)
    let onSelectPage: ((Int) -> Void)?
    let onHeaderTap: (() -> Void)?
    @ViewBuilder let content: (WidgetWidthClass) -> Content

    @State private var isHovering = false

    init(
        title: String,
        subtitle: String? = nil,
        symbolName: String? = nil,
        span: Int,
        slotIndex: Int? = nil,
        pageCount: Int = 1,
        currentPage: Int = 0,
        isSelected: Bool = false,
        isDisabled: Bool = false,
        isLoading: Bool = false,
        errorMessage: String? = nil,
        showSlotBadge: Bool = false,
        showPageControls: Bool = true,
        bottomLeadingRadius: CGFloat? = nil,
        bottomTrailingRadius: CGFloat? = nil,
        onSelectPage: ((Int) -> Void)? = nil,
        onHeaderTap: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (WidgetWidthClass) -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.span = span
        self.slotIndex = slotIndex
        self.pageCount = pageCount
        self.currentPage = currentPage
        self.isSelected = isSelected
        self.isDisabled = isDisabled
        self.isLoading = isLoading
        self.errorMessage = errorMessage
        self.showSlotBadge = showSlotBadge
        self.showPageControls = showPageControls
        self.cornerRadii = (bottomLeadingRadius, bottomTrailingRadius)
        self.onSelectPage = onSelectPage
        self.onHeaderTap = onHeaderTap
        self.content = content
    }

    private var widthClass: WidgetWidthClass { WidgetWidthClass(span: span) }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.xs) {
            header
            content(widthClass)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, metrics.scaled(10))
        .padding(.vertical, metrics.scaled(8))
        .frame(maxWidth: .infinity)
        .frame(height: WidgetCardMetrics.cardHeight(metrics: metrics))
        .background(cardBackground)
        .overlay(cardBorder)
        .overlay(alignment: .topTrailing) {
            if showSlotBadge, let slotIndex {
                WidgetKeyBadge(label: "⌘\(slotIndex + 1)")
                    .padding(metrics.scaled(6))
            }
        }
        .opacity(isDisabled ? 0.65 : 1)
        .contentShape(cardShape)
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var header: some View {
        HStack(spacing: metrics.spacing.xs) {
            if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: metrics.scaled(11), weight: .semibold))
                    .foregroundStyle(isDisabled ? Theme.Colors.textTertiary : Theme.Colors.textSecondary)
            }
            Text(title)
                .font(metrics.typography.sectionHeader)
                .foregroundStyle(isSelected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .lineLimit(1)
            if let subtitle, !subtitle.isEmpty, widthClass != .compact {
                Text(subtitle)
                    .font(.system(size: metrics.scaled(10)))
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            if isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.68)
            } else if let errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: metrics.scaled(10)))
                    .foregroundStyle(DashboardPalette.errorText)
                    .tooltip(errorMessage, alignment: .trailing, edge: .bottom)
            }
            if showPageControls && pageCount > 1, let onSelectPage {
                WidgetPageControls(
                    pageCount: pageCount,
                    currentPage: currentPage,
                    onSelectPage: onSelectPage)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onHeaderTap?()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(onHeaderTap != nil ? .isButton : [])
        .accessibilityAction {
            onHeaderTap?()
        }
    }

    private var cardShape: UnevenRoundedRectangle {
        let base = WidgetCardMetrics.cornerRadius(metrics: metrics)
        return UnevenRoundedRectangle(
            topLeadingRadius: base,
            bottomLeadingRadius: cornerRadii.bottomLeading ?? base,
            bottomTrailingRadius: cornerRadii.bottomTrailing ?? base,
            topTrailingRadius: base,
            style: .continuous)
    }

    private var cardBackground: some View {
        cardShape.fill(
            isSelected ? Theme.Colors.selection : (isHovering ? Theme.Colors.rowHover : Theme.Colors.cardFill))
    }

    private var cardBorder: some View {
        cardShape.strokeBorder(
            isSelected ? Color.accentColor.opacity(0.75) : (isHovering ? Theme.Colors.border : Theme.Colors.cardStroke),
            lineWidth: isSelected ? 1.5 : 1)
    }
}

/// Shared empty, loading, disabled, or failed prompt inside a launcher widget card.
struct WidgetPlaceholder: View {
    @Environment(\.metrics) private var metrics
    let status: WidgetStatus
    var buttonTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.xs) {
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: metrics.spacing.sm) {
                if status.icon == .play {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: metrics.scaled(18)))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .accessibilityHidden(true)
                } else if status.icon == .none {
                    ProgressView()
                        .controlSize(.small)
                }
                VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                    Text(status.title)
                        .font(.system(size: metrics.scaled(12), weight: .medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.9)
                    if let detail = status.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: metrics.scaled(11)))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .padding(.top, metrics.spacing.xxs)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tooltip(status.helpText)
    }
}

/// Compact pagination strip (`<` dots `>`) shared by multi-page widgets.
struct WidgetPageControls: View {
    @Environment(\.metrics) private var metrics
    let pageCount: Int
    let currentPage: Int
    let onSelectPage: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button {
                let prev = currentPage > 0 ? currentPage - 1 : pageCount - 1
                onSelectPage(prev)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: metrics.scaled(8), weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(minWidth: 22, minHeight: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -4)
            .accessibilityLabel("Previous page")

            HStack(spacing: metrics.scaled(2.5)) {
                ForEach(0..<min(pageCount, 5), id: \.self) { index in
                    Circle()
                        .fill(
                            index == (currentPage % max(pageCount, 1))
                                ? Theme.Colors.textPrimary : Theme.Colors.textTertiary.opacity(0.5)
                        )
                        .frame(width: metrics.scaled(4), height: metrics.scaled(4))
                }
            }

            Button {
                let next = (currentPage + 1) % pageCount
                onSelectPage(next)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: metrics.scaled(8), weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(minWidth: 22, minHeight: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -4)
            .accessibilityLabel("Next page")
        }
    }
}

/// Small keycap badge shown on modifier-hold (`⌘1`..`⌘4`) or itemized shortcut indices.
struct WidgetKeyBadge: View {
    @Environment(\.metrics) private var metrics
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: metrics.scaled(10), weight: .medium).monospacedDigit())
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, metrics.scaled(5))
            .padding(.vertical, metrics.scaled(2))
            .background(
                RoundedRectangle(cornerRadius: metrics.radius.keyCap, style: .continuous)
                    .fill(Theme.Colors.panelOpaqueBackground.opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.radius.keyCap, style: .continuous)
                    .strokeBorder(Theme.Colors.border, lineWidth: 1)
            )
    }
}

/// Shared duration and clock formatters for Timer, Media, and Focus widgets.
enum WidgetDurationFormat {
    static func clock(_ rawSeconds: TimeInterval) -> String {
        let clamped = max(0, Int(rawSeconds.rounded(.down)))
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
