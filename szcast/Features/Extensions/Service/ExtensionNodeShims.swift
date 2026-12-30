import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Answered inline on the JS queue, so a blocking answer can never deadlock the UI.
final class ExtensionNodeShims: @unchecked Sendable {
    private let fileManager = FileManager.default
    private let ownerID = UUID()
    private let shutDown = Mutex(false)
    private var fileHandles: [Int32: FileHandle] = [:]

    /// A lock flag like `O_EXLOCK` would block the JS queue with no way back.
    private static let openableFlags =
        O_RDONLY | O_WRONLY | O_RDWR | O_APPEND | O_CREAT | O_TRUNC | O_EXCL | O_NOFOLLOW
    private static let openFileLimit = 256
    private static let maxAllocationBytes = 64 * 1024 * 1024
    /// Non-blocking, so probing a FIFO for its errno cannot hang the JS queue waiting on a writer.
    private static let probeFlags = O_RDONLY | O_NONBLOCK | O_CLOEXEC

    deinit {
        terminateProcesses(shuttingDown: true)
        closeFiles()
    }

    func closeFiles() {
        for handle in fileHandles.values { try? handle.close() }
        fileHandles.removeAll()
    }

    func prepareForBoot() {
        shutDown.withLock { $0 = false }
    }

    func terminateProcesses(shuttingDown: Bool = false) {
        if shuttingDown {
            shutDown.withLock { $0 = true }
        }
        ExtensionAsyncProcess.terminateAll(owner: ownerID)
    }

    /// Returns the JSON envelope `{ok, value}` / `{ok:false, error, code}` the JS side unwraps.
    func perform(api: String, method: String, argsJSON: String) -> String {
        let arguments = ExtensionRuntime.jsonArray(from: argsJSON)
        do {
            let value = try dispatch(api: api, method: method, arguments: arguments)
            return envelope(["ok": true, "value": value ?? NSNull()])
        } catch let error as ShimError {
            return envelope(["ok": false, "error": error.message, "code": error.code])
        } catch {
            return envelope(["ok": false, "error": error.localizedDescription, "code": "EUNKNOWN"])
        }
    }

