import AppKit
import Carbon.HIToolbox
import Synchronization

private func completionTriggerCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let listener = Unmanaged<CompletionTriggerListener>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { listener.tapWasDisabled() }
        return Unmanaged.passUnretained(event)
    }

    let eventUserData = event.getIntegerValueField(.eventSourceUserData)
    if eventUserData == Paster.szcastEventTag || eventUserData == HyperKeyTap.syntheticTag {
        return Unmanaged.passUnretained(event)
    }

    let secureEventInputEnabled = IsSecureEventInputEnabled()
    let typeRaw = type.rawValue
    let flagsRaw = event.flags.rawValue
    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let text: String? = (type == .keyDown && !secureEventInputEnabled)
        ? completionUnicodeText(from: event)
        : nil

    MainActor.assumeIsolated {
        listener.processEvent(
            typeRaw: typeRaw,
            keyCode: keyCode,
            flagsRaw: flagsRaw,
            text: text,
            eventUserData: eventUserData,
            secureEventInputEnabled: secureEventInputEnabled)
    }
    return Unmanaged.passUnretained(event)
}

private func completionActiveTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<CompletionActiveTap.Session>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        session.reenable()
        return Unmanaged.passUnretained(event)
    }

    guard type == .keyDown else { return Unmanaged.passUnretained(event) }

    let eventUserData = event.getIntegerValueField(.eventSourceUserData)
    if eventUserData == Paster.szcastEventTag || eventUserData == HyperKeyTap.syntheticTag {
        return Unmanaged.passUnretained(event)
    }

    if IsSecureEventInputEnabled() {
        session.notifySecureInput()
        return Unmanaged.passUnretained(event)
    }

    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let flags = event.flags
    let text = completionUnicodeText(from: event)

    let action = session.route(
        keyCode: keyCode,
        text: text,
        hasCommand: flags.contains(.maskCommand),
        hasControl: flags.contains(.maskControl),
        hasOption: flags.contains(.maskAlternate))

    switch action {
    case .passThrough:
        return Unmanaged.passUnretained(event)
    case .passThroughAndDismiss:
        session.dispatch(action)
        return Unmanaged.passUnretained(event)
    default:
        session.dispatch(action)
        return nil
    }
}

private func completionUnicodeText(from event: CGEvent) -> String? {
    var length = 0
    var characters = [UniChar](repeating: 0, count: 16)
    event.keyboardGetUnicodeString(
        maxStringLength: characters.count,
        actualStringLength: &length,
        unicodeString: &characters)
    guard (1...characters.count).contains(length) else { return nil }
    return String(utf16CodeUnits: characters, count: length)
}

/// Lightweight listen-only tap watching for the completion trigger and outside clicks.
@MainActor
final class CompletionTriggerListener {
    var isPopupActive = false {
        didSet {
            if isPopupActive != oldValue {
                detector.reset()
            }
        }
    }

    var onTrigger: ((String) -> Void)?
    var onOutsideClick: ((CGPoint) -> Void)?
    var onTapDisabled: (() -> Void)?

    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var detector: CompletionTriggerDetector
    private var isStarted = false
    private let accessibilityTrusted: () -> Bool
    private let secureEventInputEnabled: () -> Bool
    private let isComposing: @MainActor () -> Bool
    private let now: () -> Date

    init(
        trigger: String = CompletionTriggerDetector.defaultTrigger,
        accessibilityTrusted: @escaping () -> Bool = AXIsProcessTrusted,
        secureEventInputEnabled: @escaping () -> Bool = IsSecureEventInputEnabled,
        isComposing: @escaping @MainActor () -> Bool = {
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
        },
        now: @escaping () -> Date = Date.init
    ) {
        self.detector = CompletionTriggerDetector(trigger: trigger)
        self.accessibilityTrusted = accessibilityTrusted
        self.secureEventInputEnabled = secureEventInputEnabled
        self.isComposing = isComposing
        self.now = now
    }

    isolated deinit {
        tearDownTap()
    }

    var currentTrigger: String {
        detector.trigger
    }

    var isRunning: Bool {
        guard let tapPort else { return false }
        return CGEvent.tapIsEnabled(tap: tapPort)
    }

    func updateTrigger(_ newTrigger: String) {
        detector.updateTrigger(newTrigger)
    }

    func resetBuffer() {
        detector.reset()
    }

    @discardableResult
    func start() -> Bool {
        isStarted = true
        detector.reset()
        guard accessibilityTrusted() else { return false }
        guard tapPort == nil else {
            if let tapPort {
                CGEvent.tapEnable(tap: tapPort, enable: true)
                return CGEvent.tapIsEnabled(tap: tapPort)
            }
            return false
        }
        return installTap()
    }

