import AppKit
import Foundation
import QuickLookUI

// This standalone harness only needs a panel type for focus restoration.
final class PalettePanel: NSPanel {}

@main
struct QuickLookTest {
    static func main() async {
        let shortcut = PaletteShortcut.resolve(
            command: true, shift: false, option: false, control: false, isDeleteKey: false,
            matches: { $0 == "y" })
        check(shortcut == .quickLook ? "true" : "false", "true")
        check(PaletteShortcut.quickLook.requiresExpanded ? "true" : "false", "true")

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-quicklook.txt")
        try? "test quick look content".write(to: temp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: temp) }

        await MainActor.run {
            let coordinator = QuickLookCoordinator.shared
            check(coordinator.numberOfPreviewItems(in: nil).description, "0")
            coordinator.toggle(url: temp)
            check(coordinator.numberOfPreviewItems(in: nil).description, "1")
            check(((coordinator.previewPanel(nil, previewItemAt: 0) as? NSURL)?.path) ?? "", temp.path)
            coordinator.close()
            check(coordinator.numberOfPreviewItems(in: nil).description, "0")

            coordinator.toggle(url: temp, title: "Image")
            check(coordinator.numberOfPreviewItems(in: nil).description, "1")
            let titled = coordinator.previewPanel(nil, previewItemAt: 0)
            check(titled?.previewItemURL?.path ?? "", temp.path)
            check(titled?.previewItemTitle.flatMap { $0 } ?? "", "Image")
            coordinator.close()
            check(coordinator.numberOfPreviewItems(in: nil).description, "0")
        }
    }

    private static func check(_ actual: String, _ expected: String) {
        guard actual == expected else {
            fatalError("Expected '\(expected)' but got '\(actual)'")
        }
    }
}
