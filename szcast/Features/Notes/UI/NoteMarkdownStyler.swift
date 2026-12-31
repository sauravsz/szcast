import AppKit
import SwiftUI
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

/// Pure mapper from parsed Markdown lines to AppKit text attributes for Obsidian-style Live Preview.
@MainActor
enum NoteMarkdownStyler {
    typealias Attributes = [NSAttributedString.Key: Any]

    struct LineStyle {
        let base: Attributes
        let runs: [(range: NSRange, attributes: Attributes)]
    }

    struct RenderContext {
        var baseFontSize: CGFloat = 15.0
        var selection: NSRange = NSRange(location: NSNotFound, length: 0)
        var isFocused: Bool = false
        var foldState: NoteFoldState = NoteFoldState()
        var noteID: NoteID = NoteID(rawValue: "")
        var isFoldedLine: Bool = false
        var codeTokens: [(range: NSRange, kind: SyntaxKind)] = []
        var copiedCodeLines: Set<Int> = []
    }

    static var literal: Attributes {
        literal(baseSize: NoteMarkdownTypography.defaultBodySize)
    }

    static func literal(baseSize: CGFloat) -> Attributes {
        [
            .font: NoteMarkdownTypography.body(baseSize: baseSize),
            .foregroundColor: color(Theme.Colors.noteText)
        ]
    }

    static func typingAttributes(
        at selection: NSRange, in markdown: NoteMarkdown, baseSize: CGFloat
    ) -> Attributes {
        var attrs = literal(baseSize: baseSize)
        guard selection.location != NSNotFound,
            let lineIndex = markdown.lineIndex(at: selection.location),
            case .heading(let level) = markdown.lines[lineIndex].kind
        else { return attrs }
        attrs[.font] = NoteMarkdownTypography.heading(level, baseSize: baseSize)
        return attrs
    }

    private static let hidden: Attributes = [
        .font: NoteMarkdownTypography.hidden,
        .foregroundColor: NSColor.clear
    ]

    private static func defaultLineHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    private static let quoteStep = Theme.Size.markdownQuoteBar + Theme.Spacing.lg
    private static let codeInset = Theme.Spacing.lg
    private static let listItemSpacing = Theme.Spacing.md

    static let openableSchemes: Set<String> = ["http", "https", "mailto"]

