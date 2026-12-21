import AppKit
import Carbon.HIToolbox

private func snippetKeywordCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let listener = Unmanaged<SnippetKeywordListener>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { listener.tapWasDisabled() }
        return Unmanaged.passUnretained(event)
    }

    let eventUserData = event.getIntegerValueField(.eventSourceUserData)
    let secureEventInputEnabled = IsSecureEventInputEnabled()
    let typeRaw = type.rawValue
    let timestamp = event.timestamp
    let flagsRaw = event.flags.rawValue
    let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
    var length = 0
    var characters = [UniChar](repeating: 0, count: 16)
    if type == .keyDown, !secureEventInputEnabled {
        event.keyboardGetUnicodeString(
            maxStringLength: characters.count,
            actualStringLength: &length,
            unicodeString: &characters)
    }
    let text =
        (1...characters.count).contains(length)
        ? String(utf16CodeUnits: characters, count: length) : nil

    MainActor.assumeIsolated {
        listener.processEvent(
            typeRaw: typeRaw,
            keyCode: keyCode,
            flagsRaw: flagsRaw,
            text: text,
            eventUserData: eventUserData,
            secureEventInputEnabled: secureEventInputEnabled,
            timestamp: timestamp)
    }
    return Unmanaged.passUnretained(event)
}

@MainActor
protocol SnippetKeywordTapControlling: AnyObject {
    var state: SnippetKeywordLifecyclePolicy.TapState { get }
    func install(listener: SnippetKeywordListener) -> Bool
    func reenable() -> Bool
    func tearDown()
}

@MainActor
private final class SystemSnippetKeywordTapController: SnippetKeywordTapControlling {
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    var state: SnippetKeywordLifecyclePolicy.TapState {
        guard let tapPort else { return .absent }
        return CGEvent.tapIsEnabled(tap: tapPort) ? .active : .disabled
    }

    func install(listener: SnippetKeywordListener) -> Bool {
        guard tapPort == nil else { return true }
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
                callback: snippetKeywordCallback,
                userInfo: Unmanaged.passUnretained(listener).toOpaque())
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

    func reenable() -> Bool {
        guard let tapPort else { return false }
        CGEvent.tapEnable(tap: tapPort, enable: true)
        return CGEvent.tapIsEnabled(tap: tapPort)
    }

    func tearDown() {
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
}

struct SnippetExpansionRequest {
    enum Route {
        case palette, hotKey
        case keyword(String, length: Int, generation: UInt)
    }

    let generation: UInt
    let target: InjectionTarget?
    let route: Route
    let copyCheckpoint: PasteboardCheckpoint?
    let focusedElement: CFTypeRef?

    var expectedKeyword: String? {
        guard case .keyword(let keyword, _, _) = route else { return nil }
        return keyword
    }

    var keywordLength: Int {
        guard case .keyword(_, let length, _) = route else { return 0 }
        return length
    }

    var automaticGeneration: UInt? {
        guard case .keyword(_, _, let generation) = route else { return nil }
        return generation
    }

    @MainActor
    func deliver(
        _ result: SnippetTemplateEngine.ExpansionResult,
        action: SnippetDefaultAction,
        injector: TextInjector,
        isValid: @escaping @MainActor () -> Bool,
        copy: @escaping @MainActor (String) -> Int?,
        onDelivered: @escaping @MainActor () -> Void
    ) {
        guard result.missingArguments.isEmpty, !Task.isCancelled, isValid() else { return }
        if automaticGeneration == nil, action != .paste {
            let text =
                action == .copy
                ? nil
                : InjectedText(result.text, cursorOffsetFromEnd: result.cursorOffsetFromEnd)
            let canDeliver: @MainActor () -> Bool = { !Task.isCancelled && isValid() }
            injector.copyThenDeliver(
                text, target: target, expectedKeyword: expectedKeyword, keywordLength: keywordLength,
                isValid: canDeliver,
                copy: {
                    guard canDeliver(), copyCheckpoint?.isCurrent == true else { return nil }
                    return copy(result.text)
                },
                onDelivered: onDelivered)
            return
        }
        let copiesAutomatically = automaticGeneration != nil && action != .paste
        let text =
            action == .copy
            ? InjectedText("")
            : InjectedText(result.text, cursorOffsetFromEnd: result.cursorOffsetFromEnd)
        let canDeliver: @MainActor () -> Bool = {
            !Task.isCancelled && isValid() && (!copiesAutomatically || copyCheckpoint?.isCurrent == true)
        }
        injector.deliver(
            text, target: target, expectedKeyword: expectedKeyword, keywordLength: keywordLength,
            automaticGeneration: automaticGeneration, isValid: canDeliver,
            onDelivered: {
                // Only the injector knows that the keyword matched and the replacement finished.
                guard canDeliver(), !copiesAutomatically || copy(result.text) != nil else { return }
                onDelivered()
            })
    }
}

@MainActor
@Observable
final class SnippetKeywordListener: HealthCheckable {
    typealias Status = SnippetKeywordListenerStatus

