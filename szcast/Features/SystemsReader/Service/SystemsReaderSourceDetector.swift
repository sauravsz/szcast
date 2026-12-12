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

    enum BrowserTabLookup: Equatable, Sendable {
        case tab(BrowserTabInfo)
        case automationDenied(appName: String)
        case unavailable
    }

    private enum BrowserScriptKind {
        case webkit(appName: String)
        case chromium(appName: String)
        case arc

        var appName: String {
            switch self {
            case .webkit(let name), .chromium(let name): return name
            case .arc: return "Arc"
            }
        }
    }

    /// Resolves prefill content for `Save to Systems Reader`:
    /// 1. Pure URL selection in the frontmost app (or URL+quote when outside a browser)
    /// 2. Active browser tab URL (retaining any selected quote on that page)
    /// 3. URL(s) on the system pasteboard
    static func detectPrefill(frontmostApp: NSRunningApplication?) -> SystemsReaderDetectionResult {
        let targetApp = frontmostApp ?? FrontmostApp.current
        let selectionText = targetApp.flatMap { AccessibilityText.selection(in: $0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let selectionText, !selectionText.isEmpty {
            let selectedURLs = SystemsReaderURLParser.extractHTTPURLs(from: selectionText)
            if !selectedURLs.isEmpty && isPureURLSelection(selectionText, extractedURLs: selectedURLs) {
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

        if let selectionText, !selectionText.isEmpty {
            let selectedURLs = SystemsReaderURLParser.extractHTTPURLs(from: selectionText)
            if !selectedURLs.isEmpty {
                return SystemsReaderDetectionResult(
                    urls: selectedURLs,
                    source: .selection,
                    title: nil,
                    selectionQuote: selectionText
                )
            }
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
        var candidates: [String] = []
        if let rawString = NSPasteboard.general.string(forType: .string) {
            candidates.append(contentsOf: SystemsReaderURLParser.extractHTTPURLs(from: rawString))
        }
        if let rawURLString = NSPasteboard.general.string(forType: .URL),
           let clean = SystemsReaderURLParser.cleanHTTPURL(rawURLString) {
            candidates.append(clean)
        }
        if let pastedURLs = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for item in pastedURLs {
                if let clean = SystemsReaderURLParser.cleanHTTPURL(item.absoluteString) {
                    candidates.append(clean)
                }
            }
        }

        var seen: Set<String> = []
        return candidates.filter { seen.insert($0).inserted }
    }

    typealias SelectedContext = (
        urls: [String],
        selectedText: String?,
        browserTab: BrowserTabInfo?,
        windowTitle: String?,
        browserLookup: BrowserTabLookup
    )

    static func readSelectedContext(
        frontmostApp: NSRunningApplication?
    ) -> SelectedContext {
        let targetApp = frontmostApp ?? FrontmostApp.current
        let rawSelection = targetApp.flatMap { AccessibilityText.selection(in: $0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return buildSelectedContext(rawSelection: rawSelection, targetApp: targetApp)
    }

    static func readSelectedContext(
        frontmostApp: NSRunningApplication?,
        copySelection: (NSRunningApplication?) async -> String?
    ) async -> SelectedContext {
        let targetApp = frontmostApp ?? FrontmostApp.current
        var rawSelection = targetApp.flatMap { AccessibilityText.selection(in: $0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if rawSelection?.isEmpty != false, let copied = await copySelection(targetApp) {
            let trimmed = copied.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                rawSelection = trimmed
            }
        }
        return buildSelectedContext(rawSelection: rawSelection, targetApp: targetApp)
    }

    private static func buildSelectedContext(
        rawSelection: String?,
        targetApp: NSRunningApplication?
    ) -> SelectedContext {
        let cleanedSelection = (rawSelection?.isEmpty == false) ? rawSelection : nil
        let extractedURLs = cleanedSelection.map { SystemsReaderURLParser.extractHTTPURLs(from: $0) } ?? []
        let pureURLSelection = cleanedSelection.map {
            !extractedURLs.isEmpty && isPureURLSelection($0, extractedURLs: extractedURLs)
        } ?? false
        let browserLookup = lookupBrowserTab(in: targetApp)
        let browserTab: BrowserTabInfo? = {
            if case .tab(let info) = browserLookup { return info }
            return nil
        }()
        let resolvedURLs: [String] = (pureURLSelection || browserTab == nil) ? extractedURLs : []
        let windowMeta = AccessibilityText.focusedWindowMetadata(for: targetApp)
        return (
            urls: resolvedURLs,
            selectedText: cleanedSelection,
            browserTab: browserTab,
            windowTitle: windowMeta.windowTitle,
            browserLookup: browserLookup
        )
    }

    private static func isPureURLSelection(_ raw: String, extractedURLs: [String]) -> Bool {
        guard !extractedURLs.isEmpty else { return false }
        var remainder = raw
        for url in extractedURLs {
            remainder = remainder.replacingOccurrences(of: url, with: " ")
        }
        let allowed = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ",;|•-–—()[]<>\"'"))
        return remainder.trimmingCharacters(in: allowed).isEmpty
    }

    static func activeBrowserTab(in app: NSRunningApplication?) -> BrowserTabInfo? {
        if case .tab(let tab) = lookupBrowserTab(in: app) {
            return tab
        }
        return nil
    }

    static func lookupBrowserTab(in app: NSRunningApplication?) -> BrowserTabLookup {
        guard let app else { return .unavailable }
        let appName = app.localizedName ?? ""
        let bundleID = (app.bundleIdentifier ?? "").lowercased()
        var deniedAppName: String?

        if let kind = browserScriptKind(bundleID: bundleID, appName: appName) {
            switch queryBrowserViaAppleScript(kind) {
            case .tab(let tab):
                return .tab(tab)
            case .automationDenied(let name):
                deniedAppName = name
            case .unavailable:
                break
            }
        }

        // Accessibility fallback for browsers without AppleScript tab dictionary (e.g. Zen / Firefox)
        let meta = AccessibilityText.focusedWindowMetadata(for: app)
        if let rawURL = meta.documentURL,
           let cleanURL = SystemsReaderURLParser.cleanHTTPURL(rawURL) {
            return .tab(
                BrowserTabInfo(
                    url: cleanURL,
                    title: meta.windowTitle,
                    appName: appName.isEmpty ? "Browser" : appName
                )
            )
        }
        if let deniedAppName {
            return .automationDenied(appName: deniedAppName)
        }
        return .unavailable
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
        case "com.google.chrome.beta":
            return .chromium(appName: "Google Chrome Beta")
        case "com.google.chrome.dev":
            return .chromium(appName: "Google Chrome Dev")
        case "com.google.chrome.canary":
            return .chromium(appName: "Google Chrome Canary")
        case "org.chromium.chromium":
            return .chromium(appName: "Chromium")
        case "com.brave.browser":
            return .chromium(appName: "Brave Browser")
        case "com.brave.browser.beta":
            return .chromium(appName: "Brave Browser Beta")
        case "com.brave.browser.nightly":
            return .chromium(appName: "Brave Browser Nightly")
        case "com.microsoft.edgemac":
            return .chromium(appName: "Microsoft Edge")
        case "com.microsoft.edgemac.beta":
            return .chromium(appName: "Microsoft Edge Beta")
        case "com.microsoft.edgemac.dev":
            return .chromium(appName: "Microsoft Edge Dev")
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
        case "Google Chrome", "Google Chrome Beta", "Google Chrome Dev", "Google Chrome Canary",
             "Chromium", "Brave Browser", "Brave Browser Beta", "Brave Browser Nightly",
             "Microsoft Edge", "Microsoft Edge Beta", "Microsoft Edge Dev",
             "Vivaldi", "Opera":
            return .chromium(appName: appName)
        case "Arc":
            return .arc
        default:
            return nil
        }
    }

    private static func queryBrowserViaAppleScript(_ kind: BrowserScriptKind) -> BrowserTabLookup {
        let appName = kind.appName
        let scriptSource: String

        switch kind {
        case .webkit(let name):
            scriptSource = """
            tell application "\(name)"
              if (count of documents) > 0 then
                return (URL of front document) & "\n" & (name of front document)
              end if
            end tell
            """
        case .chromium(let name):
            scriptSource = """
            tell application "\(name)"
              if (count of windows) > 0 then
                set t to active tab of front window
                return (URL of t) & "\n" & (title of t)
              end if
            end tell
            """
        case .arc:
            scriptSource = """
            tell application "Arc"
              if (count of windows) > 0 then
                set t to active tab of front window
                return (URL of t) & "\n" & (title of t)
              end if
            end tell
            """
        }

        guard let appleScript = NSAppleScript(source: scriptSource) else { return .unavailable }
        var errorInfo: NSDictionary?
        let result = appleScript.executeAndReturnError(&errorInfo)
        if let errorInfo {
            if let errorNum = errorInfo[NSAppleScript.errorNumber] as? Int, errorNum == -1743 {
                return .automationDenied(appName: appName)
            }
            return .unavailable
        }
        guard let raw = result.stringValue else { return .unavailable }

        let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let urlPart = parts.first,
              let cleanURL = SystemsReaderURLParser.cleanHTTPURL(String(urlPart)) else {
            return .unavailable
        }
        let titlePart = parts.count > 1
            ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        return .tab(
            BrowserTabInfo(
                url: cleanURL,
                title: (titlePart?.isEmpty == false) ? titlePart : nil,
                appName: appName
            )
        )
    }
}
