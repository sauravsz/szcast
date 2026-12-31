import AppKit
#if canImport(SzcastNotesCore)
import SzcastNotesCore
#endif

/// Shared vector drawing and hit-test geometry helpers for Obsidian block bands, tables, and chrome.
enum NoteBlockDrawingHelpers {
    private static let bandCornerRadius: CGFloat = Theme.Radius.menu
    private static let calloutRailWidth: CGFloat = 3
    private static let copyPillHorizontalPadding: CGFloat = 7
    private static let copyPillHeight: CGFloat = 16
    private static let copyPillRightInset: CGFloat = 8
    private static let foldGlyphSize: CGFloat = 7

    static func calloutColor(for kind: NoteCalloutKind) -> NSColor {
        switch kind {
        case .note, .info, .todo:
            return .systemBlue
        case .abstract, .tip:
            return .systemTeal
        case .success:
            return .systemGreen
        case .question:
            return NSColor(red: 0.90, green: 0.65, blue: 0.14, alpha: 1.0)
        case .warning:
            return .systemOrange
        case .failure, .danger, .bug:
            return .systemRed
        case .example:
            return .systemPurple
        case .quote:
            return .secondaryLabelColor
        }
    }

    static func bandPath(_ rect: CGRect, topRadius: CGFloat, bottomRadius: CGFloat) -> CGPath {
        let minX = rect.minX
        let maxX = rect.maxX
        let minY = rect.minY
        let maxY = rect.maxY
        let path = CGMutablePath()
        path.move(to: CGPoint(x: minX + topRadius, y: minY))
        path.addLine(to: CGPoint(x: maxX - topRadius, y: minY))
        path.addArc(
            tangent1End: CGPoint(x: maxX, y: minY),
            tangent2End: CGPoint(x: maxX, y: minY + topRadius),
            radius: topRadius)
        path.addLine(to: CGPoint(x: maxX, y: maxY - bottomRadius))
        path.addArc(
            tangent1End: CGPoint(x: maxX, y: maxY),
            tangent2End: CGPoint(x: maxX - bottomRadius, y: maxY),
            radius: bottomRadius)
        path.addLine(to: CGPoint(x: minX + bottomRadius, y: maxY))
        path.addArc(
            tangent1End: CGPoint(x: minX, y: maxY),
            tangent2End: CGPoint(x: minX, y: maxY - bottomRadius),
            radius: bottomRadius)
        path.addLine(to: CGPoint(x: minX, y: minY + topRadius))
        path.addArc(
            tangent1End: CGPoint(x: minX, y: minY),
            tangent2End: CGPoint(x: minX + topRadius, y: minY),
            radius: topRadius)
        path.closeSubpath()
        return path
    }

    static func radii(for edge: NoteBandEdge) -> (top: CGFloat, bottom: CGFloat) {
        switch edge {
        case .single: (bandCornerRadius, bandCornerRadius)
        case .top: (bandCornerRadius, 0)
        case .middle: (0, 0)
        case .bottom: (0, bandCornerRadius)
        }
    }

