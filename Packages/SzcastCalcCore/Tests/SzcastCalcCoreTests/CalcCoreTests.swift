import Foundation
import SzcastCalcCore
import Testing

@Suite("SzcastCalcCore")
struct CalcCoreTests {
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let fixedNow = Date(timeIntervalSince1970: 1_763_208_000)  // 2025-11-15T12:00:00Z

    private static let sampleRates = CurrencyRates(
        base: "USD",
        rates: [
            "USD": 1.0,
            "EUR": 0.9,
            "INR": 84.0,
            "BTC": 0.00001
        ],
        fetchedAt: fixedNow
    )

    private func evaluate(
        _ query: String,
        rates: CurrencyRates? = sampleRates,
        format: CalcNumberFormat = .english
    ) -> CalcResult? {
        CalcEngine.evaluate(
            query,
            now: Self.fixedNow,
            calendar: Self.utcCalendar,
            rates: rates,
            format: format
        )
    }

    private func display(_ query: String, rates: CurrencyRates? = sampleRates, format: CalcNumberFormat = .english) -> String? {
        guard case .value(let display, _) = evaluate(query, rates: rates, format: format)?.payload else {
            return nil
        }
        return display
    }

    private func copyText(_ query: String, rates: CurrencyRates? = sampleRates) -> String? {
        guard case .value(_, let copyText) = evaluate(query, rates: rates)?.payload else {
            return nil
        }
        return copyText
    }

    @Test("Core arithmetic, precedence, radices, and partial expressions")
    func arithmetic() {
        #expect(display("2+2") == "4")
        #expect(display("2^3^2") == "512")
        #expect(display("-2^2") == "-4")
        #expect(display("5!") == "120")
        #expect(display("3!!") == "720")
        #expect(display("10k + 500") == "10,500")
        #expect(copyText("13 million") == "13000000")
        #expect(display("1/3") == "0.3333333333")
        #expect(display("0xff") == "255")
        #expect(display("255 to hex") == "0xFF")
        #expect(evaluate("10k +")?.expression == "10k +")
        #expect(evaluate("million") == nil)
        #expect(evaluate(String(repeating: "1+", count: 128) + "1") == nil)
    }

    @Test("Unit conversions, compound outputs, and dimension mismatch errors")
    func units() {
        #expect(display("100 km/h to mph") == "62.13711922 mph")
        #expect(display("1µs to ns") == "1,000 ns")
        #expect(display("1 W in dBm") == "30 dBm")
        #expect(copyText("24px to px") == "24px")
        if case .error(let message) = evaluate("10 usd to kg")?.payload {
            #expect(message.contains("Cannot convert"))
        } else {
            Issue.record("Expected dimension mismatch error")
        }
    }

    @Test("Percentages and stepped rounding")
    func percentagesAndRounding() {
        #expect(display("10% of 2 million") == "200,000")
        #expect(display("3.3 to nearest quarter") == "3.25")
        #expect(display("1.71 to nearest eighth") == "1.75")
        #expect(display("3.14159 to nearest hundredth") == "3.14")
    }

    @Test("Dates, time zones, and country zone table validity")
    func datesAndTimeZones() {
        let tomorrow = evaluate("tomorrow")
        #expect(tomorrow != nil)
        #expect(tomorrow?.canChain == false)

        let zone = evaluate("5pm ldn in sf")
        #expect(zone != nil)
        #expect(zone?.canChain == false)

        #expect(CountryZoneData.zones.values.allSatisfy { TimeZone(identifier: $0) != nil })
    }

