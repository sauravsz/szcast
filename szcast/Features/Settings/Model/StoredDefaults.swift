import Foundation

/// Safe `UserDefaults` scalar parsing shared across `AppSettings` and standalone test harnesses.
enum StoredDefaults {
    /// Parses integer defaults from plist `Int`, non-bool `NSNumber`, or `NSArgumentDomain` numeric strings.
    static func int(forKey key: String, in defaults: UserDefaults) -> Int? {
        guard let value = defaults.object(forKey: key) else { return nil }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number) else {
                return nil
            }
            return number.intValue
        }
        if let string = value as? String {
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    /// Parses unsigned 32-bit identifiers without trapping on negative or overflowing values.
    static func uint32(forKey key: String, in defaults: UserDefaults) -> UInt32? {
        guard let value = int(forKey: key, in: defaults) else { return nil }
        return UInt32(exactly: value)
    }

    /// Parses finite floating-point defaults from plist numbers or numeric strings, rejecting booleans.
    static func double(forKey key: String, in defaults: UserDefaults) -> Double? {
        guard let value = defaults.object(forKey: key) else { return nil }
        let parsed: Double?
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            parsed = number.doubleValue
        } else if let string = value as? String {
            parsed = Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            parsed = nil
        }
        guard let parsed, parsed.isFinite else { return nil }
        return parsed
    }

    static func clampedInt(
        forKey key: String, in defaults: UserDefaults, range: ClosedRange<Int>, fallback: Int
    ) -> Int {
        guard let value = int(forKey: key, in: defaults) else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    static func clampedDouble(
        forKey key: String, in defaults: UserDefaults, range: ClosedRange<Double>, fallback: Double,
        requirePositive: Bool = false
    ) -> Double {
        guard let value = double(forKey: key, in: defaults) else { return fallback }
        if requirePositive && value <= 0 { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
