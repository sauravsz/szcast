import CoreGraphics
import Foundation

enum DictationMode: String, CaseIterable, Identifiable, Sendable {
    case pushToTalk
    case toggle

    var id: Self { self }
    var title: String {
        self == .pushToTalk
            ? String(localized: "Hold to talk (double-tap for hands-free)")
            : String(localized: "Press to start or stop")
    }
}

enum DictationPillPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case bottomCenter
    case topNotch
    case topRight
    case nearCaret

    var id: Self { self }

    var title: String {
        switch self {
        case .bottomCenter: return String(localized: "Bottom Center")
        case .topNotch: return String(localized: "Top Notch / Dynamic Bar")
        case .topRight: return String(localized: "Top Right Corner")
        case .nearCaret: return String(localized: "Near Text Caret")
        }
    }
}

/// Pure single-source sizing and screen-anchoring math shared by `DictationPanelView` and `DictationPanelController`.
enum DictationPillLayout {
    struct Input: Equatable, Sendable {
        var isCompact: Bool
        var isLockedHandsFree: Bool
        var isHovering: Bool
        var isRawMode: Bool
        var isMicSilent: Bool
        var isClamshellMuffled: Bool
        var commandModeText: String?
        var previewText: String
    }

    static func widthBounds(for input: Input) -> (min: CGFloat, max: CGFloat, target: CGFloat) {
        let expanded = input.isLockedHandsFree || input.isHovering
        if input.isCompact {
            let width: CGFloat = expanded ? 116 : 84
            return (min: 74, max: width, target: width)
        }
        let hasCommand = !(input.commandModeText?.isEmpty ?? true)
        if hasCommand {
            let count = input.commandModeText?.count ?? 0
            let width = min(360, max(240, CGFloat(count * 7 + 110)))
            return (min: 160, max: 360, target: width)
        }
        let baseFloor: CGFloat
        if input.isLockedHandsFree {
            baseFloor = 248
        } else if input.isHovering || input.isMicSilent || input.isClamshellMuffled || input.isRawMode {
            baseFloor = 224
        } else {
            baseFloor = 192
        }
        if input.previewText.isEmpty {
            return (min: 160, max: baseFloor, target: baseFloor)
        }
        let extraPadding: CGFloat = input.isLockedHandsFree ? 120 : 85
        let width = min(360, max(baseFloor, CGFloat(input.previewText.count * 7) + extraPadding))
        return (min: 160, max: 360, target: width)
    }

    static func heightBounds(isCompact: Bool, isFallback: Bool) -> (min: CGFloat, max: CGFloat) {
        if isFallback { return (52, 96) }
        return isCompact ? (34, 48) : (36, 56)
    }

    static func shouldResize(
        current: CGSize,
        target: CGSize,
        elapsed: TimeInterval,
        immediate: Bool,
        previewCleared: Bool
    ) -> Bool {
        let widthDiff = abs(current.width - target.width)
        let heightDiff = abs(current.height - target.height)
        if immediate {
            return widthDiff > 0.5 || heightDiff > 0.5
        }
        guard widthDiff > 8 || heightDiff > 1 else { return false }
        return elapsed >= 0.14 || widthDiff >= 28 || heightDiff > 1 || previewCleared
    }

    static func frameForPill(
        size: CGSize,
        position: DictationPillPosition,
        visibleFrame: CGRect,
        fullFrame: CGRect,
        caretRect: CGRect?
    ) -> CGRect {
        let margin: CGFloat = 14
        let origin: CGPoint
        switch position {
        case .bottomCenter:
            origin = CGPoint(
                x: visibleFrame.midX - size.width / 2,
                y: visibleFrame.minY + visibleFrame.height * 0.08 - size.height / 2
            )
        case .topNotch:
            let topSafeY = min(visibleFrame.maxY - size.height - 6, fullFrame.maxY - 38 - size.height)
            origin = CGPoint(
                x: visibleFrame.midX - size.width / 2,
                y: max(visibleFrame.minY + margin, topSafeY)
            )
        case .topRight:
            origin = CGPoint(
                x: visibleFrame.maxX - size.width - 18,
                y: visibleFrame.maxY - size.height - margin
            )
        case .nearCaret:
            if let caret = caretRect, caret.height > 0 {
                let clampedX = min(
                    max(caret.minX, visibleFrame.minX + margin),
                    visibleFrame.maxX - size.width - margin
                )
                let belowY = caret.minY - size.height - 8
                let finalY = belowY >= visibleFrame.minY + margin
                    ? belowY
                    : min(visibleFrame.maxY - size.height - margin, caret.maxY + 8)
                origin = CGPoint(x: clampedX, y: finalY)
            } else {
                origin = CGPoint(
                    x: visibleFrame.midX - size.width / 2,
                    y: visibleFrame.minY + visibleFrame.height * 0.08 - size.height / 2
                )
            }
        }
        return CGRect(origin: origin, size: size)
    }
}