    static func style(
        at index: Int,
        in markdown: NoteMarkdown,
        text: NSString,
        isRevealed: Bool,
        context: RenderContext = RenderContext()
    ) -> LineStyle {
        let baseSize = NoteMarkdownTypography.clamped(context.baseFontSize)
        if context.isFoldedLine {
            return LineStyle(
                base: [
                    .font: NoteMarkdownTypography.collapsed,
                    .foregroundColor: NSColor.clear,
                    .paragraphStyle: collapsedParagraph
                ],
                runs: [])
        }

        let line = markdown.lines[index]
        let previousKind = index > 0 ? markdown.lines[index - 1].kind : nil
        let nextKind = index + 1 < markdown.lines.count ? markdown.lines[index + 1].kind : nil
        var base = literal(baseSize: baseSize)
        var runs: [(range: NSRange, attributes: Attributes)] = []
        let lineFontForSpacing: NSFont = NoteMarkdownTypography.body(baseSize: baseSize)

        let isFoldable = context.foldState.foldableRange(startingAt: index, in: markdown) != nil
        let isSectionFolded =
            isFoldable && context.foldState.isFolded(lineIndex: index, noteID: context.noteID, in: markdown)

        switch line.kind {
        case .blank:
            base[.paragraphStyle] = paragraph {
                $0.paragraphSpacing = 0
                $0.paragraphSpacingBefore = 0
            }

        case .paragraph:
            let inlines = markdown.inlines(of: line)
            if let imageStyle = styledStandaloneImage(
                in: line, inlines: inlines, text: text, context: context, baseSize: baseSize)
            {
                return imageStyle
            }
            if let style = paragraphSpacingStyle(
                previousKind: previousKind, nextKind: nextKind, index: index, baseSize: baseSize)
            {
                base[.paragraphStyle] = style
            }

        case .heading(let level):
            let headingFont = NoteMarkdownTypography.heading(level, baseSize: baseSize)
            base[.font] = headingFont
            base[.paragraphStyle] = paragraph {
                $0.paragraphSpacingBefore =
                    (index == 0 || previousKind == .blank) ? 0
                    : (level <= 2 ? Theme.Spacing.xl : Theme.Spacing.md)
                $0.paragraphSpacing =
                    (nextKind == nil || nextKind == .blank) ? 0 : Theme.Spacing.xs
                if line.contentRange.length == 0 {
                    $0.minimumLineHeight = defaultLineHeight(for: headingFont)
                }
            }
            if let marker = line.markerRange {
                runs.append((marker, hidden))
            }
            if isFoldable {
                base[.noteBlockDecoration] = decoration(
                    .heading(level: level),
                    fill: Theme.Colors.textTertiary,
                    ink: Theme.Colors.textSecondary,
                    baseSize: baseSize,
                    isFoldable: true,
                    isFolded: isSectionFolded)
            }

        case .bullet, .ordered, .task:
            let revealsMarker = !NoteRevealPolicy.hidesMarker(of: line, isRevealed: isRevealed)
            let listSlot = NoteCheckboxGeometry.slot(bodyPointSize: baseSize)
            let indent = CGFloat(line.level + 1) * listSlot
            let beforeGap: CGFloat =
                (index > 0 && previousKind != .blank && !(previousKind?.isList ?? false))
                ? Theme.Spacing.xs : 0
            let nextIsNested =
                (index + 1 < markdown.lines.count && markdown.lines[index + 1].level > 0)
            let afterGap: CGFloat =
                if nextKind == .blank || nextKind == nil {
                    0
                } else if line.level > 0 || nextIsNested {
                    Theme.Spacing.xs
                } else {
                    listItemSpacing
                }

            let minHeight = line.contentRange.length == 0 ? defaultLineHeight(for: lineFontForSpacing) : 0
            base[.paragraphStyle] =
                revealsMarker
                ? hanging(
                    line.markerRange, in: text, contentIndent: indent, baseSize: baseSize,
                    spacingBefore: beforeGap, spacingAfter: afterGap)
                : indented(
                    by: indent, spacingBefore: beforeGap, spacingAfter: afterGap,
                    minimumLineHeight: minHeight)

            if let marker = line.markerRange {
                if revealsMarker {
                    runs.append((marker, [.foregroundColor: color(Theme.Colors.textSecondary)]))
                } else {
                    runs.append((marker, hidden))
                }
            }
            if case .task(let checked) = line.kind, checked {
                runs.append((line.contentRange, checkedTask))
            }
            base[.noteBlockDecoration] = listDecoration(
                line, text: text, baseSize: baseSize, isFoldable: isFoldable,
                isFolded: isSectionFolded)

        case .quote(let depth):
            let bandEdge = markdown.quoteBands[index] ?? .single
            let afterGap: CGFloat =
                if case .quote = nextKind {
                    Theme.Spacing.xxs
                } else if nextKind == .blank || nextKind == nil {
                    0
                } else {
                    Theme.Spacing.sm
                }
            let beforeGap: CGFloat =
                (bandEdge == .top || bandEdge == .single) && index > 0 && previousKind != .blank
                ? Theme.Spacing.xs : 0
            runs.append((line.contentRange, [.foregroundColor: color(Theme.Colors.textSecondary)]))
            if let marker = line.markerRange {
                runs.append((marker, hidden))
            }
            let minHeight = line.contentRange.length == 0 ? defaultLineHeight(for: lineFontForSpacing) : 0
            base[.paragraphStyle] = indented(
                by: CGFloat(depth) * quoteStep, spacingBefore: beforeGap, spacingAfter: afterGap,
                minimumLineHeight: minHeight)
            base[.noteBlockDecoration] = decoration(
                .quote(depth: depth), fill: Theme.Colors.border, ink: Theme.Colors.border,
                baseSize: baseSize)

        case .callout(let kind, let edge, let isHeader, let titleOffset):
            let indent: CGFloat = isHeader ? 34 : 16
            let beforeGap: CGFloat =
                (edge == .top || edge == .single) && index > 0 && previousKind != .blank
                ? Theme.Spacing.xs : 0
            let afterGap: CGFloat =
                (edge == .bottom || edge == .single)
                ? (nextKind == .blank || nextKind == nil ? 0 : Theme.Spacing.sm)
                : Theme.Spacing.xxs
            let titleLen = NSMaxRange(line.contentRange) - titleOffset
            let isEmptyCalloutLine = isHeader ? titleLen <= 0 : line.contentRange.length == 0
            let calloutFont = isHeader
                ? NoteMarkdownTypography.calloutTitle(baseSize: baseSize)
                : lineFontForSpacing
            let minHeight = isEmptyCalloutLine ? defaultLineHeight(for: calloutFont) : 0
            base[.paragraphStyle] = indented(
                by: indent, spacingBefore: beforeGap, spacingAfter: afterGap,
                minimumLineHeight: minHeight)
            if let marker = line.markerRange {
                runs.append((marker, hidden))
            }
            let tint = NoteBlockDrawingHelpers.calloutColor(for: kind)
            if isHeader {
                base[.font] = calloutFont
                if titleLen > 0 {
                    runs.append(
                        (NSRange(location: titleOffset, length: titleLen), [.foregroundColor: tint]))
                }
                let defaultTitle = titleLen <= 0 ? kind.defaultTitle : nil
                base[.noteBlockDecoration] = decoration(
                    .callout(kind: kind, edge: edge, isHeader: true, defaultTitle: defaultTitle),
                    fill: Theme.Colors.cardFill, ink: Theme.Colors.textSecondary, baseSize: baseSize)
            } else {
                runs.append((line.contentRange, [.foregroundColor: color(Theme.Colors.noteText)]))
                base[.noteBlockDecoration] = decoration(
                    .callout(kind: kind, edge: edge, isHeader: false, defaultTitle: nil),
                    fill: Theme.Colors.cardFill, ink: Theme.Colors.textSecondary, baseSize: baseSize)
            }

        case .rule:
            let beforeGap: CGFloat = (index > 0 && previousKind != .blank) ? Theme.Spacing.sm : 0
            let afterGap: CGFloat = (nextKind == .blank || nextKind == nil) ? 0 : Theme.Spacing.sm
            base[.paragraphStyle] = paragraph {
                $0.paragraphSpacingBefore = beforeGap
                $0.paragraphSpacing = afterGap
            }
            base[.foregroundColor] = NSColor.clear
            base[.noteBlockDecoration] = decoration(
                .rule, fill: Theme.Colors.separator, ink: Theme.Colors.separator, baseSize: baseSize)

        case .frontmatter(let edge):
            base[.font] = NoteMarkdownTypography.codeBlock(baseSize: baseSize)
            let isEdgeFence = edge == .top || edge == .bottom
            if isEdgeFence && !isRevealed {
                base[.foregroundColor] = NSColor.clear
                base[.paragraphStyle] = paragraph {
                    $0.firstLineHeadIndent = codeInset
                    $0.headIndent = codeInset
                    $0.minimumLineHeight = edge == .top ? 18 : 8
                    $0.maximumLineHeight = edge == .top ? 18 : 8
                }
            } else {
                base[.foregroundColor] = color(Theme.Colors.textTertiary)
                base[.paragraphStyle] = codeParagraph(baseSize: baseSize)
            }
            base[.noteBlockDecoration] = decoration(
                .frontmatter(edge: edge), fill: Theme.Colors.cardFill,
                ink: Theme.Colors.textTertiary, baseSize: baseSize)

        case .mathBlock(let edge):
            base[.font] = NoteMarkdownTypography.math(baseSize: baseSize)
            let isDelim = line.markerRange != nil && !isRevealed
            if isDelim {
                base[.foregroundColor] = NSColor.clear
                base[.paragraphStyle] = paragraph {
                    $0.firstLineHeadIndent = codeInset
                    $0.headIndent = codeInset
                    $0.minimumLineHeight = edge == .top ? 16 : 8
                    $0.maximumLineHeight = edge == .top ? 16 : 8
                }
            } else {
                base[.foregroundColor] = color(Theme.Colors.noteText)
                base[.paragraphStyle] = indented(
                    by: codeInset, spacingBefore: edge == .single ? 4 : 0,
                    spacingAfter: edge == .bottom || edge == .single ? 4 : 0)
            }
            base[.noteBlockDecoration] = decoration(
                .mathBlock(edge: edge), fill: Theme.Colors.cardFill,
                ink: Theme.Colors.textTertiary, baseSize: baseSize)

        case .table:
            return styleTableRow(
                at: index, in: markdown, line: line, base: base, text: text,
                isRevealed: isRevealed, baseSize: baseSize, nextKind: nextKind, previousKind: previousKind)

        case .fenceOpen, .fenceClose, .code:
            let mono = NoteMarkdownTypography.codeBlock(baseSize: baseSize)
            base[.font] = mono
            let row = codeRow(index, markdown)
            let blockStart = fenceStart(for: index, in: markdown)
            let isTop = row == .top || row == .single
            let afterGap: CGFloat =
                (row == .bottom || row == .single) && nextKind != nil && nextKind != .blank
                ? Theme.Spacing.sm : 0
            if line.kind == .code {
                base[.paragraphStyle] = codeParagraph(
                    baseSize: baseSize,
                    spacingAfter: afterGap)
                for token in context.codeTokens {
                    let clipped = NSIntersectionRange(token.range, line.contentRange)
                    if clipped.length > 0 {
                        runs.append((clipped, [.foregroundColor: color(syntaxColor(token.kind))]))
                    }
                }
            } else if isRevealed {
                base[.foregroundColor] = color(Theme.Colors.textTertiary)
                base[.paragraphStyle] = codeParagraph(baseSize: baseSize, spacingAfter: afterGap)
            } else {
                base[.foregroundColor] = NSColor.clear
                let capHeight: CGFloat = isTop ? 22 : 8
                base[.paragraphStyle] = paragraph {
                    $0.firstLineHeadIndent = codeInset
                    $0.headIndent = codeInset
                    $0.minimumLineHeight = capHeight
                    $0.maximumLineHeight = capHeight
                    $0.paragraphSpacing = afterGap
                }
                runs.append((line.range, hidden))
            }
            base[.noteBlockDecoration] = decoration(
                .code(row, language: language(line.kind)),
                fill: Theme.Colors.cardFill,
                ink: Theme.Colors.textTertiary,
                baseSize: baseSize,
                isCopied: isTop && context.copiedCodeLines.contains(blockStart))
        }

        let lineFont = base[.font] as? NSFont ?? lineFontForSpacing
        runs += inlineRuns(
            markdown.inlines(of: line), lineFont: lineFont, text: text,
            lineIsRevealed: isRevealed, context: context)
        return LineStyle(base: base, runs: runs)
    }

