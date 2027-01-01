import AppKit
import Carbon.HIToolbox
#if canImport(TextDeliveryCore)
import TextDeliveryCore
#endif

/// Its own shape, not a caller's result type, so the injector stays owned by no one feature.
struct InjectedText: Equatable, Sendable {
    let text: String
    /// Leaves the caret this many characters back from the end; nil leaves it after the text.
    let cursorOffsetFromEnd: Int?

    init(_ text: String, cursorOffsetFromEnd: Int? = nil) {
        self.text = text
        self.cursorOffsetFromEnd = cursorOffsetFromEnd
    }

    /// UTF-16 distance from the start of the inserted text to where the caret should land.
    var caretPrefixLength: Int {
        let offset = min(max(cursorOffsetFromEnd ?? 0, 0), text.count)
        return text[..<text.index(text.endIndex, offsetBy: -offset)].utf16.count
    }
}

enum AccessibilityReplacement: Equatable {
    case delivered
    case unavailable
    case rejected

    /// `.rejected` means the document is not the one we measured, so events would edit the wrong text.
    var fallsBackToEvents: Bool { self == .unavailable }
}

/// The two judgements a replacement makes, kept pure so the harness can drive both tiers.
enum TextReplacementPolicy {
    enum KeywordState: Equatable {
        case matched(NSRange)
        case pending
        case rejected
    }

    /// Too little text yet is a renderer still catching up; enough text but wrong is a real mismatch.
    static func keywordState(
        value: String, selectedRange: NSRange, keyword: String
    ) -> KeywordState {
        guard selectedRange.length == 0,
            let selectedStringRange = Range(selectedRange, in: value)
        else { return .rejected }
        let beforeCursor = value[..<selectedStringRange.lowerBound]
        guard beforeCursor.count >= keyword.count else { return .pending }
        let start = beforeCursor.index(beforeCursor.endIndex, offsetBy: -keyword.count)
        guard beforeCursor[start...].lowercased() == keyword.lowercased() else { return .rejected }
        return .matched(NSRange(start..<beforeCursor.endIndex, in: value))
    }

    /// Chromium answers `.success` and applies nothing, so the value has to read back as we wrote it.
    static func confirmsReplacement(
        originalValue: String,
        replacementRange: NSRange,
        insertedText: String,
        observedValue: String?
    ) -> Bool {
        guard let observedValue,
            let stringRange = Range(replacementRange, in: originalValue)
        else { return false }
        var expected = originalValue
        expected.replaceSubrange(stringRange, with: insertedText)
        return observedValue == expected
    }

    enum AccessibilityWriteDisposition: Equatable {
        case delivered
        case fallbackToEvents
        case rejectWithoutFallback
    }

    /// Setter return codes do not prove what landed (e.g., Telegram returns `kAXErrorFailure`
    /// while applying the write); verify the field for addressable errors and only use the error
    /// code to break ties when the field cannot be proven.
    static func accessibilityWriteDisposition(
        setterError: AXError,
        originalValue: String,
        replacementRange: NSRange,
        insertedText: String,
        observedValue: String?
    ) -> AccessibilityWriteDisposition {
        switch setterError {
        case .cannotComplete:
            return .rejectWithoutFallback
        case .invalidUIElement:
            return .fallbackToEvents
        default:
            if confirmsReplacement(
                originalValue: originalValue,
                replacementRange: replacementRange,
                insertedText: insertedText,
                observedValue: observedValue)
            {
                return .delivered
            }
            if observedValue == originalValue {
                return .fallbackToEvents
            }
            switch setterError {
            case .success, .failure:
                return .rejectWithoutFallback
            default:
                return observedValue == nil ? .fallbackToEvents : .rejectWithoutFallback
            }
        }
    }
}

@MainActor
final class DeliveryCompletion {
    private let onDelivered: @MainActor () -> Void
    private let onFailed: @MainActor () -> Void
    private(set) var isConfirmed = false
    private var isSettled = false

    init(
        onDelivered: @escaping @MainActor () -> Void = {},
        onFailed: @escaping @MainActor () -> Void = {}
    ) {
        self.onDelivered = onDelivered
        self.onFailed = onFailed
    }

    func confirm() {
        guard !isSettled else { return }
        isSettled = true
        isConfirmed = true
        onDelivered()
    }

    /// Driven from a `defer`, so a delivery that returned early still says so instead of vanishing.
    func settle() {
        guard !isSettled else { return }
        isSettled = true
        onFailed()
    }
}

@MainActor
final class TextInjector {
    typealias AutomaticGeneration = UInt

    private struct WeakPasteboardCheckpoint {
        weak var value: PasteboardCheckpoint?
    }

    private let clipboardManager: ClipboardManager
    private let settings: AppSettings
    private let deliveryQueue: DeliveryQueue
    private var automaticGeneration: AutomaticGeneration = 0
    private var isDrainingForTermination = false
    private var activePasteboardLease: TemporaryPasteboardLease?
    private var copyCheckpoints: [WeakPasteboardCheckpoint] = []
    private let injectedPasteboard: (any PasteboardAccess)?
    private let delay: @MainActor (Duration) async throws -> Void
    private var pasteboard: any PasteboardAccess { injectedPasteboard ?? NSPasteboard.general }

    init(
        clipboardManager: ClipboardManager, settings: AppSettings,
        deliveryQueue: DeliveryQueue = DeliveryQueue(),
        pasteboard: (any PasteboardAccess)? = nil,
        delay: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.clipboardManager = clipboardManager
        self.settings = settings
        self.deliveryQueue = deliveryQueue
        injectedPasteboard = pasteboard
        self.delay = delay
    }

    func capturePasteboard() -> PasteboardCheckpoint {
        copyCheckpoints.removeAll { $0.value == nil }
        if let existing = copyCheckpoints.reversed().compactMap(\.value).first(where: \.isCurrent) {
            return existing
        }
        let checkpoint = PasteboardCheckpoint(pasteboard)
        copyCheckpoints.append(WeakPasteboardCheckpoint(value: checkpoint))
        return checkpoint
    }

    private func advanceCopyCheckpoints(from previous: Int, to next: Int) {
        copyCheckpoints.removeAll { $0.value == nil }
        for entry in copyCheckpoints {
            entry.value?.advance(from: previous, to: next)
        }
    }

    /// A paste is still in flight, or we still hold the pasteboard it borrowed.
    var isDelivering: Bool { !deliveryQueue.isIdle || activePasteboardLease != nil }

    func drain() async { await deliveryQueue.drain() }

