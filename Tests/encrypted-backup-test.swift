import Foundation

@main
struct EncryptedBackupTest {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fixture = EncryptedBackup(
            version: "test", created: now, configuration: Data("synthetic configuration".utf8),
            snippets: ["Sample line", "बैकअप"])
        let code = EncryptedBackup.newCode()
        let recipient = try EncryptedBackup.recipient(for: code)
        let first = try fixture.seal(to: recipient)
        let second = try fixture.seal(to: recipient)
        precondition(first != second && first.range(of: fixture.configuration) == nil)
        let recovered = try EncryptedBackup.open(first, code: " \(code)\n")
        precondition(recovered == fixture)
        precondition((try? EncryptedBackup.open(first, code: EncryptedBackup.newCode())) == nil)
        precondition((try? EncryptedBackup.open(first, code: "bad")) == nil)
        precondition((try? EncryptedBackup.open(first.dropLast(), code: code)) == nil)
        for offset in [0, 24, first.count - 1] {
            var changed = first
            changed[offset] ^= 1
            precondition((try? EncryptedBackup.open(changed, code: code)) == nil)
        }
        var schedule = BackupSchedule(folder: URL(filePath: "/example"), bookmark: Data(), recipient: recipient)
        precondition(!schedule.due(at: now))
        schedule.frequency = .daily
        precondition(schedule.due(at: now))
        schedule.keep = 2
        let ids = [UUID(), UUID(), UUID()]
        precondition(schedule.record(ids[0], at: now).isEmpty)
        precondition(!schedule.due(at: now.addingTimeInterval(86_399)))
        precondition(schedule.due(at: now.addingTimeInterval(86_400)))
        schedule.frequency = .weekly
        precondition(!schedule.due(at: now.addingTimeInterval(604_799)))
        precondition(schedule.due(at: now.addingTimeInterval(604_800)))
        precondition(schedule.record(ids[1], at: now).isEmpty)
        precondition(schedule.record(ids[2], at: now) == [ids[0]])
        precondition(schedule.files == Array(ids.suffix(2)))
        let persisted = try JSONEncoder().encode(schedule)
        precondition(persisted.range(of: Data(code.utf8)) == nil)
        let restored = try JSONDecoder().decode(BackupSchedule.self, from: persisted)
        precondition(restored == schedule)
        print("Encrypted backup: round trip, corruption, schedule and retention passed")
    }
}
