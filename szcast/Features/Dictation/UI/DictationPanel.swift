import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
@Observable
final class DictationDisplayState {
    enum Phase { case idle, listening, transcribing, completed, fallback }
    var phase: Phase = .listening
    var levels = [Float](repeating: 0, count: DictationSpectrum.barCount)
    var previewText: String = ""
    var isLockedHandsFree: Bool = false
    var isWhisperMode: Bool = false
    var isMicSilent: Bool = false
    var isClamshellMuffled: Bool = false
    var isMuted: Bool = false
    var isRawMode: Bool = false
    var isSpeechActive: Bool = false
    var isCompact: Bool = false
    var activeLanguageCode: String?
    var commandModeText: String?
    var fallbackText: String?
    var fallbackSubtitle: String?
    var isFallbackRedacted: Bool = false
    var onToggleMute: (() -> Void)?
    var onAccept: (() -> Void)?
    var onCancel: (() -> Void)?
    var onSelectLanguage: ((String?) -> Void)?
    var onCopyFallback: (() -> Void)?
    var onRetryPasteFallback: (() -> Void)?
}

private struct DictationProcessingWave: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()

    var body: some View {
        let isPaused = reduceMotion || !Motion.isEnabled
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: isPaused)) { timeline in
            let progress =
                timeline.date.timeIntervalSince(startedAt)
                .truncatingRemainder(dividingBy: 1.2) / 1.2
            let center = (isPaused ? 0.5 : progress) * 10 - 2
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<6, id: \.self) { index in
                    let level = Float(max(0, 1 - abs(Double(index) - center) / 2.0))
                    Capsule()
                        .fill(Color.accentColor.opacity(0.4 + 0.6 * Double(level)))
                        .frame(width: 2, height: max(3, 4 + 8 * CGFloat(level)))
                }
            }
            .frame(width: 26, height: 14)
        }
    }
}

