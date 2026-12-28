import Foundation

enum UsageDay {
    static func number(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 86_400)) }

    static func isDue(_ date: Date, lastSuccess: Int?, notBefore: Date?) -> Bool {
        guard lastSuccess != number(date) else { return false }
        return notBefore.map { date >= $0 } ?? true
    }

    struct Ping: Encodable, Sendable {
        let installation: UUID
        let version: String
    }
}