    func prepareInteractiveExpansion(target: InjectionTarget?) -> Bool {
        if let editor = target?.ownEditor { return editor.isEditable }
        guard targetAcceptsInjection(target?.externalApp), Permissions.ensureAccessibility() else {
            target?.restoreFocus()
            return false
        }
        return true
    }

    func beginAutomaticExpansion(target: InjectionTarget?) -> AutomaticGeneration? {
        guard !isDrainingForTermination else { return nil }
        cancelAutomaticExpansion()
        guard expansionIsAllowed(generation: automaticGeneration, target: target) else { return nil }
        return automaticGeneration
    }

    func cancelAutomaticExpansion(target: InjectionTarget? = nil) {
        automaticGeneration &+= 1
        deliveryQueue.cancelAutomatic()
        target?.restoreFocus()
    }

    func prepareForTermination() {
        isDrainingForTermination = true
        automaticGeneration &+= 1
        deliveryQueue.cancelAll()
        finishPendingPasteboardOwnership()
    }

    func prepareForTerminationAndDrain() async {
        isDrainingForTermination = true
        automaticGeneration &+= 1
        await deliveryQueue.cancelPendingAndDrain()
        finishPendingPasteboardOwnership()
    }

    func cancelTerminationDrain() {
        isDrainingForTermination = false
    }

    func cancelArgumentPrompt(
        automaticGeneration: AutomaticGeneration?,
        target: InjectionTarget?
    ) {
        if automaticGeneration != nil {
            cancelAutomaticExpansion(target: target)
        } else {
            target?.restoreFocus()
        }
    }

    /// A hotkey's target comes from `frontmostApplication`, which can be szcast itself.
    private func targetAcceptsInjection(_ targetApp: NSRunningApplication?) -> Bool {
        guard let targetApp,
            !targetApp.isTerminated,
            targetApp.bundleIdentifier != Bundle.main.bundleIdentifier,
            !IsSecureEventInputEnabled()
        else { return false }
        return true
    }

    private func automaticExpansionIsAllowed(
        generation: AutomaticGeneration,
        targetApp: NSRunningApplication?
    ) -> Bool {
        guard generation == automaticGeneration,
            settings.snippetsEnabled,
            Permissions.isAccessibilityTrusted(),
            targetAcceptsInjection(targetApp)
        else { return false }
        return true
    }

    /// In process there is nothing to grant, activate or post: our own view is the whole contract.
    private func expansionIsAllowed(
        generation: AutomaticGeneration,
        target: InjectionTarget?
    ) -> Bool {
        switch target {
        case .ownEditor(let editor):
            return generation == automaticGeneration && settings.snippetsEnabled && editor.isEditable
        case .external(let app):
            return automaticExpansionIsAllowed(generation: generation, targetApp: app)
        case nil:
            return false
        }
    }

    func captureExpansionContext(
        target: InjectionTarget?,
        clipboardHistory: [String]
    ) -> SnippetTemplateEngine.ExpansionContext {
        SnippetTemplateEngine.ExpansionContext(
            clipboardHistory: clipboardHistory,
            selection: selection(in: target),
            now: Date(),
            calendar: Calendar.current,
            locale: Locale.current,
            timeZone: .current)
    }

    /// The caller must know there *is* a selection: a zero-length one inserts at the caret instead.
    func replaceSelection(
        with text: String,
        in targetApp: NSRunningApplication?,
        onDelivered: @escaping @MainActor () -> Void = {},
        onFailed: @escaping @MainActor () -> Void = {}
    ) {
        deliver(
            InjectedText(text), target: targetApp.map(InjectionTarget.external),
            expectedKeyword: nil, keywordLength: 0,
            automaticGeneration: nil, onDelivered: onDelivered, onFailed: onFailed)
    }

    /// An external ⌘C has no ownership receipt, even if only one change precedes the first poll.
    func readSnippetSelection(
        from targetApp: NSRunningApplication?, isValid: @MainActor () -> Bool
    ) async -> String? {
        guard let targetApp, !Task.isCancelled, isValid() else { return nil }
        await deliveryQueue.drain()
        guard !Task.isCancelled, isValid(), finishPendingPasteboardOwnership(),
            await activateAndWaitForTarget(targetApp, automaticGeneration: nil, isValid: isValid),
            !Task.isCancelled, isValid(),
            deliveryIsAllowed(
                automaticGeneration: nil, targetApp: targetApp,
                promptForInteractiveAccessibility: true)
        else { return nil }
        return await readSelection(
            attempts: 2,
            isValid: {
                isValid()
                    && self.deliveryIsAllowed(
                        automaticGeneration: nil, targetApp: targetApp,
                        promptForInteractiveAccessibility: false)
            },
            read: {
                let result = AccessibilityText.readDetailed(in: targetApp)
                if case .text(let text) = result.selection { return text }
                return result.isExplicitlyEmpty ? "" : nil
            })
    }

    /// A `changeCount` that never moves means nothing was selected, not that the old clipboard won.
    func copySelection(from targetApp: NSRunningApplication?) async -> String? {
        await deliveryQueue.drain()
        guard finishPendingPasteboardOwnership(),
            await activateAndWaitForTarget(targetApp, automaticGeneration: nil, isValid: { true }),
            deliveryIsAllowed(
                automaticGeneration: nil, targetApp: targetApp,
                promptForInteractiveAccessibility: true)
        else { return nil }
        return await copySelection(from: targetApp, pasteboard: NSPasteboard.general)
    }

    /// Fast non-activating ⌘C peek for Chromium/custom views; polls briefly without stealing focus.
    func peekSelectionWithoutActivating(
        from targetApp: NSRunningApplication?,
        attempts: Int = TextInjector.fastPeekPollAttempts
    ) async -> String? {
        await deliveryQueue.drain()
        guard finishPendingPasteboardOwnership(),
            deliveryIsAllowed(
                automaticGeneration: nil, targetApp: targetApp,
                promptForInteractiveAccessibility: false)
        else { return nil }
        return await copySelection(
            from: targetApp, pasteboard: NSPasteboard.general, attempts: attempts)
    }