private struct DictationPanelView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.themeTokens) private var tokens
    let state: DictationDisplayState
    @State private var isHovering = false

    private static let quickLanguages: [(title: String, settingValue: String?)] = [
        ("Automatic", nil),
        ("English", "English"),
        ("Hindi", "Hindi"),
        ("Bengali", "Bengali"),
        ("Spanish", "Spanish"),
        ("French", "French"),
        ("German", "German")
    ]

    private var dotColor: Color {
        switch state.phase {
        case .idle:
            return Theme.Colors.textSecondary
        case .listening:
            return state.isSpeechActive ? Color.accentColor : Theme.Colors.destructive
        case .transcribing:
            return Color.accentColor
        case .completed:
            return Theme.Colors.success
        case .fallback:
            return Theme.Colors.warning
        }
    }

    private var accessibilityStatusSummary: String {
        switch state.phase {
        case .idle:
            return ""
        case .listening:
            if state.isMicSilent { return String(localized: "Dictation listening, no microphone input detected") }
            return state.isLockedHandsFree
                ? String(localized: "Dictation listening hands-free")
                : String(localized: "Dictation listening")
        case .transcribing:
            return String(localized: "Transcribing speech")
        case .completed:
            return String(localized: "Dictation inserted")
        case .fallback:
            return state.fallbackSubtitle ?? String(localized: "Copied to clipboard")
        }
    }

    var body: some View {
        Group {
            if state.phase == .idle {
                EmptyView()
            } else if state.phase == .fallback {
                fallbackCardBody
            } else if state.isCompact {
                compactPillBody
            } else {
                standardPillBody
            }
        }
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityStatusSummary)
    }

    private var fallbackCardBody: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Theme.Colors.warning)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(state.fallbackSubtitle ?? String(localized: "Copied — Focus field and paste"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let text = state.fallbackText, !text.isEmpty {
                    Text(
                        state.isFallbackRedacted
                            ? String(localized: "Text hidden while Secure Input is active")
                            : text
                    )
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if let copy = state.onCopyFallback {
                    Button(action: copy) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .tooltip(String(localized: "Copy text"))
                    .accessibilityLabel(String(localized: "Copy dictated text"))
                }
                if let retryPaste = state.onRetryPasteFallback {
                    Button(action: retryPaste) {
                        Text("Paste")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.accentColor.opacity(0.22)))
                    }
                    .buttonStyle(.plain)
                    .tooltip(String(localized: "Paste into active app"))
                    .accessibilityLabel(String(localized: "Paste into focused field"))
                }
                if let dismiss = state.onCancel {
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .tooltip(String(localized: "Dismiss"), alignment: .trailing)
                    .accessibilityLabel(String(localized: "Dismiss notification"))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minWidth: 360, maxWidth: 440)
        .frame(minHeight: 52)
        .glassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    contrast == .increased ? tokens.hairlineHover : Theme.Colors.border.opacity(0.35),
                    lineWidth: contrast == .increased ? 1.5 : 0.5
                )
        )
    }

    private var compactPillBody: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .shadow(color: dotColor.opacity(0.6), radius: state.isSpeechActive ? 3 : 2)
                .accessibilityHidden(true)

            if state.phase == .completed {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.Colors.success)
            } else if state.phase == .listening {
                HStack(alignment: .center, spacing: 2) {
                    ForEach(0..<6, id: \.self) { i in
                        let level = i < state.levels.count ? state.levels[i] : 0
                        Capsule()
                            .fill(state.isSpeechActive ? Color.accentColor : Theme.Colors.textPrimary.opacity(0.75))
                            .frame(width: 2, height: max(3, CGFloat(level) * 14))
                    }
                }
                .frame(width: 26, height: 14)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: state.levels)

                if state.isLockedHandsFree || isHovering {
                    if let accept = state.onAccept {
                        Button(action: accept) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.Colors.success)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Finish dictation"))
                    }
                    if let cancel = state.onCancel {
                        Button(action: cancel) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Cancel dictation"))
                    }
                }
            } else {
                DictationProcessingWave()
                    .frame(width: 26, height: 14)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minWidth: 74, maxWidth: (state.isLockedHandsFree || isHovering) ? 120 : 88, minHeight: 34)
        .glassSurface(in: .capsule)
        .overlay(
            Capsule()
                .stroke(
                    contrast == .increased ? tokens.hairlineHover : Theme.Colors.border.opacity(0.3),
                    lineWidth: contrast == .increased ? 1.5 : 0.5
                )
        )
    }

    private var standardPillBody: some View {
        HStack(spacing: 6) {
            // Recording status dot
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .shadow(color: dotColor.opacity(0.6), radius: state.isSpeechActive ? 3.5 : 2)
                .accessibilityHidden(true)

            if state.phase == .completed {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.Colors.success)
                    .accessibilityHidden(true)
                Text("Done")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.Colors.success)
                    .lineLimit(1)
            } else if state.phase == .listening {
                // Compact Level Meter Bars (6 bars)
                HStack(alignment: .center, spacing: 2) {
                    ForEach(0..<6, id: \.self) { i in
                        let level = i < state.levels.count ? state.levels[i] : 0
                        Capsule()
                            .fill(state.isSpeechActive ? Color.accentColor : Theme.Colors.textPrimary.opacity(0.75))
                            .frame(width: 2, height: max(3, CGFloat(level) * 14))
                    }
                }
                .frame(width: 26, height: 14)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: state.levels)
                .accessibilityHidden(true)

                if state.isMicSilent {
                    HStack(spacing: 3) {
                        Image(systemName: "mic.slash.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.Colors.warning)
                        Text("No sound detected")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.Colors.warning)
                    }
                } else if state.isClamshellMuffled {
                    HStack(spacing: 3) {
                        Image(systemName: "laptopcomputer.slash")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.Colors.warning)
                        Text("Lid closed (mic muffled)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.Colors.warning)
                    }
                } else if let cmd = state.commandModeText, !cmd.isEmpty {
                    Image(systemName: "pencil.line")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("Rewrite: \(cmd)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if !state.previewText.isEmpty {
                    Text(state.previewText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(String(localized: "Live dictation preview"))
                        .accessibilityValue(state.previewText)
                } else {
                    Text(state.isWhisperMode ? "Whisper listening…" : "Listening…")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if state.isLockedHandsFree || isHovering {
                    if let toggleMute = state.onToggleMute {
                        Button(action: toggleMute) {
                            Image(systemName: state.isMuted ? "mic.slash.fill" : "mic.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(state.isMuted ? Theme.Colors.destructive : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .tooltip(
                            state.isMuted
                                ? String(localized: "Unmute Microphone")
                                : String(localized: "Mute Microphone"))
                        .accessibilityLabel(
                            state.isMuted
                                ? String(localized: "Unmute microphone")
                                : String(localized: "Mute microphone"))
                    }
                    if state.isLockedHandsFree, let onSelectLang = state.onSelectLanguage {
                        Menu {
                            ForEach(Self.quickLanguages, id: \.title) { entry in
                                Button(entry.title) {
                                    onSelectLang(entry.settingValue)
                                }
                            }
                        } label: {
                            Text(state.activeLanguageCode ?? "AUTO")
                                .font(.system(size: 8, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Theme.Colors.border.opacity(0.28)))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .tooltip(String(localized: "Switch dictation language"))
                        .accessibilityLabel(String(localized: "Switch dictation language"))
                        .accessibilityValue(state.activeLanguageCode ?? String(localized: "Automatic"))
                    }
                    if state.isLockedHandsFree, let onAccept = state.onAccept {
                        Button(action: onAccept) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.Colors.success)
                        }
                        .buttonStyle(.plain)
                        .tooltip(String(localized: "Finish & Insert"))
                        .accessibilityLabel(String(localized: "Finish dictation"))
                    }
                    if let onCancel = state.onCancel {
                        Button(action: onCancel) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .tooltip(String(localized: "Cancel Dictation (Esc)"), alignment: .trailing)
                        .accessibilityLabel(String(localized: "Cancel dictation"))
                    }
                }
                if state.isRawMode {
                    Text("RAW")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.secondary)
                }
            } else {
                DictationProcessingWave()
                    .frame(width: 26, height: 14)

                Text("Transcribing…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(
            minWidth: 160,
            maxWidth: (state.commandModeText != nil && !state.commandModeText!.isEmpty)
                ? 360
                : (state.previewText.isEmpty ? (state.isLockedHandsFree ? 250 : 192) : 360),
            minHeight: 36
        )
        .glassSurface(in: .capsule)
        .overlay(
            Capsule()
                .stroke(
                    contrast == .increased ? tokens.hairlineHover : Theme.Colors.border.opacity(0.3),
                    lineWidth: contrast == .increased ? 1.5 : 0.5
                )
        )
    }
}

