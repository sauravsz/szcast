import Darwin
import Foundation

@main
struct DictationServerIdentityTest {
    static func main() throws {
        let port = 51143
        let pid: pid_t = getpid() == 401 ? 402 : 401
        let uid = geteuid()
        let saved = DictationServerIdentity(
            pid: pid, uid: uid, startedSeconds: 100, startedMicroseconds: 30,
            executable: "/example/szcast.app/Contents/Resources/llama-server", port: port
        )
        let data = try JSONEncoder().encode(saved)
        let restored = try JSONDecoder().decode(DictationServerIdentity.self, from: data)
        precondition(restored.matchesOrphan(saved, parent: 1, owner: uid, on: port))
        precondition(!restored.matchesOrphan(saved, parent: 20, owner: uid, on: port))
        precondition(!restored.matchesOrphan(saved, parent: 1, owner: uid &+ 1, on: port))
        precondition(!restored.matchesOrphan(saved, parent: 1, owner: uid, on: port + 1))

        let changes: [(String, Any)] = [
            ("pid", pid + 1), ("uid", uid &+ 1), ("startedSeconds", 101), ("startedMicroseconds", 31),
            ("executable", "/other/llama-server"), ("port", port + 1)
        ]
        for (key, value) in changes {
            guard var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                preconditionFailure("Expected a server record")
            }
            fields[key] = value
            let changed = try JSONSerialization.data(withJSONObject: fields)
            let current = try JSONDecoder().decode(DictationServerIdentity.self, from: changed)
            precondition(!restored.matchesOrphan(current, parent: 1, owner: uid, on: port), key)
        }
        print("Dictation server ownership: 10 checks passed")
    }
}
