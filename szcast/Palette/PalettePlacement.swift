import CoreGraphics

/// Pure, with every screen fact injected, so this stays testable off a display.
enum PalettePlacement {
    static let maxSnapEntrySpeedPointsPerSecond: CGFloat = 600

    static func activePanelWidth(
        isCompact: Bool, compactWidth: CGFloat, expandedWidth: CGFloat
    ) -> CGFloat {
        isCompact ? compactWidth : expandedWidth
    }

    static func shouldSuppressAutoDismiss(
        isVisible: Bool,
        isShowingDialog: Bool,
        isCapturingSelection: Bool,
        isMenuOpen: Bool,
        keyWindowIsMenuPanel: Bool,
        isQuickLookVisible: Bool,
        keyWindowIsQuickLook: Bool,
        isAuthenticating: Bool,
        isShowingExternalPicker: Bool,
        hasModalWindow: Bool = false
    ) -> Bool {
        !isVisible
            || isShowingDialog
            || isCapturingSelection
            || isMenuOpen
            || keyWindowIsMenuPanel
            || isQuickLookVisible
            || keyWindowIsQuickLook
            || isAuthenticating
            || isShowingExternalPicker
            || hasModalWindow
    }

    /// The visible surface stays anchored while native glass draws outside its bounds.
    static func frame(
        at anchor: CGPoint, size: CGSize, outset: CGFloat, horizontalOffset: CGFloat = 0
    ) -> CGRect {
        CGRect(x: anchor.x + horizontalOffset, y: anchor.y - size.height, width: size.width, height: size.height)
            .insetBy(dx: -outset, dy: -outset)
    }

    static func anchor(of frame: CGRect, outset: CGFloat, horizontalOffset: CGFloat = 0) -> CGPoint {
        CGPoint(x: frame.minX + outset - horizontalOffset, y: frame.maxY - outset)
    }

    // Drag and restoration always use the full palette's top-left corner.
    static func pickerOffset(
        from anchor: CGPoint, panelWidth: CGFloat, pickerWidth: CGFloat, in visibleFrame: CGRect
    ) -> CGFloat {
        let centered = anchor.x + ((panelWidth - pickerWidth) / 2).rounded()
        return max(visibleFrame.minX, min(centered, visibleFrame.maxX - pickerWidth)) - anchor.x
    }

    /// The untouched placement: centred, top edge a fraction of the way down, growing downward.
    static func defaultAnchor(
        in visibleFrame: CGRect, width: CGFloat, topMarginFraction: CGFloat
    )
        -> CGPoint
    {
        CGPoint(
            x: visibleFrame.midX - width / 2,
            y: visibleFrame.maxY - visibleFrame.height * topMarginFraction)
    }

    /// Kept against its display: right of its left edge, down from its top.
    static func offset(of anchor: CGPoint, on visibleFrame: CGRect) -> CGPoint {
        CGPoint(x: anchor.x - visibleFrame.minX, y: visibleFrame.maxY - anchor.y)
    }

    static func anchor(for offset: CGPoint, on visibleFrame: CGRect) -> CGPoint {
        CGPoint(x: visibleFrame.minX + offset.x, y: visibleFrame.maxY - offset.y)
    }

    static func expandedCenterY(in visibleFrame: CGRect, expandedHeight: CGFloat) -> CGFloat {
        visibleFrame.midY + expandedHeight / 2
    }

    /// Shifts an expanded top anchor upward on short displays so the bottom bar stays visible,
    /// without letting the top edge leave `visibleFrame`.
    static func clampedExpandedAnchor(
        _ anchor: CGPoint, panelHeight: CGFloat, in visibleFrame: CGRect
    ) -> CGPoint {
        let minTop = visibleFrame.minY + panelHeight
        return CGPoint(x: anchor.x, y: min(max(anchor.y, minTop), visibleFrame.maxY))
    }