    isolated deinit {
        tapController.tearDown()
    }

    private(set) var status: Status = .off

    @ObservationIgnored weak var healthTicker: HealthTicker?

    @ObservationIgnored private var observers: [NotificationToken] = []
    /// The keystroke buffer: the tap callback mutates it per event, so it stays untracked.
    @ObservationIgnored private var policy = SnippetKeywordPolicy()
    @ObservationIgnored private var onUserActivity: (() -> Void)?
    @ObservationIgnored
    private var onMatch: ((StoredSnippet.ID, String, Int, InjectionTarget?) -> Void)?
    @ObservationIgnored private(set) var matchTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt = 0
    @ObservationIgnored private var automatic = false
    @ObservationIgnored private var explicitStart: CGEventTimestamp = 0
    @ObservationIgnored private var destinationPID: pid_t?
    @ObservationIgnored var isPromptingForArguments = false {
        didSet { clearBuffer() }
    }
    private var sessionActive = true
    private var loggedTapFailure = false

    private let tapController: any SnippetKeywordTapControlling
    private let accessibilityTrusted: () -> Bool
    private let secureEventInputEnabled: () -> Bool
    private let now: () -> Date
    private let currentTarget: @MainActor () -> InjectionTarget?
    private let focusedElement: @MainActor (NSRunningApplication) -> CFTypeRef?
    private let isComposing: @MainActor () -> Bool
    private let syntheticEventTag: Int64
    private let logsTapFailures: Bool

    init(
        tapController: (any SnippetKeywordTapControlling)? = nil,
        accessibilityTrusted: @escaping () -> Bool = AXIsProcessTrusted,
        secureEventInputEnabled: @escaping () -> Bool = IsSecureEventInputEnabled,
        now: @escaping () -> Date = Date.init,
        currentTarget: @escaping @MainActor () -> InjectionTarget? = { InjectionTarget.current() },
        focusedElement: @escaping @MainActor (NSRunningApplication) -> CFTypeRef? = {
            AccessibilityText.focusedElement(in: $0)
        },
        isComposing: @escaping @MainActor () -> Bool = {
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
        },
        syntheticEventTag: Int64,
        logsTapFailures: Bool = true
    ) {
        self.tapController = tapController ?? SystemSnippetKeywordTapController()
        self.accessibilityTrusted = accessibilityTrusted
        self.secureEventInputEnabled = secureEventInputEnabled
        self.now = now
        self.currentTarget = currentTarget
        self.focusedElement = focusedElement
        self.isComposing = isComposing
        self.syntheticEventTag = syntheticEventTag
        self.logsTapFailures = logsTapFailures
    }

    func update(_ records: [StoredSnippet], folders: [SnippetFolder] = []) {
        invalidateExpansion()
        let foldersByPath = SnippetFolderPolicy.foldersByPath(from: folders)
        policy.update(
            records.compactMap { record in
                guard SnippetFolderPolicy.isSnippetEffectivelyEnabled(
                    record.snippet, foldersByPath: foldersByPath),
                    let keyword = SnippetFolderPolicy.effectiveKeyword(
                        for: record.snippet, foldersByPath: foldersByPath)
                else { return nil }
                return SnippetKeywordPolicy.Keyword(snippetID: record.id, value: keyword)
            })
    }

    func start(
        onUserActivity: @escaping () -> Void,
        onMatch: @escaping (StoredSnippet.ID, String, Int, InjectionTarget?) -> Void
    ) {
        self.onUserActivity = onUserActivity
        self.onMatch = onMatch
        if tapController is SystemSnippetKeywordTapController { installObserversIfNeeded() }
        healthTicker?.subscribe(self)
        syncTapPresence()
    }

