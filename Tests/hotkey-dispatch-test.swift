import AppKit
import Carbon.HIToolbox

@main
@MainActor
struct HotKeyDispatchTest {
    static var failures = 0
    static var checks = 0

    static func check(_ name: String, _ value: Bool) {
        checks += 1
        if !value { failures += 1; print("FAIL \(name)") }
    }

    static func main() {
        for includesShift in [false, true] { dispatch(includesShift: includesShift) }
        allowance()
        autofillDefaults()
        dictationAddWordDefaults()
        registrationStatusTracking()
        print("\(checks) dispatch checks; \(failures) failures")
        if failures > 0 { exit(1) }
    }

    static func autofillDefaults() {
        let action = HotKeyAction.command(.autofillLogin)
        let legacy = HotKeyBinding.combo(KeyShortcut(
            carbonKeyCode: kVK_ANSI_L, carbonModifiers: KeyShortcut.carbonModifiers(from: [.command, .shift])))
        let custom = DefaultHotKeys.combo(kVK_ANSI_L)
        for prior in [nil, legacy, custom] as [HotKeyBinding?] {
            let domain = "szcast.autofill-defaults.\(UUID())"
            let defaults = UserDefaults(suiteName: domain)!
            defer { defaults.removePersistentDomain(forName: domain) }
            let manager = HotKeyManager(defaults: defaults)
            if let prior {
                manager.setBinding(prior, for: action)
                defaults.set(true, forKey: "szcastAutofillHotKeySeeded")
            }
            manager.seedDefaultsIfNeeded()
            check(
                "Autofill is opt-in and preserves custom chords",
                manager.binding(for: action) == (prior == custom ? custom : nil)
            )
            manager.setBinding(legacy, for: action)
            manager.seedDefaultsIfNeeded()
            check("User can reassign the retired shortcut", manager.binding(for: action) == legacy)
            manager.setBinding(nil, for: action)
            manager.seedDefaultsIfNeeded()
            check("Clearing the Autofill shortcut persists", manager.binding(for: action) == nil)
        }
    }