    private func envelope(_ payload: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: payload)).flatMap {
            String(bytes: $0, encoding: .utf8)
        } ?? #"{"ok":false,"error":"could not encode host result","code":"EUNKNOWN"}"#
    }

    struct ShimError: Error {
        let message: String
        let code: String

        static func noEntry(_ path: String, _ syscall: String) -> ShimError {
            ShimError(message: "ENOENT: no such file or directory, \(syscall) '\(path)'", code: "ENOENT")
        }
        static func failed(_ message: String, _ code: String = "EIO") -> ShimError {
            ShimError(message: message, code: code)
        }
    }

    private func dispatch(api: String, method: String, arguments: [Any]) throws -> Any? {
        switch api {
        case "fs": return try filesystem(method: method, arguments: arguments)
        case "os": return try operatingSystem(method: method)
        case "proc": return try process(method: method, arguments: arguments)
        case "crypto": return try crypto(method: method, arguments: arguments)
        case "zlib": return try compression(method: method, arguments: arguments)
        case "atomics" where method == "wait":
            guard let milliseconds = (arguments.first as? NSNumber)?.doubleValue,
                milliseconds.isFinite, milliseconds >= 0
            else { throw ShimError.failed("Atomics.wait needs a finite timeout.", "EINVAL") }
            var remaining = min(milliseconds, 5_000) / 1_000
            while remaining > 0, !Thread.current.isCancelled {
                let slice = min(remaining, 0.02)
                Thread.sleep(forTimeInterval: slice)
                remaining -= slice
            }
            return nil
        default: throw ShimError.failed("Unknown host module '\(api)'.", "ENOSYS")
        }
    }

    // MARK: - os

    private func operatingSystem(method: String) throws -> Any {
        if method == "uptime" { return ProcessInfo.processInfo.systemUptime }
        if method == "loadavg" {
            var averages = [Double](repeating: 0, count: 3)
            let count = averages.withUnsafeMutableBufferPointer {
                getloadavg($0.baseAddress, Int32($0.count))
            }
            guard count == Int32(averages.count) else {
                throw ShimError.failed("Could not read system load averages.")
            }
            return averages
        }
        if method == "freemem" {
            var statistics = vm_statistics64_data_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
            let result = withUnsafeMutablePointer(to: &statistics) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else {
                throw ShimError.failed("Could not read free memory (Mach error \(result)).")
            }
            return Double(statistics.free_count) * Double(getpagesize())
        }
        if method == "networkInterfaces" { return try networkInterfaces() }
        guard method == "cpus" else {
            throw ShimError.failed("os.\(method) is not supported.", "ENOSYS")
        }

        var processorCount: natural_t = 0
        var processorInfo: processor_info_array_t?
        var processorInfoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(
            mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &processorCount,
            &processorInfo, &processorInfoCount)
        guard result == KERN_SUCCESS, let processorInfo else {
            throw ShimError.failed("Could not read CPU load (Mach error \(result)).")
        }
        defer {
            _ = vm_deallocate(
                mach_task_self_, vm_address_t(UInt(bitPattern: processorInfo)),
                vm_size_t(processorInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        let millisecondsPerTick = 1_000 / Double(CLK_TCK)
        return (0..<Int(processorCount)).map { processor -> [String: Any] in
            let offset = processor * Int(CPU_STATE_MAX)
            func milliseconds(_ state: Int32) -> Double {
                Double(processorInfo[offset + Int(state)]) * millisecondsPerTick
            }
            return [
                "model": "Apple Silicon",
                "speed": 0,
                "times": [
                    "user": milliseconds(CPU_STATE_USER),
                    "nice": milliseconds(CPU_STATE_NICE),
                    "sys": milliseconds(CPU_STATE_SYSTEM),
                    "idle": milliseconds(CPU_STATE_IDLE),
                    "irq": 0
                ]
            ]
        }
    }

    /// Node's `uv_interface_addresses` filter: up, running, IPv4 or IPv6, in `getifaddrs` order.
    private func networkInterfaces() throws -> [[String: Any]] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { throw fileError("getifaddrs") }
        defer { freeifaddrs(list) }
        guard let first = list else { return [] }
        return try sequence(first: first) { $0.pointee.ifa_next }.compactMap {
            try interfaceAddress($0.pointee)
        }
    }

    /// A hardware address identifies the Mac itself, so every record reports Node's loopback MAC.
    private func interfaceAddress(_ entry: ifaddrs) throws -> [String: Any]? {
        let flags = Int32(bitPattern: entry.ifa_flags)
        guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, let socketAddress = entry.ifa_addr else {
            return nil
        }
        let family = Int32(socketAddress.pointee.sa_family)
        guard family == AF_INET || family == AF_INET6 else { return nil }

        let address = try presentation(Self.addressBytes(socketAddress, family: family), family: family)
        let netmask = Self.addressBytes(entry.ifa_netmask, family: family)
        let netmaskText = try presentation(netmask, family: family)
        var record: [String: Any] = [
            "name": String(cString: entry.ifa_name),
            "address": address,
            "netmask": netmaskText,
            "family": family == AF_INET ? "IPv4" : "IPv6",
            "mac": "00:00:00:00:00:00",
            "internal": flags & IFF_LOOPBACK != 0,
            "cidr": Self.prefixLength(netmask).map { "\(address)/\($0)" } ?? NSNull()
        ]
        if family == AF_INET6 {
            record["scopeid"] = socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                $0.pointee.sin6_scope_id
            }
        }
        return record
    }

    /// A netmask's `sockaddr` may be trimmed to its significant bytes, so copy no further than `sa_len`.
    private static func addressBytes(_ socketAddress: UnsafePointer<sockaddr>?, family: Int32) -> [UInt8] {
        var storage = sockaddr_storage()
        if let socketAddress {
            let length = min(Int(socketAddress.pointee.sa_len), MemoryLayout<sockaddr_storage>.size)
            withUnsafeMutableBytes(of: &storage) {
                $0.copyMemory(from: UnsafeRawBufferPointer(start: socketAddress, count: length))
            }
        }
        return withUnsafeBytes(of: storage) { raw in
            family == AF_INET
                ? withUnsafeBytes(of: raw.load(as: sockaddr_in.self).sin_addr) { Array($0) }
                : withUnsafeBytes(of: raw.load(as: sockaddr_in6.self).sin6_addr) { Array($0) }
        }
    }

    private func presentation(_ bytes: [UInt8], family: Int32) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return try buffer.withUnsafeMutableBufferPointer { text in
            guard let written = inet_ntop(family, bytes, text.baseAddress, socklen_t(text.count)) else {
                throw fileError("inet_ntop")
            }
            return String(cString: written)
        }
    }

    /// Node reports a null `cidr` when the netmask's bits are not one contiguous run.
    private static func prefixLength(_ netmask: [UInt8]) -> Int? {
        let ones = netmask.reduce(0) { $0 + $1.nonzeroBitCount }
        let contiguous = netmask.indices.map {
            UInt8(truncatingIfNeeded: 0xFF00 >> min(8, max(0, ones - $0 * 8)))
        }
        return contiguous == netmask ? ones : nil
    }

    // MARK: - fs

    private func filesystem(method: String, arguments: [Any]) throws -> Any? {
        func path(_ index: Int) throws -> String {
            guard let value = arguments[safe: index] as? String, !value.isEmpty else {
                throw ShimError.failed("fs.\(method) needs a path.", "EINVAL")
            }
            return (value as NSString).expandingTildeInPath
        }

        switch method {
        case "open":
            let target = try path(0)
            guard fileHandles.count < Self.openFileLimit else {
                throw ShimError.failed("EMFILE: too many open files, open '\(target)'", "EMFILE")
            }
            let flags = (arguments[safe: 1] as? NSNumber)?.int32Value ?? O_RDONLY
            let mode = (arguments[safe: 2] as? NSNumber)?.uint16Value ?? 0o666
            let descriptor = Darwin.open(
                target, (flags & Self.openableFlags) | O_CLOEXEC, mode_t(mode))
            guard descriptor >= 0 else { throw fileError("open", target) }
            fileHandles[descriptor] = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            return descriptor

        case "close", "read", "write":
            return try fileOperation(method: method, arguments: arguments)

        case "readFile":
            let target = try path(0)
            guard let data = fileManager.contents(atPath: target) else {
                throw readError("open", target)
            }
            return data.base64EncodedString()

        case "writeFile":
            let target = try path(0)
            let data = Data(base64Encoded: arguments[safe: 1] as? String ?? "") ?? Data()
            let append = arguments[safe: 2] as? Bool ?? false
            if append, let handle = FileHandle(forWritingAtPath: target) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                return nil
            }
            guard fileManager.createFile(atPath: target, contents: data) else {
                throw ShimError.failed("EACCES: could not write '\(target)'", "EACCES")
            }
            return nil

        // `createReadStream` walks a file a chunk at a time rather than materialising all of it.
        case "readRange":
            let target = try path(0)
            let offset = max(0, (arguments[safe: 1] as? NSNumber)?.intValue ?? 0)
            let count = try Self.boundedByteCount(arguments[safe: 2], api: "fs.readRange")
            guard let handle = FileHandle(forReadingAtPath: target) else {
                throw readError("open", target)
            }
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            guard count > 0 else { return "" }
            return (try handle.read(upToCount: count) ?? Data()).base64EncodedString()

        case "exists":
            return fileManager.fileExists(atPath: try path(0))

        case "stat":
            let target = try path(0)
            let followLinks = !(arguments[safe: 1] as? Bool ?? false)
            return try stat(path: target, followLinks: followLinks)

        case "readdir":
            let target = try path(0)
            guard let names = try? fileManager.contentsOfDirectory(atPath: target) else {
                throw readError("scandir", target)
            }
            return names.map { name -> [String: Any] in
                let child = (target as NSString).appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                let exists = fileManager.fileExists(atPath: child, isDirectory: &isDirectory)
                let isLink =
                    (try? fileManager.destinationOfSymbolicLink(atPath: child)) != nil
                return [
                    "name": name, "parentPath": target,
                    "_isFile": exists && !isDirectory.boolValue,
                    "_isDirectory": isDirectory.boolValue,
                    "_isSymbolicLink": isLink
                ]
            }

        case "mkdir":
            let target = try path(0)
            let recursive = arguments[safe: 1] as? Bool ?? false
            if recursive {
                try fileManager.createDirectory(atPath: target, withIntermediateDirectories: true)
                return target
            }
            // 0755 rather than 0777: the umask would strip it anyway, but asking for world-writable
            // tells an auditing tool the wrong thing and fails if the umask is ever loosened.
            guard Darwin.mkdir(target, 0o755) == 0 else { throw fileError("mkdir", target) }
            return nil

        case "utimes":
            let target = try path(0)
            let times = try (1...2).map { index -> timeval in
                guard let seconds = (arguments[safe: index] as? NSNumber)?.doubleValue,
                    seconds >= Double(Int.min), seconds < Double(Int.max)
                else { throw ShimError.failed("fs.utimes needs valid timestamps.", "EINVAL") }
                let wholeSeconds = seconds.rounded(.down)
                let microseconds = Int(((seconds - wholeSeconds) * 1_000_000).rounded())
                return timeval(
                    tv_sec: Int(wholeSeconds) + microseconds / 1_000_000,
                    tv_usec: Int32(microseconds % 1_000_000))
            }
            guard times.withUnsafeBufferPointer({ Darwin.utimes(target, $0.baseAddress) }) == 0 else {
                throw fileError("utimes", target)
            }
            return nil

        case "remove":
            let target = try path(0)
            let force = arguments[safe: 2] as? Bool ?? false
            if !fileManager.fileExists(atPath: target) {
                if force { return nil }
                throw ShimError.noEntry(target, "unlink")
            }
            try fileManager.removeItem(atPath: target)
            return nil

        case "rename":
            let from = try path(0)
            let to = try path(1)
            if from == to {
                guard Self.fileIdentity(from, followLinks: false) != nil else {
                    throw pathError("rename", from)
                }
                return nil
            }
            if Self.sameFileIdentity(from, to, followLinks: false) {
                guard Darwin.rename(from, to) == 0 else { throw pathError("rename", from) }
                return nil
            }
            if Darwin.rename(from, to) == 0 {
                return nil
            }
            guard errno == EXDEV else { throw pathError("rename", from) }
            var fromStat = Darwin.stat()
            guard Darwin.lstat(from, &fromStat) == 0 else { throw pathError("rename", from) }
            var toStat = Darwin.stat()
            if Darwin.lstat(to, &toStat) == 0 {
                let fromIsDir = (fromStat.st_mode & S_IFMT) == S_IFDIR
                let toIsDir = (toStat.st_mode & S_IFMT) == S_IFDIR
                if !fromIsDir, toIsDir {
                    throw ShimError.failed(
                        "EISDIR: illegal operation on a directory, rename '\(to)'", "EISDIR")
                }
                if fromIsDir, !toIsDir {
                    throw ShimError.failed(
                        "ENOTDIR: not a directory, rename '\(to)'", "ENOTDIR")
                }
                if fromIsDir, toIsDir {
                    guard Darwin.rmdir(to) == 0 else { throw pathError("rename", to) }
                } else {
                    try fileManager.removeItem(atPath: to)
                }
            }
            try fileManager.moveItem(atPath: from, toPath: to)
            return nil

        case "copyFile":
            let from = try path(0)
            let to = try path(1)
            guard let fromStat = Self.statStatus(from, followLinks: true) else {
                throw pathError("copyfile", from)
            }
            guard (fromStat.st_mode & S_IFMT) != S_IFDIR else {
                throw ShimError.failed(
                    "EISDIR: illegal operation on a directory, copyfile '\(from)'", "EISDIR")
            }
            if Self.sameFileIdentity(from, to, followLinks: true)
                || Self.sameFileIdentity(from, to, followLinks: false)
            {
                throw ShimError.failed(
                    "EINVAL: invalid argument, copyfile '\(from)' -> '\(to)'", "EINVAL")
            }
            if let toStat = Self.statStatus(to, followLinks: true),
                (toStat.st_mode & S_IFMT) == S_IFDIR
            {
                throw ShimError.failed(
                    "EISDIR: illegal operation on a directory, copyfile '\(to)'", "EISDIR")
            }
            if Self.statStatus(to, followLinks: false) != nil {
                try fileManager.removeItem(atPath: to)
            }
            try fileManager.copyItem(atPath: from, toPath: to)
            return nil

        case "realpath":
            let target = try path(0)
            guard fileManager.fileExists(atPath: target) else {
                throw ShimError.noEntry(target, "realpath")
            }
            return URL(fileURLWithPath: target).resolvingSymlinksInPath().path

        case "chmod":
            let target = try path(0)
            guard let requested = arguments[safe: 1] as? NSNumber else {
                throw ShimError.failed("fs.chmod needs a mode.", "EINVAL")
            }
            guard fileManager.fileExists(atPath: target) else {
                throw ShimError.noEntry(target, "chmod")
            }
            // No group/other write and no setuid/setgid/sticky: an extension may mark its own
            // helper runnable, not hand another account — or a planted file — a way in.
            // Compare the whole mode, not the masked one: `0o4000` masks to `0` and would
            // otherwise silently leave the file unreadable instead of refusing the call.
            let mode = requested.intValue
            guard mode == (mode & 0o777), (mode & 0o755) == mode else {
                throw ShimError.failed(
                    "chmod EPERM: modes with group/other write or set-id bits are refused", "EPERM")
            }
            try fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: target)
            return nil

        case "mkdtemp":
            // Node's contract: the prefix already includes the parent directory.
            let prefix = try path(0)
            let target = prefix + String(UUID().uuidString.prefix(6))
            try fileManager.createDirectory(atPath: target, withIntermediateDirectories: true)
            return target

        default:
            throw ShimError.failed("fs.\(method) is not supported.", "ENOSYS")
        }
    }

    private func fileOperation(method: String, arguments: [Any]) throws -> Any? {
        guard let descriptor = (arguments.first as? NSNumber)?.int32Value,
            let handle = fileHandles[descriptor]
        else { throw ShimError.failed("EBADF: bad file descriptor, \(method)", "EBADF") }
        switch method {
        case "close":
            fileHandles[descriptor] = nil
            do { try handle.close() } catch { throw fileError("close") }
            return nil
        case "read":
            let count = try Self.boundedByteCount(arguments[safe: 1], api: "fs.read")
            guard count > 0 else { return "" }
            let position = (arguments[safe: 2] as? NSNumber)?.int64Value
            var data = Data(count: count)
            let read = data.withUnsafeMutableBytes { bytes in
                uninterrupted {
                    if let position {
                        return Darwin.pread(descriptor, bytes.baseAddress, count, off_t(position))
                    }
                    return Darwin.read(descriptor, bytes.baseAddress, count)
                }
            }
            guard read >= 0 else { throw fileError("read") }
            return data.prefix(read).base64EncodedString()
        default:
            let data = Data(base64Encoded: arguments[safe: 1] as? String ?? "") ?? Data()
            let position = (arguments[safe: 2] as? NSNumber)?.int64Value
            var written = 0
            // fs-minipass drops the remainder it is handed, so a short write truncates in silence.
            try data.withUnsafeBytes { bytes in
                while written < data.count {
                    let start = bytes.baseAddress!.advanced(by: written)
                    let remaining = data.count - written
                    let step = uninterrupted {
                        if let position {
                            return Darwin.pwrite(
                                descriptor, start, remaining, off_t(position) + off_t(written))
                        }
                        return Darwin.write(descriptor, start, remaining)
                    }
                    guard step > 0 else { throw fileError("write") }
                    written += step
                }
            }
            return written
        }
    }

    private func uninterrupted(_ body: () -> Int) -> Int {
        while true {
            let result = body()
            if result >= 0 || errno != EINTR { return result }
        }
    }

    private func fileError(_ syscall: String, _ path: String? = nil) -> ShimError {
        let code = errno
        let name = Self.errorNames[code] ?? "EIO"
        let target = path.map { " '\($0)'" } ?? ""
        return ShimError.failed(
            "\(name): \(String(cString: strerror(code))), \(syscall)\(target)", name)
    }

    /// A nil FileManager read hides the errno, so reprobe the path and report it in Node's wording.
    private func readError(_ syscall: String, _ path: String) -> ShimError {
        let descriptor = Darwin.open(path, Self.probeFlags)
        guard descriptor >= 0 else { return pathError(syscall, path) }
        defer { Darwin.close(descriptor) }
        var status = Darwin.stat()
        let isDirectory =
            Darwin.fstat(descriptor, &status) == 0 && status.st_mode & S_IFMT == S_IFDIR
        if syscall == "scandir", !isDirectory {
            return .failed("ENOTDIR: not a directory, \(syscall) '\(path)'", "ENOTDIR")
        }
        if syscall == "open", isDirectory {
            return .failed(
                "EISDIR: illegal operation on a directory, \(syscall) '\(path)'", "EISDIR")
        }
        return .noEntry(path, syscall)
    }

    private func pathError(_ syscall: String, _ path: String) -> ShimError {
        switch errno {
        case ENOENT: .noEntry(path, syscall)
        case EPERM: .failed("EPERM: operation not permitted, \(syscall) '\(path)'", "EPERM")
        case EACCES: .failed("EACCES: permission denied, \(syscall) '\(path)'", "EACCES")
        case ENOTDIR: .failed("ENOTDIR: not a directory, \(syscall) '\(path)'", "ENOTDIR")
        default: fileError(syscall, path)
        }
    }

    private static let errorNames: [Int32: String] = [
        EACCES: "EACCES", EBADF: "EBADF", EEXIST: "EEXIST", EISDIR: "EISDIR", EMFILE: "EMFILE",
        EINVAL: "EINVAL", ENOENT: "ENOENT", ENOSPC: "ENOSPC", ENOTDIR: "ENOTDIR",
        ENOTEMPTY: "ENOTEMPTY", EPERM: "EPERM", ESRCH: "ESRCH", EXDEV: "EXDEV"
    ]

    private static func statStatus(_ path: String, followLinks: Bool) -> Darwin.stat? {
        var status = Darwin.stat()
        let flags = followLinks ? 0 : AT_SYMLINK_NOFOLLOW
        guard fstatat(AT_FDCWD, path, &status, flags) == 0 else { return nil }
        return status
    }

    private static func fileIdentity(_ path: String, followLinks: Bool) -> (dev_t, UInt64)? {
        guard let status = statStatus(path, followLinks: followLinks) else { return nil }
        return (status.st_dev, status.st_ino)
    }

    private static func sameFileIdentity(_ first: String, _ second: String, followLinks: Bool) -> Bool {
        guard let a = fileIdentity(first, followLinks: followLinks),
            let b = fileIdentity(second, followLinks: followLinks)
        else { return false }
        return a.0 == b.0 && a.1 == b.1
    }

    private static func boundedByteCount(_ value: Any?, api: String) throws -> Int {
        guard let number = value as? NSNumber else { return 0 }
        let raw = number.doubleValue
        guard raw.isFinite, raw >= 0, raw <= Double(maxAllocationBytes) else {
            throw ShimError.failed(
                #"The value of "count" is out of range for \#(api)."#, "ERR_OUT_OF_RANGE")
        }
        return Int(raw)
    }

    private func stat(path: String, followLinks: Bool) throws -> [String: Any] {
        var status = Darwin.stat()
        let flags = followLinks ? 0 : AT_SYMLINK_NOFOLLOW
        guard fstatat(AT_FDCWD, path, &status, flags) == 0 else { throw pathError("stat", path) }

        let type = status.st_mode & S_IFMT
        func milliseconds(_ time: timespec) -> Double {
            Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1_000_000
        }
        return [
            "size": Double(status.st_size),
            "mode": Int(status.st_mode),
            "uid": Int(status.st_uid),
            "gid": Int(status.st_gid),
            "mtimeMs": milliseconds(status.st_mtimespec),
            "atimeMs": milliseconds(status.st_atimespec),
            "ctimeMs": milliseconds(status.st_ctimespec),
            "birthtimeMs": milliseconds(status.st_birthtimespec),
            "_isFile": type == S_IFREG,
            "_isDirectory": type == S_IFDIR,
            "_isSymbolicLink": type == S_IFLNK
        ]
    }

    // MARK: - child_process

    private func process(method: String, arguments: [Any]) throws -> Any? {
        if method == "kill" { return try signal(arguments) }
        guard let spec = arguments.first as? [String: Any] else {
            throw ShimError.failed("No command given.", "EINVAL")
        }
        let timeout = (spec["timeout"] as? NSNumber)?.doubleValue

        switch method {
        case "run":
            // This runs on the JS queue, so a child that never exits would freeze the whole runtime.
            guard !shutDown.withLock({ $0 }) else {
                throw ShimError.failed("Runtime is shutting down.", "ESHUTDOWN")
            }
            let child = try launch(spec)
            return try ExtensionAsyncProcess.run(child, owner: ownerID, timeout: timeout) {
                shutDown.withLock { $0 }
            }
        case "start":
            guard !shutDown.withLock({ $0 }) else {
                throw ShimError.failed("Runtime is shutting down.", "ESHUTDOWN")
            }
            let child = try launch(spec)
            // A detached child outlives its caller, so nothing ever waits on it.
            if spec["detached"] as? Bool != true {
                ExtensionAsyncProcess.enqueue(child, owner: ownerID, timeout: timeout)
                if shutDown.withLock({ $0 }) {
                    ExtensionAsyncProcess.terminateAll(owner: ownerID)
                }
            }
            return Int(child.task.processIdentifier)
        default:
            throw ShimError.failed("child_process.\(method) is not supported.", "ENOSYS")
        }
    }

    private func launch(_ spec: [String: Any]) throws -> ExtensionAsyncProcess.Child {
        let command = spec["command"] as? String ?? ""
        guard !command.isEmpty else { throw ShimError.failed("No command given.", "EINVAL") }
        let useShell = spec["shell"] as? Bool ?? false

        let task = Process()
        if useShell {
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            let args = spec["args"] as? [String] ?? []
            if args.isEmpty {
                task.arguments = ["-c", command]
            } else {
                task.arguments = ["-c", "\(command) \"$@\"", "--"] + args
            }
        } else {
            guard let resolved = ExtensionAsyncProcess.resolveExecutable(command) else {
                throw ShimError.noEntry(command, "spawn")
            }
            task.executableURL = resolved
            task.arguments = (spec["args"] as? [String] ?? [])
        }
        if let cwd = spec["cwd"] as? String, !cwd.isEmpty {
            task.currentDirectoryURL = URL(fileURLWithPath: (cwd as NSString).expandingTildeInPath)
        }
        if let overrides = spec["env"] as? [String: String] {
            task.environment = overrides
        } else {
            task.environment = ExtensionBootConfig.defaultEnvironment()
        }

        let redirects = stdioRedirects(spec["stdio"])
        let stdout = redirects[1] == nil ? Pipe() : nil
        let stderr = redirects[2] == nil ? Pipe() : nil
        task.standardOutput = redirects[1] ?? stdout
        task.standardError = redirects[2] ?? stderr
        let input = (spec["input"] as? String).flatMap { Data(base64Encoded: $0) }
        let stdin = redirects[0] == nil ? input.map { _ in Pipe() } : nil
        if let source = redirects[0] {
            task.standardInput = source
        } else if let stdin {
            task.standardInput = stdin
        } else {
            task.standardInput = FileHandle.nullDevice
        }

        let exit: ProcessExit
        do {
            exit = try task.runObservingExit()
        } catch {
            throw ShimError.failed("Could not run '\(command)': \(error.localizedDescription)", "ENOENT")
        }
        if let input, let stdin { feed(input, to: stdin) }
        return ExtensionAsyncProcess.Child(task: task, exit: exit, stdout: stdout, stderr: stderr)
    }

    private func stdioRedirects(_ value: Any?) -> [FileHandle?] {
        let entries = value as? [Any] ?? []
        return (0..<3).map { index in
            (entries[safe: index] as? NSNumber).flatMap { fileHandles[$0.int32Value] }
        }
    }

    /// A pipe holds 64 KB, so a larger input written before the child reads it would never finish.
    private func feed(_ input: Data, to stdin: Pipe) {
        let writer = stdin.fileHandleForWriting
        // A child that exits without reading everything must fail the write, not SIGPIPE szcast.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: input)
            try? writer.close()
        }
    }

    /// `process.kill`, refusing every target that is not a child this app started.
    private func signal(_ arguments: [Any]) throws -> Any? {
        guard let pid = (arguments[safe: 0] as? NSNumber).flatMap({ Int32(exactly: $0.doubleValue) }),
            let signal = (arguments[safe: 1] as? NSNumber).flatMap({ Int32(exactly: $0.doubleValue) })
        else { throw ShimError.failed("kill EINVAL", "EINVAL") }
        // Nothing else is in reach: no pid reuse, no other app, no system agent.
        guard ExtensionAsyncProcess.isTracked(pid) else {
            throw ShimError.failed("kill EPERM", "EPERM")
        }
        guard Darwin.kill(pid, signal) == 0 else {
            let name = Self.errorNames[errno] ?? "EIO"
            throw ShimError.failed("kill \(name)", name)
        }
        return nil
    }

    // MARK: - crypto

    private func crypto(method: String, arguments: [Any]) throws -> Any? {
        switch method {
        case "uuid":
            return UUID().uuidString.lowercased()

        case "random":
            let count = try Self.boundedByteCount(arguments.first, api: "crypto.randomBytes")
            guard count > 0 else { return "" }
            var bytes = [UInt8](repeating: 0, count: count)
            bytes.withUnsafeMutableBytes { buffer in
                if let base = buffer.baseAddress {
                    Darwin.arc4random_buf(base, count)
                }
            }
            return Data(bytes).base64EncodedString()

        case "hash":
            let algorithm = arguments[safe: 0] as? String ?? "sha256"
            let data = Data(base64Encoded: arguments[safe: 1] as? String ?? "") ?? Data()
            return try digest(algorithm: algorithm, data: data).base64EncodedString()

        case "hmac":
            let algorithm = arguments[safe: 0] as? String ?? "sha256"
            let data = Data(base64Encoded: arguments[safe: 1] as? String ?? "") ?? Data()
            let key = Data(base64Encoded: arguments[safe: 2] as? String ?? "") ?? Data()
            return try authenticate(algorithm: algorithm, data: data, key: key).base64EncodedString()

        case "pbkdf2":
            let algorithm = arguments[safe: 0] as? String ?? ""
            let password = Data(base64Encoded: arguments[safe: 1] as? String ?? "") ?? Data()
            let salt = Data(base64Encoded: arguments[safe: 2] as? String ?? "") ?? Data()
            let iterations = (arguments[safe: 3] as? NSNumber)?.intValue ?? 0
            let length = (arguments[safe: 4] as? NSNumber)?.intValue ?? -1
            return try deriveKey(
                algorithm: algorithm, password: password, salt: salt,
                iterations: iterations, length: length
            ).base64EncodedString()

        case "cipher":
            let mode = arguments[safe: 0] as? String ?? ""
            let decrypt = arguments[safe: 1] as? Bool ?? false
            let key = Data(base64Encoded: arguments[safe: 2] as? String ?? "") ?? Data()
            let iv = Data(base64Encoded: arguments[safe: 3] as? String ?? "") ?? Data()
            let data = Data(base64Encoded: arguments[safe: 4] as? String ?? "") ?? Data()
            let padding = arguments[safe: 5] as? Bool ?? true
            return try crypt(
                mode: mode, decrypt: decrypt, key: key, iv: iv, data: data, padding: padding
            ).base64EncodedString()

        case "gcmSeal":
            let key = Data(base64Encoded: arguments[safe: 0] as? String ?? "") ?? Data()
            let iv = Data(base64Encoded: arguments[safe: 1] as? String ?? "") ?? Data()
            let data = Data(base64Encoded: arguments[safe: 2] as? String ?? "") ?? Data()
            let aad = Data(base64Encoded: arguments[safe: 3] as? String ?? "") ?? Data()
            let box = try sealGCM(key: key, iv: iv, data: data, aad: aad)
            return [
                "ciphertext": box.ciphertext.base64EncodedString(),
                "tag": box.tag.base64EncodedString()
            ]

        case "gcmOpen":
            let key = Data(base64Encoded: arguments[safe: 0] as? String ?? "") ?? Data()
            let iv = Data(base64Encoded: arguments[safe: 1] as? String ?? "") ?? Data()
            let data = Data(base64Encoded: arguments[safe: 2] as? String ?? "") ?? Data()
            let aad = Data(base64Encoded: arguments[safe: 3] as? String ?? "") ?? Data()
            let tag = Data(base64Encoded: arguments[safe: 4] as? String ?? "") ?? Data()
            return try openGCM(key: key, iv: iv, data: data, aad: aad, tag: tag)?
                .base64EncodedString()

        default:
            throw ShimError.failed("crypto.\(method) is not supported.", "ENOSYS")
        }
    }

    private func digest(algorithm: String, data: Data) throws -> Data {
        switch algorithm.lowercased() {
        case "md5": return Data(Insecure.MD5.hash(data: data))
        case "sha1": return Data(Insecure.SHA1.hash(data: data))
        case "sha256": return Data(SHA256.hash(data: data))
        case "sha384": return Data(SHA384.hash(data: data))
        case "sha512": return Data(SHA512.hash(data: data))
        default:
            throw ShimError.failed("Unsupported hash algorithm '\(algorithm)'.", "ENOSYS")
        }
    }

    private func authenticate(algorithm: String, data: Data, key: Data) throws -> Data {
        let symmetric = SymmetricKey(data: key)
        switch algorithm.lowercased() {
        case "md5": return Data(HMAC<Insecure.MD5>.authenticationCode(for: data, using: symmetric))
        case "sha1": return Data(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: symmetric))
        case "sha256": return Data(HMAC<SHA256>.authenticationCode(for: data, using: symmetric))
        case "sha384": return Data(HMAC<SHA384>.authenticationCode(for: data, using: symmetric))
        case "sha512": return Data(HMAC<SHA512>.authenticationCode(for: data, using: symmetric))
        default:
            throw ShimError.failed("Unsupported HMAC algorithm '\(algorithm)'.", "ENOSYS")
        }
    }

    private func deriveKey(
        algorithm: String, password: Data, salt: Data, iterations: Int, length: Int
    ) throws -> Data {
        let function: Int
        switch algorithm.lowercased().replacing("-", with: "") {
        case "sha1": function = kCCPRFHmacAlgSHA1
        case "sha224": function = kCCPRFHmacAlgSHA224
        case "sha256": function = kCCPRFHmacAlgSHA256
        case "sha384": function = kCCPRFHmacAlgSHA384
        case "sha512": function = kCCPRFHmacAlgSHA512
        default: throw ShimError.failed("Invalid digest: \(algorithm)", "ERR_CRYPTO_INVALID_DIGEST")
        }
        guard (1...Int(Int32.max)).contains(iterations) else {
            throw ShimError.failed(#"The value of "iterations" is out of range."#, "ERR_OUT_OF_RANGE")
        }
        guard (0...Self.maxAllocationBytes).contains(length) else {
            throw ShimError.failed(#"The value of "keylen" is out of range."#, "ERR_OUT_OF_RANGE")
        }
        guard length > 0 else { return Data() }

        var key = Data(count: length)
        let status = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(function), UInt32(iterations),
                        keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), length)
                }
            }
        }
        guard status == kCCSuccess else {
            throw ShimError.failed("PBKDF2 failed (CommonCrypto status \(status)).")
        }
        return key
    }

    private func crypt(
        mode: String, decrypt: Bool, key: Data, iv: Data, data: Data, padding: Bool
    ) throws -> Data {
        guard mode == "cbc" || mode == "ecb" else {
            throw ShimError.failed("Unknown cipher", "ERR_CRYPTO_UNKNOWN_CIPHER")
        }
        // CCCrypt reads a full block from the IV pointer, whatever the buffer's real size.
        guard mode == "ecb" || iv.count == kCCBlockSizeAES128 else {
            throw ShimError.failed("Invalid initialization vector", "ERR_CRYPTO_INVALID_IV")
        }

        let blockSize = kCCBlockSizeAES128
        let wrongBlockLength = ShimError.failed(
            "error:1C80006B:Provider routines::wrong final block length",
            "ERR_OSSL_WRONG_FINAL_BLOCK_LENGTH")
        // CommonCrypto accepts padding OpenSSL rejects, which would hide a wrong key.
        let unpads = decrypt && padding
        guard !unpads || (!data.isEmpty && data.count % blockSize == 0) else { throw wrongBlockLength }

        var options = CCOptions(0)
        if padding && !decrypt { options |= CCOptions(kCCOptionPKCS7Padding) }
        if mode == "ecb" { options |= CCOptions(kCCOptionECBMode) }

        var output = Data(count: data.count + blockSize)
        let capacity = output.count
        var written = 0
        let status = output.withUnsafeMutableBytes { outputBytes in
            key.withUnsafeBytes { keyBytes in
                iv.withUnsafeBytes { ivBytes in
                    data.withUnsafeBytes { dataBytes in
                        CCCrypt(
                            CCOperation(decrypt ? kCCDecrypt : kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES), options,
                            keyBytes.baseAddress, key.count,
                            mode == "ecb" ? nil : ivBytes.baseAddress,
                            dataBytes.baseAddress, data.count,
                            outputBytes.baseAddress, capacity, &written)
                    }
                }
            }
        }
        guard Int(status) != kCCAlignmentError else { throw wrongBlockLength }
        guard status == kCCSuccess else {
            throw ShimError.failed("AES failed (CommonCrypto status \(status)).")
        }
        output.count = written
        guard unpads else { return output }

        let padLength = Int(output.last ?? 0)
        guard (1...blockSize).contains(padLength),
            output.suffix(padLength).allSatisfy({ Int($0) == padLength })
        else {
            throw ShimError.failed("error:1C800064:Provider routines::bad decrypt", "ERR_OSSL_BAD_DECRYPT")
        }
        return output.dropLast(padLength)
    }

    private func sealGCM(key: Data, iv: Data, data: Data, aad: Data) throws -> AES.GCM.SealedBox {
        try AES.GCM.seal(
            data, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: iv), authenticating: aad)
    }

    /// Returns `nil` when the tag does not verify, so the runtime can raise Node's own error.
    private func openGCM(key: Data, iv: Data, data: Data, aad: Data, tag: Data) throws -> Data? {
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: data, tag: tag)
        do {
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
        } catch CryptoKitError.authenticationFailure {
            return nil
        }
    }

    // MARK: - zlib

    private func compression(method: String, arguments: [Any]) throws -> Any? {
        let data = Data(base64Encoded: arguments.first as? String ?? "") ?? Data()
        let result: Data
        switch method {
        case "gunzip": result = try Zlib.gunzip(data)
        case "inflate": result = try Zlib.inflate(data)
        case "inflateRaw": result = try Zlib.inflateRaw(data)
        case "gzip": result = try Zlib.gzip(data)
        case "deflate": result = try Zlib.deflate(data)
        case "deflateRaw": result = try Zlib.deflateRaw(data)
        default: throw ShimError.failed("zlib.\(method) is not supported.", "ENOSYS")
        }
        return result.base64EncodedString()
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
