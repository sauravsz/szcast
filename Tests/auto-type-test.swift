import Foundation

@main
@MainActor
struct AutoTypeTest {
    static func main() async {
        for value in ["", "line\n", "\r", "a\tb", "\u{1B}", "\u{F700}", "\u{2028}", String(repeating: "x", count: 2049)] {
            precondition(!AutoTypePolicy.accepts(value))
        }
        precondition(AutoTypePolicy.accepts(String(repeating: "a", count: 2048)))
        var sent = ""
        let literal = "Hello café {clipboard}"
        let delivered = await AutoTypePolicy.deliver(literal, valid: { true }, send: { sent += $0; return true }, pause: {})
        precondition(delivered && sent == literal)
        sent = ""
        let changed = await AutoTypePolicy.deliver("abc", valid: { sent.count < 1 }, send: { sent += $0; return true }, pause: {})
        precondition(!changed && sent == "a")
        let blocked = await AutoTypePolicy.deliver("abc", valid: { false }, send: { _ in fatalError() }, pause: {})
        precondition(!blocked)
        let failed = await AutoTypePolicy.deliver("xyz", valid: { true }, send: { _ in false }, pause: {})
        precondition(!failed)
        let task = Task {
            await AutoTypePolicy.deliver("abc", valid: { true }, send: { _ in fatalError() }, pause: {})
        }
        task.cancel()
        let completed = await task.value
        precondition(!completed)
        print("Auto-Type: input limits, literal text, stale focus, delivery failure and cancellation passed")
    }
}
