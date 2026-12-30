import AppKit
import Carbon.HIToolbox

/// C entry point: reduce to Sendable scalars, then cross in. Listen-only, so nothing changes.
private func modifierTapEventTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<ModifierTapMonitor>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { monitor.tapWasDisabled() }
        return Unmanaged.passUnretained(event)
    }

    // macOS follows a bare Globe release with key-down 179; it is not a separate key press.
    if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 179 {
        return Unmanaged.passUnretained(event)
    }
    let isFlagsChanged = type == .flagsChanged
    let flagsRaw = event.flags.rawValue
    let eventTimestamp = event.timestamp
    let keyCode =
        type == .keyDown || isFlagsChanged
        ? Int(event.getIntegerValueField(.keyboardEventKeycode)) : -1
    MainActor.assumeIsolated {
        monitor.process(
            isFlagsChanged: isFlagsChanged,
            flagsRaw: flagsRaw,
            keyCode: keyCode,
            timestamp: eventTimestamp
        )
    }
    return Unmanaged.passUnretained(event)
}

/// The listen-only modifier tap. See docs/features/hotkeys.md#modifier-only-shortcuts.
@MainActor
@Observable
final class ModifierTapMonitor: HealthCheckable {
    struct Installer: Sendable {
        let create: @Sendable (CGEventMask, CGEventTapCallBack, UnsafeMutableRawPointer) -> CFMachPort?
        let enable: @Sendable (CFMachPort, Bool) -> Void
        var isEnabled: @Sendable (CFMachPort) -> Bool = { CGEvent.tapIsEnabled(tap: $0) }

        static let session = Installer(
            create: { mask, callback, userInfo in
                CGEvent.tapCreate(
                    tap: .cgSessionEventTap,
                    // Appended, so `HyperKeyTap`'s rewrite lands first. See docs/features/hotkeys.md.
                    place: .tailAppendEventTap,
                    options: .listenOnly,
                    eventsOfInterest: mask,
                    callback: callback,
                    userInfo: userInfo)
            },
            enable: { port, value in
                CGEvent.tapEnable(tap: port, enable: value)
            })
    }

    /// True while something is bound and the tap can't be created; the recorder surfaces it.
    private(set) var needsAccessibility = false

    /// Fired on the tap's final release, so the key is up by the time the action runs.
    @ObservationIgnored var onTrigger: ((HotKeyBinding) -> Void)?
    @ObservationIgnored var onHoldPressed: (() -> Void)?
    @ObservationIgnored var onHoldReleased: (() -> Void)?
    @ObservationIgnored var onHoldCancelled: (() -> Void)?
    @ObservationIgnored var onHoldTap: (() -> Void)?
    @ObservationIgnored var onHoldDoubleTap: (() -> Void)?
    @ObservationIgnored var onSecondaryHoldPressed: (() -> Void)?
    @ObservationIgnored var onSecondaryHoldReleased: (() -> Void)?
    @ObservationIgnored var onSecondaryHoldCancelled: (() -> Void)?
    /// True when macOS reports Accessibility trusted but `CGEvent.tapCreate` keeps failing/disabling (#4532).
    private(set) var accessibilityStuck = false

