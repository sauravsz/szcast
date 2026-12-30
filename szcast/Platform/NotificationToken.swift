import Foundation

/// RAII handle for a block observation, so `removeObserver` can run in a nonisolated deinit.
final class NotificationToken {
    private let center: NotificationCenter
    private let token: any NSObjectProtocol

    init(_ token: any NSObjectProtocol, center: NotificationCenter) {
        self.token = token
        self.center = center
    }

    deinit {
        center.removeObserver(token)
    }
}

/// Cancellable, value-deduped `@Observable` tracker so callers stop firing on equal writes or teardown.
@MainActor
final class ObservationSubscription<Value: Equatable> {
    private var lastValue: Value?
    private var stopped = false
    private let read: @MainActor () -> Value
    private let onChange: @MainActor (Value) -> Void

    init(
        read: @escaping @MainActor () -> Value,
        onChange: @escaping @MainActor (Value) -> Void
    ) {
        self.read = read
        self.onChange = onChange
    }

    func start() {
        stopped = false
        arm()
    }

    func stop() {
        stopped = true
    }

    private func arm() {
        guard !stopped else { return }
        let value = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        let previous = lastValue
        lastValue = value
        guard let previous, previous != value else { return }
        onChange(value)
    }
}

/// Shared memory-pressure listener that invokes handlers on main when the OS warns or goes critical.
final class SystemMemoryPressureMonitor {
    private let source: DispatchSourceMemoryPressure

    init(handler: @escaping @MainActor @Sendable () -> Void) {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler {
            MainActor.assumeIsolated { handler() }
        }
        source.resume()
        self.source = source
    }

    deinit {
        source.cancel()
    }
}
