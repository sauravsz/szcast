import SwiftUI

/// One titled run of grid cells; `start` is the flat selection index of its first cell.
struct EmojiGridSection: Identifiable {
    let title: String
    let entries: [EmojiEntry]
    let start: Int

    var id: String { title }
}

enum EmojiGrid {
    struct BrowseKey: Equatable {
        let indexID: ObjectIdentifier
        let indexRevision: Int
        let pinnedID: ObjectIdentifier
        let pinnedRevision: Int
        let frequentID: ObjectIdentifier
        let frequentRevision: Int
        let filter: EmojiCategoryFilter
        let columns: EmojiGridColumns
    }

    @MainActor private static var browseMemo = Memo<BrowseKey, [EmojiGridSection]>()
    @MainActor private static var itemsMemo = Memo<BrowseKey, [EmojiGridItem]>()

    @MainActor
    static func browseKey(
        index: EmojiIndex, pinned: PinnedEmojiStore, frequent: FrequentEmojiStore,
        filter: EmojiCategoryFilter, columns: EmojiGridColumns
    ) -> BrowseKey {
        BrowseKey(
            indexID: ObjectIdentifier(index),
            indexRevision: index.revision,
            pinnedID: ObjectIdentifier(pinned),
            pinnedRevision: pinned.revision,
            frequentID: ObjectIdentifier(frequent),
            frequentRevision: frequent.revision,
            filter: filter,
            columns: columns)
    }

    @MainActor
    fileprivate static func gridItems(
        sections: [EmojiGridSection], columns: EmojiGridColumns, browseKey: BrowseKey?
    ) -> [EmojiGridItem] {
        func build() -> [EmojiGridItem] {
            var items: [EmojiGridItem] = []
            for section in sections {
                items.append(
                    .header(
                        id: section.id + "-header", title: section.title,
                        count: section.entries.count))
                var offset = 0
                var row = 0
                while offset < section.entries.count {
                    let end = min(offset + columns.rawValue, section.entries.count)
                    let slice = section.entries[offset..<end]
                    let signature = slice.map(\.glyph).joined(separator: "\u{1}")
                    let rowID = "\(section.id)-c\(columns.rawValue)-row-\(row)-\(signature)"
                    items.append(
                        .row(
                            EmojiGridRow(
                                id: rowID,
                                start: section.start + offset,
                                entries: slice,
                                isLastInSection: end == section.entries.count)))
                    offset = end
                    row += 1
                }
            }
            return items
        }
        guard let browseKey else { return build() }
        return itemsMemo.value(for: browseKey, build: build)
    }

    /// Ranked results while searching, otherwise pinned, frequent and catalog sections in order.
    @MainActor
    static func sections(
        query: String, index: EmojiIndex, frequent: FrequentEmojiStore,
        pinned: PinnedEmojiStore, filter: EmojiCategoryFilter, columns: EmojiGridColumns,
        isShowingAI: Bool = false, aiEntries: [EmojiEntry] = [],
        learningSnapshot: LearningScopeSnapshot? = nil, learningContext: LearningContext? = nil
    ) -> [EmojiGridSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let key = browseKey(
                index: index, pinned: pinned, frequent: frequent, filter: filter, columns: columns)
            return browseMemo.value(for: key) {
                var sections: [EmojiGridSection] = []
                var start = 0
                func append(_ title: String, _ entries: [EmojiEntry]) {
                    guard !entries.isEmpty else { return }
                    sections.append(EmojiGridSection(title: title, entries: entries, start: start))
                    start += entries.count
                }
                switch filter {
                case .all:
                    append(String(localized: "Pinned"), pinned.glyphs.compactMap(index.entry(for:)))
                    append(
                        String(localized: "Frequently Used"),
                        frequentlyUsed(frequent, in: index, columns: columns))
                    for section in index.categorySections {
                        append(section.category.title, section.entries)
                    }
                case .pinned:
                    append(String(localized: "Pinned"), pinned.glyphs.compactMap(index.entry(for:)))
                case .frequentlyUsed:
                    append(
                        String(localized: "Frequently Used"),
                        frequentlyUsed(frequent, in: index, columns: columns))
                case .category(let category):
                    if let section = index.categorySections.first(where: { $0.category == category }) {
                        append(section.category.title, section.entries)
                    }
                }
                return sections
            }
        }

