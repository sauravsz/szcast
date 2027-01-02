import AppKit
import SwiftUI
import Synchronization

@main
@MainActor
struct DictationFieldTest {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await testDelivery()
        try await testScopedCancellation()
        try await testChatSwitch()
        try await testWindowClose()
        try await testQueuedCancellation(closing: false)
        try await testQueuedCancellation(closing: true)
        try await testSoundsOff()
        try await testSounds()
        try await testCancelSilently()
        try await testCancelDuringStartCue()
        try await testBluetoothStartCue()
        try await testHoldAndDoubleTapHandsFree()
        try await testWisprVoiceSubmitRestoreAndEnumerations()
        try await testNewerClipboardWriteWins()
        testDirectWriteOutcomes()
        try await testFallbackActions()
        try await testFailureRecoveryAndSpeculativePauseChunk()
        try await testPhase3VoiceMetaCommandsAndSyntax()
        try await testPhase4InjectionAndPillHUD()
        try await testOffMainAudioCallbacks()
        try await testLongHoldRescueAndAutoStopGuard()
        try await testControlCharacterStrippingAndHealing()
        try await testCommandModeEditabilityAndWakeContext()
        try await testContextLifecycleAndRankingInCoordinator()
        try await testDeepgramStreamingR12Matrix()
        try await testOutboundConsentAndTransportSpies()
        try await testCancelRescueDecouplingAndFileTranscriptionCancellation()
        try await testPostPasteReadAndAddSelectedWordHardening()
        print("ALL PASSED")
    }

    private static func testDelivery() async throws {
        for mode in [DictationMode.toggle, .pushToTalk] {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.settings.dictationMode = mode
            let editor = ComposerTextView()
            try await fixture.start(into: editor)
            fixture.coordinator.toggle(into: editor)
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("Spoken words")
            try await wait { fixture.coordinator.field == nil }
            expect(editor.string == "Spoken words", "Both shortcut modes insert the field's transcript")
            expect(Paster.copies.isEmpty, "A field mic ignores the copy-only destination setting")
            await fixture.coordinator.historyStore.flushPendingWrites()
        }
    }

    private static func testScopedCancellation() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        fixture.coordinator.toggle(into: editor)
        fixture.coordinator.cancel(in: editor)
        try await wait { fixture.capture.stopCount > 0 }
        expect(fixture.coordinator.field == nil, "Cancellation covers a recording still starting")
        expect(!fixture.capture.isRecording, "A canceled start cannot leave recording active")

        try await fixture.start(into: editor)
        fixture.coordinator.cancel(in: ComposerTextView())
        expect(fixture.capture.isRecording, "Another editor cannot cancel this session")
        expect(fixture.coordinator.field != nil, "Unrelated teardown preserves the field owner")
        fixture.coordinator.cancel(in: editor)
        try await wait { !fixture.capture.isRecording }
    }

    private static func testChatSwitch() async throws {
        let fixture = Fixture()
        let state = SurfaceState()
        let first = state.chat
        let second = Draft("Second draft")
        let surface = Surface(state: state, dictation: fixture.coordinator)
        defer { surface.close() }
        try await wait { surface.editor != nil }
        let editor = surface.editor!
        try await fixture.start(into: editor)
        fixture.coordinator.accept()
        try await wait { fixture.models.pending != nil }
        state.chat = second
        try await wait { surface.editor?.string == second.text }
        expect(surface.editor === editor, "Chat switching exercises the same reused editor")
        expect(fixture.coordinator.field == nil, "Rebinding cancels the old chat's transcription")
        fixture.models.finish("Late speech for the first chat")
        try await wait { fixture.models.finished }
        await fixture.queue.drain()
        expect(first.text == "First draft", "Canceled transcription leaves the original draft intact")
        expect(second.text == "Second draft", "Canceled transcription cannot enter the new chat")
        expect(fixture.messages.isEmpty, "Destination cancellation does not report an insertion error")
    }

    private static func testWindowClose() async throws {
        let fixture = Fixture()
        let state = SurfaceState()
        let surface = Surface(state: state, dictation: fixture.coordinator)
        try await wait { surface.editor != nil }
        let oldEditor = surface.editor!
        try await fixture.start(into: oldEditor)
        surface.close()
        try await wait { fixture.coordinator.field == nil && !fixture.capture.isRecording }
        expect(!oldEditor.isEditable, "Teardown rejects delayed in-process writes")
        expect(oldEditor.delegate == nil, "Teardown releases the old draft binding")
        expect(oldEditor.onDropFiles == nil, "Teardown releases attachment callbacks")

        let reopened = Surface(state: state, dictation: fixture.coordinator)
        defer { reopened.close() }
        try await wait { reopened.editor != nil }
        expect(reopened.editor !== oldEditor, "Reopening creates a fresh editor")
        try await fixture.start(into: reopened.editor!)
        expect(fixture.capture.isRecording, "The reopened field can start its own recording")
        fixture.coordinator.cancel(in: reopened.editor!)
        try await wait { !fixture.capture.isRecording }
    }

    private static func testQueuedCancellation(closing: Bool) async throws {
        let fixture = Fixture()
        let state = SurfaceState()
        let first = state.chat
        let surface = Surface(state: state, dictation: fixture.coordinator)
        defer { surface.close() }
        try await wait { surface.editor != nil }
        let editor = surface.editor!
        var release: CheckedContinuation<Void, Never>?
        fixture.queue.enqueue(isAutomatic: false) {
            await withCheckedContinuation { release = $0 }
        }
        try await wait { release != nil }
        try await fixture.start(into: editor)
        fixture.coordinator.accept()
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Already transcribed")
        try await wait { !fixture.panel.isVisible }
        expect(fixture.coordinator.field?.isTranscribing == true, "Queued insertion retains its session")

        if closing {
            surface.close()
        } else {
            state.chat = Draft("New chat")
            try await wait { surface.editor?.string == "New chat" }
        }
        try await wait { fixture.coordinator.field == nil }
        release?.resume()
        await fixture.queue.drain()
        expect(first.text == "First draft", "Queued speech cannot write into its canceled draft")
        expect(state.chat.text == (closing ? "First draft" : "New chat"), "Queued speech cannot cross chats")
        expect(fixture.messages.isEmpty, "Discarding queued speech is silent")
    }

    private static func testSoundsOff() async throws {
        let fixture = Fixture()
        fixture.settings.dictationPlaysSounds = false
        let editor = ComposerTextView()
        AudioEvents.log = []
        fixture.coordinator.toggle(into: editor)
        expect(AudioEvents.log == ["duck"], "Without sounds, ducking still starts at the press")
        try await wait { fixture.capture.isRecording }
        fixture.coordinator.toggle(into: editor)
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Spoken words")
        try await wait { fixture.coordinator.field == nil }
        expect(
            !AudioEvents.log.contains("start cue") && !AudioEvents.log.contains("stop cue"),
            "No cue plays unless sounds are on")
    }

    private static func testSounds() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        AudioEvents.log = []
        try await fixture.start(into: editor)
        try await Task.sleep(for: .milliseconds(20))
        expect(AudioEvents.log.isEmpty, "The start cue waits for the microphone's first samples")
        fixture.capture.onLevels?([])
        try await wait { AudioEvents.log.contains("duck") }
        expect(
            AudioEvents.log == ["start cue", "duck"],
            "The start cue plays on the first samples, with ducking")
        fixture.coordinator.toggle(into: editor)
        expect(
            AudioEvents.log == ["start cue", "duck", "restore", "stop cue"],
            "The stop cue plays once the volume is restored, before the microphone closes")
        expect(fixture.capture.isRecording, "The microphone is still open when the stop cue plays")
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Spoken words")
        try await wait { fixture.coordinator.field == nil }
        expect(editor.string == "Spoken words", "Sounds leave the transcript untouched")
    }

    private static func testCancelSilently() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        AudioEvents.log = []
        try await fixture.start(into: editor)
        fixture.capture.onLevels?([])
        try await wait { AudioEvents.log.contains("duck") }
        fixture.coordinator.cancel(in: editor)
        try await wait { !fixture.capture.isRecording }
        try await Task.sleep(for: .milliseconds(50))
        expect(!AudioEvents.log.contains("stop cue"), "Cancelling plays no stop cue")
    }

    private static func testCancelDuringStartCue() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        AudioEvents.log = []
        try await fixture.start(into: editor)
        fixture.capture.isBluetooth = true
        fixture.capture.onLevels?([])
        fixture.coordinator.cancel(in: editor)
        try await Task.sleep(for: .milliseconds(600))
        expect(
            !AudioEvents.log.contains("start cue") && !AudioEvents.log.contains("duck"),
            "A session cancelled before its start cue plays no cue and never ducks")
    }

    private static func testBluetoothStartCue() async throws {
        let fixture = Fixture()
        let editor = ComposerTextView()
        AudioEvents.log = []
        try await fixture.start(into: editor)
        fixture.capture.isBluetooth = true
        let samples = ContinuousClock.now
        fixture.capture.onLevels?([])
        try await wait { AudioEvents.log.contains("start cue") }
        expect(
            ContinuousClock.now - samples >= .milliseconds(500),
            "A Bluetooth microphone delays the start cue until its headset has switched output")
        fixture.coordinator.cancel(in: editor)
    }

    private static func testHoldAndDoubleTapHandsFree() async throws {
        // 1. Hold-key (Fn/Globe) double-tap starts hands-free recording; release ignores stop; single tap stops.
        do {
            let fixture = Fixture()
            fixture.settings.dictationMode = .pushToTalk
            fixture.settings.dictationDoubleTapToLock = true
            fixture.hotKeys.dictationBinding = .init(shortcut: nil, holdKey: 63)

            // Bare single tap while idle does not start push-to-talk recording.
            fixture.coordinator.holdTapped()
            try await Task.sleep(for: .milliseconds(20))
            expect(!fixture.capture.isRecording, "A bare single Fn tap while idle does not start push-to-talk")

            // Double-tap enters hands-free lock and ignores hold release.
            fixture.coordinator.holdDoubleTapped()
            try await wait { fixture.capture.isRecording }
            expect(fixture.coordinator.isHandsFreeLocked, "Double-tap Fn locks hands-free mode")
            fixture.coordinator.released()
            expect(fixture.capture.isRecording, "Release does not stop a hands-free locked session")

            // A subsequent single tap stops hands-free recording and transcribes.
            fixture.coordinator.holdTapped()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("Hands free transcript")
            try await wait { !fixture.coordinator.isHandsFreeLocked && Paster.copies.last == "Hands free transcript" }
            expect(true, "Single tap cleanly finishes a hands-free session")
        }

        // 2. Rapid combo double-tap locks instead of stopping on the second press.
        do {
            let fixture = Fixture()
            fixture.settings.dictationMode = .pushToTalk
            fixture.settings.dictationDoubleTapToLock = true
            fixture.hotKeys.dictationBinding = .init(shortcut: 49, holdKey: nil)

            fixture.coordinator.pressed()
            fixture.coordinator.released()
            fixture.coordinator.pressed()
            fixture.coordinator.released()
            try await wait { fixture.capture.isRecording }
            expect(fixture.coordinator.isHandsFreeLocked, "Rapid combo double-tap locks hands-free instead of stopping")
            expect(fixture.models.pending == nil, "Locked session keeps recording after second release")
            fixture.coordinator.cancel()
            try await wait { !fixture.capture.isRecording }
        }

        // 3. Injected secure input pauses shortcut recording without consulting host macOS state.
        do {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.settings.dictationMode = .pushToTalk
            fixture.settings.dictationDoubleTapToLock = true
            fixture.hotKeys.dictationBinding = .init(shortcut: nil, holdKey: 63)
            fixture.isSecureInput = true

            fixture.coordinator.holdDoubleTapped()
            try await Task.sleep(for: .milliseconds(20))
            expect(!fixture.capture.isRecording && !fixture.panel.isVisible,
                   "Injected secure input blocks shortcut recording")
            expect(fixture.messages.last == String(localized: "Dictation is paused inside password fields"),
                   "Injected secure input reports password-field pause message")

            fixture.isSecureInput = false
            fixture.coordinator.holdDoubleTapped()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.cancel()
            try await wait { !fixture.capture.isRecording }
        }
    }

    private static func testWisprVoiceSubmitRestoreAndEnumerations() async throws {
        Permissions.accessibilityTrusted = true
        defer { Permissions.accessibilityTrusted = false }

        // 1. Default .paste preserves user clipboard (restorePasteboard == true), formats enumerations,
        //    strips trailing "press enter" and requests Return press after pasting.
        do {
            let fixture = Fixture()
            fixture.settings.dictationMode = .pushToTalk
            fixture.settings.dictationDestination = .paste
            fixture.settings.dictationAutoCopyToClipboard = false
            fixture.settings.dictationVoiceSubmit = true
            fixture.hotKeys.dictationBinding = .init(shortcut: nil, holdKey: 63)

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.released() // Exercises 120ms tail buffer before accept()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("First buy milk. Second write tests. Press enter.")
            try await wait { Paster.copies.last == "1. Buy milk.\n2. Write tests" }
            expect(Paster.lastRestorePasteboard == true, "Paste-only mode restores prior clipboard")
            expect(Paster.lastPressReturn == true, "Trailing 'Press enter' strips command and submits Return")
        }

        // 2. Auto-copy keeps clipboard (restorePasteboard == false) and negated phrase avoids submit.
        do {
            let fixture = Fixture()
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .paste
            fixture.settings.dictationAutoCopyToClipboard = true
            fixture.settings.dictationVoiceSubmit = true

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("Don't press enter")
            try await wait {
                Paster.copies.last?
                    .trimmingCharacters(in: .whitespaces)
                    .caseInsensitiveCompare("Don't press enter") == .orderedSame
            }
            expect(Paster.lastRestorePasteboard == false, "Auto-copy skips clipboard restoration")
            expect(Paster.lastPressReturn == false, "Negated 'Don't press enter' does not press Return")
        }

        // 3. Auto-learn inserted span isolation helper handles both suffix and mid-document edits.
        expect(
            DictationCoordinator.extractInsertedSegment(
                baseline: "Topics - Notes",
                updated: "Topics - Notes Cedar works"
            ) == "Cedar works",
            "Auto-learn segment extractor isolates appended pasted span"
        )
        expect(
            DictationCoordinator.extractInsertedSegment(
                baseline: "I met today",
                updated: "I met Jordan Ellis today"
            ) == "Jordan Ellis",
            "Auto-learn segment extractor isolates mid-sentence edited span"
        )
    }

    private static func testDirectWriteOutcomes() {
        typealias Result = DictationInsertionContext.DirectInsertion
        func classify(_ status: AXError, _ value: String?) -> Result {
            DictationInsertionContext.classifyWrite(
                status: status, original: "draft", expected: "draft revised", observed: value)
        }
        expect(classify(.success, "draft revised") == .inserted, "Exact readback confirms the write")
        expect(classify(.cannotComplete, "draft revised") == .inserted, "Timeout can still mean success")
        expect(classify(.cannotComplete, "draft") == .uncertain, "A delayed write must not trigger a second paste")
        expect(classify(.success, nil) == .uncertain, "Missing readback must not trigger a second paste")
        expect(classify(.success, "Draft revised") == .uncertain, "Editor autocorrection must not duplicate text")
        expect(classify(.attributeUnsupported, "draft") == .notWritten, "Explicit refusal permits fallback")
        expect(classify(.attributeUnsupported, "changed") == .uncertain, "Concurrent edits prevent retry")
    }

    private static func testFallbackActions() async throws {
        // 1. Repeated copy works while open, cancel rotates token before close, and stale copy is a no-op.
        do {
            let fixture = Fixture()
            let previous = Permissions.accessibilityTrusted
            Permissions.accessibilityTrusted = false
            defer {
                Permissions.accessibilityTrusted = previous
                fixture.cleanup()
            }
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .paste
            fixture.settings.dictationInstantInsertion = true
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("draft for review")
            try await wait { DictationPanelController.latest?.state.fallbackText != nil }
            let panel = DictationPanelController.latest!
            let state = panel.state
            let staleCopy = state.onCopyFallback
            let copies = Paster.copies.count
            state.onCopyFallback?()
            state.onCopyFallback?()
            expect(Paster.copies.count == copies + 2, "Repeated copy works while fallback card is open")

            var copyDuringCloseRan = false
            let beforeClose = Paster.copies.count
            panel.onClose = {
                staleCopy?()
                copyDuringCloseRan = Paster.copies.count != beforeClose
            }
            state.onCancel?()
            expect(!copyDuringCloseRan, "cancel() rotates token before panel.close()")
            expect(
                state.fallbackText == nil && state.onCopyFallback == nil && state.phase == .idle,
                "Dismissal clears the transcript, action, and resets phase to idle")
            staleCopy?()
            expect(Paster.copies.count == beforeClose, "Stale copy closure has zero effect after dismissal")
        }

        // 2. Replacing fallback card A with card B invalidates card A's copy closure.
        do {
            let fixture = Fixture()
            let previous = Permissions.accessibilityTrusted
            Permissions.accessibilityTrusted = false
            defer {
                Permissions.accessibilityTrusted = previous
                fixture.cleanup()
            }
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .paste
            fixture.settings.dictationInstantInsertion = true
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("first draft")
            try await wait { DictationPanelController.latest?.state.fallbackText == "First draft" }
            let cardACopy = DictationPanelController.latest?.state.onCopyFallback

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("second draft")
            try await wait { DictationPanelController.latest?.state.fallbackText == "Second draft" }
            let before = Paster.copies.count
            cardACopy?()
            expect(Paster.copies.count == before, "Replaced card's copy closure has zero effect")
            DictationPanelController.latest?.state.onCopyFallback?()
            expect(Paster.copies.last == "Second draft", "Replacement card's copy closure copies new text")
        }

        // 3. Secure input pauses delivery before fallback; if active while a card is open, Copy uses concealed text.
        do {
            let fixture = Fixture()
            let previous = Permissions.accessibilityTrusted
            Permissions.accessibilityTrusted = false
            defer {
                Permissions.accessibilityTrusted = previous
                fixture.cleanup()
            }
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .paste
            fixture.settings.dictationInstantInsertion = true
            let copiesBeforePause = Paster.copies.count
            let concealedBeforePause = Paster.concealedCopies.count
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.isSecureInput = true
            fixture.models.finish("secret note")
            try await wait { !fixture.messages.isEmpty }
            expect(
                Paster.copies.count == copiesBeforePause
                    && Paster.concealedCopies.count == concealedBeforePause
                    && DictationPanelController.latest?.state.fallbackText == nil,
                "Secure input pauses delivery before fallback without copying or showing preview")

            // When a fallback card is already open and Secure Input turns on, Copy must write concealed text.
            fixture.isSecureInput = false
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("sensitive draft")
            try await wait { DictationPanelController.latest?.state.fallbackText == "Sensitive draft" }
            let state = DictationPanelController.latest!.state
            fixture.isSecureInput = true
            let concealedBefore = Paster.concealedCopies.count
            state.onCopyFallback?()
            expect(
                Paster.concealedCopies.count == concealedBefore + 1,
                "Fallback Copy switches to concealed text when Secure Input activates while card is open")

            // Verify panel redaction flag directly when Secure Input triggers card presentation.
            _ = DictationPanelController.latest?.showFallbackCard(
                text: "Sensitive draft",
                subtitle: "Secure input active",
                isSecureInput: true
            )
            expect(
                DictationPanelController.latest?.state.isFallbackRedacted == true,
                "Fallback card redacts preview when presented under Secure Input")
        }

        // 4. Retry paste rejects secure input and handles .fallback without stranding the card.
        do {
            let fixture = Fixture()
            let previous = Permissions.accessibilityTrusted
            Permissions.accessibilityTrusted = false
            Paster.nextPasteOutcome = nil
            defer {
                Permissions.accessibilityTrusted = previous
                Paster.nextPasteOutcome = nil
                fixture.cleanup()
            }
            let targetApp = NSWorkspace.shared.frontmostApplication ?? NSRunningApplication.current
            fixture.targetOverride = { .external(targetApp) }
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .paste
            fixture.settings.dictationInstantInsertion = true
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("retry draft")
            try await wait { DictationPanelController.latest?.state.onRetryPasteFallback != nil }
            let state = DictationPanelController.latest!.state
            let copiesBeforeSecure = Paster.copies.count
            Permissions.accessibilityTrusted = true
            fixture.isSecureInput = true
            state.onRetryPasteFallback?()
            expect(
                Paster.copies.count == copiesBeforeSecure && state.onRetryPasteFallback != nil,
                "Retry paste rejects when Secure Input becomes active")

            if targetApp.isActive, !targetApp.isTerminated {
                fixture.isSecureInput = false
                Paster.nextPasteOutcome = .fallback(.remoteCopied)
                state.onRetryPasteFallback?()
                expect(
                    state.fallbackSubtitle == String(localized: "Copied — paste in remote session")
                        && state.onRetryPasteFallback != nil,
                    "Retry paste .fallback updates subtitle and keeps Retry available")
            }
        }
    }

    private static func testNewerClipboardWriteWins() async throws {
        let fixture = Fixture()
        let wasTrusted = Permissions.accessibilityTrusted
        Permissions.accessibilityTrusted = true
        defer {
            Permissions.accessibilityTrusted = wasTrusted
            Paster.simulateNewerWrite = false
            fixture.cleanup()
        }
        fixture.settings.dictationMode = .toggle
        fixture.settings.dictationDestination = .paste
        fixture.settings.dictationAutoCopyToClipboard = true
        fixture.settings.dictationInstantInsertion = true
        Paster.simulateNewerWrite = true
        fixture.coordinator.pressed()
        try await wait { fixture.capture.isRecording }
        fixture.coordinator.pressed()
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("draft for review")
        try await wait { !Paster.simulateNewerWrite }
        expect(Paster.copies.last == "newer user copy", "Suppression must not copy the transcript again")
    }

    private static func testFailureRecoveryAndSpeculativePauseChunk() async throws {
        // 1. ASR failure on >= 0.8s speech preserves audio in DictationHistoryStore recovery item.
        do {
            let fixture = Fixture()
            fixture.settings.dictationMode = .toggle
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.simulatedSamples = [Float](repeating: 0.05, count: 16_000)
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.fail(
                NSError(domain: "dictation.test", code: 42, userInfo: [NSLocalizedDescriptionKey: "Engine hiccup"]))
            try await wait { fixture.coordinator.historyStore.items.first?.text == "[Dictation Recovery — failed transcription]" }
            await fixture.coordinator.historyStore.flushPendingWrites()
            expect(
                fixture.messages.last?.contains("Audio saved in Dictation History") == true,
                "Failed >=0.8s dictation preserves recovery audio and notifies user"
            )

            // Retry / re-transcribe the recovered history item end-to-end with another model.
            if let recovered = fixture.coordinator.historyStore.items.first(where: {
                $0.text == "[Dictation Recovery — failed transcription]"
            }) {
                fixture.settings.dictationAutoAppRouting = false
                fixture.coordinator.retranscribeHistoryItem(recovered, using: .redux)
                try await wait { fixture.models.pending != nil }
                fixture.models.finish("Recovered transcript successfully.")
                try await wait {
                    fixture.coordinator.historyStore.items.first(where: { $0.id == recovered.id })?.text
                        == "Recovered transcript successfully."
                }
                expect(
                    fixture.coordinator.historyStore.items.first(where: { $0.id == recovered.id })?.text
                        == "Recovered transcript successfully.",
                    "Recovery retry re-transcribes saved audio archive and updates History"
                )
            } else {
                fatalError("Missing recovery item for retry test")
            }
        }

        // 2. Toggle mode ignores speculative pause boundaries so sentences never split mid-utterance.
        do {
            Permissions.accessibilityTrusted = true
            defer { Permissions.accessibilityTrusted = false }
            let fixture = Fixture()
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .paste
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.snapshotSamples = [Float](repeating: 0.05, count: 56_000)
            fixture.capture.onPauseBoundary?(56_000)
            try await Task.sleep(for: .milliseconds(25))
            expect(
                fixture.models.pending == nil,
                "Toggle mode ignores speculative pause boundary to keep a single contiguous buffer"
            )
            fixture.capture.simulatedSamples = [Float](repeating: 0.05, count: 72_000)
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("Alpha clause. Beta clause.")
            try await wait {
                Paster.copies.last?.trimmingCharacters(in: .whitespaces) == "Alpha clause. Beta clause."
            }
            expect(
                Paster.copies.last?.trimmingCharacters(in: .whitespaces) == "Alpha clause. Beta clause.",
                "Contiguous toggle dictation delivers full utterance in one pass"
            )
            expect(
                fixture.coordinator.lastStageTelemetry != nil,
                "Coordinator records per-stage latency telemetry snapshot"
            )
        }

        // 2b. Cancelling while capture.stop() is awaiting must rescue returned audio without losing it (D-P1-04).
        do {
            Permissions.accessibilityTrusted = true
            defer { Permissions.accessibilityTrusted = false }
            let fixture = Fixture()
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationRetainCancelled = false
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            let marker = String(UUID().uuidString.prefix(6)).lowercased()
            fixture.capture.simulatedSamples = [Float](repeating: 0.04, count: 48_000)
            fixture.capture.holdNextStop()
            fixture.coordinator.pressed() // accept() enters await capture.stop()
            try await wait { fixture.capture.isAwaitingStop }
            fixture.coordinator.cancel() // cancels while capture.stop() is still suspended
            fixture.capture.releaseHeldStop()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("rescued during stop \(marker)")
            let expected = "Rescued during stop \(marker)"
            try await wait {
                fixture.coordinator.historyStore.items.contains { $0.text == expected }
                    && fixture.coordinator.lastDictation == expected
            }
            expect(
                fixture.coordinator.historyStore.items.contains { $0.text == expected },
                "Cancelling while capture.stop() awaits rescues returned audio into History (D-P1-04)"
            )
            expect(
                Paster.copies.last?.contains(marker) != true,
                "Rescued cancelled dictation never pastes into the focused app"
            )
        }

        // Pauses must preserve audio and the deterministic toggle without AI Polish.
        do {
            Permissions.accessibilityTrusted = true
            defer { Permissions.accessibilityTrusted = false }
            let fixture = Fixture()
            fixture.settings.dictationMode = .pushToTalk
            fixture.hotKeys.dictationBinding = .init(shortcut: 49, holdKey: nil)
            fixture.settings.dictationDestination = .copy
            fixture.settings.dictationAutoAppRouting = false
            fixture.settings.dictationS1Enabled = false
            fixture.settings.dictationDeterministicBacktracks = true
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.snapshotSamples = [Float](repeating: 0.05, count: 56_000)
            fixture.capture.onPauseBoundary?(56_000)
            try await Task.sleep(for: .milliseconds(25))
            expect(
                fixture.models.pending == nil,
                "Push-to-talk ignores speculative pause boundary so opening sentences never split"
            )
            fixture.capture.simulatedSamples = [Float](repeating: 0.05, count: 80_000)
            fixture.coordinator.released()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("Call John, sorry I mean Sarah.")
            try await wait {
                Paster.copies.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "Call Sarah."
            }
            expect(
                Paster.copies.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "Call Sarah.",
                "Deterministic backtrack resolution works cleanly when AI Polish is off and toggle is on"
            )

            // With AI Polish enabled (Smart + localS1), deterministic self-repairs run BEFORE LLM gating.
            Paster.copies.removeAll()
            fixture.settings.dictationS1Enabled = true
            fixture.settings.dictationAlwaysPolish = false
            fixture.settings.dictationPolishProvider = .localS1
            fixture.settings.dictationDeterministicBacktracks = true
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.simulatedSamples = [Float](repeating: 0.05, count: 80_000)
            fixture.coordinator.released()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("Call John, sorry I mean Sarah.")
            try await wait { !Paster.copies.isEmpty }
            expect(
                Paster.copies.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "Call Sarah.",
                "Rules-first backtrack resolution repairs before S1 gating even when Smart mode is on (D-P1-05)"
            )

            Paster.copies.removeAll()
            fixture.settings.dictationS1Enabled = false
            fixture.settings.dictationDeterministicBacktracks = false
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.simulatedSamples = [Float](repeating: 0.05, count: 80_000)
            fixture.coordinator.released()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("Call John, sorry I mean Sarah.")
            try await wait { !Paster.copies.isEmpty }
            expect(
                Paster.copies.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "Call John, sorry I mean Sarah.",
                "Deterministic backtrack resolution stays off when user disables toggle while AI Polish is off"
            )
        }
    }

    private static func testPhase3VoiceMetaCommandsAndSyntax() async throws {
        // Standalone voice meta-command executes in-app without pasting the literal phrase.
        let fixture = Fixture()
        fixture.settings.dictationVoiceCommandsEnabled = true
        let editor = ComposerTextView()
        editor.string = "Hello world"
        try await fixture.start(into: editor)
        fixture.coordinator.toggle(into: editor)
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Select all.")
        try await wait { fixture.coordinator.field == nil }
        expect(
            fixture.coordinator.lastExecutedVoiceCommand == .selectAll,
            "Standalone 'Select all.' executes voice command rather than pasting literal text"
        )
        expect(
            editor.string == "Hello world",
            "Executed voice meta-command does not overwrite editor contents with command phrase"
        )
    }

    private static func testPhase4InjectionAndPillHUD() async throws {
        // 1. Floating pill appears immediately on keypress before capture finishes; compact & fallback card work cleanly.
        let fixture = Fixture()
        fixture.settings.dictationMode = .toggle
        fixture.settings.dictationDestination = .paste
        fixture.settings.dictationPillPosition = .topNotch
        fixture.settings.dictationCompactPill = true
        fixture.settings.dictationLanguage = "Hindi"
        Permissions.accessibilityTrusted = false

        fixture.coordinator.pressed()
        expect(fixture.panel.isVisible, "Floating HUD pill appears synchronously at 0 ms before capture finishes")
        expect(fixture.panel.state.isCompact, "Panel tracks compact orb preference")
        expect(fixture.panel.state.activeLanguageCode == "HI", "Panel surfaces ISO code badge for active language")

        try await wait { fixture.capture.isRecording }
        fixture.coordinator.pressed()
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Accessibility fallback phrase")
        try await wait { fixture.panel.state.phase == .fallback }
        expect(
            fixture.panel.isVisible
                && fixture.panel.state.fallbackText == "Accessibility fallback phrase",
            "Untrusted Accessibility pops fallback copy HUD card instead of silently dropping text"
        )

        // 2. Quartz top-left AX bounds convert cleanly to Cocoa bottom-left screen coordinates.
        let converted = DictationInsertionContext.cocoaRect(
            fromQuartzAXRect: CGRect(x: 200, y: 100, width: 2, height: 18),
            primaryScreenHeight: 1080
        )
        expect(
            converted == CGRect(x: 200, y: 962, width: 2, height: 18),
            "AX caret Quartz coordinates convert accurately into Cocoa screen coordinates"
        )
        expect(
            DictationPillPosition.allCases.count == 4,
            "All four floating pill placement modes are registered"
        )

        // 3. Redacted diagnostic bundle exports valid JSON without exposing API keys or transcripts.
        let jsonStr = fixture.coordinator.redactedDiagnosticBundleJSON()
        let jsonObj = try JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any]
        expect(
            jsonObj?["activeModel"] is String
                && !jsonStr.contains("groqAPIKey")
                && !jsonStr.contains("Accessibility fallback phrase"),
            "Diagnostic export produces valid redacted JSON excluding secrets and transcripts"
        )

        // 4. D-P2-08: Single-source pill layout widths, anchor symmetry, debounce bypass, and resize triggers.
        let compactIdle = DictationPillLayout.widthBounds(for: .init(
            isCompact: true, isLockedHandsFree: false, isHovering: false,
            isRawMode: false, isMicSilent: false, isClamshellMuffled: false,
            commandModeText: nil, previewText: ""
        ))
        let compactLocked = DictationPillLayout.widthBounds(for: .init(
            isCompact: true, isLockedHandsFree: true, isHovering: false,
            isRawMode: false, isMicSilent: false, isClamshellMuffled: false,
            commandModeText: nil, previewText: ""
        ))
        let compactHover = DictationPillLayout.widthBounds(for: .init(
            isCompact: true, isLockedHandsFree: false, isHovering: true,
            isRawMode: false, isMicSilent: false, isClamshellMuffled: false,
            commandModeText: nil, previewText: ""
        ))
        expect(
            compactIdle.target == 84 && compactIdle.max == 84
                && compactLocked.target == 116 && compactLocked.max == 116
                && compactHover.target == 116 && compactHover.max == 116,
            "Compact pill layout matches 84 pt idle and 116 pt locked/hover with zero drift (D-P2-08)"
        )
        let stdIdle = DictationPillLayout.widthBounds(for: .init(
            isCompact: false, isLockedHandsFree: false, isHovering: false,
            isRawMode: false, isMicSilent: false, isClamshellMuffled: false,
            commandModeText: nil, previewText: ""
        ))
        let stdLocked = DictationPillLayout.widthBounds(for: .init(
            isCompact: false, isLockedHandsFree: true, isHovering: false,
            isRawMode: false, isMicSilent: false, isClamshellMuffled: false,
            commandModeText: nil, previewText: ""
        ))
        let stdLockedShortPreview = DictationPillLayout.widthBounds(for: .init(
            isCompact: false, isLockedHandsFree: true, isHovering: false,
            isRawMode: false, isMicSilent: false, isClamshellMuffled: false,
            commandModeText: nil, previewText: "Hi"
        ))
        expect(
            stdIdle.target == 192 && stdIdle.max == 192
                && stdLocked.target == 248 && stdLocked.max == 248
                && stdLockedShortPreview.target >= 248,
            "Standard pill layout matches 192/248 pt and never shrinks while locked on short preview (D-P2-08)"
        )
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let full = CGRect(x: 0, y: 0, width: 1440, height: 938)
        let f84 = DictationPillLayout.frameForPill(
            size: CGSize(width: 84, height: 34), position: .bottomCenter,
            visibleFrame: visible, fullFrame: full, caretRect: nil
        )
        let f116 = DictationPillLayout.frameForPill(
            size: CGSize(width: 116, height: 34), position: .bottomCenter,
            visibleFrame: visible, fullFrame: full, caretRect: nil
        )
        let tr84 = DictationPillLayout.frameForPill(
            size: CGSize(width: 84, height: 34), position: .topRight,
            visibleFrame: visible, fullFrame: full, caretRect: nil
        )
        let tr116 = DictationPillLayout.frameForPill(
            size: CGSize(width: 116, height: 34), position: .topRight,
            visibleFrame: visible, fullFrame: full, caretRect: nil
        )
        expect(
            abs(f84.midX - f116.midX) < 0.01 && abs(tr84.maxX - tr116.maxX) < 0.01,
            "Pill resize preserves center anchor on bottomCenter and right edge on topRight (D-P2-08)"
        )
        expect(
            DictationPillLayout.shouldResize(
                current: CGSize(width: 84, height: 34),
                target: CGSize(width: 89, height: 34),
                elapsed: 0.01,
                immediate: true,
                previewCleared: false
            ),
            "Discrete pill transitions bypass preview debounce and deadband (D-P2-08)"
        )

        // Verify coordinator invokes resizeForCurrentState on PTT double-tap lock and silence/clamshell warnings.
        let pttFixture = Fixture()
        pttFixture.settings.dictationMode = .pushToTalk
        pttFixture.settings.dictationCompactPill = true
        pttFixture.settings.dictationDoubleTapToLock = true
        pttFixture.hotKeys.dictationBinding = .init(shortcut: 49, holdKey: nil)
        pttFixture.coordinator.pressed()
        try await wait { pttFixture.capture.isRecording }
        let resizesBeforeLock = pttFixture.panel.resizeCallCount
        pttFixture.coordinator.pressed() // second press locks hands-free
        expect(
            pttFixture.coordinator.isHandsFreeLocked
                && pttFixture.panel.state.isLockedHandsFree
                && pttFixture.panel.resizeCallCount == resizesBeforeLock + 1,
            "Double-tap PTT lock triggers resizeForCurrentState immediately (D-P2-08)"
        )
        let resizesBeforeWarn = pttFixture.panel.resizeCallCount
        pttFixture.capture.onSilenceWarning?(true)
        pttFixture.capture.onClamshellWarning?(true)
        expect(
            pttFixture.panel.resizeCallCount == resizesBeforeWarn + 2,
            "Silence and clamshell warnings trigger immediate pill resize (D-P2-08)"
        )
        pttFixture.coordinator.cancel()
        try await wait { !pttFixture.capture.isRecording }
    }

    private static func testOffMainAudioCallbacks() async throws {
        let fixture = Fixture()
        _ = fixture.coordinator
        let onSamples = fixture.capture.onSamples
        let onPauseBoundary = fixture.capture.onPauseBoundary
        expect(onSamples != nil && onPauseBoundary != nil, "Coordinator attaches capture sample callbacks")

        let chunk = [Float](repeating: 0.02, count: 1_600)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue(label: "test.dictation.audioCollectorQueue").async {
                onSamples?(chunk)
                onPauseBoundary?(32_000)
                continuation.resume()
            }
        }
        try await Task.sleep(for: .milliseconds(25))
        expect(true, "Coordinator capture callbacks run on background audio queue without MainActor trap")
    }

    private static func testLongHoldRescueAndAutoStopGuard() async throws {
        // Cancelling a long hold saves text and audio even if retainCancelled is off.
        do {
            let fixture = Fixture()
            fixture.settings.dictationMode = .pushToTalk
            fixture.settings.dictationRetainCancelled = false
            fixture.settings.dictationAutoStopSilenceSeconds = 8.0
            fixture.hotKeys.dictationBinding = .init(shortcut: nil, holdKey: 63)

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            expect(
                fixture.capture.lastAutoStopSilenceSeconds == 0,
                "Active physical push-to-talk hold ignores auto-stop silence timer"
            )

            let marker1 = String(UUID().uuidString.prefix(6)).lowercased()
            fixture.capture.simulatedSamples = [Float](repeating: 0.04, count: 48_000)
            fixture.coordinator.cancel()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("independent \(marker1). at least try to be")
            let expected1 = "Independent \(marker1). At least try to be"
            try await wait {
                fixture.coordinator.historyStore.items.contains { $0.text == expected1 }
                    && fixture.coordinator.lastDictation == expected1
            }
            if let rescued = fixture.coordinator.historyStore.items.first(where: { $0.text == expected1 }) {
                fixture.coordinator.historyStore.delete(id: rescued.id)
            }
            expect(
                true,
                "Interrupted long hold rescues transcript into History and normalizes sentence capitalization"
            )
        }

        // 2. Cancelling while .transcribing is still running rescues activeTranscriptionSamples into History.
        do {
            let fixture = Fixture()
            fixture.settings.dictationMode = .pushToTalk
            fixture.settings.dictationRetainCancelled = false
            fixture.hotKeys.dictationBinding = .init(shortcut: nil, holdKey: 63)

            let marker2 = String(UUID().uuidString.prefix(6)).lowercased()
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.simulatedSamples = [Float](repeating: 0.04, count: 52_000)
            fixture.coordinator.accept()
            try await wait { fixture.models.pending != nil }
            fixture.coordinator.cancel()
            // Unblock the in-flight accept() mock continuation first, then answer the rescue call cleanly.
            fixture.models.fail(CancellationError())
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("recovered after transcribing cancel \(marker2)")
            let expected2 = "Recovered after transcribing cancel \(marker2)"
            try await wait {
                fixture.coordinator.historyStore.items.contains { $0.text == expected2 }
            }
            if let rescued = fixture.coordinator.historyStore.items.first(where: { $0.text == expected2 }) {
                fixture.coordinator.historyStore.delete(id: rescued.id)
            }
            expect(true, "Cancelling during .transcribing rescues buffered audio instead of dropping it")
        }
    }

    private static func testControlCharacterStrippingAndHealing() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-nul-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "com.sauravsz.szcast.nultest.\(UUID().uuidString)"
        guard let isolatedDefaults = UserDefaults(suiteName: suiteName) else { fatalError("Missing fixture suite") }
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }

        // 1. DictationDictionaryStore heals NUL-corrupted words & drops learned self-no-ops on load.
        let wordsURL = tempDir.appendingPathComponent("dictation-words.json")
        let poisonedWords = [
            CustomWord(canonical: "\0\0One", aliases: ["\0\0One"], category: "learned", isAutoLearned: true),
            CustomWord(canonical: "\0\0\0\0One.", aliases: ["\0\0One."], category: "learned", isAutoLearned: true),
            CustomWord(canonical: "\0\0\u{0007}Saurav", aliases: ["\0\0sourab", "\0\0"], category: "names"),
            CustomWord(canonical: "\0\0", aliases: ["blank"], category: "general")
        ]
        let encodedWords = try JSONEncoder().encode(poisonedWords)
        try encodedWords.write(to: wordsURL, options: .atomic)

        let dictStore = DictationDictionaryStore(
            fileURL: wordsURL,
            snippetsFileURL: tempDir.appendingPathComponent("snippets.json"),
            blockedWordsFileURL: tempDir.appendingPathComponent("blocked.json"),
            defaults: isolatedDefaults
        )
        dictStore.enabledPacks = []
        expect(
            dictStore.words.count == 1
                && dictStore.words.first?.canonical == "Saurav"
                && dictStore.words.first?.aliases == ["sourab"],
            "Dictionary load strips control chars, heals valid entries, and prunes learned self-no-ops"
        )
        let persistedWords = try JSONDecoder().decode([CustomWord].self, from: Data(contentsOf: wordsURL))
        expect(
            persistedWords.count == 1 && persistedWords.first?.canonical == "Saurav",
            "Dictionary load persists sanitized words.json back to disk"
        )

        dictStore.selfLearningEnabled = true
        dictStore.learnCorrection(original: "\0\0One", corrected: "One")
        expect(
            dictStore.words.count == 1,
            "learnCorrection ignores self-no-op once NUL control bytes are stripped"
        )
        dictStore.addWord(canonical: "\0\0Acronym", aliases: ["\0\0acronim"])
        _ = dictStore.importFromText("\0\0Custom\0Term -> \0\0custom alias")
        expect(
            dictStore.applyDictionaryAndPacks("one two sourab acronim custom alias")
                == "one two Saurav Acronym CustomTerm",
            "Dictionary addWord, importFromText, and applyDictionaryAndPacks produce zero NUL bytes"
        )

        // 2. DictationPatternStore removes NUL-corrupted learned patterns on init and strips pasted NULs.
        let patternsURL = tempDir.appendingPathComponent("dictation-patterns.json")
        var poisonedPatternState = DictationPatternState()
        poisonedPatternState.phrasePatterns["one"] = DictationPhrasePattern(
            sourcePhrase: "one",
            preferredPhrase: "\0\0\0\0One.",
            confirmations: 4,
            lastUpdatedAt: Date()
        )
        poisonedPatternState.phrasePatterns["\0\0two"] = DictationPhrasePattern(
            sourcePhrase: "\0\0two",
            preferredPhrase: "Two",
            confirmations: 3,
            lastUpdatedAt: Date()
        )
        poisonedPatternState.phrasePatterns["teh"] = DictationPhrasePattern(
            sourcePhrase: "teh",
            preferredPhrase: "the",
            confirmations: 3,
            lastUpdatedAt: Date()
        )
        poisonedPatternState.spellingHabits["\0\0foo"] = DictationSpellingHabit(
            variantCounts: ["\0\0Foo": 5],
            explicitPreferred: "\0\0Foo",
            lastUpdatedAt: Date()
        )
        poisonedPatternState.spellingHabits["szcast"] = DictationSpellingHabit(
            variantCounts: ["\0\0szcast": 6, "szcast": 5],
            explicitPreferred: "\0\0szcast",
            lastUpdatedAt: Date()
        )
        try JSONEncoder().encode(poisonedPatternState).write(to: patternsURL, options: .atomic)

        let patternStore = DictationPatternStore(fileURL: patternsURL)
        let formatted = patternStore.applyLearnedFormatting(
            "one of two teh things in szcast",
            bundleID: nil,
            isRawMode: false,
            isCodeOrNotes: false
        )
        expect(
            formatted == "one of two the things in szcast" && !formatted.contains("\0"),
            "PatternStore purges NUL-corrupted phrase/spelling entries on init while keeping valid patterns"
        )
        let persistedPatterns = try JSONDecoder().decode(
            DictationPatternState.self,
            from: Data(contentsOf: patternsURL)
        )
        expect(
            persistedPatterns.phrasePatterns["one"] == nil
                && persistedPatterns.phrasePatterns["\0\0two"] == nil
                && persistedPatterns.phrasePatterns["teh"]?.preferredPhrase == "the"
                && persistedPatterns.spellingHabits["\0\0foo"] == nil
                && persistedPatterns.spellingHabits["szcast"]?.explicitPreferred == nil,
            "PatternStore persists sanitized state once on init"
        )

        patternStore.ingestPostPasteEdit(
            pasted: "One.",
            edited: "\0\0One.",
            appBundleID: "com.apple.Notes"
        )
        patternStore.ingestPostPasteEdit(
            pasted: "kuber\0",
            edited: "Kuber\0",
            appBundleID: "com.apple.Notes"
        )
        await patternStore.flushForTesting()
        let rawPatternData = try String(contentsOf: patternsURL, encoding: .utf8)
        expect(
            !rawPatternData.contains("\\u0000") && !rawPatternData.contains("\0"),
            "PatternStore strips control chars from post-paste edits before ingestion"
        )

        // 3. DictationCoordinator strips NULs end-to-end and isolates pattern/history writes inside isolatedDir.
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.settings.dictationMode = .toggle
        let editor = ComposerTextView()
        try await fixture.start(into: editor)
        fixture.coordinator.toggle(into: editor)
        try await wait { fixture.models.pending != nil }
        fixture.models.finish("Alpha clause\0. Beta clause.")
        try await wait { fixture.coordinator.field == nil }
        expect(
            editor.string == "Alpha clause. Beta clause. "
                && !editor.string.contains("\0")
                && fixture.coordinator.historyStore.items.first?.text.contains("\0") == false,
            "Coordinator strips NUL bytes defensively before insertion and storage"
        )
        await fixture.coordinator.historyStore.flushPendingWrites()
        await fixture.isolatedPatternStore.flushForTesting()
        expect(
            FileManager.default.fileExists(
                atPath: fixture.isolatedDir.appendingPathComponent("patterns.json").path
            ),
            "Field test fixture isolates DictationPatternStore writes into temporary directory"
        )
    }

    private static func testCommandModeEditabilityAndWakeContext() async throws {
        let terminalIDs = [
            "com.googlecode.iterm2",
            "com.apple.Terminal",
            "com.mitchellh.ghostty",
            "dev.warp.Warp-Stable",
            "org.alacritty",
            "co.zeit.hyper",
            "net.kovidgoyal.kitty",
            "com.github.wez.wezterm"
        ]
        for bundleID in terminalIDs {
            expect(
                DictationInsertionContext.isTerminalEmulator(bundleID),
                "Terminal emulator \(bundleID) is excluded from Command Mode wake selection"
            )
        }
        expect(
            !DictationInsertionContext.isTerminalEmulator("com.apple.Notes")
                && !DictationInsertionContext.isTerminalEmulator(nil),
            "Editable note/text apps are not treated as terminal emulators"
        )
        expect(
            DictationInsertionContext.isEventOnlyTarget("com.googlecode.iterm2")
                && DictationInsertionContext.isEventOnlyTarget("com.anthropic.claudefordesktop")
                && !DictationInsertionContext.isEventOnlyTarget("com.apple.Notes"),
            "Terminals and AI desktop chat apps are marked event-only so post-paste AX diffing stays off"
        )
        expect(
            DictationInsertionContext.stripControlCharacters(
                "\0\0Hello\u{0007}\nWorld\t!",
                preserveNewlinesAndTabs: true
            ) == "Hello\nWorld\t!"
                && DictationInsertionContext.stripControlCharacters(
                    "\0\0Hello\nWorld\t!",
                    preserveNewlinesAndTabs: false
                ) == "HelloWorld!",
            "stripControlCharacters strips NUL/control bytes while selectively keeping newlines and tabs"
        )

        let editableEditor = ComposerTextView()
        editableEditor.string = "hello\0 world"
        editableEditor.setSelectedRange(NSRange(location: 0, length: editableEditor.string.count))
        let editableSnap = DictationInsertionContext.readWakeSnapshot(
            in: .ownEditor(editableEditor),
            includeSelectedText: true,
            includeCaretRect: false
        )
        expect(
            editableSnap.selectedText == "hello world",
            "Editable ownEditor keeps Command Mode wake selection and strips control chars"
        )

        let readOnlyEditor = ComposerTextView()
        readOnlyEditor.string = "commit the changes"
        readOnlyEditor.setSelectedRange(NSRange(location: 0, length: readOnlyEditor.string.count))
        readOnlyEditor.isEditable = false
        let readOnlySnap = DictationInsertionContext.readWakeSnapshot(
            in: .ownEditor(readOnlyEditor),
            includeSelectedText: true,
            includeCaretRect: false
        )
        expect(
            readOnlySnap.selectedText == nil,
            "Non-editable editor does not trigger Command Mode wake selection"
        )

        let appElement = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        expect(
            !DictationInsertionContext.isCommandModeEditableElement(appElement),
            "Non-editable AX element fails isCommandModeEditableElement check"
        )
    }

    private static func testContextLifecycleAndRankingInCoordinator() async throws {
        let nowClock = ContinuousClock.now
        let fixedDate = Date(timeIntervalSince1970: 1_765_000_000)
        let root = DictationSourcePolicy.ApprovedRoot(
            id: .init(rawValue: "SyntheticRoot"), kind: .aiosWorkspace,
            rawPath: "/example/Workspace", resolvedPath: "/example/Workspace"
        )
        let policyEnv = DictationSourcePolicy.Environment(
            namespace: .init(bytes: Data(repeating: 0x33, count: 32)), roots: [root]
        )
        let policySettings = DictationSourcePolicy.Settings()
        let descA = DictationSourcePolicy.SourceDescriptor(
            sourceKind: .regularFile, rootID: root.id,
            relativeComponents: ["AIOS — 1. Projects", "Aurora", "Plan.md"],
            fileIdentity: .init(volumeID: "FixtureVol", fileNumber: 11),
            size: 64, modifiedAt: fixedDate, policyRevision: 1, accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
        let descB = DictationSourcePolicy.SourceDescriptor(
            sourceKind: .regularFile, rootID: root.id,
            relativeComponents: ["AIOS — 1. Projects", "Boreal", "Plan.md"],
            fileIdentity: .init(volumeID: "FixtureVol", fileNumber: 12),
            size: 64, modifiedAt: fixedDate, policyRevision: 1, accessState: .readable,
            pathEvidence: .init(hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false)
        )
        let docA = root.rawPath + "/" + descA.relativeComponents.joined(separator: "/")
        let docB = root.rawPath + "/" + descB.relativeComponents.joined(separator: "/")

        func makeContextIndexURL() throws -> (dir: URL, url: URL) {
            let base = ProcessInfo.processInfo.environment["TMPDIR"].map {
                URL(filePath: $0, directoryHint: .isDirectory)
            } ?? FileManager.default.temporaryDirectory
            let rawDir = base.appending(path: "szcast-field-ctx-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: rawDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let realDir: URL
            if let ptr = realpath(rawDir.path, nil) {
                defer { free(ptr) }
                realDir = URL(filePath: String(cString: ptr), directoryHint: .isDirectory)
            } else {
                realDir = rawDir
            }
            return (realDir, realDir.appending(path: "dictation-context.sqlite", directoryHint: .notDirectory))
        }

        // 1. Denied paths (instant, raw, secure, bad OCR, no target/doc) skip index.
        do {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let (indexDir, indexURL) = try makeContextIndexURL()
            defer { try? FileManager.default.removeItem(at: indexDir) }
            let index = DictationContextIndex(configuration: .init(
                url: indexURL, environment: policyEnv, settings: policySettings,
                extractionVersion: 1, phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) },
                clock: { fixedDate }
            ))
            let lookupCount = Mutex(0)
            let currentDocURL = Mutex<String?>(docA)
            let currentUsedOCR = Mutex(false)
            var currentForeground: NSRunningApplication? = NSRunningApplication.current
            fixture.foregroundOverride = { currentForeground }
            fixture.screenContextCapturer = { _, appName, bundleID, _ in
                DictationScreenContext(
                    appName: appName, bundleID: bundleID, windowTitle: "Plan.md",
                    documentURL: currentDocURL.withLock { $0 }, selectedText: nil, surroundingText: nil,
                    visibleScreenText: nil, terms: ["Cedar"], usedOCR: currentUsedOCR.withLock { $0 }
                )
            }
            fixture.contextEnvironment = .init(
                isEnabled: { true },
                policyEnvironment: { policyEnv },
                policySettings: { policySettings },
                indexGeneration: { 1 },
                resolveActiveDocument: { screen in
                    guard let url = screen.documentURL else { return .init(documentURLString: nil) }
                    let desc = url == docB ? descB : descA
                    return .init(bundleID: screen.bundleID, appName: screen.appName,
                                 windowTitle: screen.windowTitle, documentURLString: url, descriptor: desc)
                },
                lookup: { context, tokens, request in
                    lookupCount.withLock { $0 += 1 }
                    return try await index.shadowEvidence(for: context, tokens: tokens, request: request)
                },
                dateNow: { fixedDate },
                maxLookupWait: .milliseconds(20)
            )
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationScreenContextEnabled = true
            fixture.settings.dictationMacWordRepoEnabled = true

            let denialModes: [(String, () -> Void)] = [
                ("instant", { fixture.settings.dictationInstantInsertion = true }),
                ("disabled-repo", { fixture.settings.dictationMacWordRepoEnabled = false }),
                ("disabled-screen", { fixture.settings.dictationScreenContextEnabled = false }),
                ("secure", { fixture.isSecureInput = true }),
                ("ocr-disallowed", { currentUsedOCR.withLock { $0 = true }; fixture.settings.dictationScreenOCREnabled = false }),
                ("absent-target", { currentForeground = nil }),
                ("absent-doc", { currentDocURL.withLock { $0 = nil } })
            ]
            for (label, mutate) in denialModes {
                fixture.settings.dictationInstantInsertion = false
                fixture.settings.dictationMacWordRepoEnabled = true
                fixture.settings.dictationScreenContextEnabled = true
                fixture.settings.dictationScreenOCREnabled = false
                fixture.isSecureInput = false
                currentForeground = NSRunningApplication.current
                currentDocURL.withLock { $0 = docA }
                currentUsedOCR.withLock { $0 = false }
                mutate()
                fixture.coordinator.pressed()
                if label == "secure" {
                    try await Task.sleep(for: .milliseconds(20))
                    expect(!fixture.capture.isRecording, "Secure input blocks session")
                    continue
                }
                try await wait { fixture.capture.isRecording }
                fixture.coordinator.pressed()
                try await wait { fixture.models.pending != nil }
                fixture.models.finish("cedar")
                try await wait { !fixture.panel.isVisible }
                fixture.coordinator.cancel()
                try await Task.sleep(for: .milliseconds(20))
            }

            // Raw mode also avoids the context index.
            fixture.settings.dictationInstantInsertion = false
            fixture.settings.dictationMacWordRepoEnabled = true
            fixture.settings.dictationScreenContextEnabled = true
            currentForeground = NSRunningApplication.current
            currentDocURL.withLock { $0 = docA }
            fixture.coordinator.pressedSecondary()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressedSecondary()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("cedar")
            try await wait { !fixture.panel.isVisible }
            expect(lookupCount.withLock { $0 } == 0 && !FileManager.default.fileExists(atPath: indexURL.path),
                   "Denied, instant, raw, secure, disallowed OCR, and absent paths never open the context index")
            await index.close()
        }

        // 2. Stalled project A -> B keeps B only, and deadline + 1ms falls back fast.
        do {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let (indexDir, indexURL) = try makeContextIndexURL()
            defer { try? FileManager.default.removeItem(at: indexDir) }
            let index = DictationContextIndex(configuration: .init(
                url: indexURL, environment: policyEnv, settings: policySettings,
                extractionVersion: 1, phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) },
                clock: { fixedDate }
            ))
            try await index.replace(descA, terms: [.init("CedarDesk")], scanID: 1)
            try await index.replace(descB, terms: [.init("CedarDisk")], scanID: 2)
            let gen = try await index.snapshot().generation

            var currentNow = nowClock
            let activeDoc = Mutex(docA)
            let stalledA = Mutex<CheckedContinuation<Void, Never>?>(nil)
            let startedA = AsyncStream<Void>.makeStream()
            let shouldStallA = Mutex(true)
            fixture.nowOverride = { currentNow }
            fixture.foregroundOverride = { NSRunningApplication.current }
            fixture.screenContextCapturer = { _, appName, bundleID, _ in
                DictationScreenContext(
                    appName: appName, bundleID: bundleID, windowTitle: "Plan.md",
                    documentURL: activeDoc.withLock { $0 }, selectedText: nil, surroundingText: nil,
                    visibleScreenText: nil, terms: ["Cedar"], usedOCR: false
                )
            }
            fixture.contextEnvironment = .init(
                isEnabled: { true },
                policyEnvironment: { policyEnv },
                policySettings: { policySettings },
                indexGeneration: { gen },
                resolveActiveDocument: { screen in
                    guard let url = screen.documentURL else { return .init(documentURLString: nil) }
                    let desc = url == docB ? descB : descA
                    return .init(bundleID: screen.bundleID, appName: screen.appName,
                                 windowTitle: screen.windowTitle, documentURLString: url, descriptor: desc)
                },
                lookup: { context, tokens, request in
                    if context.documentURLString == docA && shouldStallA.withLock({ $0 }) {
                        startedA.continuation.yield(())
                        await withCheckedContinuation { cont in
                            stalledA.withLock { $0 = cont }
                        }
                    }
                    return try await index.shadowEvidence(for: context, tokens: tokens, request: request)
                },
                dateNow: { fixedDate },
                maxLookupWait: .milliseconds(80)
            )
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationScreenContextEnabled = true
            fixture.settings.dictationMacWordRepoEnabled = true
            fixture.settings.dictationDestination = .copy
            fixture.isolatedWordRepository.ingestDistilledBatch(.init(
                items: [("CedarDesk", .markdown, nil, fixedDate, false),
                        ("CedarDisk", .markdown, nil, fixedDate, false)],
                focusedKeys: [], scannedAt: fixedDate
            ))

            // Start A and wait until lookup A is stalled.
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            var iter = startedA.stream.makeAsyncIterator()
            _ = await iter.next()
            fixture.coordinator.cancel()
            try await wait { !fixture.capture.isRecording }

            // Switch to B, release stalled A after B starts, and confirm B ranks CedarDisk.
            activeDoc.withLock { $0 = docB }
            shouldStallA.withLock { $0 = false }
            Paster.copies.removeAll()
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            stalledA.withLock { let c = $0; $0 = nil; return c }?.resume()
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("check cedardusk today")
            try await wait { !Paster.copies.isEmpty }
            expect(Paster.copies.last?.contains("CedarDisk") == true
                   && Paster.copies.last?.contains("CedarDesk") == false,
                   "Stalled A -> B only applies B evidence (CedarDisk)")

            // Stalled lookup falls back immediately at deadline + 1ms.
            activeDoc.withLock { $0 = docA }
            shouldStallA.withLock { $0 = true }
            Paster.copies.removeAll()
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            _ = await iter.next()
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            currentNow = nowClock.advanced(by: .milliseconds(301))
            fixture.models.finish("check cedardusk today")
            try await wait { !Paster.copies.isEmpty }
            stalledA.withLock { let c = $0; $0 = nil; return c }?.resume()
            expect(Paster.copies.last?.contains("CedarDisk") == false,
                   "At deadline + 1ms stalled lookup yields legacy result immediately")

            // 4. setEnabled(false) and prepareForTermination invalidate active lookup cleanly.
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.setEnabled(false)
            try await wait { !fixture.capture.isRecording }
            fixture.coordinator.prepareForTermination()
            await index.close()
        }

        // 3. Check 8/7/4/6 quotas, cap 48, blocked filter, and repo-slot project fit while live.
        do {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let (indexDir, indexURL) = try makeContextIndexURL()
            defer { try? FileManager.default.removeItem(at: indexDir) }
            let index = DictationContextIndex(configuration: .init(
                url: indexURL, environment: policyEnv, settings: policySettings,
                extractionVersion: 1, phoneticKey: { DictationCommonEnglishLexicon.phoneticKey($0) },
                clock: { fixedDate }
            ))
            try await index.replace(descB, terms: [.init("CedarDisk")], scanID: 1)
            let gen = try await index.snapshot().generation

            let polishPaused = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let groqBodies = Mutex<[String]>([])
            fixture.groqPolishOverride = GroqPolishService(transport: { req in
                let body = String(bytes: req.httpBody ?? Data(), encoding: .utf8) ?? ""
                groqBodies.withLock { $0.append(body) }
                await withCheckedContinuation { cont in
                    polishPaused.continuation.yield(cont)
                    polishPaused.continuation.finish()
                }
                let reply = try JSONSerialization.data(withJSONObject: [
                    "choices": [["message": ["content": "cedar"]]]
                ])
                guard let url = req.url,
                      let resp = HTTPURLResponse(
                          url: url, statusCode: 200, httpVersion: nil, headerFields: nil
                      ) else {
                    throw URLError(.badURL)
                }
                return (reply, resp)
            })
            fixture.nowOverride = { nowClock }
            fixture.foregroundOverride = { NSRunningApplication.current }
            fixture.screenContextCapturer = { _, appName, bundleID, _ in
                DictationScreenContext(
                    appName: appName, bundleID: bundleID, windowTitle: "Plan.md",
                    documentURL: docB, selectedText: nil, surroundingText: nil,
                    visibleScreenText: nil,
                    terms: ["BlockedTerm"] + (1...12).map { "ScreenW\($0)" },
                    usedOCR: false
                )
            }
            fixture.contextEnvironment = .init(
                isEnabled: { true },
                policyEnvironment: { policyEnv },
                policySettings: { policySettings },
                indexGeneration: { gen },
                resolveActiveDocument: { screen in
                    guard let url = screen.documentURL else { return .init(documentURLString: nil) }
                    return .init(bundleID: screen.bundleID, appName: screen.appName,
                                 windowTitle: screen.windowTitle, documentURLString: url, descriptor: descB)
                },
                lookup: { context, tokens, request in
                    try await index.shadowEvidence(for: context, tokens: tokens, request: request)
                },
                dateNow: { fixedDate },
                maxLookupWait: .milliseconds(80)
            )
            let nowDate = Date()
            fixture.isolatedWordRepository.ingestDistilledBatch(.init(
                items: (1...12).map { ("RepoW\($0)", .markdown, nil, nowDate, true) },
                focusedKeys: Set((1...12).map { "repow\($0)" }),
                scannedAt: nowDate
            ))
            for idx in 1...12 {
                fixture.isolatedDictionaryStore.addWord(canonical: "CustomW\(idx)")
            }
            let patternText = (1...8).map { "PatternW\($0)" }.joined(separator: " ")
            fixture.isolatedPatternStore.ingestDictation(
                recordID: UUID(), text: patternText, appBundleID: NSRunningApplication.current.bundleIdentifier
            )
            await fixture.isolatedPatternStore.flushForTesting()
            fixture.isolatedDictionaryStore.blockWord(heard: "", canonical: "BlockedTerm")
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationScreenContextEnabled = true
            fixture.settings.dictationMacWordRepoEnabled = true
            fixture.settings.dictationS1Enabled = true
            fixture.settings.dictationPolishProvider = .groq
            fixture.settings.groqAPIKey = "groq-test-key"
            fixture.settings.dictationShareVocabulary = true
            fixture.settings.dictationDestination = .copy
            Paster.copies.removeAll()

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish("cedar")

            var polishIter = polishPaused.stream.makeAsyncIterator()
            let cont = await polishIter.next()
            let merged = fixture.coordinator.mergedVocabularyHints(for: "cedar")
            let sentBody = groqBodies.withLock { $0.first ?? "" }
            cont?.resume()
            try await wait { !Paster.copies.isEmpty }
            let first25 = Array(merged.prefix(25))
            expect(merged.count <= 48 && Set(merged).count == merged.count
                   && !merged.contains("BlockedTerm") && !sentBody.contains("BlockedTerm"),
                   "mergedVocabularyHints enforces cap 48, deduplication, and blocked word exclusion")
            let customIn25 = first25.filter { $0.hasPrefix("CustomW") }.count
            let screenIn25 = first25.filter { $0.hasPrefix("ScreenW") }.count
            let patternIn25 = first25.filter { $0.hasPrefix("PatternW") }.count
            let repoIn25 = first25.filter { $0.hasPrefix("RepoW") || $0 == "CedarDisk" }.count
            expect(customIn25 == 8 && screenIn25 == 7 && patternIn25 == 4 && repoIn25 == 6
                   && first25.contains("CedarDisk") && sentBody.contains("CedarDisk"),
                   "First 25 merged hints keep exact 8/7/4/6 quotas with project terms inside repo slots")
            await index.close()
        }
    }

    private static func makeSpeechSamples(count: Int) -> [Float] {
        (0..<count).map { idx in
            Float(sin(2.0 * Double.pi * 440.0 * Double(idx) / 16_000.0)) * 0.25
        }
    }

    private static func pcm16Bytes(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            var pcm16 = Int16(clamped * 32_767.0).littleEndian
            withUnsafeBytes(of: &pcm16) { data.append(contentsOf: $0) }
        }
        return data
    }

    private nonisolated static func wavSampleCount(from data: Data) -> Int? {
        guard data.count >= 44,
              String(bytes: data.prefix(4), encoding: .ascii) == "RIFF",
              String(bytes: data[8..<12], encoding: .ascii) == "WAVE" else { return nil }
        var offset = 12
        while offset + 8 <= data.count {
            let id = String(bytes: data[offset..<(offset + 4)], encoding: .ascii)
            let size = data[(offset + 4)..<(offset + 8)].withUnsafeBytes {
                $0.loadUnaligned(as: UInt32.self).littleEndian
            }
            if id == "data" { return Int(size) / 2 }
            offset += 8 + Int(size)
        }
        return nil
    }

    private static func testDeepgramStreamingR12Matrix() async throws {
        let okResp: @Sendable (URLRequest, Data) throws -> (Data, URLResponse) = { req, body in
            guard let url = req.url,
                  let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
                throw URLError(.badURL)
            }
            return (body, resp)
        }
        let restJSON = Data("{\"results\":{\"channels\":[{\"alternatives\":[{\"transcript\":\"rest retry\"}]}]}}".utf8)
        let preRoll = makeSpeechSamples(count: 1_600)
        let live = makeSpeechSamples(count: 1_600).map { $0 * 0.5 }
        let full = preRoll + live

        // 1. Pre-roll replay ordering and complete stream produce zero REST retries.
        do {
            let sentPCM = Mutex<[Data]>([])
            let closePayloads = Mutex<[String]>([])
            let restRequests = Mutex<[URLRequest]>([])
            let socketStarted = Mutex(false)
            let closeSent = AsyncStream<Void>.makeStream()
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.settings.dictationTranscriptionProvider = .cloud
            fixture.settings.dictationCloudSpeechProvider = .deepgram
            fixture.settings.deepgramAPIKey = "dg-test-key"
            fixture.settings.dictationShareVocabulary = false
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .copy
            let deliveredFinal = Mutex(false)
            let deliveredMetadata = Mutex(false)
            fixture.deepgramStreamFactory = {
                DeepgramStreamingSession(socketFactory: { _ in
                    socketStarted.withLock { $0 = true }
                    return DeepgramStreamingSession.StreamSocket(
                        resume: {},
                        sendData: { data, done in
                            sentPCM.withLock { $0.append(data) }
                            done(nil)
                        },
                        sendText: { text in
                            closePayloads.withLock { $0.append(text) }
                            closeSent.continuation.finish()
                        },
                        receive: {
                            let sendFinal = deliveredFinal.withLock { seen -> Bool in
                                if seen { return false }
                                seen = true
                                return true
                            }
                            if sendFinal {
                                return .string(
                                    "{\"is_final\":true,\"channel\":{\"alternatives\":[{\"transcript\":\"hello world\"}]}}"
                                )
                            }
                            for await _ in closeSent.stream {}
                            let sendMeta = deliveredMetadata.withLock { seen -> Bool in
                                if seen { return false }
                                seen = true
                                return true
                            }
                            if sendMeta { return .string("{\"type\":\"Metadata\"}") }
                            throw URLError(.networkConnectionLost)
                        },
                        cancel: { _, _ in }
                    )
                })
            }
            fixture.deepgramAudioOverride = DeepgramAudioService(transport: { req in
                restRequests.withLock { $0.append(req) }
                return try okResp(req, restJSON)
            })
            Paster.copies.removeAll()
            _ = fixture.coordinator
            fixture.capture.simulatedSamples = full
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.onSamples?(preRoll)
            fixture.capture.onSamples?(live)
            try await wait { socketStarted.withLock { $0 } }
            fixture.coordinator.pressed()
            try await wait { !Paster.copies.isEmpty }
            let joinedPCM = sentPCM.withLock { $0.reduce(into: Data()) { $0.append($1) } }
            expect(joinedPCM == pcm16Bytes(full),
                   "R12 complete stream replays pre-roll and live PCM in FIFO order")
            expect(closePayloads.withLock { $0 == ["{\"type\":\"CloseStream\"}"] },
                   "R12 complete stream sends CloseStream once")
            expect(restRequests.withLock { $0.isEmpty },
                   "R12 complete stream with Metadata does not retry REST")
            expect(Paster.copies.last == "Hello world",
                   "R12 complete stream delivers streamed transcript")
        }

        // 2. Pre-roll replay waits behind consent gate and fails on flush error or overflow.
        do {
            let sentFrames = Mutex<[Data]>([])
            let postConnect = makeSpeechSamples(count: 800).map { $0 * 0.25 }
            let gate = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let replayClose = AsyncStream<Void>.makeStream()
            let replaySentFinal = Mutex(false)
            let session = DeepgramStreamingSession(socketFactory: { _ in
                DeepgramStreamingSession.StreamSocket(
                    resume: {},
                    sendData: { data, done in
                        sentFrames.withLock { $0.append(data) }
                        done(nil)
                    },
                    sendText: { _ in replayClose.continuation.finish() },
                    receive: {
                        let first = replaySentFinal.withLock { s -> Bool in
                            if s { return false }; s = true; return true
                        }
                        if first {
                            return .string("{\"is_final\":true,\"channel\":{\"alternatives\":[{\"transcript\":\"ok\"}]}}")
                        }
                        for await _ in replayClose.stream {}
                        return .string("{\"type\":\"Metadata\"}")
                    },
                    cancel: { _, _ in }
                )
            })
            let startTask = Task {
                await session.start(
                    apiKey: "dg-key", model: "nova-3", language: "en",
                    keyterms: ["CedarTerm"],
                    canShareKeyterms: {
                        await withCheckedContinuation { cont in
                            gate.continuation.yield(cont)
                            gate.continuation.finish()
                        }
                        return true
                    }
                )
            }
            var iter = gate.stream.makeAsyncIterator()
            if let cont = await iter.next() {
                await session.sendPCM(preRoll)
                await session.sendPCM(live)
                cont.resume()
            }
            await startTask.value
            await session.sendPCM(postConnect)
            try await wait { sentFrames.withLock { $0.count == 3 } }
            let flushed = sentFrames.withLock { $0 }
            expect(flushed == [pcm16Bytes(preRoll), pcm16Bytes(live), pcm16Bytes(postConnect)],
                   "R12 pre-connect pre-roll frames replay ahead of post-connect frames in order")
            await session.cancel()

            let flushClose = AsyncStream<Void>.makeStream()
            let flushSentFinal = Mutex(false)
            let failedFlushSession = DeepgramStreamingSession(socketFactory: { _ in
                DeepgramStreamingSession.StreamSocket(
                    resume: {},
                    sendData: { _, done in done(URLError(.cannotWriteToFile)) },
                    sendText: { _ in flushClose.continuation.finish() },
                    receive: {
                        let first = flushSentFinal.withLock { s -> Bool in
                            if s { return false }; s = true; return true
                        }
                        if first {
                            return .string("{\"is_final\":true,\"channel\":{\"alternatives\":[{\"transcript\":\"ok\"}]}}")
                        }
                        for await _ in flushClose.stream {}
                        return .string("{\"type\":\"Metadata\"}")
                    },
                    cancel: { _, _ in }
                )
            })
            await failedFlushSession.sendPCM(preRoll)
            await failedFlushSession.start(apiKey: "dg-key", model: "nova-3", language: "en", keyterms: [])
            let failedFlushResult = await failedFlushSession.finish(expectedSamples: preRoll.count)
            expect(failedFlushResult == nil,
                   "R12 failed pre-roll flush forces full-recording fallback")

            let overflowClose = AsyncStream<Void>.makeStream()
            let overflowSentFinal = Mutex(false)
            let overflowSession = DeepgramStreamingSession(socketFactory: { _ in
                DeepgramStreamingSession.StreamSocket(
                    resume: {},
                    sendData: { _, done in done(nil) },
                    sendText: { _ in overflowClose.continuation.finish() },
                    receive: {
                        let first = overflowSentFinal.withLock { s -> Bool in
                            if s { return false }; s = true; return true
                        }
                        if first {
                            return .string("{\"is_final\":true,\"channel\":{\"alternatives\":[{\"transcript\":\"ok\"}]}}")
                        }
                        for await _ in overflowClose.stream {}
                        return .string("{\"type\":\"Metadata\"}")
                    },
                    cancel: { _, _ in }
                )
            })
            let overflowSamples = makeSpeechSamples(count: 81_000)
            await overflowSession.sendPCM(overflowSamples)
            await overflowSession.start(apiKey: "dg-key", model: "nova-3", language: "en", keyterms: [])
            let overflowResult = await overflowSession.finish(expectedSamples: overflowSamples.count)
            expect(overflowResult == nil,
                   "R12 pre-connect buffer overflow forces full-recording fallback")
        }

        // 3. Each incomplete stream mode retries the full recording via REST exactly once.
        enum IncompleteMode: String {
            case failedSendData
            case asyncFailedSendAfterClose
            case failedCloseStream
            case missingFrames
            case timeoutNoMetadata
            case earlyClose
            case finalWithoutSummary
            case overflowBuffer
        }

        let cases: [IncompleteMode] = [
            .failedSendData, .asyncFailedSendAfterClose, .failedCloseStream, .missingFrames,
            .timeoutNoMetadata, .earlyClose, .finalWithoutSummary, .overflowBuffer
        ]
        for mode in cases {
            let restCounts = Mutex<[Int?]>([])
            let cancelCodes = Mutex<[URLSessionWebSocketTask.CloseCode]>([])
            let closePayloads = Mutex<[String]>([])
            let sentPCMBytes = Mutex(0)
            let emittedFinal = Mutex(false)
            let emittedMeta = Mutex(false)
            let socketStarted = Mutex(false)
            let finalDeliveredFlag = Mutex(false)
            let earlyCloseGate = AsyncStream<Void>.makeStream()
            let earlyCloseThrownFlag = Mutex(false)
            let closeGate = AsyncStream<Void>.makeStream()
            let deferredSendDone = Mutex<(@Sendable ((any Error)?) -> Void)?>(nil)
            let contextEnteredFlag = Mutex(false)
            let contextRelease = DispatchSemaphore(value: 0)
            let fixture = Fixture()
            defer {
                contextRelease.signal()
                fixture.cleanup()
            }
            fixture.settings.dictationTranscriptionProvider = .cloud
            fixture.settings.dictationCloudSpeechProvider = .deepgram
            fixture.settings.deepgramAPIKey = "dg-test-key"
            fixture.settings.dictationShareVocabulary = mode == .overflowBuffer
            fixture.settings.dictationScreenContextEnabled = mode == .overflowBuffer
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .copy
            if mode == .overflowBuffer {
                fixture.foregroundOverride = { NSRunningApplication.current }
                fixture.isolatedDictionaryStore.addWord(canonical: "CedarTerm")
                fixture.screenContextCapturer = { _, appName, bundleID, _ in
                    contextEnteredFlag.withLock { $0 = true }
                    _ = contextRelease.wait(timeout: .now() + 5)
                    return DictationScreenContext(
                        appName: appName, bundleID: bundleID, windowTitle: "Doc",
                        documentURL: nil, selectedText: nil, surroundingText: nil,
                        visibleScreenText: nil, terms: [], usedOCR: false
                    )
                }
            }
            let expectedSamples = mode == .overflowBuffer ? makeSpeechSamples(count: 81_000) : full
            fixture.deepgramStreamFactory = {
                DeepgramStreamingSession(socketFactory: { _ in
                    socketStarted.withLock { $0 = true }
                    return DeepgramStreamingSession.StreamSocket(
                        resume: {},
                        sendData: { data, done in
                            sentPCMBytes.withLock { $0 += data.count }
                            if mode == .failedSendData {
                                done(URLError(.cannotWriteToFile))
                            } else if mode == .asyncFailedSendAfterClose {
                                let stored = deferredSendDone.withLock { current -> Bool in
                                    if current == nil { current = done; return true }
                                    return false
                                }
                                if !stored { done(nil) }
                            } else {
                                done(nil)
                            }
                        },
                        sendText: { text in
                            closePayloads.withLock { $0.append(text) }
                            if mode == .failedCloseStream {
                                throw URLError(.networkConnectionLost)
                            }
                            if mode == .asyncFailedSendAfterClose {
                                let callback = deferredSendDone.withLock { cb in
                                    let out = cb
                                    cb = nil
                                    return out
                                }
                                callback?(URLError(.cannotWriteToFile))
                            }
                            closeGate.continuation.finish()
                        },
                        receive: {
                            let first = emittedFinal.withLock { seen -> Bool in
                                if seen { return false }
                                seen = true
                                return true
                            }
                            if first {
                                finalDeliveredFlag.withLock { $0 = true }
                                return .string(
                                    "{\"is_final\":true,\"channel\":{\"alternatives\":[{\"transcript\":\"partial final\"}]}}"
                                )
                            }
                            switch mode {
                            case .earlyClose:
                                for await _ in earlyCloseGate.stream {}
                                earlyCloseThrownFlag.withLock { $0 = true }
                                throw URLError(.networkConnectionLost)
                            case .finalWithoutSummary:
                                for await _ in closeGate.stream {}
                                throw URLError(.networkConnectionLost)
                            case .timeoutNoMetadata:
                                try await Task.sleep(for: .seconds(5))
                                throw CancellationError()
                            default:
                                for await _ in closeGate.stream {}
                                let sendMeta = emittedMeta.withLock { seen -> Bool in
                                    if seen { return false }
                                    seen = true
                                    return true
                                }
                                if sendMeta { return .string("{\"type\":\"Metadata\"}") }
                                throw URLError(.networkConnectionLost)
                            }
                        },
                        cancel: { code, _ in
                            cancelCodes.withLock { $0.append(code) }
                        }
                    )
                })
            }
            fixture.deepgramAudioOverride = DeepgramAudioService(transport: { req in
                restCounts.withLock { $0.append(wavSampleCount(from: req.httpBody ?? Data())) }
                return try okResp(req, restJSON)
            })
            Paster.copies.removeAll()
            _ = fixture.coordinator
            fixture.capture.simulatedSamples = expectedSamples
            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            if mode == .overflowBuffer {
                // Keep stream.start() blocked until the oversized frame trips pre-connect overflow.
                try await wait { contextEnteredFlag.withLock { $0 } }
                fixture.capture.onSamples?(expectedSamples)
                try await Task.sleep(for: .milliseconds(40))
                contextRelease.signal()
            } else if mode == .missingFrames {
                fixture.capture.onSamples?(preRoll)
            } else {
                fixture.capture.onSamples?(preRoll)
                fixture.capture.onSamples?(live)
            }
            try await wait { socketStarted.withLock { $0 } }
            try await wait { finalDeliveredFlag.withLock { $0 } }
            if mode == .earlyClose {
                earlyCloseGate.continuation.finish()
                try await wait { earlyCloseThrownFlag.withLock { $0 } }
                try await Task.sleep(for: .milliseconds(20))
            }
            fixture.coordinator.pressed()
            try await waitLong { !Paster.copies.isEmpty }
            let retries = restCounts.withLock { $0 }
            let sentCloses = closePayloads.withLock { $0 }
            expect(retries.count == 1, "R12 \(mode.rawValue) retries REST exactly once (got \(retries.count))")
            expect(retries.first == expectedSamples.count,
                "R12 \(mode.rawValue) uploads full recording (\(String(describing: retries.first)) vs \(expectedSamples.count))"
            )
            expect(Paster.copies.last == "Rest retry",
                   "R12 \(mode.rawValue) delivers REST transcript rather than incomplete stream")
            switch mode {
            case .failedSendData, .missingFrames, .earlyClose, .overflowBuffer:
                expect(sentCloses.isEmpty,
                       "R12 \(mode.rawValue) aborts before sending CloseStream")
            case .failedCloseStream:
                expect(sentCloses == ["{\"type\":\"CloseStream\"}"],
                       "R12 failedCloseStream attempted CloseStream payload once")
                expect(!cancelCodes.withLock { $0.contains(.goingAway) },
                       "R12 failedCloseStream does not wait for Metadata timeout")
            case .timeoutNoMetadata:
                expect(sentCloses == ["{\"type\":\"CloseStream\"}"],
                       "R12 timeoutNoMetadata sent CloseStream payload once")
                expect(cancelCodes.withLock { $0.contains(.goingAway) },
                       "R12 timeout cancels socket with goingAway")
            case .finalWithoutSummary, .asyncFailedSendAfterClose:
                expect(sentCloses == ["{\"type\":\"CloseStream\"}"],
                       "R12 \(mode.rawValue) sent CloseStream payload once")
            }
            if mode == .overflowBuffer {
                expect(sentPCMBytes.withLock { $0 == 0 },
                       "R12 overflowBuffer dropped pending pre-connect frames before connect")
            }
        }
    }

    private static func testOutboundConsentAndTransportSpies() async throws {
        let okResp: @Sendable (URLRequest, Data) throws -> (Data, URLResponse) = { req, body in
            guard let url = req.url,
                  let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
                throw URLError(.badURL)
            }
            return (body, resp)
        }

        // 1. Deepgram stream start with consent revoked drops keyterms before connect.
        do {
            let capturedRequests = Mutex<[URLRequest]>([])
            let session = DeepgramStreamingSession(socketFactory: { req in
                capturedRequests.withLock { $0.append(req) }
                return DeepgramStreamingSession.StreamSocket(
                    resume: {},
                    sendData: { _, done in done(nil) },
                    sendText: { _ in },
                    receive: { throw CancellationError() },
                    cancel: { _, _ in }
                )
            })
            let shareEnabled = Mutex(true)
            let gate = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let startTask = Task {
                await session.start(
                    apiKey: "dg-key", model: "nova-3", language: "en",
                    keyterms: ["CedarSecret"],
                    canShareKeyterms: {
                        await withCheckedContinuation { cont in
                            gate.continuation.yield(cont)
                            gate.continuation.finish()
                        }
                        return shareEnabled.withLock { $0 }
                    }
                )
            }
            var iter = gate.stream.makeAsyncIterator()
            if let cont = await iter.next() {
                shareEnabled.withLock { $0 = false }
                cont.resume()
            }
            await startTask.value
            let req = capturedRequests.withLock { $0.first }
            let query = req?.url?.query() ?? ""
            expect(req != nil && !query.contains("keyterm") && !query.contains("CedarSecret"),
                   "Deepgram stream start re-checks consent before opening socket")
            await session.cancel()
        }

        // 2. Deepgram stream miss -> REST fallback after sharing revoked sends zero keyterm/prompt.
        do {
            let streamRequests = Mutex<[URLRequest]>([])
            let restRequests = Mutex<[URLRequest]>([])
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.deepgramStreamFactory = {
                DeepgramStreamingSession(socketFactory: { req in
                    streamRequests.withLock { $0.append(req) }
                    return DeepgramStreamingSession.StreamSocket(
                        resume: {},
                        sendData: { _, done in done(nil) },
                        sendText: { _ in throw URLError(.networkConnectionLost) },
                        receive: { throw URLError(.networkConnectionLost) },
                        cancel: { _, _ in }
                    )
                })
            }
            fixture.deepgramAudioOverride = DeepgramAudioService(transport: { req in
                restRequests.withLock { $0.append(req) }
                let json = Data("{\"results\":{\"channels\":[{\"alternatives\":[{\"transcript\":\"rest ok\"}]}]}}".utf8)
                return try okResp(req, json)
            })
            fixture.isolatedDictionaryStore.addWord(canonical: "CedarSecret")
            fixture.settings.dictationTranscriptionProvider = .cloud
            fixture.settings.dictationCloudSpeechProvider = .deepgram
            fixture.settings.deepgramAPIKey = "dg-test-key"
            fixture.settings.dictationShareVocabulary = true
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .copy
            Paster.copies.removeAll()

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            try await wait { !streamRequests.withLock { $0 }.isEmpty }
            fixture.settings.dictationShareVocabulary = false
            fixture.coordinator.pressed()
            try await wait { !Paster.copies.isEmpty }
            let restURL = restRequests.withLock { $0.first?.url?.absoluteString ?? "" }
            expect(!restURL.isEmpty && !restURL.contains("keyterm") && !restURL.contains("CedarSecret"),
                   "Deepgram stream miss -> REST fallback omits keyterms after revocation")
        }

        // 3. GroqAudioService and GroqPolishService re-check consent immediately before sending.
        do {
            let groqAudioBodies = Mutex<[Data]>([])
            let groqAudio = GroqAudioService(transport: { req in
                groqAudioBodies.withLock { $0.append(req.httpBody ?? Data()) }
                return try okResp(req, Data("{\"text\":\"ok\"}".utf8))
            })
            let shareFlag = Mutex(true)
            let samples = [Float](repeating: 0.1, count: 1_600)
            _ = try await groqAudio.transcribe(
                samples: samples, apiKey: "k", prompt: "Vocabulary: SecretTerm",
                canShareVocabulary: {
                    shareFlag.withLock { $0 = false }
                    return false
                }
            )
            let audioBody = groqAudioBodies.withLock { $0.first ?? Data() }
            expect(!audioBody.isEmpty && audioBody.range(of: Data("SecretTerm".utf8)) == nil,
                   "GroqAudioService omits prompt when consent is revoked before send")
        }

        // 4. Chunked polish re-checks consent between chunks across groq, aiDefault, ollama.
        do {
            let wordChunk = (1...1_700).map { "word\($0)" }.joined(separator: " ") + ". "
            let twoChunkInput = wordChunk + (1...100).map { "tail\($0)" }.joined(separator: " ")
            let groqBodies = Mutex<[String]>([])
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.groqPolishOverride = GroqPolishService(transport: { req in
                let body = String(bytes: req.httpBody ?? Data(), encoding: .utf8) ?? ""
                groqBodies.withLock { $0.append(body) }
                let count = groqBodies.withLock { $0.count }
                if count == 1 {
                    Task { @MainActor in fixture.settings.dictationShareVocabulary = false }
                }
                let decoded = try JSONDecoder().decode(TestChatReq.self, from: req.httpBody ?? Data())
                let userMsg = decoded.messages.last?.content ?? ""
                let bodyAfterHeader = userMsg.split(separator: "\n", maxSplits: 1).last.map(String.init) ?? userMsg
                let transcript = bodyAfterHeader.components(separatedBy: "\n[Vocabulary:").first ?? bodyAfterHeader
                let reply = try JSONSerialization.data(withJSONObject: [
                    "choices": [["message": ["content": transcript]]]
                ])
                return try okResp(req, reply)
            })
            fixture.isolatedDictionaryStore.addWord(canonical: "ChunkTerm")
            fixture.settings.dictationS1Enabled = true
            fixture.settings.dictationPolishProvider = .groq
            fixture.settings.groqAPIKey = "groq-test-key"
            fixture.settings.dictationShareVocabulary = true
            fixture.settings.dictationMode = .toggle
            fixture.settings.dictationDestination = .copy
            Paster.copies.removeAll()

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.coordinator.pressed()
            try await wait { fixture.models.pending != nil }
            fixture.models.finish(twoChunkInput)
            try await wait { !Paster.copies.isEmpty }
            let calls = groqBodies.withLock { $0 }
            expect(calls.count == 2 && calls[0].contains("ChunkTerm") && !calls[1].contains("ChunkTerm"),
                   "Chunked Groq polish drops vocabulary on chunk 2 after mid-run revocation")

            // Direct cascade check on aiDefault and ollama revocation between chunks.
            let aiDefaultPrompts = Mutex<[String]>([])
            let aiSharing = Mutex(true)
            let outAI = await TranscriptAIService.polishLongTranscript(
                twoChunkInput,
                provider: .aiDefault,
                s1Settings: .default,
                vocabularyTerms: ["CascadeTerm"],
                groqAPIKey: "",
                groqModel: "openai/gpt-oss-120b",
                polisher: DictationS1Polisher(),
                groq: GroqPolishService(),
                aiCleanup: { _, user in
                    aiDefaultPrompts.withLock { $0.append(user) }
                    if aiDefaultPrompts.withLock({ $0.count }) == 1 {
                        aiSharing.withLock { $0 = false }
                    }
                    if let start = user.range(of: "<transcript>\n"), let end = user.range(of: "\n</transcript>") {
                        return String(user[start.upperBound..<end.lowerBound])
                    }
                    return user
                },
                canShareVocabulary: { aiSharing.withLock { $0 } }
            )
            _ = outAI
            let aiSent = aiDefaultPrompts.withLock { $0 }
            expect(aiSent.count == 2 && aiSent[0].contains("CascadeTerm") && !aiSent[1].contains("CascadeTerm"),
                   "aiDefault chunked polish stops sending vocabulary on subsequent chunks after revocation")

            let ollamaPrompts = Mutex<[String]>([])
            let ollamaSharing = Mutex(true)
            _ = await TranscriptAIService.polishLongTranscript(
                twoChunkInput,
                provider: .ollama,
                s1Settings: .default,
                vocabularyTerms: ["OllamaTerm"],
                groqAPIKey: "",
                groqModel: "openai/gpt-oss-120b",
                ollamaModel: "llama3.2",
                polisher: DictationS1Polisher(),
                groq: GroqPolishService(),
                canShareVocabulary: { ollamaSharing.withLock { $0 } },
                ollamaTransport: { req in
                    let body = String(bytes: req.httpBody ?? Data(), encoding: .utf8) ?? ""
                    ollamaPrompts.withLock { $0.append(body) }
                    if ollamaPrompts.withLock({ $0.count }) == 1 {
                        ollamaSharing.withLock { $0 = false }
                    }
                    let decoded = try JSONDecoder().decode(TestChatReq.self, from: req.httpBody ?? Data())
                    let userMsg = decoded.messages.last?.content ?? ""
                    let afterTranscript = userMsg.components(separatedBy: "Transcript:\n").last ?? userMsg
                    let transcript = afterTranscript
                        .components(separatedBy: "\n\nPreferred vocabulary spelling").first ?? afterTranscript
                    let reply = try JSONSerialization.data(withJSONObject: [
                        "choices": [["message": ["content": transcript]]]
                    ])
                    return try okResp(req, reply)
                }
            )
            let ollamaSent = ollamaPrompts.withLock { $0 }
            expect(ollamaSent.count == 2 && ollamaSent[0].contains("OllamaTerm") && !ollamaSent[1].contains("OllamaTerm"),
                   "Ollama chunked polish stops sending vocabulary on subsequent chunks after revocation")
        }

        // 5. File transcription excludes repo terms, rechecks consent; history stays local.
        do {
            let groqAudioCalls = Mutex<[Data]>([])
            let groqPolishCalls = Mutex<[String]>([])
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.groqAudioOverride = GroqAudioService(transport: { req in
                groqAudioCalls.withLock { $0.append(req.httpBody ?? Data()) }
                return try okResp(req, Data("{\"text\":\"file spoken text\"}".utf8))
            })
            fixture.groqPolishOverride = GroqPolishService(transport: { req in
                groqPolishCalls.withLock { $0.append(String(bytes: req.httpBody ?? Data(), encoding: .utf8) ?? "") }
                let reply = try JSONSerialization.data(withJSONObject: [
                    "choices": [["message": ["content": "File spoken text."]]]
                ])
                return try okResp(req, reply)
            })
            fixture.isolatedDictionaryStore.addWord(canonical: "DictOnlyTerm")
            fixture.isolatedWordRepository.ingestDistilledBatch(.init(
                items: [("RepoOnlySecret", .markdown, nil, Date(), true)],
                focusedKeys: ["repoonlysecret"], scannedAt: Date()
            ))
            fixture.settings.dictationTranscriptionProvider = .cloud
            fixture.settings.dictationCloudSpeechProvider = .groq
            fixture.settings.dictationS1Enabled = true
            fixture.settings.dictationPolishProvider = .groq
            fixture.settings.groqAPIKey = "groq-test-key"
            fixture.settings.dictationShareVocabulary = true

            try? FileManager.default.createDirectory(at: fixture.isolatedDir, withIntermediateDirectories: true)
            let wavURL = fixture.isolatedDir.appendingPathComponent("sample.wav")
            let sine = (0..<3_200).map { Float(sin(Double($0) * 0.1)) * 0.25 }
            DictationHistoryStore.writeWAV(samples: sine, to: wavURL)
            await fixture.coordinator.executeFileTranscription(from: wavURL)

            let sttBody = groqAudioCalls.withLock { $0.first ?? Data() }
            let polishBody = groqPolishCalls.withLock { $0.first ?? "" }
            expect(sttBody.range(of: Data("DictOnlyTerm".utf8)) != nil
                   && sttBody.range(of: Data("RepoOnlySecret".utf8)) == nil,
                   "File transcription permits dictionary terms when shared and excludes repo terms")
            expect(polishBody.contains("DictOnlyTerm") && !polishBody.contains("RepoOnlySecret"),
                   "File polish permits dictionary terms when shared and excludes repo terms")

            // History retranscribe remains strictly local even when cloud & sharing are enabled.
            let beforeAudio = groqAudioCalls.withLock { $0.count }
            let beforePolish = groqPolishCalls.withLock { $0.count }
            if let item = fixture.coordinator.historyStore.items.first {
                let done = Task { @MainActor in
                    try await wait { fixture.models.pending != nil }
                    fixture.models.finish("local retranscribe")
                }
                fixture.coordinator.retranscribeHistoryItem(item, using: .redux)
                try await done.value
                try await Task.sleep(for: .milliseconds(30))
            }
            expect(groqAudioCalls.withLock { $0.count } == beforeAudio
                   && groqPolishCalls.withLock { $0.count } == beforePolish,
                   "History re-transcription makes zero outbound requests")
        }
    }

    private static func testCancelRescueDecouplingAndFileTranscriptionCancellation() async throws {
        let okResp: @Sendable (URLRequest, Data) throws -> (Data, URLResponse) = { req, data in
            let url = try XCTUnwrapLike(req.url)
            let resp = try XCTUnwrapLike(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil
            ))
            return (data, resp)
        }

        // 1. Rescue ASR runs after .idle is released; starting a new session cancels it safely.
        do {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.settings.dictationMode = .pushToTalk
            fixture.settings.dictationRetainCancelled = false
            fixture.hotKeys.dictationBinding = .init(shortcut: nil, holdKey: 63)

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.simulatedSamples = [Float](repeating: 0.04, count: 48_000)
            fixture.coordinator.cancel()
            try await wait { fixture.models.pending != nil }

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            expect(true, "Cancel rescue releases .idle before slow rescue ASR finishes")

            fixture.models.finish("stale rescue text")
            try await wait { fixture.models.finished }
            try await wait {
                fixture.coordinator.historyStore.items.contains {
                    $0.text == "[Interrupted Dictation — Audio Saved]"
                }
            }
            expect(
                fixture.coordinator.lastDictation == nil,
                "Cancelled rescue does not clobber lastDictation"
            )
            expect(
                !fixture.messages.contains { $0.contains("Interrupted dictation saved") },
                "Cancelled rescue does not show a stale recovery message"
            )
            await fixture.coordinator.historyStore.flushPendingWrites()
        }

        // 2. Disabling dictation during a long hold skips rescue ASR and saves raw audio.
        do {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.settings.dictationMode = .pushToTalk
            fixture.settings.dictationRetainCancelled = false
            fixture.hotKeys.dictationBinding = .init(shortcut: nil, holdKey: 63)

            fixture.coordinator.pressed()
            try await wait { fixture.capture.isRecording }
            fixture.capture.simulatedSamples = [Float](repeating: 0.04, count: 48_000)
            fixture.coordinator.setEnabled(false)
            try await wait {
                fixture.coordinator.historyStore.items.contains {
                    $0.text == "[Interrupted Dictation — Audio Saved]"
                }
            }
            expect(
                fixture.models.pending == nil && fixture.coordinator.lastDictation == nil,
                "Disabling dictation skips rescue ASR and persists raw audio"
            )
            await fixture.coordinator.historyStore.flushPendingWrites()
        }

        // 3. Overlapping transcribeFile calls cancel the earlier run so it cannot write stale state.
        do {
            let callCount = Mutex(0)
            let firstGate = Mutex<CheckedContinuation<Void, Never>?>(nil)
            let firstEntered = Mutex(false)
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.groqAudioOverride = GroqAudioService(transport: { req in
                let index = callCount.withLock { n -> Int in
                    n += 1
                    return n
                }
                if index == 1 {
                    await withCheckedContinuation { cont in
                        firstGate.withLock { $0 = cont }
                        firstEntered.withLock { $0 = true }
                    }
                    return try okResp(req, Data("{\"text\":\"stale first text\"}".utf8))
                }
                return try okResp(req, Data("{\"text\":\"second file text\"}".utf8))
            })
            fixture.settings.dictationTranscriptionProvider = .cloud
            fixture.settings.dictationCloudSpeechProvider = .groq
            fixture.settings.groqAPIKey = "groq-test-key"
            fixture.settings.dictationS1Enabled = false

            try? FileManager.default.createDirectory(at: fixture.isolatedDir, withIntermediateDirectories: true)
            let firstURL = fixture.isolatedDir.appendingPathComponent("first.wav")
            let secondURL = fixture.isolatedDir.appendingPathComponent("second.wav")
            let sine = (0..<3_200).map { Float(sin(Double($0) * 0.1)) * 0.25 }
            DictationHistoryStore.writeWAV(samples: sine, to: firstURL)
            DictationHistoryStore.writeWAV(samples: sine, to: secondURL)

            let copiesBefore = Paster.copies.count
            fixture.coordinator.transcribeFile(url: firstURL)
            try await wait { firstEntered.withLock { $0 } }

            fixture.coordinator.transcribeFile(url: secondURL)
            try await wait { fixture.coordinator.lastDictation == "Second file text" }
            let copiesAfterSecond = Paster.copies.count
            let messagesAfterSecond = fixture.messages.count

            let gate = firstGate.withLock { cont -> CheckedContinuation<Void, Never>? in
                let saved = cont
                cont = nil
                return saved
            }
            gate?.resume()
            try await Task.sleep(for: .milliseconds(40))

            expect(
                fixture.coordinator.lastDictation == "Second file text",
                "Superseded file transcription does not overwrite lastDictation"
            )
            expect(
                Paster.copies.count == copiesAfterSecond
                    && Paster.copies.count == copiesBefore + 1,
                "Superseded file transcription does not write to clipboard"
            )
            expect(
                fixture.messages.count == messagesAfterSecond,
                "Superseded file transcription does not post a stale message"
            )
        }

        // 4. Disabling dictation cancels an in-flight executeFileTranscription (text and error paths).
        for shouldFail in [false, true] {
            let gate = Mutex<CheckedContinuation<Void, Never>?>(nil)
            let entered = Mutex(false)
            let fixture = Fixture()
            defer { fixture.cleanup() }
            fixture.groqAudioOverride = GroqAudioService(transport: { req in
                await withCheckedContinuation { cont in
                    gate.withLock { $0 = cont }
                    entered.withLock { $0 = true }
                }
                if shouldFail {
                    throw URLError(.cannotConnectToHost)
                }
                return try okResp(req, Data("{\"text\":\"teardown text\"}".utf8))
            })
            fixture.settings.dictationTranscriptionProvider = .cloud
            fixture.settings.dictationCloudSpeechProvider = .groq
            fixture.settings.groqAPIKey = "groq-test-key"
            fixture.settings.dictationS1Enabled = false

            try? FileManager.default.createDirectory(at: fixture.isolatedDir, withIntermediateDirectories: true)
            let url = fixture.isolatedDir.appendingPathComponent("teardown.wav")
            let sine = (0..<3_200).map { Float(sin(Double($0) * 0.1)) * 0.25 }
            DictationHistoryStore.writeWAV(samples: sine, to: url)

            let copiesBefore = Paster.copies.count
            let task = Task { @MainActor in
                await fixture.coordinator.executeFileTranscription(from: url)
            }
            try await wait { entered.withLock { $0 } }
            let messagesBeforeDisable = fixture.messages.count
            fixture.coordinator.setEnabled(false)

            let cont = gate.withLock { saved -> CheckedContinuation<Void, Never>? in
                let out = saved
                saved = nil
                return out
            }
            cont?.resume()
            await task.value

            expect(
                fixture.coordinator.lastDictation == nil
                    && Paster.copies.count == copiesBefore
                    && fixture.messages.count == messagesBeforeDisable,
                shouldFail
                    ? "Cancelled file transcription suppresses stale error messages"
                    : "Cancelled file transcription suppresses stale completion writes"
            )
        }
    }

    private static func testPostPasteReadAndAddSelectedWordHardening() async throws {
        // 1. supportsPostPasteRead allows editors/chat apps and excludes terminals, tmux, screen sharing, sensitive apps.
        for allowed in [
            "com.microsoft.VSCode",
            "md.obsidian",
            "com.tinyspeck.slackmacgap",
            "com.apple.dt.Xcode",
            "com.apple.Notes",
            nil
        ] {
            expect(
                DictationInsertionContext.supportsPostPasteRead(allowed),
                "supportsPostPasteRead allows \(allowed ?? "nil")"
            )
        }
        for blocked in [
            "com.googlecode.iterm2",
            "com.apple.Terminal",
            "com.mitchellh.ghostty",
            "dev.warp.Warp-Stable",
            "org.alacritty",
            "co.zeit.hyper",
            "net.kovidgoyal.kitty",
            "com.github.wez.wezterm",
            "org.tmux.session",
            "com.apple.ScreenSharing",
            "com.1password.1password",
            "com.apple.Passwords",
            "com.bitwarden.desktop"
        ] {
            expect(
                !DictationInsertionContext.supportsPostPasteRead(blocked),
                "supportsPostPasteRead rejects \(blocked)"
            )
        }

        // 2. validateSelectedWord rejects empty, multiline, overlong, and secret values.
        expect(
            DictationCoordinator.validateSelectedWord(nil) == .failure(.empty)
                && DictationCoordinator.validateSelectedWord("") == .failure(.empty)
                && DictationCoordinator.validateSelectedWord("   \n\t  ") == .failure(.empty),
            "validateSelectedWord rejects nil and whitespace-only input"
        )
        expect(
            DictationCoordinator.validateSelectedWord("hello\nworld") == .failure(.multiline)
                && DictationCoordinator.validateSelectedWord("hello\rworld") == .failure(.multiline)
                && DictationCoordinator.validateSelectedWord("hello\r\nworld") == .failure(.multiline),
            "validateSelectedWord rejects multiline selections"
        )
        expect(
            DictationCoordinator.validateSelectedWord("  hello\n") == .success("hello"),
            "validateSelectedWord trims trailing newline on single-word selection"
        )
        expect(
            DictationCoordinator.validateSelectedWord(String(repeating: "a", count: 81)) == .failure(.tooLong)
                && DictationCoordinator.validateSelectedWord(String(repeating: "a", count: 80))
                    == .success(String(repeating: "a", count: 80)),
            "validateSelectedWord enforces 80-character limit"
        )
        expect(
            DictationCoordinator.validateSelectedWord("one two three four five six")
                == .success("one two three four five six")
                && DictationCoordinator.validateSelectedWord("one two three four five six seven")
                    == .failure(.tooLong),
            "validateSelectedWord enforces 6-word limit"
        )
        expect(
            DictationCoordinator.validateSelectedWord("sk-1234567890abcdef") == .failure(.secretValue)
                && DictationCoordinator.validateSelectedWord("key ghp_1234567890abcdef") == .failure(.secretValue)
                && DictationCoordinator.validateSelectedWord("550e8400-e29b-41d4-a716-446655440000")
                    == .failure(.secretValue),
            "validateSelectedWord rejects secret tokens and UUIDs"
        )
        expect(
            DictationCoordinator.validateSelectedWord("Antigravity") == .success("Antigravity")
                && DictationCoordinator.validateSelectedWord("Swift Concurrency") == .success("Swift Concurrency"),
            "validateSelectedWord accepts valid words and short phrases"
        )

        // 3. Coordinator addSelectedWordToDictionary guards:
        // disabled, secure input, sensitive app, AX-first, fallback, re-entrancy.
        let blockedMessage = String(localized: "Cannot add text from a protected field or app")
        do {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let peekCount = Mutex(0)
            final class PeekBox: @unchecked Sendable {
                var handler: @MainActor (NSRunningApplication?) async -> String? = { _ in "ShouldNotRead" }
            }
            let peekBox = PeekBox()
            fixture.peekSelectionOverride = { app in
                peekCount.withLock { $0 += 1 }
                return await peekBox.handler(app)
            }

            // Disabled dictation exits without touching clipboard or showing a message.
            fixture.settings.dictationEnabled = false
            fixture.targetOverride = { .external(NSRunningApplication.current) }
            fixture.coordinator.addSelectedWordToDictionary()
            try await Task.sleep(for: .milliseconds(20))
            expect(
                fixture.messages.isEmpty && fixture.isolatedDictionaryStore.words.isEmpty
                    && peekCount.withLock { $0 } == 0,
                "addSelectedWordToDictionary exits early when dictation is disabled"
            )

            // Secure input blocks before AX or clipboard access.
            fixture.settings.dictationEnabled = true
            fixture.isSecureInput = true
            fixture.coordinator.addSelectedWordToDictionary()
            expect(
                fixture.messages.last == blockedMessage && peekCount.withLock { $0 } == 0
                    && fixture.isolatedDictionaryStore.words.isEmpty,
                "addSelectedWordToDictionary blocks during secure input without clipboard access"
            )

            // Sensitive app blocks before AX or clipboard access.
            fixture.isSecureInput = false
            let sensitiveApp = StubRunningApplication(
                bundleID: "com.1password.1password",
                name: "1Password"
            )
            fixture.targetOverride = { .external(sensitiveApp) }
            fixture.coordinator.addSelectedWordToDictionary()
            expect(
                fixture.messages.filter { $0 == blockedMessage }.count == 2
                    && peekCount.withLock { $0 } == 0
                    && fixture.isolatedDictionaryStore.words.isEmpty,
                "addSelectedWordToDictionary blocks sensitive apps without clipboard access"
            )

            // AX-first adds valid word from ownEditor without invoking clipboard fallback.
            let editor = ComposerTextView()
            editor.string = "Use SzcastTerm here"
            let termRange = (editor.string as NSString).range(of: "SzcastTerm")
            editor.setSelectedRange(termRange)
            fixture.targetOverride = { .ownEditor(editor) }
            fixture.coordinator.addSelectedWordToDictionary()
            expect(
                fixture.isolatedDictionaryStore.words.contains { $0.canonical == "SzcastTerm" }
                    && peekCount.withLock { $0 } == 0
                    && fixture.messages.last == String(localized: "Added \"SzcastTerm\" to Dictionary"),
                "addSelectedWordToDictionary uses AX selection without touching clipboard"
            )

            // AX-first rejects multiline selection without falling back to clipboard.
            editor.string = "first line\nsecond line"
            editor.setSelectedRange(NSRange(location: 0, length: editor.string.count))
            fixture.coordinator.addSelectedWordToDictionary()
            expect(
                fixture.messages.last == String(localized: "Select a single line to add to Dictionary")
                    && peekCount.withLock { $0 } == 0,
                "addSelectedWordToDictionary rejects multiline AX selection without clipboard fallback"
            )

            // Clipboard fallback adds valid word, blocks re-entrancy, and rejects secrets.
            let previousTrust = Permissions.accessibilityTrusted
            Permissions.accessibilityTrusted = false
            defer { Permissions.accessibilityTrusted = previousTrust }
            let pendingPeek = Mutex<CheckedContinuation<String?, Never>?>(nil)
            let peekEntered = Mutex(false)
            fixture.targetOverride = { .external(NSRunningApplication.current) }
            peekBox.handler = { _ in
                await withCheckedContinuation { cont in
                    pendingPeek.withLock { $0 = cont }
                    peekEntered.withLock { $0 = true }
                }
            }
            fixture.coordinator.addSelectedWordToDictionary()
            try await wait { peekEntered.withLock { $0 } }
            fixture.coordinator.addSelectedWordToDictionary()
            expect(
                peekCount.withLock { $0 } == 1,
                "addSelectedWordToDictionary ignores re-entrant calls while peek is in flight"
            )
            pendingPeek.withLock { let c = $0; $0 = nil; return c }?.resume(returning: "FallbackTerm")
            try await wait {
                fixture.isolatedDictionaryStore.words.contains { $0.canonical == "FallbackTerm" }
            }
            expect(
                fixture.messages.last == String(localized: "Added \"FallbackTerm\" to Dictionary"),
                "addSelectedWordToDictionary adds word returned by clipboard fallback"
            )

            // Clipboard fallback rejects secrets and re-checks secure input after await.
            peekBox.handler = { _ in "sk-1234567890abcdef" }
            fixture.coordinator.addSelectedWordToDictionary()
            try await wait {
                fixture.messages.last == String(localized: "Selected text looks like a secret and was not added")
            }
            expect(
                !fixture.isolatedDictionaryStore.words.contains { $0.canonical.hasPrefix("sk-") },
                "addSelectedWordToDictionary rejects secret values from clipboard fallback"
            )

            let secureGate = Mutex<CheckedContinuation<String?, Never>?>(nil)
            let secureEntered = Mutex(false)
            peekBox.handler = { _ in
                await withCheckedContinuation { cont in
                    secureGate.withLock { $0 = cont }
                    secureEntered.withLock { $0 = true }
                }
            }
            fixture.coordinator.addSelectedWordToDictionary()
            try await wait { secureEntered.withLock { $0 } }
            fixture.isSecureInput = true
            secureGate.withLock { let c = $0; $0 = nil; return c }?.resume(returning: "PostSecureWord")
            try await wait { fixture.messages.last == blockedMessage }
            expect(
                !fixture.isolatedDictionaryStore.words.contains { $0.canonical == "PostSecureWord" },
                "addSelectedWordToDictionary re-checks secure input after clipboard fallback"
            )
        }

        // 4. postPasteLearningTask honors 16,000-char limit, requires two matching polls to settle, and allows shortening edits.
        do {
            let fixture = Fixture()
            defer { fixture.cleanup() }
            let editor = ComposerTextView()
            let tooLongTask = fixture.coordinator.postPasteLearningTask(
                pastedText: "hello",
                baselineText: String(repeating: "x", count: 16_001),
                target: .ownEditor(editor),
                settings: fixture.settings,
                isSecureInput: { false }
            )
            expect(tooLongTask == nil, "postPasteLearningTask skips baselines over 16,000 chars")

            let okLengthTask = fixture.coordinator.postPasteLearningTask(
                pastedText: "hello",
                baselineText: String(repeating: "x", count: 12_000),
                target: .ownEditor(editor),
                settings: fixture.settings,
                isSecureInput: { false }
            )
            expect(okLengthTask != nil, "postPasteLearningTask accepts baselines up to 16,000 chars")
            okLengthTask?.cancel()

            // Settle guard ignores a single-poll mid-typing partial and commits once stable across two polls.
            fixture.isolatedDictionaryStore.selfLearningEnabled = true
            editor.string = "Prefix sentence here anti gravity"
            let settleTask = fixture.coordinator.postPasteLearningTask(
                pastedText: "anti gravity",
                baselineText: "Prefix sentence here",
                target: .ownEditor(editor),
                settings: fixture.settings,
                isSecureInput: { false },
                pollDelays: [.milliseconds(20), .milliseconds(30), .milliseconds(30), .milliseconds(30)]
            )
            editor.string = "Prefix sentence here Anti"
            try await Task.sleep(for: .milliseconds(35))
            editor.string = "Prefix sentence here Antigravity"
            await settleTask?.value
            expect(
                fixture.isolatedDictionaryStore.words.contains { $0.canonical == "Antigravity" }
                    && !fixture.isolatedDictionaryStore.words.contains { $0.canonical == "Anti" },
                "postPasteLearningTask waits for two matching polls and skips mid-typing partials"
            )

            // Shortening edit relaxes baseline shrink guard up to min(pastedClean.count, 32).
            let shrinkEditor = ComposerTextView()
            let shrinkBaseline = "Intro words placeholder"
            shrinkEditor.string = "Intro SzcastTool"
            let shrinkTask = fixture.coordinator.postPasteLearningTask(
                pastedText: "szcast tool",
                baselineText: shrinkBaseline,
                target: .ownEditor(shrinkEditor),
                settings: fixture.settings,
                isSecureInput: { false },
                pollDelays: [.milliseconds(20), .milliseconds(20)]
            )
            await shrinkTask?.value
            expect(
                fixture.isolatedDictionaryStore.words.contains { $0.canonical == "SzcastTool" },
                "postPasteLearningTask allows shortening edits beyond 4 chars within pasted length"
            )
        }
    }

    private final class StubRunningApplication: NSRunningApplication, @unchecked Sendable {
        private let stubBundleID: String?
        private let stubName: String?

        init(bundleID: String?, name: String?) {
            self.stubBundleID = bundleID
            self.stubName = name
            super.init()
        }

        override var bundleIdentifier: String? { stubBundleID }
        override var localizedName: String? { stubName }
        override var isActive: Bool { true }
        override var isTerminated: Bool { false }
    }

    nonisolated private static func XCTUnwrapLike<T>(_ value: T?) throws -> T {
        guard let value else { throw CocoaError(.coderInvalidValue) }
        return value
    }

    private struct TestChatReq: Decodable {
        struct Msg: Decodable { let role: String; let content: String }
        let messages: [Msg]
    }

    /// The live poll sleeps longer than `wait` allows.
    private static func waitLong(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CocoaError(.coderInvalidValue) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private static func wait(
        _ line: Int = #line,
        until condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                fputs("wait timed out at line \(line); copies=\(Paster.copies.suffix(3))\n", stderr)
                throw CocoaError(.coderInvalidValue)
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
        print("PASS  \(message)")
    }

    @MainActor
    private final class Fixture {
        let settings = AppSettings()
        let hotKeys = HotKeyManager()
        let models = DictationModelStore()
        let queue = DeliveryQueue()
        var isSecureInput = false
        var targetOverride: (@MainActor () -> InjectionTarget?)?
        var foregroundOverride: (@MainActor () -> NSRunningApplication?)?
        var nowOverride: (@MainActor () -> ContinuousClock.Instant)?
        var screenContextCapturer: (@Sendable (
            _ pid: pid_t, _ appName: String?, _ bundleID: String?, _ includeVisibleTree: Bool
        ) -> DictationScreenContext)?
        var screenContextOCREnricher: (@Sendable (
            _ base: DictationScreenContext, _ pid: pid_t?, _ allowOCR: Bool,
            _ hasScreenRecordingAccess: Bool, _ isSecureInputActive: Bool
        ) async -> DictationScreenContext)?
        var contextEnvironment: DictationCoordinator.ContextEnvironment?
        var groqAudioOverride: GroqAudioService?
        var deepgramAudioOverride: DeepgramAudioService?
        var groqPolishOverride: GroqPolishService?
        var deepgramStreamFactory: (@MainActor () -> DeepgramStreamingSession)?
        var ollamaTransportOverride: TranscriptAIService.HTTPTransport?
        var peekSelectionOverride: (@MainActor (NSRunningApplication?) async -> String?)?
        var messages: [String] = []
        private let isolatedSuiteName = "com.sauravsz.szcast.fieldtest.\(UUID().uuidString)"
        let isolatedDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-fieldtest-\(UUID().uuidString)")
        lazy var isolatedDefaults: UserDefaults = {
            guard let defaults = UserDefaults(suiteName: isolatedSuiteName) else { fatalError("Missing fixture suite") }
            return defaults
        }()
        lazy var isolatedDictionaryStore: DictationDictionaryStore = {
            try? FileManager.default.createDirectory(at: isolatedDir, withIntermediateDirectories: true)
            let store = DictationDictionaryStore(
                fileURL: isolatedDir.appendingPathComponent("words.json"),
                snippetsFileURL: isolatedDir.appendingPathComponent("snippets.json"),
                blockedWordsFileURL: isolatedDir.appendingPathComponent("blocked.json"),
                defaults: isolatedDefaults
            )
            store.enabledPacks = []
            return store
        }()
        lazy var isolatedWordRepository = DictationWordRepository(
            fileURL: isolatedDir.appendingPathComponent("word-repo.json")
        )
        lazy var isolatedHistoryStore: DictationHistoryStore = {
            try? FileManager.default.createDirectory(at: isolatedDir, withIntermediateDirectories: true)
            return DictationHistoryStore(
                fileURL: isolatedDir.appendingPathComponent("transcripts.sqlite3"),
                audioDirectory: isolatedDir.appendingPathComponent("AudioRecordings", isDirectory: true)
            )
        }()
        lazy var isolatedPatternStore: DictationPatternStore = {
            try? FileManager.default.createDirectory(at: isolatedDir, withIntermediateDirectories: true)
            return DictationPatternStore(
                fileURL: isolatedDir.appendingPathComponent("patterns.json")
            )
        }()
        lazy var isolatedVoiceProfileStore: DictationVoiceProfileStore = {
            try? FileManager.default.createDirectory(at: isolatedDir, withIntermediateDirectories: true)
            return DictationVoiceProfileStore(
                fileURL: isolatedDir.appendingPathComponent("voice-profile.json")
            )
        }()
        lazy var isolatedTransformStore: DictationTransformStore = {
            try? FileManager.default.createDirectory(at: isolatedDir, withIntermediateDirectories: true)
            return DictationTransformStore(
                fileURL: isolatedDir.appendingPathComponent("transforms.json")
            )
        }()
        lazy var coordinator = DictationCoordinator(
            settings: settings, hotKeys: hotKeys, models: models,
            injector: TextInjector(
                clipboardManager: ClipboardManager(), settings: settings, deliveryQueue: queue),
            audioDucker: DictationAudioDucker(),
            dictionaryStore: isolatedDictionaryStore,
            wordRepository: isolatedWordRepository,
            historyStore: isolatedHistoryStore,
            patternStore: isolatedPatternStore,
            voiceProfileStore: isolatedVoiceProfileStore,
            transformStore: isolatedTransformStore,
            environment: .init(
                target: { [weak self] in self?.targetOverride?() },
                foreground: { [weak self] in self?.foregroundOverride?() },
                feedback: { _ in },
                isSecureInput: { [weak self] in self?.isSecureInput ?? false },
                now: { [weak self] in self?.nowOverride?() ?? .now },
                screenContextCapturer: screenContextCapturer,
                screenContextOCREnricher: screenContextOCREnricher,
                contextEnvironment: contextEnvironment,
                groqAudio: groqAudioOverride,
                deepgramAudio: deepgramAudioOverride,
                groqPolish: groqPolishOverride,
                deepgramStreamFactory: deepgramStreamFactory,
                ollamaTransport: ollamaTransportOverride,
                peekSelection: peekSelectionOverride,
                allowsModelDiscovery: false),
            confirmEnable: { false },
            showMessage: { [weak self] message, _ in self?.messages.append(message) })

        func cleanup() {
            coordinator.prepareForTermination()
            isolatedPatternStore.prepareForTermination()
            isolatedWordRepository.prepareForTermination()
            isolatedVoiceProfileStore.prepareForTermination()
            UserDefaults().removePersistentDomain(forName: isolatedSuiteName)
            try? FileManager.default.removeItem(at: isolatedDir)
        }

        deinit {
            UserDefaults().removePersistentDomain(forName: isolatedSuiteName)
            try? FileManager.default.removeItem(at: isolatedDir)
        }

        var capture: DictationCapture { DictationCapture.latest! }
        var panel: DictationPanelController { DictationPanelController.latest! }

        func start(into editor: ComposerTextView) async throws {
            coordinator.toggle(into: editor)
            try await wait { capture.isRecording }
            expect(coordinator.field?.editor == ObjectIdentifier(editor), "The session belongs to its editor")
        }
    }

    @MainActor
    @Observable
    fileprivate final class Draft {
        let id = UUID()
        var text: String
        init(_ text: String) { self.text = text }
    }

    @MainActor
    @Observable
    fileprivate final class SurfaceState {
        var chat = Draft("First draft")
    }

    private struct Root: View {
        let state: SurfaceState
        let dictation: DictationCoordinator

        var body: some View { Composer(chat: state.chat, dictation: dictation) }
    }

    private struct Composer: View {
        let chat: Draft
        let dictation: DictationCoordinator
        @State private var handle = ComposerTextViewHandle()
        @State private var targeted = false

        var body: some View {
            @Bindable var chat = chat
            ChatComposerTextView(
                text: $chat.text, focusKey: chat.id, maximumTextHeight: 180, handle: handle,
                isFileDragTargeted: $targeted, onDropFiles: { _ in },
                onInvalidate: { dictation.cancel(in: $0) }, onSubmit: {})
        }
    }

    @MainActor
    private final class Surface {
        private var window: NSWindow?

        init(state: SurfaceState, dictation: DictationCoordinator) {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 500, height: 200),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Root(state: state, dictation: dictation))
            window.contentView?.layoutSubtreeIfNeeded()
            self.window = window
        }

        var editor: ComposerTextView? { window?.contentView.flatMap(Self.findEditor) }

        func close() {
            window?.close()
            window = nil
        }

        private static func findEditor(_ view: NSView) -> ComposerTextView? {
            if let editor = view as? ComposerTextView { return editor }
            return view.subviews.lazy.compactMap(findEditor).first
        }
    }
}

