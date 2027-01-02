import Darwin
import Foundation

/// 4-byte little-endian length-prefixed JSON framing and hardened `AF_UNIX` socket helpers.
public enum AgentControlIPC {
    public static let maxRequestBytes = 256 * 1024
    public static let maxResponseBytes = 2 * 1024 * 1024
    public static let defaultReadTimeoutSeconds = 5
    public static let defaultCommandTimeoutSeconds = 30
    public static let maxCommandTimeoutSeconds = 300
    public static let maxConcurrentClients = 16

    public enum IPCError: Error, Sendable, Equatable {
        case pathTooLong(path: String, byteCount: Int, limit: Int)
        case emptyPayload
        case payloadTooLarge(bytes: Int, limit: Int)
        case encodingFailed
        case decodingFailed
        case socketCreateFailed(code: Int32)
        case bindFailed(code: Int32)
        case listenFailed(code: Int32)
        case connectFailed(code: Int32)
        case peerCheckFailed
        case writeFailed
        case readFailed
        case directoryCreateFailed(code: Int32)
        case chmodFailed(code: Int32)
        case unsafeSocketTarget(reason: String)
    }

    public static func encodeFrame<T: Encodable>(_ value: T, limit: Int = maxResponseBytes) throws -> Data {
        let encoder = JSONEncoder()
        guard let body = try? encoder.encode(value) else {
            throw IPCError.encodingFailed
        }
        guard !body.isEmpty else {
            throw IPCError.emptyPayload
        }
        guard body.count <= limit else {
            throw IPCError.payloadTooLarge(bytes: body.count, limit: limit)
        }
        var length = UInt32(body.count).littleEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(body)
        return frame
    }