    private static func styledStandaloneImage(
        in line: NoteMarkdown.Line,
        inlines: [NoteMarkdown.Inline],
        text: NSString,
        context: RenderContext,
        baseSize: CGFloat
    ) -> LineStyle? {
        guard
            let imgInline = inlines.first(where: {
                if case .image = $0.kind { return true }
                return false
            }),
            NoteRevealPolicy.hidesInlineMarkers(
                of: imgInline, selection: context.selection, isFocused: context.isFocused),
            case .image(let destination, _) = imgInline.kind,
            let image = NoteImageCache.image(for: destination)
        else { return nil }

        let lineText = text.substring(with: line.range).trimmingCharacters(in: .whitespacesAndNewlines)
        let tagText = text.substring(with: imgInline.range).trimmingCharacters(in: .whitespacesAndNewlines)
        guard lineText == tagText else { return nil }

        let maxWidth: CGFloat = 520
        let maxHeight: CGFloat = 360
        let size = image.size
        let aspect = (size.width > 0 && size.height > 0) ? (size.height / size.width) : 0.75
        var width = min(maxWidth, max(size.width, 48))
        var height = width * aspect
        if height > maxHeight {
            height = maxHeight
            width = min(maxWidth, height / aspect)
        }
        let displaySize = CGSize(width: width, height: height)
        let totalHeight = height + 16
        var base = literal(baseSize: baseSize)
        base[.paragraphStyle] = paragraph {
            $0.minimumLineHeight = totalHeight
            $0.maximumLineHeight = totalHeight
        }
        base[.font] = NoteMarkdownTypography.hidden
        base[.foregroundColor] = NSColor.clear
        base[.noteBlockDecoration] = decoration(
            .image(image, size: displaySize),
            fill: Theme.Colors.separator,
            ink: Theme.Colors.separator,
            baseSize: baseSize)
        return LineStyle(base: base, runs: [(line.range, hidden)])
    }

