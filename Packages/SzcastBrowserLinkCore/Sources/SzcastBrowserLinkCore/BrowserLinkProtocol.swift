import Darwin
import Foundation

/// Vault backing a matched browser autofill entry.
public enum BrowserCredentialSource: String, Codable, Sendable, Equatable, CaseIterable {
    case keesz
    case bitwarden

    public var displayName: String {
        switch self {
        case .keesz: "KeeSZ"
        case .bitwarden: "Bitwarden"
        }
    }
}

/// Minimal non-sensitive projection used for domain matching before any secret is redeemed.
public struct BrowserCredentialCandidate: Sendable, Equatable {
    public let source: BrowserCredentialSource
    public let id: String
    public let title: String
    public let username: String
    public let urls: [String]
    public let hasPassword: Bool
    public let isInRecycleBin: Bool
    public let reprompt: Bool

    public init(
        source: BrowserCredentialSource = .keesz,
        id: String,
        title: String,
        username: String,
        urls: [String],
        hasPassword: Bool,
        isInRecycleBin: Bool,
        reprompt: Bool = false
    ) {
        self.source = source
        self.id = id
        self.title = title
        self.username = username
        self.urls = urls
        self.hasPassword = hasPassword
        self.isInRecycleBin = isInRecycleBin
        self.reprompt = reprompt
    }

    public var displayLabel: String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String
        if !cleanTitle.isEmpty && !cleanUser.isEmpty {
            base = "\(cleanTitle) · \(cleanUser)"
        } else if !cleanTitle.isEmpty {
            base = cleanTitle
        } else if !cleanUser.isEmpty {
            base = cleanUser
        } else {
            base = "Saved Login"
        }
        return String(base.prefix(120))
    }
}

/// Matches HTTPS hostnames strictly by exact host or `www.` equivalence to prevent subdomain leaks.
public enum BrowserSiteMatcher {
    public static let maxMatches = 20

    public static func normalizedHost(from rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let parts = URLComponents(string: candidate),
            let scheme = parts.scheme?.lowercased(),
            scheme == "https" || scheme == "http",
            var host = parts.url?.host(percentEncoded: true)?.lowercased()
        else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        return BrowserSite(host)?.hostname
    }

    public static func matchKind(entryURL: String, site: BrowserSite) -> Int? {
        guard let entryHost = normalizedHost(from: entryURL) else { return nil }
        if entryHost == site.hostname { return 0 }
        let strippedEntry = entryHost.hasPrefix("www.") ? String(entryHost.dropFirst(4)) : entryHost
        let strippedSite = site.hostname.hasPrefix("www.") ? String(site.hostname.dropFirst(4)) : site.hostname
        if strippedEntry == strippedSite, BrowserSite(strippedEntry) != nil { return 1 }
        return nil
    }

    public static func bestMatchRank(urls: [String], site: BrowserSite) -> Int? {
        var best: Int?
        for url in urls {
            guard let rank = matchKind(entryURL: url, site: site) else { continue }
            if let current = best {
                if rank < current { best = rank }
            } else {
                best = rank
            }
            if best == 0 { return 0 }
        }
        return best
    }

    public static func matches(_ entry: BrowserCredentialCandidate, site: BrowserSite) -> Bool {
        guard !entry.isInRecycleBin, entry.hasPassword || !entry.username.isEmpty else { return false }
        return bestMatchRank(urls: entry.urls, site: site) != nil
    }

    public static func match(
        entries: [BrowserCredentialCandidate], for site: BrowserSite
    ) -> [BrowserCredentialCandidate] {
        var ranked: [(rank: Int, candidate: BrowserCredentialCandidate)] = []
        for entry in entries where !entry.isInRecycleBin && (entry.hasPassword || !entry.username.isEmpty) {
            guard let rank = bestMatchRank(urls: entry.urls, site: site) else { continue }
            ranked.append((rank, entry))
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            let leftTitle = lhs.candidate.title.lowercased()
            let rightTitle = rhs.candidate.title.lowercased()
            if leftTitle != rightTitle { return leftTitle < rightTitle }
            let leftUser = lhs.candidate.username.lowercased()
            let rightUser = rhs.candidate.username.lowercased()
            if leftUser != rightUser { return leftUser < rightUser }
            return lhs.candidate.source.rawValue < rhs.candidate.source.rawValue
        }
        return ranked.prefix(maxMatches).map(\.candidate)
    }
}

