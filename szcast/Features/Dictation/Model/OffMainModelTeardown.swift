import Foundation

/// Single off-main authority for dropping heavy CoreML models, tokenizers, AVAudioEngine
/// instances, and VAD/diarizer handles on a serial `.utility` queue so `@MainActor` releases
/// and owner `deinit`s never stall the UI thread.
enum OffMainModelTeardown {
    private static let queue = DispatchQueue(
        label: "com.sauravsz.szcast.model-teardown",
        qos: .utility
    )

    private final class TransferBox<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /// Transfers sole ownership of an object to the serial teardown queue for off-main deallocation.
    static func release<T>(_ value: T?) {
        guard let value else { return }
        let box = TransferBox(value)
        queue.async {
            withExtendedLifetime(box.value) {}
        }
    }

    /// Queues synchronous cleanup work asynchronously on the dedicated teardown queue.
    static func run(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    /// Runs synchronous teardown work on the teardown queue and awaits completion.
    static func perform(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            queue.async {
                work()
                continuation.resume()
            }
        }
    }
}