    /// Split for the harness, which drives a stub pasteboard rather than another app.
    func copySelection(
        from targetApp: NSRunningApplication?, pasteboard: any PasteboardAccess,
        attempts: Int = TextInjector.copyPollAttempts
    ) async -> String? {
        // A second borrow would snapshot the first's copy and read its restore as a selection.
        guard !isBorrowingCopy, !isReadingSelection,
            let original = PasteboardSnapshot(pasteboard: pasteboard)
        else {
            return nil
        }
        isBorrowingCopy = true
        clipboardManager.pauseCapture()
        var expectedChangeCount = original.changeCount
        defer {
            restore(original, to: pasteboard, expectedChangeCount: expectedChangeCount)
            clipboardManager.resumeCapture()
            isBorrowingCopy = false
        }

        Paster.postCommandC(toPid: targetApp?.processIdentifier)
        for _ in 0..<attempts {
            guard await wait(for: Self.copyPollInterval) else { return nil }
            let observedChangeCount = pasteboard.changeCount
            guard observedChangeCount != original.changeCount else { continue }
            expectedChangeCount = observedChangeCount
            guard let copied = PasteboardSnapshot(pasteboard: pasteboard),
                let data = copied.firstStringData
            else { return nil }
            return String(bytes: data, encoding: .utf8)
        }
        return nil
    }

    private func restore(
        _ snapshot: PasteboardSnapshot, to pasteboard: any PasteboardAccess,
        expectedChangeCount: Int
    ) {
        // Leave the pasteboard alone if an external copy superseded our borrowed ⌘C.
        guard pasteboard.changeCount == expectedChangeCount else { return }
        guard let items = snapshot.pasteboardItems() else { return }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(items) else { return }
        clipboardManager.synchronizeAfterSzcastPasteboardMutation(
            changeCount: pasteboard.changeCount)
    }

    private var isBorrowingCopy = false
    private var isReadingSelection = false

    /// A copy lands well inside a second; past that the app was never going to answer.
    private static let copyPollAttempts = 40
    private static let fastPeekPollAttempts = 8
    private static let copyPollInterval = Duration.milliseconds(25)

    /// A cold renderer can expose its AX selection a turn after activation.
    func readSelection(
        attempts: Int, isValid: @MainActor () -> Bool, read: @MainActor () -> String?
    ) async -> String? {
        guard attempts > 0, !isReadingSelection, !isBorrowingCopy else { return nil }
        isReadingSelection = true
        defer { isReadingSelection = false }
        for attempt in 0..<attempts {
            if attempt > 0, !(await wait(for: Self.copyPollInterval)) { return nil }
            guard !Task.isCancelled, isValid() else { return nil }
            let text = read()
            guard !Task.isCancelled, isValid() else { return nil }
            if let text { return text }
        }
        return nil
    }

    func copyThenDeliver(
        _ injected: InjectedText?,
        target: InjectionTarget?,
        expectedKeyword: String?,
        keywordLength: Int,
        isValid: @escaping @MainActor () -> Bool = { true },
        copy: @escaping @MainActor () -> Int?,
        onDelivered: @escaping @MainActor () -> Void = {},
        onFailed: @escaping @MainActor () -> Void = {}
    ) {
        guard !isDrainingForTermination, !Task.isCancelled, isValid() else { onFailed(); return }
        let targetApp = target?.externalApp
        if injected != nil {
            guard prepareInteractiveExpansion(target: target) else {
                onFailed()
                return
            }
        }

        deliveryQueue.enqueue(isAutomatic: false) { [weak self] in
            guard let self else { return }
            let completion = DeliveryCompletion(onDelivered: onDelivered, onFailed: onFailed)
            guard self.finishPendingPasteboardOwnership(),
                !Task.isCancelled, isValid(), self.activePasteboardLease == nil
            else {
                completion.settle()
                return
            }
            let beforeCopy = self.pasteboard.changeCount
            guard let receipt = copy() else {
                completion.settle()
                return
            }
            if receipt != beforeCopy {
                self.advanceCopyCheckpoints(from: beforeCopy, to: receipt)
            }
            guard let injected else {
                completion.confirm()
                return
            }
            self.activate(targetApp)
            if let editor = target?.ownEditor {
                await self.deliverInProcess(
                    injected,
                    into: editor,
                    expectedKeyword: expectedKeyword,
                    keywordLength: keywordLength,
                    automaticGeneration: nil,
                    isValid: isValid,
                    completion: completion)
                return
            }
            await self.performDelivery(
                injected,
                targetApp: targetApp,
                expectedKeyword: expectedKeyword,
                keywordLength: keywordLength,
                automaticGeneration: nil,
                isValid: isValid,
                completion: completion)
        }
    }

    func deliver(
        _ injected: InjectedText,
        target: InjectionTarget?,
        expectedKeyword: String?,
        keywordLength: Int,
        automaticGeneration: AutomaticGeneration?,
        preferTyping: Bool = false,
        isValid: @escaping @MainActor () -> Bool = { true },
        onDelivered: @escaping @MainActor () -> Void = {},
        onFailed: @escaping @MainActor () -> Void = {}
    ) {
        guard !isDrainingForTermination, !Task.isCancelled, isValid() else { onFailed(); return }
        let targetApp = target?.externalApp
        activate(targetApp)
        if let automaticGeneration {
            guard expansionIsAllowed(generation: automaticGeneration, target: target) else { return }
        } else {
            guard prepareInteractiveExpansion(target: target) else {
                onFailed()
                return
            }
        }

        deliveryQueue.enqueue(isAutomatic: automaticGeneration != nil) { [weak self] in
            guard let self else { return }
            let completion = DeliveryCompletion(onDelivered: onDelivered, onFailed: onFailed)
            guard isValid() else { completion.settle(); return }
            if let editor = target?.ownEditor {
                await self.deliverInProcess(
                    injected,
                    into: editor,
                    expectedKeyword: expectedKeyword,
                    keywordLength: keywordLength,
                    automaticGeneration: automaticGeneration,
                    isValid: isValid,
                    completion: completion)
                return
            }
            await self.performDelivery(
                injected,
                targetApp: targetApp,
                expectedKeyword: expectedKeyword,
                keywordLength: keywordLength,
                automaticGeneration: automaticGeneration,
                preferTyping: preferTyping,
                isValid: isValid,
                completion: completion)
        }
    }

    /// Needs no grant, activation or pasteboard, but the keyword still converges on Rule 2.
    private func deliverInProcess(
        _ injected: InjectedText,
        into editor: any InjectableTextView,
        expectedKeyword: String?,
        keywordLength: Int,
        automaticGeneration: AutomaticGeneration?,
        isValid: @MainActor () -> Bool,
        completion: DeliveryCompletion
    ) async {
        defer { completion.settle() }
        for _ in 0..<Self.convergenceAttempts {
            // The tap runs ahead of AppKit, so looking before the wait reads a stale view as a miss.
            if keywordLength > 0 {
                guard await wait(for: Self.convergenceInterval) else { return }
            }
            guard isValid(),
                inProcessDeliveryIsAllowed(automaticGeneration: automaticGeneration, editor: editor)
            else { return }
            switch editor.keywordReplacementState(
                expectedKeyword: expectedKeyword, keywordLength: keywordLength)
            {
            case .matched(let range):
                guard !Task.isCancelled, isValid() else { return }
                editor.inject(injected, over: range)
                guard !Task.isCancelled, isValid(),
                    inProcessDeliveryIsAllowed(automaticGeneration: automaticGeneration, editor: editor)
                else { return }
                completion.confirm()
                return
            case .rejected:
                return
            case .pending:
                continue
            }
        }
    }