    @Test("Currency data invariants, feed decoding, satoshi cross-rate, and offline errors")
    func currencyAndFeed() throws {
        #expect(CurrencyData.all.count >= 150)
        #expect(CurrencyData.signs.count >= 20)
        #expect(CurrencyData.aliases.count >= 100)
        #expect(CurrencyData.all.allSatisfy { !CalcCurrency.cryptoCodes.contains($0.code) })
        #expect(CalcCurrency.cryptoCodes.contains(CalcCurrency.satoshi.code) == false)

        #expect(display("100 usd to eur") == "90.00 EUR")
        #expect(evaluate("100 usd to eur")?.isCurrency == true)
        let satsRate = try #require(Self.sampleRates.rate(for: "SATS"))
        #expect(abs(satsRate - 1000.0) < 1e-9)

        let coinless = CurrencyRates(base: "USD", rates: ["EUR": 0.9], fetchedAt: Self.fixedNow)
        #expect(!CurrencyFeed.pricesCoins(coinless))
        #expect(CurrencyFeed.pricesCoins(Self.sampleRates))

        let openApiJSON = Data(#"{"date":"2026-11-15","usd":{"eur":0.907,"btc":0.000015,"bad":-5}}"#.utf8)
        let openSnapshot = try CurrencyFeed.snapshot(openApi: openApiJSON, now: Self.fixedNow)
        #expect(openSnapshot.rates.rate(for: "USD") == 1.0)
        #expect(openSnapshot.rates.rate(for: "EUR") == 0.907)
        #expect(openSnapshot.rates.rate(for: "BTC") == 0.000015)
        #expect(openSnapshot.rates.rate(for: "BAD") == nil)
        #expect(openSnapshot.complete)
        #expect(CurrencyFeed.pricesCoins(openSnapshot.rates))

        let emptyOpenApi = Data(#"{"date":"2026-11-15","usd":{}}"#.utf8)
        #expect(throws: (any Error).self) {
            _ = try CurrencyFeed.snapshot(openApi: emptyOpenApi, now: Self.fixedNow)
        }

        if case .error(let message) = evaluate("100 usd to eur", rates: nil)?.payload {
            #expect(message.contains("unavailable"))
        } else {
            Issue.record("Expected offline currency error")
        }
    }

    @Test("Data transformers integrate SzcastURLCore URLSanitizer and CryptoKit hashes")
    func dataTransformers() {
        #expect(
            display("sha256 hello") == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        )
        #expect(display("md5 hello") == "5d41402abc4b2a76b9719d911017c592")
        #expect(display("base64 hello world") == "aGVsbG8gd29ybGQ=")
        #expect(display("base64 decode aGVsbG8gd29ybGQ=") == "hello world")
        #expect(display("urlencode hello world!") == "hello%20world%21")
        #expect(display("urldecode hello%20world%21") == "hello world!")

        let cleaned = CalcDataTransformers.evaluate(
            query: "cleanurl https://example.com?utm_source=twitter&utm_medium=social"
        )
        #expect(cleaned?.payload == .value(
            display: "Removed 2 tracking params: https://example.com",
            copyText: "https://example.com"
        ))
        #expect(cleaned?.canChain == false)

        let yt = evaluate("clean https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=12345")
        #expect(yt?.payload == .value(
            display: "Removed 1 tracking param: https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            copyText: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        ))
        #expect(display("sanitize https://example.com/item") == "Already clean: https://example.com/item")
    }

    @Test("Formatter and number format invariants hold across locales and non-ASCII text")
    func formattersAndNumberFormat() throws {
        #expect(CalcFormatter.grouped("1234567") == "1,234,567")
        #expect(CalcFormatter.grouped("€1234567") == "€1,234,567")
        #expect(CalcFormatter.grouped("₹1234567") == "₹1,234,567")
        #expect(CalcFormatter.grouped("1.5e+20") == "1.5e+20")
        #expect(CalcFormatter.copyText(-0.0) == "0")
        #expect(CalcFormatter.currency(0.0) == "0.00")
        #expect(CalcFormatter.currency(-1e-12) == "0.00")
        #expect(CalcFormatter.timespan(8700) == "2 hr 25 min")
        #expect(CalcFormatter.compoundFeetInches(5.5) == "5 feet 6 inches")

        #expect(CalcNumberFormat(decimalSeparator: ".", groupingSeparator: ",") == .english)
        #expect(CalcNumberFormat(decimalSeparator: "\u{066B}", groupingSeparator: "\u{066C}") == nil)

        let italian = try #require(CalcNumberFormat(decimalSeparator: ",", groupingSeparator: "."))
        #expect(italian.canonical("1.234,5") == "1234.5")
        #expect(italian.localized("1,234.5") == "1.234,5")
        #expect(italian.argumentSeparator == ";")

        let indian = try #require(CalcNumberFormat(
            decimalSeparator: ".",
            groupingSeparator: ",",
            primaryGrouping: 3,
            secondaryGrouping: 2
        ))
        #expect(indian.localized("2,000,000") == "20,00,000")
    }
}
