import AppKit
import Carbon.HIToolbox

enum Paster {
    /// Stamped on szcast's own synthetic keystrokes so the snippet keyword tap can skip them.
    static let szcastEventTag: Int64 = 0x54494E59

    /// Ownership stamp captured when a paste request writes to the pasteboard.
    struct DeliveryStamp: Equatable, Sendable {
        let requestID: UInt64
        let targetPID: pid_t?
        let expectedChangeCount: Int
    }

    @MainActor private static var activeDeliveryID: UInt64 = 0

    private struct PendingRestore {
        let owner: DeliveryStamp
        let original: [[NSPasteboard.PasteboardType: Data]]
        var preparingRequest: UInt64?
        var restoreDue = false
    }

    @MainActor private static var pendingRestores: [NSPasteboard.Name: PendingRestore] = [:]

    /// New requests retire keys immediately. Only a new write supersedes a pending restore.
    @MainActor @discardableResult
    static func beginDelivery() -> UInt64 {
        activeDeliveryID &+= 1
        return activeDeliveryID
    }

    @MainActor
    static func isDeliveryCurrent(_ requestID: UInt64) -> Bool {
        activeDeliveryID == requestID
    }

    @MainActor
    static func isStampCurrent(
        _ stamp: DeliveryStamp,
        currentChangeCount: Int,
        targetPID: pid_t?,
        targetIsTerminated: Bool,
        targetIsActive: Bool,
        isValid: @MainActor () -> Bool = { true }
    ) -> Bool {
        guard isDeliveryCurrent(stamp.requestID),
              isValid(),
              currentChangeCount == stamp.expectedChangeCount,
              !targetIsTerminated,
              targetIsActive,
              let expectedPID = stamp.targetPID, expectedPID == targetPID
        else { return false }
        return true
    }

    @MainActor
    private static func isStampCurrent(
        _ stamp: DeliveryStamp, app: NSRunningApplication?, isValid: @MainActor () -> Bool = { true }
    ) -> Bool {
        guard let app else { return false }
        return isStampCurrent(
            stamp, currentChangeCount: NSPasteboard.general.changeCount,
            targetPID: app.processIdentifier, targetIsTerminated: app.isTerminated,
            targetIsActive: app.isActive, isValid: isValid)
    }

    // Only the terminal delivery path reports supersession. Delayed keys and restores just stop.
    @MainActor
    static func canContinueDictation(
        _ requestID: UInt64, isValid: @MainActor () -> Bool,
        completion: @MainActor (DictationPasteOutcome) -> Void
    ) -> Bool {
        guard isValid() else { return false }
        guard isDeliveryCurrent(requestID) else {
            completion(.fallback(.suppressedByNewerWrite))
            return false
        }
        return true
    }

    @MainActor
    static func postCursorSteps(
        _ count: Int, whileCurrent: @MainActor () -> Bool, post: @MainActor () -> Void
    ) {
        guard count > 0 else { return }
        for _ in 0..<count {
            guard whileCurrent() else { return }
            post()
        }
    }

    @MainActor
    private static func moveCursor(
        _ offset: Int?, stamp: DeliveryStamp, app: NSRunningApplication?, isValid: @MainActor () -> Bool
    ) {
        guard let offset, let app else { return }
        postCursorSteps(min(offset, 40), whileCurrent: {
            isStampCurrent(stamp, app: app, isValid: isValid)
        }) {
            postLeftArrow(toPid: app.processIdentifier)
        }
    }

    @MainActor
    static func canRestorePasteboard(
        requestID: UInt64,
        expectedChangeCount: Int,
        currentChangeCount: Int
    ) -> Bool {
        isDeliveryCurrent(requestID) && currentChangeCount == expectedChangeCount
    }

    /// Covers the gap between `activate()` returning and the target app accepting a keystroke.
    private static let activationDelay: TimeInterval = 0.08

    /// Shorter: no activation to wait on, only the pasteboard write reaching the target's process.
    private static let directPostDelay: TimeInterval = 0.05

    enum Delivery: Equatable, Sendable {
        case activate(delay: TimeInterval = activationDelay)
        case inPlace
    }

