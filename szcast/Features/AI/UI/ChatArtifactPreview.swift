import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum ChatArtifactKind: String, Equatable, Sendable {
    case html
    case svg
    case mermaid

    static func from(language: String?) -> ChatArtifactKind? {
        guard let normalized = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        else { return nil }
        switch normalized {
        case "html", "htm": return .html
        case "svg": return .svg
        case "mermaid": return .mermaid
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .html: return String(localized: "HTML Preview")
        case .svg: return String(localized: "SVG Preview")
        case .mermaid: return String(localized: "Mermaid Diagram")
        }
    }

    var fileExtension: String {
        switch self {
        case .html: return "html"
        case .svg: return "svg"
        case .mermaid: return "mmd"
        }
    }

    var contentType: UTType {
        switch self {
        case .html: return .html
        case .svg: return .svg
        case .mermaid: return .plainText
        }
    }
}

struct ChatArtifactItem: Identifiable, Equatable, Sendable {
    let id: String
    let kind: ChatArtifactKind
    let code: String
    let title: String

    init(id: String = UUID().uuidString, kind: ChatArtifactKind, code: String, title: String? = nil) {
        self.id = id
        self.kind = kind
        self.code = code
        self.title = title ?? kind.title
    }
}

/// Lazily hosts a single sandboxed WKWebView popover or detachable panel; tears down completely on close.
private final class ChatArtifactPanel: NSPanel, ThemeAppearancePanel {}

@MainActor
final class ChatArtifactPreviewController: NSObject, WKNavigationDelegate, NSPopoverDelegate, NSWindowDelegate {
    static let shared = ChatArtifactPreviewController()

    private var popover: NSPopover?
    private var panel: NSPanel?
    private var webView: WKWebView?
    private var titleLabel: NSTextField?
    private var indexLabel: NSTextField?
    private var previousButton: NSButton?
    private var nextButton: NSButton?
    private var items: [ChatArtifactItem] = []
    private var currentIndex = 0
    private var usesDarkCanvas = true
    private var renderGeneration = 0

    private static let mermaidVersion = "11.4.1"
    private static let mermaidCDN = URL(
        string: "https://cdn.jsdelivr.net/npm/mermaid@\(mermaidVersion)/dist/mermaid.min.js")!
    private static let previewCSP =
        #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; "#
        + #"script-src 'unsafe-inline'; style-src 'unsafe-inline'; "#
        + #"img-src data: blob:; font-src data:;">"#

    private override init() {
        super.init()
    }

    func show(
        code: String,
        kind: ChatArtifactKind,
        relativeTo anchor: NSView?,
        allItems: [ChatArtifactItem] = []
    ) {
        if !allItems.isEmpty {
            items = allItems
            currentIndex = allItems.firstIndex { $0.code == code && $0.kind == kind } ?? 0
        } else {
            items = [ChatArtifactItem(kind: kind, code: code)]
            currentIndex = 0
        }

        let preset = Theme.activePreset
        usesDarkCanvas = ThemeAppearancePolicy.isDarkSurface(
            preset: preset,
            appEffectiveIsDark: NSApp.effectiveAppearance.isDark)

        if let panel, panel.isVisible {
            panel.appearance = ThemeAppearancePolicy.windowAppearance(for: preset)
            let container = buildContentView()
            panel.contentView = container
            panel.makeKeyAndOrderFront(nil)
            renderCurrent()
            return
        }

        if let anchor, anchor.window != nil {
            // Close any existing popover before buildContentView() so popoverDidClose cannot tear down the new webView.
            let oldPopover = popover
            popover = nil
            oldPopover?.performClose(nil)
            let container = buildContentView()
            let pop = NSPopover()
            pop.appearance = ThemeAppearancePolicy.windowAppearance(for: preset)
            pop.behavior = .transient
            pop.contentSize = NSSize(width: 560, height: 420)
            pop.delegate = self
            let controller = NSViewController()
            controller.view = container
            pop.contentViewController = controller
            popover = pop
            pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        } else {
            let oldPopover = popover
            popover = nil
            oldPopover?.performClose(nil)
            let container = buildContentView()
            openFloatingPanel(with: container)
        }
        renderCurrent()
    }

    private func openFloatingPanel(with content: NSView) {
        let oldPopover = popover
        popover = nil
        oldPopover?.performClose(nil)

        let win = ChatArtifactPanel(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false)
        win.applyThemeAppearance(Theme.activePreset)
        win.title = items.indices.contains(currentIndex) ? items[currentIndex].title : String(localized: "Preview")
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentView = content
        win.center()
        win.makeKeyAndOrderFront(nil)
        panel = win
    }

