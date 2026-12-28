import AppKit

@main
struct AutofillClipboardTest {
    @MainActor
    static func main() async throws {
        // Never use the system clipboard or a real login in this harness.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let clipboard = AutofillClipboard(pasteboard: board, lifetime: .milliseconds(100))
        func replaceWithUserCopy() {
            board.clearContents()
            precondition(board.setString("user-copy", forType: .string))
        }

        replaceWithUserCopy()
        let initial = board.changeCount
        clipboard.copyIfUnchanged(since: initial) { "" }
        precondition(board.changeCount == initial)
        replaceWithUserCopy()
        clipboard.copyIfUnchanged(since: initial) { fatalError("Stale request generated a code") }
        precondition(board.string(forType: .string) == "user-copy")

        clipboard.copyIfUnchanged(since: board.changeCount) {
            replaceWithUserCopy()
            return "stale-fixture"
        }
        precondition(board.string(forType: .string) == "user-copy")

        clipboard.copyIfUnchanged(since: board.changeCount) { "fixture-a" }
        precondition(board.string(forType: .string) == "fixture-a")
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.apple.is-sensitive"] {
            precondition(board.types?.contains(.init(marker)) == true)
        }
        replaceWithUserCopy()
        try await Task.sleep(for: .milliseconds(250))
        precondition(board.string(forType: .string) == "user-copy")

        clipboard.copyIfUnchanged(since: board.changeCount) { "fixture-b" }
        clipboard.copyIfUnchanged(since: board.changeCount) { "fixture-c" }
        precondition(board.string(forType: .string) == "fixture-c")
        try await Task.sleep(for: .milliseconds(250))
        precondition(board.string(forType: .string) == nil)

        clipboard.copyIfUnchanged(since: board.changeCount) { "fixture-d" }
        clipboard.clearIfOwned()
        precondition(board.string(forType: .string) == nil)
        replaceWithUserCopy()
        clipboard.clearIfOwned()
        precondition(board.string(forType: .string) == "user-copy")
        print("PASS  Autofill private pasteboard")
    }
}
