import Foundation

public enum AgentControlProtocol {
    public static let version = 1
}

public enum AgentControlChannel: String, Codable, Sendable, CaseIterable {
    case release
    case dev
}

public enum AgentControlChannelSelection: String, Codable, Sendable, CaseIterable {
    case auto
    case release
    case dev
}

/// Immutable semantic exit codes returned by `szcast-cli`.
public enum AgentControlExitCode: Int32, Codable, Sendable, CaseIterable {
    case ok = 0
    case internalError = 1
    case invalidInput = 2
    case disabledOrDenied = 3
    case notFound = 4
    case conflictOrBusy = 5
    case rateLimited = 6
    case appUnreachable = 7
    case protocolMismatch = 8
}

public enum AgentControlErrorCode: String, Codable, Sendable, CaseIterable {
    case invalidInput = "INVALID_INPUT"
    case invalidPath = "INVALID_PATH"
    case missingConfirmation = "MISSING_CONFIRMATION"
    case agentControlDisabled = "AGENT_CONTROL_DISABLED"
    case tierDisabled = "TIER_DISABLED"
    case featureDisabled = "FEATURE_DISABLED"
    case hardDenied = "HARD_DENIED"
    case notFound = "NOT_FOUND"
    case conflictOrBusy = "CONFLICT_OR_BUSY"
    case rateLimited = "RATE_LIMITED"
    case appUnreachable = "APP_UNREACHABLE"
    case timeout = "TIMEOUT"
    case protocolMismatch = "PROTOCOL_MISMATCH"
    case internalError = "INTERNAL_ERROR"

    public var exitCode: AgentControlExitCode {
        switch self {
        case .invalidInput, .invalidPath, .missingConfirmation:
            .invalidInput
        case .agentControlDisabled, .tierDisabled, .featureDisabled, .hardDenied:
            .disabledOrDenied
        case .notFound:
            .notFound
        case .conflictOrBusy:
            .conflictOrBusy
        case .rateLimited:
            .rateLimited
        case .appUnreachable, .timeout:
            .appUnreachable
        case .protocolMismatch:
            .protocolMismatch
        case .internalError:
            .internalError
        }
    }
}

public struct AgentControlError: Codable, Sendable, Equatable, Error {
    public let code: AgentControlErrorCode
    public let message: String
    public let suggestedFix: String

    public init(code: AgentControlErrorCode, message: String, suggestedFix: String) {
        self.code = code
        self.message = message
        self.suggestedFix = suggestedFix
    }

    public var exitCode: AgentControlExitCode { code.exitCode }
}

/// Strictly typed, `Sendable` JSON value tree for wire arguments and payloads.
public enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int64.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            guard value.isFinite else {
                throw EncodingError.invalidValue(
                    value,
                    EncodingError.Context(codingPath: encoder.codingPath, debugDescription: "Non-finite Double")
                )
            }
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var intValue: Int64? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// Projects an object (or array of objects) down to the requested top-level field names.
    public func projecting(fields: [String]) -> JSONValue {
        let keep = Set(fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard !keep.isEmpty else { return self }
        switch self {
        case .object(let dict):
            return .object(dict.filter { keep.contains($0.key) })
        case .array(let items):
            return .array(items.map { item in
                guard case .object(let dict) = item else { return item }
                return .object(dict.filter { keep.contains($0.key) })
            })
        default:
            return self
        }
    }
}

public struct AgentControlRequest: Codable, Sendable, Equatable {
    public let version: Int
    public let id: String
    public let command: String
    public let args: [String: JSONValue]
    public let dryRun: Bool
    public let fields: [String]?
    public let client: String?
    public let timeoutMs: Int?

    public init(
        version: Int = AgentControlProtocol.version,
        id: String = UUID().uuidString,
        command: String,
        args: [String: JSONValue] = [:],
        dryRun: Bool = false,
        fields: [String]? = nil,
        client: String? = nil,
        timeoutMs: Int? = nil
    ) {
        self.version = version
        self.id = id
        self.command = command
        self.args = args
        self.dryRun = dryRun
        self.fields = fields
        self.client = client
        self.timeoutMs = timeoutMs
    }
}

public struct AgentControlResponse: Codable, Sendable, Equatable {
    public let version: Int
    public let id: String
    public let ok: Bool
    public let channel: AgentControlChannel
    public let command: String
    public let dryRun: Bool
    public let truncated: Bool
    public let data: JSONValue?
    public let error: AgentControlError?

    public init(
        version: Int = AgentControlProtocol.version,
        id: String,
        ok: Bool,
        channel: AgentControlChannel,
        command: String,
        dryRun: Bool = false,
        truncated: Bool = false,
        data: JSONValue? = nil,
        error: AgentControlError? = nil
    ) {
        self.version = version
        self.id = id
        self.ok = ok
        self.channel = channel
        self.command = command
        self.dryRun = dryRun
        self.truncated = truncated
        self.data = data
        self.error = error
    }

    public static func success(
        id: String,
        channel: AgentControlChannel,
        command: String,
        dryRun: Bool = false,
        truncated: Bool = false,
        data: JSONValue? = nil
    ) -> AgentControlResponse {
        AgentControlResponse(
            id: id,
            ok: true,
            channel: channel,
            command: command,
            dryRun: dryRun,
            truncated: truncated,
            data: data,
            error: nil
        )
    }

    public static func failure(
        id: String,
        channel: AgentControlChannel,
        command: String,
        dryRun: Bool = false,
        error: AgentControlError
    ) -> AgentControlResponse {
        AgentControlResponse(
            id: id,
            ok: false,
            channel: channel,
            command: command,
            dryRun: dryRun,
            truncated: false,
            data: nil,
            error: error
        )
    }

    public var exitCode: AgentControlExitCode {
        if ok { return .ok }
        return error?.exitCode ?? .internalError
    }
}