    /// Set while a recorder captures, so editing a binding can't trigger it.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused, holding || holdingSecondary {
                releaseActiveHoldOnInterruption()
            }
            resetDetectors()
        }
    }

    private var bound: Set<HotKeyBinding> = []
    @ObservationIgnored private var doubleTapDetector = DoubleTapDetector()
    @ObservationIgnored private var modifierDetector = ModifierKeyDetector()
    @ObservationIgnored private var pendingSingle: Task<Void, Never>?
    @ObservationIgnored private var pendingHold: Task<Void, Never>?
    @ObservationIgnored private var pendingBinding: HotKeyBinding?
    private var globeDown = false
    private var holdKey: ModifierKey?
    private var holding = false
    private var holdStartedAt: TimeInterval = 0
    private var secondaryHoldKey: ModifierKey?
    private var holdingSecondary = false
    @ObservationIgnored private var nonHoldModifierTimestamps: [ModifierKey: TimeInterval] = [:]
    @ObservationIgnored private var staleGuardTask: Task<Void, Never>?
    @ObservationIgnored private var tapPort: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var sessionTokens: [NotificationToken] = []
    private var sessionActive = true
    private var loggedTapFailure = false
    private var trustedTapFailures = 0

    @ObservationIgnored private let installer: Installer
    @ObservationIgnored weak var healthTicker: HealthTicker?

    init(installer: Installer = .session) {
        self.installer = installer
    }

    // The tap holds an unretained `self`, so it must not outlive it.
    isolated deinit {
        tearDownTap()
    }

    func start() {
        installObserversIfNeeded()
        syncTapPresence()
    }

    /// Modifier-only bindings currently assigned; an empty set tears the tap down entirely.
    func update(bound: Set<HotKeyBinding>, holdKey: ModifierKey? = nil, secondaryHoldKey: ModifierKey? = nil) {
        guard bound != self.bound || holdKey != self.holdKey || secondaryHoldKey != self.secondaryHoldKey else {
            return
        }
        self.bound = bound
        self.holdKey = holdKey
        self.secondaryHoldKey = (secondaryHoldKey == holdKey) ? nil : secondaryHoldKey
        resetDetectors()
        syncTapPresence()
    }

    // MARK: - Detection

    fileprivate func process(isFlagsChanged: Bool, flagsRaw: UInt64, keyCode: Int, timestamp: UInt64) {
        guard !isPaused else { return }
        // Convert CGEvent.timestamp (monotonic ns) to systemUptime seconds so queue jitter never skews holds.
        let now = ModifierEventClock.uptime(forEventTimestamp: timestamp)
        let input: DoubleTapDetector.Input
        // Reconcile Globe state from live hardware flags so a missed keyUp never wedges Fn push-to-talk.
        let flags = CGEventFlags(rawValue: flagsRaw)
        if keyCode == kVK_Function { globeDown = flags.contains(.maskSecondaryFn) }
        if isFlagsChanged {
            let modifiers = Self.modifiers(in: flags)
            // Never cancel an active long hold just because another modifier key was brushed alongside holdKey.
            if holding, let holdKey {
                if !Self.isHoldKeyPhysicallyDown(holdKey: holdKey, flagsRaw: flagsRaw, globeDown: globeDown) {
                    finishHoldOnKeyRelease(isSecondary: false)
                }
                return
            }
            if holdingSecondary, let secondaryHoldKey {
                if !Self.isHoldKeyPhysicallyDown(holdKey: secondaryHoldKey, flagsRaw: flagsRaw, globeDown: globeDown) {
                    finishHoldOnKeyRelease(isSecondary: true)
                }
                return
            }

            let rawHeld = ModifierKey.held(in: flagsRaw, globeDown: globeDown)
            // Expire phantom modifiers left pressed by other apps or Secure Input (#5234).
            for existing in Array(nonHoldModifierTimestamps.keys) where !rawHeld.contains(existing) {
                nonHoldModifierTimestamps.removeValue(forKey: existing)
            }
            for current in rawHeld where current != holdKey && current != secondaryHoldKey {
                if nonHoldModifierTimestamps[current] == nil {
                    nonHoldModifierTimestamps[current] = now
                }
            }
            let effectiveHeld = Set(rawHeld.filter { key in
                if key == holdKey || key == secondaryHoldKey { return true }
                guard let downAt = nonHoldModifierTimestamps[key] else { return false }
                return (now - downAt) <= 2.5
            })
            if effectiveHeld.count == 1, let only = effectiveHeld.first,
               only == holdKey || only == secondaryHoldKey,
               modifierDetector.held.contains(where: { $0 != only && !effectiveHeld.contains($0) })
            {
                // Phantom modifier expired before this hold key press; clear prior stale state cleanly.
                modifierDetector.reconcileHeld([])
            }
            if !effectiveHeld.isEmpty {
                schedulePhantomModifierReconcile(at: now)
            }

            if let event = modifierDetector.handle(effectiveHeld, at: now) {
                handleModifier(event, at: now)
            }
            let effectiveModifiers = effectiveHeld.compactMap(\.modifier)
            input = .modifiers(
                Set(effectiveModifiers),
                hasOtherModifiers: effectiveHeld.contains(.globe) || (!modifiers.isEmpty && effectiveModifiers.isEmpty)
            )
            _ = modifiers
        } else {
            // Cancel silently if another key lands right after holdKey (e.g. Fn+Delete / Fn+Arrow).
            if holding, keyCode >= 0, now - holdStartedAt < 0.15 {
                modifierDetector.cancel()
                cancelPendingSingle()
                cancelHold()
                return
            }
            // While a push-to-talk hold is active, mouse clicks and unrelated keys must never abort dictation.
            if holding || holdingSecondary {
                return
            }
            modifierDetector.cancel()
            cancelPendingSingle()
            cancelHold()
            input = .otherInput
        }
        guard let modifier = doubleTapDetector.handle(input, at: now),
            bound.contains(.doubleTap(modifier))
        else { return }
        cancelPendingSingle()
        onTrigger?(.doubleTap(modifier))
    }

    private func handleModifier(_ event: ModifierKeyDetector.Event, at now: TimeInterval) {
        switch event {
        case .pressed(let key):
            if let holdKey, key == holdKey {
                // Start push-to-talk immediately on press; DictationCoordinator handles double-tap-to-lock.
                pendingHold?.cancel()
                pendingHold = nil
                cancelPendingSingle()
                holding = true
                holdStartedAt = now
                onHoldPressed?()
            } else if let secondaryHoldKey, key == secondaryHoldKey {
                pendingHold?.cancel()
                cancelPendingSingle()
                let hasTapBinding =
                    bound.contains(key.singleBinding)
                    || bound.contains(key.doubleBinding)
                let holdDelay: TimeInterval = hasTapBinding ? 0.18 : 0.11
                pendingHold = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(holdDelay))
                    guard !Task.isCancelled,
                          let self,
                          !isPaused,
                          sessionActive,
                          self.secondaryHoldKey == key,
                          !holding,
                          !holdingSecondary,
                          modifierDetector.held == [key]
                    else { return }
                    pendingHold = nil
                    holdingSecondary = true
                    onSecondaryHoldPressed?()
                }
            } else if key.singleBinding != pendingBinding {
                cancelPendingSingle()
            }
        case .released(let key, let doubleTap, let held):
            if key == holdKey {
                pendingHold?.cancel()
                pendingHold = nil
                if holding {
                    holding = false
                    onHoldReleased?()
                } else if !held {
                    if doubleTap {
                        onHoldDoubleTap?()
                    } else {
                        onHoldTap?()
                    }
                }
                return
            }
            if key == secondaryHoldKey {
                pendingHold?.cancel()
                pendingHold = nil
                if holdingSecondary {
                    holdingSecondary = false
                    onSecondaryHoldReleased?()
                }
                return
            }
            guard !held else { cancelPendingSingle(); return }
            if doubleTap, bound.contains(key.doubleBinding) {
                cancelPendingSingle()
                onTrigger?(key.doubleBinding)
            } else if bound.contains(key.singleBinding) {
                cancelPendingSingle()
                let hasDoubleTap =
                    bound.contains(key.doubleBinding)
                    || key.modifier.map { bound.contains(.doubleTap($0)) } == true
                guard hasDoubleTap else {
                    modifierDetector.cancel()
                    onTrigger?(key.singleBinding)
                    return
                }
                pendingBinding = key.singleBinding
                pendingSingle = Task { [weak self] in
                    try? await Task.sleep(for: ModifierKeyDetector.resolutionWindow)
                    guard !Task.isCancelled, let self else { return }
                    pendingSingle = nil
                    pendingBinding = nil
                    onTrigger?(key.singleBinding)
                }
            }
        case .cancelled:
            cancelPendingSingle()
            cancelHold()
        }
    }

    private func cancelPendingSingle() {
        pendingSingle?.cancel()
        pendingSingle = nil
        pendingBinding = nil
    }

    private func cancelHold() {
        pendingHold?.cancel()
        pendingHold = nil
        holdStartedAt = 0
        if holding {
            holding = false
            onHoldCancelled?()
        }
        if holdingSecondary {
            holdingSecondary = false
            onSecondaryHoldCancelled?()
        }
    }

    private func releaseActiveHoldOnInterruption() {
        pendingHold?.cancel()
        pendingHold = nil
        holdStartedAt = 0
        if holding {
            holding = false
            onHoldReleased?()
        }
        if holdingSecondary {
            holdingSecondary = false
            onSecondaryHoldReleased?()
        }
    }

    private func finishHoldOnKeyRelease(isSecondary: Bool) {
        pendingHold?.cancel()
        pendingHold = nil
        holdStartedAt = 0
        modifierDetector.reset()
        doubleTapDetector.reset()
        if isSecondary {
            guard holdingSecondary else { return }
            holdingSecondary = false
            onSecondaryHoldReleased?()
        } else {
            guard holding else { return }
            holding = false
            onHoldReleased?()
        }
    }

    private func schedulePhantomModifierReconcile(at pressedAt: TimeInterval) {
        staleGuardTask?.cancel()
        staleGuardTask = Task { [weak self] in
            // Re-read live hardware flags after the 0.25s tap window so any missed keyUp is cleared cleanly (#5234).
            try? await Task.sleep(for: .seconds(0.28))
            guard !Task.isCancelled, let self else { return }
            guard !self.holding, !self.holdingSecondary, !self.isPaused else { return }
            let liveRaw = CGEventSource.flagsState(.combinedSessionState).rawValue
            let flags = CGEventFlags(rawValue: liveRaw)
            let liveGlobe = flags.contains(.maskSecondaryFn)
            let liveKeys = ModifierKey.held(in: liveRaw, globeDown: liveGlobe)
            self.nonHoldModifierTimestamps = self.nonHoldModifierTimestamps.filter { key, _ in
                liveKeys.contains(key)
            }
            if liveKeys.isEmpty {
                self.globeDown = false
                self.modifierDetector.reconcileHeld([])
                self.doubleTapDetector.reconcileHeld([])
            }
            _ = pressedAt
        }
    }

    private static func isHoldKeyPhysicallyDown(
        holdKey: ModifierKey,
        flagsRaw: UInt64,
        globeDown: Bool
    ) -> Bool {
        if holdKey == .globe { return globeDown }
        return holdKey.isHeld(in: flagsRaw)
    }

    private func resetDetectors() {
        staleGuardTask?.cancel()
        staleGuardTask = nil
        nonHoldModifierTimestamps.removeAll(keepingCapacity: true)
        doubleTapDetector.reset()
        modifierDetector.reset()
        globeDown = false
        cancelPendingSingle()
        cancelHold()
    }

    private static func modifiers(in flags: CGEventFlags) -> Set<DoubleTapModifier> {
        var held: Set<DoubleTapModifier> = []
        if flags.contains(.maskControl) { held.insert(.control) }
        if flags.contains(.maskAlternate) { held.insert(.option) }
        if flags.contains(.maskShift) { held.insert(.shift) }
        if flags.contains(.maskCommand) { held.insert(.command) }
        return held
    }

    // Never `maskAlphaShift`: it tracks the latch, killing every tap while Caps Lock is on.
    private static func hasOtherModifiers(in flags: CGEventFlags) -> Bool {
        flags.contains(.maskSecondaryFn)
    }

    // MARK: - Tap lifecycle

    private func installObserversIfNeeded() {
        guard sessionTokens.isEmpty else { return }
        // Fast user switching: another session owns the keyboard, so stop watching.
        let center = NSWorkspace.shared.notificationCenter
        sessionTokens = [
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.sessionDidResignActiveNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sessionDidChange(active: false) }
                }, center: center),
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sessionDidChange(active: true) }
                }, center: center)
        ]
    }

    private func sessionDidChange(active: Bool) {
        sessionActive = active
        if !active, holding || holdingSecondary {
            releaseActiveHoldOnInterruption()
        }
        resetDetectors()
        syncTapPresence()
    }

    private func syncTapPresence() {
        guard !bound.isEmpty, sessionActive else {
            tearDownTap()
            healthTicker?.unsubscribe(self)
            needsAccessibility = false
            return
        }
        healthTicker?.subscribe(self)
        installTapIfNeeded()
    }

    private func installTapIfNeeded() {
        guard tapPort == nil else { return }
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
        guard
            let port = installer.create(
                mask, modifierTapEventTapCallback, Unmanaged.passUnretained(self).toOpaque())
        else {
            if !loggedTapFailure {
                NSLog("szcast: Failed to create modifier event tap")
                loggedTapFailure = true
            }
            needsAccessibility = true
            if Permissions.isAccessibilityTrusted() {
                trustedTapFailures += 1
                if trustedTapFailures >= 2 {
                    accessibilityStuck = true
                }
            } else {
                trustedTapFailures = 0
                accessibilityStuck = false
            }
            return
        }
        loggedTapFailure = false
        trustedTapFailures = 0
        accessibilityStuck = false
        tapPort = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        installer.enable(port, true)
        needsAccessibility = false
    }

    @discardableResult
    func forceRepairTap() -> Bool {
        tearDownTap()
        installTapIfNeeded()
        return tapPort != nil
    }

    private func tearDownTap() {
        resetDetectors()
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let tapPort, CFMachPortIsValid(tapPort) {
            installer.enable(tapPort, false)
            CFMachPortInvalidate(tapPort)
        }
        tapPort = nil
    }

    /// Called when the system disables the tap; preserve any active hold unless holdKey was genuinely released.
    fileprivate func tapWasDisabled() {
        if let tapPort { installer.enable(tapPort, true) }
        reconcileHoldAfterTapReset(liveFlagsRaw: CGEventSource.flagsState(.combinedSessionState).rawValue)
    }

    func reconcileHoldAfterTapReset(liveFlagsRaw: UInt64) {
        let flags = CGEventFlags(rawValue: liveFlagsRaw)
        let liveGlobe = flags.contains(.maskSecondaryFn)
        if holding, let holdKey {
            globeDown = liveGlobe
            doubleTapDetector.reset()
            cancelPendingSingle()
            if !Self.isHoldKeyPhysicallyDown(holdKey: holdKey, flagsRaw: liveFlagsRaw, globeDown: liveGlobe) {
                finishHoldOnKeyRelease(isSecondary: false)
            } else {
                modifierDetector.reset()
            }
            return
        }
        if holdingSecondary, let secondaryHoldKey {
            globeDown = liveGlobe
            doubleTapDetector.reset()
            cancelPendingSingle()
            if !Self.isHoldKeyPhysicallyDown(holdKey: secondaryHoldKey, flagsRaw: liveFlagsRaw, globeDown: liveGlobe) {
                finishHoldOnKeyRelease(isSecondary: true)
            } else {
                modifierDetector.reset()
            }
            return
        }
        resetDetectors()
        let liveKeys = ModifierKey.held(in: liveFlagsRaw, globeDown: liveGlobe)
        modifierDetector.reconcileHeld(liveKeys)
        doubleTapDetector.reconcileHeld(Self.modifiers(in: flags))
    }

    /// One-second watchdog while something is bound. See docs/features/hotkeys.md#lifecycle.
    func healthCheck() {
        guard !bound.isEmpty, sessionActive else { return }
        guard let tapPort else { return installTapIfNeeded() }
        guard CFMachPortIsValid(tapPort) else {
            tearDownTap()
            return installTapIfNeeded()
        }
        guard !installer.isEnabled(tapPort) else { return }
        if !Permissions.isAccessibilityTrusted() {
            if holding || holdingSecondary { releaseActiveHoldOnInterruption() }
            tearDownTap()
            needsAccessibility = true
            trustedTapFailures = 0
            accessibilityStuck = false
            return
        }
        tapWasDisabled()
        if !installer.isEnabled(tapPort) {
            // System revoked or wedged the tap even though AXIsProcessTrusted() still says true (#4532).
            trustedTapFailures += 1
            if trustedTapFailures >= 2 { accessibilityStuck = true }
            tearDownTap()
            installTapIfNeeded()
            needsAccessibility = self.tapPort == nil
        }
    }
}