// The real downloader schedules model cleanup at initialization, even with S1 disabled.
@MainActor
final class DictationS1Downloader {
    func cancelDownload() {}
    nonisolated static func installAtomically(
        from _: URL, to _: URL, expectedSHA256 _: String? = nil
    ) throws {}
}

@MainActor
final class AppSettings {
    var snippetsEnabled = false
    var dictationEnabled = true
    var dictationMode = DictationMode.toggle
    var dictationModel = DictationModel.redux
    var dictationMicrophone: String?
    var dictationLanguage: String?
    var dictationDestination = DictationDestination.copy
    var dictationAdaptsCapitalization = true
    var dictationPlaysSounds = true
    var dictationOtherAudioMode = DictationOtherAudioMode.lower
    var dictationConvertSpokenEmoji = true
    var dictationSpokenPunctuation = true
    var dictationRemoveFillerWords = false
    var dictationAutoCopyToClipboard = false
    var dictationS1Enabled = false
    var dictationAlwaysPolish = false
    var dictationDeterministicBacktracks = true
    var dictationS1Tone = S1Tone.casual
    var dictationS1Structure = S1Structure.prose
    var dictationS1Context = S1Context.general
    var dictationS1IdleRelease = DictationIdleRelease.tenMinutes
    var dictationLivePreviewEnabled = false
    var dictationTranscriptionProvider = DictationTranscriptionProvider.local
    var dictationCloudSpeechProvider = DictationCloudSpeechProvider.groq
    var dictationPolishProvider = DictationPolishProvider.localS1
    var dictationLocalTextModel = DictationTextModel.s1Mini
    var dictationGroqTranscriptionModel = "whisper-large-v3-turbo"
    var dictationDeepgramModel = "nova-3"
    var dictationGroqPolishModel = "openai/gpt-oss-120b"
    var dictationOllamaPolishModel = ""
    var dictationDoubleTapToLock = true
    var dictationCommandModeEnabled = true
    var dictationAutoAppRouting = true
    var dictationWhisperMode = false
    var dictationAutoLearnDictionary = true
    var dictationInstantInsertion = false
    var dictationShareVocabulary = false
    var dictationScreenContextEnabled = false
    var dictationScreenOCREnabled = false
    var dictationMacWordRepoEnabled = true
    var dictationVoiceSubmit = true
    var dictationCodeAndMarkdownSyntax = true
    var dictationVoiceCommandsEnabled = true
    var dictationPillPosition = DictationPillPosition.bottomCenter
    var dictationCompactPill = false
    var dictationAudioRetentionDays = 14
    var dictationAutoApplyTransform = false
    var dictationActiveTransformID: String?
    var dictationRetainCancelled = false
    var dictationSpeakerCount = 0
    var dictationVADEnabled = true
    var dictationWarmPreRoll = false
    var dictationVoiceProcessing = false
    var dictationPauseMedia = false
    var remoteDesktopPasteMode = RemoteDesktopPasteMode.off
    var dictationMeetingCapturesSystemAudio = true
    var dictationMeetingStartMuted = false
    var dictationAutoStopSilenceSeconds: Double = 0
    var calendarSuggestsMeetingRecording = false
    var groqAPIKey = ""
    var deepgramAPIKey = ""
}

