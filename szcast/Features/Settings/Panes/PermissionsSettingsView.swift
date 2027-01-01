import AVFoundation
import Combine
import SwiftUI

struct PermissionsSectionContent: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var appControl = Permissions.appControlAccess()
    @State private var fullDiskAccess = Permissions.hasFullDiskAccess()
    @State private var calendarAccess = Permissions.calendarAccess()
    @State private var microphoneAccess = Permissions.microphoneAccess()
    @State private var isVisible = false
    @State private var isRefreshing = false
    private let refreshTimer = Timer.publish(every: 1, tolerance: 0.25, on: .main, in: .common).autoconnect()

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardAnchorHeader(anchor: .generalPermissions, trailingText: nil)

            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                let isAppControlGranted = appControl == .granted
                let isStuck = appControl != .notGranted && core.hotKeys.accessibilityStuck
                PermissionCard(
                    anchor: .generalPermissionsAccessibility,
                    title: "Accessibility",
                    displayTitle: PrivacySettings.current.appControl,
                    subtitle: isStuck
                        ? """
                        Shortcuts stopped responding even though Accessibility looks allowed. Tap Repair or toggle \
                        szcast off and on.
                        """
                        : (appControl == .limited
                            ? "Controls only selected apps."
                            : "Pasting & window management."),
                    statusText: isStuck ? String(localized: "Needs repair") : appControl.title.resolved(),
                    statusStyle: isStuck ? .amberSoft : (isAppControlGranted ? .greenSoft : .amberSoft),
                    isGranted: isAppControlGranted && !isStuck,
                    actionTitle: isStuck
                        ? "Repair Access…"
                        : (appControl == .notGranted ? "Grant Access…" : "Open…"),
                    helpText: "Opens Privacy & Security › \(Permissions.appControlName).",
                    action: {
                        if isStuck {
                            if !core.hotKeys.repairStuckHotKeyListener() {
                                Permissions.repairStuckAccessibility()
                            }
                        } else {
                            Permissions.openAccessibilitySettings()
                        }
                    }
                ) {
                    PermissionSettingsIcon(
                        path:
                            "/System/Library/ExtensionKit/Extensions/AccessibilitySettingsExtension.appex"
                    )
                }

                PermissionCard(
                    anchor: .generalPermissionsFullDiskAccess,
                    title: "Full Disk Access",
                    subtitle: fullDiskAccessSubtitle,
                    statusText: fullDiskAccessStatus.title,
                    statusStyle: fullDiskAccess ? .greenSoft : .amberSoft,
                    isGranted: fullDiskAccess,
                    actionTitle: fullDiskAccess ? "Open…" : "Open Privacy Settings…",
                    helpText: "Open Privacy & Security and select Full Disk Access.",
                    action: { Permissions.openFullDiskAccessSettings() }
                ) {
                    Image(systemName: "internaldrive.fill")
                        .dashboardFont(size: 16, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                        .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
                        .accessibilityHidden(true)
                }

                PermissionCard(
                    anchor: .generalPermissionsCalendars,
                    title: "Calendars",
                    statusText: calendarStatus.title,
                    statusStyle: calendarAccess == .granted ? .greenSoft : (calendarNeedsPrompt ? .neutral : .amberSoft),
                    isGranted: calendarAccess == .granted,
                    actionTitle: calendarNeedsPrompt ? "Grant Access…" : "Open…",
                    helpText: calendarNeedsPrompt
                        ? "Turns the calendar on, then asks macOS for access."
                        : "Opens Privacy & Security › Calendars.",
                    action: {
                        // Settings lists no app TCC was never asked about, so asking is the way in.
                        if calendarNeedsPrompt {
                            core.calendarCoordinator.setCalendarEnabled(true)
                        } else {
                            Permissions.openCalendarSettings()
                        }
                    }
                ) {
                    PermissionSettingsIcon(path: "/System/Applications/Calendar.app")
                }

                PermissionCard(
                    anchor: .generalPermissionsMicrophone,
                    title: "Microphone",
                    statusText: microphoneStatus.title,
                    statusStyle: microphoneAccess == .authorized
                        ? .greenSoft
                        : (microphoneAccess == .notDetermined ? .neutral : .amberSoft),
                    isGranted: microphoneAccess == .authorized,
                    actionTitle: microphoneAccess == .notDetermined ? "Grant Access…" : "Open…",
                    helpText: microphoneAccess == .notDetermined
                        ? "Asks macOS for microphone access."
                        : "Opens Privacy & Security › Microphone.",
                    action: {
                        if microphoneAccess == .notDetermined {
                            Task {
                                _ = await Permissions.requestMicrophoneAccess()
                                refresh()
                            }
                        } else {
                            Permissions.openMicrophoneSettings()
                        }
                    }
                ) {
                    Image(systemName: "mic.fill")
                        .dashboardFont(size: 16, weight: .medium)
                        .foregroundStyle(DashboardPalette.ink)
                        .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
                        .accessibilityHidden(true)
                }
            }

            AllowedDeepLinksSection()
        }
        .onAppear {
            isVisible = true
            refresh()
        }
        .onDisappear { isVisible = false }
        .onReceive(refreshTimer) { _ in
            guard isVisible else { return }
            refresh()
        }
    }

    private var calendarNeedsPrompt: Bool { calendarAccess == .notDetermined }

    private var fullDiskAccessStatus: (title: String, symbol: String, tint: Color) {
        fullDiskAccess
            ? (String(localized: "Granted"), "checkmark.circle.fill", .green)
            : (String(localized: "Not granted"), "exclamationmark.triangle.fill", .orange)
    }

    private var fullDiskAccessSubtitle: LocalizedStringResource {
        if #available(macOS 27.3, *) {
            return "File Search & app leftovers. Open Privacy & Security and select Full Disk Access."
        }
        return "File Search & app leftovers."
    }

    private var calendarStatus: (title: String, symbol: String, tint: Color) {
        switch calendarAccess {
        case .granted: return (String(localized: "Granted"), "checkmark.circle.fill", .green)
        case .notDetermined:
            return (String(localized: "Not asked yet"), "questionmark.circle.fill", .secondary)
        case .denied: return (String(localized: "Not granted"), "exclamationmark.triangle.fill", .orange)
        }
    }

    private var microphoneStatus: (title: String, symbol: String, tint: Color) {
        switch microphoneAccess {
        case .authorized: return (String(localized: "Granted"), "checkmark.circle.fill", .green)
        case .notDetermined:
            return (String(localized: "Not asked yet"), "questionmark.circle.fill", .secondary)
        default: return (String(localized: "Not granted"), "exclamationmark.triangle.fill", .orange)
        }
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            async let accessTask = Permissions.checkAppControlAccessAsync()
            async let diskTask = Permissions.checkFullDiskAccessAsync()
            let (access, diskAccess) = await (accessTask, diskTask)
            if access != appControl { appControl = access }
            if diskAccess != fullDiskAccess {
                fullDiskAccess = diskAccess
                core.fileIndexer.refreshAccess()
            }
            let calendar = Permissions.calendarAccess()
            if calendar != calendarAccess { calendarAccess = calendar }
            let microphone = Permissions.microphoneAccess()
            if microphone != microphoneAccess { microphoneAccess = microphone }
        }
    }
}

