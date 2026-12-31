import Foundation

/// Leading filesystem path prefix recognized by completion query parsing.
enum CompletionPathPrefix: String, Equatable, Sendable {
    case tilde
    case absolute
    case relativeCurrent
    case relativeParent
}

/// Parsed mode for a completion query string entered after the trigger.
enum CompletionQueryMode: Equatable, Sendable {
    case empty
    case search(String)
    case cheatSheet
    case scopePicker(filter: String)
    case scoped(source: CompletionSourceID, query: String, rawScope: String)
    case literalAt(String)
    case path(raw: String, prefix: CompletionPathPrefix)
}

/// Parsed representation of the raw query text inside an active completion session.
struct CompletionQuery: Equatable, Sendable {
    let raw: String
    let mode: CompletionQueryMode

    var isTypingPath: Bool {
        if case .path = mode { return true }
        return false
    }

    var isEmpty: Bool {
        if case .empty = mode { return true }
        return false
    }

    var isCompletingScopeSeparator: Bool {
        raw.hasPrefix("@")
            && !raw.hasPrefix("@@")
            && !raw.contains(" ")
            && !raw.contains("/")
    }

    var searchTerm: String {
        switch mode {
        case .empty, .cheatSheet:
            ""
        case .search(let term):
            term
        case .scopePicker(let filter):
            filter
        case .scoped(_, let query, _):
            query
        case .literalAt(let literal):
            literal
        case .path(let rawPath, _):
            rawPath
        }
    }

    /// Parses raw query text into one of the completion modes.
    static func parse(
        _ raw: String,
        customScopes: [String: CompletionSourceID] = [:]
    ) -> CompletionQuery {
        if raw.isEmpty {
            return CompletionQuery(raw: raw, mode: .empty)
        }
        if raw == "?" {
            return CompletionQuery(raw: raw, mode: .cheatSheet)
        }
        if raw.hasPrefix("@@") {
            return CompletionQuery(raw: raw, mode: .literalAt(String(raw.dropFirst(2))))
        }
        if raw.hasPrefix("~/") {
            return CompletionQuery(raw: raw, mode: .path(raw: raw, prefix: .tilde))
        }
        if raw.hasPrefix("/") {
            return CompletionQuery(raw: raw, mode: .path(raw: raw, prefix: .absolute))
        }
        if raw.hasPrefix("./") {
            return CompletionQuery(raw: raw, mode: .path(raw: raw, prefix: .relativeCurrent))
        }
        if raw.hasPrefix("../") {
            return CompletionQuery(raw: raw, mode: .path(raw: raw, prefix: .relativeParent))
        }
        if raw.hasPrefix("@") {
            if raw == "@" {
                return CompletionQuery(raw: raw, mode: .scopePicker(filter: ""))
            }
            let body = raw.dropFirst()
            if let sepIndex = body.firstIndex(where: { $0 == " " || $0 == "/" }) {
                let scopePart = String(body[..<sepIndex])
                let remainder = String(body[body.index(after: sepIndex)...])
                if let source = CompletionSourceID.resolveScope(
                    scopePart,
                    customScopes: customScopes
                ) {
                    return CompletionQuery(
                        raw: raw,
                        mode: .scoped(source: source, query: remainder, rawScope: scopePart))
                }
                return CompletionQuery(raw: raw, mode: .scopePicker(filter: String(body)))
            }
            return CompletionQuery(raw: raw, mode: .scopePicker(filter: String(body)))
        }
        return CompletionQuery(raw: raw, mode: .search(raw))
    }

    /// Number of backspaces required before inserting the selected expansion.
    static func totalDeletionLength(
        trigger: String,
        rawQuery: String,
        consumeTypedQuery: Bool = true
    ) -> Int {
        consumeTypedQuery ? trigger.count : trigger.count + rawQuery.count
    }
}

/// Rolling buffer detector that fires when the user types the completion trigger sequence.
struct CompletionTriggerDetector: Sendable {
    static let defaultTrigger = ";;"
    static let timeout: TimeInterval = 15
    static let maximumBufferLength = 256
    static let maximumTriggerLength = 16

    enum Input: Equatable, Sendable {
        case text(String)
        case deleteBackward
        case reset
        case ignored
    }

    private(set) var trigger: String
    private var buffer = ""
    private var lastInputAt: Date?

    init(trigger: String = CompletionTriggerDetector.defaultTrigger) {
        self.trigger = Self.normalizeTrigger(trigger)
    }