enum HotKeyAction { case dictation, dictationSecondary, dictationAddWord, dictationPasteLast, dictationCopyLast }

@MainActor
final class HotKeyManager {
    struct Binding {
        var shortcut: Int?
        var holdKey: Int?
    }
    var dictationBinding: Binding?
    var accessibilityStuck = false
    func binding(for action: HotKeyAction) -> Binding? { action == .dictation ? dictationBinding : nil }
    func conflictOwner(of binding: Binding, excluding action: HotKeyAction) -> String? { nil }
}

@MainActor
final class DictationCapture {
    static weak var latest: DictationCapture?
    var onLevels: (([Float]) -> Void)?
    var onSamples: (@Sendable ([Float]) -> Void)?
    var onPauseBoundary: (@Sendable (_ candidateEndSample: Int) -> Void)?
    var onLimit: (() -> Void)?
    var onSilenceWarning: ((Bool) -> Void)?
    var onClippingWarning: ((Bool) -> Void)?
    var onClamshellWarning: ((Bool) -> Void)?
    var onAutoStopSilence: (() -> Void)?
    var isRecording = false
    var isMuted = false
    var isBluetooth = false
    var stopCount = 0
    var lastAutoStopSilenceSeconds: TimeInterval = 0
    var simulatedSamples: [Float]?
    private var shouldHoldNextStop = false
    private(set) var isAwaitingStop = false
    private var stopGate: CheckedContinuation<Void, Never>?

