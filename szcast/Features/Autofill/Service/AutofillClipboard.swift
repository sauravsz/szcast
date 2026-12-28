import AppKit

/// Only the pasteboard generation survives the synchronous write, never the code.
@MainActor
final class AutofillClipboard {
    private let pasteboard: NSPasteboard
    private let lifetime: Duration
    private var writtenChangeCount: Int?
    private var expiry: Task<Void, Never>?

    init(pasteboard: NSPasteboard = .general, lifetime: Duration = .seconds(30)) {
        self.pasteboard = pasteboard
        self.lifetime = lifetime
    }

    var changeCount: Int { pasteboard.changeCount }

    func copyIfUnchanged(since initialCount: Int, currentCode: () -> String) {
        guard changeCount == initialCount else { return }
        let code = currentCode()
        guard !code.isEmpty else { return }

        // Set privacy markers before publishing so a history watcher never sees plain text alone.
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              item.setData(Data(), forType: .init("org.nspasteboard.TransientType")),
              item.setData(Data(), forType: .init("com.apple.is-sensitive")),
              item.setString(code, forType: .string), changeCount == initialCount else { return }

        pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.writeObjects([item]) else { return }
        expiry?.cancel()
        writtenChangeCount = changeCount
        expiry = Task { [weak self, lifetime] in
            do { try await Task.sleep(for: lifetime) } catch { return }
            guard !Task.isCancelled else { return }
            self?.clearIfOwned()
        }
    }

    func clearIfOwned() {
        expiry?.cancel()
        expiry = nil
        defer { writtenChangeCount = nil }
        guard let writtenChangeCount, writtenChangeCount == changeCount else { return }
        pasteboard.clearContents()
    }
}