    func stop() {
        invalidateExpansion()
        onUserActivity = nil
        onMatch = nil
        healthTicker?.unsubscribe(self)
        observers.removeAll()
        tapController.tearDown()
        sessionActive = true
        status = .off
    }

    func clearBuffer() {
        cancelPendingMatch()
        policy.reset()
    }

    private func cancelPendingMatch() {
        matchTask?.cancel()
        matchTask = nil
    }

    func beginExpansion(
        route: SnippetExpansionRequest.Route, target: InjectionTarget?,
        copyCheckpoint: PasteboardCheckpoint? = nil
    ) -> SnippetExpansionRequest {
        clearBuffer()
        generation &+= 1
        if case .keyword = route {
            automatic = true
            explicitStart = 0
        } else {
            automatic = false
            explicitStart = DispatchTime.now().uptimeNanoseconds
        }
        let request = SnippetExpansionRequest(
            generation: generation, target: target, route: route, copyCheckpoint: copyCheckpoint,
            focusedElement: externalFocus(in: target))
        destinationPID = target?.externalApp?.processIdentifier
        if !automatic { onUserActivity?() }
        return request
    }

    private func externalFocus(in target: InjectionTarget?) -> CFTypeRef? {
        guard let app = target?.externalApp, !app.isTerminated, hasAccessibility,
            !secureEventInputEnabled()
        else { return nil }
        return focusedElement(app)
    }

    func isCurrent(_ request: SnippetExpansionRequest) -> Bool {
        guard generation == request.generation, !isPromptingForArguments else { return false }
        if request.automaticGeneration != nil, !canMatch { return false }
        guard let target = request.target else { return request.automaticGeneration == nil }
        guard targetIsCurrent(target, allowingPanelReturn: true) else { return false }
        guard let expected = request.focusedElement else { return true }
        guard let current = externalFocus(in: target) else { return false }
        return CFEqual(expected, current)
    }

    private var canMatch: Bool {
        isRequested && status == .active && sessionActive && hasAccessibility
            && !secureEventInputEnabled() && !isPromptingForArguments && !isComposing()
    }

    private func targetIsCurrent(_ target: InjectionTarget, allowingPanelReturn: Bool = false) -> Bool {
        let current = currentTarget()
        switch target {
        case .ownEditor(let editor):
            return current?.ownEditor === editor && editor.isEditable && !editor.hasMarkedText()
        case .external(let app):
            guard !app.isTerminated, let pid = current?.externalApp?.processIdentifier else { return false }
            // After a panel closes, TextInjector reactivates and verifies the original app.
            return pid == app.processIdentifier
                || (allowingPanelReturn && pid == NSRunningApplication.current.processIdentifier)
        }
    }

    func userActivity(changesDestination: Bool = true) {
        guard !isPromptingForArguments else { return }
        cancelPendingMatch()
        if automatic || changesDestination {
            generation &+= 1
            explicitStart = 0
        }
        onUserActivity?()
    }

    func invalidateExpansion() {
        explicitStart = 0
        destinationPID = nil
        generation &+= 1
        clearBuffer()
        onUserActivity?()
    }

    func healthCheck() {
        if secureEventInputEnabled() { invalidateExpansion() }
        syncTapPresence()
    }

    private var isRequested: Bool { onMatch != nil }

    /// A listen-only tap needs the Accessibility grant and nothing else.
    private var hasAccessibility: Bool { accessibilityTrusted() }

    private func applicationDidActivate(_ pid: pid_t?) {
        // Returning to the destination or opening the argument panel is not a target change.
        let showingPrompt = isPromptingForArguments && pid == NSRunningApplication.current.processIdentifier
        if let pid, pid == destinationPID || showingPrompt {
            clearBuffer()
        } else {
            invalidateExpansion()
        }
    }