    func holdNextStop() { shouldHoldNextStop = true }
    func releaseHeldStop() {
        let gate = stopGate
        stopGate = nil
        isAwaitingStop = false
        gate?.resume()
    }

    init() { Self.latest = self }
    nonisolated static func warmDeviceDiscovery() {}
    func setMuted(_ muted: Bool) { isMuted = muted }
    func configureWarmPreRoll(enabled: Bool, microphoneID: String?, voiceProcessing: Bool = false) {}
    func start(
        microphoneID: String?,
        prioritizedMicrophoneIDs: [String] = [],
        whisperMode: Bool = false,
        allowLongCapture: Bool = false,
        startMuted: Bool = false,
        autoStopSilenceSeconds: TimeInterval = 0,
        voiceProcessing: Bool = false
    ) async throws {
        lastAutoStopSilenceSeconds = autoStopSilenceSeconds
        isMuted = startMuted
        isRecording = true
    }
    var snapshotSamples: [Float] = []
    func snapshot() -> [Float] { snapshotSamples }
    func slice(from startSample: Int, upTo candidateEndSample: Int) -> (endSample: Int, samples: [Float])? {
        let lower = max(0, startSample)
        let upper = min(snapshotSamples.count, candidateEndSample)
        guard upper > lower else { return nil }
        return (upper, Array(snapshotSamples[lower..<upper]))
    }
    func stop() async -> [Float] {
        if shouldHoldNextStop {
            shouldHoldNextStop = false
            isAwaitingStop = true
            await withCheckedContinuation { continuation in
                stopGate = continuation
            }
        }
        isRecording = false
        stopCount += 1
        let out = simulatedSamples ?? [Float](repeating: 0, count: 1_600)
        simulatedSamples = nil
        return out
    }
}

