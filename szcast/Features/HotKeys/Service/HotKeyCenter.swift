import Carbon.HIToolbox

@MainActor
private func hotKeyCarbonEventHandler(
    _: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let error = GetEventParameter(
        event,
        UInt32(kEventParamDirectObject),
        UInt32(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard error == noErr else { return error }
    let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
    let kind = GetEventKind(event)
    let cgEvent = CopyEventCGEvent(event)?.takeRetainedValue()
    let flagsRaw = cgEvent?.flags.rawValue ?? 0
    let isFreshKeyDown = cgEvent.map { $0.getIntegerValueField(.keyboardEventAutorepeat) == 0 } ?? false
    return center.handle(hotKeyID, kind: kind, flagsRaw: flagsRaw, isFreshKeyDown: isFreshKeyDown)
}

/// The Carbon layer only; which shortcuts exist is `HotKeyManager`'s business.
@MainActor
final class HotKeyCenter {
    private struct Entry {
        let shortcut: KeyShortcut
        let onKeyDown: (UInt64) -> Void
        let onKeyUp: (() -> Void)?
        let carbonID: UInt32
        var ref: EventHotKeyRef?
    }

    var onRegistrationFailure: ((KeyShortcut) -> Void)?
    /// Reports per-id registration outcomes: `noErr` clears a prior failure; non-zero records it.
    var onRegistrationStatusChange: ((String, KeyShortcut, OSStatus) -> Void)?
    private var entries: [String: Entry] = [:]
    private var idToKey: [UInt32: String] = [:]
    private var pressedKeys: Set<UInt32> = []
    private var nextCarbonID: UInt32 = 0
    private var eventHandler: EventHandlerRef?
    private let signature: OSType = 0x5459_4354  // FourCC "TYCT"

    isolated deinit {
        for entry in entries.values {
            if let ref = entry.ref { UnregisterEventHotKey(ref) }
        }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    /// While true every hotkey is soft-unregistered, so a recorder can capture combos.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            for key in entries.keys {
                if isPaused { deactivate(key) } else { activate(key) }
            }
        }
    }

    /// Registers `shortcut` under `id`, dropping any previous one so no combo leaks.
    func register(
        id: String, shortcut: KeyShortcut, onKeyDown: @escaping (UInt64) -> Void,
        onKeyUp: (() -> Void)? = nil
    ) {
        unregister(id: id)
        nextCarbonID += 1
        entries[id] = Entry(
            shortcut: shortcut, onKeyDown: onKeyDown, onKeyUp: onKeyUp,
            carbonID: nextCarbonID, ref: nil)
        idToKey[nextCarbonID] = id
        if !isPaused { activate(id) }
    }

    func unregister(id: String) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        if let ref = entry.ref { UnregisterEventHotKey(ref) }
        pressedKeys.remove(entry.carbonID)
        idToKey.removeValue(forKey: entry.carbonID)
    }

    private func activate(_ id: String) {
        guard var entry = entries[id], entry.ref == nil else { return }
        installEventHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let error = RegisterEventHotKey(
            UInt32(entry.shortcut.carbonKeyCode),
            UInt32(entry.shortcut.carbonModifiers),
            EventHotKeyID(signature: signature, id: entry.carbonID),
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        // Another app may own the combo; the binding stays visible but doesn't fire.
        guard error == noErr, let ref else {
            let status = error != noErr ? error : OSStatus(eventNotHandledErr)
            NSLog("szcast: could not register hotkey for %@ (OSStatus %d)", id, status)
            onRegistrationFailure?(entry.shortcut)
            onRegistrationStatusChange?(id, entry.shortcut, status)
            return
        }
        entry.ref = ref
        entries[id] = entry
        onRegistrationStatusChange?(id, entry.shortcut, noErr)
    }

    private func deactivate(_ id: String) {
        guard var entry = entries[id], let ref = entry.ref else { return }
        UnregisterEventHotKey(ref)
        entry.ref = nil
        pressedKeys.remove(entry.carbonID)
        entries[id] = entry
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil, let dispatcher = GetEventDispatcherTarget() else { return }
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        InstallEventHandler(
            dispatcher,
            { @MainActor call, event, userData in
                hotKeyCarbonEventHandler(call, event: event, userData: userData)
            },
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
    }

    fileprivate func handle(
        _ hotKeyID: EventHotKeyID, kind: UInt32, flagsRaw: UInt64, isFreshKeyDown: Bool = false
    ) -> OSStatus {
        guard
            hotKeyID.signature == signature,
            let key = idToKey[hotKeyID.id],
            let entry = entries[key]
        else { return OSStatus(eventNotHandledErr) }
        if kind == kEventHotKeyPressed {
            if entry.onKeyUp != nil {
                if pressedKeys.contains(hotKeyID.id) {
                    // Under Secure Input a key-up can be dropped; a fresh non-autorepeat press clears the stale latch.
                    guard isFreshKeyDown else { return noErr }
                    pressedKeys.remove(hotKeyID.id)
                    entry.onKeyUp?()
                }
                pressedKeys.insert(hotKeyID.id)
            }
            entry.onKeyDown(flagsRaw)
        } else if kind == kEventHotKeyReleased {
            pressedKeys.remove(hotKeyID.id)
            guard let onKeyUp = entry.onKeyUp else { return OSStatus(eventNotHandledErr) }
            onKeyUp()
        } else {
            return OSStatus(eventNotHandledErr)
        }
        return noErr
    }
}