private struct PermissionCard<Icon: View>: View {
    let anchor: SettingsAnchor
    let title: LocalizedStringResource
    var displayTitle: LocalizedStringResource?
    var subtitle: LocalizedStringResource?
    let statusText: String
    let statusStyle: DashboardStatusBadge.Style
    let isGranted: Bool
    let actionTitle: LocalizedStringResource
    let helpText: LocalizedStringResource
    var footer: LocalizedStringResource?
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    @Environment(AppSettings.self) private var settings

    var body: some View {
        DashboardSettingsCard(anchor: anchor, footer: footer, padding: 16, spacing: 14) {
            HStack(alignment: subtitle == nil ? .center : .top, spacing: 12) {
                icon()
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DashboardPalette.surfaceSoft)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    SettingsRowTitle(anchor, displayTitle ?? title)
                        .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .semibold)
                        .foregroundStyle(DashboardPalette.ink)
                    if let subtitle {
                        Text(subtitle)
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }

            Spacer(minLength: 0)

            DashboardDivider()

            HStack(spacing: 10) {
                DashboardStatusBadge(text: statusText, style: statusStyle)
                Spacer(minLength: 0)
                if isGranted {
                    Button(actionTitle, action: action)
                        .buttonStyle(.brandSecondary(compact: true))
                        .help(helpText)
                } else {
                    Button(actionTitle, action: action)
                        .buttonStyle(.brandPrimary(compact: true))
                        .help(helpText)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct PermissionSettingsIcon: View {
    let path: String

    var body: some View {
        Image(nsImage: IconCache.icon(forFile: path))
            .resizable()
            .renderingMode(.original)
            .interpolation(.high)
            .id(IconCache.style.generation)
            .frame(
                width: SettingsListMetrics.iconSize,
                height: SettingsListMetrics.iconSize
            )
            .accessibilityHidden(true)
    }
}