@MainActor
final class DictationModelStore {
    var pending: CheckedContinuation<String, any Error>?
    var finished = false
    var transcribing = false

    func isInstalled(_ model: DictationModel) -> Bool { true }
    func download(_ model: DictationModel) async throws {}
    func delete(_ model: DictationModel) async throws {}
    func prewarm(_ model: DictationModel) {}
    func ensurePrewarmed(_ model: DictationModel) {}
    func ensureSupportModelInstalled(_ supportModel: DictationSupportModel) {}
    func release() async {}
    func stop() async {}
    func prepareForTermination() {}

    func transcribe(_ samples: [Float], model: DictationModel, language: String?) async throws -> String {
        transcribing = true
        defer {
            transcribing = false
            finished = true
        }
        return try await withCheckedThrowingContinuation { pending = $0 }
    }

    func transcribeTimed(
        _ samples: [Float],
        model: DictationModel,
        language: String? = nil,
        useVAD: Bool = true,
        diarizeSpeakers: Int? = nil
    ) async throws -> TimedTranscript {
        let text = try await transcribe(samples, model: model, language: language)
        return TimedTranscript(text: text)
    }

    func finish(_ text: String) {
        let continuation = pending
        pending = nil
        continuation?.resume(returning: text)
    }

    func fail(_ error: any Error) {
        let continuation = pending
        pending = nil
        continuation?.resume(throwing: error)
    }
}

