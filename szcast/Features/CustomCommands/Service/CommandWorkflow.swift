import Foundation
import os

extension CustomCommand {
    var isShortcutWorkflow: Bool {
        guard isEnabled, hasValidBody, let workflow else { return false }
        return (try? CommandWorkflow.validate(workflow)) != nil
    }
}

final class WorkflowCancellationToken: Sendable {
    private struct State {
        var isCancelled = false
        var handlers: [UUID: @Sendable () -> Void] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    init() {}

    var isCancelled: Bool {
        lock.withLock { $0.isCancelled }
    }

    func cancel() {
        let callbacks = lock.withLock { state -> [@Sendable () -> Void] in
            guard !state.isCancelled else { return [] }
            state.isCancelled = true
            let pending = Array(state.handlers.values)
            state.handlers.removeAll()
            return pending
        }
        for callback in callbacks {
            callback()
        }
    }

    func checkCancellation() throws {
        if isCancelled || Task.isCancelled {
            throw CancellationError()
        }
    }

    @discardableResult
    func onCancel(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        let runImmediately = lock.withLock { state -> Bool in
            if state.isCancelled { return true }
            state.handlers[id] = handler
            return false
        }
        if runImmediately {
            handler()
        }
        return id
    }

    func removeHandler(_ id: UUID) {
        lock.withLock { _ = $0.handlers.removeValue(forKey: id) }
    }
}

enum WorkflowRunOutcome: String, Codable, Sendable, Equatable {
    case succeeded
    case failed
    case cancelled
}

enum WorkflowStepStatus: String, Codable, Sendable, Equatable {
    case succeeded
    case failed
    case cancelled
    case skipped
}

struct WorkflowStepRecord: Codable, Sendable, Equatable {
    let index: Int
    let kind: WorkflowStep.Kind
    let status: WorkflowStepStatus
    let durationMilliseconds: Int
    let message: String?

    init(
        index: Int,
        kind: WorkflowStep.Kind,
        status: WorkflowStepStatus,
        durationMilliseconds: Int,
        message: String? = nil
    ) {
        self.index = index
        self.kind = kind
        self.status = status
        self.durationMilliseconds = max(0, durationMilliseconds)
        self.message = WorkflowRunHistoryStore.safeMessage(message)
    }
}

struct WorkflowRunRecord: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let workflowID: UUID?
    let workflowName: String
    let startedAt: Date
    let finishedAt: Date
    let durationMilliseconds: Int
    let outcome: WorkflowRunOutcome
    let failureCount: Int
    let summary: String?
    let steps: [WorkflowStepRecord]

    init(
        id: UUID = UUID(),
        workflowID: UUID? = nil,
        workflowName: String,
        startedAt: Date,
        finishedAt: Date,
        outcome: WorkflowRunOutcome,
        failureCount: Int,
        summary: String? = nil,
        steps: [WorkflowStepRecord]
    ) {
        self.id = id
        self.workflowID = workflowID
        self.workflowName = WorkflowRunHistoryStore.safeName(workflowName)
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.durationMilliseconds = max(0, Int((finishedAt.timeIntervalSince(startedAt) * 1_000).rounded()))
        self.outcome = outcome
        self.failureCount = max(0, failureCount)
        self.summary = WorkflowRunHistoryStore.safeMessage(summary)
        self.steps = Array(steps.prefix(CommandWorkflow.maxSteps))
    }
}

@MainActor
final class WorkflowRunHistoryStore {
    static let defaultMaxEntries = 50
    nonisolated static let maxMessageLength = 200
    nonisolated static let maxNameLength = 120
    static let maxFileBytes = 2 * 1_024 * 1_024
    private static let currentVersion = 1

    private struct Envelope: Codable {
        let version: Int
        let entries: [WorkflowRunRecord]
    }

