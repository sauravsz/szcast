import Foundation

/// Values are passed positionally, so what the user types is never re-parsed by zsh.
struct CustomCommandArgument: Codable, Hashable, Sendable {
    var name: String
    /// An optional argument may be submitted empty; a required one holds ↵ until it has a value.
    var isOptional: Bool

    init(name: String, isOptional: Bool = false) {
        self.name = name
        self.isOptional = isOptional
    }

    /// Raycast's own cap, and what keeps the inline fields beside the search field on screen.
    static let limit = 3

    /// The inline field holding `$n`, keyed by position since two arguments may share a name.
    static func fieldID(at index: Int) -> String { "$\(index + 1)" }

    /// A blank name is dropped rather than rejected, so an import can't lose the whole command.
    static func sanitized(_ arguments: [CustomCommandArgument]) -> [CustomCommandArgument] {
        let cleaned = arguments.compactMap { argument -> CustomCommandArgument? in
            var cleaned = argument
            cleaned.name = argument.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.name.isEmpty, !cleaned.name.contains("\0") else { return nil }
            return cleaned
        }
        return Array(cleaned.prefix(limit))
    }
}

struct WorkflowStep: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case text, command, application, web, shortcut, delay, condition, otherwise, end
        case repeatLoop, endRepeat, forEach, endForEach
        case quicklink, snippet, quickAction, windowManagement, ai

        var title: String {
            switch self {
            case .text: String(localized: "Set Text")
            case .command: String(localized: "Run Command")
            case .application: String(localized: "Open App")
            case .web: String(localized: "Open Website")
            case .shortcut: String(localized: "Run Apple Shortcut")
            case .delay: String(localized: "Wait")
            case .condition: String(localized: "If")
            case .otherwise: String(localized: "Otherwise")
            case .end: String(localized: "End If")
            case .repeatLoop: String(localized: "Repeat")
            case .endRepeat: String(localized: "End Repeat")
            case .forEach: String(localized: "For Each")
            case .endForEach: String(localized: "End For Each")
            case .quicklink: String(localized: "Open Quicklink")
            case .snippet: String(localized: "Expand Snippet")
            case .quickAction: String(localized: "Run Quick Action")
            case .windowManagement: String(localized: "Arrange Window")
            case .ai: String(localized: "Ask AI")
            }
        }

        var producesValue: Bool {
            switch self {
            case .text, .command, .shortcut, .snippet, .quickAction, .ai: true
            case .application, .web, .delay, .condition, .otherwise, .end,
                 .repeatLoop, .endRepeat, .forEach, .endForEach, .quicklink, .windowManagement: false
            }
        }

        var isAction: Bool {
            producesValue || self == .application || self == .web
                || self == .quicklink || self == .windowManagement
        }
    }

    enum Comparison: String, Codable, CaseIterable, Sendable {
        case equals, differs, contains, empty
    }

    enum Delimiter: String, Codable, CaseIterable, Sendable {
        case newline, comma

        var title: String {
            switch self {
            case .newline: String(localized: "New lines")
            case .comma: String(localized: "Commas")
            }
        }
    }

    var id = UUID()
    var kind: Kind
    var value = ""
    var arguments: [String] = []
    var comparison: Comparison = .equals
    var expected = ""
    var output = ""
    var continueOnError = false
    var delimiter: Delimiter = .newline

    init(
        id: UUID = UUID(),
        kind: Kind,
        value: String = "",
        arguments: [String] = [],
        comparison: Comparison = .equals,
        expected: String = "",
        output: String = "",
        continueOnError: Bool = false,
        delimiter: Delimiter = .newline
    ) {
        self.id = id
        self.kind = kind
        self.value = value
        self.arguments = arguments
        self.comparison = comparison
        self.expected = expected
        self.output = output
        self.continueOnError = continueOnError
        self.delimiter = delimiter
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, value, arguments, comparison, expected, output, continueOnError, delimiter
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        arguments = try container.decodeIfPresent([String].self, forKey: .arguments) ?? []
        comparison = try container.decodeIfPresent(Comparison.self, forKey: .comparison) ?? .equals
        expected = try container.decodeIfPresent(String.self, forKey: .expected) ?? ""
        output = try container.decodeIfPresent(String.self, forKey: .output) ?? ""
        continueOnError = try container.decodeIfPresent(Bool.self, forKey: .continueOnError) ?? false
        delimiter = try container.decodeIfPresent(Delimiter.self, forKey: .delimiter) ?? .newline
    }
}

struct CustomCommand: Codable, Hashable, Identifiable, Sendable {
    static let entryIDPrefix = "custom-command:"
    /// One glyph for every custom command, so every surface reads as the same thing.
    static let sfSymbol = "terminal"

