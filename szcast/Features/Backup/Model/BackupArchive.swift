import AppleArchive
import Foundation
import System
import os

enum BackupArchive {
    static let fileExtension = "szcast"
    /// Caps extraction against decompression bombs while supporting multi-gigabyte clipboard backups.
    static let defaultMaxExtractedBytes: UInt64 = 16 * 1024 * 1024 * 1024
    private static let defaultMaxEntryCount = 1_000_000
    private static let maxSingleEntryBytes: UInt64 = 4 * 1024 * 1024 * 1024

    enum ArchiveError: LocalizedError, Equatable {
        case cannotWrite
        case cannotRead

        var errorDescription: String? {
            switch self {
            case .cannotWrite: return String(localized: "Couldn't write the backup file.")
            case .cannotRead:
                return String(localized: "This file isn't a szcast backup, or it's damaged.")
            }
        }
    }

    private final class ExtractionBudget: Sendable {
        struct State: Sendable {
            var entries = 0
            var bytes: UInt64 = 0
        }

        let state = OSAllocatedUnfairLock(initialState: State())
    }

    private final class BoundedByteStream: ArchiveByteStreamProtocol, @unchecked Sendable {
        private let base: ArchiveByteStream
        private let limit: UInt64
        private let bytesRead = OSAllocatedUnfairLock<UInt64>(initialState: 0)

        init(_ base: ArchiveByteStream, limit: UInt64) {
            self.base = base
            self.limit = limit
        }

        func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
            let count = try base.read(into: buffer)
            guard count > 0 else { return count }
            let exceeded = bytesRead.withLock { total -> Bool in
                let (next, overflow) = total.addingReportingOverflow(UInt64(count))
                guard !overflow, next <= limit else { return true }
                total = next
                return false
            }
            if exceeded { throw ArchiveError.cannotRead }
            return count
        }

        func read(
            into buffer: UnsafeMutableRawBufferPointer, atOffset offset: Int64
        ) throws -> Int {
            let count = try base.read(into: buffer, atOffset: offset)
            guard count > 0 else { return count }
            let exceeded = bytesRead.withLock { total -> Bool in
                let (next, overflow) = total.addingReportingOverflow(UInt64(count))
                guard !overflow, next <= limit else { return true }
                total = next
                return false
            }
            if exceeded { throw ArchiveError.cannotRead }
            return count
        }

        func write(from buffer: UnsafeRawBufferPointer) throws -> Int {
            try base.write(from: buffer)
        }

        func write(from buffer: UnsafeRawBufferPointer, atOffset offset: Int64) throws -> Int {
            try base.write(from: buffer, atOffset: offset)
        }

        func seek(
            toOffset offset: Int64, relativeTo origin: FileDescriptor.SeekOrigin
        ) throws -> Int64 {
            try base.seek(toOffset: offset, relativeTo: origin)
        }

