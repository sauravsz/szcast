import AppKit

// No screen pixels, window titles or microphone samples are read.
enum EyeBreakActivity {
    @MainActor
    static func shouldDefer() async -> Bool {
        if CallDetectionMonitor.currentExternalCall() != nil { return true }
        let front = NSWorkspace.shared.frontmostApplication
        switch front?.bundleIdentifier {
        case "com.apple.ScreenSharing", "com.teamviewer.TeamViewer",
             "com.obsproject.obs-studio", "com.anydesk.Anydesk":
            return true
        default: break
        }
        let displays = NSScreen.screens.compactMap { screen -> CGRect? in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let id = screen.deviceDescription[key] as? NSNumber else { return nil }
            return CGDisplayBounds(id.uint32Value)
        }
        return await inspect(pid: front?.processIdentifier, displays: displays)
    }

    @concurrent
    private static func inspect(pid: pid_t?, displays: [CGRect]) async -> Bool {
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier,
              let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        for window in windows {
            let isOnscreen = window[kCGWindowIsOnscreen as String] as? Bool ?? true
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 1.0
            guard window[kCGWindowOwnerPID as String] as? Int32 == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  isOnscreen,
                  alpha > 0.01,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
            if displays.contains(where: { frame.contains($0.insetBy(dx: 1, dy: 1)) }) { return true }
        }
        return false
    }
}
