import Foundation

enum PalettePresentation: Equatable {
    case compactBar, expanded

    static func resolve(
        compactMode: Bool, mode: PaletteMode, forceExpanded: Bool, query: String
    ) -> Self {
        guard compactMode, mode == .launcher, !forceExpanded,
            query.allSatisfy(\.isWhitespace)
        else {
            return .expanded
        }
        return .compactBar
    }

    var renderingOutset: CGFloat { self == .compactBar ? Theme.Size.paletteGlassOutset : 0 }

    func height(in metrics: InterfaceMetrics) -> CGFloat {
        switch self {
        case .compactBar:
            metrics.size.compactHeight
        case .expanded:
            metrics.size.panelHeight
        }
    }
}