@MainActor
final class DictationPanelController {
    enum Phase { case idle, listening, transcribing, completed, fallback }
    @MainActor
    final class State {
        var phase = Phase.listening
        var levels: [Float] = []
        var previewText: String = ""
        var isLockedHandsFree: Bool = false
        var isWhisperMode: Bool = false
        var isMicSilent: Bool = false
        var isClamshellMuffled: Bool = false
        var isMuted: Bool = false
        var isRawMode: Bool = false
        var isSpeechActive: Bool = false
        var isCompact: Bool = false
        var activeLanguageCode: String?
        var commandModeText: String?
        var fallbackText: String?
        var fallbackSubtitle: String?
        var isFallbackRedacted: Bool = false
        var onToggleMute: (() -> Void)?
        var onAccept: (() -> Void)?
        var onCancel: (() -> Void)?
        var onSelectLanguage: ((String?) -> Void)?
        var onCopyFallback: (() -> Void)?
        var onRetryPasteFallback: (() -> Void)?
    }
    static weak var latest: DictationPanelController?
    let state = State()
    var onAccept: (() -> Void)?
    var onCancel: (() -> Void)?
    var onClose: (() -> Void)?
    var fallbackToken: UUID?
    var isVisible = false
    var resizeCallCount = 0
    init() { Self.latest = self }
    func resizeForCurrentState(animated: Bool = true, immediate: Bool = true) {
        _ = animated
        _ = immediate
        resizeCallCount += 1
    }
    func show(
        position: DictationPillPosition = .bottomCenter,
        compact: Bool = false,
        caretRect: CGRect? = nil,
        activeLanguage: String? = nil
    ) {
        fallbackToken = nil
        state.isCompact = compact
        state.activeLanguageCode = DictationLanguage.isoCode(for: activeLanguage)?.uppercased()
        state.fallbackText = nil
        state.fallbackSubtitle = nil
        state.isFallbackRedacted = false
        state.onCopyFallback = nil
        state.onRetryPasteFallback = nil
        isVisible = true
    }
    @discardableResult
    func showFallbackCard(
        text: String,
        subtitle: String,
        isSecureInput: Bool = false,
        onCopy: (() -> Void)? = nil,
        onRetryPaste: (() -> Void)? = nil
    ) -> UUID? {
        let token = UUID()
        fallbackToken = token
        state.fallbackText = text
        state.fallbackSubtitle = subtitle
        state.isFallbackRedacted = isSecureInput
        state.onCopyFallback = onCopy
        state.onRetryPasteFallback = onRetryPaste
        state.phase = .fallback
        isVisible = true
        return token
    }
    func close() {
        onClose?()
        isVisible = false
        fallbackToken = nil
        state.fallbackText = nil
        state.fallbackSubtitle = nil
        state.isFallbackRedacted = false
        state.onCancel = nil
        state.onCopyFallback = nil
        state.onRetryPasteFallback = nil
        if state.phase == .fallback { state.phase = .idle }
    }
    func showSuccessAndClose() { isVisible = false }
    func updatePreviewText(_ text: String) { state.previewText = text }
}

