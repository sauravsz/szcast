import Foundation

@main
struct UsageDayTest {
    static func main() throws {
        let today = Date(timeIntervalSince1970: 86_399)
        let tomorrow = today.addingTimeInterval(1)
        precondition(UsageDay.isDue(today, lastSuccess: nil, notBefore: nil))
        precondition(!UsageDay.isDue(today, lastSuccess: 0, notBefore: nil))
        precondition(UsageDay.isDue(tomorrow, lastSuccess: 0, notBefore: nil))
        precondition(!UsageDay.isDue(today, lastSuccess: nil, notBefore: tomorrow))
        let body = try JSONEncoder().encode(UsageDay.Ping(installation: UUID(), version: "2.0.5"))
        let json = try JSONDecoder().decode([String: String].self, from: body)
        precondition(Set(json.keys) == ["installation", "version"])
        print("PASS  Usage day and payload")
    }
}
