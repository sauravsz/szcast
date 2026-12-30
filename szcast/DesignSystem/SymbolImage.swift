import SwiftUI

/// A symbol falling back to a bundled asset of the same name, since not all are system.
struct SymbolImage: View {
    let name: String
    let size: CGFloat
    var monochrome = false
    var weight: Font.Weight = .regular
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let resolved = SystemSymbolName.resolve(name, isDark: colorScheme == .dark)
        if NSImage(systemSymbolName: resolved, accessibilityDescription: nil) != nil {
            Image(systemName: resolved)
                .font(.system(size: size, weight: weight))
                .symbolRenderingMode(monochrome ? .monochrome : .hierarchical)
        } else if NSImage(named: name) != nil {
            Image(name)
                .renderingMode(monochrome ? .template : .original)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "questionmark.square.dashed")
                .font(.system(size: size, weight: weight))
                .symbolRenderingMode(monochrome ? .monochrome : .hierarchical)
        }
    }
}