    static func normalizeTrigger(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultTrigger }
        return String(trimmed.prefix(maximumTriggerLength))
    }

    mutating func updateTrigger(_ newTrigger: String) {
        trigger = Self.normalizeTrigger(newTrigger)
        reset()
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        lastInputAt = nil
    }

    mutating func process(_ input: Input, at now: Date) -> String? {
        if let last = lastInputAt, now.timeIntervalSince(last) > Self.timeout {
            reset()
        }

        switch input {
        case .ignored:
            return nil
        case .reset:
            reset()
            return nil
        case .deleteBackward:
            if !buffer.isEmpty {
                buffer.removeLast()
                lastInputAt = buffer.isEmpty ? nil : now
            }
            return nil
        case .text(let chunk):
            guard !chunk.isEmpty else { return nil }
            buffer.append(chunk)
            if buffer.count > Self.maximumBufferLength {
                let dropCount = buffer.count - Self.maximumBufferLength
                buffer.removeFirst(dropCount)
            }
            lastInputAt = now
            if buffer.hasSuffix(trigger) {
                let matched = trigger
                reset()
                return matched
            }
            return nil
        }
    }

    /// Classifies a low-level keyboard event into a trigger-detector input without AppKit imports.
    static func classifyInput(
        text: String?,
        isSynthetic: Bool,
        secureEventInputEnabled: Bool,
        isFlagsChanged: Bool,
        isKeyDown: Bool,
        hasCommandOrControl: Bool,
        isResetKey: Bool,
        isDeleteBackward: Bool
    ) -> Input {
        if isSynthetic { return .ignored }
        if secureEventInputEnabled { return .reset }
        if isFlagsChanged || !isKeyDown { return .ignored }
        if hasCommandOrControl || isResetKey { return .reset }
        if isDeleteBackward { return .deleteBackward }
        guard let text, !text.isEmpty else { return .ignored }
        guard CompletionKeyEvent.isPrintableText(text) else { return .reset }
        return .text(text)
    }
}

/// Carbon-compatible numeric virtual key codes declared locally for pure model routing.
enum CompletionKeyCode {
    static let returnKey = 36
    static let keypadEnter = 76
    static let tab = 48
    static let space = 49
    static let delete = 51
    static let escape = 53
    static let leftArrow = 123
    static let rightArrow = 124
    static let downArrow = 125
    static let upArrow = 126
    static let c = 8
    static let o = 31
    static let r = 15
    static let s = 1
}

/// Pure navigation and editing action emitted while the completion popup is active.
enum CompletionKeyAction: Equatable, Sendable {
    case accept
    case moveSelection(Int)
    case focusSidebar
    case focusList
    case toggleDetailFocus
    case scrollDetail(Int)
    case dismissOrBack
    case copyRaw
    case saveSnippet
    case openURL
    case rescan
    case deleteBackward
    case appendText(String)
    case passThroughAndDismiss
    case passThrough
}

/// Pure key router for an active completion session.
enum CompletionKeyEvent {
    static func routeKey(
        keyCode: Int,
        text: String?,
        hasCommand: Bool,
        hasControl: Bool,
        hasOption: Bool,
        isTypingPath: Bool,
        isEmptyMode: Bool,
        detailFocused: Bool,
        rawQueryIsEmpty: Bool,
        spaceInsertsLiteral: Bool = false
    ) -> CompletionKeyAction {
        _ = rawQueryIsEmpty

        if keyCode == CompletionKeyCode.escape {
            return .dismissOrBack
        }

        if hasControl && !hasCommand && keyCode == CompletionKeyCode.space {
            return .toggleDetailFocus
        }

        if hasCommand && !hasControl && !hasOption {
            switch keyCode {
            case CompletionKeyCode.c: return .copyRaw
            case CompletionKeyCode.s: return .saveSnippet
            case CompletionKeyCode.o: return .openURL
            case CompletionKeyCode.r: return .rescan
            default: return .passThroughAndDismiss
            }
        }

        if hasCommand || hasControl {
            return .passThroughAndDismiss
        }

        switch keyCode {
        case CompletionKeyCode.tab, CompletionKeyCode.returnKey, CompletionKeyCode.keypadEnter:
            return .accept
        case CompletionKeyCode.upArrow:
            return detailFocused ? .scrollDetail(-1) : .moveSelection(-1)
        case CompletionKeyCode.downArrow:
            return detailFocused ? .scrollDetail(1) : .moveSelection(1)
        case CompletionKeyCode.leftArrow:
            if detailFocused { return .dismissOrBack }
            return isEmptyMode ? .focusSidebar : .passThrough
        case CompletionKeyCode.rightArrow:
            return isEmptyMode ? .focusList : .passThrough
        case CompletionKeyCode.space:
            if !hasOption && (isTypingPath || spaceInsertsLiteral) {
                return .appendText(" ")
            }
            if !hasOption {
                return .toggleDetailFocus
            }
            return .passThrough
        case CompletionKeyCode.delete:
            return .deleteBackward
        default:
            break
        }

        if let text, !text.isEmpty, isPrintableText(text) {
            return .appendText(text)
        }
        return .passThrough
    }

    static func isPrintableText(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || value == 0x7F { return false }
            if (0xF700...0xF8FF).contains(value) { return false }
            if value == 0x2028 || value == 0x2029 { return false }
        }
        return true
    }
}
