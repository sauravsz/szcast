import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Circular "SHARE" Stamp Button

struct VoiceProfileShareStampButton: View {
    let action: () -> Void
    @State private var isHovered = false

    private let ringChars = Array("• SHARE • SHARE • SHARE ")

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(DashboardPalette.surfaceStrong)
                    .overlay(
                        Circle().stroke(
                            isHovered ? DashboardPalette.rausch : DashboardPalette.hairlineHover,
                            lineWidth: 1.2
                        )
                    )

                ForEach(Array(ringChars.enumerated()), id: \.offset) { idx, ch in
                    let angle = (Double(idx) / Double(ringChars.count)) * 360.0 - 90.0
                    Text(String(ch))
                        .dashboardJakartaFont(size: 5.5, weight: .bold)
                        .foregroundStyle(DashboardPalette.muted)
                        .offset(y: -20.5)
                        .rotationEffect(.degrees(angle))
                }

                Image(systemName: "square.and.arrow.up")
                    .dashboardJakartaFont(size: 13, weight: .semibold)
                    .foregroundStyle(isHovered ? DashboardPalette.rausch : DashboardPalette.ink)
            }
            .frame(width: 54, height: 54)
            .scaleEffect(isHovered ? 1.06 : 1.0)
            .shadow(color: DashboardPalette.elevationKeyShadow, radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isHovered)
        .onHover { isHovered = $0 }
        .help(String(localized: "Share your Voice Profile card"))
    }
}

// MARK: - Share Preview & PNG Export Sheet

struct DictationVoiceShareSheet: View {
    @Environment(\.dismiss) private var dismiss

    let profile: DictationVoiceProfile