private struct DictationPanelRootView: View {
    let state: DictationDisplayState
    let preset: PaletteThemePreset

    var body: some View {
        DictationPanelView(state: state)
            .motionScope()
            .environment(\.paletteThemePreset, preset)
            .environment(\.themeTokens, ThemeTokens.tokens(for: preset))
            .preferredColorScheme(ThemeAppearancePolicy.colorScheme(for: preset))
    }
}

private final class DictationPanel: NSPanel, AnimatedPanel, ThemeAppearancePanel {
    init(content: NSView) {
        super.init(
            contentRect: NSRect(origin: .zero, size: CGSize(width: 192, height: 36)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        contentView = content
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        applyThemeAppearance(Theme.activePreset)
        followMotion()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DictationPanelController {
    let state = DictationDisplayState()
    private var panel: DictationPanel?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var activePosition: DictationPillPosition = .bottomCenter
    private var activeCaretRect: CGRect?
    private var lastResizeInstant: CFAbsoluteTime = 0
    private var fallbackDismissTask: Task<Void, Never>?
    private var fallbackToken: UUID?
    var onAccept: (() -> Void)?
    var onCancel: (() -> Void)?

    /// Computes pill origin on screen across Bottom Center, Top Notch, Top Right, and Near Caret placements.
    static func frameForPill(
        size: CGSize,
        position: DictationPillPosition,
        visibleFrame: CGRect,
        fullFrame: CGRect,
        caretRect: CGRect?
    ) -> NSRect {
        let margin: CGFloat = 14
        let origin: CGPoint
        switch position {
        case .bottomCenter:
            origin = CGPoint(
                x: visibleFrame.midX - size.width / 2,
                y: visibleFrame.minY + visibleFrame.height * 0.08 - size.height / 2
            )
        case .topNotch:
            let topSafeY = min(visibleFrame.maxY - size.height - 6, fullFrame.maxY - 38 - size.height)
            origin = CGPoint(
                x: visibleFrame.midX - size.width / 2,
                y: max(visibleFrame.minY + margin, topSafeY)
            )
        case .topRight:
            origin = CGPoint(
                x: visibleFrame.maxX - size.width - 18,
                y: visibleFrame.maxY - size.height - margin
            )
        case .nearCaret:
            if let caret = caretRect, caret.height > 0 {
                let clampedX = min(
                    max(caret.minX, visibleFrame.minX + margin),
                    visibleFrame.maxX - size.width - margin
                )
                let belowY = caret.minY - size.height - 8
                let finalY = belowY >= visibleFrame.minY + margin
                    ? belowY
                    : min(visibleFrame.maxY - size.height - margin, caret.maxY + 8)
                origin = CGPoint(x: clampedX, y: finalY)
            } else {
                origin = CGPoint(
                    x: visibleFrame.midX - size.width / 2,
                    y: visibleFrame.minY + visibleFrame.height * 0.08 - size.height / 2
                )
            }
        }
        return NSRect(origin: origin, size: size)
    }

    private func ensurePanel() -> DictationPanel {
        let preset = Theme.activePreset
        let rootView = DictationPanelRootView(state: state, preset: preset)
        if let panel {
            panel.applyThemeAppearance(preset)
            (panel.contentView as? NSHostingView<DictationPanelRootView>)?.rootView = rootView
            return panel
        }
        let panel = DictationPanel(content: NSHostingView(rootView: rootView))
        panel.applyThemeAppearance(preset)
        self.panel = panel
        return panel
    }

    private func measuredHeight(in panel: DictationPanel, minHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        panel.contentView?.layoutSubtreeIfNeeded()
        let fitted = ceil(panel.contentView?.fittingSize.height ?? minHeight)
        return min(maxHeight, max(minHeight, fitted))
    }

    func show(
        position: DictationPillPosition = .bottomCenter,
        compact: Bool = false,
        caretRect: CGRect? = nil,
        activeLanguage: String? = nil
    ) {
        fallbackDismissTask?.cancel()
        fallbackDismissTask = nil
        let screen = NSScreen.underCursor ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        activePosition = position
        activeCaretRect = caretRect
        let panel = ensurePanel()
        state.isCompact = compact
        state.activeLanguageCode = DictationLanguage.isoCode(for: activeLanguage)?.uppercased()
        clearFallback()
        state.isSpeechActive = false
        state.phase = .listening
        state.levels = [Float](repeating: 0, count: DictationSpectrum.barCount)
        state.previewText = ""
        state.isMicSilent = false
        state.isClamshellMuffled = false
        let isCommand = state.commandModeText != nil && !(state.commandModeText?.isEmpty ?? true)
        let pillWidth: CGFloat
        if compact {
            pillWidth = state.isLockedHandsFree ? 116 : 84
        } else if isCommand {
            pillWidth = min(360, max(240, CGFloat((state.commandModeText?.count ?? 0) * 7 + 110)))
        } else {
            pillWidth = state.isLockedHandsFree ? 248 : 192
        }
        let minHeight: CGFloat = compact ? 34 : 36
        let maxHeight: CGFloat = compact ? 48 : 56
        let pillSize = CGSize(
            width: pillWidth,
            height: measuredHeight(in: panel, minHeight: minHeight, maxHeight: maxHeight)
        )
        panel.setFrame(
            Self.frameForPill(
                size: pillSize,
                position: position,
                visibleFrame: screen.visibleFrame,
                fullFrame: screen.frame,
                caretRect: caretRect
            ),
            display: true
        )
        panel.orderFrontRegardless()

        installEscapeMonitors()
    }

    func updatePreviewText(_ text: String) {
        state.previewText = text
        guard !state.isCompact, let panel,
            let screen = panel.screen ?? NSScreen.underCursor ?? NSScreen.main ?? NSScreen.screens.first
        else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let isCommand = state.commandModeText != nil && !(state.commandModeText?.isEmpty ?? true)
        let targetWidth: CGFloat
        if isCommand {
            targetWidth = min(360, max(240, CGFloat((state.commandModeText?.count ?? 0) * 7 + 110)))
        } else if text.isEmpty {
            targetWidth = state.isLockedHandsFree ? 248 : 192
        } else {
            targetWidth = min(360, max(192, CGFloat(text.count * 7 + (state.isLockedHandsFree ? 120 : 85))))
        }
        let targetHeight = measuredHeight(in: panel, minHeight: 36, maxHeight: 56)
        let diff = abs(panel.frame.width - targetWidth)
        let heightDiff = abs(panel.frame.height - targetHeight)
        guard diff > 8 || heightDiff > 1 else { return }
        guard now - lastResizeInstant >= 0.14 || diff >= 28 || heightDiff > 1 || text.isEmpty else { return }
        lastResizeInstant = now

        let newFrame = Self.frameForPill(
            size: CGSize(width: targetWidth, height: targetHeight),
            position: activePosition,
            visibleFrame: screen.visibleFrame,
            fullFrame: screen.frame,
            caretRect: activeCaretRect
        )
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Motion.duration(0.12)
        if duration == 0 {
            panel.setFrame(newFrame, display: true)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(newFrame, display: true)
            }
        }
    }

    @discardableResult
    func showFallbackCard(
        text: String,
        subtitle: String,
        isSecureInput: Bool = false,
        onCopy: (() -> Void)? = nil,
        onRetryPaste: (() -> Void)? = nil
    ) -> UUID? {
        fallbackDismissTask?.cancel()
        fallbackDismissTask = nil
        // Clear any previous card's handlers atomically so a replacement card never inherits stale closures.
        state.onCopyFallback = nil
        state.onRetryPasteFallback = nil
        let screen = NSScreen.underCursor ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else {
            clearFallback()
            return nil
        }
        let token = UUID()
        fallbackToken = token
        let panel = ensurePanel()
        state.fallbackText = text
        state.fallbackSubtitle = subtitle
        state.isFallbackRedacted = isSecureInput
        state.onCopyFallback = onCopy
        state.onRetryPasteFallback = onRetryPaste
        state.phase = .fallback
        let cardHeight = measuredHeight(in: panel, minHeight: 52, maxHeight: 96)
        let cardFrame = Self.frameForPill(
            size: CGSize(width: 360, height: cardHeight),
            position: activePosition,
            visibleFrame: screen.visibleFrame,
            fullFrame: screen.frame,
            caretRect: activeCaretRect
        )
        panel.setFrame(cardFrame, display: true)
        panel.orderFrontRegardless()
        installEscapeMonitors()

        fallbackDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4.5))
            guard let self, !Task.isCancelled,
                  self.fallbackToken == token,
                  self.state.phase == .fallback
            else { return }
            self.close()
        }
        return token
    }