    static func dictationAddWordDefaults() {
        let action = HotKeyAction.dictationAddWord
        let expected = DefaultHotKeys.combo(kVK_ANSI_X)
        let oldDefault = DefaultHotKeys.combo(kVK_ANSI_Q)
        let defaultsList = DefaultHotKeys.bindings
        check(
            "DefaultHotKeys includes dictationAddWord as Hyper + X",
            defaultsList.contains { $0.0 == action && $0.1 == expected })
        var hasDefaultConflict = false
        for i in 0..<defaultsList.count {
            for j in (i + 1)..<defaultsList.count {
                if defaultsList[i].0 == defaultsList[j].0
                    || defaultsList[i].1.conflicts(with: defaultsList[j].1)
                {
                    hasDefaultConflict = true
                }
            }
        }
        check("DefaultHotKeys has unique actions and non-conflicting bindings", !hasDefaultConflict)

        // Already-seeded store gets Hyper + X once, and clearing it stays cleared.
        let seededDomain = "szcast.dictation-add-word.seeded.\(UUID())"
        let seededDefaults = UserDefaults(suiteName: seededDomain)!
        defer { seededDefaults.removePersistentDomain(forName: seededDomain) }
        seededDefaults.set(true, forKey: "szcastHotKeyDefaultsSeeded")
        let seededManager = HotKeyManager(defaults: seededDefaults)
        seededManager.seedDefaultsIfNeeded()
        check(
            "already-seeded store receives Hyper + X",
            seededManager.binding(for: action) == expected)
        seededManager.setBinding(nil, for: action)
        seededManager.seedDefaultsIfNeeded()
        check(
            "clearing dictationAddWord persists across reseeds",
            seededManager.binding(for: action) == nil)

        // Prior default Hyper + Q migrates once to Hyper + X without overwriting custom bindings.
        let migrateDomain = "szcast.dictation-add-word.migrate.\(UUID())"
        let migrateDefaults = UserDefaults(suiteName: migrateDomain)!
        defer { migrateDefaults.removePersistentDomain(forName: migrateDomain) }
        migrateDefaults.set(true, forKey: "szcastHotKeyDefaultsSeeded")
        migrateDefaults.set(true, forKey: "szcastDictationAddWordHotKeySeeded")
        let migrateManager = HotKeyManager(defaults: migrateDefaults)
        migrateManager.setBinding(oldDefault, for: action)
        migrateManager.seedDefaultsIfNeeded()
        check(
            "prior default Hyper + Q migrates to Hyper + X",
            migrateManager.binding(for: action) == expected)
        migrateManager.setBinding(oldDefault, for: action)
        migrateManager.seedDefaultsIfNeeded()
        check(
            "migration from Hyper + Q runs only once",
            migrateManager.binding(for: action) == oldDefault)

        // Already-seeded store with an existing binding keeps it untouched.
        let customDomain = "szcast.dictation-add-word.custom.\(UUID())"
        let customDefaults = UserDefaults(suiteName: customDomain)!
        defer { customDefaults.removePersistentDomain(forName: customDomain) }
        customDefaults.set(true, forKey: "szcastHotKeyDefaultsSeeded")
        let customBinding = HotKeyBinding.combo(
            KeyShortcut(carbonKeyCode: kVK_ANSI_Q, carbonModifiers: cmdKey | shiftKey))
        let customManager = HotKeyManager(defaults: customDefaults)
        customManager.setBinding(customBinding, for: action)
        customManager.seedDefaultsIfNeeded()
        check(
            "existing dictationAddWord binding is preserved",
            customManager.binding(for: action) == customBinding)

        // Already-seeded store with Hyper + X occupied skips seeding without clobbering.
        let conflictDomain = "szcast.dictation-add-word.conflict.\(UUID())"
        let conflictDefaults = UserDefaults(suiteName: conflictDomain)!
        defer { conflictDefaults.removePersistentDomain(forName: conflictDomain) }
        conflictDefaults.set(true, forKey: "szcastHotKeyDefaultsSeeded")
        let conflictManager = HotKeyManager(defaults: conflictDefaults)
        conflictManager.setBinding(expected, for: .togglePalette)
        conflictManager.seedDefaultsIfNeeded()
        check(
            "conflicting Hyper + X skips seeding dictationAddWord",
            conflictManager.binding(for: action) == nil
                && conflictManager.binding(for: .togglePalette) == expected)

        // Persisted binding reloads and registers across a new HotKeyManager.start(...).
        let reloadDomain = "szcast.dictation-add-word.reload.\(UUID())"
        let reloadDefaults = UserDefaults(suiteName: reloadDomain)!
        defer { reloadDefaults.removePersistentDomain(forName: reloadDomain) }
        let writer = HotKeyManager(defaults: reloadDefaults)
        writer.setBinding(customBinding, for: action)
        let reader = HotKeyManager(defaults: reloadDefaults)
        let readerCenter = HotKeyCenter.current!
        reader.start(
            customCommandIDs: [], quicklinkIDs: [], windowLayoutIDs: [], windowRoomIDs: [],
            customWindowSizeIDs: [], quickActionIDs: [])
        check(
            "persisted dictationAddWord binding reloads on start",
            reader.binding(for: action) == customBinding
                && readerCenter.entries[action.defaultsKey]?.shortcut == customBinding.shortcut)
        var addWordCount = 0
        reader.onDictationAddWord = { addWordCount += 1 }
        readerCenter.entries[action.defaultsKey]?.onKeyDown(0)
        check("reloaded dictationAddWord registration dispatches callback", addWordCount == 1)
    }

