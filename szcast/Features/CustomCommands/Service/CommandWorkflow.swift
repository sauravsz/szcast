import Foundation

extension CustomCommand {
    var isShortcutWorkflow: Bool {
        guard isEnabled, hasValidBody, let workflow else { return false }
        return (try? CommandWorkflow.validate(workflow)) != nil
    }
}

enum CommandWorkflow {
    struct Failure: LocalizedError, Equatable {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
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

    @MainActor
    static func run(
        _ steps: [WorkflowStep], progress: (Int) -> Void,
        perform: (WorkflowStep) async throws -> String
    ) async throws -> Int {
        try validate(steps)
        var variables = ["last": "", "status": "ok"]
        var branches = [Branch]()
        var failures = 0
        for (index, step) in steps.enumerated() {
            try Task.checkCancellation()
            let active = branches.last?.active ?? true
            switch step.kind {
            case .condition:
                if active { progress(index + 1) }
                let matched = try active && matches(step, variables: variables)
                branches.append(Branch(parentActive: active, matches: matched))
            case .otherwise:
                branches[branches.count - 1].inAlternative = true
            case .end:
                branches.removeLast()
            default:
                guard active else { continue }
                progress(index + 1)
                do {
                    let output = try await execute(step, variables: variables, perform: perform)
                    try Task.checkCancellation()
                    if step.kind.producesValue {
                        guard output.utf8.count <= maxBytes, !output.contains("\0") else {
                            throw Failure(String(localized: "Output must be text up to 16 KB."))
                        }
                        variables["last"] = output
                        if !step.output.isEmpty { variables[step.output] = output }
                    }
                    variables["status"] = "ok"
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { throw CancellationError() }
                    guard step.continueOnError else { throw error }
                    failures += 1
                    variables["status"] = "error"
                    variables["last"] = ""
                    if !step.output.isEmpty { variables[step.output] = "" }
                }
            }
        }
        return failures
    }

    @MainActor
    private static func execute(
        _ step: WorkflowStep, variables: [String: String], perform: (WorkflowStep) async throws -> String
    ) async throws -> String {
        var resolved = step
        switch step.kind {
        case .text: return try expand(step.value, variables: variables)
        case .delay:
            guard let seconds = Int(step.value) else { throw Failure(String(localized: "Invalid delay.")) }
            try await Task.sleep(for: .seconds(seconds))
            return ""
        case .web: resolved.value = try website(step.value, variables: variables)
        case .command: resolved.arguments = try step.arguments.map { try expand($0, variables: variables) }
        default: break
        }
        return try await perform(resolved)
    }
}