        func cancel() { base.cancel() }
        func close() throws { try base.close() }
    }

    /// No `UID`/`GID` to restore a foreign owner, no `IDX` to dangle; `MTM` feeds the note sort.
    private static var keySet: ArchiveHeader.FieldKeySet? {
        ArchiveHeader.FieldKeySet("TYP,PAT,DAT,MOD,MTM")
    }

    /// LZFSE, not LZMA: the payload is dominated by PNGs that are already compressed.
    static func seal(directory: URL, into file: URL) throws {
        guard let keySet else { throw ArchiveError.cannotWrite }
        let tempURL = file.deletingLastPathComponent().appendingPathComponent(
            ".\(file.lastPathComponent).tmp-\(UUID().uuidString)")
        guard
            let destination = ArchiveByteStream.fileStream(
                path: FilePath(tempURL.path), mode: .writeOnly, options: [.create, .truncate],
                permissions: FilePermissions(rawValue: 0o600)),
            let compressor = ArchiveByteStream.compressionStream(
                using: .lzfse, writingTo: destination)
        else {
            try? FileManager.default.removeItem(at: tempURL)
            throw ArchiveError.cannotWrite
        }
        var sealed = false
        defer {
            if !sealed {
                try? compressor.close()
                try? destination.close()
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
        try ArchiveStream.withEncodeStream(writingTo: compressor) { encoder in
            try encoder.writeDirectoryContents(
                archiveFrom: FilePath(directory.path), keySet: keySet)
        }
        // Explicit, not `try?`: the last block flushes in `close`, so a truncated write must throw.
        try compressor.close()
        try destination.close()
        if FileManager.default.fileExists(atPath: file.path) {
            _ = try FileManager.default.replaceItemAt(file, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: file)
        }
        sealed = true
    }

    static func open(
        file: URL, into directory: URL, maxExtractedBytes: UInt64 = defaultMaxExtractedBytes
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let slack = max(64 * 1024, min(maxExtractedBytes, 64 * 1024 * 1024))
        let (sum, overflow) = maxExtractedBytes.addingReportingOverflow(slack)
        let streamLimit = overflow ? UInt64.max : sum
        guard
            let source = ArchiveByteStream.fileStream(
                path: FilePath(file.path), mode: .readOnly, options: [], permissions: []),
            let decompressor = ArchiveByteStream.decompressionStream(readingFrom: source)
        else { throw ArchiveError.cannotRead }
        let boundedDecompressor = BoundedByteStream(decompressor, limit: streamLimit)
        guard let guarded = ArchiveByteStream.customStream(instance: boundedDecompressor) else {
            try? decompressor.close()
            try? source.close()
            throw ArchiveError.cannotRead
        }
        defer {
            try? guarded.close()
            try? decompressor.close()
            try? source.close()
        }
        guard let decoder = ArchiveStream.decodeStream(readingFrom: guarded) else {
            throw ArchiveError.cannotRead
        }
        defer { try? decoder.close() }
        let budget = ExtractionBudget()
        do {
            try ArchiveStream.withExtractStream(
                extractingTo: FilePath(directory.path),
                selectUsing: { message, path, data in
                    validateExtract(
                        message, path, data, budget: budget,
                        maxExtractedBytes: maxExtractedBytes)
                }
            ) { extractor in
                _ = try ArchiveStream.process(readingFrom: decoder, writingTo: extractor)
            }
        } catch {
            throw ArchiveError.cannotRead
        }
        guard !containsUnsafeEntry(directory) else { throw ArchiveError.cannotRead }
    }

    /// A link or non-regular entry could leave the extract or escape sandboxed paths.
    private static func containsUnsafeEntry(_ directory: URL) -> Bool {
        let keys: [URLResourceKey] = [
            .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .linkCountKey
        ]
        guard
            let entries = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: keys)
        else { return true }
        for case let url as URL in entries {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return true }
            if values.isSymbolicLink == true { return true }
            let isFile = values.isRegularFile == true
            let isDirectory = values.isDirectory == true
            if !isFile && !isDirectory { return true }
            if isFile && (values.linkCount ?? 1) > 1 { return true }
        }
        return false
    }

    /// Rejects path traversal, symlinks/hardlinks/special files, and oversized payloads pre-write.
    private static func validateExtract(
        _ message: ArchiveHeader.EntryMessage, _ path: FilePath,
        _ data: ArchiveHeader.EntryFilterData?, budget: ExtractionBudget,
        maxExtractedBytes: UInt64
    ) -> ArchiveHeader.EntryMessageStatus {
        guard !path.isAbsolute,
            !path.components.contains(where: { $0.string == ".." || $0.string == "." })
        else { return .cancel }
        guard message == .extractBegin else { return .ok }
        guard case .header(let header)? = data else { return .cancel }

        switch header.entryType {
        case .regularFile:
            guard !path.isEmpty else { return .cancel }
        case .directory:
            break
        case .link:
            // AppleArchive `.link` (`'L'`) encodes symbolic links; reject before extraction.
            return .cancel
        default:
            return .cancel
        }
        if header.field(forKey: ArchiveHeader.FieldKey("LNK")) != nil
            || header.field(forKey: ArchiveHeader.FieldKey("HLC")) != nil
        {
            return .cancel
        }

        let datBytes: UInt64 =
            if case .blob(_, let size, _) = header.field(forKey: ArchiveHeader.FieldKey("DAT")) {
                size
            } else {
                0
            }
        let sizBytes: UInt64 =
            if case .uint(_, let size) = header.field(forKey: ArchiveHeader.FieldKey("SIZ")) {
                size
            } else {
                0
            }
        let entryBytes = max(datBytes, sizBytes)
        guard entryBytes <= maxSingleEntryBytes else { return .cancel }

        let withinBudget = budget.state.withLock { state -> Bool in
            guard state.entries < defaultMaxEntryCount else { return false }
            state.entries += 1
            let (nextTotal, overflow) = state.bytes.addingReportingOverflow(entryBytes)
            guard !overflow, nextTotal <= maxExtractedBytes else { return false }
            state.bytes = nextTotal
            return true
        }
        return withinBudget ? .ok : .cancel
    }
}
