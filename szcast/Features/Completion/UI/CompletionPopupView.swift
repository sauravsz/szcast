import SwiftUI

/// Root SwiftUI surface for the contextual completion popup.
struct CompletionPopupView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    let coordinator: CompletionCoordinator

    var body: some View {
        let clamped = coordinator.appearance.clamped().value
        let isLightSurface = resolvedIsLightSurface(appearance: clamped)
        let solidFontColor = (clamped.material == .solid)
            ? clamped.fontColorHex.flatMap(CompletionHexColor.parse)
            : nil
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        let bodyStack = VStack(spacing: 0) {
            CompletionQueryBar(
                trigger: coordinator.activeTrigger,
                rawQuery: coordinator.rawQuery,
                activeScopeLabel: activeScopeLabel,
                isRexBrowserMode: coordinator.isRexBrowserMode,
                remoteHost: coordinator.activeRemoteHost,
                statusBanner: coordinator.statusBanner,
                isSecureInputBanner: coordinator.isSecureInputPaused,
                isLightSurface: isLightSurface,
                fontSize: CGFloat(clamped.fontSize),
                solidFontColor: solidFontColor)
            CompletionHairline(isLightSurface: isLightSurface)
            CompletionContentArea(
                coordinator: coordinator,
                appearance: clamped,
                isLightSurface: isLightSurface,
                solidFontColor: solidFontColor)
            CompletionHairline(isLightSurface: isLightSurface)
            CompletionFooterBar(
                trigger: coordinator.activeTrigger,
                isRexBrowserMode: coordinator.isRexBrowserMode,
                isLightSurface: isLightSurface)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        surface(content: bodyStack, shape: shape, appearance: clamped, isLightSurface: isLightSurface)
            .clipShape(shape)
    }

    private var activeScopeLabel: String? {
        guard case .scoped(_, _, let rawScope) = coordinator.parsedQuery.mode else { return nil }
        return "@\(rawScope)"
    }

    private func resolvedIsLightSurface(appearance: CompletionAppearance) -> Bool {
        if appearance.material == .solid {
            return appearance.solidTone == .light
        }
        return colorScheme == .light
    }

    @ViewBuilder
    private func surface<Content: View>(
        content: Content,
        shape: RoundedRectangle,
        appearance: CompletionAppearance,
        isLightSurface: Bool
    ) -> some View {
        let increased = contrast == .increased
        let solidFill: Color = isLightSurface
            ? Color(red: 0.96, green: 0.96, blue: 0.97)
            : Color(red: 0.11, green: 0.11, blue: 0.13)
        let borderColor: Color = isLightSurface
            ? Color.black.opacity(increased ? 0.35 : 0.12)
            : Color.white.opacity(increased ? 0.42 : 0.14)

        if appearance.material == .glass && !reduceTransparency {
            content.glassSurface(in: shape, opaqueFill: solidFill)
        } else {
            content
                .background(shape.fill(solidFill))
                .overlay {
                    shape.stroke(borderColor, lineWidth: increased ? 2.0 : 1.0)
                }
        }
    }
}

private struct CompletionHairline: View {
    let isLightSurface: Bool

    var body: some View {
        Rectangle()
            .fill(isLightSurface ? Color.black.opacity(0.09) : Color.white.opacity(0.10))
            .frame(height: 1)
    }
}

private struct CompletionContentArea: View {
    let coordinator: CompletionCoordinator
    let appearance: CompletionAppearance
    let isLightSurface: Bool
    let solidFontColor: Color?