    func stop() {
        isStarted = false
        isPopupActive = false
        detector.reset()
        tearDownTap()
    }

    private func installTap() -> Bool {
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
        guard
            let port = CGEvent.tapCreate(
                tap: .cgAnnotatedSessionEventTap,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: mask,
                callback: completionTriggerCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }

        tapPort = port
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return CGEvent.tapIsEnabled(tap: port)
    }

    private func tearDownTap() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: false)
            CFMachPortInvalidate(tapPort)
            self.tapPort = nil
        }
    }

    fileprivate func tapWasDisabled() {
        detector.reset()
        onTapDisabled?()
        guard isStarted, accessibilityTrusted() else {
            tearDownTap()
            return
        }
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: true)
            if CGEvent.tapIsEnabled(tap: tapPort) {
                return
            }
        }
        tearDownTap()
        _ = installTap()
    }

    fileprivate func processEvent(
        typeRaw: UInt32,
        keyCode: Int,
        flagsRaw: UInt64,
        text: String?,
        eventUserData: Int64,
        secureEventInputEnabled: Bool
    ) {
        if eventUserData == Paster.szcastEventTag || eventUserData == HyperKeyTap.syntheticTag {
            return
        }

        let isMouseDown =
            typeRaw == CGEventType.leftMouseDown.rawValue
            || typeRaw == CGEventType.rightMouseDown.rawValue
            || typeRaw == CGEventType.otherMouseDown.rawValue

        if isPopupActive {
            if isMouseDown {
                onOutsideClick?(NSEvent.mouseLocation)
            }
            return
        }

        if isMouseDown {
            detector.reset()
            return
        }

        if secureEventInputEnabled || self.secureEventInputEnabled() {
            detector.reset()
            return
        }

        let isKeyDown = typeRaw == CGEventType.keyDown.rawValue
        let isFlagsChanged = typeRaw == CGEventType.flagsChanged.rawValue
        if isKeyDown && isComposing() {
            detector.reset()
            return
        }

        let flags = CGEventFlags(rawValue: flagsRaw)
        let input = CompletionTriggerDetector.classifyInput(
            text: text,
            isSynthetic: false,
            secureEventInputEnabled: false,
            isFlagsChanged: isFlagsChanged,
            isKeyDown: isKeyDown,
            hasCommandOrControl: flags.contains(.maskCommand) || flags.contains(.maskControl),
            isResetKey: Self.resetKeyCodes.contains(keyCode)
                || (keyCode == kVK_Delete && flags.contains(.maskAlternate)),
            isDeleteBackward: keyCode == kVK_Delete)

        if let triggered = detector.process(input, at: now()) {
            onTrigger?(triggered)
        }
    }

    private static let resetKeyCodes: Set<Int> = [
        kVK_Return,
        kVK_ANSI_KeypadEnter,
        kVK_Escape,
        kVK_Tab,
        kVK_LeftArrow,
        kVK_RightArrow,
        kVK_UpArrow,
        kVK_DownArrow,
        kVK_Home,
        kVK_End,
        kVK_PageUp,
        kVK_PageDown,
        kVK_ForwardDelete
    ]
}

/// Active event tap enabled strictly while the completion popup is visible.
@MainActor
final class CompletionActiveTap {
    struct RoutingState: Equatable, Sendable {
        var isTypingPath = false
        var isEmptyMode = true
        var detailFocused = false
        var rawQueryIsEmpty = true
        var spaceInsertsLiteral = false
    }

    private var onAction: @MainActor @Sendable (CompletionKeyAction) -> Void
    private var onSecureInputActivated: @MainActor @Sendable () -> Void
    private var routingState = RoutingState()
    private var session: Session?

    init(
        onAction: @escaping @MainActor @Sendable (CompletionKeyAction) -> Void = { _ in },
        onSecureInputActivated: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.onAction = onAction
        self.onSecureInputActivated = onSecureInputActivated
    }

    func setHandlers(
        onAction: @escaping @MainActor @Sendable (CompletionKeyAction) -> Void,
        onSecureInputActivated: @escaping @MainActor @Sendable () -> Void
    ) {
        self.onAction = onAction
        self.onSecureInputActivated = onSecureInputActivated
    }

    isolated deinit {
        session?.stop()
    }

    func updateRoutingState(_ routing: RoutingState) {
        routingState = routing
        session?.updateRouting(routing)
    }

    @discardableResult
    func enable() -> Bool {
        if let session, session.isActive {
            session.updateRouting(routingState)
            return true
        }
        let readySemaphore = DispatchSemaphore(value: 0)
        let session = Session(
            initialRouting: routingState,
            readySemaphore: readySemaphore,
            onAction: onAction,
            onSecureInputActivated: onSecureInputActivated)
        self.session = session
        let thread = Thread { session.run() }
        thread.name = "com.sauravsz.szcast.completion-active-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        // Wait briefly so fast keystrokes after the trigger don't leak into the target app.
        let waited = readySemaphore.wait(timeout: .now() + 0.08)
        if waited == .success, !session.isInstalled {
            self.session = nil
            return false
        }
        return true
    }