    func showSuccessAndClose() {
        fallbackDismissTask?.cancel()
        clearFallback()
        state.phase = .completed
        fallbackDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled, self.state.phase == .completed else { return }
            self.close()
        }
    }

    private func clearFallback() {
        fallbackToken = nil
        state.fallbackText = nil
        state.fallbackSubtitle = nil
        state.isFallbackRedacted = false
        state.onCopyFallback = nil
        state.onRetryPasteFallback = nil
    }

    func close() {
        fallbackDismissTask?.cancel()
        fallbackDismissTask = nil
        clearFallback()
        state.onCancel = nil
        if state.phase == .fallback { state.phase = .idle }
        removeEscapeMonitors()
        panel?.orderOut(nil)
        panel = nil
    }

    private nonisolated static func isBareEscape(_ event: NSEvent) -> Bool {
        event.keyCode == UInt16(kVK_Escape)
            && !event.isARepeat
            && event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
    }

    private func installEscapeMonitors() {
        if globalEventMonitor == nil {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard Self.isBareEscape(event) else { return }
                Task { @MainActor [weak self] in
                    self?.onCancel?()
                }
            }
        }
        if localEventMonitor == nil {
            localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard Self.isBareEscape(event),
                      (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true,
                      let onCancel = self?.onCancel
                else { return event }
                onCancel()
                return nil
            }
        }
    }

    private func removeEscapeMonitors() {
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }
}
