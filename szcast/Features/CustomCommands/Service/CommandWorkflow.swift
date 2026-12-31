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

    private enum BlockFrame: Equatable {
        case condition(hasOtherwise: Bool, startIndex: Int)
        case repeatLoop(startIndex: Int)
        case forEach(startIndex: Int)
    }

    private struct BlockMap {
        var otherwiseByCondition: [Int: Int] = [:]
        var endByOtherwise: [Int: Int] = [:]
        var endByStart: [Int: Int] = [:]
    }

    private struct LoopFrame {
        let startIndex: Int
        let kind: WorkflowStep.Kind
        let items: [String]?
        let totalCount: Int
        let itemVariable: String?
        var currentIndex: Int
        let savedIndexValue: String?
        let hadIndexValue: Bool
        let savedItemValue: String?
        let hadItemValue: Bool
        let recordIndex: Int?
        let startedAt: Date
        var failureCount = 0
    }

    static let maxSteps = 64
    static let maxBytes = 16_384
    static let delayRange = 1...3_600
    static let maxLoopIterations = 50
    static let repeatRange = 1...maxLoopIterations
    static let maxExecutedSteps = 500

    static func validate(_ steps: [WorkflowStep]) throws {
        _ = try validateAndMap(steps)
    }

    private static func validateAndMap(_ steps: [WorkflowStep]) throws -> BlockMap {
        guard (1...maxSteps).contains(steps.count), Set(steps.map(\.id)).count == steps.count else {
            throw Failure(String(localized: "Use between 1 and 64 distinct steps."))
        }
        var frames = [BlockFrame]()
        var map = BlockMap()
        for (index, step) in steps.enumerated() {
            do {
                try validate(step, index: index, frames: &frames, map: &map)
            } catch {
                throw Failure(String(localized: "Step \(index + 1): \(error.localizedDescription)"))
            }
        }
        if let unclosed = frames.last {
            switch unclosed {
            case .condition:
                throw Failure(String(localized: "Add End If to close the branch."))
            case .repeatLoop:
                throw Failure(String(localized: "Add End Repeat to close the loop."))
            case .forEach:
                throw Failure(String(localized: "Add End For Each to close the loop."))
            }
        }
        guard steps.contains(where: { $0.kind.isAction }) else {
            throw Failure(String(localized: "Add an action to the workflow."))
        }
        return map
    }

    private static func validate(
        _ step: WorkflowStep,
        index: Int,
        frames: inout [BlockFrame],
        map: inout BlockMap
    ) throws {
        guard step.arguments.count <= CustomCommandArgument.limit,
            ([step.value, step.expected] + step.arguments).allSatisfy({ $0.utf8.count <= 4096 && !$0.contains("\0") })
        else { throw Failure(String(localized: "Use shorter text and at most three command arguments.")) }
        switch step.kind {
        case .forEach:
            guard !step.output.isEmpty, validName(step.output),
                !["last", "status", "index"].contains(step.output)
            else {
                throw Failure(
                    String(localized: "Use an item variable name like item. last, status and index are reserved."))
            }
        case .repeatLoop:
            if !step.output.isEmpty {
                guard validName(step.output), !["last", "status", "index"].contains(step.output) else {
                    throw Failure(
                        String(localized: "Use a variable name like counter. last, status and index are reserved."))
                }
            }
        default:
            if !step.output.isEmpty {
                guard step.kind.producesValue, validName(step.output), !["last", "status"].contains(step.output) else {
                    throw Failure(String(localized: "Use a variable name like result. last and status are reserved."))
                }
            }
        }
        switch step.kind {
        case .condition:
            frames.append(.condition(hasOtherwise: false, startIndex: index))
        case .otherwise:
            guard case .condition(hasOtherwise: false, startIndex: let condIdx) = frames.last else {
                throw Failure(String(localized: "Otherwise needs an open If."))
            }
            frames[frames.count - 1] = .condition(hasOtherwise: true, startIndex: condIdx)
            map.otherwiseByCondition[condIdx] = index
        case .end:
            guard case .condition(hasOtherwise: _, startIndex: let condIdx) = frames.popLast() else {
                throw Failure(String(localized: "End If needs an open If."))
            }
            map.endByStart[condIdx] = index
            if let otherwiseIdx = map.otherwiseByCondition[condIdx] {
                map.endByOtherwise[otherwiseIdx] = index
            }
        case .repeatLoop:
            let trimmed = step.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.contains("{{") {
                _ = try parseRepeatCount(trimmed)
            }
            frames.append(.repeatLoop(startIndex: index))
        case .endRepeat:
            guard case .repeatLoop(startIndex: let loopIdx) = frames.popLast() else {
                throw Failure(String(localized: "End Repeat needs an open Repeat."))
            }
            map.endByStart[loopIdx] = index
        case .forEach:
            frames.append(.forEach(startIndex: index))
        case .endForEach:
            guard case .forEach(startIndex: let loopIdx) = frames.popLast() else {
                throw Failure(String(localized: "End For Each needs an open For Each."))
            }
            map.endByStart[loopIdx] = index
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

    private static func parseRepeatCount(_ raw: String) throws -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let count = Int(trimmed), repeatRange.contains(count) else {
            throw Failure(String(localized: "Repeat between 1 and 50 times."))
        }
        return count
    }

    private static func splitItems(_ raw: String, delimiter: WorkflowStep.Delimiter) throws -> [String] {
        let parts: [String]
        switch delimiter {
        case .newline:
            parts = raw.components(separatedBy: .newlines)
        case .comma:
            parts = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        }
        let items = parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard items.count <= maxLoopIterations else {
            throw Failure(String(localized: "Loop at most 50 items."))
        }
        return items
    }

    private static func loopSummary(
        kind: WorkflowStep.Kind,
        count: Int,
        failureCount: Int
    ) -> String {
        if kind == .repeatLoop {
            return failureCount > 0
                ? String(localized: "\(count) iterations, \(failureCount) errors")
                : String(localized: "\(count) iterations")
        }
        return failureCount > 0
            ? String(localized: "\(count) items, \(failureCount) errors")
            : String(localized: "\(count) items")
    }

    private static func restoreLoopVariables(_ frame: LoopFrame, variables: inout [String: String]) {
        if frame.hadIndexValue {
            variables["index"] = frame.savedIndexValue
        } else {
            variables.removeValue(forKey: "index")
        }
        if let itemVar = frame.itemVariable {
            if frame.hadItemValue {
                variables[itemVar] = frame.savedItemValue
            } else {
                variables.removeValue(forKey: itemVar)
            }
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
        func appendRecord(_ record: WorkflowStepRecord, forceTailOnLimit: Bool = false) {
            if stepRecords.count < maxSteps {
                stepRecords.append(record)
            } else if forceTailOnLimit, !stepRecords.isEmpty {
                stepRecords[stepRecords.count - 1] = record
            }
        }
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

        let blockMap: BlockMap
        do {
            blockMap = try validateAndMap(steps)
        } catch {
            persistRun(.failed, failures: 1, summary: error.localizedDescription)
            throw error
        }

        var variables = ["last": "", "status": "ok"]
        var loopStack = [LoopFrame]()
        var executedSteps = 0
        var failures = 0
        var pc = 0

        func finalizeOuterLoop(status: WorkflowStepStatus? = nil) {
            guard let outer = loopStack.first, let recordIndex = outer.recordIndex,
                stepRecords.indices.contains(recordIndex)
            else { return }
            let duration = Int((clock().timeIntervalSince(outer.startedAt) * 1_000).rounded())
            let finalStatus = status ?? (outer.failureCount > 0 ? .failed : .succeeded)
            let message = loopSummary(
                kind: outer.kind, count: outer.totalCount, failureCount: outer.failureCount)
            stepRecords[recordIndex] = WorkflowStepRecord(
                index: outer.startIndex + 1, kind: outer.kind, status: finalStatus,
                durationMilliseconds: duration, message: message)
        }

        func recordFatal(_ error: Error, index: Int, kind: WorkflowStep.Kind, startedAt: Date) -> Error {
            let duration = Int((clock().timeIntervalSince(startedAt) * 1_000).rounded())
            if isCancelled(cancellation, error: error) {
                finalizeOuterLoop(status: .cancelled)
                appendRecord(
                    WorkflowStepRecord(
                        index: index + 1, kind: kind, status: .cancelled,
                        durationMilliseconds: duration, message: String(localized: "Cancelled")),
                    forceTailOnLimit: true)
                persistRun(.cancelled, failures: failures, summary: String(localized: "Cancelled"))
                return CancellationError()
            }
            finalizeOuterLoop(status: .failed)
            appendRecord(
                WorkflowStepRecord(
                    index: index + 1, kind: kind, status: .failed,
                    durationMilliseconds: duration, message: error.localizedDescription),
                forceTailOnLimit: true)
            persistRun(.failed, failures: failures + 1, summary: error.localizedDescription)
            return error
        }

        func consumeStepBudget() throws {
            executedSteps += 1
            guard executedSteps <= maxExecutedSteps else {
                throw Failure(String(localized: "Workflow exceeded 500 executed steps."))
            }
        }

        while pc < steps.count {
            let step = steps[pc]
            let stepStarted = clock()
            do {
                try checkCancellation(cancellation)
            } catch {
                throw recordFatal(error, index: pc, kind: step.kind, startedAt: stepStarted)
            }

            switch step.kind {
            case .condition:
                do {
                    try consumeStepBudget()
                    progress(pc + 1)
                    let matched = try matches(step, variables: variables)
                    if loopStack.isEmpty {
                        let duration = Int((clock().timeIntervalSince(stepStarted) * 1_000).rounded())
                        appendRecord(
                            WorkflowStepRecord(
                                index: pc + 1, kind: step.kind, status: .succeeded,
                                durationMilliseconds: duration))
                    }
                    if matched {
                        pc += 1
                    } else if let otherwiseIdx = blockMap.otherwiseByCondition[pc] {
                        pc = otherwiseIdx + 1
                    } else if let endIdx = blockMap.endByStart[pc] {
                        pc = endIdx + 1
                    } else {
                        pc += 1
                    }
                } catch {
                    throw recordFatal(error, index: pc, kind: step.kind, startedAt: stepStarted)
                }
            case .otherwise:
                if let endIdx = blockMap.endByOtherwise[pc] {
                    pc = endIdx + 1
                } else {
                    pc += 1
                }
            case .end:
                pc += 1
            case .repeatLoop:
                do {
                    try consumeStepBudget()
                    progress(pc + 1)
                    let rawCount = try expand(step.value, variables: variables)
                    let count = try parseRepeatCount(rawCount)
                    let itemVar = step.output.isEmpty ? nil : step.output
                    let recordIndex: Int?
                    if loopStack.isEmpty, stepRecords.count < maxSteps {
                        recordIndex = stepRecords.count
                        appendRecord(
                            WorkflowStepRecord(
                                index: pc + 1, kind: step.kind, status: .succeeded,
                                durationMilliseconds: 0,
                                message: loopSummary(kind: .repeatLoop, count: count, failureCount: 0)))
                    } else {
                        recordIndex = nil
                    }
                    let frame = LoopFrame(
                        startIndex: pc,
                        kind: .repeatLoop,
                        items: nil,
                        totalCount: count,
                        itemVariable: itemVar,
                        currentIndex: 1,
                        savedIndexValue: variables["index"],
                        hadIndexValue: variables["index"] != nil,
                        savedItemValue: itemVar.flatMap { variables[$0] },
                        hadItemValue: itemVar.map { variables[$0] != nil } ?? false,
                        recordIndex: recordIndex,
                        startedAt: stepStarted)
                    loopStack.append(frame)
                    variables["index"] = "1"
                    if let itemVar { variables[itemVar] = "1" }
                    pc += 1
                } catch {
                    throw recordFatal(error, index: pc, kind: step.kind, startedAt: stepStarted)
                }
            case .forEach:
                do {
                    try consumeStepBudget()
                    progress(pc + 1)
                    let rawItems = try expand(step.value, variables: variables)
                    let items = try splitItems(rawItems, delimiter: step.delimiter)
                    if items.isEmpty {
                        if loopStack.isEmpty {
                            let duration = Int((clock().timeIntervalSince(stepStarted) * 1_000).rounded())
                            appendRecord(
                                WorkflowStepRecord(
                                    index: pc + 1, kind: step.kind, status: .skipped,
                                    durationMilliseconds: duration, message: String(localized: "0 items")))
                        }
                        if let endIdx = blockMap.endByStart[pc] {
                            pc = endIdx + 1
                        } else {
                            pc += 1
                        }
                        continue
                    }
                    let itemVar = step.output
                    let recordIndex: Int?
                    if loopStack.isEmpty, stepRecords.count < maxSteps {
                        recordIndex = stepRecords.count
                        appendRecord(
                            WorkflowStepRecord(
                                index: pc + 1, kind: step.kind, status: .succeeded,
                                durationMilliseconds: 0,
                                message: loopSummary(kind: .forEach, count: items.count, failureCount: 0)))
                    } else {
                        recordIndex = nil
                    }
                    let frame = LoopFrame(
                        startIndex: pc,
                        kind: .forEach,
                        items: items,
                        totalCount: items.count,
                        itemVariable: itemVar,
                        currentIndex: 1,
                        savedIndexValue: variables["index"],
                        hadIndexValue: variables["index"] != nil,
                        savedItemValue: variables[itemVar],
                        hadItemValue: variables[itemVar] != nil,
                        recordIndex: recordIndex,
                        startedAt: stepStarted)
                    loopStack.append(frame)
                    variables["index"] = "1"
                    variables[itemVar] = items[0]
                    pc += 1
                } catch {
                    throw recordFatal(error, index: pc, kind: step.kind, startedAt: stepStarted)
                }
            case .endRepeat, .endForEach:
                do {
                    try consumeStepBudget()
                    let topIndex = loopStack.count - 1
                    if loopStack[topIndex].currentIndex < loopStack[topIndex].totalCount {
                        loopStack[topIndex].currentIndex += 1
                        let next = loopStack[topIndex].currentIndex
                        let frame = loopStack[topIndex]
                        variables["index"] = String(next)
                        if let items = frame.items, let itemVar = frame.itemVariable {
                            variables[itemVar] = items[next - 1]
                        } else if let itemVar = frame.itemVariable {
                            variables[itemVar] = String(next)
                        }
                        pc = frame.startIndex + 1
                    } else {
                        let finished = loopStack.removeLast()
                        restoreLoopVariables(finished, variables: &variables)
                        if let recordIndex = finished.recordIndex, stepRecords.indices.contains(recordIndex) {
                            let duration = Int((clock().timeIntervalSince(finished.startedAt) * 1_000).rounded())
                            let status: WorkflowStepStatus = finished.failureCount > 0 ? .failed : .succeeded
                            let message = loopSummary(
                                kind: finished.kind, count: finished.totalCount,
                                failureCount: finished.failureCount)
                            stepRecords[recordIndex] = WorkflowStepRecord(
                                index: finished.startIndex + 1, kind: finished.kind, status: status,
                                durationMilliseconds: duration, message: message)
                        }
                        pc += 1
                    }
                } catch {
                    throw recordFatal(error, index: pc, kind: step.kind, startedAt: stepStarted)
                }
            default:
                do {
                    try consumeStepBudget()
                    progress(pc + 1)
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
                    if loopStack.isEmpty {
                        let duration = Int((clock().timeIntervalSince(stepStarted) * 1_000).rounded())
                        appendRecord(
                            WorkflowStepRecord(
                                index: pc + 1, kind: step.kind, status: .succeeded,
                                durationMilliseconds: duration))
                    }
                    pc += 1
                } catch {
                    if isCancelled(cancellation, error: error) || !step.continueOnError {
                        throw recordFatal(error, index: pc, kind: step.kind, startedAt: stepStarted)
                    }
                    let duration = Int((clock().timeIntervalSince(stepStarted) * 1_000).rounded())
                    if loopStack.isEmpty {
                        appendRecord(
                            WorkflowStepRecord(
                                index: pc + 1, kind: step.kind, status: .failed,
                                durationMilliseconds: duration, message: error.localizedDescription))
                    } else {
                        loopStack[0].failureCount += 1
                    }
                    failures += 1
                    variables["status"] = "error"
                    variables["last"] = ""
                    if !step.output.isEmpty { variables[step.output] = "" }
                    pc += 1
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
