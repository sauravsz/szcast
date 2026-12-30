import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class WrappedWindowController: NSObject, NSWindowDelegate {
    static let shared = WrappedWindowController()

    private var window: NSWindow?
    private weak var activationPolicy: ActivationPolicy?

    func show(core: AppCore, activationPolicy: ActivationPolicy) {
        self.activationPolicy = activationPolicy
        let report = buildReport(core: core)
        let root = WrappedView(
            report: report,
            onSaveWallpaper: { [weak self, weak core] style in
                guard let self, let core else { return }
                self.saveWallpaper(report: report, style: style, core: core)
            },
            onSetDesktop: { [weak self, weak core] style in
                guard let self, let core else { return }
                self.setDesktopWallpaper(report: report, style: style, core: core)
            })
            .motionScope()

        if let window {
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = NSHostingView(rootView: root)
            if window.isMiniaturized { window.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        activationPolicy.windowWillOpen()
        let created = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false)
        created.title = String(localized: "szcast Wrapped 2026")
        created.isReleasedWhenClosed = false
        created.titlebarAppearsTransparent = true
        created.appearance = NSAppearance(named: .darkAqua)
        created.backgroundColor = NSColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 1.0)
        created.delegate = self
        created.contentView = NSHostingView(rootView: root)
        created.center()
        self.window = created
        activationPolicy.windowDidOpen(created)
        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        activationPolicy?.windowDidClose(closing)
    }

    private func buildReport(core: AppCore) -> WrappedReport {
        let dictationRecords = core.dictationCoordinator.historyStore.store
            .all(kind: .dictation, limit: 25_000)
            .map { $0.toHistoryItem() }
        var names: [String: String] = [:]
        for entry in core.appIndex.apps {
            names[entry.preferenceKey] = entry.name
        }
        return WrappedReport.build(
            year: 2026,
            dictationItems: dictationRecords,
            launcherVisits: core.launcherRanking.visits,
            launcherNames: names,
            notesCount: core.notesStore.summaries.count,
            snippetsCount: core.snippetsStore.snippets.count,
            clipboardCachedCount: core.clipboardStore.items.count)
    }

    private func renderPNG(report: WrappedReport, style: WrappedWallpaperStyle) -> Data? {
        let size = NSSize(width: 2880, height: 1800)
        let canvas = WrappedWallpaperCanvas(report: report, style: style)
            .frame(width: size.width, height: size.height)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1.0
        guard let nsImage = renderer.nsImage,
            let tiff = nsImage.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff)
        else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private func saveWallpaper(
        report: WrappedReport, style: WrappedWallpaperStyle, core: AppCore
    ) {
        guard let png = renderPNG(report: report, style: style) else {
            core.showMessage(String(localized: "Couldn’t render wallpaper"), tone: .danger)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "szcast-wrapped-\(report.year)-\(style.rawValue.lowercased()).png"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url, options: .atomic)
                core.showMessage(String(localized: "Wallpaper saved"), tone: .success)
            } catch {
                core.showMessage(error.localizedDescription, tone: .danger)
            }
        }
    }

    private func setDesktopWallpaper(
        report: WrappedReport, style: WrappedWallpaperStyle, core: AppCore
    ) {
        guard let png = renderPNG(report: report, style: style) else {
            core.showMessage(String(localized: "Couldn’t render wallpaper"), tone: .danger)
            return
        }
        let dir = AppPaths.applicationSupport().appendingPathComponent("Wallpapers", isDirectory: true)
        let url = dir.appendingPathComponent(
            "szcast-wrapped-\(report.year)-\(style.rawValue.lowercased()).png")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
            guard let screen = NSScreen.main ?? NSScreen.screens.first else {
                core.showMessage(String(localized: "No display found"), tone: .danger)
                return
            }
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
            core.showMessage(String(localized: "Desktop wallpaper updated"), tone: .success)
        } catch {
            core.showMessage(error.localizedDescription, tone: .danger)
        }
    }
}