    static func copyPillContainerRect(
        fragmentFrame: CGRect,
        containerWidth: CGFloat,
        isCopied: Bool = false,
        bodyPointSize: CGFloat = 14
    ) -> CGRect {
        let label = isCopied ? "Copied" : "Copy"
        let clampedSize = min(max(bodyPointSize, 11), 28)
        let badgeFont = NSFont.systemFont(ofSize: max(9, round(clampedSize * 0.72)), weight: .semibold)
        let copySize = (label as NSString).size(withAttributes: [.font: badgeFont])
        let width = max(40, ceil(copySize.width) + copyPillHorizontalPadding * 2)
        let height: CGFloat = copyPillHeight
        let x = max(8, containerWidth - width - copyPillRightInset)
        let y = fragmentFrame.minY + max(2, (fragmentFrame.height - height) / 2)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func foldChevronContainerRect(fragmentFrame: CGRect, firstLine: CGRect) -> CGRect {
        let size: CGFloat = 14
        let x = -size - 5
        let y = fragmentFrame.minY + firstLine.midY - size / 2
        return CGRect(x: x, y: y, width: size, height: size)
    }

    static func drawCodeHeaderControls(
        language: String?,
        isCopied: Bool,
        left: CGFloat,
        top: CGFloat,
        fragmentHeight: CGFloat,
        containerWidth: CGFloat,
        ink: NSColor,
        bodyPointSize: CGFloat,
        in context: CGContext
    ) {
        let label = isCopied ? "Copied" : "Copy"
        let clampedSize = min(max(bodyPointSize, 11), 28)
        let badgeFont = NSFont.systemFont(ofSize: max(9, round(clampedSize * 0.72)), weight: .semibold)
        let copyColor = isCopied ? NSColor.systemGreen : ink
        let copyAttr = NSAttributedString(
            string: label, attributes: [.font: badgeFont, .foregroundColor: copyColor])
        let copySize = copyAttr.size()
        let pillWidth = max(40, ceil(copySize.width) + copyPillHorizontalPadding * 2)
        let pillRect = CGRect(
            x: left + containerWidth - pillWidth - copyPillRightInset,
            y: top + max(2, (fragmentHeight - copyPillHeight) / 2),
            width: pillWidth,
            height: copyPillHeight)

        context.saveGState()
        context.setFillColor(ink.withAlphaComponent(isCopied ? 0.18 : 0.10).cgColor)
        context.addPath(bandPath(pillRect, topRadius: 4, bottomRadius: 4))
        context.fillPath()
        context.restoreGState()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let copyOrigin = CGPoint(
            x: pillRect.midX - copySize.width / 2,
            y: pillRect.midY - copySize.height / 2)
        copyAttr.draw(at: copyOrigin)

        if let language, !language.isEmpty {
            let langAttr = NSAttributedString(
                string: language.uppercased(),
                attributes: [.font: badgeFont, .foregroundColor: ink.withAlphaComponent(0.75)])
            let langSize = langAttr.size()
            let langOrigin = CGPoint(
                x: pillRect.minX - langSize.width - 10,
                y: pillRect.midY - langSize.height / 2)
            langAttr.draw(at: langOrigin)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    static func drawCallout(
        kind: NoteCalloutKind,
        edge: NoteBandEdge,
        isHeader: Bool,
        defaultTitle: String?,
        left: CGFloat,
        top: CGFloat,
        fragmentHeight: CGFloat,
        firstLine: CGRect,
        containerWidth: CGFloat,
        bodyPointSize: CGFloat,
        in context: CGContext
    ) {
        let tint = calloutColor(for: kind)
        let rect = CGRect(x: left, y: top, width: containerWidth, height: fragmentHeight)
        let radius = radii(for: edge)

        context.saveGState()
        context.setFillColor(tint.withAlphaComponent(0.10).cgColor)
        context.addPath(bandPath(rect, topRadius: radius.top, bottomRadius: radius.bottom))
        context.fillPath()

        context.addPath(bandPath(rect, topRadius: radius.top, bottomRadius: radius.bottom))
        context.clip()
        context.setFillColor(tint.withAlphaComponent(0.85).cgColor)
        context.fill(CGRect(x: left, y: top, width: calloutRailWidth, height: fragmentHeight))
        context.restoreGState()

        guard isHeader else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let iconSize = max(13, min(18, bodyPointSize * 0.95))
        let iconRect = CGRect(
            x: left + 12,
            y: top + firstLine.midY - iconSize / 2,
            width: iconSize,
            height: iconSize)
        if let symbol = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: iconSize - 1, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
            let tinted = symbol.withSymbolConfiguration(config)
            tinted?.draw(in: iconRect)
        }
        if let defaultTitle, !defaultTitle.isEmpty {
            let clampedSize = min(max(bodyPointSize, 11), 28)
            let titleFont = NSFont.systemFont(ofSize: clampedSize, weight: .semibold)
            let titleAttr = NSAttributedString(
                string: defaultTitle,
                attributes: [
                    .font: titleFont,
                    .foregroundColor: tint
                ])
            let size = titleAttr.size()
            titleAttr.draw(
                at: CGPoint(x: iconRect.maxX + 8, y: top + firstLine.midY - size.height / 2))
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    static func drawTable(
        edge: NoteBandEdge,
        isHeader: Bool,
        isDelimiter: Bool,
        columnCount: Int,
        left: CGFloat,
        top: CGFloat,
        fragmentHeight: CGFloat,
        containerWidth: CGFloat,
        fill: NSColor,
        ink: NSColor,
        in context: CGContext
    ) {
        let rect = CGRect(x: left, y: top, width: containerWidth, height: fragmentHeight)
        let radius = radii(for: edge)
        context.saveGState()
        context.setFillColor(fill.withAlphaComponent(isHeader ? 0.55 : 0.22).cgColor)
        context.addPath(bandPath(rect, topRadius: radius.top, bottomRadius: radius.bottom))
        context.fillPath()

        if isDelimiter {
            let midY = (top + fragmentHeight / 2).rounded()
            context.setFillColor(ink.withAlphaComponent(0.45).cgColor)
            context.fill(CGRect(x: left + 1, y: midY, width: max(0, containerWidth - 2), height: 1))
        } else {
            context.setStrokeColor(ink.withAlphaComponent(0.28).cgColor)
            context.setLineWidth(0.75)
            context.addPath(bandPath(rect.insetBy(dx: 0.5, dy: 0), topRadius: radius.top, bottomRadius: radius.bottom))
            context.strokePath()
            if columnCount > 1 && !isHeader {
                let bottomY = rect.maxY.rounded() - 0.5
                context.move(to: CGPoint(x: left, y: bottomY))
                context.addLine(to: CGPoint(x: left + containerWidth, y: bottomY))
                context.strokePath()
            }
        }
        context.restoreGState()
    }

    static func drawMetaBand(
        label: String?,
        edge: NoteBandEdge,
        left: CGFloat,
        top: CGFloat,
        fragmentHeight: CGFloat,
        containerWidth: CGFloat,
        fill: NSColor,
        ink: NSColor,
        bodyPointSize: CGFloat,
        in context: CGContext
    ) {
        let rect = CGRect(x: left, y: top, width: containerWidth, height: fragmentHeight)
        let radius = radii(for: edge)
        context.saveGState()
        context.setFillColor(fill.withAlphaComponent(0.32).cgColor)
        context.addPath(bandPath(rect, topRadius: radius.top, bottomRadius: radius.bottom))
        context.fillPath()
        context.restoreGState()

        if let label, edge == .top || edge == .single {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let clampedSize = min(max(bodyPointSize, 11), 28)
            let badgeFont = NSFont.systemFont(ofSize: max(9, round(clampedSize * 0.72)), weight: .semibold)
            let attr = NSAttributedString(
                string: label,
                attributes: [
                    .font: badgeFont,
                    .foregroundColor: ink.withAlphaComponent(0.65)
                ])
            let size = attr.size()
            attr.draw(at: CGPoint(x: left + containerWidth - size.width - 8, y: top + 3))
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    static func drawFoldChevron(
        isFolded: Bool,
        left: CGFloat,
        top: CGFloat,
        firstLine: CGRect,
        ink: NSColor,
        in context: CGContext
    ) {
        let centerX = left - 12
        let centerY = top + firstLine.midY
        let half = foldGlyphSize / 2
        context.saveGState()
        context.setStrokeColor(ink.withAlphaComponent(isFolded ? 0.95 : 0.45).cgColor)
        context.setLineWidth(1.4)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if isFolded {
            context.move(to: CGPoint(x: centerX - half * 0.45, y: centerY - half))
            context.addLine(to: CGPoint(x: centerX + half * 0.55, y: centerY))
            context.addLine(to: CGPoint(x: centerX - half * 0.45, y: centerY + half))
        } else {
            context.move(to: CGPoint(x: centerX - half, y: centerY - half * 0.45))
            context.addLine(to: CGPoint(x: centerX, y: centerY + half * 0.55))
            context.addLine(to: CGPoint(x: centerX + half, y: centerY - half * 0.45))
        }
        context.strokePath()
        context.restoreGState()
    }
}
