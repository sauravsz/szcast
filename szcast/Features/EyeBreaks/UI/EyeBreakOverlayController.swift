import AppKit
import SwiftUI

@MainActor
final class EyeBreakOverlayController {
    enum Action: Sendable { case skip, snooze, emergency }
    typealias Finish = @MainActor @Sendable (Action) -> Void

    private var panels: [NSPanel] = []
    private var backdrops: [NSVisualEffectView] = []
    private var screenObserver: NotificationToken?
    private var displayOptionsObserver: NotificationToken?
    private weak var previousApp: NSRunningApplication?

    @discardableResult
    func show(rest: EyeBreakSchedule.Rest, snoozeAllowed: Bool, finish: @escaping Finish) -> Bool {
        guard !NSScreen.screens.isEmpty else { return false }
        hide()
        let front = NSWorkspace.shared.frontmostApplication
        if front != NSRunningApplication.current {
            previousApp = front
        }
        let center = NotificationCenter.default
        let observer = center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rebuild(rest: rest, snoozeAllowed: snoozeAllowed, finish: finish)
            }
        }
        screenObserver = NotificationToken(observer, center: center)
        let displayObserver = AccessibilitySurface.observeDisplayOptions { [weak self] in
            self?.updateBackdropVisibility()
        }
        displayOptionsObserver = NotificationToken(
            displayObserver, center: NSWorkspace.shared.notificationCenter)
        rebuild(rest: rest, snoozeAllowed: snoozeAllowed, finish: finish)
        return !panels.isEmpty
    }

    func hide() {
        screenObserver = nil
        displayOptionsObserver = nil
        closePanels()
        if let app = previousApp, !app.isTerminated {
            app.activate(options: [])
        }
        previousApp = nil
    }

    private func closePanels() {
        for panel in panels { panel.close() }
        panels.removeAll()
        backdrops.removeAll()
    }

    private func updateBackdropVisibility() {
        let hidden = AccessibilitySurface.prefersOpaque
        for backdrop in backdrops { backdrop.isHidden = hidden }
    }

    private func rebuild(rest: EyeBreakSchedule.Rest, snoozeAllowed: Bool, finish: @escaping Finish) {
        closePanels()
        guard !NSScreen.screens.isEmpty else { return }
        let pointer = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let panel = EyeBreakPanel(
                contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.hasShadow = false
            panel.backgroundColor = .clear
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isExcludedFromWindowsMenu = true
            panel.setFrame(screen.frame, display: false)
            let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            container.autoresizingMask = [.width, .height]
            let backdrop = NSVisualEffectView(frame: container.bounds)
            backdrop.material = .fullScreenUI
            backdrop.blendingMode = .behindWindow
            backdrop.state = .active
            backdrop.autoresizingMask = [.width, .height]
            backdrop.isHidden = AccessibilitySurface.prefersOpaque
            let view = EyeBreakOverlay(rest: rest, snoozeAllowed: snoozeAllowed, finish: finish)
                .motionScope()
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            hosting.frame = container.bounds
            hosting.autoresizingMask = [.width, .height]
            container.addSubview(backdrop)
            container.addSubview(hosting)
            panel.contentView = container
            panel.orderFrontRegardless()
            panels.append(panel)
            backdrops.append(backdrop)
        }
        if let target = panels.first(where: { $0.frame.contains(pointer) }) ?? panels.first {
            NSApp.activate(ignoringOtherApps: true)
            target.makeKeyAndOrderFront(nil)
        }
    }
}

private final class EyeBreakPanel: NSPanel {
    override var canBecomeKey: Bool { !InheritedKey.isRefused }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private struct EyeBreakOverlay: View {
    let rest: EyeBreakSchedule.Rest
    let snoozeAllowed: Bool
    let finish: EyeBreakOverlayController.Finish
    @State private var confirming = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "eye")
                .font(.system(size: 32, weight: .light))
                .accessibilityHidden(true)
            Text("Look at something 20 feet (6 m) away.")
                .font(.title.weight(.medium))
                .multilineTextAlignment(.center)
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let left = max(0, rest.deadline - ProcessInfo.processInfo.systemUptime)
                ZStack {
                    Circle().stroke(.white.opacity(0.18), lineWidth: 3)
                    Circle().trim(from: 0, to: min(1, left / Double(rest.duration)))
                        .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(verbatim: String(Int(ceil(left))))
                        .font(.system(size: 54, weight: .light, design: .rounded).monospacedDigit())
                }
                .frame(width: 148, height: 148)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(Duration.seconds(Int(ceil(left))), format: .units(allowed: [.seconds])))
            }
            controls
                .controlSize(.large)
                .buttonStyle(.bordered)
        }
        .padding(24)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(reduceTransparency ? 1 : 0.58))
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var controls: some View {
        if rest.strict {
            if confirming {
                HStack {
                    Button("Continue Break") { confirming = false }.keyboardShortcut(.cancelAction)
                    Button("End Break", role: .destructive) { finish(.emergency) }
                }
            } else {
                Button("Emergency Exit") { confirming = true }.keyboardShortcut(.cancelAction)
            }
        } else {
            HStack {
                if snoozeAllowed {
                    Button("Snooze 5 Minutes") { finish(.snooze) }
                }
                Button("Skip") { finish(.skip) }.keyboardShortcut(.cancelAction)
            }
        }
    }
}
