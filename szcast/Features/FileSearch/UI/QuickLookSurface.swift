import QuickLookUI
import SwiftUI

struct QuickLookSurface: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = PreviewQuickLookView(frame: .zero, style: .normal) ?? PreviewQuickLookView()
        // Arrow-keying a list must not start a movie, and the panel outlives any one preview.
        view.autostarts = false
        view.shouldCloseWithWindow = false
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        guard view.previewItem as? URL != url else { return }
        view.previewItem = url as NSURL
    }

    /// The preview holds its decoder open until it is closed, and this is the last chance.
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}

/// Clicking the preview must not move the keyboard off the search field.
private final class PreviewQuickLookView: QLPreviewView, KeyboardFocusRefusing {}
