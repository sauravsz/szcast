import SwiftUI

/// Renders any `@raycast/api` `Widget.*` tree (`Charts`, `Gauges`, `List`, `Media`, `Stats`, `Status`, `Timer`)
/// alongside extension widget setup, loading, empty, and error states.
struct ExtensionWidgetCardView: View {
    @Environment(ExtensionManager.self) private var extensions
    @Environment(ExtensionWidgetManager.self) private var widgetManager
    @Environment(\.isDarkAppearance) private var isDark
    @Environment(\.metrics) private var metrics

    let slot: WidgetSlot
    let extensionName: String
    let widgetName: String
    let slotIndex: Int?
    let page: Int
    let isSelected: Bool
    let showSlotBadge: Bool
    let showItemBadges: Bool
    var bottomLeadingRadius: CGFloat?
    var bottomTrailingRadius: CGFloat?
    let onSetPage: (Int) -> Void
    let onConfigure: () -> Void
    let onShowError: (String) -> Void
    let onPrimaryActionFallback: () -> Void

    private var owner: InstalledExtension? { extensions.extensionNamed(extensionName) }
    private var widgetMeta: ExtensionWidget? { owner?.widget(named: widgetName) }
    private var title: String { widgetMeta?.title ?? widgetName }
    private var tree: RenderTree? { widgetManager.renderTree(for: slot.id) }
    private var status: ExtensionWidgetStatus { widgetManager.status(for: slot.id) }
    private var isLoading: Bool {
        widgetManager.isLoading(slot.id) || tree?.activeRoot?.bool("isLoading") == true
    }

    var body: some View {
        let root = tree?.activeRoot
        let totalPages = root.map { pageCount(for: $0) } ?? 1

        WidgetCardChrome(
            title: title,
            symbolName: root == nil ? "puzzlepiece.extension.fill" : nil,
            span: slot.span,
            slotIndex: slotIndex,
            pageCount: totalPages,
            currentPage: min(page, max(0, totalPages - 1)),
            isSelected: isSelected,
            isLoading: isLoading,
            errorMessage: status.errorMessage,
            showSlotBadge: showSlotBadge,
            bottomLeadingRadius: bottomLeadingRadius,
            bottomTrailingRadius: bottomTrailingRadius,
            onSelectPage: onSetPage,
            onHeaderTap: { dispatchFirstHandler(in: root) }
        ) { widthClass in
            cardBody(root: root, widthClass: widthClass)
        }
    }

    @ViewBuilder
    private func cardBody(root: RenderNode?, widthClass: WidgetWidthClass) -> some View {
        if case .missingRequiredPreferences = status {
            WidgetPlaceholder(
                status: .missingPreferences,
                buttonTitle: String(localized: "Configure"),
                action: onConfigure)
        } else if let root, let kind = ExtensionWidgetTemplateKind(nodeType: root.type) {
            templateBody(kind: kind, root: root, widthClass: widthClass)
        } else if case .failed(let message) = status {
            WidgetPlaceholder(
                status: WidgetStatus(title: title, detail: message),
                buttonTitle: String(localized: "Show Widget Error"),
                action: { onShowError(message) })
        } else if isLoading {
            WidgetPlaceholder(status: .loading(title, detail: String(localized: "Updating…")))
        } else {
            WidgetPlaceholder(
                status: .noExtensionContent,
                buttonTitle: String(localized: "Refresh"),
                action: { widgetManager.refresh(widgetID: slot.id, forceRestart: true) })
        }
    }

    @ViewBuilder
    private func templateBody(
        kind: ExtensionWidgetTemplateKind,
        root: RenderNode,
        widthClass: WidgetWidthClass
    ) -> some View {
        if root.children.isEmpty, let empty = root.node("emptyState") {
            emptyStateView(empty)
        } else {
            switch kind {
            case .charts:
                chartsView(root: root, widthClass: widthClass)
            case .gauges:
                gaugesView(root: root, widthClass: widthClass)
            case .list:
                listView(root: root, widthClass: widthClass)
            case .media:
                mediaView(root: root)
            case .stats:
                statsView(root: root, widthClass: widthClass)
            case .status:
                statusView(root: root)
            case .timer:
                timerView(root: root)
            }
        }
    }

    // MARK: - 1. Charts

