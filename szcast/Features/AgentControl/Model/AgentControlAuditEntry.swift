import Darwin
import Foundation
#if canImport(SzcastAgentControlCore)
import SzcastAgentControlCore
#endif

/// Privacy-safe audit entry for `AgentControlBridge`. Never stores args, clipboard text, or response bodies.
public struct AgentControlAuditEntry: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let command: String
    public let ok: Bool
    public let errorCode: AgentControlErrorCode?
    public let exitCode: Int32
    public let durationMs: Int
    public let dryRun: Bool
    public let client: String?

    public init(
        timestamp: Date = Date(),
        command: String,
        ok: Bool,
        errorCode: AgentControlErrorCode? = nil,
        exitCode: Int32,
        durationMs: Int,
        dryRun: Bool = false,
        client: String? = nil
    ) {
        self.timestamp = timestamp
        self.command = command
        self.ok = ok
        self.errorCode = errorCode
        self.exitCode = exitCode
        self.durationMs = max(0, durationMs)
        self.dryRun = dryRun
        self.client = client
    }
}

/// Bounded in-memory ring buffer storing the most recent Agent CLI audit entries.
public struct AgentControlAuditRingBuffer: Sendable, Equatable {
    public static let defaultCapacity = 200
    public let capacity: Int
    private var entries: [AgentControlAuditEntry] = []

    public init(capacity: Int = defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    public var allEntries: [AgentControlAuditEntry] { entries }

    public mutating func append(_ entry: AgentControlAuditEntry) {
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
    }

    /// Returns up to `limit` entries ordered newest-first.
    public func recent(limit: Int = 20) -> [AgentControlAuditEntry] {
        guard limit > 0, !entries.isEmpty else { return [] }
        return Array(entries.suffix(limit).reversed())
    }

    public mutating func clear() {
        entries.removeAll(keepingCapacity: false)
    }
}

/// Owner-only (`0600`) append-only JSONL audit log writer with symlink rejection and size cap.
public enum AgentControlAuditLogWriter {
    public static let maxFileBytes = 512 * 1024

    public static func append(_ entry: AgentControlAuditEntry, to fileURL: URL) -> Bool {
        let dirURL = fileURL.deletingLastPathComponent()
        guard (try? AgentControlIPC.ensureSocketDirectory(dirURL)) != nil else { return false }

        var info = stat()
        if lstat(fileURL.path, &info) == 0 {
            let fileType = info.st_mode & S_IFMT
            guard fileType == S_IFREG, info.st_uid == getuid() else { return false }
            if info.st_size >= maxFileBytes {
                _ = Darwin.unlink(fileURL.path)
            }
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(entry) else { return false }
        line.append(0x0A)

        let fd = Darwin.open(fileURL.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        _ = Darwin.fchmod(fd, 0o600)
        return AgentControlIPC.writeAll(fd: fd, data: line)
    }
}