    /// Nil once the display shows too little of the compact bar to grab it back.
    static func restored(
        _ stored: CGPoint, graspable: CGSize, visibleFrame: CGRect, minimumVisible: CGFloat
    ) -> CGPoint? {
        let bar = CGRect(
            x: stored.x, y: stored.y - graspable.height,
            width: graspable.width, height: graspable.height)
        let shown = visibleFrame.intersection(bar)
        return !shown.isNull && shown.width >= minimumVisible && shown.height >= minimumVisible
            ? stored : nil
    }

    enum HeightSnap: Equatable {
        case home
        case expandedCenter
    }

    struct Snap {
        let anchor: CGPoint
        let centeredX: Bool
        let height: HeightSnap?
    }

    /// Height detents exist only on the invisible vertical centre line.
    static func snapped(
        _ anchor: CGPoint, home: CGPoint, visibleFrame: CGRect,
        expandedHeight: CGFloat, within distance: CGFloat, previous: Snap?, speed: CGFloat
    ) -> Snap {
        let wasCentered = previous?.centeredX ?? false
        let allowsEntry = speed <= maxSnapEntrySpeedPointsPerSecond
        guard abs(anchor.x - home.x) <= distance * (wasCentered ? 2 : 1),
            wasCentered || allowsEntry
        else {
            return Snap(anchor: anchor, centeredX: false, height: nil)
        }
        let expandedY = expandedCenterY(in: visibleFrame, expandedHeight: expandedHeight)
        let candidateHeight: HeightSnap?
        if abs(anchor.y - home.y) <= distance
            && abs(anchor.y - home.y) <= abs(anchor.y - expandedY)
        {
            candidateHeight = .home
        } else if abs(anchor.y - expandedY) <= distance {
            candidateHeight = .expandedCenter
        } else {
            candidateHeight = nil
        }
        let height = allowsEntry || candidateHeight == previous?.height ? candidateHeight : nil
        let y: CGFloat =
            switch height {
            case .home: home.y
            case .expandedCenter: expandedY
            case nil: anchor.y
            }
        return Snap(anchor: CGPoint(x: home.x, y: y), centeredX: true, height: height)
    }
}

enum MenuPanelCorner: Equatable {
    case bottomLeading
    case bottomTrailing
    case belowHeaderTrailing
    case belowControl(CGRect, trailing: Bool = true)

    func frame(
        contentSize: CGSize, parentFrame: CGRect, visibleFrame: CGRect,
        inset: CGFloat, headerExtent: CGFloat
    ) -> CGRect {
        let origin: CGPoint =
            switch self {
            case .bottomLeading:
                CGPoint(x: parentFrame.minX + inset, y: parentFrame.minY + inset)
            case .bottomTrailing:
                CGPoint(
                    x: parentFrame.maxX - inset - contentSize.width,
                    y: parentFrame.minY + inset)
            case .belowHeaderTrailing:
                CGPoint(
                    x: parentFrame.maxX - inset * 2 - contentSize.width,
                    y: parentFrame.maxY - headerExtent - contentSize.height)
            case .belowControl(let control, let trailing):
                inputOrigin(
                    control: control, trailing: trailing, contentSize: contentSize,
                    parentFrame: parentFrame, visibleFrame: visibleFrame, inset: inset)
            }
        return CGRect(origin: origin, size: contentSize)
    }

    private func inputOrigin(
        control: CGRect, trailing: Bool, contentSize: CGSize,
        parentFrame: CGRect, visibleFrame: CGRect, inset: CGFloat
    ) -> CGPoint {
        let bounds = visibleFrame.insetBy(dx: inset, dy: inset)
        let below = parentFrame.maxY - control.maxY - inset - contentSize.height
        let above = parentFrame.maxY - control.minY + inset
        let y = below < bounds.minY && above + contentSize.height <= bounds.maxY ? above : below
        return CGPoint(
            x: min(
                max(
                    parentFrame.minX + (trailing ? control.maxX - contentSize.width : control.minX),
                    bounds.minX),
                bounds.maxX - contentSize.width),
            y: min(max(y, bounds.minY), bounds.maxY - contentSize.height))
    }
}
