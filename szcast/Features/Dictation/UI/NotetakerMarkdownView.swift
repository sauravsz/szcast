import AppKit
import SwiftUI

/// Renders Notetaker Markdown natively using Szcast's shared `MarkdownBlock` parser
/// and `NotetakerMarkdownParser` legacy normalizer.
struct NotetakerMarkdownView: View {
    enum Style {
        case summary
        case compact
        case message
    }

    let markdown: String
    var style: Style = .summary
    var onTimestampTap: ((String) -> Void)?
    var onToggleCheckbox: ((Int) -> Void)?

    private var blocks: [MarkdownBlock] {
        let normalized = NotetakerMarkdownParser.normalizeForDisplay(markdown)
        guard !normalized.isEmpty else { return [] }
        return MarkdownBlock.parse(normalized)
    }

    private var blockSpacing: CGFloat {
        switch style {
        case .summary: 12
        case .compact: 8
        case .message: 10
        }
    }

    private var bodySize: CGFloat {
        switch style {
        case .summary: 13
        case .compact: 12
        case .message: 13
        }
    }

    var body: some View {
        let parsedBlocks = blocks
        let checkboxStarts = checkboxOffsets(in: parsedBlocks)
        VStack(alignment: .leading, spacing: blockSpacing) {
            ForEach(Array(parsedBlocks.enumerated()), id: \.offset) { index, block in
                NotetakerMarkdownBlockView(
                    block: block,
                    index: index,
                    bodySize: bodySize,
                    isCompact: style == .compact,
                    checkboxStartIndex: checkboxStarts[index],
                    onTimestampTap: onTimestampTap,
                    onToggleCheckbox: onToggleCheckbox
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func checkboxOffsets(in blocks: [MarkdownBlock]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var running = 0
        for (idx, block) in blocks.enumerated() {
            result[idx] = running
            if case .bulletList(let items) = block {
                running += items.filter { $0.checked != nil }.count
            } else if case .numberedList(_, let items) = block {
                running += items.filter { $0.checked != nil }.count
            }
        }
        return result
    }
}

/// Renders a single inline Markdown string with zero leaked raw syntax.
struct NotetakerInlineMarkdownText: View {
    let text: String
    var fontSize: CGFloat = 13
    var baseWeight: Font.Weight = .regular
    var color: Color = DashboardPalette.body
    var strikethrough: Bool = false
    var onTimestampTap: ((String) -> Void)?

    private static let timestampScheme = "szcast-ts"

    var body: some View {
        Text(styledAttributedString)
            .font(.system(size: fontSize, weight: baseWeight))
            .lineSpacing(3.5)
            .strikethrough(strikethrough)
            .tint(DashboardPalette.rausch)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == Self.timestampScheme,
                   let stamp = url.host() ?? url.path.split(separator: "/").first.map(String.init)
                {
                    onTimestampTap?(stamp)
                    return .handled
                }
                return .systemAction
            })
    }

    private var styledAttributedString: AttributedString {
        var base = NotetakerMarkdownParser.inlineAttributedString(text)
        base.foregroundColor = color
        for run in base.runs {
            let range = run.range
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) && intent.contains(.emphasized) {
                    base[range].font = .system(size: fontSize, weight: .semibold).italic()
                } else if intent.contains(.stronglyEmphasized) {
                    base[range].font = .system(size: fontSize, weight: .semibold)
                    base[range].foregroundColor = DashboardPalette.ink
                } else if intent.contains(.emphasized) {
                    base[range].font = .system(size: fontSize, weight: baseWeight).italic()
                }
                if intent.contains(.code) {
                    base[range].font = .system(size: max(10.5, fontSize - 1), weight: .regular, design: .monospaced)
                    base[range].foregroundColor = DashboardPalette.ink
                    base[range].backgroundColor = DashboardPalette.surfaceStrong
                }
                if intent.contains(.strikethrough) {
                    base[range].strikethroughStyle = .single
                }
            }
            if run.link != nil {
                base[range].foregroundColor = DashboardPalette.legalLink
                base[range].underlineStyle = .single
            }
        }

        if onTimestampTap != nil {
            linkifyTimestamps(in: &base)
        }
        return base
    }