    private func buildContentView() -> NSView {
        if let previous = webView {
            previous.stopLoading()
            previous.navigationDelegate = nil
            previous.removeFromSuperview()
            webView = nil
        }
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 420))

        let toolbar = NSView()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.wantsLayer = true
        toolbar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        titleLabel = title

        let prev = makeToolbarButton(
            symbol: "chevron.left", help: String(localized: "Previous Artifact"), action: #selector(showPrevious))
        let countLabel = NSTextField(labelWithString: "")
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        let next = makeToolbarButton(
            symbol: "chevron.right", help: String(localized: "Next Artifact"), action: #selector(showNext))
        previousButton = prev
        indexLabel = countLabel
        nextButton = next

        let themeBtn = makeToolbarButton(
            symbol: "circle.lefthalf.filled", help: String(localized: "Toggle Light/Dark Background"),
            action: #selector(toggleTheme))
        let copyBtn = makeToolbarButton(
            symbol: "square.on.square", help: String(localized: "Copy Source"), action: #selector(copySource))
        let saveBtn = makeToolbarButton(
            symbol: "square.and.arrow.down", help: String(localized: "Save File…"), action: #selector(saveSource))
        let detachBtn = makeToolbarButton(
            symbol: "uiwindow.split.2x1", help: String(localized: "Open in Window"), action: #selector(detachToWindow))

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let web = WKWebView(frame: .zero, configuration: config)
        web.translatesAutoresizingMaskIntoConstraints = false
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        self.webView = web

        for view: NSView in [title, prev, countLabel, next, themeBtn, copyBtn, saveBtn, detachBtn] {
            toolbar.addSubview(view)
        }
        root.addSubview(toolbar)
        root.addSubview(separator)
        root.addSubview(web)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 36),

            title.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 12),
            title.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            detachBtn.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -10),
            detachBtn.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            saveBtn.trailingAnchor.constraint(equalTo: detachBtn.leadingAnchor, constant: -6),
            saveBtn.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            copyBtn.trailingAnchor.constraint(equalTo: saveBtn.leadingAnchor, constant: -6),
            copyBtn.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            themeBtn.trailingAnchor.constraint(equalTo: copyBtn.leadingAnchor, constant: -6),
            themeBtn.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            next.trailingAnchor.constraint(equalTo: themeBtn.leadingAnchor, constant: -12),
            next.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            countLabel.trailingAnchor.constraint(equalTo: next.leadingAnchor, constant: -4),
            countLabel.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            prev.trailingAnchor.constraint(equalTo: countLabel.leadingAnchor, constant: -4),
            prev.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: prev.leadingAnchor, constant: -8),

            separator.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            web.topAnchor.constraint(equalTo: separator.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        detachBtn.isHidden = panel?.isVisible == true
        return root
    }

    private func makeToolbarButton(symbol: String, help: String, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.bezelStyle = .accessoryBarAction
        btn.isBordered = false
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)
        btn.toolTip = help
        btn.target = self
        btn.action = action
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return btn
    }

    private func renderCurrent() {
        guard items.indices.contains(currentIndex), let webView else { return }
        let item = items[currentIndex]
        titleLabel?.stringValue = item.title
        panel?.title = item.title

        let hasMultiple = items.count > 1
        previousButton?.isHidden = !hasMultiple
        nextButton?.isHidden = !hasMultiple
        indexLabel?.isHidden = !hasMultiple
        indexLabel?.stringValue = hasMultiple ? "\(currentIndex + 1)/\(items.count)" : ""
        previousButton?.isEnabled = currentIndex > 0
        nextButton?.isEnabled = currentIndex < items.count - 1

        renderGeneration += 1
        let gen = renderGeneration
        let dark = usesDarkCanvas

        switch item.kind {
        case .html:
            webView.loadHTMLString(Self.wrapHTML(item.code, dark: dark), baseURL: nil)
        case .svg:
            webView.loadHTMLString(Self.wrapSVG(item.code, dark: dark), baseURL: nil)
        case .mermaid:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let script = await self.loadOrCacheMermaidJS()
                guard self.renderGeneration == gen, let webView = self.webView else { return }
                webView.loadHTMLString(
                    Self.wrapMermaid(item.code, mermaidScript: script, dark: dark),
                    baseURL: nil)
            }
        }
    }

    // MARK: - Actions

    @objc private func showPrevious() {
        guard currentIndex > 0 else { return }
        currentIndex -= 1
        renderCurrent()
    }

    @objc private func showNext() {
        guard currentIndex < items.count - 1 else { return }
        currentIndex += 1
        renderCurrent()
    }

    @objc private func toggleTheme() {
        usesDarkCanvas.toggle()
        renderCurrent()
    }

    @objc private func copySource() {
        guard items.indices.contains(currentIndex) else { return }
        Paster.copyPlainText(items[currentIndex].code)
    }

    @objc private func saveSource() {
        guard items.indices.contains(currentIndex) else { return }
        let item = items[currentIndex]
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [item.kind.contentType]
        savePanel.nameFieldStringValue = "artifact.\(item.kind.fileExtension)"
        NSApp.activate(ignoringOtherApps: true)
        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            do {
                try Data(item.code.utf8).write(to: url, options: .atomic)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(localized: "Could Not Save File")
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    @objc private func detachToWindow() {
        let oldPopover = popover
        popover = nil
        oldPopover?.performClose(nil)
        let container = buildContentView()
        openFloatingPanel(with: container)
        renderCurrent()
    }

    // MARK: - Teardown & WKNavigationDelegate

    func popoverDidClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPopover, closing === popover else { return }
        popover = nil
        if panel?.isVisible != true { tearDownWebView() }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === panel else { return }
        panel = nil
        if popover?.isShown != true { tearDownWebView() }
    }

    private func tearDownWebView() {
        renderGeneration += 1
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            if url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https" {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
            return
        }
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "data" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    // MARK: - Mermaid Lazy Cache & Templates

    private func loadOrCacheMermaidJS() async -> String? {
        let cacheDir = AppPaths.caches().appending(path: "Mermaid", directoryHint: .isDirectory)
        let cacheFile = cacheDir.appending(path: "mermaid-\(Self.mermaidVersion).min.js")
        if let cached = try? String(contentsOf: cacheFile, encoding: .utf8), !cached.isEmpty {
            return cached
        }
        do {
            var request = URLRequest(url: Self.mermaidCDN)
            request.setValue("szcast/1.0", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await EphemeralHTTP.fetchBoundedData(
                for: request, maxBytes: 4_000_000, timeout: 15,
                allowedHostsSuffixes: ["cdn.jsdelivr.net"])
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
                return nil
            }
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try? data.write(to: cacheFile, options: .atomic)
            return text
        } catch {
            return nil
        }
    }

    private static func injectCSP(intoFullHTML html: String) -> String {
        if let headRange = html.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: "\n\(previewCSP)\n", at: headRange.upperBound)
            return copy
        }
        if let htmlRange = html.range(of: #"<html\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: "\n<head>\(previewCSP)</head>\n", at: htmlRange.upperBound)
            return copy
        }
        return "<head>\(previewCSP)</head>\n\(html)"
    }

    static func wrapHTML(_ raw: String, dark: Bool) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("<!doctype") || lower.hasPrefix("<html") {
            return injectCSP(intoFullHTML: trimmed)
        }
        let bg = dark ? "#141416" : "#ffffff"
        let fg = dark ? "#ececef" : "#18181b"
        return """
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            \(previewCSP)
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>
              :root { color-scheme: \(dark ? "dark" : "light"); }
              body {
                margin: 16px;
                background: \(bg);
                color: \(fg);
                font-family: -apple-system, BlinkMacSystemFont, sans-serif;
                line-height: 1.5;
              }
            </style>
            </head>
            <body>\(trimmed)</body>
            </html>
            """
    }

    static func wrapSVG(_ raw: String, dark: Bool) -> String {
        let bg = dark ? "#141416" : "#f7f7f8"
        let fg = dark ? "#ececef" : "#18181b"
        return """
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            \(previewCSP)
            <style>
              html, body {
                margin: 0; padding: 16px; width: 100%; min-height: 100%;
                box-sizing: border-box;
                display: flex; align-items: center; justify-content: center;
                background: \(bg); color: \(fg);
              }
              svg { max-width: 100%; max-height: 92vh; height: auto; }
            </style>
            </head>
            <body>\(raw)</body>
            </html>
            """
    }

    static func wrapMermaid(_ source: String, mermaidScript: String?, dark: Bool) -> String {
        let bg = dark ? "#141416" : "#ffffff"
        let fg = dark ? "#ececef" : "#18181b"
        let encoded = (try? String(data: JSONEncoder().encode(source), encoding: .utf8)) ?? "\"\""
        guard let mermaidScript else {
            return """
                <!DOCTYPE html>
                <html><head><meta charset="utf-8">\(previewCSP)</head>
                <body style="margin:16px;background:\(bg);color:\(fg);font-family:-apple-system,sans-serif;">
                <p style="font-size:12px;opacity:0.75;">Mermaid runtime unavailable offline (connect once to cache).</p>
                <pre style="white-space:pre-wrap;font-size:12px;">\(source.htmlEscaped)</pre>
                </body></html>
                """
        }
        return """
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            \(previewCSP)
            <style>
              html, body {
                margin: 0; padding: 16px; width: 100%; min-height: 100%;
                box-sizing: border-box; background: \(bg); color: \(fg);
                font-family: -apple-system, sans-serif;
                display: flex; align-items: center; justify-content: center;
              }
              #out svg { max-width: 100%; height: auto; }
            </style>
            </head>
            <body>
            <div id="out"></div>
            <script>\(mermaidScript)</script>
            <script>
            (async () => {
              try {
                const src = \(encoded);
                mermaid.initialize({ startOnLoad: false, theme: '\(dark ? "dark" : "default")', securityLevel: 'strict' });
                const { svg } = await mermaid.render('szm-' + Date.now(), src);
                document.getElementById('out').innerHTML = svg;
              } catch (e) {
                const pre = document.createElement('pre');
                pre.style.color = '#ef4444';
                pre.textContent = String(e);
                document.getElementById('out').appendChild(pre);
              }
            })();
            </script>
            </body>
            </html>
            """
    }
}

private extension String {
    var htmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
