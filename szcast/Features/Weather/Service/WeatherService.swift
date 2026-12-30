import Foundation
import Observation

@Observable
@MainActor
public final class WeatherService {
    public static let shared = WeatherService()

    public private(set) var activeResult: WeatherResult?
    public var useFahrenheit: Bool = false {
        didSet {
            if var current = activeResult {
                current.isFahrenheit = useFahrenheit
                activeResult = current
            }
            if var widget = widgetResult {
                widget.isFahrenheit = useFahrenheit
                widgetResult = widget
            }
        }
    }
    public private(set) var widgetResult: WeatherResult?
    public private(set) var widgetMissingLocation: Bool = false
    private var widgetLastLocationKey: String?
    @ObservationIgnored private var widgetInFlightKey: String?

    private var cache: [String: (result: WeatherResult, timestamp: Date)] = [:]
    @ObservationIgnored private var inFlightQueries: Set<String> = []
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config)
    }()
    private var latestKey: String?
    private let cacheTTL: TimeInterval = 900 // 15 minutes

    public func parseLocation(from rawQuery: String) -> String? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count >= 3 else { return nil }

        let prefixes = [
            "weather in ", "weather for ", "weather at ", "weather of ", "weather ",
            "temperature in ", "temperature for ", "temperature at ", "temperature of ", "temp in ", "temp for ",
            "forecast in ", "forecast for ", "forecast at "
        ]

        for prefix in prefixes where trimmed.hasPrefix(prefix) {
            let loc = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            if !loc.isEmpty && !loc.contains(" to ") && !loc.contains(" from ") {
                return loc
            }
        }

        let suffixes = [" weather", " temperature", " forecast"]
        for suffix in suffixes where trimmed.hasSuffix(suffix) {
            let loc = trimmed.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            if !loc.isEmpty && !loc.contains(" to ") && !loc.contains(" from ") {
                return loc
            }
        }

        return nil
    }

    public func cachedWeather(query: String) -> WeatherResult? {
        guard let location = parseLocation(from: query) else { return nil }
        let key = location.lowercased()
        if let cached = cache[key], Date().timeIntervalSince(cached.timestamp) < cacheTTL {
            var res = cached.result
            res.isFahrenheit = useFahrenheit
            return res
        }
        guard latestKey == key, var res = activeResult else { return nil }
        res.isFahrenheit = useFahrenheit
        return res
    }

    public func resolveWeather(query: String) -> WeatherResult? {
        guard let location = parseLocation(from: query) else {
            latestKey = nil
            activeResult = nil
            return nil
        }

        let key = location.lowercased()
        if latestKey != key {
            latestKey = key
            activeResult = nil
        }
        if let cached = cache[key], Date().timeIntervalSince(cached.timestamp) < cacheTTL {
            var res = cached.result
            res.isFahrenheit = useFahrenheit
            activeResult = res
            return res
        }

        if !inFlightQueries.contains(key) {
            inFlightQueries.insert(key)
            Task {
                try? await Task.sleep(for: .milliseconds(180))
                guard latestKey == key, !Task.isCancelled else {
                    inFlightQueries.remove(key)
                    return
                }
                await fetchWeather(for: location, key: key)
            }
        }

        return activeResult
    }

    public func resolveWidgetWeather(defaultCity: String) -> WeatherResult? {
        let city = defaultCity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !city.isEmpty else {
            widgetLastLocationKey = nil
            widgetResult = nil
            widgetMissingLocation = true
            return nil
        }
        widgetMissingLocation = false
        let key = city.lowercased()
        if widgetLastLocationKey != key {
            widgetLastLocationKey = key
            widgetResult = nil
        }
        if let cached = cache[key], Date().timeIntervalSince(cached.timestamp) < cacheTTL {
            var res = cached.result
            res.isFahrenheit = useFahrenheit
            widgetResult = res
            return res
        }
        if widgetInFlightKey != key {
            widgetInFlightKey = key
            Task {
                await refreshWidgetWeather(location: city, key: key)
            }
        }
        return widgetResult
    }

    private func refreshWidgetWeather(location: String, key: String) async {
        defer {
            if widgetInFlightKey == key { widgetInFlightKey = nil }
        }
        if let result = await fetchWeatherResult(for: location, key: key), widgetLastLocationKey == key {
            widgetResult = result
        }
    }

    private func fetchWeather(for location: String, key: String) async {
        defer { inFlightQueries.remove(key) }
        if let result = await fetchWeatherResult(for: location, key: key), latestKey == key {
            activeResult = result
        }
    }

    private func fetchWeatherResult(for location: String, key: String) async -> WeatherResult? {
        var geoComponents = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        geoComponents?.queryItems = [
            URLQueryItem(name: "name", value: location),
            URLQueryItem(name: "count", value: "1")
        ]
        guard let geoURL = geoComponents?.url else {
            return nil
        }

        do {
            let (geoData, geoResp) = try await session.data(from: geoURL)
            guard let geoHttp = geoResp as? HTTPURLResponse,
                  (200...299).contains(geoHttp.statusCode),
                  let geoJson = try JSONSerialization.jsonObject(with: geoData) as? [String: Any],
                  let results = geoJson["results"] as? [[String: Any]],
                  let first = results.first,
                  let lat = first["latitude"] as? Double,
                  let lon = first["longitude"] as? Double else {
                return nil
            }

            let cityName = (first["name"] as? String) ?? location.capitalized
            let country = (first["country_code"] as? String) ?? ""
            let displayName = country.isEmpty ? cityName : "\(cityName), \(country)"

            let forecastURLString = "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m&hourly=temperature_2m,weather_code&daily=temperature_2m_max,temperature_2m_min&timezone=auto"

            guard let forecastURL = URL(string: forecastURLString) else { return nil }
            let (forecastData, forecastResp) = try await session.data(from: forecastURL)
            guard let forecastHttp = forecastResp as? HTTPURLResponse,
                  (200...299).contains(forecastHttp.statusCode),
                  let forecastJson = try JSONSerialization.jsonObject(with: forecastData) as? [String: Any],
                  let current = forecastJson["current"] as? [String: Any],
                  let currentTemp = current["temperature_2m"] as? Double else {
                return nil
            }
            let apparentTemp = (current["apparent_temperature"] as? Double) ?? currentTemp
            let weatherCode = (current["weather_code"] as? Int) ?? 0
            let humidity = (current["relative_humidity_2m"] as? Int) ?? 0
            let windSpeed = (current["wind_speed_10m"] as? Double) ?? 0.0

            var highTemp = currentTemp
            var lowTemp = currentTemp
            if let daily = forecastJson["daily"] as? [String: Any],
               let highs = daily["temperature_2m_max"] as? [Double],
               let lows = daily["temperature_2m_min"] as? [Double] {
                highTemp = highs.first ?? currentTemp
                lowTemp = lows.first ?? currentTemp
            }

            var hourlyForecasts: [WeatherHourly] = []
            if let hourly = forecastJson["hourly"] as? [String: Any],
               let times = hourly["time"] as? [String],
               let temps = hourly["temperature_2m"] as? [Double],
               let codes = hourly["weather_code"] as? [Int] {
                let count = min(times.count, min(temps.count, codes.count))
                let takeCount = min(5, count)
                for i in 0..<takeCount {
                    let timeStr = times[i]
                    let hourPart = timeStr.split(separator: "T").last.map(String.init) ?? "+\(i + 1)h"
                    let shortHour = String(hourPart.prefix(5))
                    let symbol = weatherCodeToSymbol(codes[i])
                    hourlyForecasts.append(WeatherHourly(time: shortHour, temperature: temps[i], symbol: symbol))
                }
            }

            let (condition, symbol) = Self.weatherCodeInfo(weatherCode)

            let result = WeatherResult(
                locationName: displayName,
                currentTemp: currentTemp,
                apparentTemp: apparentTemp,
                conditionText: condition,
                symbolName: symbol,
                highTemp: highTemp,
                lowTemp: lowTemp,
                humidity: humidity,
                windSpeed: windSpeed,
                hourly: hourlyForecasts,
                isFahrenheit: useFahrenheit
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

    public static func weatherCodeInfo(_ code: Int) -> (condition: String, symbol: String) {
        switch code {
        case 0:
            return ("Clear Sky", "sun.max.fill")
        case 1:
            return ("Mainly Clear", "sun.max.fill")
        case 2:
            return ("Partly Cloudy", "cloud.sun.fill")
        case 3:
            return ("Overcast", "cloud.fill")
        case 45, 48:
            return ("Fog", "cloud.fog.fill")
        case 51, 53, 55:
            return ("Drizzle", "cloud.drizzle.fill")
        case 56, 57:
            return ("Freezing Drizzle", "cloud.sleet.fill")
        case 61, 63, 65:
            return ("Rain", "cloud.rain.fill")
        case 66, 67:
            return ("Freezing Rain", "cloud.sleet.fill")
        case 71, 73, 75, 77:
            return ("Snow", "cloud.snow.fill")
        case 80, 81, 82:
            return ("Rain Showers", "cloud.heavyrain.fill")
        case 85, 86:
            return ("Snow Showers", "cloud.snow.fill")
        case 95:
            return ("Thunderstorm", "cloud.bolt.fill")
        case 96, 99:
            return ("Hail Thunderstorm", "cloud.bolt.rain.fill")
        default:
            return ("Fair", "cloud.sun.fill")
        }
    }

    private func weatherCodeToSymbol(_ code: Int) -> String {
        Self.weatherCodeInfo(code).symbol
    }
}