    private func linkifyTimestamps(in attributed: inout AttributedString) {
        let plain = String(attributed.characters)
        guard let regex = try? Regex(#"\[(\d{1,2}:\d{2}(?::\d{2})?)\]"#) else { return }
        let matches = plain.matches(of: regex)
        for match in matches.reversed() {
            guard match.output.count > 1,
                  let stampSub = match.output[1].substring,
                  let lower = AttributedString.Index(match.range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(match.range.upperBound, within: attributed)
            else { continue }
            let stamp = String(stampSub)
            guard let url = URL(string: "\(Self.timestampScheme)://\(stamp)") else { continue }
            attributed[lower..<upper].link = url
            attributed[lower..<upper].foregroundColor = DashboardPalette.rausch
            attributed[lower..<upper].font = .system(size: max(10.5, fontSize - 1), weight: .medium, design: .monospaced)
        }
    }
}

private struct NotetakerMarkdownBlockView: View {
    let block: MarkdownBlock
    let index: Int
    let bodySize: CGFloat
    let isCompact: Bool
    var checkboxStartIndex: Int?
    var nestingDepth: Int = 0
    var onTimestampTap: ((String) -> Void)?
    var onToggleCheckbox: ((Int) -> Void)?

    var body: some View {
        switch block {
        case .heading(let level, let text):
            headingView(level: level, text: text)
        case .paragraph(let text):
            NotetakerInlineMarkdownText(
                text: text,
                fontSize: bodySize,
                onTimestampTap: onTimestampTap
            )
        case .bulletList(let items):
            listView(items: items, orderedStart: nil)
        case .numberedList(let start, let items):
            listView(items: items, orderedStart: start)
        case .code(let language, let code):
            NotetakerCodeBlockView(language: language, code: code)
        case .quote(let inner):
            HStack(alignment: .top, spacing: Theme.Spacing.md) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(DashboardPalette.rausch.opacity(0.65))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(Array(inner.enumerated()), id: \.offset) { idx, child in
                        NotetakerMarkdownBlockView(
                            block: child,
                            index: idx,
                            bodySize: max(12, bodySize - 0.5),
                            isCompact: true,
                            nestingDepth: nestingDepth + 1,
                            onTimestampTap: onTimestampTap
                        )
                    }
                }
                .padding(.vertical, 2)
            }
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, Theme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DashboardPalette.surfaceSoft,
                in: RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
            )
        case .table(let table):
            NotetakerTableView(table: table, fontSize: max(11.5, bodySize - 0.5), onTimestampTap: onTimestampTap)
        case .rule:
            Rectangle()
                .fill(DashboardPalette.hairline)
                .frame(height: Theme.Size.hairline)
                .padding(.vertical, Theme.Spacing.xs)
        case .collapsible(let title, let inner):
            DisclosureGroup {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(Array(inner.enumerated()), id: \.offset) { idx, child in
                        NotetakerMarkdownBlockView(
                            block: child,
                            index: idx,
                            bodySize: bodySize,
                            isCompact: isCompact,
                            nestingDepth: nestingDepth + 1,
                            onTimestampTap: onTimestampTap
                        )
                    }
                }
                .padding(.top, Theme.Spacing.xs)
            } label: {
                NotetakerInlineMarkdownText(text: title, fontSize: bodySize, baseWeight: .semibold, color: DashboardPalette.ink)
            }
        case .math(let formula):
            Text(formula.source)
                .font(.system(size: max(11.5, bodySize - 0.5), design: .monospaced))
                .foregroundStyle(DashboardPalette.ink)
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.vertical, Theme.Spacing.sm)
                .background(
                    DashboardPalette.surfaceSoft,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
                )
        case .pendingMath:
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder
    private func headingView(level: Int, text: String) -> some View {
        let topPad: CGFloat = (index == 0 || isCompact) ? 0 : (level <= 2 ? 6 : 2)
        if level == 1 {
            VStack(alignment: .leading, spacing: 5) {
                NotetakerInlineMarkdownText(
                    text: text,
                    fontSize: isCompact ? 14 : 16.5,
                    baseWeight: .semibold,
                    color: DashboardPalette.ink,
                    onTimestampTap: onTimestampTap
                )
                Rectangle()
                    .fill(DashboardPalette.hairline)
                    .frame(height: Theme.Size.hairline)
            }
            .padding(.top, topPad)
        } else if level == 2 {
            HStack(spacing: Theme.Spacing.sm) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(DashboardPalette.rausch)
                    .frame(width: 3, height: isCompact ? 12 : 14)
                NotetakerInlineMarkdownText(
                    text: text,
                    fontSize: isCompact ? 12.5 : 13.5,
                    baseWeight: .semibold,
                    color: DashboardPalette.ink,
                    onTimestampTap: onTimestampTap
                )
            }
            .padding(.top, topPad)
        } else {
            NotetakerInlineMarkdownText(
                text: text,
                fontSize: isCompact ? 12 : 12.5,
                baseWeight: .semibold,
                color: DashboardPalette.ink,
                onTimestampTap: onTimestampTap
            )
            .padding(.top, topPad)
        }
    }

    private func listView(items: [MarkdownBlock.Item], orderedStart: Int?) -> some View {
        VStack(alignment: .leading, spacing: isCompact ? 5 : 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { itemIndex, item in
                let checkIndex = (checkboxStartIndex ?? 0) + items[..<itemIndex].filter { $0.checked != nil }.count
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
                    listMarker(item: item, itemIndex: itemIndex, orderedStart: orderedStart, checkIndex: checkIndex)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(item.blocks.enumerated()), id: \.offset) { blockIdx, child in
                            if blockIdx == 0, case .paragraph(let text) = child {
                                NotetakerInlineMarkdownText(
                                    text: text,
                                    fontSize: bodySize,
                                    color: item.checked == true ? DashboardPalette.muted : DashboardPalette.body,
                                    strikethrough: item.checked == true,
                                    onTimestampTap: onTimestampTap
                                )
                            } else {
                                NotetakerMarkdownBlockView(
                                    block: child,
                                    index: blockIdx,
                                    bodySize: bodySize,
                                    isCompact: true,
                                    nestingDepth: nestingDepth + 1,
                                    onTimestampTap: onTimestampTap
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func listMarker(
        item: MarkdownBlock.Item,
        itemIndex: Int,
        orderedStart: Int?,
        checkIndex: Int
    ) -> some View {
        if let checked = item.checked {
            Button {
                onToggleCheckbox?(checkIndex)
            } label: {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(checked ? DashboardPalette.liveGreen : DashboardPalette.muted)
            }
            .buttonStyle(.plain)
            .disabled(onToggleCheckbox == nil)
            .frame(width: 16, alignment: .center)
            .accessibilityLabel(checked ? String(localized: "Completed") : String(localized: "Incomplete"))
        } else if let orderedStart {
            Text("\(orderedStart + itemIndex).")
                .font(.system(size: max(11.5, bodySize - 0.5), weight: .medium).monospacedDigit())
                .foregroundStyle(DashboardPalette.muted)
                .frame(minWidth: 18, alignment: .trailing)
        } else {
            let dotGlyph = nestingDepth == 0 ? "•" : (nestingDepth == 1 ? "◦" : "▪")
            Text(dotGlyph)
                .font(.system(size: bodySize, weight: .semibold))
                .foregroundStyle(nestingDepth == 0 ? DashboardPalette.rausch.opacity(0.8) : DashboardPalette.muted)
                .frame(width: 14, alignment: .center)
        }
    }
}

private struct NotetakerCodeBlockView: View {
    let language: String?
    let code: String
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Spacing.sm) {
                Text((language?.isEmpty == false ? language : nil) ?? "code")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(DashboardPalette.muted)
                Spacer()
                Button {
                    Paster.copyPlainText(code)
                    didCopy = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        didCopy = false
                    }
                } label: {
                    Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(didCopy ? DashboardPalette.liveGreen : DashboardPalette.muted)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, 6)
            .background(DashboardPalette.surfaceStrong.opacity(0.55))

            Rectangle()
                .fill(DashboardPalette.hairline)
                .frame(height: Theme.Size.hairline)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(DashboardPalette.ink)
                    .textSelection(.enabled)
                    .padding(Theme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            DashboardPalette.surfaceSoft,
            in: RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
                .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
        )
    }
}

private struct NotetakerTableView: View {
    let table: MarkdownBlock.Table
    let fontSize: CGFloat
    var onTimestampTap: ((String) -> Void)?

    private func alignment(for col: Int) -> Alignment {
        guard col < table.alignments.count else { return .leading }
        switch table.alignments[col] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.header.enumerated()), id: \.offset) { col, cell in
                        NotetakerInlineMarkdownText(
                            text: cell,
                            fontSize: fontSize,
                            baseWeight: .semibold,
                            color: DashboardPalette.ink,
                            onTimestampTap: onTimestampTap
                        )
                        .padding(.horizontal, Theme.Spacing.md)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: alignment(for: col))
                        .background(DashboardPalette.surfaceStrong.opacity(0.5))
                    }
                }
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    Rectangle()
                        .fill(DashboardPalette.hairline)
                        .frame(height: Theme.Size.hairline)
                        .gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(0..<table.header.count, id: \.self) { col in
                            let value = col < row.count ? row[col] : ""
                            NotetakerInlineMarkdownText(
                                text: value,
                                fontSize: fontSize,
                                onTimestampTap: onTimestampTap
                            )
                            .padding(.horizontal, Theme.Spacing.md)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: alignment(for: col))
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: Theme.Size.hairline)
            )
        }
    }
}