    static func dispatch(includesShift: Bool) {
        let domain = "szcast.hotkey-dispatch-test.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let manager = HotKeyManager(defaults: defaults)
        let center = HotKeyCenter.current!
        var presses = 0
        var releases = 0
        var cancellations = 0
        var palette = 0
        manager.onDictationPressed = { presses += 1 }
        manager.onDictationReleased = { releases += 1 }
        manager.onDictationCancelled = { cancellations += 1 }
        manager.onTogglePalette = { palette += 1 }
        manager.dictationEnabled = true
        manager.dictationHoldToTalk = true
        let chord = KeyShortcut.hyperChord(includesShift: includesShift)
        let hyper = KeyShortcut(
            carbonKeyCode: kVK_ANSI_G, carbonModifiers: KeyShortcut.carbonModifiers(from: chord))
        let control = KeyShortcut(carbonKeyCode: kVK_ANSI_G, carbonModifiers: controlKey)
        manager.setBinding(.combo(hyper), for: .dictation)
        let normal = center.entries[HotKeyAction.dictation.defaultsKey]!
        var failedChord: KeyShortcut?
        manager.onRegistrationFailure = { failedChord = $0 }
        center.onRegistrationFailure?(normal.shortcut)
        check("registration failure identifies the exact shortcut", failedChord == hyper)
        normal.onKeyDown(0)
        normal.onKeyUp?()
        check("normal dictation has both callbacks", presses == 1 && releases == 1)
        manager.setSecureInputEquivalents(includesShift: includesShift)
        let id = "secureInputEquivalent." + HotKeyAction.dictation.defaultsKey
        let secure = center.entries[id]!
        secure.onKeyDown(CGEventFlags.maskControl.rawValue | 1)
        secure.onKeyUp?()
        check("Left Control cannot invoke Hyper", presses == 1 && releases == 1)
        secure.onKeyDown(CGEventFlags.maskControl.rawValue)
        secure.onKeyUp?()
        check("missing side identity cannot invoke Hyper", presses == 1)
        secure.onKeyDown(CGEventFlags.maskControl.rawValue | 0x2000)
        secure.onKeyUp?()
        check("Right Control dispatches Hyper and release", presses == 2 && releases == 2)
        secure.onKeyDown(CGEventFlags.maskControl.rawValue | 0x2001)
        secure.onKeyUp?()
        check("both Controls keep the reserved Right Control route", presses == 3 && releases == 3)
        manager.setBinding(.combo(control), for: .togglePalette)
        check(
            "shared Control combination has one registration",
            center.entries.values.filter { $0.shortcut == control }.count == 1)
        let shared = center.entries[id]!
        shared.onKeyDown(CGEventFlags.maskControl.rawValue | 1)
        shared.onKeyUp?()
        check(
            "Left Control retains its ordinary szcast binding",
            palette == 1 && presses == 3 && releases == 3)
        shared.onKeyDown(CGEventFlags.maskControl.rawValue | 0x2000)
        shared.onKeyUp?()
        check(
            "Right Control selects Hyper rather than ordinary binding",
            palette == 1 && presses == 4 && releases == 4)
        shared.onKeyDown(CGEventFlags.maskControl.rawValue | 0x2000)
        manager.recordingAction = .togglePalette
        manager.recordingAction = nil
        let resumed = center.entries[id]!
        let beforeResume = presses
        resumed.onKeyDown(CGEventFlags.maskControl.rawValue | 1)
        resumed.onKeyUp?()
        check("recording clears the previous Hyper press route", presses == beforeResume && palette == 2)
        let beforeCancellation = cancellations
        resumed.onKeyDown(CGEventFlags.maskControl.rawValue | 0x2000)
        manager.setSecureInputEquivalents(includesShift: nil)
        check("leaving Secure Input cancels an active hold", cancellations == beforeCancellation + 1)
        check("leaving Secure Input removes equivalent", center.entries[id] == nil)
        check(
            "leaving Secure Input restores ordinary registration",
            center.entries[HotKeyAction.togglePalette.defaultsKey]?.shortcut == control)
        manager.setSecureInputEquivalents(includesShift: includesShift)
        manager.setBinding(nil, for: .dictation)
        check("unbinding removes equivalent", center.entries[id] == nil)
        check(
            "unbinding preserves ordinary Control registration",
            center.entries[HotKeyAction.togglePalette.defaultsKey]?.shortcut == control)
        manager.setBinding(.combo(hyper), for: .dictation)
        manager.setBinding(nil, for: .togglePalette)
        check(
            "deleting ordinary binding preserves Hyper equivalent",
            center.entries[id]?.shortcut == control
                && center.entries[HotKeyAction.togglePalette.defaultsKey] == nil)
        manager.setSecureInputEquivalents(includesShift: nil)
        manager.setBinding(.combo(control), for: .dictation)
        manager.setBinding(.combo(hyper), for: .togglePalette)
        manager.setSecureInputEquivalents(includesShift: includesShift)
        let swappedID = "secureInputEquivalent." + HotKeyAction.togglePalette.defaultsKey
        let swapped = center.entries[swappedID]!
        let beforePress = presses
        let beforeRelease = releases
        swapped.onKeyDown(CGEventFlags.maskControl.rawValue | 1)
        swapped.onKeyUp?()
        check(
            "ordinary Control dictation still releases through a shared registration",
            presses == beforePress + 1 && releases == beforeRelease + 1)
        swapped.onKeyDown(CGEventFlags.maskControl.rawValue | 0x2000)
        swapped.onKeyUp?()
        check(
            "Hyper selects the other action in a shared registration",
            palette == 3 && presses == beforePress + 1)
    }