    @State private var maskPersonalWords = false
    @State private var copiedImage = false
    @State private var savedURL: URL?
    @State private var saveErrorMessage: String?
    @State private var copyFeedbackTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            VoiceProfileShareCanvas(
                profile: profile,
                maskPersonalWords: maskPersonalWords
            )
            .frame(width: 620, height: 430)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(DashboardPalette.hairline, lineWidth: 1)
            )
            .shadow(color: DashboardPalette.elevationKeyShadow, radius: 12, y: 4)

            controlsFooter
        }
        .padding(18)
        .background(DashboardPalette.canvas)
        .frame(width: 656)
        .environment(\.settingsFontFamily, BundledFontCatalog.plusJakartaSans)
        .onAppear { BundledFontCatalog.registerIfNeeded() }
        .onDisappear { copyFeedbackTask?.cancel() }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Share Your Voice Profile"))
                    .dashboardJakartaFont(size: 16, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                Text(String(localized: "Export a snapshot from your local dictation report."))
                    .dashboardJakartaFont(size: 11.5)
                    .foregroundStyle(DashboardPalette.muted)
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .dashboardJakartaFont(size: 12, weight: .semibold)
                    .foregroundStyle(DashboardPalette.muted)
                    .frame(width: 28, height: 28)
                    .background(DashboardPalette.surfaceCard)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(DashboardPalette.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(String(localized: "Close"))
        }
    }

    private var controlsFooter: some View {
        HStack(spacing: 12) {
            Toggle(String(localized: "Mask personal words"), isOn: $maskPersonalWords)
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(DashboardPalette.switchTint)
                .dashboardJakartaFont(size: 12, weight: .medium)
                .foregroundStyle(DashboardPalette.body)

            Spacer()

            if let savedURL {
                Text(String(localized: "Saved \(savedURL.lastPathComponent)"))
                    .dashboardJakartaFont(size: 11)
                    .foregroundStyle(DashboardPalette.liveGreen)
            } else if let saveErrorMessage {
                Text(saveErrorMessage)
                    .dashboardJakartaFont(size: 11)
                    .foregroundStyle(DashboardPalette.errorText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(saveErrorMessage)
            }

            SharePickerAnchorButton(
                title: String(localized: "Share..."),
                itemsProvider: {
                    renderImagePair()?.nsImage.map { [$0] } ?? []
                }
            )

            DashboardSecondaryPillButton(action: savePNG) {
                Label(String(localized: "Save PNG..."), systemImage: "arrow.down.doc")
            }

            DashboardPrimaryPillButton(action: copyImageToClipboard) {
                Label(
                    copiedImage ? String(localized: "Copied Image") : String(localized: "Copy Image"),
                    systemImage: copiedImage ? "checkmark" : "doc.on.doc"
                )
            }
        }
    }

    @MainActor
    private func renderImagePair() -> (nsImage: NSImage?, pngData: Data?)? {
        let view = VoiceProfileShareCanvas(
            profile: profile,
            maskPersonalWords: maskPersonalWords
        )
        .frame(width: 620, height: 430)
        .environment(\.settingsFontFamily, BundledFontCatalog.plusJakartaSans)

        BundledFontCatalog.registerIfNeeded()
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        return (nsImage, pngData)
    }

    @MainActor
    private func copyImageToClipboard() {
        guard let pair = renderImagePair(),
              let nsImage = pair.nsImage,
              let pngData = pair.pngData
        else { return }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([nsImage])
        pasteboard.setData(pngData, forType: .png)

        withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
            copiedImage = true
        }
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) { copiedImage = false }
        }
    }

    @MainActor
    private func savePNG() {
        saveErrorMessage = nil
        guard let pair = renderImagePair(), let pngData = pair.pngData else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "szcast-voice-profile.png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try pngData.write(to: url, options: .atomic)
                    saveErrorMessage = nil
                    savedURL = url
                } catch {
                    savedURL = nil
                    saveErrorMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Standalone Share Card Canvas (rendered at 2x DPI)

private struct VoiceProfileShareCanvas: View {
    let profile: DictationVoiceProfile
    let maskPersonalWords: Bool

    private static let wordsFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(DashboardPalette.rausch)
                        .frame(width: 8, height: 8)
                    Text("szcast")
                        .dashboardJakartaFont(size: 13, weight: .bold)
                        .foregroundStyle(DashboardPalette.ink)
                    Text(String(localized: "Your Voice"))
                        .dashboardJakartaFont(size: 12, weight: .medium)
                        .foregroundStyle(DashboardPalette.muted)
                }

                Spacer()

                let wordsStr = Self.wordsFormatter.string(from: NSNumber(value: profile.wordsAtGeneration))
                    ?? "\(profile.wordsAtGeneration)"
                Text(String(localized: "\(wordsStr) dictated words"))
                    .dashboardJakartaFont(size: 10.5, weight: .semibold)
                    .foregroundStyle(DashboardPalette.muted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(DashboardPalette.surfaceCard)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(DashboardPalette.hairline, lineWidth: 1))
            }

            VoiceProfileHeroCard(
                profile: profile,
                isGenerating: false,
                maskPersonalWords: maskPersonalWords
            )

            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 10) {
                    VoiceSignalMicroCard(
                        label: String(localized: "CATCHPHRASE"),
                        value: profile.catchphrase ?? String(localized: "Still emerging"),
                        secondary: nil,
                        isPlaceholder: profile.catchphrase == nil,
                        isMasked: maskPersonalWords
                    )

                    VoiceSignalMicroCard(
                        label: String(localized: "MOST USED WORD"),
                        value: profile.mostUsedWord ?? String(localized: "Building vocabulary"),
                        secondary: nil,
                        isPlaceholder: profile.mostUsedWord == nil,
                        isMasked: maskPersonalWords
                    )

                    VoiceSignalMicroCard(
                        label: String(localized: "MOST CORRECTED WORD"),
                        value: profile.mostCorrectedWord ?? String(localized: "No edits yet"),
                        secondary: nil,
                        isPlaceholder: profile.mostCorrectedWord == nil,
                        isMasked: maskPersonalWords
                    )
                }
                .frame(maxWidth: .infinity)

                VoicePeakTimePlaceCard(profile: profile)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DashboardPalette.canvas)
    }
}

// MARK: - AppKit NSSharingServicePicker Anchor

private struct SharePickerAnchorButton: NSViewRepresentable {
    let title: String
    let itemsProvider: @MainActor () -> [Any]

    func makeCoordinator() -> Coordinator {
        Coordinator(itemsProvider: itemsProvider)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(
            title: title,
            target: context.coordinator,
            action: #selector(Coordinator.presentShareMenu(_:))
        )
        button.bezelStyle = .rounded
        button.controlSize = .regular
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        nsView.title = title
        context.coordinator.itemsProvider = itemsProvider
    }

    @MainActor
    final class Coordinator: NSObject {
        var itemsProvider: @MainActor () -> [Any]

        init(itemsProvider: @escaping @MainActor () -> [Any]) {
            self.itemsProvider = itemsProvider
        }

        @objc func presentShareMenu(_ sender: NSButton) {
            let items = itemsProvider()
            guard !items.isEmpty else { return }
            let picker = NSSharingServicePicker(items: items)
            picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}