    let id: UUID
    var name: String
    var command: String
    /// Off keeps the command and everything attached to it, but nothing may offer or run it.
    var isEnabled: Bool
    var showsInRootSearch: Bool
    /// Sources the shell config so aliases resolve; opt-in, a heavy one costing more.
    var loadsShellEnvironment: Bool
    var requiresConfirmation: Bool
    var showsConfirmation: Bool
    /// Filled in the launcher row's inline fields; empty for the commands that take no input.
    var arguments: [CustomCommandArgument]
    /// Captures what the command prints and opens the output window once it exits.
    var showsOutput: Bool
    /// Kept abbreviated, so a `~` path survives a home directory that moves.
    var workingDirectory: String?
    /// The launcher glyph; nil falls back to the shared terminal symbol.
    var iconSymbol: String?
    var workflow: [WorkflowStep]?

    var hasValidBody: Bool {
        guard let workflow else { return !command.isEmpty }
        return command.isEmpty && arguments.isEmpty && (1...64).contains(workflow.count)
            && Set(workflow.map(\.id)).count == workflow.count
    }

    init(
        id: UUID = UUID(), name: String, command: String, isEnabled: Bool = true,
        showsInRootSearch: Bool = true, loadsShellEnvironment: Bool = false,
        requiresConfirmation: Bool = false, showsConfirmation: Bool = false,
        arguments: [CustomCommandArgument] = [],
        showsOutput: Bool = false, workingDirectory: String? = nil, iconSymbol: String? = nil
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.isEnabled = isEnabled
        self.showsInRootSearch = showsInRootSearch
        self.loadsShellEnvironment = loadsShellEnvironment
        self.requiresConfirmation = requiresConfirmation
        self.showsConfirmation = showsConfirmation
        self.arguments = arguments
        self.showsOutput = showsOutput
        self.workingDirectory = workingDirectory
        self.iconSymbol = iconSymbol
    }

    var symbol: String { iconSymbol ?? Self.sfSymbol }

    var entryID: String { Self.entryIDPrefix + id.uuidString.lowercased() }

    /// The values in `$n` order, keyed by `fieldID(at:)`; nil while a required one is empty.
    func positionalValues(from values: [String: String]) -> [String]? {
        let positional = arguments.indices.map {
            values[CustomCommandArgument.fieldID(at: $0)] ?? ""
        }
        let complete = zip(arguments, positional).allSatisfy { $0.isOptional || !$1.isEmpty }
        return complete ? positional : nil
    }

    static func id(fromEntryID entryID: String) -> UUID? {
        guard entryID.hasPrefix(entryIDPrefix) else { return nil }
        return UUID(uuidString: String(entryID.dropFirst(entryIDPrefix.count)))
    }

    // Hand-written, so an added field keeps stored commands and older backups readable.
    private enum CodingKeys: String, CodingKey {
        case id, name, command, isEnabled, showsInRootSearch, loadsShellEnvironment
        case requiresConfirmation, showsConfirmation, arguments, showsOutput, workingDirectory
        case iconSymbol, workflow
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        command = try container.decode(String.self, forKey: .command)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        showsInRootSearch =
            try container.decodeIfPresent(Bool.self, forKey: .showsInRootSearch) ?? true
        loadsShellEnvironment =
            try container.decodeIfPresent(Bool.self, forKey: .loadsShellEnvironment) ?? false
        requiresConfirmation =
            try container.decodeIfPresent(Bool.self, forKey: .requiresConfirmation) ?? false
        showsConfirmation =
            try container.decodeIfPresent(Bool.self, forKey: .showsConfirmation) ?? false
        arguments =
            try container.decodeIfPresent([CustomCommandArgument].self, forKey: .arguments) ?? []
        showsOutput = try container.decodeIfPresent(Bool.self, forKey: .showsOutput) ?? false
        workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory)
        iconSymbol = try container.decodeIfPresent(String.self, forKey: .iconSymbol)
        // A damaged workflow must never become a shell command or invalidate unrelated commands.
        if container.contains(.workflow) {
            workflow = (try? container.decode([WorkflowStep].self, forKey: .workflow)) ?? []
        }
    }
}

extension String {
    /// Trimmed, and nil when that leaves nothing — an empty optional field means "unset", not "".
    fileprivate var cleanedPathComponent: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.contains("\0") ? nil : trimmed
    }
}

enum CustomCommandValidationError: LocalizedError {
    case emptyName
    case emptyCommand
    case duplicateName
    case invalidCharacter

    var errorDescription: String? {
        switch self {
        case .emptyName: return String(localized: "Enter a name for the command.")
        case .emptyCommand: return String(localized: "Enter a command to run.")
        case .duplicateName: return String(localized: "A custom command with this name already exists.")
        case .invalidCharacter: return String(localized: "Names and commands cannot contain null characters.")
        }
    }
}

@MainActor
@Observable
final class CustomCommandStore {
    private static let defaultsKey = "customCommands"