    nonisolated private static let redactionRules: [(regex: NSRegularExpression, replacement: String)] = {
        let patterns: [(String, String)] = [
            (#"(?i)\bBearer\s+[A-Za-z0-9._\-+/=]{8,}"#, "Bearer [REDACTED]"),
            (#"\bsk-[A-Za-z0-9_\-]{12,}"#, "[REDACTED]"),
            (#"\bgh[pousr]_[A-Za-z0-9]{16,}"#, "[REDACTED]"),
            (#"\bxox[bpars]-[A-Za-z0-9\-]{10,}"#, "[REDACTED]"),
            (#"(?i)\b(authorization|password|passwd|secret|token|api[_-]?key)\s*[:=]\s*("[^"]*"|'[^']*'|[^\s,;]+)"#,
             "$1=[REDACTED]")
        ]
        return patterns.compactMap { pattern, replacement in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, replacement)
        }
    }()

    let fileURL: URL
    let maxEntries: Int
    private(set) var entries: [WorkflowRunRecord] = []
    private(set) var lastQuarantinedURL: URL?

    init(fileURL: URL, maxEntries: Int = WorkflowRunHistoryStore.defaultMaxEntries) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        load()
    }

    func load() {
        entries = []
        lastQuarantinedURL = nil
        var info = stat()
        guard lstat(fileURL.path, &info) == 0 else { return }
        let mode = info.st_mode & S_IFMT
        if mode == S_IFLNK || mode != S_IFREG || info.st_size > Int64(Self.maxFileBytes) {
            quarantine(isRegularFile: mode == S_IFREG)
            return
        }
        guard let data = readBoundedRegularFile(maxBytes: Self.maxFileBytes) else {
            quarantine(isRegularFile: true)
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let envelope = try? decoder.decode(Envelope.self, from: data),
            envelope.version == Self.currentVersion
        else {
            quarantine(isRegularFile: true)
            return
        }
        entries = Array(envelope.entries.prefix(maxEntries)).map(Self.sanitized)
    }

    func record(_ entry: WorkflowRunRecord) throws {
        let cleaned = Self.sanitized(entry)
        var updated = entries
        updated.insert(cleaned, at: 0)
        if updated.count > maxEntries {
            updated = Array(updated.prefix(maxEntries))
        }
        try persist(updated)
        entries = updated
    }

    func clear() throws {
        try persist([])
        entries = []
    }

    nonisolated static func safeName(_ raw: String) -> String {
        let cleaned = stripControls(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(maxNameLength))
    }

    nonisolated static func safeMessage(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var text = stripControls(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        for rule in redactionRules {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = rule.regex.stringByReplacingMatches(in: text, range: range, withTemplate: rule.replacement)
        }
        if text.count > maxMessageLength {
            text = String(text.prefix(maxMessageLength - 1)) + "…"
        }
        return text
    }

    nonisolated private static func stripControls(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                result.append(" ")
            } else if scalar.value < 0x20 || scalar.value == 0x7F {
                continue
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func sanitized(_ record: WorkflowRunRecord) -> WorkflowRunRecord {
        WorkflowRunRecord(
            id: record.id,
            workflowID: record.workflowID,
            workflowName: record.workflowName,
            startedAt: record.startedAt,
            finishedAt: record.finishedAt,
            outcome: record.outcome,
            failureCount: record.failureCount,
            summary: record.summary,
            steps: record.steps.map {
                WorkflowStepRecord(
                    index: $0.index,
                    kind: $0.kind,
                    status: $0.status,
                    durationMilliseconds: $0.durationMilliseconds,
                    message: $0.message)
            })
    }

    private func readBoundedRegularFile(maxBytes: Int) -> Data? {
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }
        var buffer = [UInt8](repeating: 0, count: 8_192)
        var data = Data()
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { return data }
            if data.count + count > maxBytes { return nil }
            data.append(buffer, count: count)
        }
    }

    private func quarantine(isRegularFile: Bool) {
        let stamp = Int(Date().timeIntervalSince1970)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        let directory = fileURL.deletingLastPathComponent()
        let target = directory.appendingPathComponent("\(fileURL.lastPathComponent).corrupt-\(stamp)-\(suffix)")
        if rename(fileURL.path, target.path) == 0 {
            if isRegularFile {
                _ = chmod(target.path, 0o600)
            }
            lastQuarantinedURL = target
        }
    }

    private func persist(_ values: [WorkflowRunRecord]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(Envelope(version: Self.currentVersion, entries: values))
        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var closed = false
        defer {
            if !closed { _ = close(fd) }
        }
        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var writtenTotal = 0
                while writtenTotal < rawBuffer.count {
                    let count = write(fd, base.advanced(by: writtenTotal), rawBuffer.count - writtenTotal)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    writtenTotal += count
                }
            }
            if fchmod(fd, 0o600) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if fsync(fd) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if close(fd) != 0 {
                closed = true
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            closed = true
            guard rename(tempURL.path, fileURL.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            _ = unlink(tempURL.path)
            throw error
        }
    }
}

enum CommandWorkflow {
    struct Failure: LocalizedError, Equatable {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    struct HandlerUnavailableError: LocalizedError, Equatable, Sendable {
        let kind: WorkflowStep.Kind
        var errorDescription: String? {
            String(localized: "\(kind.title) handler is unavailable.")
        }
    }

    struct StepHandlers: Sendable {
        var quicklink: (@MainActor @Sendable (WorkflowStep) async throws -> String)?
        var snippet: (@MainActor @Sendable (WorkflowStep) async throws -> String)?
        var quickAction: (@MainActor @Sendable (WorkflowStep) async throws -> String)?
        var windowManagement: (@MainActor @Sendable (WorkflowStep) async throws -> String)?
        var ai: (@MainActor @Sendable (WorkflowStep) async throws -> String)?

        init(
            quicklink: (@MainActor @Sendable (WorkflowStep) async throws -> String)? = nil,
            snippet: (@MainActor @Sendable (WorkflowStep) async throws -> String)? = nil,
            quickAction: (@MainActor @Sendable (WorkflowStep) async throws -> String)? = nil,
            windowManagement: (@MainActor @Sendable (WorkflowStep) async throws -> String)? = nil,
            ai: (@MainActor @Sendable (WorkflowStep) async throws -> String)? = nil
        ) {
            self.quicklink = quicklink
            self.snippet = snippet
            self.quickAction = quickAction
            self.windowManagement = windowManagement
            self.ai = ai
        }
    }

    private struct Branch {
        let parentActive: Bool
        let matches: Bool
        var inAlternative = false
        var active: Bool { parentActive && matches != inAlternative }
    }

    static let maxSteps = 64
    static let maxBytes = 16_384
    static let delayRange = 1...3_600

    static func validate(_ steps: [WorkflowStep]) throws {
        guard (1...maxSteps).contains(steps.count), Set(steps.map(\.id)).count == steps.count else {
            throw Failure(String(localized: "Use between 1 and 64 distinct steps."))
        }
        var branches = [Bool]()
        for (index, step) in steps.enumerated() {
            do {
                try validate(step, branches: &branches)
            } catch {
                throw Failure(String(localized: "Step \(index + 1): \(error.localizedDescription)"))
            }
        }
        guard branches.isEmpty else { throw Failure(String(localized: "Add End If to close the branch.")) }
        guard steps.contains(where: { $0.kind.isAction }) else {
            throw Failure(String(localized: "Add an action to the workflow."))
        }
    }

    private static func validate(_ step: WorkflowStep, branches: inout [Bool]) throws {
        guard step.arguments.count <= CustomCommandArgument.limit,
            ([step.value, step.expected] + step.arguments).allSatisfy({ $0.utf8.count <= 4096 && !$0.contains("\0") })
        else { throw Failure(String(localized: "Use shorter text and at most three command arguments.")) }
        if !step.output.isEmpty {
            guard step.kind.producesValue, validName(step.output), !["last", "status"].contains(step.output) else {
                throw Failure(String(localized: "Use a variable name like result. last and status are reserved."))
            }
        }
        switch step.kind {
        case .condition:
            branches.append(false)
        case .otherwise:
            guard branches.last == false else { throw Failure(String(localized: "Otherwise needs an open If.")) }
            branches[branches.count - 1] = true
        case .end:
            guard branches.popLast() != nil else { throw Failure(String(localized: "End If needs an open If.")) }
        case .delay:
            guard let seconds = Int(step.value), delayRange.contains(seconds) else {
                throw Failure(String(localized: "Wait for 1 to 3600 seconds."))
            }
        case .command, .shortcut:
            guard UUID(uuidString: step.value) != nil else { throw Failure(String(localized: "Choose an item.")) }
        case .quicklink:
            guard UUID(uuidString: step.value) != nil else { throw Failure(String(localized: "Choose a quicklink.")) }
        case .snippet:
            guard !step.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(String(localized: "Choose a snippet."))
            }
        case .quickAction:
            guard !step.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(String(localized: "Choose a quick action."))
            }
        case .windowManagement:
            guard !step.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(String(localized: "Choose a window action."))
            }
        case .ai:
            guard !step.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(String(localized: "Enter an AI prompt."))
            }
        case .application:
            guard !step.value.isEmpty else { throw Failure(String(localized: "Choose an app.")) }
        case .web:
            _ = try website(step.value, variables: nil)
        case .text: break
        }
        for template in [step.value, step.expected] + step.arguments where template.contains("{{") {
            _ = try expand(template, variables: nil)
        }
    }

