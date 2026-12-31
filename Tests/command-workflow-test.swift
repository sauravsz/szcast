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
        try legacyDecode()
        try await branches()
        try await failures()
        try await newStepKinds()
        try await handlerEdgeCases()
        try await validation()
        try await cancellation()
        try await cancellationTokenEdgeCases()
        try await historyStore()
        try await historyStoreEdgeCases()
        try await repeatLoops()
        try await forEachLoops()
        try await nestedLoopsAndSafetyCap()
        try await loopValidation()
        try await loopCancellationAndHistory()
        try loopCodableRoundTrip()
        print("Command workflows: \(passed) checks passed")
    }

    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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

    static func legacyDecode() throws {
        let cmdID = UUID()
        let appID = UUID()
        let condID = UUID()
        let otherID = UUID()
        let endID = UUID()
        let workflowID = UUID()
        let shortcutID = UUID()
        let legacyJSON = """
        {
          "id": "\(workflowID.uuidString)",
          "name": "Legacy Flow",
          "command": "",
          "workflow": [
            {"id": "\(UUID().uuidString)", "kind": "text", "value": "hi", "arguments": [],
             "comparison": "equals", "expected": "", "output": "greet", "continueOnError": false},
            {"id": "\(cmdID.uuidString)", "kind": "command", "value": "\(shortcutID.uuidString)",
             "arguments": ["{{greet}}"], "comparison": "equals", "expected": "",
             "output": "res", "continueOnError": false},
            {"id": "\(appID.uuidString)", "kind": "application", "value": "app-1",
             "arguments": [], "comparison": "equals", "expected": "", "output": "", "continueOnError": false},
            {"id": "\(condID.uuidString)", "kind": "condition", "value": "{{res}}",
             "arguments": [], "comparison": "contains", "expected": "ok", "output": "", "continueOnError": false},
            {"id": "\(UUID().uuidString)", "kind": "web", "value": "https://example.com/?q={{res}}",
             "arguments": [], "comparison": "equals", "expected": "", "output": "", "continueOnError": false},
            {"id": "\(otherID.uuidString)", "kind": "otherwise", "value": "",
             "arguments": [], "comparison": "equals", "expected": "", "output": "", "continueOnError": false},
            {"id": "\(UUID().uuidString)", "kind": "delay", "value": "2",
             "arguments": [], "comparison": "equals", "expected": "", "output": "", "continueOnError": false},
            {"id": "\(UUID().uuidString)", "kind": "shortcut", "value": "\(shortcutID.uuidString)",
             "arguments": [], "comparison": "equals", "expected": "", "output": "", "continueOnError": false},
            {"id": "\(endID.uuidString)", "kind": "end", "value": "",
             "arguments": [], "comparison": "equals", "expected": "", "output": "", "continueOnError": false}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(CustomCommand.self, from: Data(legacyJSON.utf8))
        check(decoded.isShortcutWorkflow, "legacy workflow JSON remains valid")
        check(
            decoded.workflow?.map(\.kind)
                == [.text, .command, .application, .condition, .web, .otherwise, .delay, .shortcut, .end],
            "legacy step kinds decode in exact order")
        let encoded = try JSONEncoder().encode(decoded)
        let roundTrip = try JSONDecoder().decode(CustomCommand.self, from: encoded)
        check(roundTrip == decoded, "legacy workflow round-trips without loss")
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

    static func newStepKinds() async throws {
        let quicklinkID = UUID().uuidString
        let steps: [Step] = [
            Step(kind: .text, value: "release notes", output: "topic"),
            Step(kind: .quicklink, value: quicklinkID, arguments: ["{{topic}}"]),
            Step(kind: .snippet, value: "standup.md", arguments: ["{{topic}}"], output: "expanded"),
            Step(kind: .quickAction, value: "fix-grammar", arguments: ["{{expanded}}"], output: "polished"),
            Step(kind: .windowManagement, value: "left-half"),
            Step(kind: .ai, value: "Summarize: {{polished}}", output: "summary"),
            Step(kind: .text, value: "{{summary}}", output: "final")
        ]

        // Default unwired handlers fail with typed HandlerUnavailableError for each new kind.
        let unwiredSamples: [Step] = [
            Step(kind: .quicklink, value: quicklinkID),
            Step(kind: .snippet, value: "standup.md"),
            Step(kind: .quickAction, value: "fix-grammar"),
            Step(kind: .windowManagement, value: "left-half"),
            Step(kind: .ai, value: "Summarize")
        ]
        for sample in unwiredSamples {
            do {
                _ = try await CommandWorkflow.run([sample], progress: { _ in }) { _ in
                    fatalError("unwired new step fell through to perform")
                }
                fatalError("unwired \(sample.kind) silently succeeded")
            } catch let error as CommandWorkflow.HandlerUnavailableError {
                check(error.kind == sample.kind, "unwired \(sample.kind) reports typed unavailable error")
            }
        }

        // Wired handlers receive expanded variables and propagate outputs.
        var log = [String]()
        let handlers = CommandWorkflow.StepHandlers(
            quicklink: { step in
                log.append("quicklink:\(step.value):\(step.arguments.joined(separator: ","))")
                return ""
            },
            snippet: { step in
                log.append("snippet:\(step.value):\(step.arguments.joined(separator: ","))")
                return "Expanded(\(step.arguments.first ?? ""))"
            },
            quickAction: { step in
                log.append("quickAction:\(step.value):\(step.arguments.joined(separator: ","))")
                return "Polished(\(step.arguments.first ?? ""))"
            },
            windowManagement: { step in
                log.append("window:\(step.value)")
                return ""
            },
            ai: { step in
                log.append("ai:\(step.value)")
                return "Summary-OK"
            })
        let failed = try await CommandWorkflow.run(steps, progress: { _ in }, handlers: handlers) { _ in
            fatalError("unexpected perform fallback")
        }
        check(failed == 0, "all five wired step kinds succeed")
        check(
            log == [
                "quicklink:\(quicklinkID):release notes",
                "snippet:standup.md:release notes",
                "quickAction:fix-grammar:Expanded(release notes)",
                "window:left-half",
                "ai:Summarize: Polished(Expanded(release notes))"
            ],
            "new step handlers receive resolved values and pass outputs forward")

        // New step kinds round-trip cleanly through Codable.
        var command = CustomCommand(name: "AllKinds", command: "")
        command.workflow = steps
        check(command.isShortcutWorkflow, "command containing all new step kinds is valid")
        let encoded = try JSONEncoder().encode(command)
        let decoded = try JSONDecoder().decode(CustomCommand.self, from: encoded)
        check(decoded == command, "new step kinds round-trip via JSON")

        // Output rejected on non-producing new kinds.
        let badOutputs = [
            Step(kind: .quicklink, value: quicklinkID, output: "nope"),
            Step(kind: .windowManagement, value: "left-half", output: "nope")
        ]
        for bad in badOutputs {
            do {
                try CommandWorkflow.validate([bad])
                fatalError("non-producing kind accepted output variable")
            } catch is CommandWorkflow.Failure { passed += 1 }
        }
    }

    static func handlerEdgeCases() async throws {
        // Single-pass variable substitution prevents prompt injection via {{last}}.
        var seenPrompt = ""
        let injectionSteps = [
            Step(kind: .snippet, value: "untrusted.md", output: "untrusted"),
            Step(kind: .ai, value: "Summarize: {{untrusted}}", output: "summary")
        ]
        let injectionFailed = try await CommandWorkflow.run(
            injectionSteps,
            progress: { _ in },
            handlers: .init(
                snippet: { _ in "{{secret}}" },
                ai: { step in
                    seenPrompt = step.value
                    return "clean"
                })
        ) { _ in fatalError("unexpected perform fallback") }
        check(injectionFailed == 0, "single-pass AI variable expansion succeeds")
        check(seenPrompt == "Summarize: {{secret}}", "AI prompt never double-expands untrusted variables")

        // continueOnError on new step kinds clears stale output and lets workflow branch on status=error.
        var branchArg = ""
        let fallbackSteps = [
            Step(kind: .text, value: "stale", output: "saved"),
            Step(kind: .quickAction, value: "fix-grammar", output: "saved", continueOnError: true),
            Step(kind: .condition, value: "{{status}}", comparison: .equals, expected: "error"),
            Step(kind: .snippet, value: "fallback.md", arguments: ["{{saved}}"], output: "result"),
            Step(kind: .end)
        ]
        let fallbackFailures = try await CommandWorkflow.run(
            fallbackSteps,
            progress: { _ in },
            handlers: .init(
                snippet: { step in
                    branchArg = step.arguments.first ?? "missing"
                    return "recovered"
                },
                quickAction: { _ in throw CommandWorkflow.Failure("boom") })
        ) { _ in fatalError("unexpected perform fallback") }
        check(fallbackFailures == 1, "continued quickAction error increments failure count")
        check(branchArg == "", "continued quickAction error clears stale saved variable")

        // Oversized outputs from .ai, .snippet, and .quickAction are rejected under continueOnError=false.
        let oversizedPayload = String(repeating: "z", count: CommandWorkflow.maxBytes + 1)
        let oversizedKinds: [(Step, CommandWorkflow.StepHandlers)] = [
            (Step(kind: .ai, value: "hi"), .init(ai: { _ in oversizedPayload })),
            (Step(kind: .snippet, value: "s.md"), .init(snippet: { _ in oversizedPayload })),
            (Step(kind: .quickAction, value: "rewrite"), .init(quickAction: { _ in oversizedPayload }))
        ]
        for (step, handlers) in oversizedKinds {
            do {
                _ = try await CommandWorkflow.run([step], progress: { _ in }, handlers: handlers) { _ in "" }
                fatalError("oversized output accepted for \(step.kind)")
            } catch is CommandWorkflow.Failure {
                passed += 1
            }
        }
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
            [Step(kind: .quicklink, value: "not-a-uuid")],
            [Step(kind: .snippet, value: "   ")],
            [Step(kind: .quickAction, value: "")],
            [Step(kind: .windowManagement, value: "\t")],
            [Step(kind: .ai, value: "  ")],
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
        let tempDir = try makeTempDir("szcast-wf-cancel")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let history = WorkflowRunHistoryStore(fileURL: tempDir.appendingPathComponent("history.json"))

        let action = Step(kind: .shortcut, value: UUID().uuidString, continueOnError: true)
        do {
            _ = try await CommandWorkflow.run(
                [action], progress: { _ in }, workflowName: "CancelCheck", historyStore: history
            ) { _ in throw CancellationError() }
            fatalError("cancellation incorrectly continued")
        } catch is CancellationError { passed += 1 }
        check(history.entries.first?.outcome == .cancelled, "task cancel records cancelled outcome")
        check(history.entries.first?.steps.first?.status == .cancelled, "cancelled step status recorded")

        // Explicit WorkflowCancellationToken cancels between steps even with continueOnError.
        let token = WorkflowCancellationToken()
        var ranSecond = false
        do {
            _ = try await CommandWorkflow.run(
                [action, Step(kind: .text, value: "after")],
                progress: { _ in },
                cancellation: token,
                workflowName: "TokenStop",
                historyStore: history
            ) { _ in
                token.cancel()
                return "secret-output-never-stored"
            }
            fatalError("token cancellation ignored")
        } catch is CancellationError { passed += 1 }
        ranSecond = history.entries.first?.steps.count == 2
        check(!ranSecond, "second step did not execute after Stop token")
        check(history.entries.first?.outcome == .cancelled, "token Stop records cancelled outcome")

        // Explicit WorkflowCancellationToken interrupts a long delay promptly.
        let delayToken = WorkflowCancellationToken()
        let (events, signal) = AsyncStream<Void>.makeStream()
        let delayStart = Date()
        let delayTask = Task {
            try await CommandWorkflow.run(
                [Step(kind: .delay, value: "60"), action],
                progress: { _ in signal.yield(()) },
                cancellation: delayToken,
                workflowName: "DelayStop",
                historyStore: history
            ) { _ in fatalError("ran after token cancel") }
        }
        for await _ in events { break }
        delayToken.cancel()
        do {
            _ = try await delayTask.value
            fatalError("delay ignored token cancellation")
        } catch is CancellationError { passed += 1 }
        check(Date().timeIntervalSince(delayStart) < 5, "delay stops promptly on cancellation token")
        check(history.entries.first?.outcome == .cancelled, "delay Stop records cancelled outcome")

        // Existing Task.cancel() path still cancels delay promptly.
        let (taskEvents, taskSignal) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await CommandWorkflow.run([Step(kind: .delay, value: "60"), action], progress: { _ in
                taskSignal.yield(())
            }) { _ in fatalError("ran after cancel") }
        }
        for await _ in taskEvents { break }
        task.cancel()
        do {
            _ = try await task.value
            fatalError("delay ignored cancel")
        } catch is CancellationError { passed += 1 }
    }

    static func cancellationTokenEdgeCases() async throws {
        // Pre-cancelled token prevents step 1 from executing and records cancellation.
        let tempDir = try makeTempDir("szcast-wf-pre-cancel")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let history = WorkflowRunHistoryStore(fileURL: tempDir.appendingPathComponent("history.json"))
        let preCancelled = WorkflowCancellationToken()
        preCancelled.cancel()
        var ran = false
        do {
            _ = try await CommandWorkflow.run(
                [Step(kind: .text, value: "never")],
                progress: { _ in ran = true },
                cancellation: preCancelled,
                workflowName: "PreCancelled",
                historyStore: history
            ) { _ in fatalError("pre-cancelled step ran") }
            fatalError("pre-cancelled token did not throw")
        } catch is CancellationError { passed += 1 }
        check(!ran, "pre-cancelled token prevents step 1 progress")
        check(history.entries.first?.outcome == .cancelled, "pre-cancelled run logs cancelled outcome")

        // onCancel fires exactly once across repeated cancel() calls, and removeHandler suppresses callbacks.
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.withLock { value += 1 } }
            var current: Int { lock.withLock { value } }
        }
        let token = WorkflowCancellationToken()
        let fired = Counter()
        let suppressed = Counter()
        _ = token.onCancel { fired.inc() }
        let removableID = token.onCancel { suppressed.inc() }
        token.removeHandler(removableID)
        token.cancel()
        token.cancel()
        check(fired.current == 1, "onCancel fires once across repeated cancel calls")
        check(suppressed.current == 0, "removed onCancel handler is not invoked")
        let lateFired = Counter()
        _ = token.onCancel { lateFired.inc() }
        check(lateFired.current == 1, "onCancel on already-cancelled token fires immediately")
    }

    static func historyStore() async throws {
        let tempDir = try makeTempDir("szcast-wf-history")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let file = tempDir.appendingPathComponent("nested/history.json")
        let store = WorkflowRunHistoryStore(fileURL: file, maxEntries: 3)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        for idx in 1...5 {
            let entry = WorkflowRunRecord(
                workflowID: UUID(),
                workflowName: "Run \(idx)\nline",
                startedAt: base.addingTimeInterval(Double(idx)),
                finishedAt: base.addingTimeInterval(Double(idx) + 0.25),
                outcome: idx == 4 ? .failed : .succeeded,
                failureCount: idx == 4 ? 1 : 0,
                summary: idx == 4 ? "Bearer abcdefghijklmnop token=topsecret sk-1234567890abcdef" : nil,
                steps: [
                    WorkflowStepRecord(
                        index: 1,
                        kind: .ai,
                        status: idx == 4 ? .failed : .succeeded,
                        durationMilliseconds: 250,
                        message: idx == 4
                            ? "password=hunter2 api_key: supersecret\0\n" + String(repeating: "a", count: 240)
                            : nil)
                ])
            try store.record(entry)
        }

        // Round-trip + maxEntries bound + newest-first order.
        let reloaded = WorkflowRunHistoryStore(fileURL: file, maxEntries: 3)
        check(reloaded.entries.count == 3, "history store caps entries at maxEntries")
        check(reloaded.entries.map(\.workflowName) == ["Run 5 line", "Run 4 line", "Run 3 line"],
              "history keeps newest entries and strips newlines")

        // Redaction + truncation.
        let failedEntry = reloaded.entries[1]
        check(failedEntry.summary?.contains("abcdefghijklmnop") == false, "Bearer token redacted")
        check(failedEntry.summary?.contains("topsecret") == false, "token= value redacted")
        check(failedEntry.summary?.contains("sk-1234567890abcdef") == false, "sk- key redacted")
        let failedMessage = failedEntry.steps.first?.message ?? ""
        check(!failedMessage.contains("hunter2") && !failedMessage.contains("supersecret"),
              "password and api_key redacted")
        check(!failedMessage.contains("\0") && !failedMessage.contains("\n"), "control chars stripped")
        check(failedMessage.count <= WorkflowRunHistoryStore.maxMessageLength, "long message truncated")

        // POSIX 0600 file permissions and 0700 directory permissions.
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)
        check((fileAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "history JSON is 0600")
        check((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700, "history directory is 0700")

        // Default maxEntries is 50.
        let cappedFile = tempDir.appendingPathComponent("cap50.json")
        let defaultStore = WorkflowRunHistoryStore(fileURL: cappedFile)
        for idx in 1...55 {
            try defaultStore.record(
                WorkflowRunRecord(
                    workflowName: "W\(idx)", startedAt: base, finishedAt: base,
                    outcome: .succeeded, failureCount: 0, steps: []))
        }
        check(defaultStore.entries.count == 50, "default history cap is 50")

        // Corrupt JSON is quarantined cleanly on startup without throwing.
        let corruptFile = tempDir.appendingPathComponent("corrupt.json")
        try Data("{not valid json".utf8).write(to: corruptFile)
        let quarantined = WorkflowRunHistoryStore(fileURL: corruptFile)
        check(quarantined.entries.isEmpty, "corrupt history starts empty")
        check(!FileManager.default.fileExists(atPath: corruptFile.path), "corrupt file moved aside")
        check(
            quarantined.lastQuarantinedURL.map { FileManager.default.fileExists(atPath: $0.path) } == true,
            "quarantined corrupt file preserved")
        try quarantined.record(
            WorkflowRunRecord(
                workflowName: "Fresh", startedAt: base, finishedAt: base,
                outcome: .succeeded, failureCount: 0, steps: []))
        check(quarantined.entries.count == 1, "history store recovers cleanly after quarantine")

        // Unsupported schema version is also quarantined without throwing.
        let wrongVersionFile = tempDir.appendingPathComponent("version.json")
        try Data(#"{"version":99,"entries":[]}"#.utf8).write(to: wrongVersionFile)
        let badVersion = WorkflowRunHistoryStore(fileURL: wrongVersionFile)
        check(badVersion.entries.isEmpty && badVersion.lastQuarantinedURL != nil,
              "unsupported schema version quarantined")

        // Raw step outputs are never persisted when running via CommandWorkflow.run.
        let runFile = tempDir.appendingPathComponent("run.json")
        let runStore = WorkflowRunHistoryStore(fileURL: runFile)
        let secret = "SUPER_SECRET_STEP_OUTPUT_12345"
        let runSteps = [
            Step(kind: .text, value: secret, output: "tok"),
            Step(kind: .ai, value: "echo {{tok}}")
        ]
        _ = try await CommandWorkflow.run(
            runSteps,
            progress: { _ in },
            handlers: .init(ai: { _ in secret }),
            workflowName: "RedactedRun",
            historyStore: runStore
        ) { _ in secret }
        let rawHistory = try String(contentsOf: runFile, encoding: .utf8)
        check(!rawHistory.contains(secret), "raw step outputs are never written to history JSON")
        check(runStore.entries.first?.outcome == .succeeded, "run outcome persisted as succeeded")
        check(runStore.entries.first?.steps.map(\.kind) == [.text, .ai], "step kinds persisted")
    }

    static func historyStoreEdgeCases() async throws {
        let tempDir = try makeTempDir("szcast-wf-history-edge")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        // Symlink history file is quarantined without overwriting target.
        let outsideTarget = tempDir.appendingPathComponent("outside.json")
        try Data("KEEP_ME".utf8).write(to: outsideTarget)
        let linkFile = tempDir.appendingPathComponent("link-history.json")
        try FileManager.default.createSymbolicLink(at: linkFile, withDestinationURL: outsideTarget)
        let linkStore = WorkflowRunHistoryStore(fileURL: linkFile)
        check(linkStore.entries.isEmpty, "symlink history file yields empty store")
        check(linkStore.lastQuarantinedURL != nil, "symlink history file quarantined")
        check(try String(contentsOf: outsideTarget, encoding: .utf8) == "KEEP_ME",
              "symlink target untouched")

        // Oversized history file (> maxFileBytes) is quarantined cleanly.
        let bigFile = tempDir.appendingPathComponent("big-history.json")
        try Data(repeating: 0x41, count: WorkflowRunHistoryStore.maxFileBytes + 1).write(to: bigFile)
        let bigStore = WorkflowRunHistoryStore(fileURL: bigFile)
        check(bigStore.entries.isEmpty && bigStore.lastQuarantinedURL != nil,
              "oversized history file quarantined")

        // Additional secret patterns (ghp_, xoxb-) and name truncation/control stripping.
        let longName = "Flow\t" + String(repeating: "N", count: WorkflowRunHistoryStore.maxNameLength + 20)
        let redactionFile = tempDir.appendingPathComponent("redaction.json")
        let redactionStore = WorkflowRunHistoryStore(fileURL: redactionFile)
        try redactionStore.record(
            WorkflowRunRecord(
                workflowName: longName,
                startedAt: base,
                finishedAt: base,
                outcome: .failed,
                failureCount: 1,
                summary: "ghp_1234567890abcdefghij xoxb-1234567890abcdef",
                steps: []))
        let stored = try WorkflowRunHistoryStore(fileURL: redactionFile).entries[0]
        check(stored.workflowName.count == WorkflowRunHistoryStore.maxNameLength,
              "workflowName truncated to maxNameLength")
        check(!stored.workflowName.contains("\t"), "control tab stripped from workflowName")
        check(stored.summary?.contains("ghp_") == false && stored.summary?.contains("xoxb-") == false,
              "ghp_ and xoxb- tokens redacted")

        // clear() persists empty list across reload.
        try redactionStore.clear()
        check(redactionStore.entries.isEmpty, "clear empties in-memory entries")
        let afterClear = WorkflowRunHistoryStore(fileURL: redactionFile)
        check(afterClear.entries.isEmpty, "clear persists empty entries to disk")
    }

    static func repeatLoops() async throws {
        // Fixed repeat count with {{index}} substitution.
        var seen = [String]()
        let fixedSteps: [Step] = [
            Step(kind: .repeatLoop, value: "3"),
            Step(kind: .ai, value: "pass-{{index}}"),
            Step(kind: .endRepeat)
        ]
        let fixedFailures = try await CommandWorkflow.run(
            fixedSteps,
            progress: { _ in },
            handlers: .init(ai: { step in
                seen.append(step.value)
                return step.value
            })
        ) { _ in "" }
        check(fixedFailures == 0 && seen == ["pass-1", "pass-2", "pass-3"], "repeat fixed count binds 1-based index")

        // Variable count with whitespace, custom index variable, snapshot semantics, and outer restoration.
        seen = []
        var afterCheck = ""
        let varSteps: [Step] = [
            Step(kind: .text, value: "outer", output: "pass"),
            Step(kind: .text, value: " 3\n", output: "count"),
            Step(kind: .repeatLoop, value: "{{count}}", output: "pass"),
            Step(kind: .text, value: "1", output: "count"),
            Step(kind: .ai, value: "{{pass}}:{{index}}"),
            Step(kind: .endRepeat),
            Step(kind: .ai, value: "after:{{pass}}")
        ]
        _ = try await CommandWorkflow.run(
            varSteps,
            progress: { _ in },
            handlers: .init(ai: { step in
                if step.value.hasPrefix("after:") {
                    afterCheck = step.value
                } else {
                    seen.append(step.value)
                }
                return "ok"
            })
        ) { _ in "" }
        check(seen == ["1:1", "2:2", "3:3"], "repeat variable count snapshots bound and binds custom index var")
        check(afterCheck == "after:outer", "repeat restores outer variable after exit")

        // Outer {{index}} is unset after loop finishes when it was not bound before.
        do {
            _ = try await CommandWorkflow.run(
                [
                    Step(kind: .repeatLoop, value: "1"),
                    Step(kind: .text, value: "{{index}}"),
                    Step(kind: .endRepeat),
                    Step(kind: .text, value: "{{index}}")
                ],
                progress: { _ in }
            ) { _ in "" }
            fatalError("index leaked outside repeat loop")
        } catch is CommandWorkflow.Failure { passed += 1 }

        // Dynamic repeat counts <= 0, > 50, or non-integer fail at runtime.
        for badCount in ["0", "-2", "51", "nope", "3.5"] {
            do {
                _ = try await CommandWorkflow.run(
                    [
                        Step(kind: .text, value: badCount, output: "n"),
                        Step(kind: .repeatLoop, value: "{{n}}"),
                        Step(kind: .text, value: "x"),
                        Step(kind: .endRepeat)
                    ],
                    progress: { _ in }
                ) { _ in "" }
                fatalError("accepted bad dynamic repeat count \(badCount)")
            } catch is CommandWorkflow.Failure { passed += 1 }
        }
    }

    static func forEachLoops() async throws {
        // Newline splitting trims whitespace, handles CRLF, and skips empty lines.
        var newlineSeen = [String]()
        let newlineSteps: [Step] = [
            Step(kind: .text, value: "  alpha \r\n\n beta\r\n   \ngamma  ", output: "raw"),
            Step(kind: .forEach, value: "{{raw}}", output: "item", delimiter: .newline),
            Step(kind: .ai, value: "{{index}}:{{item}}"),
            Step(kind: .endForEach)
        ]
        _ = try await CommandWorkflow.run(
            newlineSteps,
            progress: { _ in },
            handlers: .init(ai: { step in
                newlineSeen.append(step.value)
                return "overwritten"
            })
        ) { _ in "" }
        check(newlineSeen == ["1:alpha", "2:beta", "3:gamma"], "forEach splits newlines, trims, and skips blanks")

        // Comma splitting with custom item variable, snapshot of {{last}}, and outer restoration.
        var commaSeen = [String]()
        var restored = ""
        let commaSteps: [Step] = [
            Step(kind: .text, value: "keep", output: "target"),
            Step(kind: .text, value: " one , , two , three, "),
            Step(kind: .forEach, value: "{{last}}", output: "target", delimiter: .comma),
            Step(kind: .ai, value: "{{index}}={{target}}"),
            Step(kind: .endForEach),
            Step(kind: .ai, value: "post={{target}}")
        ]
        _ = try await CommandWorkflow.run(
            commaSteps,
            progress: { _ in },
            handlers: .init(ai: { step in
                if step.value.hasPrefix("post=") {
                    restored = step.value
                } else {
                    commaSeen.append(step.value)
                }
                return "changed"
            })
        ) { _ in "" }
        check(commaSeen == ["1=one", "2=two", "3=three"], "forEach splits commas and snapshots {{last}}")
        check(restored == "post=keep", "forEach restores outer custom variable")

        // Empty list after trimming skips body cleanly and logs skipped status.
        let tempDir = try makeTempDir("szcast-wf-foreach-empty")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let history = WorkflowRunHistoryStore(fileURL: tempDir.appendingPathComponent("history.json"))
        var ranBody = false
        let emptySteps: [Step] = [
            Step(kind: .forEach, value: " , \n , ", output: "item", delimiter: .comma),
            Step(kind: .ai, value: "{{item}}"),
            Step(kind: .endForEach)
        ]
        _ = try await CommandWorkflow.run(
            emptySteps,
            progress: { _ in },
            handlers: .init(ai: { _ in
                ranBody = true
                return ""
            }),
            workflowName: "EmptyForEach",
            historyStore: history
        ) { _ in "" }
        check(!ranBody, "forEach skips body when item list is empty")
        check(history.entries.first?.steps.first?.status == .skipped, "empty forEach logs skipped status")

        // Exact 50 items succeeds.
        let fifty = (1...50).map { "i\($0)" }.joined(separator: ",")
        var count50 = 0
        _ = try await CommandWorkflow.run(
            [
                Step(kind: .forEach, value: fifty, output: "item", delimiter: .comma),
                Step(kind: .ai, value: "{{item}}"),
                Step(kind: .endForEach)
            ],
            progress: { _ in },
            handlers: .init(ai: { _ in
                count50 += 1
                return ""
            })
        ) { _ in "" }
        check(count50 == 50, "forEach permits exactly 50 items")

        // >50 items rejected for both newline and comma delimiters.
        for (delimiter, sep) in [(WorkflowStep.Delimiter.newline, "\n"), (.comma, ",")] {
            let fiftyOne = (1...51).map { "i\($0)" }.joined(separator: sep)
            do {
                _ = try await CommandWorkflow.run(
                    [
                        Step(kind: .forEach, value: fiftyOne, output: "item", delimiter: delimiter),
                        Step(kind: .text, value: "{{item}}"),
                        Step(kind: .endForEach)
                    ],
                    progress: { _ in }
                ) { _ in "" }
                fatalError("forEach accepted 51 items for \(delimiter)")
            } catch is CommandWorkflow.Failure { passed += 1 }
        }
    }

    static func nestedLoopsAndSafetyCap() async throws {
        // Nested For Each sharing the same variable name restores outer {{item}} and {{index}}.
        var trace = [String]()
        let sameVarNested: [Step] = [
            Step(kind: .forEach, value: "A,B", output: "item", delimiter: .comma),
            Step(kind: .forEach, value: "x,y", output: "item", delimiter: .comma),
            Step(kind: .ai, value: "inner:{{item}}:{{index}}"),
            Step(kind: .endForEach),
            Step(kind: .ai, value: "outer:{{item}}:{{index}}"),
            Step(kind: .endForEach)
        ]
        _ = try await CommandWorkflow.run(
            sameVarNested,
            progress: { _ in },
            handlers: .init(ai: { step in
                trace.append(step.value)
                return ""
            })
        ) { _ in "" }
        check(
            trace == [
                "inner:x:1", "inner:y:2", "outer:A:1",
                "inner:x:1", "inner:y:2", "outer:B:2"
            ],
            "nested forEach preserves outer item and index")

        // If/Otherwise inside loop and loop inside If/Otherwise (inactive loop skipped safely).
        var branchTrace = [String]()
        let comboSteps: [Step] = [
            Step(kind: .condition, value: "yes", comparison: .equals, expected: "yes"),
            Step(kind: .repeatLoop, value: "3"),
            Step(kind: .condition, value: "{{index}}", comparison: .equals, expected: "2"),
            Step(kind: .ai, value: "hit-{{index}}"),
            Step(kind: .otherwise),
            Step(kind: .ai, value: "miss-{{index}}"),
            Step(kind: .end),
            Step(kind: .endRepeat),
            Step(kind: .otherwise),
            Step(kind: .forEach, value: "{{missing}}", output: "item"),
            Step(kind: .ai, value: "never"),
            Step(kind: .endForEach),
            Step(kind: .end)
        ]
        _ = try await CommandWorkflow.run(
            comboSteps,
            progress: { _ in },
            handlers: .init(ai: { step in
                branchTrace.append(step.value)
                return ""
            })
        ) { _ in "" }
        check(branchTrace == ["miss-1", "hit-2", "miss-3"], "If inside Repeat and inactive ForEach skipped")

        // Nested 50 x 50 Repeat hits maxExecutedSteps (500) cleanly.
        let tempDir = try makeTempDir("szcast-wf-cap")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let history = WorkflowRunHistoryStore(fileURL: tempDir.appendingPathComponent("history.json"))
        var executed = 0
        let runaway: [Step] = [
            Step(kind: .repeatLoop, value: "50"),
            Step(kind: .repeatLoop, value: "50"),
            Step(kind: .ai, value: "tick"),
            Step(kind: .endRepeat),
            Step(kind: .endRepeat)
        ]
        do {
            _ = try await CommandWorkflow.run(
                runaway,
                progress: { _ in },
                handlers: .init(ai: { _ in
                    executed += 1
                    return ""
                }),
                workflowName: "Runaway",
                historyStore: history
            ) { _ in "" }
            fatalError("50x50 loop bypassed maxExecutedSteps")
        } catch is CommandWorkflow.Failure { passed += 1 }
        check(executed > 0 && executed < 500, "maxExecutedSteps halts nested 50x50 loop well before 2500")
        check(history.entries.first?.outcome == .failed, "runaway loop records failed outcome")

        // Even empty nested 50 x 50 loops hit maxExecutedSteps instead of spinning.
        do {
            _ = try await CommandWorkflow.run(
                [
                    Step(kind: .repeatLoop, value: "50"),
                    Step(kind: .repeatLoop, value: "50"),
                    Step(kind: .endRepeat),
                    Step(kind: .endRepeat),
                    Step(kind: .text, value: "after")
                ],
                progress: { _ in }
            ) { _ in "" }
            fatalError("empty 50x50 loop bypassed maxExecutedSteps")
        } catch is CommandWorkflow.Failure { passed += 1 }
    }

    static func loopValidation() async throws {
        let action = Step(kind: .text, value: "ok")
        let invalidWorkflows: [[Step]] = [
            [Step(kind: .repeatLoop, value: "2"), action],
            [Step(kind: .endRepeat), action],
            [Step(kind: .forEach, value: "a,b", output: "item"), action],
            [Step(kind: .endForEach), action],
            [Step(kind: .condition), Step(kind: .repeatLoop, value: "2"), action,
             Step(kind: .end), Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "2"), Step(kind: .condition), action,
             Step(kind: .endRepeat), Step(kind: .end)],
            [Step(kind: .forEach, value: "a", output: "item"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "2"), action, Step(kind: .otherwise),
             Step(kind: .end), Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "2"), Step(kind: .endRepeat)],
            [Step(kind: .forEach, value: "a", output: "item"), Step(kind: .endForEach)],
            [Step(kind: .repeatLoop, value: "0"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "-1"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "51"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "abc"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "3.5"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: ""), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "2", output: "index"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "2", output: "last"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "2", output: "status"), action, Step(kind: .endRepeat)],
            [Step(kind: .repeatLoop, value: "2", output: "1bad"), action, Step(kind: .endRepeat)],
            [Step(kind: .forEach, value: "a,b", output: ""), action, Step(kind: .endForEach)],
            [Step(kind: .forEach, value: "a,b", output: "   "), action, Step(kind: .endForEach)],
            [Step(kind: .forEach, value: "a,b", output: "last"), action, Step(kind: .endForEach)],
            [Step(kind: .forEach, value: "a,b", output: "status"), action, Step(kind: .endForEach)],
            [Step(kind: .forEach, value: "a,b", output: "index"), action, Step(kind: .endForEach)],
            [Step(kind: .forEach, value: "a,b", output: "1item"), action, Step(kind: .endForEach)]
        ]
        for steps in invalidWorkflows {
            do {
                try CommandWorkflow.validate(steps)
                fatalError("accepted invalid loop workflow: \(steps.map(\.kind))")
            } catch is CommandWorkflow.Failure { passed += 1 }
        }
    }

    static func loopCancellationAndHistory() async throws {
        let tempDir = try makeTempDir("szcast-wf-loop-history")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let historyFile = tempDir.appendingPathComponent("history.json")
        let history = WorkflowRunHistoryStore(fileURL: historyFile)

        // Mid-loop Stop cancels before next iteration even with continueOnError = true.
        let token = WorkflowCancellationToken()
        var ranIterations = 0
        var ranAfter = false
        let cancelSteps: [Step] = [
            Step(kind: .repeatLoop, value: "10"),
            Step(kind: .ai, value: "{{index}}", continueOnError: true),
            Step(kind: .endRepeat),
            Step(kind: .ai, value: "after")
        ]
        do {
            _ = try await CommandWorkflow.run(
                cancelSteps,
                progress: { _ in },
                handlers: .init(ai: { step in
                    if step.value == "after" {
                        ranAfter = true
                    } else {
                        ranIterations += 1
                        if ranIterations == 2 { token.cancel() }
                    }
                    return ""
                }),
                cancellation: token,
                workflowName: "LoopCancel",
                historyStore: history
            ) { _ in "" }
            fatalError("loop ignored cancellation token")
        } catch is CancellationError { passed += 1 }
        check(ranIterations == 2 && !ranAfter, "loop stops immediately on cancellation token")
        check(history.entries.first?.outcome == .cancelled, "cancelled loop logs cancelled outcome")
        check(history.entries.first?.steps.first?.status == .cancelled, "outer loop record marked cancelled")

        // 50-iteration loop produces 1 summary record (no flooding) and never leaks secret item values.
        let secret1 = "sk-1234567890abcdef1234"
        let secret2 = "password=supersecretval"
        let secretSteps: [Step] = [
            Step(kind: .forEach, value: "\(secret1),\(secret2)", output: "item", delimiter: .comma),
            Step(kind: .ai, value: "use {{item}}"),
            Step(kind: .endForEach)
        ]
        _ = try await CommandWorkflow.run(
            secretSteps,
            progress: { _ in },
            handlers: .init(ai: { _ in "ok" }),
            workflowName: "SecretLoop",
            historyStore: history
        ) { _ in "" }
        let rawHistory = try String(contentsOf: historyFile, encoding: .utf8)
        check(!rawHistory.contains(secret1) && !rawHistory.contains(secret2),
              "loop history never leaks item values")
        check(history.entries.first?.steps.count == 1, "forEach emits single summary record")
        check(history.entries.first?.steps.first?.message == "2 items", "forEach summary reports item count only")

        // Repeat 50 with continueOnError counts failures without flooding history.
        let repeatErrSteps: [Step] = [
            Step(kind: .repeatLoop, value: "50"),
            Step(kind: .ai, value: "{{index}}", continueOnError: true),
            Step(kind: .endRepeat)
        ]
        let failCount = try await CommandWorkflow.run(
            repeatErrSteps,
            progress: { _ in },
            handlers: .init(ai: { step in
                if step.value == "5" || step.value == "12" { throw CommandWorkflow.Failure("boom") }
                return "ok"
            }),
            workflowName: "RepeatErrors",
            historyStore: history
        ) { _ in "" }
        check(failCount == 2, "continued errors inside repeat accumulate accurately")
        check(history.entries.first?.steps.count == 1, "50-iteration repeat emits single summary record")
        check(history.entries.first?.steps.first?.status == .failed, "repeat summary marks failed when errors occur")
        check(history.entries.first?.steps.first?.message == "50 iterations, 2 errors",
              "repeat summary reports iteration and error counts")
    }

    static func loopCodableRoundTrip() throws {
        // Legacy step JSON without delimiter decodes with default .newline.
        let legacyStepJSON = """
        {"id":"\(UUID().uuidString)","kind":"text","value":"hi","arguments":[],
         "comparison":"equals","expected":"","output":"","continueOnError":false}
        """
        let legacyStep = try JSONDecoder().decode(Step.self, from: Data(legacyStepJSON.utf8))
        check(legacyStep.delimiter == .newline, "legacy step JSON defaults delimiter to newline")

        // Full loop workflow round-trips cleanly.
        var command = CustomCommand(name: "Loops", command: "")
        command.workflow = [
            Step(kind: .repeatLoop, value: "2", output: "outer"),
            Step(kind: .forEach, value: "a, b", output: "elem", delimiter: .comma),
            Step(kind: .text, value: "{{outer}}-{{elem}}-{{index}}"),
            Step(kind: .endForEach),
            Step(kind: .endRepeat)
        ]
        check(command.isShortcutWorkflow, "loop workflow is valid shortcut workflow")
        let encoded = try JSONEncoder().encode(command)
        let decoded = try JSONDecoder().decode(CustomCommand.self, from: encoded)
        check(decoded == command, "loop workflow round-trips via Codable")
        check(decoded.workflow?[1].delimiter == .comma, "forEach comma delimiter preserved")
    }
}
