import AppKit
import CoreAudio
import Foundation

struct DetectedCall: Equatable, Sendable {
    let bundleID: String
    let appName: String
    let detectedAt: Date
}

/// Detects active voice/video calls via CoreAudio process input activity without polling subprocesses.
@MainActor
@Observable
final class CallDetectionMonitor {
    private static let meetingBundleNames: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams": "Microsoft Teams",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.apple.FaceTime": "FaceTime",
        "com.tinyspeck.slackmacgap": "Slack Huddle",
        "com.hnc.Discord": "Discord",
        "Cisco-Systems.Spark": "Webex",
        "com.cisco.webexmeetingsapp": "Webex",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "com.loom.desktop": "Loom",
        "app.tuple.app": "Tuple",
        "com.around.Around": "Around",
        "com.google.Chrome": "Google Chrome Call",
        "com.apple.Safari": "Safari Call",
        "company.thebrowser.Browser": "Arc Call",
        "com.brave.Browser": "Brave Call",
        "org.mozilla.firefox": "Firefox Call",
        "com.microsoft.edgemac": "Edge Call",
        "app.zen-browser.zen": "Zen Call",
        "company.thebrowser.dia": "Dia Call"
    ]

    private(set) var activeCall: DetectedCall?
    private var monitorTask: Task<Void, Never>?
    private var emptyPolls = 0
    private var isMonitoringRequested = false
    private var pauseReasons: Set<PauseReason> = []
    private var observers: [NSObjectProtocol] = []

    private enum PauseReason: Hashable {
        case systemSleep
        case screenSleep
        case sessionInactive
    }

    var onCallDetected: ((DetectedCall) -> Void)?
    var onCallEnded: (() -> Void)?

    isolated deinit {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func startMonitoring() {
        isMonitoringRequested = true
        installPowerObserversIfNeeded()
        resumeMonitoringIfEligible()
    }

    func stopMonitoring() {
        isMonitoringRequested = false
        pauseMonitoring()
        activeCall = nil
        emptyPolls = 0
    }

    private func installPowerObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let pairs: [(Notification.Name, PauseReason, Bool)] = [
            (NSWorkspace.willSleepNotification, .systemSleep, true),
            (NSWorkspace.didWakeNotification, .systemSleep, false),
            (NSWorkspace.screensDidSleepNotification, .screenSleep, true),
            (NSWorkspace.screensDidWakeNotification, .screenSleep, false),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionInactive, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive, false)
        ]
        observers = pairs.map { name, reason, shouldPause in
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if shouldPause {
                        self.pauseReasons.insert(reason)
                        self.pauseMonitoring()
                    } else {
                        self.pauseReasons.remove(reason)
                        self.resumeMonitoringIfEligible()
                    }
                }
            }
        }
    }

    private func pauseMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    private func resumeMonitoringIfEligible() {
        guard isMonitoringRequested, pauseReasons.isEmpty, monitorTask == nil else { return }
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.pollOnce()
                try? await Task.sleep(for: .seconds(3), tolerance: .seconds(1))
            }
        }
    }

    func pollOnce() {
        let detected = Self.currentExternalCall()
        if let detected {
            emptyPolls = 0
            if activeCall?.bundleID != detected.bundleID {
                activeCall = detected
                onCallDetected?(detected)
            }
        } else if activeCall != nil {
            emptyPolls += 1
            // Require 3 consecutive quiet polls (~9s) before concluding a call ended.
            if emptyPolls >= 3 {
                activeCall = nil
                emptyPolls = 0
                onCallEnded?()
            }
        }
    }

    static func currentExternalCall() -> DetectedCall? {
        let myPID = ProcessInfo.processInfo.processIdentifier
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else {
            return nil
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var processIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processIDs
        ) == noErr else {
            return nil
        }

        for objID in processIDs {
            guard isRunningInput(objID), pid(for: objID) != myPID else { continue }
            guard let bundleID = bundleIdentifier(for: objID) else { continue }
            if let displayName = meetingBundleNames[bundleID] {
                return DetectedCall(bundleID: bundleID, appName: displayName, detectedAt: Date())
            }
            if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }),
                let localized = app.localizedName,
                bundleID.contains("zoom") || bundleID.contains("teams") || bundleID.contains("meet")
            {
                return DetectedCall(bundleID: bundleID, appName: localized, detectedAt: Date())
            }
        }
        return nil
    }

    private static func isRunningInput(_ objID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objID, &address, 0, nil, &size, &running) == noErr else {
            return false
        }
        return running != 0
    }

    private static func pid(for objID: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(objID, &address, 0, nil, &size, &value) == noErr else {
            return -1
        }
        return value
    }

    private static func bundleIdentifier(for objID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objID, &address, 0, nil, &size, &ref) == noErr,
            let str = ref?.takeRetainedValue() as String?,
            !str.isEmpty
        else { return nil }
        return str
    }
}
