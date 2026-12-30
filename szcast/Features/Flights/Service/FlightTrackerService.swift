import Foundation
import Observation

@Observable
@MainActor
public final class FlightTrackerService {
    public static let shared = FlightTrackerService()

    public var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                latestKey = nil
                widgetKey = nil
                activeResult = nil
                widgetResult = nil
            }
        }
    }
    public private(set) var activeResult: FlightResult?
    public private(set) var widgetResult: FlightResult?
    private var widgetKey: String?
    @ObservationIgnored private var widgetInFlightKey: String?

    private var cache: [String: (result: FlightResult, timestamp: Date)] = [:]
    @ObservationIgnored private var inFlightQueries: Set<String> = []
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config)
    }()
    private var latestKey: String?
    private let cacheTTL: TimeInterval = 600 // 10 minutes

    public func parseFlightCode(from rawQuery: String) -> String? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if lower.hasPrefix("flight ") {
            let rest = trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces)
            let normalized = rest.replacingOccurrences(of: " ", with: "").uppercased()
            if isPlausibleFlightDesignator(normalized) {
                return normalized
            }
        }

        let normalized = trimmed.replacingOccurrences(of: " ", with: "").uppercased()
        if isPlausibleFlightDesignator(normalized) {
            return normalized
        }

        return nil
    }

    private func isPlausibleFlightDesignator(_ code: String) -> Bool {
        // Needs 2-3 characters (airline code) followed by 1-4 digits
        guard code.count >= 3 && code.count <= 8 else { return false }
        // Exclude pure numbers, hex 0x..., or common units like 10km, 500g
        if code.hasPrefix("0X") { return false }
        let letters = code.prefix(while: { $0.isLetter })
        let digits = code.dropFirst(letters.count)
        guard letters.count >= 2 && letters.count <= 3 else {
            // Also supports IATA like 6E502 where airline code has digit (e.g. 6E)
            let prefix2 = code.prefix(2)
            let rest = code.dropFirst(2)
            if prefix2.contains(where: { $0.isNumber }) && prefix2.contains(where: { $0.isLetter })
                && rest.allSatisfy({ $0.isNumber })
            {
                return true
            }
            return false
        }
        guard !digits.isEmpty && digits.allSatisfy({ $0.isNumber }) else { return false }
        return true
    }

    public func cachedFlight(query: String) -> FlightResult? {
        guard isEnabled, let flightCode = parseFlightCode(from: query) else { return nil }
        let key = flightCode.uppercased()
        if let cached = cache[key], Date().timeIntervalSince(cached.timestamp) < cacheTTL {
            return cached.result
        }
        return latestKey == key ? activeResult : nil
    }

    public func resolveFlight(query: String) -> FlightResult? {
        guard isEnabled, let flightCode = parseFlightCode(from: query) else {
            latestKey = nil
            activeResult = nil
            return nil
        }

        let key = flightCode.uppercased()
        if latestKey != key {
            latestKey = key
            activeResult = nil
        }
        if let cached = cache[key], Date().timeIntervalSince(cached.timestamp) < cacheTTL {
            activeResult = cached.result
            return cached.result
        }

        if !inFlightQueries.contains(key) {
            inFlightQueries.insert(key)
            Task {
                try? await Task.sleep(for: .milliseconds(180))
                guard isEnabled, latestKey == key, !Task.isCancelled else {
                    inFlightQueries.remove(key)
                    return
                }
                await fetchFlight(code: flightCode, key: key)
            }
        }

        return activeResult
    }

    public func resolveWidgetFlight(code rawCode: String) -> FlightResult? {
        guard isEnabled else {
            widgetResult = nil
            return nil
        }
        let normalized = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
        guard isPlausibleFlightDesignator(normalized) else {
            widgetKey = nil
            widgetResult = nil
            return nil
        }
        if widgetKey != normalized {
            widgetKey = normalized
            widgetResult = nil
        }
        if let cached = cache[normalized], Date().timeIntervalSince(cached.timestamp) < cacheTTL {
            widgetResult = cached.result
            return cached.result
        }
        if widgetInFlightKey != normalized {
            widgetInFlightKey = normalized
            Task {
                await refreshWidgetFlight(code: normalized)
            }
        }
        return widgetResult
    }

    private func refreshWidgetFlight(code: String) async {
        defer {
            if widgetInFlightKey == code { widgetInFlightKey = nil }
        }
        if let result = await fetchFlightResult(code: code), widgetKey == code {
            widgetResult = result
        }
    }

    private func fetchFlight(code: String, key: String) async {
        defer { inFlightQueries.remove(key) }
        if let result = await fetchFlightResult(code: code), latestKey == key {
            activeResult = result
        }
    }

    private func fetchFlightResult(code: String) async -> FlightResult? {
        let key = code.uppercased()

        var components = URLComponents(string: "https://www.flightradar24.com/v1/search/web/find")
        components?.queryItems = [
            URLQueryItem(name: "query", value: code),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let url = components?.url else {
            return nil
        }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]],
                  let first = results.first else {
                return nil
            }

            let detail = first["detail"] as? [String: Any]
            let flightNum = (first["label"] as? String) ?? code
            let airlineName = (detail?["operator"] as? String) ?? "Airline"

            let originDict = detail?["origin"] as? [String: Any]
            let destDict = detail?["destination"] as? [String: Any]

            let originCode = (originDict?["code"] as? String) ?? "DEP"
            let originCity = (originDict?["city"] as? String) ?? originCode

            let destCode = (destDict?["code"] as? String) ?? "ARR"
            let destCity = (destDict?["city"] as? String) ?? destCode

            let schedule = detail?["schedule"] as? [String: Any]
            let depTime = (schedule?["departure"] as? String) ?? "Scheduled"
            let arrTime = (schedule?["arrival"] as? String) ?? "Scheduled"

            let statusText = (detail?["status"] as? String) ?? "Active"
            let status: FlightStatus
            if statusText.localizedCaseInsensitiveContains("land") {
                status = .landed
            } else if statusText.localizedCaseInsensitiveContains("delay") {
                status = .delayed
            } else if statusText.localizedCaseInsensitiveContains("cancel") {
                status = .cancelled
            } else if statusText.localizedCaseInsensitiveContains("en route")
                || statusText.localizedCaseInsensitiveContains("air")
            {
                status = .active
            } else {
                status = .scheduled
            }

            let result = FlightResult(
                flightNumber: flightNum,
                airlineName: airlineName,
                departureAirport: originCode,
                departureCity: originCity,
                departureTime: depTime,
                arrivalAirport: destCode,
                arrivalCity: destCity,
                arrivalTime: arrTime,
                status: status,
                statusDetail: statusText,
                progressPercent: status == .active ? 0.5 : (status == .landed ? 1.0 : 0.0)
            )

            if cache.count >= 50 {
                let oldest = cache.sorted { $0.value.timestamp < $1.value.timestamp }.prefix(10)
                for entry in oldest {
                    cache.removeValue(forKey: entry.key)
                }
            }
            cache[key] = (result, Date())
            return result
        } catch {
            return nil
        }
    }
}