    private func installObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distributedCenter = DistributedNotificationCenter.default()
        observers = [
            NotificationToken(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    MainActor.assumeIsolated { self?.applicationDidActivate(app?.processIdentifier) }
                },
                center: workspaceCenter),
            NotificationToken(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.sessionDidResignActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sessionDidResign() }
                },
                center: workspaceCenter),
            NotificationToken(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.sessionDidBecomeActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sessionDidBecomeActive() }
                },
                center: workspaceCenter),
            NotificationToken(
                distributedCenter.addObserver(
                    forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.invalidateExpansion() }
                },
                center: distributedCenter)
        ]
    }

    private func syncTapPresence() {
        let decision = lifecycleDecision()
        switch decision.tapAction {
        // Nothing moved, so the decision still describes the tap: don't pay for a second one.
        case .none:
            status = decision.status
            return
        case .install:
            installTapIfNeeded()
        case .reenable:
            reenableTap()
        case .tearDown:
            invalidateExpansion()
            tapController.tearDown()
        }
        status = lifecycleDecision().status
    }

    private func installTapIfNeeded() {
        guard tapController.state == .absent,
            isRequested,
            sessionActive,
            hasAccessibility
        else { return }
        guard tapController.install(listener: self) else {
            if !loggedTapFailure {
                if logsTapFailures {
                    NSLog("szcast: Failed to create snippet keyword event tap")
                }
                loggedTapFailure = true
            }
            return
        }
        loggedTapFailure = false
    }

    private func lifecycleDecision() -> SnippetKeywordLifecyclePolicy.Decision {
        SnippetKeywordLifecyclePolicy.decide(
            isRequested: isRequested,
            isSessionActive: sessionActive,
            hasAccessibility: accessibilityTrusted(),
            tapState: tapController.state)
    }

    private func reenableTap() {
        invalidateExpansion()
        guard tapController.reenable() else {
            tapController.tearDown()
            installTapIfNeeded()
            return
        }
    }

    fileprivate func tapWasDisabled() {
        invalidateExpansion()
        syncTapPresence()
    }

    func sessionDidResign() {
        sessionActive = false
        if tapController.state == .absent { invalidateExpansion() }
        syncTapPresence()
    }

    func sessionDidBecomeActive() {
        sessionActive = true
        clearBuffer()
        syncTapPresence()
    }

    func processEvent(
        typeRaw: UInt32,
        keyCode: Int,
        flagsRaw: UInt64,
        text: String?,
        eventUserData: Int64,
        secureEventInputEnabled: Bool,
        timestamp: CGEventTimestamp = 0
    ) {
        guard isRequested, status == .active, !isPromptingForArguments else { return }
        guard eventUserData != syntheticEventTag else { return }
        let isKeyDown = typeRaw == CGEventType.keyDown.rawValue
        let isFlagsChanged = typeRaw == CGEventType.flagsChanged.rawValue
        let flags = CGEventFlags(rawValue: flagsRaw)
        let hasHotkeyModifier =
            flags.contains(.maskCommand) || flags.contains(.maskControl)
            || flags.contains(.maskAlternate)
        // Carbon can start the request before the tap reports its triggering chord.
        let isExplicitHotkeyEcho =
            explicitStart != 0 && timestamp != 0 && timestamp <= explicitStart
            && isKeyDown && hasHotkeyModifier && !secureEventInputEnabled
        guard !isExplicitHotkeyEcho else { return }
        if (!isKeyDown && !isFlagsChanged) || (isKeyDown && isComposing()) {
            clearBuffer()
            userActivity()
            return
        }
        let input = SnippetKeywordPolicy.classifyInput(
            text: Self.sanitizedText(text),
            isSynthetic: false,
            secureEventInputEnabled: secureEventInputEnabled,
            isFlagsChanged: isFlagsChanged,
            isKeyDown: isKeyDown,
            hasCommandOrControl: flags.contains(.maskCommand) || flags.contains(.maskControl),
            isResetKey: Self.resetKeyCodes.contains(keyCode)
                || (keyCode == kVK_Delete && flags.contains(.maskAlternate)),
            isDeleteBackward: keyCode == kVK_Delete)
        guard input != .ignored else { return }
        userActivity(changesDestination: secureEventInputEnabled || isKeyDown)
        guard let match = policy.process(input, at: now()), let target = currentTarget() else { return }
        // Return the triggering key to the app before a modal prompt can take focus.
        matchTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.matchTask = nil
            guard self.canMatch, self.targetIsCurrent(target) else { return }
            self.onMatch?(match.snippetID, match.keyword, match.deletionCount, target)
        }
    }

    private static func sanitizedText(_ text: String?) -> String? {
        guard let text, text.count == 1 else { return nil }
        for scalar in text.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F
                || (0xF700...0xF8FF).contains(scalar.value)
            {
                return nil
            }
        }
        return text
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