    private static func styleTableRow(
        at index: Int,
        in markdown: NoteMarkdown,
        line: NoteMarkdown.Line,
        base: Attributes,
        text: NSString,
        isRevealed: Bool,
        baseSize: CGFloat,
        nextKind: NoteMarkdown.Line.Kind?,
        previousKind: NoteMarkdown.Line.Kind?
    ) -> LineStyle {
        var base = base
        var runs: [(range: NSRange, attributes: Attributes)] = []
        let mono = NoteMarkdownTypography.codeBlock(baseSize: baseSize)
        let info = markdown.tableLines[index]
        let edge = info?.position ?? .single
        let isHeader = info?.isHeader ?? false
        let isDelimiter = info?.isDelimiter ?? false
        let beforeGap: CGFloat =
            (edge == .top || edge == .single) && index > 0 && previousKind != .blank ? Theme.Spacing.xs : 0
        let afterGap: CGFloat =
            (edge == .bottom || edge == .single) && nextKind != nil && nextKind != .blank ? Theme.Spacing.sm : 0

        if isDelimiter && !isRevealed {
            base[.font] = NoteMarkdownTypography.hidden
            base[.foregroundColor] = NSColor.clear
            base[.paragraphStyle] = paragraph {
                $0.minimumLineHeight = 6
                $0.maximumLineHeight = 6
                $0.paragraphSpacingBefore = beforeGap
                $0.paragraphSpacing = afterGap
            }
            runs.append((line.range, hidden))
        } else {
            let rowFont = isHeader ? NoteMarkdownTypography.adding(.bold, to: mono) : mono
            base[.font] = rowFont
            base[.paragraphStyle] = paragraph {
                $0.firstLineHeadIndent = 10
                $0.headIndent = 10
                $0.paragraphSpacingBefore = beforeGap
                $0.paragraphSpacing = afterGap
            }
            if let info {
                let charAdvance = ("M" as NSString).size(withAttributes: [.font: mono]).width
                for pipe in info.pipeRanges {
                    runs.append((pipe, hidden))
                }
                for (col, cell) in info.cellRanges.enumerated()
                where col < info.columnMaxChars.count && col + 1 < info.pipeRanges.count {
                    let raw = text.substring(with: cell).count
                    let target = info.columnMaxChars[col] + 2
                    let diff = max(0, target - raw)
                    if diff > 0 {
                        let kernTarget = info.pipeRanges[col + 1]
                        runs.append((kernTarget, [
                            .font: NoteMarkdownTypography.hidden,
                            .foregroundColor: NSColor.clear,
                            .kern: CGFloat(diff) * charAdvance
                        ]))
                    }
                }
            }
        }
        base[.noteBlockDecoration] = decoration(
            .table(
                edge: edge, isHeader: isHeader, isDelimiter: isDelimiter,
                columnCount: info?.columnMaxChars.count ?? 1),
            fill: Theme.Colors.cardFill,
            ink: Theme.Colors.border,
            baseSize: baseSize)
        return LineStyle(base: base, runs: runs)
    }