    private func chartsView(root: RenderNode, widthClass: WidgetWidthClass) -> some View {
        let items = root.children.filter { $0.type == "Widget.Charts.Item" }
        let clamped = items.isEmpty ? 0 : min(max(0, page), items.count - 1)
        return Group {
            if let item = items[safe: clamped] {
                VStack(alignment: .leading, spacing: metrics.scaled(4)) {
                    HStack {
                        Text(item.string("title") ?? "")
                            .font(.system(size: metrics.scaled(11.5), weight: .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let text = firstAccessoryText(item) {
                            Text(text)
                                .font(.system(size: metrics.scaled(10.5)).monospacedDigit())
                                .foregroundStyle(Theme.Colors.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    WidgetSparklineCanvas(item: item, isDark: isDark)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(widthClass == .compact ? 0.95 : 1)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    dispatchFirstHandler(in: item) ?? dispatchFirstHandler(in: root)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    dispatchFirstHandler(in: item) ?? dispatchFirstHandler(in: root)
                }
            }
        }
    }

    // MARK: - 2. Gauges

    private func gaugesView(root: RenderNode, widthClass: WidgetWidthClass) -> some View {
        let items = root.children.filter { $0.type == "Widget.Gauges.Item" }
        let isDial = root.string("variant") == "dial"
        let perPage = widthClass == .compact ? 2 : (widthClass == .medium ? 3 : 4)
        let slice = slicePage(items, perPage: perPage)

        return HStack(spacing: metrics.spacing.sm) {
            ForEach(Array(slice.enumerated()), id: \.element.id) { index, item in
                let fraction = item.double("fraction") ?? 0
                let tint = ExtensionImage.color(item.props["color"], isDark: isDark) ?? .accentColor
                Button {
                    dispatchFirstHandler(in: item) ?? dispatchFirstHandler(in: root)
                } label: {
                    VStack(spacing: metrics.scaled(3)) {
                        ZStack {
                            GaugeRingShape(fraction: fraction, isDial: isDial, tint: tint)
                            Text(item.string("value") ?? "\(Int((fraction * 100).rounded()))%")
                                .font(.system(size: metrics.scaled(10), weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .lineLimit(1)
                        }
                        .frame(width: metrics.scaled(42), height: metrics.scaled(42))

                        Text(item.string("title") ?? "")
                            .font(.system(size: metrics.scaled(10)))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .opacity(item.bool("isStale") == true ? 0.5 : 1)
                    .overlay(alignment: .topTrailing) {
                        if showItemBadges { WidgetKeyBadge(label: "\(index + 1)") }
                    }
                    .tooltip(item.string("tooltip").flatMap { $0.isEmpty ? nil : $0 })
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: - 3. List

    private func listView(root: RenderNode, widthClass: WidgetWidthClass) -> some View {
        let items = root.children.filter { $0.type == "Widget.List.Item" }
        let isRows = root.string("layout") == "rows"
        let perPage = isRows ? 3 : (widthClass == .compact ? 2 : (widthClass == .medium ? 4 : 6))
        let slice = slicePage(items, perPage: perPage)

        return Group {
            if isRows {
                VStack(alignment: .leading, spacing: metrics.scaled(4)) {
                    ForEach(Array(slice.enumerated()), id: \.element.id) { index, item in
                        listRowButton(item: item, root: root, index: index)
                    }
                }
            } else {
                let cols = Array(
                    repeating: GridItem(.flexible(), spacing: metrics.spacing.xs),
                    count: widthClass == .compact ? 1 : 2)
                LazyVGrid(columns: cols, alignment: .leading, spacing: metrics.scaled(4)) {
                    ForEach(Array(slice.enumerated()), id: \.element.id) { index, item in
                        listRowButton(item: item, root: root, index: index)
                    }
                }
            }
        }
    }

    private func listRowButton(item: RenderNode, root: RenderNode, index: Int) -> some View {
        Button {
            dispatchFirstHandler(in: item) ?? dispatchFirstHandler(in: root)
        } label: {
            HStack(spacing: metrics.spacing.xs) {
                if let resolved = ExtensionImage.resolve(
                    item.props["icon"], assetsPath: owner?.assetsPath, isDark: isDark)
                {
                    ExtensionIconView(resolved: resolved, size: metrics.scaled(14))
                }
                Text(item.string("title") ?? "")
                    .font(.system(size: metrics.scaled(11.5), weight: .medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                if let subtitle = item.string("subtitle"), !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: metrics.scaled(10.5)))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                if let acc = firstAccessoryText(item) {
                    Text(acc)
                        .font(.system(size: metrics.scaled(10)))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
                if showItemBadges {
                    WidgetKeyBadge(label: "\(index + 1)")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Media

    private func mediaView(root: RenderNode) -> some View {
        let media = root.props["media"]?.objectValue
        let title = media?["title"]?.stringValue ?? ""
        let artist = media?["artist"]?.stringValue
        let duration = media?["duration"]?.doubleValue
        let position = media?["position"]?.doubleValue ?? 0
        let observedMs = media?["observedAt"]?.doubleValue ?? Date().timeIntervalSince1970 * 1000
        let observedAt = Date(timeIntervalSince1970: observedMs / 1000)
        let isPlaying = media?["isPlaying"]?.boolValue == true

        return VStack(alignment: .leading, spacing: metrics.scaled(6)) {
            HStack(spacing: metrics.spacing.sm) {
                if let resolved = ExtensionImage.resolve(
                    media?["artwork"], assetsPath: owner?.assetsPath, isDark: isDark)
                {
                    ExtensionIconView(resolved: resolved, size: metrics.scaled(34))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: metrics.scaled(12), weight: .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    if let artist, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: metrics.scaled(10.5)))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                HStack(spacing: metrics.scaled(5)) {
                    if let prev = root.handler("onPrevious") {
                        Button { widgetManager.dispatchAction(widgetID: slot.id, handlerID: prev) } label: {
                            Image(systemName: "backward.fill").font(.system(size: metrics.scaled(11)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Previous track")
                    }
                    if let toggle = root.handler("onTogglePlayback") {
                        Button { widgetManager.dispatchAction(widgetID: slot.id, handlerID: toggle) } label: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: metrics.scaled(11)))
                                .frame(width: metrics.scaled(22), height: metrics.scaled(22))
                                .background(Circle().fill(Theme.Colors.controlSurface))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isPlaying ? String(localized: "Pause") : String(localized: "Play"))
                    }
                    if let next = root.handler("onNext") {
                        Button { widgetManager.dispatchAction(widgetID: slot.id, handlerID: next) } label: {
                            Image(systemName: "forward.fill").font(.system(size: metrics.scaled(11)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Next track")
                    }
                }
            }
            if let duration, duration > 0 {
                ExtensionMediaProgressLeaf(
                    position: position,
                    duration: duration,
                    observedAt: observedAt,
                    isPlaying: isPlaying)
            }
        }
    }

    // MARK: - 5. Stats

    private func statsView(root: RenderNode, widthClass: WidgetWidthClass) -> some View {
        let items = root.children.filter { $0.type == "Widget.Stats.Item" }
        let perPage = widthClass == .compact ? 2 : (widthClass == .medium ? 3 : 4)
        let slice = slicePage(items, perPage: perPage)

        return HStack(spacing: metrics.spacing.sm) {
            ForEach(Array(slice.enumerated()), id: \.element.id) { index, item in
                let tint = ExtensionImage.color(item.props["color"], isDark: isDark) ?? .accentColor
                Button {
                    dispatchFirstHandler(in: item) ?? dispatchFirstHandler(in: root)
                } label: {
                    VStack(alignment: .leading, spacing: metrics.scaled(3)) {
                        Text(item.string("title") ?? "")
                            .font(.system(size: metrics.scaled(10)))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .lineLimit(1)
                        Text(item.string("value") ?? "")
                            .font(.system(size: metrics.scaled(16), weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                        if let fraction = item.double("fraction") {
                            ProgressView(value: min(max(0, fraction), 1))
                                .progressViewStyle(.linear)
                                .tint(tint)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(item.bool("isStale") == true ? 0.5 : 1)
                    .overlay(alignment: .topTrailing) {
                        if showItemBadges { WidgetKeyBadge(label: "\(index + 1)") }
                    }
                    .tooltip(item.string("tooltip").flatMap { $0.isEmpty ? nil : $0 })
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: - 6. Status

    private func statusView(root: RenderNode) -> some View {
        VStack(alignment: .leading, spacing: metrics.scaled(3)) {
            Spacer(minLength: 0)
            Text(root.string("title") ?? "")
                .font(.system(size: metrics.scaled(14), weight: .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(2)
            if let subtitle = root.string("subtitle"), !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: metrics.scaled(11.5)))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            dispatchFirstHandler(in: root)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            dispatchFirstHandler(in: root)
        }
    }

    // MARK: - 7. Timer

    private func timerView(root: RenderNode) -> some View {
        let tint = ExtensionImage.color(root.props["color"], isDark: isDark) ?? .accentColor
        return ExtensionTimerLeaf(
            title: root.string("title") ?? "",
            subtitle: root.string("subtitle"),
            endsAtMs: root.double("endsAt"),
            startedAtMs: root.double("startedAt"),
            duration: root.double("duration"),
            pausedAtMs: root.double("pausedAt"),
            tint: tint)
            .contentShape(Rectangle())
            .onTapGesture {
                dispatchFirstHandler(in: root)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                dispatchFirstHandler(in: root)
            }
    }

    // MARK: - Shared Helpers

    private func emptyStateView(_ node: RenderNode) -> some View {
        VStack(alignment: .leading, spacing: metrics.scaled(2)) {
            Spacer(minLength: 0)
            Text(node.string("title") ?? "")
                .font(.system(size: metrics.scaled(12), weight: .medium))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
            if let sub = node.string("subtitle"), !sub.isEmpty {
                Text(sub)
                    .font(.system(size: metrics.scaled(10.5)))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private func pageCount(for root: RenderNode) -> Int {
        let widthClass = WidgetWidthClass(span: slot.span)
        switch root.type {
        case "Widget.Charts":
            let count = root.children.filter { $0.type == "Widget.Charts.Item" }.count
            return max(1, count)
        case "Widget.Gauges", "Widget.Stats":
            let perPage = widthClass == .compact ? 2 : (widthClass == .medium ? 3 : 4)
            let count = root.children.count
            return max(1, Int(ceil(Double(count) / Double(perPage))))
        case "Widget.List":
            let isRows = root.string("layout") == "rows"
            let perPage = isRows ? 3 : (widthClass == .compact ? 2 : (widthClass == .medium ? 4 : 6))
            return max(1, Int(ceil(Double(root.children.count) / Double(perPage))))
        default:
            return 1
        }
    }

    private func slicePage(_ items: [RenderNode], perPage: Int) -> [RenderNode] {
        guard !items.isEmpty, perPage > 0 else { return [] }
        let totalPages = max(1, Int(ceil(Double(items.count) / Double(perPage))))
        let clamped = min(max(0, page), totalPages - 1)
        let start = clamped * perPage
        return Array(items[start..<min(items.count, start + perPage)])
    }

    private func firstAccessoryText(_ item: RenderNode) -> String? {
        guard let arr = item.props["accessories"]?.arrayValue, let first = arr.first else { return nil }
        return first.stringValue ?? first.objectValue?["text"]?.stringValue
    }

    @discardableResult
    private func dispatchFirstHandler(in node: RenderNode?) -> Void? {
        guard let node, let panel = node.node("actions") else { return nil }
        for action in Self.flattenedActions(in: panel) {
            if let handlerID = action.handler("onAction") {
                widgetManager.dispatchAction(widgetID: slot.id, handlerID: handlerID)
                return ()
            }
        }
        onPrimaryActionFallback()
        return ()
    }

    static func flattenedActions(in actionsContainer: RenderNode) -> [RenderNode] {
        var out: [RenderNode] = []
        for child in actionsContainer.children {
            if child.type == "Action" {
                out.append(child)
            } else if child.type == "ActionPanel.Section" {
                out.append(contentsOf: child.children.filter { $0.type == "Action" })
            }
        }
        return out
    }
}

private struct GaugeRingShape: View {
    let fraction: Double
    let isDial: Bool
    let tint: Color

    var body: some View {
        let clamped = min(max(0, fraction), 1)
        let trimStart: CGFloat = isDial ? 0.15 : 0
        let trimSpan: CGFloat = isDial ? 0.70 : 1.0
        ZStack {
            Circle()
                .trim(from: trimStart, to: trimStart + trimSpan)
                .stroke(Theme.Colors.controlSurface, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(isDial ? 90 : -90))
            Circle()
                .trim(from: trimStart, to: trimStart + trimSpan * clamped)
                .stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(isDial ? 90 : -90))
        }
    }
}

private struct WidgetSparklineCanvas: View {
    let item: RenderNode
    let isDark: Bool

    var body: some View {
        GeometryReader { geo in
            let tint = ExtensionImage.color(item.props["color"], isDark: isDark) ?? .accentColor
            let timed = item.bool("timed") == true
            let rawPoints = item.props["points"]?.arrayValue ?? []
            let coords = normalizedPoints(rawPoints: rawPoints, timed: timed)

            Canvas { ctx, size in
                guard coords.count >= 2 else { return }
                let xs = coords.compactMap { $0?.x }
                let ys = coords.compactMap { $0?.y }
                guard let minYData = ys.min(), let maxYData = ys.max() else { return }
                let minY = item.double("min") ?? minYData
                let maxY = item.double("max") ?? maxYData
                let spanY = max(maxY - minY, 0.0001)
                let minX = item.double("start") ?? (xs.min() ?? 0)
                let maxX = item.double("end") ?? (xs.max() ?? 1)
                let spanX = max(maxX - minX, 0.0001)

                if let ref = item.double("referenceLine") {
                    let yPos = size.height - CGFloat((ref - minY) / spanY) * size.height
                    var refPath = Path()
                    refPath.move(to: CGPoint(x: 0, y: yPos))
                    refPath.addLine(to: CGPoint(x: size.width, y: yPos))
                    ctx.stroke(
                        refPath,
                        with: .color(Theme.Colors.textTertiary),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }

                var strokePath = Path()
                var startedSegment = false
                for entry in coords {
                    guard let pt = entry else {
                        startedSegment = false
                        continue
                    }
                    let px = CGFloat((pt.x - minX) / spanX) * size.width
                    let py = size.height - CGFloat((pt.y - minY) / spanY) * size.height
                    let cgPt = CGPoint(x: px, y: py)
                    if !startedSegment {
                        strokePath.move(to: cgPt)
                        startedSegment = true
                    } else {
                        strokePath.addLine(to: cgPt)
                    }
                }
                ctx.stroke(
                    strokePath,
                    with: .color(tint),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func normalizedPoints(
        rawPoints: [RenderValue],
        timed: Bool
    ) -> [(x: Double, y: Double)?] {
        rawPoints.enumerated().map { idx, value in
            if timed {
                guard let obj = value.objectValue,
                    let t = obj["time"]?.doubleValue,
                    let v = obj["value"]?.doubleValue
                else { return nil }
                return (t, v)
            }
            guard let v = value.doubleValue else { return nil }
            return (Double(idx), v)
        }
    }
}

private struct ExtensionMediaProgressLeaf: View {
    @Environment(\.metrics) private var metrics
    let position: Double
    let duration: Double
    let observedAt: Date
    let isPlaying: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: isPlaying ? 1 : 60)) { ctx in
            let current = isPlaying ? position + max(0, ctx.date.timeIntervalSince(observedAt)) : position
            let clamped = min(max(0, current), duration)
            ProgressView(value: clamped, total: duration)
                .progressViewStyle(.linear)
                .tint(Theme.Colors.textSecondary)
                .frame(height: metrics.scaled(4))
        }
    }
}

private struct ExtensionTimerLeaf: View {
    @Environment(\.metrics) private var metrics
    let title: String
    let subtitle: String?
    let endsAtMs: Double?
    let startedAtMs: Double?
    let duration: Double?
    let pausedAtMs: Double?
    let tint: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: pausedAtMs == nil ? 1 : 60)) { context in
            let effectiveNow = pausedAtMs.map { Date(timeIntervalSince1970: $0 / 1000) } ?? context.date
            let readouts = computeReadouts(now: effectiveNow)

            VStack(alignment: .leading, spacing: metrics.scaled(4)) {
                Text(title)
                    .font(.system(size: metrics.scaled(11.5), weight: .medium))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
                Text(WidgetDurationFormat.clock(readouts.seconds))
                    .font(.system(size: metrics.scaled(22), weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.Colors.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: metrics.scaled(10.5)))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                }
                if let fraction = readouts.fraction {
                    ProgressView(value: min(max(0, fraction), 1))
                        .progressViewStyle(.linear)
                        .tint(tint)
                }
            }
        }
    }

    private func computeReadouts(now: Date) -> (seconds: TimeInterval, fraction: Double?) {
        if let endsAtMs {
            let endsAt = Date(timeIntervalSince1970: endsAtMs / 1000)
            let remaining = max(0, endsAt.timeIntervalSince(now))
            let total: TimeInterval? = {
                if let duration, duration > 0 { return duration }
                if let startedAtMs {
                    return max(1, (endsAtMs - startedAtMs) / 1000)
                }
                return nil
            }()
            let fraction = total.map { min(1, max(0, 1 - remaining / $0)) }
            return (remaining, fraction)
        }
        if let startedAtMs {
            let startedAt = Date(timeIntervalSince1970: startedAtMs / 1000)
            let elapsed = max(0, now.timeIntervalSince(startedAt))
            let fraction = duration.flatMap { $0 > 0 ? min(1, elapsed / $0) : nil }
            return (elapsed, fraction)
        }
        return (duration ?? 0, nil)
    }
}