    private static func validName(_ name: String) -> Bool {
        (1...48).contains(name.utf8.count) && name.first?.isLetter == true
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    // Substitutions are single-pass. Output can never introduce another reference or shell source.
    private static func expand(_ text: String, variables: [String: String]?, url: Bool = false) throws -> String {
        var rest = text[...]
        var result = ""
        while let start = rest.range(of: "{{") {
            result += rest[..<start.lowerBound]
            rest = rest[start.upperBound...]
            guard let end = rest.range(of: "}}"), validName(String(rest[..<end.lowerBound])) else {
                throw Failure(String(localized: "Use {{name}} for a variable."))
            }
            let key = String(rest[..<end.lowerBound])
            guard let value = variables?[key] ?? (variables == nil ? "value" : nil) else {
                throw Failure(String(localized: "An input variable has no value."))
            }
            result += url ? value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" : value
            guard result.utf8.count <= maxBytes else { throw Failure(String(localized: "Input is too long.")) }
            rest = rest[end.upperBound...]
        }
        result += rest
        guard result.utf8.count <= maxBytes else { throw Failure(String(localized: "Input is too long.")) }
        return result
    }

    private static func website(_ template: String, variables: [String: String]?) throws -> String {
        let failure = Failure(String(localized: "Use an HTTP or HTTPS address. Keep variables after the host."))
        guard let separator = template.range(of: "://"),
            ["http", "https"].contains(template[..<separator.lowerBound].lowercased()),
            !template[separator.upperBound...].prefix(while: { !"/?#".contains($0) }).contains("{{")
        else { throw failure }
        let value = try expand(template, variables: variables, url: true)
        guard let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased()),
            url.host?.isEmpty == false, url.user == nil, url.password == nil else { throw failure }
        return url.absoluteString
    }