    private static func paragraphSpacingStyle(
        previousKind: NoteMarkdown.Line.Kind?,
        nextKind: NoteMarkdown.Line.Kind?,
        index: Int,
        baseSize: CGFloat
    ) -> NSParagraphStyle? {
        let needsAfter = nextKind != nil && nextKind != .blank && nextKind != .paragraph
        let needsBefore = index > 0 && previousKind != nil && previousKind != .blank && previousKind != .paragraph
        guard needsAfter || needsBefore else { return nil }
        return paragraph {
            $0.paragraphSpacingBefore = needsBefore ? Theme.Spacing.xs : 0
            $0.paragraphSpacing = needsAfter ? Theme.Spacing.sm : 0
        }
    }

    private static func inlineRuns(
        _ inlines: [NoteMarkdown.Inline],
        lineFont: NSFont,
        text: NSString,
        lineIsRevealed: Bool,
        context: RenderContext
    ) -> [(range: NSRange, attributes: Attributes)] {
        var runs: [(range: NSRange, attributes: Attributes)] = []
        for (position, inline) in inlines.enumerated() {
            let font = spanFont(inlines[...position], lineFont: lineFont)
            let tokenRevealed =
                lineIsRevealed
                && !NoteRevealPolicy.hidesInlineMarkers(
                    of: inline, selection: context.selection, isFocused: context.isFocused)
            var markerLook = tokenRevealed ? revealedMarker.merging([.font: font]) { $1 } : hidden
            switch inline.kind {
            case .strong, .emphasis, .strongEmphasis:
                runs.append((inline.contentRange, [.font: font]))
                runs += inline.markerRanges.map { ($0, markerLook) }

            case .strikethrough:
                runs.append((inline.contentRange, [.strikethroughStyle: NSUnderlineStyle.single.rawValue]))
                runs += inline.markerRanges.map { ($0, markerLook) }

            case .highlight:
                let bg = color(Theme.Colors.noteHighlight).withAlphaComponent(0.32)
                runs.append((inline.contentRange, [.backgroundColor: bg]))
                runs += inline.markerRanges.map { ($0, markerLook) }

            case .math:
                let mathFont = NoteMarkdownTypography.math(baseSize: NoteMarkdownTypography.clamped(context.baseFontSize))
                if tokenRevealed { markerLook[.font] = mathFont }
                let bg = color(Theme.Colors.controlSurface).withAlphaComponent(0.65)
                runs.append((inline.contentRange, [.font: mathFont, .backgroundColor: bg]))
                runs += inline.markerRanges.map { ($0, markerLook) }

            case .code:
                let codeFont = NoteMarkdownTypography.inlineCode(matching: font)
                if tokenRevealed { markerLook[.font] = codeFont }
                let background = color(Theme.Colors.controlSurface)
                runs.append((inline.contentRange, [.font: codeFont, .backgroundColor: background]))
                runs += inline.markerRanges.map { ($0, markerLook) }

            case .link(let destination):
                let url = openableURL(destination)
                runs.append((inline.contentRange, linkLook(url, isRevealed: tokenRevealed)))
                runs += inline.markerRanges.map { ($0, markerLook) }

            case .wikilink(let target, _):
                var attrs = linkLook(nil, isRevealed: tokenRevealed)
                attrs[.foregroundColor] = color(Theme.Colors.accent)
                attrs[.noteWikilink] = target
                runs.append((inline.contentRange, attrs))
                runs += inline.markerRanges.map { ($0, markerLook) }

            case .autolink:
                let url = openableURL(text.substring(with: inline.contentRange))
                runs.append((inline.range, linkLook(url, isRevealed: tokenRevealed)))

            case .image:
                if !tokenRevealed {
                    runs.append((inline.contentRange, [.foregroundColor: color(Theme.Colors.noteText)]))
                    runs += inline.markerRanges.map { ($0, hidden) }
                } else {
                    runs.append((inline.contentRange, [.foregroundColor: color(Theme.Colors.textSecondary)]))
                    runs += inline.markerRanges.map { ($0, markerLook) }
                }
            }
        }
        return runs
    }

