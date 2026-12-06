import Foundation

/// How szcast pastes into third-party remote desktop and virtual machine clients.
///
/// Apple Screen Sharing is handled automatically when its own Shared Clipboard is turned on.
/// Third-party remote desktop and VM clients default to `.off` (copy-only) so szcast
/// never sends a paste shortcut into a guest session whose clipboard sharing may be off.
enum RemoteDesktopPasteMode: String, CaseIterable, Identifiable, Equatable, Sendable, Codable {
    case off = "off"
    case controlV = "control_v"
    case commandV = "command_v"

    var id: Self { self }

    var title: String {
        switch self {
        case .off:
            return String(localized: "Copy only (don't send keystroke)")
        case .controlV:
            return String(localized: "Send Ctrl+V (Windows / Linux)")
        case .commandV:
            return String(localized: "Send ⌘V (macOS guests)")
        }
    }

    var summary: String {
        switch self {
        case .off:
            return String(localized: "Copies text for remote desktop and VM windows so you can paste manually.")
        case .controlV:
            return String(localized: "Sends Ctrl+V into third-party remote desktop and VM windows.")
        case .commandV:
            return String(localized: "Sends ⌘V into third-party remote desktop and macOS VM windows.")
        }
    }
}

/// Why a dictation delivery remained on the clipboard instead of pasting automatically.
enum ClipboardFallbackReason: String, Equatable, Sendable, Codable {
    /// Standard "Copied — press ⌘V to paste" notice.
    case standard
    /// Shortcut-neutral "Copied — paste in remote session" notice for Windows/Linux/VM targets.
    case remoteCopied = "remote_copied"
    /// Apple Screen Sharing's `Edit > Use Shared Clipboard` menu item was confirmed off.
    case screenSharingClipboardOff = "screen_sharing_clipboard_off"
    /// Apple Screen Sharing's `Edit > Use Shared Clipboard` menu state could not be verified.
    case screenSharingClipboardUnreadable = "screen_sharing_clipboard_unreadable"
    /// A newer clipboard write took ownership before deferred fallback ran; suppress false "Copied".
    case suppressedByNewerWrite = "suppressed_by_newer_write"
}

enum DictationPasteOutcome: Equatable, Sendable {
    case pasted
    case fallback(ClipboardFallbackReason)
}

enum RemoteDesktopPastePolicy {
    static let screenSharingBundleID = "com.apple.ScreenSharing"

    private static let thirdPartyRemoteMarkers = [
        "com.microsoft.rdc",
        "com.microsoft.windowsapp",
        "com.realvnc",
        "org.tigervnc",
        "com.teamviewer",
        "com.philandro.anydesk",
        "tv.parsec",
        "com.google.chrome.remote",
        "com.moonlight-stream",
        "com.p5sys.jump",
        "com.lemonmojo.royaltsx",
        "com.vmware.fusion",
        "com.parallels.desktop",
        "com.utmapp.utm",
        "com.rustdesk",
        "net.coapp.rustdesk"
    ]

    static func isAppleScreenSharing(bundleID: String?) -> Bool {
        (bundleID ?? "").lowercased() == screenSharingBundleID.lowercased()
    }

    static func isThirdPartyRemoteDesktopClient(bundleID: String?) -> Bool {
        let lower = (bundleID ?? "").lowercased()
        guard !lower.isEmpty, !isAppleScreenSharing(bundleID: lower) else { return false }
        return thirdPartyRemoteMarkers.contains { lower.hasPrefix($0) || lower.contains($0) }
    }

    static func isAntigravityIDE(bundleID: String?) -> Bool {
        let lower = (bundleID ?? "").lowercased()
        return lower.contains("antigravity")
    }
}
