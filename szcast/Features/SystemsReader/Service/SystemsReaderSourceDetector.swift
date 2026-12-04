import AppKit
@preconcurrency import ApplicationServices
import Foundation

@MainActor
enum SystemsReaderSourceDetector {
    struct BrowserTabInfo: Equatable, Sendable {
        let url: String
        let title: String?
        let appName: String
    }

    private enum BrowserScriptKind {
        case webkit(appName: String)
        case chromium(appName: String)
        case arc
    }

    /// Resolves prefill content for `Save to Systems Reader`:
    /// 1. Selected URLs in the frontmost app
    /// 2. Active browser tab URL (retaining any selected quote on that page)
    /// 3. URL(s) on the system pasteboard
    static func detectPrefill(frontmostApp: NSRunningApplication?) -> SystemsReaderDetectionResult {
        let targetApp = frontmostApp ?? FrontmostApp.current
        let selectionText = targetApp.flatMap { AccessibilityText.selection(in: $0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let selectionText, !selectionText.isEmpty {
            let selectedURLs = SystemsReaderURLParser.extractHTTPURLs(from: selectionText)
            if !selectedURLs.isEmpty {
                return SystemsReaderDetectionResult(
                    urls: selectedURLs,
                    source: .selection,
                    title: nil,
                    selectionQuote: nil
                )
            }
        }

        if let browser = activeBrowserTab(in: targetApp) {
            return SystemsReaderDetectionResult(
                urls: [browser.url],
                source: .browserTab(appName: browser.appName),
                title: browser.title,
                selectionQuote: (selectionText?.isEmpty == false) ? selectionText : nil
            )
        }

        let clipboardURLs = readClipboardURLs()
        if !clipboardURLs.isEmpty {
            return SystemsReaderDetectionResult(
                urls: clipboardURLs,
                source: .clipboard,
                title: nil,
                selectionQuote: nil
            )
        }

        return SystemsReaderDetectionResult(
            urls: [],
            source: .manual,
            title: nil,
            selectionQuote: nil
        )
    }

    static func readClipboardURLs() -> [String] {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return [] }
        return SystemsReaderURLParser.extractHTTPURLs(from: raw)
    }

    static func readSelectedContext(
        frontmostApp: NSRunningApplication?
    ) -> (urls: [String], selectedText: String?, browserTab: BrowserTabInfo?, windowTitle: String?) {
        let targetApp = frontmostApp ?? FrontmostApp.current
        let rawSelection = targetApp.flatMap { AccessibilityText.selection(in: $0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedURLs = rawSelection.map { SystemsReaderURLParser.extractHTTPURLs(from: $0) } ?? []
        let browserTab = activeBrowserTab(in: targetApp)
        let windowMeta = AccessibilityText.focusedWindowMetadata(for: targetApp)
        return (
            urls: selectedURLs,
            selectedText: (rawSelection?.isEmpty == false) ? rawSelection : nil,
            browserTab: browserTab,
            windowTitle: windowMeta.windowTitle
        )
    }

    static func activeBrowserTab(in app: NSRunningApplication?) -> BrowserTabInfo? {
        guard let app else { return nil }
        let appName = app.localizedName ?? ""
        let bundleID = (app.bundleIdentifier ?? "").lowercased()

        if let kind = browserScriptKind(bundleID: bundleID, appName: appName),
           let tab = queryBrowserViaAppleScript(kind) {
            return tab
        }

        // Accessibility fallback for browsers without AppleScript tab dictionary (e.g. Zen / Firefox)
        let meta = AccessibilityText.focusedWindowMetadata(for: app)
        if let rawURL = meta.documentURL,
           let cleanURL = SystemsReaderURLParser.cleanHTTPURL(rawURL) {
            return BrowserTabInfo(
                url: cleanURL,
                title: meta.windowTitle,
                appName: appName.isEmpty ? "Browser" : appName
            )
        }
        return nil
    }

    private static func browserScriptKind(bundleID: String, appName: String) -> BrowserScriptKind? {
        switch bundleID {
        case "com.apple.safari":
            return .webkit(appName: "Safari")
        case "com.apple.safaritechnologypreview":
            return .webkit(appName: "Safari Technology Preview")
        case "com.kagi.kagimacos":
            return .webkit(appName: "Orion")
        case "com.google.chrome":
            return .chromium(appName: "Google Chrome")
        case "com.google.chrome.canary":
            return .chromium(appName: "Google Chrome Canary")
        case "com.brave.browser":
            return .chromium(appName: "Brave Browser")
        case "com.microsoft.edgemac":
            return .chromium(appName: "Microsoft Edge")
        case "com.vivaldi.vivaldi":
            return .chromium(appName: "Vivaldi")
        case "com.operasoftware.opera":
            return .chromium(appName: "Opera")
        case "company.thebrowser.browser":
            return .arc
        default:
            break
        }

        switch appName {
        case "Safari", "Safari Technology Preview", "Orion":
            return .webkit(appName: appName)
        case "Google Chrome", "Brave Browser", "Microsoft Edge", "Vivaldi", "Opera":
            return .chromium(appName: appName)
        case "Arc":
            return .arc
        default:
            return nil
        }
    }

    private static func queryBrowserViaAppleScript(_ kind: BrowserScriptKind) -> BrowserTabInfo? {
        let appName: String
        let scriptSource: String

        switch kind {
        case .webkit(let name):
            appName = name
            scriptSource = """
            tell application "\(name)"
              if (count of documents) > 0 then
                return (URL of front document) & "\n" & (name of front document)
              end if
            end tell
            """
        case .chromium(let name):
            appName = name
            scriptSource = """
            tell application "\(name)"
              if (count of windows) > 0 then
                set t to active tab of front window
                return (URL of t) & "\n" & (title of t)
              end if
            end tell
            """
        case .arc:
            appName = "Arc"
            scriptSource = """
            tell application "Arc"
              if (count of windows) > 0 then
                set t to active tab of front window
                return (URL of t) & "\n" & (title of t)
              end if
            end tell
            """
        }

        guard let appleScript = NSAppleScript(source: scriptSource) else { return nil }
        var errorInfo: NSDictionary?
        let result = appleScript.executeAndReturnError(&errorInfo)
        guard errorInfo == nil, let raw = result.stringValue else { return nil }

        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let urlPart = parts.first,
              let cleanURL = SystemsReaderURLParser.cleanHTTPURL(String(urlPart)) else {
            return nil
        }
        let titlePart = parts.count > 1
            ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        return BrowserTabInfo(
            url: cleanURL,
            title: (titlePart?.isEmpty == false) ? titlePart : nil,
            appName: appName
        )
    }
}