    static func allowance() {
        let domain = "szcast.hotkey-allowance-test.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let manager = HotKeyManager(defaults: defaults)
        let center = HotKeyCenter.current!
        var refused: Set<HotKeyAction> = []
        manager.allowsAction = { !refused.contains($0) }
        let quickAction = HotKeyAction.quickAction(id: UUID())
        let actions: [HotKeyAction] = [
            .command(.sample), .customCommand(id: UUID()), .windowCommand(id: .sample),
            .windowLayout(id: UUID()), .windowRoom(id: UUID()), .customWindowSize(id: UUID()),
            .quicklink(id: UUID()), quickAction, .appleShortcut(id: UUID()),
            .snippet(id: "sample"), .extensionCommand(entryID: "sample"), .dictation
        ]
        for (offset, action) in actions.enumerated() {
            let shortcut = KeyShortcut(carbonKeyCode: kVK_F1 + offset, carbonModifiers: cmdKey)
            manager.setBinding(.combo(shortcut), for: action)
        }
        func registered(_ action: HotKeyAction) -> Bool { center.entries[action.defaultsKey] != nil }
        check("allowed actions register", actions.allSatisfy(registered))
        refused = Set(actions)
        manager.applyAllowance()
        check("refused actions unregister", !actions.contains(where: registered))
        let late = HotKeyAction.quicklink(id: UUID())
        refused.insert(late)
        manager.setBinding(.combo(KeyShortcut(carbonKeyCode: kVK_ANSI_Q, carbonModifiers: cmdKey)), for: late)
        check("binding a refused action leaves it unregistered", !registered(late))
        refused = []
        manager.applyAllowance()
        check("re-allowed actions register again", (actions + [late]).allSatisfy(registered))

        let chord = KeyShortcut.hyperChord(includesShift: false)
        let hyper = KeyShortcut(
            carbonKeyCode: kVK_ANSI_H, carbonModifiers: KeyShortcut.carbonModifiers(from: chord))
        let windowCommand = HotKeyAction.windowCommand(id: .sample)
        let equivalentID = "secureInputEquivalent." + windowCommand.defaultsKey
        manager.setBinding(.combo(hyper), for: windowCommand)
        refused = [windowCommand]
        manager.applyAllowance()
        manager.setSecureInputEquivalents(includesShift: false)
        check("refused action gets no Secure Input equivalent", center.entries[equivalentID] == nil)
        refused = []
        manager.applyAllowance()
        check("re-allowed action gets its Secure Input equivalent", center.entries[equivalentID] != nil)

        let unavailable = HotKeyManager(defaults: defaults)
        unavailable.allowsAction = { _ in false }
        unavailable.start(
            customCommandIDs: [], quicklinkIDs: nil, windowLayoutIDs: [], windowRoomIDs: [],
            customWindowSizeIDs: [], quickActionIDs: nil)
        check("unavailable quicklinks preserve bindings", defaults.string(forKey: late.defaultsKey) != nil)
        check("unavailable actions preserve bindings", defaults.string(forKey: quickAction.defaultsKey) != nil)

        let snippet = HotKeyAction.snippet(id: "sample")
        let relaunched = HotKeyManager(defaults: defaults)
        let relaunchedCenter = HotKeyCenter.current!
        var snippetsLoaded = false
        relaunched.allowsAction = { $0 != snippet || snippetsLoaded }
        relaunched.start(
            customCommandIDs: [], quicklinkIDs: [], windowLayoutIDs: [], windowRoomIDs: [],
            customWindowSizeIDs: [], quickActionIDs: [])
        check("empty quicklinks prune bindings", defaults.string(forKey: late.defaultsKey) == nil)
        check("empty actions prune bindings", defaults.string(forKey: quickAction.defaultsKey) == nil)
        check("snippet waits at launch", relaunchedCenter.entries[snippet.defaultsKey] == nil)
        snippetsLoaded = true
        relaunched.applyAllowance()
        check("snippet registers once loaded", relaunchedCenter.entries[snippet.defaultsKey] != nil)
        var expanded: [String] = []
        relaunched.onExpandSnippet = { expanded.append($0) }
        let registeredSnippet = relaunchedCenter.entries[snippet.defaultsKey]
        registeredSnippet?.onKeyDown(0)
        registeredSnippet?.onKeyUp?()
        check("one hotkey press dispatches exactly one expansion", expanded == ["sample"])
        snippetsLoaded = false
        relaunched.applyAllowance()
        registeredSnippet?.onKeyDown(0)
        check("a queued press cannot expand a disabled snippet", expanded == ["sample"])
    }