    var body: some View {
        HStack(spacing: 0) {
            mainPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if coordinator.showsDetailPane, let item = coordinator.selectedItem {
                Rectangle()
                    .fill(isLightSurface ? Color.black.opacity(0.09) : Color.white.opacity(0.10))
                    .frame(width: 1)
                CompletionDetailPane(
                    item: item,
                    width: CGFloat(appearance.detailWidth),
                    fontSize: CGFloat(appearance.fontSize),
                    badgePalette: appearance.badgePalette,
                    isFocused: coordinator.detailFocused,
                    scrollTick: coordinator.detailScrollTick,
                    scrollDirection: coordinator.detailScrollDirection,
                    isLightSurface: isLightSurface,
                    solidFontColor: solidFontColor)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var mainPane: some View {
        if coordinator.parsedQuery.mode == .empty {
            CompletionBrowserPane(
                categories: coordinator.visibleCategories,
                selectedCategory: coordinator.selectedCategory,
                activePane: coordinator.activePane,
                matches: coordinator.displayedMatches,
                selectedIndex: coordinator.selectedIndex,
                appearance: appearance,
                isLightSurface: isLightSurface,
                solidFontColor: solidFontColor,
                onSelectCategory: { coordinator.selectCategory($0) },
                onAcceptItem: { coordinator.acceptItem($0) })
        } else {
            CompletionResultList(
                matches: coordinator.displayedMatches,
                selectedIndex: coordinator.selectedIndex,
                appearance: appearance,
                isLightSurface: isLightSurface,
                solidFontColor: solidFontColor,
                emptyTitle: "No matching completions",
                emptySubtitle: coordinator.emptyListHint ?? "Try another term, @scope, or ? for help.",
                onAcceptItem: { coordinator.acceptItem($0) })
        }
    }
}

private struct CompletionQueryBar: View {
    let trigger: String
    let rawQuery: String
    let activeScopeLabel: String?
    let isRexBrowserMode: Bool
    let remoteHost: String?
    let statusBanner: String?
    let isSecureInputBanner: Bool
    let isLightSurface: Bool
    let fontSize: CGFloat
    let solidFontColor: Color?

    var body: some View {
        let primaryText = solidFontColor ?? (isLightSurface ? Color.black.opacity(0.9) : Color.white.opacity(0.94))
        let secondaryText = isLightSurface ? Color.black.opacity(0.45) : Color.white.opacity(0.46)

        HStack(spacing: 8) {
            if isRexBrowserMode || remoteHost != nil {
                CompletionRexBadge(
                    isRexBrowserMode: isRexBrowserMode,
                    remoteHost: remoteHost,
                    fontSize: fontSize,
                    isLightSurface: isLightSurface)
            } else {
                Text(trigger)
                    .font(.system(size: max(11, fontSize - 1), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor.opacity(isLightSurface ? 0.14 : 0.20)))
            }

            if let scope = activeScopeLabel {
                Text(scope)
                    .font(.system(size: max(11, fontSize - 1), weight: .medium, design: .monospaced))
                    .foregroundStyle(isLightSurface ? Color.black.opacity(0.75) : Color.white.opacity(0.86))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(isLightSurface ? Color.black.opacity(0.08) : Color.white.opacity(0.12)))
            }

            if rawQuery.isEmpty {
                Text("Search snippets, scopes (@), help (?)...")
                    .font(.system(size: fontSize))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
            } else {
                HStack(spacing: 1) {
                    Text(rawQuery)
                        .font(.system(size: fontSize))
                        .foregroundStyle(primaryText)
                        .lineLimit(1)
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: 1.5, height: fontSize + 2)
                }
            }

            Spacer(minLength: 4)

            if let banner = statusBanner {
                HStack(spacing: 4) {
                    Image(systemName: isSecureInputBanner ? "lock.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(banner)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.orange.opacity(0.15)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct CompletionBrowserPane: View {
    let categories: [CompletionCategory]
    let selectedCategory: CompletionCategory
    let activePane: CompletionCoordinator.Pane
    let matches: [CompletionMatch]
    let selectedIndex: Int
    let appearance: CompletionAppearance
    let isLightSurface: Bool
    let solidFontColor: Color?
    let onSelectCategory: (CompletionCategory) -> Void
    let onAcceptItem: (CompletionItem) -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(categories) { category in
                    CompletionSidebarRow(
                        category: category,
                        isSelected: category == selectedCategory,
                        isPaneFocused: activePane == .sidebar,
                        isLightSurface: isLightSurface,
                        onSelect: { onSelectCategory(category) })
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(width: 126)
            .frame(maxHeight: .infinity)
            .overlay {
                if activePane == .sidebar {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.42), lineWidth: 1)
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }

            Rectangle()
                .fill(isLightSurface ? Color.black.opacity(0.08) : Color.white.opacity(0.09))
                .frame(width: 1)

            CompletionResultList(
                matches: matches,
                selectedIndex: selectedIndex,
                appearance: appearance,
                isLightSurface: isLightSurface,
                solidFontColor: solidFontColor,
                emptyTitle: "No \(selectedCategory.title.lowercased()) items yet",
                emptySubtitle: "Type a query or pick another category.",
                onAcceptItem: onAcceptItem)
                .overlay {
                    if activePane == .list {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.28), lineWidth: 1)
                            .padding(3)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

private struct CompletionSidebarRow: View {
    let category: CompletionCategory
    let isSelected: Bool
    let isPaneFocused: Bool
    let isLightSurface: Bool
    let onSelect: () -> Void

    var body: some View {
        let selectedFill: Color = isPaneFocused
            ? Color.accentColor.opacity(isLightSurface ? 0.22 : 0.30)
            : Color.accentColor.opacity(isLightSurface ? 0.12 : 0.16)
        let foreground: Color = isSelected
            ? (isLightSurface ? Color.black.opacity(0.92) : Color.white.opacity(0.96))
            : (isLightSurface ? Color.black.opacity(0.65) : Color.white.opacity(0.70))

        Button(action: onSelect) {
            HStack(spacing: 7) {
                Image(systemName: category.symbolName)
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 14)
                    .foregroundStyle(isSelected ? Color.accentColor : foreground.opacity(0.85))
                Text(category.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? selectedFill : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct CompletionResultList: View {
    let matches: [CompletionMatch]
    let selectedIndex: Int
    let appearance: CompletionAppearance
    let isLightSurface: Bool
    let solidFontColor: Color?
    let emptyTitle: String
    let emptySubtitle: String
    let onAcceptItem: (CompletionItem) -> Void

    var body: some View {
        if matches.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(isLightSurface ? Color.black.opacity(0.32) : Color.white.opacity(0.34))
                Text(emptyTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isLightSurface ? Color.black.opacity(0.66) : Color.white.opacity(0.70))
                Text(emptySubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(isLightSurface ? Color.black.opacity(0.45) : Color.white.opacity(0.45))
                    .multilineTextAlignment(.center)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(matches.enumerated()), id: \.element.item.id) { index, match in
                            CompletionRowView(
                                item: match.item,
                                highlights: match.labelHighlights,
                                isSelected: index == selectedIndex,
                                badgePalette: appearance.badgePalette,
                                fontSize: CGFloat(appearance.fontSize),
                                rowPadding: CGFloat(appearance.rowPadding),
                                rowHeight: CGFloat(appearance.rowHeight),
                                solidFontColor: solidFontColor,
                                isLightSurface: isLightSurface,
                                onSelect: { onAcceptItem(match.item) })
                                .id(index)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: selectedIndex) { _, newIndex in
                    guard matches.indices.contains(newIndex) else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
            }
        }
    }
}

private struct CompletionRowView: View {
    let item: CompletionItem
    let highlights: [Range<Int>]
    let isSelected: Bool
    let badgePalette: CompletionBadgePalette
    let fontSize: CGFloat
    let rowPadding: CGFloat
    let rowHeight: CGFloat
    let solidFontColor: Color?
    let isLightSurface: Bool
    let onSelect: () -> Void

    var body: some View {
        let baseLabelColor = solidFontColor
            ?? (isLightSurface ? Color.black.opacity(0.90) : Color.white.opacity(0.94))
        let secondaryColor = isLightSurface ? Color.black.opacity(0.52) : Color.white.opacity(0.54)
        let rowBackground: Color = isSelected
            ? Color.accentColor.opacity(isLightSurface ? 0.18 : 0.28)
            : Color.clear

        Button(action: onSelect) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(CompletionTextHighlight.attributedLabel(
                        text: item.label,
                        ranges: highlights,
                        baseColor: baseLabelColor,
                        accentColor: Color.accentColor))
                        .font(.system(size: fontSize, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)

                    if let subtitle = subtitleText {
                        Text(subtitle)
                            .font(.system(size: max(10, fontSize - 2)))
                            .foregroundStyle(secondaryColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 6)
                CompletionBadgePill(
                    label: item.badge,
                    palette: badgePalette,
                    isLightSurface: isLightSurface,
                    isSelected: isSelected)
            }
            .padding(.horizontal, max(6, rowPadding))
            .frame(minHeight: rowHeight)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(rowBackground))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var subtitleText: String? {
        if let description = item.description, !description.isEmpty {
            return description
        }
        if let expansion = item.expansion, !expansion.isEmpty, expansion != item.label {
            return expansion.replacingOccurrences(of: "\n", with: " ")
        }
        return item.url
    }
}

struct CompletionBadgePill: View {
    let label: String
    let palette: CompletionBadgePalette
    let isLightSurface: Bool
    var isSelected = false

    var body: some View {
        let style = CompletionBadgeStyle.resolve(
            label: label, palette: palette, isLightSurface: isLightSurface, isSelected: isSelected)
        Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(style.foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(style.background))
    }
}

private struct CompletionDetailPane: View {
    let item: CompletionItem
    let width: CGFloat
    let fontSize: CGFloat
    let badgePalette: CompletionBadgePalette
    let isFocused: Bool
    let scrollTick: Int
    let scrollDirection: Int
    let isLightSurface: Bool
    let solidFontColor: Color?

    @State private var scrollIndex = 0

    var body: some View {
        let lines = previewLines
        let titleColor = solidFontColor
            ?? (isLightSurface ? Color.black.opacity(0.92) : Color.white.opacity(0.95))
        let bodyColor = solidFontColor?.opacity(0.88)
            ?? (isLightSurface ? Color.black.opacity(0.76) : Color.white.opacity(0.80))
        let secondaryColor = isLightSurface ? Color.black.opacity(0.48) : Color.white.opacity(0.50)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.label)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(titleColor)
                    .lineLimit(2)
                Spacer(minLength: 4)
                CompletionBadgePill(
                    label: item.badge,
                    palette: badgePalette,
                    isLightSurface: isLightSurface,
                    isSelected: false)
            }

            Text(item.source.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(secondaryColor)
                .lineLimit(2)

            CompletionHairline(isLightSurface: isLightSurface)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                            Text(line.isEmpty ? " " : line)
                                .font(.system(
                                    size: max(11, fontSize - 1),
                                    design: usesMonospace ? .monospaced : .default))
                                .foregroundStyle(bodyColor)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(idx)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onChange(of: item.id) { _, _ in
                    scrollIndex = 0
                    proxy.scrollTo(0, anchor: .top)
                }
                .onChange(of: scrollTick) { _, _ in
                    guard scrollDirection != 0, !lines.isEmpty else { return }
                    let delta = scrollDirection < 0 ? -3 : 3
                    scrollIndex = min(max(0, scrollIndex + delta), lines.count - 1)
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(scrollIndex, anchor: scrollDirection < 0 ? .top : .bottom)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.accentColor.opacity(0.60), lineWidth: 1.5)
                    .padding(3)
                    .allowsHitTesting(false)
            }
        }
    }

    private var previewLines: [String] {
        let raw = item.previewText
        guard !raw.isEmpty else { return ["No preview available."] }
        return raw.components(separatedBy: "\n")
    }

    private var usesMonospace: Bool {
        switch item.source {
        case .path, .files, .npm, .make, .scripts, .git, .branch, .tag, .remote, .url:
            true
        default:
            item.previewText.contains("\n")
        }
    }
}

private struct CompletionRexBadge: View {
    let isRexBrowserMode: Bool
    let remoteHost: String?
    let fontSize: CGFloat
    let isLightSurface: Bool

    var body: some View {
        let label = badgeText
        Text(label)
            .font(.system(size: max(10, fontSize - 2), weight: .semibold, design: .monospaced))
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(isLightSurface ? 0.14 : 0.20)))
    }

    private var badgeText: String {
        switch (isRexBrowserMode, remoteHost) {
        case (true, let host?): "Rex · \(host)"
        case (true, nil): "Rex"
        case (false, let host?): "SSH · \(host)"
        case (false, nil): "SSH"
        }
    }
}

private struct CompletionFooterBar: View {
    let trigger: String
    let isRexBrowserMode: Bool
    let isLightSurface: Bool

    var body: some View {
        let muted = isLightSurface ? Color.black.opacity(0.50) : Color.white.opacity(0.52)

        HStack(spacing: 10) {
            CompletionHintItem(
                keys: isRexBrowserMode ? "↵" : "Tab / ↵",
                label: isRexBrowserMode ? "Expand/Open" : "Insert",
                isLightSurface: isLightSurface)
            CompletionHintItem(keys: "←→", label: isRexBrowserMode ? "Scopes" : "Panes", isLightSurface: isLightSurface)
            CompletionHintItem(keys: "Space", label: "Preview", isLightSurface: isLightSurface)
            if isRexBrowserMode {
                CompletionHintItem(keys: "/", label: "Search", isLightSurface: isLightSurface)
                CompletionHintItem(keys: "⌘C", label: "Raw", isLightSurface: isLightSurface)
                CompletionHintItem(keys: "Esc", label: "Clear/Close", isLightSurface: isLightSurface)
            } else {
                CompletionHintItem(keys: "↑↓", label: "Move", isLightSurface: isLightSurface)
                CompletionHintItem(keys: "Esc", label: "Close", isLightSurface: isLightSurface)
            }
            Spacer(minLength: 4)
            CompletionHintItem(keys: "\(trigger)?", label: "Help", isLightSurface: isLightSurface)
        }
        .foregroundStyle(muted)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

private struct CompletionHintItem: View {
    let keys: String
    let label: String
    let isLightSurface: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(isLightSurface ? Color.black.opacity(0.72) : Color.white.opacity(0.76))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isLightSurface ? Color.black.opacity(0.07) : Color.white.opacity(0.10)))
            Text(label)
                .font(.system(size: 10.5))
                .lineLimit(1)
        }
    }
}

enum CompletionBadgeStyle {
    struct Colors {
        let foreground: Color
        let background: Color
    }

    static func resolve(
        label: String,
        palette: CompletionBadgePalette,
        isLightSurface: Bool,
        isSelected: Bool = false
    ) -> Colors {
        switch palette {
        case .minimal:
            let fg = minimalForeground(for: label, isLightSurface: isLightSurface)
            let bg: Color = isSelected
                ? (isLightSurface ? Color.black.opacity(0.08) : Color.white.opacity(0.11))
                : .clear
            return Colors(foreground: fg, background: bg)
        case .pastel:
            let hue = stableHue(for: label)
            return Colors(
                foreground: isLightSurface
                    ? Color(hue: hue, saturation: 0.55, brightness: 0.42)
                    : Color(hue: hue, saturation: 0.45, brightness: 0.90),
                background: Color(hue: hue, saturation: 0.45, brightness: isLightSurface ? 0.92 : 0.36)
                    .opacity(isLightSurface ? 0.65 : 0.55))
        case .saturated:
            let hue = stableHue(for: label)
            return Colors(
                foreground: Color.white,
                background: Color(hue: hue, saturation: 0.72, brightness: isLightSurface ? 0.54 : 0.48))
        }
    }

    private static func minimalForeground(for label: String, isLightSurface: Bool) -> Color {
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "SKILL", "SKL":
            return isLightSurface
                ? Color(red: 0.55, green: 0.16, blue: 0.78)
                : Color(red: 0.75, green: 0.46, blue: 0.98)
        case "NPM", "MAKE", "RUN", "SCRIPT":
            return isLightSurface
                ? Color(red: 0.02, green: 0.48, blue: 0.64)
                : Color(red: 0.22, green: 0.76, blue: 0.94)
        case "GIT", "BR", "TAG", "REM":
            return isLightSurface
                ? Color(red: 0.78, green: 0.22, blue: 0.14)
                : Color(red: 0.96, green: 0.38, blue: 0.25)
        case "USER", "TXT", "APP", "URL":
            return isLightSurface
                ? Color(red: 0.72, green: 0.44, blue: 0.02)
                : Color(red: 0.98, green: 0.68, blue: 0.18)
        case "FILE", "PATH":
            return isLightSurface
                ? Color(red: 0.14, green: 0.36, blue: 0.78)
                : Color(red: 0.50, green: 0.70, blue: 0.98)
        case "DOC":
            return isLightSurface
                ? Color(red: 0.10, green: 0.50, blue: 0.26)
                : Color(red: 0.36, green: 0.82, blue: 0.52)
        case "REC":
            return isLightSurface ? Color.black.opacity(0.55) : Color.white.opacity(0.62)
        default:
            return isLightSurface ? Color.black.opacity(0.60) : Color.white.opacity(0.68)
        }
    }

    private static func stableHue(for label: String) -> Double {
        var hash: UInt64 = 5_381
        for byte in label.utf8 {
            hash = ((hash &<< 5) &+ hash) &+ UInt64(byte)
        }
        return Double(hash % 360) / 360.0
    }
}

private enum CompletionTextHighlight {
    static func attributedLabel(
        text: String,
        ranges: [Range<Int>],
        baseColor: Color,
        accentColor: Color
    ) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.foregroundColor = baseColor
        let count = text.count
        guard count > 0, !ranges.isEmpty else { return attributed }

        for range in ranges {
            guard range.lowerBound >= 0,
                range.upperBound <= count,
                range.lowerBound < range.upperBound
            else { continue }
            let start = text.index(text.startIndex, offsetBy: range.lowerBound)
            let end = text.index(text.startIndex, offsetBy: range.upperBound)
            guard let attrStart = AttributedString.Index(start, within: attributed),
                let attrEnd = AttributedString.Index(end, within: attributed),
                attrStart < attrEnd
            else { continue }
            attributed[attrStart..<attrEnd].foregroundColor = accentColor
            attributed[attrStart..<attrEnd].inlinePresentationIntent = .stronglyEmphasized
        }
        return attributed
    }
}

enum CompletionHexColor {
    static func parse(_ raw: String) -> Color? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            trimmed.removeFirst()
        }
        guard trimmed.count == 6, let value = UInt64(trimmed, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        return Color(red: red, green: green, blue: blue)
    }
}