        var sections: [EmojiGridSection] = []
        var start = 0
        func append(_ title: String, _ entries: [EmojiEntry]) {
            guard !entries.isEmpty else { return }
            sections.append(EmojiGridSection(title: title, entries: entries, start: start))
            start += entries.count
        }
        let local = index.localTextResults(query, frequent: frequent)
        let usesAI = isShowingAI || local.count < EmojiSemanticSearchEngine.weakLocalMatchThreshold
        let fallback = usesAI ? EmojiSemanticSearchEngine.search(query, in: index, frequent: frequent) : []
        let activeAI = usesAI ? aiEntries : []
        let results = EmojiSemanticSearchEngine.blendResults(
            local: local,
            ai: activeAI,
            semanticFallback: fallback,
            preferAI: isShowingAI,
            limit: 320
        )
        let filtered: [EmojiEntry]
        switch filter {
        case .all:
            filtered = results
        case .pinned:
            let glyphs = Set(pinned.glyphs)
            filtered = results.filter { glyphs.contains($0.glyph) }
        case .frequentlyUsed:
            let glyphs = Set(frequentlyUsed(frequent, in: index, columns: columns).map(\.glyph))
            filtered = results.filter { glyphs.contains($0.glyph) }
        case .category(let category):
            filtered = results.filter { $0.category == category }
        }
        let ranked: [EmojiEntry]
        if let learningSnapshot, !learningSnapshot.items.isEmpty {
            ranked = filtered.enumerated().sorted { lhs, rhs in
                let lBoost = AdaptiveRanker.boost(
                    for: lhs.element.glyph, query: trimmed, snapshot: learningSnapshot,
                    context: learningContext).total
                let rBoost = AdaptiveRanker.boost(
                    for: rhs.element.glyph, query: trimmed, snapshot: learningSnapshot,
                    context: learningContext).total
                let lScore = lBoost - Double(lhs.offset) * 160
                let rScore = rBoost - Double(rhs.offset) * 160
                return lScore != rScore ? lScore > rScore : lhs.offset < rhs.offset
            }.map(\.element)
        } else {
            ranked = filtered
        }
        append(String(localized: "Results"), ranked)
        return sections
    }

    /// Two rows of the latest emoji, counted over the catalog so a glyph it lacks takes no cell.
    @MainActor
    static func frequentlyUsed(
        _ frequent: FrequentEmojiStore, in index: EmojiIndex, columns: EmojiGridColumns
    ) -> [EmojiEntry] {
        Array(frequent.records.lazy.compactMap { index.entry(for: $0.glyph) }.prefix(columns.rawValue * 2))
    }
}

/// One grid row of cells; `start` is its first cell's flat selection index.
private struct EmojiGridRow: Identifiable {
    let id: String
    let start: Int
    let entries: ArraySlice<EmojiEntry>
    let isLastInSection: Bool

    subscript(column: Int) -> EmojiEntry {
        entries[entries.index(entries.startIndex, offsetBy: column)]
    }
}

private enum EmojiGridItem: Identifiable {
    case header(id: String, title: String, count: Int)
    case row(EmojiGridRow)

    var id: String {
        switch self {
        case .header(let id, _, _): return id
        case .row(let row): return row.id
        }
    }
}

struct EmojiGridView: View {

