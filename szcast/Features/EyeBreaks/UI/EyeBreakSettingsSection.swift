import SwiftUI

struct EyeBreakSettingsSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(EyeBreakCoordinator.self) private var coordinator

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsCard {
            Toggle("Automatic eye breaks", isOn: $settings.eyeBreaksEnabled)
            if settings.eyeBreaksEnabled {
                DashboardDivider()
                HStack {
                    EyeBreakStatus(coordinator: coordinator)
                    Spacer()
                    EyeBreakPauseButton(coordinator: coordinator)
                }
                interval("Break interval", value: $settings.eyeBreakInterval, range: 1...120)
                interval("Break duration", value: $settings.eyeBreakDuration, range: 10...120, seconds: true)
                DashboardDivider()
                Toggle("Smart pause", isOn: $settings.eyeBreakSmartPause)
                    .help("Wait during detected calls, full-screen apps and common sharing apps.")
                Toggle("Strict mode", isOn: $settings.eyeBreakStrict)
                if settings.eyeBreakStrict {
                    Text("Only Emergency Exit can end a break early.")
                        .foregroundStyle(DashboardPalette.muted)
                }
                DashboardDivider()
                interval("Blink reminder", value: $settings.eyeBreakBlinkMinutes, range: 0...60)
                interval("Posture reminder", value: $settings.eyeBreakPostureMinutes, range: 0...60)
            }
            DashboardDivider()
            HStack {
                Text("Today").foregroundStyle(DashboardPalette.muted)
                Spacer()
                let today = coordinator.schedule.today
                Label {
                    Text(Duration.seconds(today.activeSeconds), format: .units(allowed: [.hours, .minutes]))
                } icon: { Image(systemName: "display") }
                .help("Active screen time")
                .accessibilityLabel("Active screen time")
                .accessibilityValue(Text(Duration.seconds(today.activeSeconds), format: .units(allowed: [.hours, .minutes])))
                Label(today.completed.formatted(), systemImage: "checkmark.circle")
                    .help("Completed breaks")
                    .accessibilityLabel("Completed breaks")
                    .accessibilityValue(Text(today.completed, format: .number))
                Label(today.skipped.formatted(), systemImage: "forward.end")
                    .help("Skipped breaks")
                    .accessibilityLabel("Skipped breaks")
                    .accessibilityValue(Text(today.skipped, format: .number))
                Spacer()
                Button("Take an Eye Break") { coordinator.takeBreak() }
            }
            .monospacedDigit()
        }
        .toggleStyle(.switch)
        .tint(DashboardPalette.switchTint)
    }

    private func interval(_ title: LocalizedStringResource, value: Binding<Int>, range: ClosedRange<Int>,
                          seconds: Bool = false) -> some View {
        Stepper(value: value, in: range) {
            HStack {
                Text(title)
                Spacer()
                Group {
                    if value.wrappedValue == 0 {
                        Text("Off")
                    } else if seconds {
                        Text(Duration.seconds(value.wrappedValue), format: .units(allowed: [.seconds]))
                    } else {
                        Text(Duration.seconds(value.wrappedValue * 60), format: .units(allowed: [.minutes]))
                    }
                }
                .foregroundStyle(DashboardPalette.muted)
                .monospacedDigit()
            }
        }
    }
}

struct EyeBreakMenu: View {
    let coordinator: EyeBreakCoordinator

    var body: some View {
        EyeBreakStatus(coordinator: coordinator)
        Button("Take an Eye Break") { coordinator.takeBreak() }
        EyeBreakPauseButton(coordinator: coordinator)
    }
}

private struct EyeBreakPauseButton: View {
    let coordinator: EyeBreakCoordinator

    var body: some View {
        if coordinator.schedule.paused {
            Button("Resume") { coordinator.togglePause() }
        } else {
            Button("Pause") { coordinator.togglePause() }
        }
    }
}

private struct EyeBreakStatus: View {
    let coordinator: EyeBreakCoordinator

    var body: some View {
        let schedule = coordinator.schedule
        if schedule.paused {
            Text("Eye breaks paused")
        } else if schedule.deferred {
            Text("Waiting for a good moment")
        } else {
            let time = FocusTimerFormatter.format(seconds: schedule.remaining)
            Text("Next eye break: \(time)").monospacedDigit()
        }
    }
}