    private let defaults: UserDefaults
    private(set) var commands: [CustomCommand]
    @ObservationIgnored var onChange: (([CustomCommand]) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoded =
            defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([CustomCommand].self, from: $0) } ?? []
        commands = Self.sanitized(decoded)
        if commands != decoded { persist() }
    }

    func command(id: UUID) -> CustomCommand? {
        commands.first { $0.id == id }
    }

    func command(entryID: String) -> CustomCommand? {
        CustomCommand.id(fromEntryID: entryID).flatMap(command)
    }

    func matching(_ query: String) -> [CustomCommand] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return commands.filter {
            $0.isEnabled && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }
    }

    // Takes a whole draft, so adding an option doesn't churn every call site.
    @discardableResult
    func add(_ draft: CustomCommand) throws -> CustomCommand {
        let value = try validated(draft, against: commands)
        commit(commands + [value])
        return value
    }

    /// One commit for a whole import, and it returns how many of the drafts were new.
    @discardableResult
    func add(contentsOf drafts: [CustomCommand]) -> Int {
        var updated = commands
        let existing = commands.count
        for draft in drafts {
            guard let value = try? validated(draft, against: updated) else { continue }
            updated.append(value)
        }
        commit(updated)
        return updated.count - existing
    }

    func update(_ draft: CustomCommand) throws {
        guard let index = commands.firstIndex(where: { $0.id == draft.id }) else { return }
        let value = try validated(draft, against: commands)
        var updated = commands
        updated[index] = value
        commit(updated)
    }

    func setEnabled(_ enabled: Bool, id: UUID) {
        guard let index = commands.firstIndex(where: { $0.id == id }),
            commands[index].isEnabled != enabled
        else { return }
        var updated = commands
        updated[index].isEnabled = enabled
        commit(updated)
    }

    func setShowsInRootSearch(_ shows: Bool, id: UUID) {
        guard let index = commands.firstIndex(where: { $0.id == id }),
            commands[index].showsInRootSearch != shows
        else { return }
        var updated = commands
        updated[index].showsInRootSearch = shows
        commit(updated)
    }

    @discardableResult
    func remove(id: UUID) -> CustomCommand? {
        guard let index = commands.firstIndex(where: { $0.id == id }) else { return nil }
        var updated = commands
        let removed = updated.remove(at: index)
        commit(updated)
        return removed
    }

    /// Replaces the whole set on backup import, dropping invalid and duplicate records.
    @discardableResult
    func replace(with newCommands: [CustomCommand]) -> Int {
        let updated = Self.sanitized(newCommands)
        commit(updated)
        return updated.count
    }

    /// `existing` is what the name must be unique against: the library, or a batch in progress.
    private func validated(
        _ draft: CustomCommand, against existing: [CustomCommand]
    ) throws -> CustomCommand {
        var value = draft
        value.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.command = draft.command.trimmingCharacters(in: .whitespacesAndNewlines)
        value.arguments = CustomCommandArgument.sanitized(draft.arguments)
        value.workingDirectory = draft.workingDirectory?.cleanedPathComponent
        value.iconSymbol = draft.iconSymbol?.cleanedPathComponent
        guard !value.name.isEmpty else { throw CustomCommandValidationError.emptyName }
        guard value.hasValidBody else { throw CustomCommandValidationError.emptyCommand }
        guard !value.name.contains("\0"), !value.command.contains("\0") else {
            throw CustomCommandValidationError.invalidCharacter
        }
        guard
            !existing.contains(where: {
                $0.id != value.id
                    && $0.name.compare(value.name, options: .caseInsensitive) == .orderedSame
            })
        else { throw CustomCommandValidationError.duplicateName }
        return value
    }

    private func commit(_ updated: [CustomCommand]) {
        guard updated != commands else { return }
        commands = updated
        persist()
        onChange?(updated)
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(commands) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    private static func sanitized(_ values: [CustomCommand]) -> [CustomCommand] {
        var ids = Set<UUID>()
        var names = Set<String>()
        var result: [CustomCommand] = []
        for value in values {
            // Copy-and-clean rather than rebuild, so a new option can never be dropped on import.
            var cleaned = value
            cleaned.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned.command = value.command.trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned.arguments = CustomCommandArgument.sanitized(value.arguments)
            cleaned.workingDirectory = value.workingDirectory?.cleanedPathComponent
            cleaned.iconSymbol = value.iconSymbol?.cleanedPathComponent
            let foldedName = cleaned.name.folding(options: [.caseInsensitive], locale: .current)
            guard !cleaned.name.isEmpty, cleaned.hasValidBody, !cleaned.name.contains("\0"),
                !cleaned.command.contains("\0"), ids.insert(cleaned.id).inserted,
                names.insert(foldedName).inserted
            else { continue }
            result.append(cleaned)
        }
        return result
    }
}