    @Environment(\.metrics) private var metrics
    let sections: [EmojiGridSection]
    /// Flat selection index across all sections, as in the list modes.
    let selection: Int
    let tone: EmojiSkinTone
    let columns: EmojiGridColumns
    var browseKey: EmojiGrid.BrowseKey? = nil
    /// The pending scroll request; mouse selection leaves it untouched.
    let scroll: ScrollIntent
    let onSelect: (Int) -> Void
    let onActivate: () -> Void
    let onActions: (Int) -> Void

    /// Headers + rows in visible order; rows are the scroll targets. docs/features/emoji.md
    private var items: [EmojiGridItem] {
        EmojiGrid.gridItems(sections: sections, columns: columns, browseKey: browseKey)
    }

    private func rowIDs(from items: [EmojiGridItem]) -> (first: String?, selected: String?) {
        var first: String?
        var selected: String?
        for item in items {
            guard case .row(let row) = item else { continue }
            if first == nil { first = row.id }
            if selection >= row.start, selection < row.start + row.entries.count {
                selected = row.id
                if first != nil { break }
            }
        }
        return (first, selected)
    }

    var body: some View {
        let items = items
        let firstItemID = items.first?.id
        let targets = rowIDs(from: items)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        switch item {
                        case .header(_, let title, let count):
                            EmojiSectionHeader(
                                title: title, count: count, isFirst: item.id == firstItemID)
                        case .row(let row):
                            EmojiGridRowView(
                                row: row, selection: selection, tone: tone, columns: columns,
                                onSelect: onSelect, onActivate: onActivate, onActions: onActions
                            )
                            .padding(
                                .bottom,
                                row.isLastInSection ? 0 : metrics.spacing.md
                            )
                            .selectionFrame(item.id == targets.selected)
                        }
                    }
                }
                .padding(.horizontal, metrics.size.emojiGridInset)
                .padding(.top, metrics.spacing.xs)
                .padding(.bottom, metrics.spacing.md)
                .hideNativeScrollers()
                .scrollOriginAnchor()
            }
            .edgeDissolve()
            .thinScrollbar()
            // Snap to the origin on the first grid row so its header shows too.
            .scrollFollowsSelection(
                scroll, row: targets.selected, atOrigin: targets.selected == targets.first, proxy: proxy
            )
        }
    }
}

/// Count trails the title without changing the shared section header used by the other screens.
private struct EmojiSectionHeader: View {
    @Environment(\.metrics) private var metrics
    let title: String
    let count: Int
    let isFirst: Bool