    private static func matches(_ step: WorkflowStep, variables: [String: String]) throws -> Bool {
        let input = try expand(step.value, variables: variables)
        switch step.comparison {
        case .equals: return try input == expand(step.expected, variables: variables)
        case .differs: return try input != expand(step.expected, variables: variables)
        case .contains: return try input.contains(expand(step.expected, variables: variables))
        case .empty: return input.isEmpty
        }
    }

    private static func checkCancellation(_ token: WorkflowCancellationToken?) throws {
        if let token {
            try token.checkCancellation()
        } else {
            try Task.checkCancellation()
        }
    }

    private static func isCancelled(_ token: WorkflowCancellationToken?, error: Error? = nil) -> Bool {
        Task.isCancelled || token?.isCancelled == true || error is CancellationError
    }

    @MainActor
    static func run(
        _ steps: [WorkflowStep],
        progress: (Int) -> Void,
        handlers: StepHandlers = .init(),
        cancellation: WorkflowCancellationToken? = nil,
        workflowID: UUID? = nil,
        workflowName: String = "",
        historyStore: WorkflowRunHistoryStore? = nil,
        clock: @Sendable () -> Date = { Date() },
        perform: (WorkflowStep) async throws -> String
    ) async throws -> Int {
        let runStarted = clock()
        var stepRecords = [WorkflowStepRecord]()
        func persistRun(_ outcome: WorkflowRunOutcome, failures: Int, summary: String? = nil) {
            guard let historyStore else { return }
            let record = WorkflowRunRecord(
                workflowID: workflowID,
                workflowName: workflowName,
                startedAt: runStarted,
                finishedAt: clock(),
                outcome: outcome,
                failureCount: failures,
                summary: summary,
                steps: stepRecords)
            try? historyStore.record(record)
        }

        do {
            try validate(steps)
        } catch {
            persistRun(.failed, failures: 1, summary: error.localizedDescription)
            throw error
        }

        var variables = ["last": "", "status": "ok"]
        var branches = [Branch]()
        var failures = 0
        for (index, step) in steps.enumerated() {
            do {
                try checkCancellation(cancellation)
            } catch {
                stepRecords.append(
                    WorkflowStepRecord(
                        index: index + 1, kind: step.kind, status: .cancelled,
                        durationMilliseconds: 0, message: String(localized: "Cancelled")))
                persistRun(.cancelled, failures: failures, summary: String(localized: "Cancelled"))
                throw CancellationError()
            }
            let active = branches.last?.active ?? true
            switch step.kind {
            case .condition:
                let stepStarted = clock()
                if active { progress(index + 1) }
                do {
                    let matched = try active && matches(step, variables: variables)
                    branches.append(Branch(parentActive: active, matches: matched))
                    if active {
                        let duration = Int((clock().timeIntervalSince(stepStarted) * 1_000).rounded())
                        stepRecords.append(
                            WorkflowStepRecord(
                                index: index + 1, kind: step.kind, status: .succeeded,
                                durationMilliseconds: duration))
                    }
                } catch {
                    let duration = Int((clock().timeIntervalSince(stepStarted) * 1_000).rounded())
                    stepRecords.append(
                        WorkflowStepRecord(
                            index: index + 1, kind: step.kind, status: .failed,
                            durationMilliseconds: duration, message: error.localizedDescription))
                    persistRun(.failed, failures: failures + 1, summary: error.localizedDescription)
                    throw error
                }
            case .otherwise:
                branches[branches.count - 1].inAlternative = true
            case .end:
                branches.removeLast()
            default:
                guard active else { continue }
                let stepStarted = clock()
                progress(index + 1)
                do {
                    let output = try await execute(
                        step, variables: variables, handlers: handlers,
                        cancellation: cancellation, perform: perform)
                    try checkCancellation(cancellation)
                    if step.kind.producesValue {
                        guard output.utf8.count <= maxBytes, !output.contains("\0") else {
                            throw Failure(String(localized: "Output must be text up to 16 KB."))
                        }
                        variables["last"] = output
                        if !step.output.isEmpty { variables[step.output] = output }
                    }
                    variables["status"] = "ok"
                    let duration = Int((clock().timeIntervalSince(stepStarted) * 1_000).rounded())
                    stepRecords.append(
                        WorkflowStepRecord(
                            index: index + 1, kind: step.kind, status: .succeeded,
                            durationMilliseconds: duration))
                } catch {
                    let duration = Int((clock().timeIntervalSince(stepStarted) * 1_000).rounded())
                    if isCancelled(cancellation, error: error) {
                        stepRecords.append(
                            WorkflowStepRecord(
                                index: index + 1, kind: step.kind, status: .cancelled,
                                durationMilliseconds: duration, message: String(localized: "Cancelled")))
                        persistRun(.cancelled, failures: failures, summary: String(localized: "Cancelled"))
                        throw CancellationError()
                    }
                    stepRecords.append(
                        WorkflowStepRecord(
                            index: index + 1, kind: step.kind, status: .failed,
                            durationMilliseconds: duration, message: error.localizedDescription))
                    guard step.continueOnError else {
                        persistRun(.failed, failures: failures + 1, summary: error.localizedDescription)
                        throw error
                    }
                    failures += 1
                    variables["status"] = "error"
                    variables["last"] = ""
                    if !step.output.isEmpty { variables[step.output] = "" }
                }
            }
        }
        persistRun(failures == 0 ? .succeeded : .failed, failures: failures)
        return failures
    }

