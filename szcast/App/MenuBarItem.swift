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
        Button("Open \(appName)") {
            AppCore.shared.paletteCoordinator.showPalette(mode: .launcher)
        }
        // Read through Observation, so switching the feature off takes the row with it.
        if AppCore.shared.settings.clipboardEnabled {
            Button("Clipboard History") {
                AppCore.shared.paletteCoordinator.showPalette(mode: .clipboard)
            }
        }
        if AppCore.shared.settings.statsEnabled {
            Button("System Stats") {
                AppCore.shared.paletteCoordinator.showPalette(mode: .systemStats)
            }
        }
        if AppCore.shared.settings.notetakerEnabled {
            let notetaker = AppCore.shared.meetingNotetaker
            Divider()
            if notetaker.isRecording {
                let clock = TranscriptTimeFormat.formatClock(notetaker.recordingElapsed)
                Button("Stop & Summarize Meeting (\(clock))") {
                    notetaker.stopRecording()
                }
                Button(notetaker.isMuted ? "Unmute Meeting Mic" : "Mute Meeting Mic") {
                    notetaker.toggleMute()
                }
                Button("Open Live Notes & Catch Me Up…") {
                    AppCore.shared.transcriptStudio.showWindow()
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
                Button("Record Meeting (Notetaker)…") {
                    notetaker.startRecording()
                }
                Button("Open Notetaker…") {
                    AppCore.shared.transcriptStudio.showWindow()
                }
            }
            Button("Import Meeting Transcript (Otter/Granola)…") {
                notetaker.promptImportTranscript()
            }
            Button("Transcribe URL / Podcast…") {
                AppCore.shared.transcriptStudio.showWindow(openURLSheet: true)
            }
        }
        if AppCore.shared.settings.dictationEnabled {
            Divider()
            Button("Dictation Insights…") {
                AppCore.shared.settingsCoordinator.showSettings(tab: .dictation)
            }
            Button("Transcribe Audio/Video File…") {
                AppCore.shared.dictationCoordinator.transcribeFile()
            }
            Button("Copy Last Dictation") {
                AppCore.shared.dictationCoordinator.copyLastDictation()
            }
            .disabled(AppCore.shared.dictationCoordinator.lastDictation?.isEmpty ?? true)
        }
        Divider()
        Button("Check for Updates…") { AppCore.shared.updateCoordinator.checkForUpdates() }
        Button("Support \(appName)…") { AppCore.shared.supportCoordinator.showSupport() }
        Button("Settings…") { AppCore.shared.settingsCoordinator.showSettings() }
            .keyboardShortcut(",")
        Divider()
        // No ⌘Q: the app menu binds it to Close Settings, and two contradictory ⌘Qs is a lie.
        Button("Quit \(appName)") { NSApp.terminate(nil) }
    }
}
