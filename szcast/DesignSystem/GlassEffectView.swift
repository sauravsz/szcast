import SwiftUI

struct GlassEffectView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.themeTokens) private var tokens

    var body: some View {
        let increased = contrast == .increased
        if reduceTransparency {
            Theme.Colors.panelOpaqueBackground
                .overlay {
                    Rectangle().strokeBorder(
                        increased ? tokens.hairlineHover : Theme.Colors.border,
                        lineWidth: increased ? 1.5 : 0.75
                    )
                }
        } else {
            NativeGlassEffectView()
                .overlay {
                    if increased {
                        Rectangle().strokeBorder(tokens.hairlineHover, lineWidth: 1.0)
                    }
                }
        }
    }
}

private struct NativeGlassEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSGlassEffectView {
        NSGlassEffectView()
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {}
}
