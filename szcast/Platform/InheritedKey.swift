@MainActor
enum InheritedKey {
    /// Prevents ordering out a non-activating panel from handing key status to another panel.
    static var isRefused = false

    static func suppress(_ body: () -> Void) {
        let previous = isRefused
        isRefused = true
        defer { isRefused = previous }
        body()
    }
}