@MainActor
enum AudioEvents {
    static var log: [String] = []
}

@MainActor
final class DictationAudioDucker {
    func begin(mode: DictationOtherAudioMode = .lower) { AudioEvents.log.append("duck") }
    func end(mode: DictationOtherAudioMode = .lower) { AudioEvents.log.append("fade up") }
    func restoreImmediately() { AudioEvents.log.append("restore") }
}

@MainActor
final class DictationCueRunner {
    enum Cue { case start, stop }

    func play(_ cue: Cue) { AudioEvents.log.append(cue == .start ? "start cue" : "stop cue") }
}

@MainActor
final class ClipboardManager {
    static let internalType = NSPasteboard.PasteboardType("com.sauravsz.szcast.internal")
    func prepareForSzcastPasteboardMutation() {}
    func synchronizeAfterSzcastPasteboardMutation(changeCount: Int) {}
    func pauseCapture() {}
    func resumeCapture() {}
}

@MainActor
enum Permissions {
    static var accessibilityTrusted = false
    static var screenRecordingGranted = false
    @discardableResult
    static func ensureAccessibility() -> Bool { accessibilityTrusted }
    static func isAccessibilityTrusted() -> Bool { accessibilityTrusted }
    static func hasScreenRecordingAccess() -> Bool { screenRecordingGranted }
}