    @MainActor
    private static func execute(
        _ step: WorkflowStep,
        variables: [String: String],
        handlers: StepHandlers,
        cancellation: WorkflowCancellationToken?,
        perform: (WorkflowStep) async throws -> String
    ) async throws -> String {
        var resolved = step
        switch step.kind {
        case .text: return try expand(step.value, variables: variables)
        case .delay:
            guard let seconds = Int(step.value) else { throw Failure(String(localized: "Invalid delay.")) }
            try await sleep(seconds: seconds, cancellation: cancellation)
            return ""
        case .web: resolved.value = try website(step.value, variables: variables)
        case .command: resolved.arguments = try step.arguments.map { try expand($0, variables: variables) }
        case .quicklink:
            resolved.arguments = try step.arguments.map { try expand($0, variables: variables) }
            guard let handler = handlers.quicklink else { throw HandlerUnavailableError(kind: .quicklink) }
            return try await handler(resolved)
        case .snippet:
            resolved.arguments = try step.arguments.map { try expand($0, variables: variables) }
            guard let handler = handlers.snippet else { throw HandlerUnavailableError(kind: .snippet) }
            return try await handler(resolved)
        case .quickAction:
            resolved.arguments = try step.arguments.map { try expand($0, variables: variables) }
            guard let handler = handlers.quickAction else { throw HandlerUnavailableError(kind: .quickAction) }
            return try await handler(resolved)
        case .windowManagement:
            guard let handler = handlers.windowManagement else {
                throw HandlerUnavailableError(kind: .windowManagement)
            }
            return try await handler(resolved)
        case .ai:
            resolved.value = try expand(step.value, variables: variables)
            resolved.arguments = try step.arguments.map { try expand($0, variables: variables) }
            guard let handler = handlers.ai else { throw HandlerUnavailableError(kind: .ai) }
            return try await handler(resolved)
        default: break
        }
        return try await perform(resolved)
    }

    private static func sleep(seconds: Int, cancellation: WorkflowCancellationToken?) async throws {
        guard let cancellation else {
            try await Task.sleep(for: .seconds(seconds))
            return
        }
        try cancellation.checkCancellation()
        let sleepTask = Task {
            try await Task.sleep(for: .seconds(seconds))
        }
        let handlerID = cancellation.onCancel { sleepTask.cancel() }
        defer { cancellation.removeHandler(handlerID) }
        do {
            try await withTaskCancellationHandler {
                try await sleepTask.value
            } onCancel: {
                sleepTask.cancel()
            }
        } catch {
            throw CancellationError()
        }
    }
}
