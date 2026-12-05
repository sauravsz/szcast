import AppKit

/// Fonts shared by live Markdown rendering, layout geometry, and typing defaults.
@MainActor
enum NoteMarkdownTypography {
    static let defaultBodySize: CGFloat = size(.title3)
    static let minimumSize: CGFloat = 11
    static let maximumSize: CGFloat = 28

    static let body = body(baseSize: defaultBodySize)
    static let heading1 = heading(1, baseSize: defaultBodySize)
    static let heading2 = heading(2, baseSize: defaultBodySize)
    static let heading3 = heading(3, baseSize: defaultBodySize)
    static let inlineCode = NSFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular)
    static let codeBlock = codeBlock(baseSize: defaultBodySize)

    static let hidden = NSFont.systemFont(ofSize: 0.01)
    static let collapsed = NSFont.systemFont(ofSize: 0.01)

    static func clamped(_ baseSize: CGFloat) -> CGFloat {
        min(max(baseSize, minimumSize), maximumSize)
    }

    static func body(baseSize: CGFloat = defaultBodySize) -> NSFont {
        NSFont.systemFont(ofSize: clamped(baseSize))
    }

    static func heading(_ level: Int, baseSize: CGFloat = defaultBodySize) -> NSFont {
        let scale = clamped(baseSize) / defaultBodySize
        switch level {
        case 1:
            return NSFont.systemFont(ofSize: round(size(.largeTitle) * scale), weight: .bold)
        case 2:
            return NSFont.systemFont(ofSize: round(size(.title1) * scale), weight: .bold)
        case 3:
            return NSFont.systemFont(ofSize: round(size(.title2) * scale), weight: .semibold)
        case 4:
            return NSFont.systemFont(ofSize: round((defaultBodySize + 1) * scale), weight: .semibold)
        default:
            return NSFont.systemFont(ofSize: clamped(baseSize), weight: .semibold)
        }
    }

    static func codeBlock(baseSize: CGFloat = defaultBodySize) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: max(10, clamped(baseSize) - 1), weight: .regular)
    }

    static func inlineCode(matching font: NSFont) -> NSFont {
        if let mono = NSFont(
            name: inlineCode.fontName, size: font.pointSize) {
            return mono
        }
        return NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
    }

    static func calloutTitle(baseSize: CGFloat = defaultBodySize) -> NSFont {
        NSFont.systemFont(ofSize: clamped(baseSize), weight: .semibold)
    }

    static func codeBadge(baseSize: CGFloat = defaultBodySize) -> NSFont {
        NSFont.systemFont(ofSize: max(9, round(clamped(baseSize) * 0.72)), weight: .semibold)
    }

    static func math(baseSize: CGFloat = defaultBodySize) -> NSFont {
        let size = clamped(baseSize)
        if let italicSerif = NSFontManager.shared.font(
            withFamily: "Georgia", traits: .italicFontMask, weight: 5, size: size) {
            return italicSerif
        }
        return NSFont.monospacedSystemFont(ofSize: max(10, size - 0.5), weight: .regular)
    }

    static func adding(_ traits: NSFontDescriptor.SymbolicTraits, to font: NSFont) -> NSFont {
        var combined = font.fontDescriptor.symbolicTraits.union(traits)
        if let traitDict = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any],
            let weight = traitDict[.weight] as? CGFloat,
            weight >= 0.2
        {
            combined.insert(.bold)
        }
        let descriptor = font.fontDescriptor.withSymbolicTraits(combined)
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    private static func size(_ style: NSFont.TextStyle) -> CGFloat {
        NSFont.preferredFont(forTextStyle: style).pointSize
    }
}