    static func registrationStatusTracking() {
        let domain = "szcast.hotkey-status-test.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let manager = HotKeyManager(defaults: defaults)
        let center = HotKeyCenter.current!
        var refused: Set<HotKeyAction> = []
        manager.allowsAction = { !refused.contains($0) }

        let action = HotKeyAction.command(.sample)
        let shortcut = KeyShortcut(carbonKeyCode: kVK_ANSI_Y, carbonModifiers: cmdKey | optionKey)
        manager.setBinding(.combo(shortcut), for: action)
        check("fresh binding starts without failure", manager.failedRegistrations[action] == nil)

        center.onRegistrationStatusChange?(
            action.defaultsKey, shortcut, OSStatus(eventHotKeyExistsErr))
        check(
            "registration failure records action and OSStatus",
            manager.failedRegistrations[action] == OSStatus(eventHotKeyExistsErr))

        center.onRegistrationStatusChange?(action.defaultsKey, shortcut, noErr)
        check("subsequent success clears recorded failure", manager.failedRegistrations[action] == nil)

        center.onRegistrationStatusChange?(
            action.defaultsKey, shortcut, OSStatus(eventHotKeyExistsErr))
        refused.insert(action)
        manager.applyAllowance()
        check("disallowing action clears recorded failure", manager.failedRegistrations[action] == nil)

        refused.removeAll()
        manager.applyAllowance()
        center.onRegistrationStatusChange?(
            action.defaultsKey, shortcut, OSStatus(eventHotKeyExistsErr))
        manager.setBinding(nil, for: action)
        check("unbinding action clears recorded failure", manager.failedRegistrations[action] == nil)

        let baseChord = KeyShortcut.hyperChord(includesShift: false)
        let shiftChord = KeyShortcut.hyperChord(includesShift: true)
        let hyperAction = HotKeyAction.command(.searchSnippets)
        let collidingAction = HotKeyAction.command(.cleanKeyboard)
        manager.setBinding(
            .combo(KeyShortcut(carbonKeyCode: kVK_ANSI_J, carbonModifiers: KeyShortcut.carbonModifiers(from: baseChord))),
            for: hyperAction)
        manager.setBinding(
            .combo(KeyShortcut(carbonKeyCode: kVK_ANSI_J, carbonModifiers: KeyShortcut.carbonModifiers(from: shiftChord))),
            for: collidingAction)
        manager.retargetHyperBindings(includesShift: true)
        check(
            "retargetHyperBindings surfaces collision in failedRegistrations",
            manager.failedRegistrations[hyperAction] == OSStatus(eventHotKeyExistsErr))
        manager.retargetHyperBindings(includesShift: false)
        check(
            "reverting retargetHyperBindings clears retarget conflict",
            manager.failedRegistrations[hyperAction] == nil)

        manager.retargetHyperBindings(includesShift: true)
        check(
            "re-triggering retarget collision records failure again",
            manager.failedRegistrations[hyperAction] == OSStatus(eventHotKeyExistsErr))
        manager.setBinding(nil, for: collidingAction)
        check(
            "unbinding colliding action clears retarget conflict",
            manager.failedRegistrations[hyperAction] == nil)

        // Independent real Carbon failure must survive a retargetHyperBindings pass.
        center.onRegistrationStatusChange?(
            hyperAction.defaultsKey,
            manager.binding(for: hyperAction)!.shortcut!,
            OSStatus(eventNotHandledErr))
        manager.retargetHyperBindings(includesShift: false)
        check(
            "retargetHyperBindings preserves non-retarget Carbon failures",
            manager.failedRegistrations[hyperAction] == OSStatus(eventNotHandledErr))
    }
}