    public static func decodeFrame<T: Decodable>(
        _ type: T.Type,
        from data: Data,
        limit: Int = maxResponseBytes
    ) throws -> T? {
        guard data.count >= 4 else { return nil }
        let length = Int(UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard length > 0 else { return nil }
        guard length <= limit else {
            throw IPCError.payloadTooLarge(bytes: length, limit: limit)
        }
        guard data.count == 4 + length else { return nil }
        guard let decoded = try? JSONDecoder().decode(type, from: data.subdata(in: 4..<(4 + length))) else {
            throw IPCError.decodingFailed
        }
        return decoded
    }

    public static func readExact(fd: Int32, count: Int) -> Data? {
        guard count >= 0 else { return nil }
        if count == 0 { return Data() }
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), count - offset)
            }
            if readCount > 0 {
                offset += readCount
            } else if readCount == -1 && errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return Data(buffer)
    }

    public static func readFrameResult<T: Decodable>(
        _ type: T.Type,
        fd: Int32,
        limit: Int = maxRequestBytes
    ) -> Result<T, IPCError> {
        guard let header = readExact(fd: fd, count: 4) else {
            return .failure(.readFailed)
        }
        let length = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard length > 0 else {
            return .failure(.emptyPayload)
        }
        guard length <= limit else {
            return .failure(.payloadTooLarge(bytes: length, limit: limit))
        }
        guard let body = readExact(fd: fd, count: length) else {
            return .failure(.readFailed)
        }
        guard let decoded = try? JSONDecoder().decode(type, from: body) else {
            return .failure(.decodingFailed)
        }
        return .success(decoded)
    }

    public static func readFrame<T: Decodable>(
        _ type: T.Type,
        fd: Int32,
        limit: Int = maxRequestBytes
    ) -> T? {
        if case .success(let value) = readFrameResult(type, fd: fd, limit: limit) {
            return value
        }
        return nil
    }

    @discardableResult
    public static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    public static func makeUnixAddress(path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count <= capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() {
                raw[index] = UInt8(bitPattern: byte)
            }
        }
        return address
    }

    public static func disableSigpipe(fd: Int32) {
        var yes: Int32 = 1
        _ = withUnsafePointer(to: &yes) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, ptr, socklen_t(MemoryLayout<Int32>.size))
        }
    }

    public static func applySocketTimeout(fd: Int32, seconds: Int) {
        let clamped = max(1, min(seconds, maxCommandTimeoutSeconds))
        var tv = timeval(tv_sec: clamped, tv_usec: 0)
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    public static func isSameUser(fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return false }
        return uid == getuid()
    }

    /// Creates the parent socket directory with `0700` owner-only permissions and rejects symlinks.
    public static func ensureSocketDirectory(_ url: URL) throws {
        let path = url.path
        var info = stat()
        if lstat(path, &info) == 0 {
            let fileType = info.st_mode & S_IFMT
            guard fileType == S_IFDIR else {
                throw IPCError.unsafeSocketTarget(reason: "Socket parent path is not a directory")
            }
            guard info.st_uid == getuid() else {
                throw IPCError.unsafeSocketTarget(reason: "Socket parent directory is owned by another user")
            }
        } else {
            do {
                try FileManager.default.createDirectory(
                    at: url,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw IPCError.directoryCreateFailed(code: errno)
            }
        }
        guard Darwin.chmod(path, 0o700) == 0 else {
            throw IPCError.chmodFailed(code: errno)
        }
    }

    /// Unlinks `url` only if it exists as a Unix domain socket owned by the current user.
    @discardableResult
    public static func removeSocketIfOwned(at url: URL) throws -> Bool {
        let path = url.path
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw IPCError.unsafeSocketTarget(reason: "lstat failed with errno \(errno)")
        }
        let fileType = info.st_mode & S_IFMT
        guard fileType == S_IFSOCK else {
            throw IPCError.unsafeSocketTarget(reason: "Refusing to unlink non-socket entry at \(path)")
        }
        guard info.st_uid == getuid() else {
            throw IPCError.unsafeSocketTarget(reason: "Refusing to unlink socket owned by uid \(info.st_uid)")
        }
        guard Darwin.unlink(path) == 0 else {
            if errno == ENOENT { return false }
            throw IPCError.unsafeSocketTarget(reason: "unlink failed with errno \(errno)")
        }
        return true
    }

    /// Opens, binds (`0600`), and listens on a hardened owner-only `AF_UNIX` socket.
    public static func openListeningSocket(at url: URL, backlog: Int32 = Int32(maxConcurrentClients)) throws -> Int32 {
        let path = url.path
        let byteCount = path.utf8.count
        guard byteCount <= AgentControlPaths.maxSocketPathBytes else {
            throw IPCError.pathTooLong(path: path, byteCount: byteCount, limit: AgentControlPaths.maxSocketPathBytes)
        }
        guard var address = makeUnixAddress(path: path) else {
            throw IPCError.pathTooLong(path: path, byteCount: byteCount, limit: AgentControlPaths.maxSocketPathBytes)
        }

        try ensureSocketDirectory(url.deletingLastPathComponent())
        _ = try removeSocketIfOwned(at: url)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.socketCreateFailed(code: errno)
        }
        disableSigpipe(fd: fd)

        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            Darwin.close(fd)
            throw IPCError.bindFailed(code: code)
        }

        guard Darwin.chmod(path, 0o600) == 0 else {
            let code = errno
            Darwin.close(fd)
            _ = try? removeSocketIfOwned(at: url)
            throw IPCError.chmodFailed(code: code)
        }

        guard Darwin.listen(fd, backlog) == 0 else {
            let code = errno
            Darwin.close(fd)
            _ = try? removeSocketIfOwned(at: url)
            throw IPCError.listenFailed(code: code)
        }
        return fd
    }

    /// Returns `true` if `url` is a live `AF_UNIX` socket owned by the current user.
    public static func isSocketAlive(at url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFSOCK,
              info.st_uid == getuid(),
              var address = makeUnixAddress(path: url.path)
        else { return false }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        disableSigpipe(fd: fd)
        applySocketTimeout(fd: fd, seconds: 1)
        let connected = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return connected == 0 && isSameUser(fd: fd)
    }

    public static func send(
        _ request: AgentControlRequest,
        to socketURL: URL,
        timeoutSeconds: Int = defaultCommandTimeoutSeconds
    ) -> Result<AgentControlResponse, IPCError> {
        let path = socketURL.path
        let byteCount = path.utf8.count
        guard byteCount <= AgentControlPaths.maxSocketPathBytes else {
            return .failure(.pathTooLong(path: path, byteCount: byteCount, limit: AgentControlPaths.maxSocketPathBytes))
        }
        guard var address = makeUnixAddress(path: path) else {
            return .failure(.pathTooLong(path: path, byteCount: byteCount, limit: AgentControlPaths.maxSocketPathBytes))
        }
        let payload: Data
        do {
            payload = try encodeFrame(request, limit: maxRequestBytes)
        } catch let error as IPCError {
            return .failure(error)
        } catch {
            return .failure(.encodingFailed)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .failure(.socketCreateFailed(code: errno))
        }
        defer { Darwin.close(fd) }
        disableSigpipe(fd: fd)
        applySocketTimeout(fd: fd, seconds: timeoutSeconds)

        let connected = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            return .failure(.connectFailed(code: errno))
        }
        guard isSameUser(fd: fd) else {
            return .failure(.peerCheckFailed)
        }
        guard writeAll(fd: fd, data: payload) else {
            return .failure(.writeFailed)
        }
        return readFrameResult(AgentControlResponse.self, fd: fd, limit: maxResponseBytes)
    }
}
