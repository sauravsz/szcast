import Foundation

@main
@MainActor
struct CommandWorkflowTest {
    typealias Step = WorkflowStep
    private static var passed = 0

    static func check(_ condition: Bool, _ name: String) {
        precondition(condition, name)
        passed += 1
    }

    static func main() async throws {
        try storage()
        try await branches()
        try await failures()
        try await validation()
        try await cancellation()
        print("Command workflows: \(passed) checks passed")
    }

    static func storage() throws {
        let suite = "szcast-workflow-test-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("No isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CustomCommandStore(defaults: defaults)
        var workflow = CustomCommand(name: "Morning", command: "")
        workflow.workflow = [Step(kind: .text, value: "hello", output: "greeting")]
        check(workflow.isShortcutWorkflow, "Valid workflow is discoverable")
        var invalid = workflow
        invalid.isEnabled = false
        check(!invalid.isShortcutWorkflow, "Disabled workflow hidden")
        invalid = workflow
        invalid.workflow = []
        check(!invalid.isShortcutWorkflow, "Malformed workflow hidden")
        check(!CustomCommand(name: "Local", command: "true").isShortcutWorkflow, "No direct shell commands")
        try store.add(workflow)
        let copy = CustomCommandStore(defaults: defaults)
        check(copy.command(entryID: workflow.entryID) == workflow, "round trip preserves stable launcher ID")
        check(CustomCommand.id(fromEntryID: workflow.entryID) == workflow.id, "hotkey ID")
        let legacy = Data("{\"id\":\"\(UUID())\",\"name\":\"Old\",\"command\":\"true\"}".utf8)
        let old = try JSONDecoder().decode(CustomCommand.self, from: legacy)
        check(old.workflow == nil && old.hasValidBody, "legacy command remains a script")
        try copy.add(old)
        invalid = workflow
        invalid.command = "true"
        check(!invalid.hasValidBody, "mixed script and workflow rejected")
        invalid.workflow = []
        check(!invalid.hasValidBody, "empty workflows rejected")
        copy.setEnabled(false, id: workflow.id)
        check(copy.command(id: workflow.id)?.isEnabled == false, "disable")
        copy.setShowsInRootSearch(false, id: workflow.id)
        check(copy.command(id: workflow.id)?.showsInRootSearch == false, "visibility")
        check(copy.command(id: old.id) == old, "other commands unchanged")
    }

    static func branches() async throws {
        let id = UUID().uuidString
        let steps = [
            Step(kind: .command, value: id, output: "first"),
            Step(kind: .condition, value: "{{first}}", comparison: .contains, expected: "&"),
            Step(kind: .condition, value: "{{last}}", comparison: .empty),
            Step(kind: .application, value: "skip"), Step(kind: .otherwise),
            Step(kind: .web, value: "https://example.org/?q={{first}}"), Step(kind: .end),
            Step(kind: .otherwise), Step(kind: .condition, value: "{{missing}}"),
            Step(kind: .application, value: "skip"), Step(kind: .end), Step(kind: .end),
            Step(kind: .text, value: "done"),
            Step(kind: .command, value: id, arguments: ["{{first}}", "{{last}}", "{{status}}"])
        ]
        var actions = [Step]()
        var positions = [Int]()
        let value = "A&B / {{unknown}}"
        let failed = try await CommandWorkflow.run(steps, progress: { positions.append($0) }) { action in
            actions.append(action)
            return value
        }
        check(failed == 0, "no failures")
        check(actions.map(\.kind) == [.command, .web, .command], "only active branches run")
        check(positions == [1, 2, 3, 6, 13, 14], "progress skips inactive branches")
        check(actions[1].value == "https://example.org/?q=A%26B%20%2F%20%7B%7Bunknown%7D%7D", "URL encoding")
        check(actions[2].arguments == [value, "done", "ok"], "single-pass arguments, named and previous output")
    }

    static func failures() async throws {
        let id = UUID().uuidString
        var action = Step(kind: .command, value: id, output: "saved")
        do {
            _ = try await CommandWorkflow.run([action, Step(kind: .text)], progress: { _ in }) { _ in
                throw CommandWorkflow.Failure("expected")
            }
            fatalError("should stop")
        } catch is CommandWorkflow.Failure { passed += 1 }
        action.continueOnError = true
        var seen = [String]()
        let steps = [Step(kind: .text, value: "old", output: "saved"), action,
                     Step(kind: .condition, value: "{{status}}", expected: "error"),
                     Step(kind: .command, value: id, arguments: ["{{last}}", "{{saved}}"]), Step(kind: .end)]
        let count = try await CommandWorkflow.run(steps, progress: { _ in }) { step in
            if step.id == action.id { throw CommandWorkflow.Failure("expected") }
            seen = step.arguments
            return ""
        }
        check(count == 1 && seen == ["", ""], "continued errors clear stale output and allow branching")
        let oversized = try await CommandWorkflow.run([action], progress: { _ in }) { _ in
            String(repeating: "x", count: CommandWorkflow.maxBytes + 1)
        }
        check(oversized == 1, "bounded output")
    }

    static func validation() async throws {
        let first = Step(kind: .application, value: "valid")
        let invalid = [
            [Step(kind: .end)], [Step(kind: .otherwise)], [Step(kind: .condition)],
            [Step(kind: .condition), Step(kind: .otherwise), Step(kind: .otherwise), Step(kind: .end)],
            [Step(kind: .delay, value: "-1")], [Step(kind: .delay, value: "3601")],
            [Step(kind: .web, value: "file:///example")], [Step(kind: .web, value: "https://{{last}}/x")],
            [Step(kind: .text, value: "{{open")], [Step(kind: .text, output: "status")],
            [Step(kind: .text, output: "last")], [Step(kind: .shortcut, value: "bad")],
            [first], (1...64).map { _ in Step(kind: .text) }
        ]
        for suffix in invalid {
            do {
                _ = try await CommandWorkflow.run([first] + suffix, progress: { _ in }) { _ in
                    fatalError("invalid workflow caused a side effect")
                }
                fatalError("accepted invalid workflow")
            } catch is CommandWorkflow.Failure { passed += 1 }
        }
    }

    static func cancellation() async throws {
        let action = Step(kind: .shortcut, value: UUID().uuidString, continueOnError: true)
        do {
            _ = try await CommandWorkflow.run([action], progress: { _ in }) { _ in throw CancellationError() }
            fatalError("cancellation incorrectly continued")
        } catch is CancellationError { passed += 1 }
        let (events, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await CommandWorkflow.run([Step(kind: .delay, value: "60"), action], progress: { _ in
                signal.yield(())
            }) { _ in fatalError("ran after cancel") }
        }
        for await _ in events { break }
        task.cancel()
        do {
            _ = try await task.value
            fatalError("delay ignored cancellation")
        } catch is CancellationError { passed += 1 }
    }
}
