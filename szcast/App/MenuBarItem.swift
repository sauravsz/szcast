import SwiftUI

/// szcast's own menu-bar item. It carries no feature state, so no feature can hide or reshape it.
struct MenuBarLabel: View {
    let appName: String

    var body: some View {
        Image("MenuBarIcon")
            .accessibilityLabel(appName)
    }
}

struct MenuBarMenu: View {
    let appName: String

    var body: some View {
        let core = AppCore.shared
        let notetakerEnabled = core.settings.notetakerEnabled
        let dictationEnabled = core.settings.dictationEnabled

        Button("Open \(appName)") {
            core.paletteCoordinator.showPalette(mode: .launcher)
        }

        if notetakerEnabled || dictationEnabled {
            Divider()
        }
        if notetakerEnabled {
            let notetaker = core.meetingNotetaker
            if notetaker.isRecording {
                let clock = TranscriptTimeFormat.formatClock(notetaker.recordingElapsed)
                Button("Stop & Summarize Meeting (\(clock))") {
                    notetaker.stopRecording()
                }
                Button(notetaker.isMuted ? "Unmute Meeting Mic" : "Mute Meeting Mic") {
                    notetaker.toggleMute()
                }
                Button("Open Live Notes & Catch Me Up…") {
                    core.transcriptStudio.showWindow()
                }
                Button("Cancel Meeting Recording") {
                    notetaker.cancelRecording()
                }
            } else {
                if let call = notetaker.callDetector.activeCall {
                    Button("Record Detected \(call.appName)…") {
                        notetaker.startRecording(title: call.appName)
                    }
                }
                Button("Record Meeting…") {
                    notetaker.startRecording()
                }
                Button("Open Notetaker…") {
                    core.transcriptStudio.showWindow()
                }
            }
        }
        if dictationEnabled {
            Button("Open Dictation Insights…") {
                core.dictationCoordinator.revealInsightsSection()
                core.settingsCoordinator.showSettings(tab: .dictationAndAI)
            }
        }

        if dictationEnabled || notetakerEnabled {
            Divider()
        }
        if dictationEnabled {
            Button("Transcribe File…") {
                core.dictationCoordinator.transcribeFile()
            }
        }
        if notetakerEnabled {
            Button("Transcribe URL / Podcast…") {
                core.transcriptStudio.showWindow(openURLSheet: true)
            }
        }
        if dictationEnabled {
            Button("Copy Last Dictation") {
                core.dictationCoordinator.copyLastDictation()
            }
            .disabled(core.dictationCoordinator.lastDictation?.isEmpty ?? true)
        }

        Divider()
        if core.allowsHotKeyAction(.command(.keesz)) {
            Button("Browser Link Websites") {
                Task { @MainActor in await core.dialogs.manageBrowserSites() }
            }
        }
        if core.settings.eyeBreaksEnabled {
            Menu("Eye Breaks") {
                EyeBreakMenu(coordinator: core.eyeBreakCoordinator)
            }
        }
        if core.settings.contextualCompletionEnabled,
            let status = core.completionCoordinator.statusBanner
        {
            Text(status)
        }
        Button("Check for Updates…") { core.updateCoordinator.checkForUpdates() }
        Button("Settings…") { core.settingsCoordinator.showSettings() }
            .keyboardShortcut(",")
        Divider()
        // No ⌘Q: the app menu binds it to Close Settings, and two contradictory ⌘Qs is a lie.
        Button("Quit \(appName)") { NSApp.terminate(nil) }
    }
}