    func disable() {
        session?.stop()
        session = nil
    }

    fileprivate final class Session: Sendable {
        // Core Foundation permits cross-thread run-loop control; only the worker thread accesses the port.
        private struct Installation: @unchecked Sendable {
            let port: CFMachPort
            let runLoop: CFRunLoop
        }

        private struct State {
            var isActive = true
            var didInstall = false
            var routing: RoutingState
            var installation: Installation?
        }

        private let state: Mutex<State>
        private let readySemaphore: DispatchSemaphore?
        private let onAction: @MainActor @Sendable (CompletionKeyAction) -> Void
        private let onSecureInputActivated: @MainActor @Sendable () -> Void

        init(
            initialRouting: RoutingState,
            readySemaphore: DispatchSemaphore? = nil,
            onAction: @escaping @MainActor @Sendable (CompletionKeyAction) -> Void,
            onSecureInputActivated: @escaping @MainActor @Sendable () -> Void
        ) {
            self.state = Mutex(State(routing: initialRouting))
            self.readySemaphore = readySemaphore
            self.onAction = onAction
            self.onSecureInputActivated = onSecureInputActivated
        }

        var isActive: Bool {
            state.withLock { $0.isActive }
        }

        var isInstalled: Bool {
            state.withLock { $0.didInstall && $0.isActive }
        }

        func updateRouting(_ routing: RoutingState) {
            state.withLock { $0.routing = routing }
        }

        func stop() {
            state.withLock { state in
                state.isActive = false
                guard let runLoop = state.installation?.runLoop else { return }
                // A queued stop also handles closing before the worker thread enters CFRunLoopRun.
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                    CFRunLoopStop(CFRunLoopGetCurrent())
                }
                CFRunLoopWakeUp(runLoop)
            }
        }

        func run() {
            autoreleasepool {
                var signaled = false
                func signalReady() {
                    guard !signaled else { return }
                    signaled = true
                    readySemaphore?.signal()
                }
                defer {
                    signalReady()
                    state.withLock {
                        $0.isActive = false
                        $0.installation = nil
                    }
                }
                guard isActive,
                    let port = CGEvent.tapCreate(
                        tap: .cghidEventTap,
                        place: .headInsertEventTap,
                        options: .defaultTap,
                        eventsOfInterest: 1 << CGEventType.keyDown.rawValue,
                        callback: completionActiveTapCallback,
                        userInfo: Unmanaged.passUnretained(self).toOpaque())
                else { return }
                defer {
                    CGEvent.tapEnable(tap: port, enable: false)
                    CFMachPortInvalidate(port)
                }
                guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0),
                    let runLoop = CFRunLoopGetCurrent()
                else { return }
                CFRunLoopAddSource(runLoop, source, .defaultMode)
                defer { CFRunLoopRemoveSource(runLoop, source, .defaultMode) }
                let shouldRun = state.withLock { state in
                    guard state.isActive else { return false }
                    state.didInstall = true
                    state.installation = Installation(port: port, runLoop: runLoop)
                    return true
                }
                signalReady()
                guard shouldRun else { return }
                CFRunLoopRun()
            }
        }

        func reenable() {
            state.withLock { state in
                guard state.isActive, let port = state.installation?.port else { return }
                CGEvent.tapEnable(tap: port, enable: true)
            }
        }

        func route(
            keyCode: Int,
            text: String?,
            hasCommand: Bool,
            hasControl: Bool,
            hasOption: Bool
        ) -> CompletionKeyAction {
            let routing = state.withLock { state -> RoutingState? in
                guard state.isActive else { return nil }
                return state.routing
            }
            guard let routing else { return .passThrough }
            return CompletionKeyEvent.routeKey(
                keyCode: keyCode,
                text: text,
                hasCommand: hasCommand,
                hasControl: hasControl,
                hasOption: hasOption,
                isTypingPath: routing.isTypingPath,
                isEmptyMode: routing.isEmptyMode,
                detailFocused: routing.detailFocused,
                rawQueryIsEmpty: routing.rawQueryIsEmpty,
                spaceInsertsLiteral: routing.spaceInsertsLiteral)
        }

        func dispatch(_ action: CompletionKeyAction) {
            Task { @MainActor [weak self] in
                guard let self, isActive else { return }
                onAction(action)
            }
        }

        func notifySecureInput() {
            Task { @MainActor [weak self] in
                guard let self, isActive else { return }
                onSecureInputActivated()
            }
        }
    }
}