    private func inProcessDeliveryIsAllowed(
        automaticGeneration: AutomaticGeneration?,
        editor: any InjectableTextView
    ) -> Bool {
        guard let automaticGeneration else { return editor.isEditable }
        return expansionIsAllowed(generation: automaticGeneration, target: .ownEditor(editor))
    }

    private func performDelivery(
        _ injected: InjectedText,
        targetApp: NSRunningApplication?,
        expectedKeyword: String?,
        keywordLength: Int,
        automaticGeneration: AutomaticGeneration?,
        preferTyping: Bool = false,
        isValid: @MainActor () -> Bool,
        completion: DeliveryCompletion
    ) async {
        defer { completion.settle() }
        guard !Task.isCancelled, isValid(), finishPendingPasteboardOwnership(),
            await activateAndWaitForTarget(
                targetApp, automaticGeneration: automaticGeneration, isValid: isValid),
            !Task.isCancelled, isValid(),
            deliveryIsAllowed(
                automaticGeneration: automaticGeneration,
                targetApp: targetApp,
                promptForInteractiveAccessibility: true)
        else { return }

        func canDeliver() -> Bool {
            !Task.isCancelled && isValid()
                && deliveryIsAllowed(
                    automaticGeneration: automaticGeneration, targetApp: targetApp,
                    promptForInteractiveAccessibility: false)
        }
        guard canDeliver() else { return }
        let replacement: AccessibilityReplacement
        if preferTyping, let targetApp {
            // Check a readable trigger without replacing it through Accessibility.
            let state = await accessibilityTarget(
                in: targetApp, expectedKeyword: expectedKeyword, keywordLength: keywordLength,
                automaticGeneration: automaticGeneration, isValid: canDeliver)
            if case .rejected = state { return }
            replacement = .unavailable
        } else {
            replacement = await replaceUsingAccessibility(
                injected, targetApp: targetApp, expectedKeyword: expectedKeyword,
                keywordLength: keywordLength, automaticGeneration: automaticGeneration,
                isValid: canDeliver)
        }
        guard canDeliver() else { return }
        if replacement == .delivered {
            completion.confirm()
            return
        }
        guard replacement.fallsBackToEvents,
            await deliverUsingEvents(
                injected.text, keywordLength: keywordLength, targetApp: targetApp,
                preferTyping: preferTyping, isValid: canDeliver),
            canDeliver(),
            await moveCursor(
                injected.cursorOffsetFromEnd, isValid: canDeliver,
                post: {
                    self.postKey(code: CGKeyCode(kVK_LeftArrow), targetApp: targetApp)
                }), canDeliver()
        else { return }
        completion.confirm()
    }

    func moveCursor(
        _ offset: Int?, isValid: @MainActor () -> Bool, post: @MainActor () -> Bool
    ) async -> Bool {
        guard let offset, offset > 0 else { return true }
        for index in 0..<offset {
            if index > 0, !(await wait(for: .milliseconds(8))) { return false }
            guard !Task.isCancelled, isValid(), post() else { return false }
        }
        return true
    }

    private func deliverUsingEvents(
        _ text: String,
        keywordLength: Int,
        targetApp: NSRunningApplication?,
        preferTyping: Bool,
        isValid: @MainActor () -> Bool
    ) async -> Bool {
        guard isValid(), let deletions = makeDeletionEvents(count: keywordLength) else { return false }
        // Only fall back before any events have been posted; replaying a partial delivery duplicates input.
        let typedEvents = preferTyping ? makeUnicodeEvents(text) : nil
        if typedEvents == nil, !text.isEmpty {
            let pasted = await withTemporaryPaste(
                text, keywordLength: keywordLength, isValid: isValid,
                delete: { lease in
                    await self.postEventGroups(deletions, targetApp: targetApp) {
                        isValid() && lease.isOwned
                    }
                },
                paste: { lease in
                    let previous = self.accessibilityTextState(in: targetApp)
                    guard isValid(), lease.isOwned else { return false }
                    Paster.postCommandV(toPid: targetApp?.processIdentifier)
                    return await self.waitForPostedPaste(
                        lease, hadPreviousState: previous != nil, isValid: isValid
                    ) {
                        guard let previous, let current = self.accessibilityTextState(in: targetApp) else {
                            return nil
                        }
                        return current != previous
                    }
                })
            if let pasted { return pasted }
        }

        guard isValid(), let insertions = typedEvents ?? makeUnicodeEvents(text),
            await postEventGroups(deletions, targetApp: targetApp, isValid: isValid),
            isValid(), await waitAfterKeywordDeletion(keywordLength), isValid(),
            await postEventGroups(insertions, targetApp: targetApp, isValid: isValid),
            isValid(), await wait(for: .milliseconds(100))
        else { return false }
        return isValid()
    }

    /// Only an unavailable loan permits Unicode fallback; a failed post may already have landed.
    func withTemporaryPaste(
        _ text: String, keywordLength: Int, isValid: @MainActor () -> Bool,
        delete: @MainActor (TemporaryPasteboardLease) async -> Bool,
        paste: @MainActor (TemporaryPasteboardLease) async -> Bool
    ) async -> Bool? {
        guard !Task.isCancelled, isValid(), !isBorrowingCopy, finishPendingPasteboardOwnership(),
            activePasteboardLease == nil
        else {
            return false
        }
        guard let lease = beginTemporaryPasteboardLease(text, isValid: isValid) else { return nil }
        activePasteboardLease = lease
        defer { finishPendingPasteboardOwnership(lease) }
        guard await wait(for: .milliseconds(80)), isValid(), lease.isOwned,
            await delete(lease), isValid(), lease.isOwned,
            await waitAfterKeywordDeletion(keywordLength), isValid(), lease.isOwned,
            await paste(lease), isValid(), lease.isOwned
        else { return false }
        return true
    }