    /// Write the item and paste it into `previousApp`, activating it so ⌘V lands there.
    @MainActor @discardableResult
    static func paste(
        _ item: ClipboardItem, store: ClipboardStore, previousApp: NSRunningApplication?
    ) -> Bool {
        let target = previousApp ?? NSWorkspace.shared.frontmostApplication
        let requestID = beginDelivery()
        guard let count = writeItem(item, store: store, to: .general) else { return false }
        let stamp = DeliveryStamp(
            requestID: requestID,
            targetPID: target?.processIdentifier,
            expectedChangeCount: count
        )
        store.promote(item)
        target?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + activationDelay) {
            guard isStampCurrent(stamp, app: target) else { return }
            postCommandV(toPid: target?.processIdentifier)
        }
        return true
    }

    @MainActor @discardableResult
    static func paste(
        _ item: ClipboardItem, store: ClipboardStore, into target: InjectionTarget?
    ) -> Bool {
        guard copy(item, store: store) else { return false }
        pasteContents(into: target)
        return true
    }

    /// Paste only the item's text, so a file arrives as its path and the receiver's style applies.
    @MainActor @discardableResult
    static func pastePlainText(
        _ item: ClipboardItem, store: ClipboardStore, previousApp: NSRunningApplication?
    ) -> Bool {
        guard let text = item.plainText else { return false }
        pasteString(text, previousApp: previousApp)
        store.promote(item)
        return true
    }

    @MainActor @discardableResult
    static func pastePlainText(
        _ item: ClipboardItem, store: ClipboardStore, into target: InjectionTarget?
    ) -> Bool {
        guard let text = item.plainText else { return false }
        pasteString(text, into: target)
        store.promote(item)
        return true
    }

    /// Put the item on the pasteboard without pasting; the marker stops re-capture.
    @MainActor @discardableResult
    static func copy(_ item: ClipboardItem, store: ClipboardStore) -> Bool {
        beginDelivery()
        guard write(item, store: store) else { return false }
        store.promote(item)
        return true
    }

    private static func stripNullBytes(_ text: String) -> String {
        text.contains("\0") ? text.replacingOccurrences(of: "\0", with: "") : text
    }

    /// Put a string on the pasteboard unmarked, so it enters history like any other copy.
    /// Converts explicit Markdown spans to RTF unless `plainTextOnly` is requested (e.g. code/markdown editors).
    @MainActor @discardableResult
    static func copyPlainText(_ text: String, plainTextOnly: Bool = false) -> Bool {
        copyPlainTextReceipt(text, plainTextOnly: plainTextOnly) != nil
    }

    @MainActor
    static func copyPlainTextReceipt(_ text: String, plainTextOnly: Bool = false) -> Int? {
        beginDelivery()
        let text = stripNullBytes(text)
        let pb = NSPasteboard.general
        let initial = pb.changeCount
        var values: [(NSPasteboard.PasteboardType, Data)] = [(.string, Data(text.utf8))]
        if !plainTextOnly, let rtf = richTextData(for: text) { values.append((.rtf, rtf)) }
        return publish(values, to: pb, replacing: initial)
    }

    private static let markdownLinkRegex = try? NSRegularExpression(pattern: #"\[[^\[\]\n]+\]\(https?://[^\s\)]+\)"#)
    private static let markdownBoldRegex = try? NSRegularExpression(pattern: #"\*\*\S(?:.*?\S)?\*\*"#)
    private static let markdownHeadingRegex = try? NSRegularExpression(pattern: #"(?m)^#{1,3}\s+[A-Za-z][^\n]*"#)

    /// Distinguish balanced Markdown from literal brackets, hashes and arithmetic.
    static func shouldConvertMarkdownToRTF(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains("```") else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if let markdownBoldRegex, markdownBoldRegex.firstMatch(in: text, options: [], range: range) != nil {
            return true
        }
        if let markdownLinkRegex, markdownLinkRegex.firstMatch(in: text, options: [], range: range) != nil {
            return true
        }
        if let markdownHeadingRegex, markdownHeadingRegex.firstMatch(in: text, options: [], range: range) != nil {
            return true
        }
        return false
    }

    /// Converts explicit rich Markdown syntax to RTF data without mangling literal code/notes brackets or hashes.
    static func richTextData(for text: String) -> Data? {
        guard shouldConvertMarkdownToRTF(text) else {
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

    /// Put a secret string on the pasteboard tagged with standard macOS concealed and transient markers.
    /// Clipboard managers (including szcast's own ClipboardManager) ignore concealed copies.
    @MainActor @discardableResult
    static func copyConcealedText(_ text: String) -> Bool {
        beginDelivery()
        return writeString(text, concealed: true) != nil
    }

    /// Calibrates clipboard restore delay by target app class so Electron/Chromium/Terminal/Remote renderers finish reading ⌘V.
    static func pasteboardRestoreDelay(for bundleID: String?) -> TimeInterval {
        let lower = (bundleID ?? "").lowercased()
        let slowConsumerMarkers = [
            "vscode", "obsidian", "todesktop", "slack", "discord", "teams",
            "chrome", "safari", "arc", "zen", "firefox", "brave", "edgemac",
            "notion", "linear", "iterm", "terminal", "ghostty", "warp", "alacritty",
            "electron", "cef", "webview", "thebrowser", "antigravity", "screensharing"
        ]
        if slowConsumerMarkers.contains(where: { lower.contains($0) }) {
            return 0.45
        }
        return 0.28
    }

    /// Waits briefly for `activate()` to finish on loaded/8 GB Macs instead of dropping paste at 120 ms.
    @MainActor
    private static func waitUntilActive(
        _ app: NSRunningApplication?,
        timeoutMs: Int = 600,
        pollMs: Int = 15,
        isValid: @MainActor () -> Bool
    ) async -> Bool {
        guard let app, !app.isTerminated else { return false }
        let isOwn = app.bundleIdentifier == Bundle.main.bundleIdentifier
        let initialSettleMs = isOwn ? 35 : 60
        try? await Task.sleep(for: .milliseconds(initialSettleMs))
        var elapsed = initialSettleMs
        while elapsed <= timeoutMs {
            guard isValid(), !Task.isCancelled, !app.isTerminated else { return false }
            if app.isActive { return true }
            try? await Task.sleep(for: .milliseconds(pollMs))
            elapsed += pollMs
        }
        return !app.isTerminated && app.isActive
    }

    /// Dictation-aware paste delivery handling Apple Screen Sharing, opt-in third-party Remote Desktop / VM guests,
    /// Antigravity IDE text-marker landing witness confirmation, and atomic `changeCount` restore protection.
    @MainActor
    static func pasteDictation(
        _ text: String,
        previousApp: NSRunningApplication?,
        restorePasteboard: Bool,
        pressReturnAfter: Bool,
        plainTextOnly: Bool,
        remotePasteMode: RemoteDesktopPasteMode,
        cursorOffset: Int? = nil,
        isValid: @escaping @MainActor () -> Bool = { true },
        completion: @escaping @MainActor (DictationPasteOutcome) -> Void
    ) {
        guard isValid() else { return }
        let requestID = beginDelivery()
        let canContinue: @MainActor () -> Bool = {
            canContinueDictation(requestID, isValid: isValid, completion: completion)
        }
        let initialChange = NSPasteboard.general.changeCount
        let text = stripNullBytes(text)
        let app = previousApp ?? NSWorkspace.shared.frontmostApplication
        let bundleID = app?.bundleIdentifier

        if RemoteDesktopPastePolicy.isThirdPartyRemoteDesktopClient(bundleID: bundleID) {
            if remotePasteMode == .off {
                guard writeString(text, plainTextOnly: true, replacing: initialChange) != nil else {
                    completion(.fallback(.suppressedByNewerWrite))
                    return
                }
                completion(.fallback(.remoteCopied))
                return
            }
            guard let stamp = writeForPaste(
                text, requestID: requestID, targetPID: app?.processIdentifier,
                restoring: restorePasteboard, plainTextOnly: true, replacing: initialChange
            ) else {
                completion(.fallback(.suppressedByNewerWrite))
                return
            }
            app?.activate()
            let restoreDelay = max(pasteboardRestoreDelay(for: bundleID), pressReturnAfter ? 0.24 : 0.0)
            Task { @MainActor in
                let becameActive = await waitUntilActive(app, isValid: canContinue)
                guard canContinue() else {
                    restorePendingPaste(stamp)
                    return
                }
                guard NSPasteboard.general.changeCount == stamp.expectedChangeCount else {
                    discardPendingRestore(stamp)
                    completion(.fallback(.suppressedByNewerWrite))
                    return
                }
                guard becameActive, let app, !app.isTerminated else {
                    discardPendingRestore(stamp)
                    completion(.fallback(.standard))
                    return
                }
                if remotePasteMode == .controlV {
                    postControlV(toPid: app.processIdentifier)
                } else {
                    postCommandV(toPid: app.processIdentifier)
                }
                if let cursorOffset, cursorOffset > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                        postCursorSteps(cursorOffset, whileCurrent: {
                            isStampCurrent(stamp, app: app, isValid: isValid)
                        }) {
                            postLeftArrow(toPid: app.processIdentifier)
                        }
                    }
                }
                if pressReturnAfter {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                        guard isStampCurrent(stamp, app: app, isValid: isValid) else { return }
                        postReturn(toPid: app.processIdentifier)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + (pressReturnAfter ? 0.08 : 0.04)) {
                    guard canContinue() else { return }
                    completion(.pasted)
                }
                if restorePasteboard {
                    DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
                        restorePendingPaste(stamp)
                    }
                }
            }
            return
        }

        // Reserve synchronously: the previous restore can run before either task even starts.
        beginPastePreparation(requestID, replacing: initialChange)
        if RemoteDesktopPastePolicy.isAppleScreenSharing(bundleID: bundleID), let pid = app?.processIdentifier {
            Task { @MainActor in
                defer { endPastePreparation(requestID) }
                let state = await Task.detached(priority: .userInitiated) {
                    AccessibilityText.checkScreenSharingSharedClipboard(pid: pid)
                }.value
                guard canContinue() else { return }
                guard NSPasteboard.general.changeCount == initialChange else {
                    completion(.fallback(.suppressedByNewerWrite))
                    return
                }
                switch state {
                case .disabled:
                    guard writeString(text, plainTextOnly: true, replacing: initialChange) != nil else {
                        completion(.fallback(.suppressedByNewerWrite))
                        return
                    }
                    completion(.fallback(.screenSharingClipboardOff))
                    return
                case .unreadable:
                    guard writeString(text, plainTextOnly: true, replacing: initialChange) != nil else {
                        completion(.fallback(.suppressedByNewerWrite))
                        return
                    }
                    completion(.fallback(.screenSharingClipboardUnreadable))
                    return
                case .enabled:
                    break
                }

                guard let stamp = writeForPaste(
                    text, requestID: requestID, targetPID: pid,
                    restoring: restorePasteboard, plainTextOnly: true, replacing: initialChange
                ) else {
                    completion(.fallback(.suppressedByNewerWrite))
                    return
                }
                app?.activate()
                let becameActive = await waitUntilActive(app, isValid: canContinue)
                guard canContinue(), !Task.isCancelled else {
                    restorePendingPaste(stamp)
                    return
                }
                guard NSPasteboard.general.changeCount == stamp.expectedChangeCount else {
                    discardPendingRestore(stamp)
                    completion(.fallback(.suppressedByNewerWrite))
                    return
                }
                guard becameActive, app?.isTerminated != true else {
                    discardPendingRestore(stamp)
                    completion(.fallback(.standard))
                    return
                }
                postCommandV(toPid: pid)
                let delay = max(pasteboardRestoreDelay(for: bundleID), 0.36)
                await finishPostedPaste(stamp: stamp, delay: delay) {
                    if pressReturnAfter {
                        try? await Task.sleep(for: .milliseconds(40))
                        if isStampCurrent(stamp, app: app, isValid: isValid) {
                            postReturn(toPid: pid)
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(pressReturnAfter ? 80 : 40))
                    guard canContinue() else { return }
                    moveCursor(cursorOffset, stamp: stamp, app: app, isValid: isValid)
                    completion(.pasted)
                }
            }
            return
        }

        let isAntigravity = RemoteDesktopPastePolicy.isAntigravityIDE(bundleID: bundleID)
        Task { @MainActor in
            defer { endPastePreparation(requestID) }
            let baselineSignature: AccessibilityText.TextLandingSignature?
            if isAntigravity, !text.isEmpty, Permissions.ensureAccessibility(), let pid = app?.processIdentifier {
                baselineSignature = await Task.detached(priority: .userInitiated) {
                    AccessibilityText.readTextLandingSignature(pid: pid)
                }.value
            } else {
                baselineSignature = nil
            }

            guard canContinue() else { return }
            guard NSPasteboard.general.changeCount == initialChange else {
                completion(.fallback(.suppressedByNewerWrite))
                return
            }
            guard let stamp = writeForPaste(
                text, requestID: requestID, targetPID: app?.processIdentifier,
                restoring: restorePasteboard, plainTextOnly: plainTextOnly, replacing: initialChange
            ) else {
                completion(.fallback(.suppressedByNewerWrite))
                return
            }
            app?.activate()
            let becameActive = await waitUntilActive(app, isValid: canContinue)
            guard canContinue(), !Task.isCancelled else {
                restorePendingPaste(stamp)
                return
            }
            guard NSPasteboard.general.changeCount == stamp.expectedChangeCount else {
                discardPendingRestore(stamp)
                completion(.fallback(.suppressedByNewerWrite))
                return
            }

            guard becameActive, let app, !app.isTerminated else {
                discardPendingRestore(stamp)
                completion(.fallback(.standard))
                return
            }
            let modifiersClear = await waitForModifiersReleased(isValid: {
                canContinue() && !Task.isCancelled
                    && NSPasteboard.general.changeCount == stamp.expectedChangeCount
            })
            guard canContinue(), !Task.isCancelled else {
                restorePendingPaste(stamp)
                return
            }
            guard NSPasteboard.general.changeCount == stamp.expectedChangeCount else {
                discardPendingRestore(stamp)
                completion(.fallback(.suppressedByNewerWrite))
                return
            }
            guard modifiersClear else {
                discardPendingRestore(stamp)
                completion(.fallback(.standard))
                return
            }
            postCommandV(toPid: app.processIdentifier)
            let delay = max(pasteboardRestoreDelay(for: bundleID), pressReturnAfter ? 0.24 : 0.0)
            await finishPostedPaste(stamp: stamp, delay: delay) {
                if pressReturnAfter {
                    try? await Task.sleep(for: .milliseconds(40))
                    if isStampCurrent(stamp, app: app, isValid: isValid) {
                        postReturn(toPid: app.processIdentifier)
                    }
                }

                if isAntigravity, let baseline = baselineSignature {
                    let pid = app.processIdentifier
                    // Witness probe off main verifies whether the Antigravity editor/agent box grew cleanly (#5137).
                    try? await Task.sleep(for: .milliseconds(80))
                    let afterSig = await Task.detached(priority: .userInitiated) {
                        AccessibilityText.readTextLandingSignature(pid: pid)
                    }.value
                    _ = afterSig?.indicatesChange(comparedTo: baseline)
                } else {
                    try? await Task.sleep(for: .milliseconds(pressReturnAfter ? 80 : 40))
                }

                guard canContinue() else { return }
                moveCursor(cursorOffset, stamp: stamp, app: app, isValid: isValid)
                completion(.pasted)
            }
        }
    }

    /// Waits briefly for held Shift/Cmd/Option/Control keys to release so automatic paste never fires a modified chord.
    @MainActor
    private static func waitForModifiersReleased(
        maxWait: Duration = .milliseconds(1_200),
        isValid: @MainActor () -> Bool
    ) async -> Bool {
        let heldMask: CGEventFlags = [.maskShift, .maskCommand, .maskAlternate, .maskControl]
        let clock = ContinuousClock()
        let deadline = clock.now + maxWait
        while !CGEventSource.flagsState(.combinedSessionState).isDisjoint(with: heldMask) {
            guard isValid(), clock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return isValid()
    }

    /// String counterpart of `paste`, marker-stamped so transient pastes do not enter clipboard managers.
    /// Optionally restores the user's prior pasteboard after the target consumes ⌘V and posts Return.
    @MainActor
    static func pasteString(
        _ text: String,
        previousApp: NSRunningApplication?,
        concealed: Bool = false,
        restorePasteboard: Bool = false,
        pressReturnAfter: Bool = false,
        plainTextOnly: Bool = false,
        completion: (@MainActor () -> Void)? = nil
    ) {
        let requestID = beginDelivery()
        let text = stripNullBytes(text)
        let initial = NSPasteboard.general.changeCount
        let app = previousApp ?? NSWorkspace.shared.frontmostApplication
        guard let stamp = writeForPaste(
            text, requestID: requestID, targetPID: app?.processIdentifier, restoring: restorePasteboard,
            concealed: concealed, plainTextOnly: plainTextOnly, replacing: initial
        ) else { return }
        app?.activate()
        let delay = app == nil || app?.bundleIdentifier == Bundle.main.bundleIdentifier ? directPostDelay : 0.12
        let restoreDelay = max(
            pasteboardRestoreDelay(for: app?.bundleIdentifier),
            pressReturnAfter ? 0.24 : 0.0
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard isStampCurrent(stamp, app: app) else {
                restorePendingPaste(stamp)
                return
            }
            postCommandV(toPid: app?.processIdentifier)
            if pressReturnAfter {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    guard isStampCurrent(stamp, app: app) else { return }
                    postReturn(toPid: app?.processIdentifier)
                }
            }
            if let completion {
                DispatchQueue.main.asyncAfter(deadline: .now() + (pressReturnAfter ? 0.08 : 0.04)) {
                    guard isDeliveryCurrent(requestID),
                          NSPasteboard.general.changeCount == stamp.expectedChangeCount
                    else { return }
                    completion()
                }
            }
            if restorePasteboard {
                DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
                    restorePendingPaste(stamp)
                }
            }
        }
    }

    @MainActor
    static func writeForPaste(
        _ text: String, requestID: UInt64, targetPID: pid_t?, restoring: Bool,
        concealed: Bool = false, plainTextOnly: Bool, replacing initial: Int,
        to board: NSPasteboard = .general
    ) -> DeliveryStamp? {
        guard isDeliveryCurrent(requestID), board.changeCount == initial else { return nil }
        let original: [[NSPasteboard.PasteboardType: Data]]?
        if !restoring {
            original = nil
        } else if let pending = pendingRestores[board.name], pending.owner.expectedChangeCount == initial {
            original = pending.original
        } else {
            original = snapshotPasteboard(from: board)
        }
        guard isDeliveryCurrent(requestID),
            let owned = writeString(
                text, concealed: concealed, transient: restoring, plainTextOnly: plainTextOnly,
                replacing: initial, to: board)
        else { return nil }
        let stamp = DeliveryStamp(requestID: requestID, targetPID: targetPID, expectedChangeCount: owned)
        if let original {
            pendingRestores[board.name] = PendingRestore(owner: stamp, original: original)
        }
        return stamp
    }

    @MainActor
    private static func discardPendingRestore(_ stamp: DeliveryStamp, on board: NSPasteboard = .general) {
        guard pendingRestores[board.name]?.owner == stamp else { return }
        pendingRestores[board.name] = nil
    }

    // While checking the target, don't mistake our previous restore for an external copy.
    // Publication consumes the reservation; abandoning it replays only an already-due restore.
    @MainActor
    static func beginPastePreparation(
        _ requestID: UInt64, replacing count: Int, on board: NSPasteboard = .general
    ) {
        guard isDeliveryCurrent(requestID), board.changeCount == count,
            pendingRestores[board.name]?.owner.expectedChangeCount == count
        else { return }
        pendingRestores[board.name]?.preparingRequest = requestID
    }

    @MainActor
    static func endPastePreparation(_ requestID: UInt64, on board: NSPasteboard = .general) {
        guard let pending = pendingRestores[board.name], pending.preparingRequest == requestID else { return }
        pendingRestores[board.name]?.preparingRequest = nil
        if pending.restoreDue { restorePendingPaste(pending.owner, to: board) }
    }

    @MainActor @discardableResult
    static func restorePendingPaste(_ stamp: DeliveryStamp, to board: NSPasteboard = .general) -> Bool {
        guard let pending = pendingRestores[board.name], pending.owner == stamp else { return false }
        if let preparing = pending.preparingRequest, isDeliveryCurrent(preparing),
            board.changeCount == stamp.expectedChangeCount
        {
            pendingRestores[board.name]?.restoreDue = true
            return false
        }
        pendingRestores[board.name] = nil
        return restorePasteboardIfUnchanged(
            pending.original, expectedChangeCount: stamp.expectedChangeCount, to: board)
    }

    @MainActor
    static func snapshotPasteboard(from pb: NSPasteboard = .general) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pb.pasteboardItems, !items.isEmpty else { return [] }
        return items.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }
    }

    @MainActor @discardableResult
    static func restorePasteboardIfUnchanged(
        _ snapshot: [[NSPasteboard.PasteboardType: Data]],
        expectedChangeCount: Int,
        requestID: UInt64? = nil,
        to pb: NSPasteboard = .general
    ) -> Bool {
        if let requestID, !canRestorePasteboard(
            requestID: requestID,
            expectedChangeCount: expectedChangeCount,
            currentChangeCount: pb.changeCount
        ) {
            return false
        }
        guard pb.changeCount == expectedChangeCount else { return false }
        pb.clearContents()
        guard !snapshot.isEmpty else { return true }
        let items: [NSPasteboardItem] = snapshot.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry {
                item.setData(data, forType: type)
            }
            item.setData(Data(), forType: ClipboardManager.internalType)
            return item
        }
        return pb.writeObjects(items)
    }

    @MainActor
    static func postReturn(toPid pid: pid_t? = nil) {
        guard Permissions.ensureAccessibility() else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: false)
        else { return }
        down.setIntegerValueField(.eventSourceUserData, value: szcastEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: szcastEventTag)
        if let pid {
            down.postToPid(pid)
            up.postToPid(pid)
        } else {
            down.post(tap: .cgAnnotatedSessionEventTap)
            up.post(tap: .cgAnnotatedSessionEventTap)
        }
    }

    @MainActor
    static func pasteFile(_ url: URL, previousApp: NSRunningApplication?) {
        let target = previousApp ?? NSWorkspace.shared.frontmostApplication
        let requestID = beginDelivery()
        let pb = NSPasteboard.general
        guard let count = publish(
            [(.fileURL, url.dataRepresentation), (.string, Data(url.path.utf8))],
            to: pb, replacing: pb.changeCount
        ) else { return }
        let stamp = DeliveryStamp(
            requestID: requestID,
            targetPID: target?.processIdentifier,
            expectedChangeCount: count
        )
        target?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + activationDelay) {
            guard isStampCurrent(stamp, app: target) else { return }
            postCommandV(toPid: target?.processIdentifier)
        }
    }

    @MainActor
    static func pasteString(
        _ text: String, into target: InjectionTarget?, delivery: Delivery = .activate(),
        concealed: Bool = false, plainTextOnly: Bool = false
    ) {
        beginDelivery()
        guard writeString(text, concealed: concealed, plainTextOnly: plainTextOnly) != nil else { return }
        pasteContents(into: target, delivery: delivery)
    }

    @MainActor
    static func pasteFile(_ url: URL, into target: InjectionTarget?) {
        beginDelivery()
        let pb = NSPasteboard.general
        guard publish(
            [(.fileURL, url.dataRepresentation), (.string, Data(url.path.utf8))],
            to: pb, replacing: pb.changeCount
        ) != nil else { return }
        pasteContents(into: target)
    }

    /// A nonactivating editor can own the caret while another app is frontmost.
    @MainActor
    static func pasteContents(
        into target: InjectionTarget?, delivery: Delivery = .activate(),
        on board: NSPasteboard = .general,
        post: @escaping @MainActor (pid_t) -> Bool = { postCommandV(toPid: $0) },
        completion: (@MainActor (Bool, Int) -> Void)? = nil
    ) {
        let requestID = beginDelivery()
        let count = board.changeCount
        if let editor = target?.ownEditor {
            let ready =
                editor.isEditable && editor.window?.isVisible == true
                && editor.window?.firstResponder === editor
            if ready { editor.paste(nil) }
            completion?(ready, count)
            return
        }
        guard let app = target?.externalApp, !app.isTerminated else {
            completion?(false, count)
            return
        }
        let pid = app.processIdentifier
        let delay: TimeInterval
        switch delivery {
        case .activate(let interval):
            app.activate()
            delay = interval
        case .inPlace:
            delay = directPostDelay
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard isDeliveryCurrent(requestID), board.changeCount == count, !app.isTerminated,
                NSRunningApplication(processIdentifier: pid) == app
            else {
                completion?(false, count)
                return
            }
            if case .activate = delivery, NSWorkspace.shared.frontmostApplication != app {
                completion?(false, count)
                return
            }
            let posted = post(pid)
            completion?(posted, count)
        }
    }

    @MainActor
    static func copyString(_ text: String) {
        beginDelivery()
        writeString(text)
    }

    /// String counterpart of `pasteInPlace`; the palette stays frontmost.
    @MainActor
    static func pasteStringInPlace(_ text: String, into app: NSRunningApplication?) {
        let requestID = beginDelivery()
        guard let pid = app?.processIdentifier, let expectedChangeCount = writeString(text) else { return }
        let stamp = DeliveryStamp(
            requestID: requestID,
            targetPID: pid,
            expectedChangeCount: expectedChangeCount
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + directPostDelay) {
            guard isStampCurrent(stamp, app: app) else { return }
            postCommandV(toPid: pid)
        }
    }

    @MainActor
    static func finishPostedPaste(
        stamp: DeliveryStamp, delay: TimeInterval, to board: NSPasteboard = .general,
        finish: @MainActor () async -> Void
    ) async {
        await finish()
        guard pendingRestores[board.name]?.owner == stamp else { return }
        // Cancellation may skip delayed keys, but must not shorten the paste consumer's read window.
        await Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            _ = restorePendingPaste(stamp, to: board)
        }.value
    }

    /// Only the count returned by the declaration identifies our write.
    @MainActor
    static func publish(
        _ values: [(NSPasteboard.PasteboardType, Data)], to board: NSPasteboard,
        replacing initial: Int, afterDeclaration: () -> Void = {}
    ) -> Int? {
        guard !values.isEmpty, board.changeCount == initial else { return nil }
        let owned = board.declareTypes(values.map { $0.0 }, owner: nil)
        pendingRestores[board.name] = nil
        afterDeclaration()
        for (type, data) in values {
            guard board.changeCount == owned, board.setData(data, forType: type) else { return nil }
        }
        return board.changeCount == owned ? owned : nil
    }

    @MainActor @discardableResult
    private static func writeString(
        _ text: String, concealed: Bool = false, transient: Bool = false,
        plainTextOnly: Bool = false, replacing initial: Int? = nil,
        to board: NSPasteboard = .general
    ) -> Int? {
        let prior = initial ?? board.changeCount
        let text = stripNullBytes(text)
        var values: [(NSPasteboard.PasteboardType, Data)] = [(.string, Data(text.utf8))]
        if !concealed, !plainTextOnly, let rtf = richTextData(for: text) { values.append((.rtf, rtf)) }
        if concealed {
            values.append((.init("org.nspasteboard.ConcealedType"), Data()))
            values.append((.init("de.petermaurer.TransientPasteboardType"), Data()))
            values.append((.init("com.apple.is-sensitive"), Data()))
        }
        if transient || concealed {
            values.append((.init("org.nspasteboard.TransientType"), Data()))
            values.append((.init("org.nspasteboard.AutoGeneratedType"), Data()))
        }
        values.append((ClipboardManager.internalType, Data()))
        return publish(values, to: board, replacing: prior)
    }

    /// Paste into `app` without activating or promoting, so the palette and its rows hold still.
    @MainActor @discardableResult
    static func pasteInPlace(
        _ item: ClipboardItem, store: ClipboardStore, into app: NSRunningApplication?
    ) -> Bool {
        let requestID = beginDelivery()
        guard let count = writeItem(item, store: store, to: .general) else { return false }
        let stamp = DeliveryStamp(
            requestID: requestID,
            targetPID: app?.processIdentifier,
            expectedChangeCount: count
        )
        if let pid = app?.processIdentifier {
            DispatchQueue.main.asyncAfter(deadline: .now() + directPostDelay) {
                guard isStampCurrent(stamp, app: app) else { return }
                postCommandV(toPid: pid)
            }
        }
        return true
    }

    /// Whether anything was written; a vanished item leaves the pasteboard untouched.
    @MainActor @discardableResult
    static func write(
        _ item: ClipboardItem, store: ClipboardStore, to pb: NSPasteboard = .general
    ) -> Bool {
        writeItem(item, store: store, to: pb) != nil
    }

    @MainActor
    private static func writeItem(
        _ item: ClipboardItem, store: ClipboardStore, to pb: NSPasteboard
    ) -> Int? {
        let initial = pb.changeCount
        var values: [(NSPasteboard.PasteboardType, Data)]
        switch item.kind {
        case .text:
            guard let text = item.text else { return nil }
            values = [(.string, Data(text.utf8))]
        case .image:
            guard let url = store.imageURL(for: item),
                let data = try? Data(contentsOf: url, options: .mappedIfSafe)
            else { return nil }
            values = [(.png, data), (.fileURL, url.dataRepresentation)]
        case .file:
            guard let url = store.fileURL(for: item), FileManager.default.fileExists(atPath: url.path)
            else { return nil }
            values = [(.fileURL, url.dataRepresentation), (.string, Data(url.path.utf8))]
        }
        values.append((ClipboardManager.internalType, Data()))
        return publish(values, to: pb, replacing: initial)
    }

    /// Resolve the shortcut character against the active keyboard layout.
    @MainActor
    static func commandVirtualKeyCode(for targetCharacter: Character, fallback: CGKeyCode) -> CGKeyCode {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return fallback }

        return withExtendedLifetime(source) {
            let cfObject = Unmanaged<AnyObject>.fromOpaque(rawPtr).takeUnretainedValue()
            guard CFGetTypeID(cfObject) == CFDataGetTypeID() else { return fallback }
            let layoutData = Unmanaged<CFData>.fromOpaque(rawPtr).takeUnretainedValue()
            guard CFDataGetLength(layoutData) >= MemoryLayout<UCKeyboardLayout>.size,
                  let bytePtr = CFDataGetBytePtr(layoutData)
            else { return fallback }
            let wanted = String(targetCharacter).lowercased()

            return bytePtr.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { keyLayout in
                for mod in [UInt32(cmdKey >> 8), UInt32(0)] {
                    for keyCode in 0..<54 {
                        var deadKeyState: UInt32 = 0
                        var length = 0
                        var chars = [UniChar](repeating: 0, count: 4)
                        let status = UCKeyTranslate(
                            keyLayout,
                            UInt16(keyCode),
                            UInt16(kUCKeyActionDisplay),
                            mod,
                            UInt32(LMGetKbdType()),
                            OptionBits(kUCKeyTranslateNoDeadKeysBit),
                            &deadKeyState,
                            chars.count,
                            &length,
                            &chars
                        )
                        if status == noErr, length > 0 {
                            let translated = String(utf16CodeUnits: chars, count: length).lowercased()
                            if translated == wanted {
                                return CGKeyCode(keyCode)
                            }
                        }
                    }
                }
                return fallback
            }
        }
    }

    @MainActor @discardableResult
    static func postCommandV(toPid pid: pid_t? = nil) -> Bool {
        postCommand(key: commandVirtualKeyCode(for: "v", fallback: CGKeyCode(kVK_ANSI_V)), toPid: pid)
    }

    @MainActor
    static func postControlV(toPid pid: pid_t? = nil) {
        postModifiedKey(
            key: commandVirtualKeyCode(for: "v", fallback: CGKeyCode(kVK_ANSI_V)),
            flags: .maskControl,
            toPid: pid
        )
    }

    @MainActor
    static func postLeftArrow(toPid pid: pid_t? = nil) {
        postModifiedKey(key: CGKeyCode(kVK_LeftArrow), flags: [], toPid: pid)
    }

    /// Synthesize ⌘C, for reading a selection an app will not surface over Accessibility.
    @MainActor
    static func postCommandC(toPid pid: pid_t? = nil) {
        _ = postCommand(key: commandVirtualKeyCode(for: "c", fallback: CGKeyCode(kVK_ANSI_C)), toPid: pid)
    }

    /// Synthesizes any layout-agnostic ⌘+<character> command shortcut (e.g. ⌘Z, ⌘A, ⌘T).
    @MainActor
    static func postCommandCharacter(_ character: Character, fallback: CGKeyCode, toPid pid: pid_t? = nil) {
        _ = postCommand(key: commandVirtualKeyCode(for: character, fallback: fallback), toPid: pid)
    }

    @MainActor @discardableResult
    private static func postCommand(key: CGKeyCode, toPid pid: pid_t?) -> Bool {
        postModifiedKey(key: key, flags: .maskCommand, toPid: pid)
    }

    @MainActor @discardableResult
    private static func postModifiedKey(key: CGKeyCode, flags: CGEventFlags, toPid pid: pid_t?) -> Bool {
        guard Permissions.ensureAccessibility() else { return false }
        let source = CGEventSource(stateID: .combinedSessionState)

        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }

        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: szcastEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: szcastEventTag)

        if let pid {
            down.postToPid(pid)
            up.postToPid(pid)
        } else {
            down.post(tap: .cgAnnotatedSessionEventTap)
            up.post(tap: .cgAnnotatedSessionEventTap)
        }
        return true
    }
}
