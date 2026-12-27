import Foundation

public enum AutoTypePolicy {
    public static func accepts(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf16.count <= 2_048,
            text.allSatisfy({ $0.utf16.count <= 16 }) else { return false }
        return !text.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
                || (0xF700...0xF8FF).contains($0.value)
        }
    }

    @MainActor
    public static func deliver(
        _ text: String, valid: () -> Bool, send: (String) -> Bool,
        pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(25)) }
    ) async -> Bool {
        guard accepts(text) else { return false }
        for character in text {
            do { try await pause() } catch { return false }
            guard !Task.isCancelled, valid(), send(String(character)) else { return false }
        }
        return true
    }
}