    /// Each group is one keystroke, spaced so a target that stops accepting them halts the rest.
    private func postEventGroups(
        _ events: [[CGEvent]],
        targetApp: NSRunningApplication?,
        isValid: @MainActor () -> Bool
    ) async -> Bool {
        for index in events.indices {
            guard isValid() else { return false }
            post(events[index], targetApp: targetApp)
            if index < events.count - 1,
                !(await wait(for: .milliseconds(8)))
            {
                return false
            }
        }
        return true
    }

    private func waitAfterKeywordDeletion(_ keywordLength: Int) async -> Bool {
        if keywordLength == 0 { return true }
        return await wait(for: .milliseconds(40))
    }

    private func beginTemporaryPasteboardLease(
        _ text: String, isValid: @MainActor () -> Bool
    ) -> TemporaryPasteboardLease? {
        clipboardManager.prepareForSzcastPasteboardMutation()
        let board = pasteboard
        let previous = board.changeCount
        return TemporaryPasteboardLease.begin(
            text: text, pasteboard: board,
            isValid: { isValid() && board.changeCount == previous }
        ) { changeCount in
            advanceCopyCheckpoints(from: previous, to: changeCount)
            clipboardManager.synchronizeAfterSzcastPasteboardMutation(changeCount: changeCount)
        }
    }

    @discardableResult
    private func finishPendingPasteboardOwnership(_ target: TemporaryPasteboardLease? = nil) -> Bool {
        guard let lease = target ?? activePasteboardLease else { return true }
        for _ in 0..<3 {
            finish(lease)
            if !lease.isOwned { break }
        }
        return !lease.isOwned
    }

    private func finish(_ lease: TemporaryPasteboardLease) {
        switch lease.restoreIfOwned() {
        case .restored(let changeCount):
            advanceCopyCheckpoints(from: lease.ownedChangeCount, to: changeCount)
            // Keeps the poller from recording the restored original as a second copy.
            clipboardManager.synchronizeAfterSzcastPasteboardMutation(changeCount: changeCount)
        case .superseded:
            break
        case .failed:
            // Still ours, so leave `activePasteboardLease` in place for the retry below.
            if lease.isOwned { return }
        }
        if activePasteboardLease === lease { activePasteboardLease = nil }
    }

    private func deliveryIsAllowed(
        automaticGeneration: AutomaticGeneration?,
        targetApp: NSRunningApplication?,
        promptForInteractiveAccessibility: Bool
    ) -> Bool {
        if let automaticGeneration {
            guard
                automaticExpansionIsAllowed(
                    generation: automaticGeneration,
                    targetApp: targetApp),
                let targetApp,
                targetApp.isActive,
                NSWorkspace.shared.frontmostApplication?.processIdentifier
                    == targetApp.processIdentifier
            else { return false }
            return true
        }
        // Re-checked before every post, so a target that went away or went secure stops delivery.
        guard targetAcceptsInjection(targetApp), let targetApp,
            targetApp.isActive,
            NSWorkspace.shared.frontmostApplication?.processIdentifier
                == targetApp.processIdentifier
        else { return false }
        return promptForInteractiveAccessibility
            ? Permissions.ensureAccessibility()
            : Permissions.isAccessibilityTrusted()
    }

    private struct AccessibilityTextState: Equatable {
        let value: String
        let selectedRange: NSRange
    }

    private func activateAndWaitForTarget(
        _ targetApp: NSRunningApplication?,
        automaticGeneration: AutomaticGeneration?,
        isValid: @MainActor () -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, isValid() else { return false }
        guard let targetApp else {
            return deliveryIsAllowed(
                automaticGeneration: automaticGeneration,
                targetApp: nil,
                promptForInteractiveAccessibility: false)
        }
        activate(targetApp)
        for _ in 0..<50 {
            guard !Task.isCancelled, isValid() else { return false }
            if targetApp.isActive,
                NSWorkspace.shared.frontmostApplication?.processIdentifier
                    == targetApp.processIdentifier
            {
                return true
            }
            if let automaticGeneration,
                !automaticExpansionIsAllowed(
                    generation: automaticGeneration,
                    targetApp: targetApp)
            {
                return false
            }
            guard await wait(for: .milliseconds(20)) else { return false }
        }
        return false
    }

    private struct AccessibilityTarget {
        let element: AXUIElement
        let value: String
        let originalRange: NSRange
        let replacementRange: NSRange
    }

    private enum AccessibilityTargetState {
        case ready(AccessibilityTarget)
        case pending
        case unavailable
        case rejected
    }

    /// Rule 1: a renderer surface answers about its own model, so it is never written to over AX.
    private func replaceUsingAccessibility(
        _ injected: InjectedText,
        targetApp: NSRunningApplication?,
        expectedKeyword: String?,
        keywordLength: Int,
        automaticGeneration: AutomaticGeneration?,
        isValid: @MainActor () -> Bool
    ) async -> AccessibilityReplacement {
        guard let targetApp else { return .unavailable }
        let state = await accessibilityTarget(
            in: targetApp, expectedKeyword: expectedKeyword, keywordLength: keywordLength,
            automaticGeneration: automaticGeneration, isValid: isValid)
        guard isValid() else { return .rejected }
        guard case .ready(let target) = state else {
            if case .rejected = state { return .rejected }
            return .unavailable
        }

        guard setSelectedRange(target.replacementRange, in: target.element) else {
            return .unavailable
        }
        guard isValid() else { return .rejected }
        let setterError = AXUIElementSetAttributeValue(
            target.element,
            kAXSelectedTextAttribute as CFString,
            injected.text as CFString)
        // Skip extra AX reads on stalled (.cannotComplete) or dead (.invalidUIElement) targets.
        let observed: String? =
            switch setterError {
            case .cannotComplete, .invalidUIElement:
                nil
            default:
                stringValue(in: target.element)
            }
        let disposition = TextReplacementPolicy.accessibilityWriteDisposition(
            setterError: setterError,
            originalValue: target.value,
            replacementRange: target.replacementRange,
            insertedText: injected.text,
            observedValue: observed)
        guard isValid() else { return .rejected }
        switch disposition {
        case .delivered:
            _ = setSelectedRange(
                NSRange(
                    location: target.replacementRange.location + injected.caretPrefixLength, length: 0),
                in: target.element)
            return .delivered
        case .fallbackToEvents:
            if setterError != .invalidUIElement {
                _ = setSelectedRange(target.originalRange, in: target.element)
            }
            return .unavailable
        case .rejectWithoutFallback:
            if setterError != .cannotComplete {
                _ = setSelectedRange(target.originalRange, in: target.element)
            }
            return .rejected
        }
    }