public struct BrowserLinkRequest: Codable, Sendable, Equatable {
    public let version: String
    public let action: String
    public let requestID: String
    public let hostname: String
    public let index: String?
    public let vault: String?

    public init(
        version: String,
        action: String,
        requestID: String,
        hostname: String,
        index: String? = nil,
        vault: String? = nil
    ) {
        self.version = version
        self.action = action
        self.requestID = requestID
        self.hostname = hostname
        self.index = index
        self.vault = vault
    }
}

public struct BrowserLinkResponse: Codable, Sendable, Equatable {
    public let version: String
    public let requestID: String
    public let status: String
    public let count: String?
    public let labels: [String]?
    public let sources: [String]?
    public let reprompt: [Bool]?
    public let canUnlock: Bool?
    public let lockedVaults: [String]?
    public let unlockableVaults: [String]?
    public let username: String?
    public let password: String?

    public init(
        version: String = "2",
        requestID: String,
        status: String,
        count: String? = nil,
        labels: [String]? = nil,
        sources: [String]? = nil,
        reprompt: [Bool]? = nil,
        canUnlock: Bool? = nil,
        lockedVaults: [String]? = nil,
        unlockableVaults: [String]? = nil,
        username: String? = nil,
        password: String? = nil
    ) {
        self.version = version
        self.requestID = requestID
        self.status = status
        self.count = count
        self.labels = labels
        self.sources = sources
        self.reprompt = reprompt
        self.canUnlock = canUnlock
        self.lockedVaults = lockedVaults
        self.unlockableVaults = unlockableVaults
        self.username = username
        self.password = password
    }
}

/// Shared 4-byte little-endian length-prefixed JSON framing over stdio and AF_UNIX sockets.
public enum BrowserLinkIPC {
    public static let maxRequestBytes = 1024
    public static let maxResponseBytes = 16_384

    public static func encodeFrame<T: Encodable>(_ value: T, limit: Int = maxResponseBytes) throws -> Data {
        let body = try JSONEncoder().encode(value)
        guard (1...limit).contains(body.count) else {
            throw CocoaError(.coderInvalidValue)
        }
        var length = UInt32(body.count).littleEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(body)
        return frame
    }

    public static func decodeFrame<T: Decodable>(
        _ type: T.Type, from data: Data, limit: Int = maxResponseBytes
    ) throws -> T? {
        guard data.count >= 4 else { return nil }
        let length = Int(UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard (1...limit).contains(length), data.count == 4 + length else { return nil }
        return try JSONDecoder().decode(type, from: data.subdata(in: 4..<(4 + length)))
    }

    public static func readExact(fd: Int32, count: Int) -> Data? {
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

    public static func readFrame<T: Decodable>(
        _ type: T.Type, fd: Int32, limit: Int = maxRequestBytes
    ) -> T? {
        guard let header = readExact(fd: fd, count: 4) else { return nil }
        let length = Int(UInt32(littleEndian: header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard (1...limit).contains(length), let body = readExact(fd: fd, count: length) else { return nil }
        return try? JSONDecoder().decode(type, from: body)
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

    public static func applySocketTimeout(fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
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

    public static func send(
        _ request: BrowserLinkRequest, to socketURL: URL, timeoutSeconds: Int = 45
    ) -> BrowserLinkResponse? {
        guard let address = makeUnixAddress(path: socketURL.path),
            let payload = try? encodeFrame(request, limit: maxRequestBytes)
        else { return nil }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        applySocketTimeout(fd: fd, seconds: timeoutSeconds)
        var mutableAddress = address
        let connected = withUnsafePointer(to: &mutableAddress) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0, isSameUser(fd: fd), writeAll(fd: fd, data: payload) else { return nil }
        return readFrame(BrowserLinkResponse.self, fd: fd, limit: maxResponseBytes)
    }
}
