import Darwin
import Foundation

public enum EphemeralHTTP {
    public enum Failure: Error, LocalizedError, Equatable, Sendable {
        case blockedURL
        case disallowedHost
        case badStatus(Int)
        case responseTooLarge

        public var errorDescription: String? {
            switch self {
            case .blockedURL:
                return String(localized: "Blocked non-public or unsupported URL.")
            case .disallowedHost:
                return String(localized: "Blocked host outside the allowlist.")
            case .badStatus(let code):
                return String(localized: "HTTP request failed with status \(code).")
            case .responseTooLarge:
                return String(localized: "Response exceeded the allowed size limit.")
            }
        }
    }

    public static func makeSession(
        timeout: TimeInterval = 15,
        resourceTimeout: TimeInterval? = nil,
        allowedHostsSuffixes: [String]? = nil
    ) -> URLSession {
        let config = makeConfiguration(timeout: timeout, resourceTimeout: resourceTimeout)
        let delegate = RedirectGuard(allowedHostsSuffixes: allowedHostsSuffixes)
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    public static func fetchBoundedData(
        for request: URLRequest,
        maxBytes: Int,
        timeout: TimeInterval = 15,
        allowedHostsSuffixes: [String]? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard maxBytes > 0, let url = request.url else {
            throw Failure.blockedURL
        }
        guard isPublicHTTPURL(url, allowedHostsSuffixes: allowedHostsSuffixes), let host = url.host else {
            throw isAllowedHost(url.host, allowedHostsSuffixes: allowedHostsSuffixes)
                ? Failure.blockedURL
                : Failure.disallowedHost
        }
        let isPublic = await Task.detached(priority: .utility) {
            resolvesToPublicIP(host)
        }.value
        guard isPublic else { throw Failure.blockedURL }

        var boundedRequest = request
        boundedRequest.timeoutInterval = timeout
        boundedRequest.cachePolicy = .reloadIgnoringLocalCacheData

        let config = makeConfiguration(timeout: timeout, resourceTimeout: max(timeout, 30))
        let delegate = BoundedDataDelegate(
            maxBytes: maxBytes,
            allowedHostsSuffixes: allowedHostsSuffixes
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let task = session.dataTask(with: boundedRequest)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    public static func isAllowedHost(_ rawHost: String?, allowedHostsSuffixes: [String]?) -> Bool {
        guard let allowedHostsSuffixes else { return true }
        guard let host = normalizedHost(rawHost) else { return false }
        return allowedHostsSuffixes.contains { rawSuffix in
            let suffix = rawSuffix
                .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
                .lowercased()
            guard !suffix.isEmpty else { return false }
            return host == suffix || host.hasSuffix(".\(suffix)")
        }
    }

    public static func isPublicHTTPURL(_ url: URL, allowedHostsSuffixes: [String]? = nil) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        guard url.user == nil, url.password == nil else {
            return false
        }
        guard let host = normalizedHost(url.host), !host.isEmpty else {
            return false
        }
        guard isAllowedHost(host, allowedHostsSuffixes: allowedHostsSuffixes) else {
            return false
        }
        if isBlockedHostname(host) {
            return false
        }
        // Check literal IPv6 (with optional zone ID stripped before parsing).
        let bareIPv6 = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, bareIPv6, &addr6) == 1 {
            return isPublicIPv6(addr6)
        }
        if host.contains(":") {
            // Reject malformed colon-bearing hosts rather than trusting them.
            return false
        }
        // Check literal IPv4 including octal/hex/decimal/shorthand forms (127.1, 0x7f000001, 2130706433).
        var addr4 = in_addr()
        if inet_aton(host, &addr4) != 0 {
            return isPublicIPv4(UInt32(bigEndian: addr4.s_addr))
        }
        return true
    }

    public static func resolvesToPublicIP(_ rawHost: String) -> Bool {
        guard let host = normalizedHost(rawHost), !host.isEmpty, !isBlockedHostname(host) else {
            return false
        }
        let bareIPv6 = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, bareIPv6, &addr6) == 1 {
            return isPublicIPv6(addr6)
        }
        var addr4 = in_addr()
        if inet_aton(host, &addr4) != 0 {
            return isPublicIPv4(UInt32(bigEndian: addr4.s_addr))
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let head = result else {
            return false
        }
        defer { freeaddrinfo(head) }

        var sawAddress = false
        var current: UnsafeMutablePointer<addrinfo>? = head
        while let info = current {
            sawAddress = true
            switch info.pointee.ai_family {
            case AF_INET:
                let ipv4 = info.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                }
                if !isPublicIPv4(ipv4) { return false }
            case AF_INET6:
                let ipv6 = info.pointee.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    $0.pointee.sin6_addr
                }
                if !isPublicIPv6(ipv6) { return false }
            default:
                return false
            }
            current = info.pointee.ai_next
        }
        return sawAddress
    }

    private static func makeConfiguration(
        timeout: TimeInterval,
        resourceTimeout: TimeInterval?
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = resourceTimeout ?? timeout
        return config
    }

    private static func normalizedHost(_ rawHost: String?) -> String? {
        guard var host = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else { return nil }
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host.isEmpty ? nil : host
    }

    private static func isBlockedHostname(_ host: String) -> Bool {
        host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host.hasSuffix(".home.arpa")
    }

    private static func isPublicIPv4(_ ip: UInt32) -> Bool {
        if (ip & 0xFF00_0000) == 0x0000_0000 { return false } // 0.0.0.0/8
        if (ip & 0xFF00_0000) == 0x0A00_0000 { return false } // 10.0.0.0/8
        if (ip & 0xFFC0_0000) == 0x6440_0000 { return false } // 100.64.0.0/10 (CGNAT)
        if (ip & 0xFF00_0000) == 0x7F00_0000 { return false } // 127.0.0.0/8
        if (ip & 0xFFFF_0000) == 0xA9FE_0000 { return false } // 169.254.0.0/16 (link-local/IMDS)
        if (ip & 0xFFF0_0000) == 0xAC10_0000 { return false } // 172.16.0.0/12
        if (ip & 0xFFFF_FF00) == 0xC000_0000 { return false } // 192.0.0.0/24
        if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return false } // 192.168.0.0/16
        if (ip & 0xFFFE_0000) == 0xC612_0000 { return false } // 198.18.0.0/15
        if ip >= 0xE000_0000 { return false }                 // 224.0.0.0/4 multicast + 240/4 reserved
        return true
    }

    private static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        let b = withUnsafeBytes(of: addr) { Array($0) }
        guard b.count == 16 else { return false }
        let prefixZero10 = b[0..<10].allSatisfy { $0 == 0 }
        if prefixZero10 && b[10] == 0xFF && b[11] == 0xFF {
            // ::ffff:0:0/96 IPv4-mapped IPv6
            return isPublicIPv4(ipv4(from: b, at: 12))
        }
        if prefixZero10 && b[10] == 0 && b[11] == 0 {
            // ::/96 unspecified, ::1 loopback, or deprecated IPv4-compatible
            if b[12] == 0 && b[13] == 0 && b[14] == 0 && (b[15] == 0 || b[15] == 1) {
                return false
            }
            return isPublicIPv4(ipv4(from: b, at: 12))
        }
        if b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B {
            if b[4] == 0x00 && b[5] == 0x01 {
                return false // 64:ff9b:1::/48 local-use NAT64
            }
            if b[4..<12].allSatisfy({ $0 == 0 }) {
                return isPublicIPv4(ipv4(from: b, at: 12)) // 64:ff9b::/96 NAT64
            }
        }
        if b[0] == 0x20 && b[1] == 0x02 {
            // 2002::/16 6to4 embedding IPv4
            return isPublicIPv4(ipv4(from: b, at: 2))
        }
        if (b[0] & 0xFE) == 0xFC { return false }                // fc00::/7 ULA
        if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return false } // fe80::/10 link-local
        if b[0] == 0xFF { return false }                          // ff00::/8 multicast
        return true
    }

    private static func ipv4(from bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
        let allowedHostsSuffixes: [String]?

        init(allowedHostsSuffixes: [String]?) {
            self.allowedHostsSuffixes = allowedHostsSuffixes
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let target = request.url,
                  EphemeralHTTP.isPublicHTTPURL(target, allowedHostsSuffixes: allowedHostsSuffixes),
                  let host = target.host,
                  EphemeralHTTP.resolvesToPublicIP(host)
            else {
                task.cancel()
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    private final class BoundedDataDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let maxBytes: Int
        private let allowedHostsSuffixes: [String]?
        private let lock = NSLock()
        private var data = Data()
        private var httpResponse: HTTPURLResponse?
        private var continuation: CheckedContinuation<(Data, HTTPURLResponse), any Error>?
        private var finished = false
        private var failure: (any Error)?

        init(maxBytes: Int, allowedHostsSuffixes: [String]?) {
            self.maxBytes = maxBytes
            self.allowedHostsSuffixes = allowedHostsSuffixes
        }

        func start(
            task: URLSessionDataTask,
            continuation: CheckedContinuation<(Data, HTTPURLResponse), any Error>
        ) {
            lock.withLock {
                self.continuation = continuation
            }
            task.resume()
        }

        private func finish(_ result: Result<(Data, HTTPURLResponse), any Error>) {
            let cont: CheckedContinuation<(Data, HTTPURLResponse), any Error>? = lock.withLock {
                guard !finished else { return nil }
                finished = true
                let c = continuation
                continuation = nil
                return c
            }
            cont?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let target = request.url,
                  EphemeralHTTP.isPublicHTTPURL(target, allowedHostsSuffixes: allowedHostsSuffixes),
                  let host = target.host,
                  EphemeralHTTP.resolvesToPublicIP(host)
            else {
                let err = EphemeralHTTP.isAllowedHost(request.url?.host, allowedHostsSuffixes: allowedHostsSuffixes)
                    ? Failure.blockedURL
                    : Failure.disallowedHost
                lock.withLock {
                    if failure == nil { failure = err }
                }
                task.cancel()
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                lock.withLock { if failure == nil { failure = Failure.badStatus(0) } }
                completionHandler(.cancel)
                return
            }
            guard (200...299).contains(http.statusCode) else {
                lock.withLock { if failure == nil { failure = Failure.badStatus(http.statusCode) } }
                completionHandler(.cancel)
                return
            }
            if http.expectedContentLength > Int64(maxBytes) {
                lock.withLock { if failure == nil { failure = Failure.responseTooLarge } }
                completionHandler(.cancel)
                return
            }
            lock.withLock {
                httpResponse = http
                if http.expectedContentLength > 0 && http.expectedContentLength <= Int64(maxBytes) {
                    data.reserveCapacity(Int(http.expectedContentLength))
                }
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let exceeded = lock.withLock { () -> Bool in
                if data.count + chunk.count > maxBytes {
                    if failure == nil { failure = Failure.responseTooLarge }
                    return true
                }
                data.append(chunk)
                return false
            }
            if exceeded {
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let snapshot = lock.withLock { (failure, data, httpResponse) }
            if let recorded = snapshot.0 {
                finish(.failure(recorded))
            } else if let error {
                finish(.failure(error))
            } else if let http = snapshot.2 {
                finish(.success((snapshot.1, http)))
            } else {
                finish(.failure(Failure.badStatus(0)))
            }
        }
    }
}

public enum URLSanitizer: Sendable {
    public struct SanitizeResult: Sendable, Equatable {
        public let originalURL: String
        public let cleanURL: String
        public let removedParameters: [String]
        public let wasUnwrapped: Bool

        public var hasModifications: Bool {
            !removedParameters.isEmpty || wasUnwrapped
        }
    }

    private static let trackingParams: Set<String> = [
        // Google Analytics & Marketing
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
        "utm_id", "utm_source_platform", "utm_creative_format", "utm_marketing_tactic",
        "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "_ga", "_gl",

        // Facebook / Meta / Instagram
        "fbclid", "fbadid", "igshid", "ig_rid",

        // Twitter / X
        "twclid",

        // Microsoft / Bing / Yahoo
        "msclkid", "yclid",

        // TikTok
        "tt_medium", "tt_content", "_r", "_t",

        // YouTube
        "si", "feature",

        // LinkedIn
        "li_fat_id", "trackingid",

        // Email / Automation (Hubspot, Mailchimp, Marketo, Vero)
        "_hsenc", "_hsmi", "hsctatracking", "mc_cid", "mc_eid", "mkt_tok", "vero_id", "vero_conv",

        // Amazon tracking
        "tag", "ref_", "pf_rd_r", "pf_rd_m", "pf_rd_t", "pf_rd_i", "pf_rd_p", "pf_rd_s",
        "pd_rd_r", "pd_rd_w", "pd_rd_wg",

        // General referral / tracking / session
        "ref", "ref_src", "ref_url", "source", "affiliate", "affiliate_id", "spm"
    ]

    public static func sanitize(_ urlString: String) -> SanitizeResult {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SanitizeResult(originalURL: urlString, cleanURL: urlString, removedParameters: [], wasUnwrapped: false)
        }

        var target = trimmed
        var wasUnwrapped = false

        if !target.lowercased().hasPrefix("http://") && !target.lowercased().hasPrefix("https://") {
            if let extracted = extractURL(from: target) {
                target = extracted
            } else if target.lowercased().hasPrefix("www.") {
                target = "https://" + target
            }
        }

        // 1. Unwrap common redirect wrappers (Google, Slack, Outlook)
        while let unwrapped = unwrapRedirect(target) {
            target = unwrapped
            wasUnwrapped = true
        }

        // 2. Parse URL components
        guard var components = URLComponents(string: target) else {
            return SanitizeResult(originalURL: urlString, cleanURL: target, removedParameters: [], wasUnwrapped: wasUnwrapped)
        }

        guard let queryItems = components.queryItems, !queryItems.isEmpty else {
            return SanitizeResult(originalURL: urlString, cleanURL: target, removedParameters: [], wasUnwrapped: wasUnwrapped)
        }

        var removed: [String] = []
        var retained: [URLQueryItem] = []

        for item in queryItems {
            let lowerKey = item.name.lowercased()
            if trackingParams.contains(lowerKey)
                || lowerKey.hasPrefix("utm_")
                || lowerKey.hasPrefix("ref_")
                || lowerKey.hasPrefix("pd_rd_")
                || lowerKey.hasPrefix("pf_rd_") {
                removed.append(item.name)
            } else {
                retained.append(item)
            }
        }

        components.queryItems = retained.isEmpty ? nil : retained
        let clean = components.string ?? target

        return SanitizeResult(
            originalURL: urlString,
            cleanURL: clean,
            removedParameters: removed,
            wasUnwrapped: wasUnwrapped
        )
    }

    public static func containsURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") {
            return true
        }
        return extractURL(from: trimmed) != nil
    }

    public static func extractURL(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") && trimmed.hasSuffix(">") {
            let inner = String(trimmed.dropFirst().dropLast())
            if inner.lowercased().hasPrefix("http://") || inner.lowercased().hasPrefix("https://") {
                return inner
            }
        }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            if let firstToken = trimmed.components(separatedBy: .whitespacesAndNewlines).first,
               URL(string: firstToken) != nil {
                return firstToken
            }
        }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector?.matches(
            in: trimmed, options: [], range: NSRange(location: 0, length: (trimmed as NSString).length))
        if let match = matches?.first, let range = Range(match.range, in: trimmed) {
            return String(trimmed[range])
        }
        return nil
    }

    private static func unwrapRedirect(_ urlString: String) -> String? {
        guard let components = URLComponents(string: urlString),
              let host = components.host?.lowercased() else { return nil }

        func isValidRedirectTarget(_ target: String) -> Bool {
            let lower = target.lowercased()
            return lower.hasPrefix("http://") || lower.hasPrefix("https://")
        }

        // Google Redirect: google.com/url?q=<target> or ?url=<target>
        if host.contains("google.") && components.path.hasSuffix("/url") {
            if let target = components.queryItems?.first(where: { $0.name == "q" || $0.name == "url" })?.value,
               !target.isEmpty, isValidRedirectTarget(target) {
                return target
            }
        }

        // Slack Redirect: slack-redir.net/link?url=<target>
        if host.contains("slack-redir.net") {
            if let target = components.queryItems?.first(where: { $0.name == "url" })?.value,
               !target.isEmpty, isValidRedirectTarget(target) {
                return target
            }
        }

        // Outlook SafeLinks: safelinks.protection.outlook.com/?url=<target>
        if host.contains("safelinks.protection.outlook.com") {
            if let target = components.queryItems?.first(where: { $0.name == "url" })?.value,
               !target.isEmpty, isValidRedirectTarget(target) {
                return target
            }
        }

        return nil
    }
}
