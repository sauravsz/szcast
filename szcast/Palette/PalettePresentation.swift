import Foundation

enum PalettePresentation: Equatable {
    case compactBar, compactWidgets, expanded

    static func resolve(
        compactMode: Bool, mode: PaletteMode, forceExpanded: Bool, query: String,
        showCompactWidgets: @autoclosure () -> Bool
    ) -> Self {
        guard compactMode, mode == .launcher, !forceExpanded,
            query.allSatisfy(\.isWhitespace)
        else {
            return .expanded
        }
        guard showCompactWidgets() else { return .compactBar }
        return query.isEmpty ? .compactWidgets : .expanded
    }

    var renderingOutset: CGFloat { self == .compactBar ? Theme.Size.paletteGlassOutset : 0 }

    func height(in metrics: InterfaceMetrics) -> CGFloat {
        switch self {
        case .compactBar:
            metrics.size.compactHeight
        case .compactWidgets:
            metrics.size.compactHeight + metrics.size.widgetRowHeight + metrics.spacing.md * 2
        case .expanded:
            metrics.size.panelHeight
        }
    }

    func selectedWidgetIndex(_ selected: Int?, count: Int) -> Int? {
        guard self != .compactBar, count > 0 else { return nil }
        if let selected, (0..<count).contains(selected) { return selected }
        return nil
    }
}