    var body: some View {
        HStack(spacing: metrics.spacing.sm) {
            Text(title)
                .foregroundStyle(Theme.Colors.textSecondary)
            Text(count, format: .number)
                .foregroundStyle(Theme.Colors.textTertiary)
                .monospacedDigit()
            Spacer(minLength: 0)
        }
        .font(metrics.typography.sectionHeader)
        .padding(.top, isFirst ? metrics.spacing.xs : metrics.spacing.emojiSectionSpacing)
        .padding(.bottom, metrics.spacing.md)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One grid row, owning all interaction for its cells. See docs/features/emoji.md#rendering.
private struct EmojiGridRowView: View {
    @Environment(\.metrics) private var metrics
    let row: EmojiGridRow
    let selection: Int
    let tone: EmojiSkinTone
    let columns: EmojiGridColumns
    let onSelect: (Int) -> Void
    let onActivate: () -> Void
    let onActions: (Int) -> Void

    @Environment(PaletteState.self) private var palette
    @State private var hoveredColumn: Int?

    private var spacing: CGFloat { metrics.spacing.md }

    /// The palette has a fixed metric width, so cells can be square without a measuring render pass.
    private var cellSize: CGFloat {
        let count = CGFloat(columns.rawValue)
        let contentWidth = metrics.size.panelWidth - metrics.size.emojiGridInset * 2
        return (contentWidth - spacing * (count - 1)) / count
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<columns.rawValue, id: \.self) { column in
                if column < row.entries.count {
                    let entry = row[column]
                    let index = row.start + column
                    EmojiCell(
                        glyph: entry.display(tone: tone),
                        name: entry.name,
                        selected: index == selection,
                        hovered: column == hoveredColumn,
                        size: cellSize,
                        onActivate: {
                            onSelect(index)
                            onActivate()
                        },
                        onActions: { onActions(index) }
                    )
                } else {
                    // Empty trailing slots keep a partial last row aligned with the full rows.
                    Color.clear
                        .frame(width: cellSize, height: cellSize)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        // Single tap selects; the double-tap paste rides along as a simultaneous gesture.
        .gesture(
            SpatialTapGesture().onEnded { value in
                if let column = column(at: value.location) { onSelect(row.start + column) }
            }
        )
        .simultaneousGesture(
            SpatialTapGesture(count: 2).onEnded { value in
                guard let column = column(at: value.location) else { return }
                onSelect(row.start + column)
                onActivate()
            }
        )
        .onRightClick { point in
            if let column = column(at: point) { onActions(row.start + column) }
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let point):
                hoveredColumn = palette.hoverHighlightArmed ? column(at: point) : nil
            case .ended:
                hoveredColumn = nil
            }
        }
        .onChange(of: palette.hoverDisarmToken) { hoveredColumn = nil }
        .onChange(of: row.id) { hoveredColumn = nil }
    }

    /// Point → column, rejecting the gap between cells and empty slots in a partial row.
    private func column(at point: CGPoint) -> Int? {
        guard point.x >= 0 else { return nil }
        let pitch = cellSize + spacing
        let column = Int(point.x / pitch)
        let positionInCell = point.x - CGFloat(column) * pitch
        guard column < row.entries.count, positionInCell <= cellSize else { return nil }
        return column
    }
}

/// Pure content: no gestures, overlays or hover tracking. See docs/features/emoji.md#rendering.
private struct EmojiCell: View {
    @Environment(\.metrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let glyph: String
    let name: String
    let selected: Bool
    let hovered: Bool
    let size: CGFloat
    let onActivate: () -> Void
    let onActions: () -> Void

    private var fill: Color {
        if selected { return Theme.Colors.selection }
        if hovered { return Theme.Colors.rowHover }
        return Theme.Colors.emojiCell
    }

    private var glyphSize: CGFloat { min(max(size * 0.48, 30), 52) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: metrics.radius.emojiCell, style: .continuous)
        return ZStack {
            shape.fill(fill)
            if selected {
                // Single blurred halo masked for both interior wash and 2pt ring tint (half the blur cost).
                selectedHalo
                    .mask {
                        ZStack {
                            shape.inset(by: 2).fill(.white.opacity(0.25))
                            shape.strokeBorder(.white.opacity(0.30), lineWidth: 2)
                        }
                    }
            }
            Text(glyph)
                .font(.system(size: glyphSize))
            if selected {
                shape.strokeBorder(Theme.Colors.emojiSelectionBorder, lineWidth: 2)
                shape.inset(by: 2)
                    .strokeBorder(Theme.Colors.emojiInnerBorder, lineWidth: 1)
            } else if hovered {
                ZStack {
                    shape.strokeBorder(
                        Theme.Colors.emojiHoverBorder, lineWidth: 2)
                    shape.inset(by: 2)
                        .strokeBorder(Theme.Colors.emojiInnerBorder, lineWidth: 1)
                }
                .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeOut(duration: Theme.Duration.hover), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction(.default, onActivate)
        .accessibilityAction(named: String(localized: "Actions"), onActions)
    }

    /// Oversized before blur so its multi-colour wash reaches every corner of the selected tile.
    private var selectedHalo: some View {
        Text(glyph)
            .font(.system(size: size))
            .scaleEffect(1.6)
            .blur(radius: max(16, size * 0.28))
            .saturation(2)
            .opacity(0.76)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