    /// Rule 2: a renderer applies the keystroke before it says so, so a short lag is not a mismatch.
    private func accessibilityTarget(
        in targetApp: NSRunningApplication,
        expectedKeyword: String?,
        keywordLength: Int,
        automaticGeneration: AutomaticGeneration?,
        isValid: @MainActor () -> Bool
    ) async -> AccessibilityTargetState {
        for attempt in 0..<Self.convergenceAttempts {
            guard isValid() else { return .rejected }
            let state = inspectAccessibilityTarget(
                in: targetApp,
                expectedKeyword: expectedKeyword,
                keywordLength: keywordLength)
            guard case .pending = state else { return state }
            guard attempt < Self.convergenceAttempts - 1,
                automaticGeneration != nil, isValid(),
                await wait(for: Self.convergenceInterval)
            else { return .unavailable }
        }
        return .unavailable
    }

    private func inspectAccessibilityTarget(
        in targetApp: NSRunningApplication,
        expectedKeyword: String?,
        keywordLength: Int
    ) -> AccessibilityTargetState {
        guard let element = AccessibilityText.focusedElement(in: targetApp),
            !usesTextMarkerSelection(element),
            isAttributeSettable(kAXSelectedTextRangeAttribute, in: element),
            isAttributeSettable(kAXSelectedTextAttribute, in: element),
            let value = stringValue(in: element),
            let originalRange = selectedRange(in: element)
        else { return .unavailable }

        guard keywordLength > 0 else {
            // Offsets its own value cannot address are a broken tier, not proof the document moved.
            guard Range(originalRange, in: value) != nil else { return .unavailable }
            return .ready(
                AccessibilityTarget(
                    element: element, value: value, originalRange: originalRange,
                    replacementRange: originalRange))
        }
        guard let expectedKeyword, expectedKeyword.count == keywordLength else { return .rejected }
        switch TextReplacementPolicy.keywordState(
            value: value, selectedRange: originalRange, keyword: expectedKeyword)
        {
        case .matched(let replacementRange):
            return .ready(
                AccessibilityTarget(
                    element: element, value: value, originalRange: originalRange,
                    replacementRange: replacementRange))
        case .pending: return .pending
        case .rejected: return .rejected
        }
    }

    /// Web content and Monaco expose selection only as markers; their `AXValue` trails or is empty.
    private func usesTextMarkerSelection(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element,
                kAXSelectedTextMarkerRangeAttribute as CFString,
                &value) == .success,
            let value
        else { return false }
        return CFGetTypeID(value) == AXTextMarkerRangeGetTypeID()
    }

    /// A renderer, or AppKit handing us our own keystroke, converges in single-digit milliseconds.
    private static let convergenceAttempts = 8
    private static let convergenceInterval = Duration.milliseconds(5)

    /// After posting ⌘V, cancellation can revoke further input but cannot recall the paste.
    /// Keep the loan alive for the recipient even when the delivery task itself is cancelled.
    func waitForPostedPaste(
        _ lease: TemporaryPasteboardLease, hadPreviousState: Bool,
        isValid: @MainActor () -> Bool, landed: @MainActor () -> Bool?
    ) async -> Bool {
        var readStateAfterPaste = false
        var attempt = 0
        while attempt < PasteConfirmationPolicy.maximumPolls {
            guard lease.isOwned else { return false }
            guard !Task.isCancelled, isValid() else { break }
            if let changed = landed() {
                readStateAfterPaste = true
                if changed { return true }
            }
            if PasteConfirmationPolicy.acceptsUnconfirmedDelivery(
                attempt: attempt, hadPreviousState: hadPreviousState,
                readStateAfterPaste: readStateAfterPaste)
            {
                return true
            }
            guard await wait(for: PasteConfirmationPolicy.pollInterval) else { break }
            attempt += 1
        }

        // A cancelled Task.sleep throws immediately. Shield only the remaining bounded read
        // window, never AX polling, posting, cursor movement or success notification.
        let polls =
            hadPreviousState ? PasteConfirmationPolicy.maximumPolls : PasteConfirmationPolicy.minimumPolls
        if attempt < polls, lease.isOwned {
            await Task { @MainActor [delay, attempt] in
                for _ in attempt..<polls {
                    guard lease.isOwned else { return }
                    do {
                        try await delay(PasteConfirmationPolicy.pollInterval)
                    } catch {
                        return
                    }
                }
            }.value
        }
        return false
    }

    private func accessibilityTextState(
        in targetApp: NSRunningApplication?
    ) -> AccessibilityTextState? {
        guard let targetApp,
            let element = AccessibilityText.focusedElement(in: targetApp),
            !usesTextMarkerSelection(element),
            let value = stringValue(in: element),
            let selectedRange = selectedRange(in: element)
        else { return nil }
        return AccessibilityTextState(value: value, selectedRange: selectedRange)
    }

    private func stringValue(in element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element,
                kAXValueAttribute as CFString,
                &value) == .success
        else { return nil }
        return value as? String
    }

    private func selectedRange(in element: AXUIElement) -> NSRange? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element,
                kAXSelectedTextRangeAttribute as CFString,
                &value) == .success,
            let value,
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }

        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cfRange else { return nil }
        var range = CFRange()
        guard AXValueGetValue(axValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private func setSelectedRange(_ range: NSRange, in element: AXUIElement) -> Bool {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &cfRange) else { return false }
        return AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            value) == .success
    }

    private func isAttributeSettable(_ attribute: String, in element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard
            AXUIElementIsAttributeSettable(
                element,
                attribute as CFString,
                &settable) == .success
        else { return false }
        return settable.boolValue
    }

    private func activate(_ targetApp: NSRunningApplication?) {
        guard targetApp?.isTerminated == false else { return }
        targetApp?.activate()
    }

    private func selection(in target: InjectionTarget?) -> String {
        switch target {
        case .ownEditor(let editor): return editor.injectableSelection
        case .external(let app): return selectedText(in: app) ?? ""
        case nil: return ""
        }
    }

    private func selectedText(in targetApp: NSRunningApplication?) -> String? {
        guard Permissions.isAccessibilityTrusted(), let targetApp else { return nil }
        return AccessibilityText.selection(in: targetApp)
    }

    func canAutoType(in app: NSRunningApplication, element: CFTypeRef) -> Bool {
        guard !isDrainingForTermination, targetAcceptsInjection(app), Permissions.isAccessibilityTrusted(),
            NSWorkspace.shared.frontmostApplication == app,
            let field = AccessibilityText.focusedElement(in: app), CFEqual(element, field) else { return false }
        var role: CFTypeRef?
        var subrole: CFTypeRef?
        var editable = DarwinBoolean(false)
        let result = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        guard result == .attributeUnsupported || (result == .success && subrole is String),
            subrole as? String != kAXSecureTextFieldSubrole,
            AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role) == .success,
            let name = role as? String, name == kAXTextFieldRole || name == kAXTextAreaRole,
            AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &editable) == .success
        else { return false }
        return editable.boolValue
    }

    func autoType(
        _ text: String, in app: NSRunningApplication, element: CFTypeRef,
        valid: @escaping @MainActor () -> Bool, stopped: @escaping @MainActor () -> Void
    ) {
        guard !isDelivering, !isDrainingForTermination else { return }
        deliveryQueue.enqueue(isAutomatic: false) { [weak self] in
            guard let self else { return }
            let finished = await AutoTypePolicy.deliver(text) {
                valid() && self.canAutoType(in: app, element: element)
            } send: { character in
                guard let events = self.makeUnicodeEvents(character) else { return false }
                for pair in events { self.post(pair, targetApp: app) }
                return true
            }
            if !finished, !Task.isCancelled { stopped() }
        }
    }

    private func makeUnicodeEvents(_ text: String) -> [[CGEvent]]? {
        guard !text.isEmpty else { return [] }
        var groups: [[CGEvent]] = []
        for chunk in UnicodeTypingChunk.split(text) {
            guard let pair = makeUnicodeEvent(chunk) else { return nil }
            groups.append(pair)
        }
        return groups
    }

    private func makeUnicodeEvent(_ chunk: [UniChar]) -> [CGEvent]? {
        let source = CGEventSource(stateID: .combinedSessionState)
        var characters = chunk
        guard
            let down = CGEvent(
                keyboardEventSource: source,
                virtualKey: 0,
                keyDown: true),
            let up = CGEvent(
                keyboardEventSource: source,
                virtualKey: 0,
                keyDown: false)
        else { return nil }
        // The source inherits held modifiers, and a hotkey's are still down while this types.
        down.flags = []
        up.flags = []
        tag(down)
        tag(up)
        down.keyboardSetUnicodeString(
            stringLength: characters.count,
            unicodeString: &characters)
        up.keyboardSetUnicodeString(
            stringLength: characters.count,
            unicodeString: &characters)
        return [down, up]
    }

    private func makeDeletionEvents(count: Int) -> [[CGEvent]]? {
        var events: [[CGEvent]] = []
        events.reserveCapacity(count)
        for _ in 0..<count {
            guard let pair = makeKeyEvents(code: CGKeyCode(kVK_Delete)) else { return nil }
            events.append(pair)
        }
        return events
    }

    private func makeKeyEvents(
        code: CGKeyCode,
        flags: CGEventFlags = []
    ) -> [CGEvent]? {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard
            let down = CGEvent(
                keyboardEventSource: source,
                virtualKey: code,
                keyDown: true),
            let up = CGEvent(
                keyboardEventSource: source,
                virtualKey: code,
                keyDown: false)
        else { return nil }
        down.flags = flags
        up.flags = flags
        tag(down)
        tag(up)
        return [down, up]
    }

    private func postKey(code: CGKeyCode, targetApp: NSRunningApplication?) -> Bool {
        guard let events = makeKeyEvents(code: code) else { return false }
        post(events, targetApp: targetApp)
        return true
    }

    private func tag(_ event: CGEvent) {
        event.setIntegerValueField(
            .eventSourceUserData,
            value: Paster.szcastEventTag)
    }

    private func post(_ events: [CGEvent], targetApp: NSRunningApplication?) {
        for event in events { post(event, targetApp: targetApp) }
    }

    private func post(_ event: CGEvent, targetApp: NSRunningApplication?) {
        if let pid = targetApp?.processIdentifier {
            event.postToPid(pid)
        } else {
            event.post(tap: .cghidEventTap)
        }
    }

    private func wait(for duration: Duration) async -> Bool {
        do {
            try await delay(duration)
            return !Task.isCancelled
        } catch {
            return false
        }
    }
}

