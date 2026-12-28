import AppKit
import Observation

@MainActor
final class UsageCounter {
    private enum Key {
        static let installation = "usageCount.installation"
        static let lastSuccess = "usageCount.lastSuccess"
        static let firstNotice = "usageCount.firstNotice"
        static let retry = "usageCount.retry"
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                    willPerformHTTPRedirection response: HTTPURLResponse,
                                    newRequest request: URLRequest,
                                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let settings: AppSettings
    private let defaults: UserDefaults
    private let notice: () -> Void
    private var pending: Task<Void, Never>?
    private var running = false

    init(settings: AppSettings, defaults: UserDefaults = .standard, notice: @escaping () -> Void) {
        self.settings = settings
        self.defaults = defaults
        self.notice = notice
    }

    func start() {
        guard !running, Bundle.main.bundleIdentifier == "com.sauravsz.szcast" else { return }
        running = true
        observePreference()
    }

    func stop() {
        running = false
        pending?.cancel()
        pending = nil
    }

    private func observePreference() {
        guard running else { return }
        let enabled = withObservationTracking { settings.usageCountEnabled } onChange: { [weak self] in
            Task { @MainActor in self?.observePreference() }
        }
        if !enabled {
            pending?.cancel()
            pending = nil
            defaults.removeObject(forKey: Key.installation)
            defaults.removeObject(forKey: Key.retry)
        }
    }

    // A background login launch alone is not an active installation.
    func recordUse() {
        let now = Date()
        guard running, settings.usageCountEnabled, pending == nil,
              UsageDay.isDue(now, lastSuccess: defaults.object(forKey: Key.lastSuccess) as? Int,
                             notBefore: defaults.object(forKey: Key.retry) as? Date) else { return }
        let first = defaults.object(forKey: Key.firstNotice) as? Date
        if first == nil {
            defaults.set(now, forKey: Key.firstNotice)
            notice()
        }
        let delay = min(300, max(0, (first ?? now).addingTimeInterval(300).timeIntervalSince(now)))
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            defer { if !Task.isCancelled { pending = nil } }
            guard !Task.isCancelled, running, settings.usageCountEnabled,
                  UsageDay.number(Date()) == UsageDay.number(now) else { return }
            let id = defaults.string(forKey: Key.installation).flatMap(UUID.init(uuidString:)) ?? UUID()
            defaults.set(id.uuidString, forKey: Key.installation)
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            defaults.set(Date().addingTimeInterval(3_600), forKey: Key.retry)
            for attempt in 0..<3 {
                if attempt > 0 {
                    do { try await Task.sleep(for: .seconds(attempt == 1 ? 60 : 600)) } catch { return }
                }
                guard running, !Task.isCancelled, settings.usageCountEnabled,
                      UsageDay.number(Date()) == UsageDay.number(now) else { return }
                if await Self.send(.init(installation: id, version: version)) {
                    guard running, !Task.isCancelled, settings.usageCountEnabled else { return }
                    defaults.set(UsageDay.number(now), forKey: Key.lastSuccess)
                    defaults.removeObject(forKey: Key.retry)
                    return
                }
            }
        }
    }

    private static func send(_ ping: UsageDay.Ping) async -> Bool {
        guard let url = URL(string: "https://szcast.vercel.app/api/usage"),
              let data = try? JSONEncoder().encode(ping) else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("szcast", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 204
        } catch { return false }
    }
}