    private static func spanFont(_ spans: ArraySlice<NoteMarkdown.Inline>, lineFont: NSFont) -> NSFont {
        guard let span = spans.last else { return lineFont }
        var traits: NSFontDescriptor.SymbolicTraits = []
        for outer in spans where NSIntersectionRange(outer.range, span.range) == span.range {
            switch outer.kind {
            case .strong: traits.insert(.bold)
            case .emphasis: traits.insert(.italic)
            case .strongEmphasis: traits.formUnion([.bold, .italic])
            default: break
            }
        }
        return traits.isEmpty ? lineFont : NoteMarkdownTypography.adding(traits, to: lineFont)
    }

    private static func linkLook(_ url: URL?, isRevealed: Bool) -> Attributes {
        guard !isRevealed else { return [.foregroundColor: NSColor.linkColor] }
        var look: Attributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        if let url { look[.link] = url }
        return look
    }

    private static func openableURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
            let scheme = url.scheme?.lowercased(),
            openableSchemes.contains(scheme)
        else { return nil }
        return url
    }

    private static var revealedMarker: Attributes {
        [.foregroundColor: color(Theme.Colors.textTertiary)]
    }

    private static var checkedTask: Attributes {
        [
            .foregroundColor: color(Theme.Colors.textSecondary),
            .strikethroughStyle: NSUnderlineStyle.single.rawValue
        ]
    }

    private static let collapsedParagraph: NSParagraphStyle = paragraph {
        $0.minimumLineHeight = 0.01
        $0.maximumLineHeight = 0.01
        $0.paragraphSpacing = 0
        $0.paragraphSpacingBefore = 0
    }

    private static func codeParagraph(baseSize: CGFloat, spacingAfter: CGFloat = 0) -> NSParagraphStyle {
        paragraph {
            $0.firstLineHeadIndent = codeInset
            $0.headIndent = codeInset
            $0.paragraphSpacing = spacingAfter
        }
    }

    private static func indented(
        by indent: CGFloat, spacingBefore: CGFloat = 0, spacingAfter: CGFloat = 0,
        minimumLineHeight: CGFloat = 0
    ) -> NSParagraphStyle {
        paragraph {
            $0.firstLineHeadIndent = indent
            $0.headIndent = indent
            $0.paragraphSpacingBefore = spacingBefore
            $0.paragraphSpacing = spacingAfter
            if minimumLineHeight > 0 { $0.minimumLineHeight = minimumLineHeight }
        }
    }

    private static func hanging(
        _ marker: NSRange?,
        in text: NSString,
        contentIndent: CGFloat,
        baseSize: CGFloat,
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 0
    ) -> NSParagraphStyle {
        let markerText = marker.map { text.substring(with: $0) as NSString }
        let width =
            markerText?.size(withAttributes: [.font: NoteMarkdownTypography.body(baseSize: baseSize)]).width
            ?? 0
        return paragraph {
            $0.firstLineHeadIndent = max(0, contentIndent - width)
            $0.headIndent = contentIndent
            $0.paragraphSpacingBefore = spacingBefore
            $0.paragraphSpacing = spacingAfter
        }
    }

    private static func paragraph(_ configure: (NSMutableParagraphStyle) -> Void) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        configure(style)
        return style
    }

    private static func listDecoration(
        _ line: NoteMarkdown.Line,
        text: NSString,
        baseSize: CGFloat,
        isFoldable: Bool,
        isFolded: Bool
    ) -> NoteBlockDecoration {
        let shape: NoteBlockDecoration.Shape
        switch line.kind {
        case .task(let checked):
            shape = .task(level: line.level, checked: checked)
        case .ordered:
            let label = text.substring(with: line.markerRange ?? line.contentRange)
                .trimmingCharacters(in: .whitespaces)
            shape = .ordered(level: line.level, label: label)
        default:
            shape = .bullet(level: line.level)
        }
        return decoration(
            shape, fill: Theme.Colors.textSecondary, ink: Theme.Colors.textSecondary,
            baseSize: baseSize, isFoldable: isFoldable, isFolded: isFolded)
    }

    private static func fenceStart(for index: Int, in markdown: NoteMarkdown) -> Int {
        for block in markdown.fenceBlocks where block.contains(index) {
            return block.lowerBound
        }
        return index
    }

    private static func codeRow(_ index: Int, _ markdown: NoteMarkdown) -> NoteBlockDecoration.Shape.CodeRow {
        let blocks = markdown.fenceBlocks
        var low = 0
        var high = blocks.count
        while low < high {
            let middle = (low + high) / 2
            let block = blocks[middle]
            if index < block.lowerBound {
                high = middle
            } else if index > block.upperBound {
                low = middle + 1
            } else {
                if block.lowerBound == block.upperBound { return .single }
                if index == block.lowerBound { return .top }
                if index == block.upperBound { return .bottom }
                return .middle
            }
        }
        return .single
    }

    private static func language(_ kind: NoteMarkdown.Line.Kind) -> String? {
        guard case .fenceOpen(let language) = kind else { return nil }
        return language
    }

    private static func syntaxColor(_ kind: SyntaxKind) -> Color {
        switch kind {
        case .keyword: Theme.Colors.Syntax.keyword
        case .string: Theme.Colors.Syntax.string
        case .number: Theme.Colors.Syntax.number
        case .comment: Theme.Colors.Syntax.comment
        case .type: Theme.Colors.Syntax.type
        case .function: Theme.Colors.Syntax.function
        case .constant: Theme.Colors.Syntax.constant
        case .attribute: Theme.Colors.Syntax.attribute
        case .property: Theme.Colors.Syntax.property
        case .inserted: Theme.Colors.Syntax.inserted
        case .deleted: Theme.Colors.Syntax.deleted
        }
    }

    private static func decoration(
        _ shape: NoteBlockDecoration.Shape,
        fill: Color,
        ink: Color,
        baseSize: CGFloat,
        isFoldable: Bool = false,
        isFolded: Bool = false,
        isCopied: Bool = false
    ) -> NoteBlockDecoration {
        NoteBlockDecoration(
            shape: shape, fill: color(fill), ink: color(ink),
            bodyPointSize: baseSize, isFoldable: isFoldable, isFolded: isFolded,
            isCopied: isCopied)
    }

    private struct ColorKey: Hashable {
        let token: Color
        let preset: PaletteThemePreset
        let appearance: NSAppearance.Name?
    }

    private static func color(_ token: Color) -> NSColor {
        let key = ColorKey(
            token: token, preset: Theme.activePreset,
            appearance: NSAppearance.currentDrawing().name)
        if let cached = resolved[key] { return cached }
        let pinned = NSColor(cgColor: NSColor(token).cgColor) ?? NSColor(token)
        resolved[key] = pinned
        return pinned
    }

    static func invalidateColors() {
        resolved.removeAll()
    }

    private static var resolved: [ColorKey: NSColor] = [:]
}