enum PasteConfirmationPolicy {
    static let pollInterval = Duration.milliseconds(25)
    static let minimumPolls = 15
    static let maximumPolls = 80

    static func acceptsUnconfirmedDelivery(
        attempt: Int,
        hadPreviousState: Bool,
        readStateAfterPaste: Bool
    ) -> Bool {
        attempt >= minimumPolls && (!hadPreviousState || !readStateAfterPaste)
    }
}

@MainActor
final class DeliveryQueue {
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var tail: (id: UUID, task: Task<Void, Never>)?
    private var automaticTaskID: UUID?

    var isIdle: Bool { tasks.isEmpty }

    func enqueue(
        isAutomatic: Bool,
        operation: @escaping @MainActor () async -> Void
    ) {
        let id = UUID()
        let predecessor = tail?.task
        let task = Task { @MainActor [weak self] in
            await predecessor?.value
            guard let self else { return }
            defer { self.finish(id: id) }
            guard !Task.isCancelled else { return }
            await operation()
        }
        tasks[id] = task
        tail = (id, task)
        if isAutomatic { automaticTaskID = id }
    }

    func cancelAutomatic() {
        guard let automaticTaskID else { return }
        tasks[automaticTaskID]?.cancel()
        self.automaticTaskID = nil
    }

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        tail = nil
        automaticTaskID = nil
    }

    func cancelPendingAndDrain() async {
        for task in tasks.values { task.cancel() }
        await tail?.task.value
    }

    func drain() async {
        while let task = tail?.task {
            await task.value
        }
    }

    private func finish(id: UUID) {
        tasks.removeValue(forKey: id)
        if automaticTaskID == id { automaticTaskID = nil }
        if tail?.id == id { tail = nil }
    }
}

@MainActor
protocol PasteboardAccess: AnyObject {
    var changeCount: Int { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
    @discardableResult func clearContents() -> Int
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
}

extension NSPasteboard: PasteboardAccess {}

/// Follows only writes and restores made by the injector, never a new external copy.
@MainActor
final class PasteboardCheckpoint {
    private let pasteboard: any PasteboardAccess
    private var expected: Int

    fileprivate init(_ pasteboard: any PasteboardAccess) {
        self.pasteboard = pasteboard
        expected = pasteboard.changeCount
    }

    var isCurrent: Bool { pasteboard.changeCount == expected }