/// Copies Markdown as both RTF (for Apple Notes, Mail, Notion, Slack) and plain Markdown text.
@MainActor
enum NotetakerClipboard {
    static func copyRichText(markdown: String) {
        let normalized = NotetakerMarkdownParser.normalizeForDisplay(markdown)
        let blocks = MarkdownBlock.parse(normalized)
        let output = NSMutableAttributedString()
        let bodyFont = NSFont.systemFont(ofSize: 13)
        let h1Font = NSFont.systemFont(ofSize: 18, weight: .bold)
        let h2Font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let h3Font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

        func appendInline(_ text: String, baseFont: NSFont, prefix: String = "", suffix: String = "\n") {
            let line = NSMutableAttributedString()
            if !prefix.isEmpty {
                line.append(NSAttributedString(string: prefix, attributes: [.font: baseFont]))
            }
            let attr = NotetakerMarkdownParser.inlineAttributedString(text)
            for run in attr.runs {
                var font = baseFont
                if let intent = run.inlinePresentationIntent {
                    if intent.contains(.stronglyEmphasized) {
                        font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                    }
                    if intent.contains(.emphasized) {
                        font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                    }
                    if intent.contains(.code) {
                        font = codeFont
                    }
                }
                var attrs: [NSAttributedString.Key: Any] = [.font: font]
                if let link = run.link { attrs[.link] = link }
                line.append(NSAttributedString(string: String(attr[run.range].characters), attributes: attrs))
            }
            if !suffix.isEmpty {
                line.append(NSAttributedString(string: suffix, attributes: [.font: baseFont]))
            }
            output.append(line)
        }

        for block in blocks {
            switch block {
            case .heading(let level, let text):
                let font = level == 1 ? h1Font : (level == 2 ? h2Font : h3Font)
                appendInline(text, baseFont: font, suffix: "\n")
            case .paragraph(let text):
                appendInline(text, baseFont: bodyFont, suffix: "\n\n")
            case .bulletList(let items):
                for item in items {
                    let marker = item.checked.map { $0 ? "[x] " : "[ ] " } ?? "• "
                    if case .paragraph(let text) = item.blocks.first {
                        appendInline(text, baseFont: bodyFont, prefix: marker, suffix: "\n")
                    }
                }
                output.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
            case .numberedList(let start, let items):
                for (offset, item) in items.enumerated() {
                    if case .paragraph(let text) = item.blocks.first {
                        appendInline(text, baseFont: bodyFont, prefix: "\(start + offset). ", suffix: "\n")
                    }
                }
                output.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
            case .code(_, let text):
                output.append(NSAttributedString(string: text + "\n\n", attributes: [.font: codeFont]))
            case .quote(let inner):
                for child in inner {
                    if case .paragraph(let text) = child {
                        appendInline(text, baseFont: bodyFont, prefix: "│ ", suffix: "\n")
                    }
                }
                output.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
            case .table(let table):
                appendInline(table.header.joined(separator: " | "), baseFont: h3Font, suffix: "\n")
                for row in table.rows {
                    appendInline(row.joined(separator: " | "), baseFont: bodyFont, suffix: "\n")
                }
                output.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
            case .rule:
                output.append(NSAttributedString(string: "────────\n\n", attributes: [.font: bodyFont]))
            case .collapsible(let title, let inner):
                appendInline(title, baseFont: h3Font, suffix: "\n")
                for child in inner {
                    if case .paragraph(let text) = child {
                        appendInline(text, baseFont: bodyFont, suffix: "\n")
                    }
                }
            case .math(let formula):
                output.append(NSAttributedString(string: formula.source + "\n\n", attributes: [.font: codeFont]))
            case .pendingMath:
                break
            }
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        if let rtf = try? output.data(
            from: NSRange(location: 0, length: output.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        ) {
            item.setData(rtf, forType: .rtf)
        }
        item.setString(normalized, forType: .string)
        pasteboard.writeObjects([item])
    }
}
