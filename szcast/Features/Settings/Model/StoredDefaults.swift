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
}