    fileprivate func advance(from previous: Int, to next: Int) {
        if expected == previous { expected = next }
    }
}

@MainActor
final class TemporaryPasteboardLease {
    enum RestoreResult: Equatable {
        case restored(changeCount: Int)
        case superseded
        case failed
    }

    private let pasteboard: any PasteboardAccess
    fileprivate let ownedChangeCount: Int
    private let original: PasteboardSnapshot
    private var restoreReceipt: Int?
    private var isFinished = false

    var isOwned: Bool {
        !isFinished && pasteboard.changeCount == (restoreReceipt ?? ownedChangeCount)
    }

    private init(
        pasteboard: any PasteboardAccess,
        ownedChangeCount: Int,
        original: PasteboardSnapshot
    ) {
        self.pasteboard = pasteboard
        self.ownedChangeCount = ownedChangeCount
        self.original = original
    }

    static func begin(
        text: String,
        pasteboard: any PasteboardAccess,
        isValid: @MainActor () -> Bool = { true },
        onMutation: (Int) -> Void = { _ in }
    ) -> TemporaryPasteboardLease? {
        let marker = Data(UUID().uuidString.utf8)
        guard isValid(), let snapshot = PasteboardSnapshot(pasteboard: pasteboard),
            let temporaryItem = PasteboardSnapshot.temporaryItem(carrying: text),
            temporaryItem.setData(marker, forType: ClipboardManager.internalType),
            let originalItems = snapshot.pasteboardItems(),
            isValid(), pasteboard.changeCount == snapshot.changeCount
        else { return nil }

        let cleared = pasteboard.clearContents()
        guard pasteboard.changeCount == cleared else { return nil }
        guard pasteboard.writeObjects([temporaryItem]) else {
            if pasteboard.changeCount == cleared,
                originalItems.isEmpty || pasteboard.writeObjects(originalItems),
                pasteboard.changeCount == cleared
            {
                onMutation(cleared)
            }
            return nil
        }
        let ownedChangeCount = pasteboard.changeCount
        guard pasteboard.pasteboardItems?.first?.data(forType: ClipboardManager.internalType) == marker,
            pasteboard.changeCount == ownedChangeCount
        else { return nil }
        onMutation(ownedChangeCount)
        return TemporaryPasteboardLease(
            pasteboard: pasteboard,
            ownedChangeCount: ownedChangeCount,
            original: snapshot)
    }

    /// The lent board holds nothing of the original, so restoring rewrites the snapshot whole.
    func restoreIfOwned() -> RestoreResult {
        guard !isFinished else { return .superseded }
        let expectedChangeCount = restoreReceipt ?? ownedChangeCount
        guard pasteboard.changeCount == expectedChangeCount else {
            isFinished = true
            return .superseded
        }
        guard let items = original.pasteboardItems() else { return .failed }
        let cleared: Int
        if let restoreReceipt {
            cleared = restoreReceipt
        } else {
            guard pasteboard.changeCount == ownedChangeCount else {
                isFinished = true
                return .superseded
            }
            cleared = pasteboard.clearContents()
            guard pasteboard.changeCount == cleared else {
                isFinished = true
                return .superseded
            }
            restoreReceipt = cleared
        }
        guard items.isEmpty || pasteboard.writeObjects(items) else {
            guard pasteboard.changeCount == cleared else {
                isFinished = true
                return .superseded
            }
            return .failed
        }
        // Only clearContents returned an ownership receipt. A later sample can belong to
        // a writer that replaced our restore before writeObjects even returned.
        guard pasteboard.changeCount == cleared else {
            isFinished = true
            return .superseded
        }
        isFinished = true
        return .restored(changeCount: cleared)
    }
}

@MainActor
struct PasteboardSnapshot {
    struct Item {
        let values: [(type: NSPasteboard.PasteboardType, data: Data)]
    }

    let items: [Item]
    let changeCount: Int

    var firstStringData: Data? {
        items.first?.values.first { $0.type == .string }?.data
    }

    init?(pasteboard: any PasteboardAccess) {
        let changeCount = pasteboard.changeCount
        var items: [Item] = []
        for pasteboardItem in pasteboard.pasteboardItems ?? [] {
            var values: [(type: NSPasteboard.PasteboardType, data: Data)] = []
            for type in pasteboardItem.types {
                guard let data = pasteboardItem.data(forType: type) else { return nil }
                values.append((type: type, data: data))
            }
            items.append(Item(values: values))
        }
        guard pasteboard.changeCount == changeCount else { return nil }
        self.items = items
        self.changeCount = changeCount
    }

    /// A kept `public.html` is the flavour a Chromium editor prefers, so we lend the text alone.
    /// Stamps Transient/AutoGenerated/internal markers so clipboard managers ignore temporary leases.
    static func temporaryItem(carrying text: String) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string),
            item.setData(Data(), forType: ClipboardManager.internalType)
        else { return nil }
        _ = item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        _ = item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        if let rtf = richTextData(for: text) {
            item.setData(rtf, forType: .rtf)
        }
        return item
    }

    private static let markdownLinkRegex = try? NSRegularExpression(pattern: #"\[[^\[\]\n]+\]\(https?://[^\s\)]+\)"#)
    private static let markdownBoldRegex = try? NSRegularExpression(pattern: #"\*\*\S(?:.*?\S)?\*\*"#)
    private static let markdownHeadingRegex = try? NSRegularExpression(pattern: #"(?m)^#{1,3}\s+[A-Za-z][^\n]*"#)

    static func richTextData(for text: String) -> Data? {
        guard !text.isEmpty, !text.contains("```") else { return nil }
        let searchRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let hasMarkdown =
            (markdownBoldRegex?.firstMatch(in: text, options: [], range: searchRange) != nil)
            || (markdownLinkRegex?.firstMatch(in: text, options: [], range: searchRange) != nil)
            || (markdownHeadingRegex?.firstMatch(in: text, options: [], range: searchRange) != nil)
        guard hasMarkdown else {
            return nil
        }
        guard let attributed = try? NSAttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return nil }
        let range = NSRange(location: 0, length: attributed.length)
        guard range.length > 0 else { return nil }
        return try? attributed.data(
            from: range,
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
    }

    func pasteboardItems() -> [NSPasteboardItem]? {
        var pasteboardItems: [NSPasteboardItem] = []
        pasteboardItems.reserveCapacity(items.count)
        for item in items {
            let pasteboardItem = NSPasteboardItem()
            for value in item.values {
                guard pasteboardItem.setData(value.data, forType: value.type) else { return nil }
            }
            pasteboardItems.append(pasteboardItem)
        }
        return pasteboardItems
    }
}
