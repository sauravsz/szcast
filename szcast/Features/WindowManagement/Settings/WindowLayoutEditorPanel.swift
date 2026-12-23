import AppKit
import SwiftUI

/// Identifies the editor to present; nil is "new", and the UUID keeps two opens distinct.
struct WindowLayoutEditRequest: Identifiable {
    let id = UUID()
    var layout: WindowLayout?
    /// Set by capture, so the panel says what it is showing.
    var isCapture = false
}

struct WindowLayoutEditorPanel: View {
    let request: WindowLayoutEditRequest

    @Environment(\.settingsEditorDismiss) private var dismiss
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var draft: WindowLayoutDraft
    @State private var screens: [WindowLayoutScreen]
    @State private var errorMessage: String?

    init(request: WindowLayoutEditRequest) {
        self.request = request
        let connected = Self.connectedScreens()
        _screens = State(initialValue: connected)
        _draft = State(
            initialValue: WindowLayoutDraft(
                layout: request.layout, isCapture: request.isCapture,
                displays: connected.map(\.display)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                previewColumn
                DashboardDivider()
                WindowLayoutInspector(draft: draft, displays: screens.map(\.display))
                    .frame(width: Theme.Size.layoutInspectorColumn)
            }
            // Stated, never intrinsic: a panel that grew as fields appeared would jump.
            .frame(height: Theme.Size.layoutEditorSheet.height)
            DashboardDivider()
            footer
        }
        .frame(width: Theme.Size.layoutEditorSheet.width)
        .settingsEditorPanelSurface()
        .task {
            // A display can be unplugged mid-edit; the canvas must not draw geometry that is gone.
            for await _ in NotificationCenter.default.notifications(
                named: NSApplication.didChangeScreenParametersNotification)
            {
                screens = Self.connectedScreens()
            }
        }
    }

    private var previewColumn: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            Text(title)
                .dashboardFont(size: 20, weight: .semibold)
                .tracking(-0.18)
                .foregroundStyle(DashboardPalette.ink)
            WindowLayoutPreview(draft: draft, screens: screens, gap: previewGap)
        }
        .padding(Theme.Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private static func connectedScreens() -> [WindowLayoutScreen] {
        AXScreens.layoutScreens(geometry: AXGeometry(screens: NSScreen.screens))
    }

    private var title: String {
        if request.isCapture { return String(localized: "Capture Window Layout") }
        return request.layout == nil
            ? String(localized: "New Window Layout") : String(localized: "Edit Window Layout")
    }

    private var previewGap: CGFloat {
        draft.usesPreferredGap ? CGFloat(settings.windowGap) : 0
    }

    /// The error sits here rather than above the footer, so reporting one cannot resize the panel.
    private var footer: some View {
        HStack(spacing: Theme.Spacing.xl) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.errorText)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Cancel") { dismiss() }
                .buttonStyle(.brandSecondary)
                .keyboardShortcut(.cancelAction)
            Button(action: save) {
                HStack(spacing: Theme.Spacing.sm) {
                    Text("Save")
                    HStack(spacing: Theme.Spacing.xxs) {
                        KeyCapChip(text: "⌘", scale: .compact)
                        KeyCapChip(text: "↵", scale: .compact)
                    }
                }
            }
            .buttonStyle(.brandPrimary)
            // Not `.defaultAction`: plain ↵ belongs to whichever field has focus.
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!draft.canSave)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func save() {
        guard draft.canSave else { return }
        let value = draft.layout()
        do {
            if draft.existingID == nil || core.windowLayouts.layout(id: value.id) == nil {
                try core.windowLayoutCoordinator.addWindowLayout(value)
            } else {
                try core.windowLayoutCoordinator.updateWindowLayout(value)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