@MainActor
enum Paster {
    static let szcastEventTag: Int64 = 0x54494E59
    static var copies: [String] = []
    static var concealedCopies: [String] = []
    static var simulateNewerWrite = false
    static var nextPasteOutcome: DictationPasteOutcome?
    static var lastRestorePasteboard = false
    static var lastPressReturn = false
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
        copies.append(text)
        lastRestorePasteboard = restorePasteboard
        lastPressReturn = pressReturnAfter
        completion?()
    }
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
        if simulateNewerWrite {
            simulateNewerWrite = false
            copies.append("newer user copy")
            completion(.fallback(.suppressedByNewerWrite))
            return
        }
        if let outcome = nextPasteOutcome {
            nextPasteOutcome = nil
            copies.append(text)
            completion(outcome)
            return
        }
        copies.append(text)
        lastRestorePasteboard = restorePasteboard
        lastPressReturn = pressReturnAfter
        completion(.pasted)
    }
    @MainActor static func copyPlainText(_ text: String, plainTextOnly: Bool = false) { copies.append(text) }
    @MainActor static func copyConcealedText(_ text: String) {
        copies.append(text)
        concealedCopies.append(text)
    }
    @MainActor static func postCommandV(toPid pid: pid_t? = nil) {}
    @MainActor static func postCommandC(toPid pid: pid_t? = nil) {}
    @MainActor static func postCommandCharacter(_ character: Character, fallback: CGKeyCode, toPid pid: pid_t? = nil) {}
}

enum DialogTone { case neutral, success, danger }

final class ComposerTextView: NSTextView, InjectableTextView {
    var onInvalidate: ((ComposerTextView) -> Void)?
    var onSubmit: (() -> Void)?
    var onDropFiles: (([URL]) -> Void)?

    init() {
        super.init(frame: .zero)
        isEditable = true
        isSelectable = true
        isRichText = false
        string = ""
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

final class ComposerTextViewHandle {
    weak var textView: ComposerTextView?
}

struct ChatComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let focusKey: UUID
    let maximumTextHeight: CGFloat
    let handle: ComposerTextViewHandle
    @Binding var isFileDragTargeted: Bool
    let onDropFiles: ([URL]) -> Void
    let onInvalidate: (ComposerTextView) -> Void
    let onSubmit: () -> Void

    final class Coordinator: NSObject, NSTextViewDelegate {
        var focusedKey: UUID
        var onInvalidate: (ComposerTextView) -> Void
        var onSubmit: () -> Void

        init(
            focusedKey: UUID,
            onInvalidate: @escaping (ComposerTextView) -> Void,
            onSubmit: @escaping () -> Void
        ) {
            self.focusedKey = focusedKey
            self.onInvalidate = onInvalidate
            self.onSubmit = onSubmit
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(focusedKey: focusKey, onInvalidate: onInvalidate, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> ComposerTextView {
        let view = ComposerTextView()
        view.string = text
        view.delegate = context.coordinator
        view.onDropFiles = onDropFiles
        view.onInvalidate = onInvalidate
        view.onSubmit = onSubmit
        handle.textView = view
        return view
    }

    func updateNSView(_ view: ComposerTextView, context: Context) {
        if context.coordinator.focusedKey != focusKey {
            onInvalidate(view)
            context.coordinator.focusedKey = focusKey
        }
        context.coordinator.onInvalidate = onInvalidate
        context.coordinator.onSubmit = onSubmit
        if view.string != text { view.string = text }
        view.onDropFiles = onDropFiles
        view.onInvalidate = onInvalidate
        view.onSubmit = onSubmit
        handle.textView = view
    }

    static func dismantleNSView(_ view: ComposerTextView, coordinator: Coordinator) {
        coordinator.onInvalidate(view)
        view.isEditable = false
        view.delegate = nil
        view.onDropFiles = nil
        view.onInvalidate = nil
        view.onSubmit = nil
    }
}
