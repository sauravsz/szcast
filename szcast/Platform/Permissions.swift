import AVFoundation
import AppKit
import Synchronization
import EventKit
import IOKit.hidsystem
// `@preconcurrency` downgrades AX diagnostics: the option key is a constant C global.
@preconcurrency import ApplicationServices

struct PrivacySettings: Sendable {
    static let current = Self(version: ProcessInfo.processInfo.operatingSystemVersion)
    private static let accessibility: LocalizedStringResource = "Accessibility"
    private static let deviceControl: LocalizedStringResource = "Device Control and Data Access"
    private static let protectionOverride: LocalizedStringResource = "System & App Protection Override"
    static let appControlNames = [accessibility, deviceControl, protectionOverride]

    let appControl: LocalizedStringResource
    let diskAccessURL: URL

    init(version: OperatingSystemVersion) {
        switch (version.majorVersion, version.minorVersion) {
        case (26, _):
            appControl = Self.accessibility
        case (27, 0...2):
            appControl = Self.deviceControl
        default:
            appControl = Self.protectionOverride
            diskAccessURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!
            return
        }
        diskAccessURL = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    }
}

enum Permissions {
    enum AppControlAccess: Equatable, Sendable {
        case notGranted, limited, unverified, granted

        init(trusted: Bool, allApps: () -> Bool?) {
            guard trusted else {
                self = .notGranted
                return
            }
            guard let allowed = allApps() else {
                self = .unverified
                return
            }
            self = allowed ? .granted : .limited
        }

        var title: LocalizedStringResource {
            switch self {
            case .notGranted: "Not granted"
            case .limited: "Selected apps"
            case .unverified: "Review access"
            case .granted: "Granted"
            }
        }
    }

    static let appControlName = PrivacySettings.current.appControl.resolved()

    static var appControlRequired: String {
        String(localized: "“\(appControlName)” required")
    }

    static var appControlInstructions: String {
        String(localized: "Allow szcast under “\(appControlName)” in System Settings.")
    }

    nonisolated static func appControlAccess() -> AppControlAccess {
        AppControlAccess(trusted: isAccessibilityTrusted()) {
            guard #available(macOS 27.3, *) else { return true }
            // The 27.2 SDK on release runners predates the target options.
            #if compiler(>=6.4.4)
                let key = kAXTrustedCheckOptionTargetBundleIdentifier as String
                let allApps = kAXTrustedCheckTargetAllApplications as String
                return AXIsProcessTrustedWithOptions([key: allApps] as CFDictionary)
            #else
                return nil
            #endif
        }
    }

    nonisolated static func checkAppControlAccessAsync() async -> AppControlAccess {
        await Task.detached(priority: .utility) {
            appControlAccess()
        }.value
    }

    static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    nonisolated static func checkAccessibilityTrustedAsync() async -> Bool {
        await Task.detached(priority: .utility) {
            AXIsProcessTrusted()
        }.value
    }

    @discardableResult
    static func ensureAccessibility() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Repairs a stale TCC Accessibility record when trust reads false or `force` is requested, then opens Settings.
    @MainActor
    static func repairStuckAccessibility(force: Bool = false) {
        let bundleID = Bundle.main.bundleIdentifier
        DispatchQueue(label: "com.sauravsz.szcast.tcc-repair", qos: .utility).async {
            if force || !AXIsProcessTrusted(), let bundleID,
                bundleID == "com.sauravsz.szcast" || bundleID == "com.sauravsz.szcast.beta"
                    || bundleID == "com.sauravsz.szcast.dev"
            {
                let task = Process()
                let state = Mutex<(launched: Bool, exited: Bool)>((false, false))
                task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                task.arguments = ["reset", "Accessibility", bundleID]
                task.standardOutput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                let timeoutWork = DispatchWorkItem {
                    let shouldTerminate = state.withLock { $0.launched && !$0.exited && task.isRunning }
                    guard shouldTerminate else { return }
                    task.terminate()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                        let needsKill = state.withLock { !$0.exited && task.isRunning }
                        guard needsKill else { return }
                        Darwin.kill(task.processIdentifier, SIGKILL)
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: timeoutWork)
                if let exit = try? task.runObservingExit() {
                    state.withLock { $0.launched = true }
                    exit.wait()
                }
                state.withLock { $0.exited = true }
                timeoutWork.cancel()
                Task { @MainActor in
                    _ = Permissions.ensureAccessibility()
                }
            }
            Task { @MainActor in
                Permissions.openAccessibilitySettings()
            }
        }
    }

    @MainActor
    static func openAccessibilitySettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Implied by the Accessibility grant, unless szcast is switched off under Input Monitoring.
    static func hasInputMonitoring() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// Full Disk Access has no prompt and no API; opening a file it guards is the only probe.
    nonisolated static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let guarded = [
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            // macOS 27 has no per-user TCC.db, so only the system one can answer there.
            "/Library/Application Support/com.apple.TCC/TCC.db"
        ]
        return guarded.contains { path in
            let descriptor = open(path, O_RDONLY | O_CLOEXEC)
            guard descriptor >= 0 else { return false }
            close(descriptor)
            return true
        }
    }

    nonisolated static func checkFullDiskAccessAsync() async -> Bool {
        await Task.detached(priority: .utility) {
            hasFullDiskAccess()
        }.value
    }

    nonisolated static func checkInputMonitoringAsync() async -> Bool {
        await Task.detached(priority: .utility) {
            hasInputMonitoring()
        }.value
    }

    @MainActor
    static func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(PrivacySettings.current.diskAccessURL)
    }

    static func calendarAccess() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        // Write-only is the same as nothing here: szcast only ever reads.
        default: return .denied
        }
    }

    /// The store is built and dropped here: a grant is process-wide, so nothing travels.
    nonisolated static func requestCalendarAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToEvents()) ?? false
    }

    static func cameraAccess() -> CameraAccess {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    /// The one camera prompt, raised from the gesture that asked for it.
    nonisolated static func requestCameraAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    static func microphoneAccess() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    nonisolated static func requestMicrophoneAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    @MainActor
    static func openMicrophoneSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    static func openCalendarSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
        else { return }
        NSWorkspace.shared.open(url)
    }

    static func hasScreenRecordingAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestScreenRecordingAccess() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    @MainActor
    static func openScreenRecordingSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
