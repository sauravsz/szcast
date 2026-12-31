import SwiftUI

/// Quick AI: one palette screen whose search field is the composer.
struct AIScreen: PaletteScreen {
    let vm: PaletteState
    let metrics: InterfaceMetrics
    let chat: QuickAIState
    let coordinator: QuickAICoordinator
    /// The staged files' menu is the palette's to hang, like every other header menu.
    let openAttachments: () -> Void

    struct Row: Identifiable {
        let id = "ai-chat"
    }

    let rows = [Row()]

    var primaryActionTitle: String {
        chat.isStreaming ? String(localized: "Stop") : String(localized: "Send")
    }

    func actions(at selection: Int) -> PopoverMenuContent? {
        var items: [PopoverMenuItem] = []
        if chat.isStreaming {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Stop Response"), systemImage: "stop.fill", shortcut: "⌘."
                ) {
                    coordinator.stopResponse()
                })
        }
        items.append(
            PopoverMenuItem(
                title: String(localized: "New Chat"), systemImage: "plus.bubble", shortcut: "⌘N"
            ) {
                coordinator.startNewChat()
            })
        if canRegenerate {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Regenerate Response"), systemImage: "arrow.clockwise",
                    shortcut: "⌘R"
                ) {
                    coordinator.regenerate()
                })
        }
        if chat.lastAssistantText != nil {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Copy Last Response"), systemImage: "doc.on.doc",
                    startsSection: true,
                    shortcut: "⇧⌘C"
                ) {
                    coordinator.copyLastResponse()
                })
        }
        if chat.stagedSelection != nil {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Remove Selected Text"), systemImage: "xmark.circle",
                    startsSection: chat.lastAssistantText == nil
                ) {
                    coordinator.removeSelectedText()
                })
        }
        if !chat.pendingAttachments.isEmpty {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Remove Attachments"), systemImage: "paperclip"
                ) {
                    coordinator.clearAttachments()
                })
        }
        items.append(
            PopoverMenuItem(
                title: String(localized: "AI Settings"), systemImage: "slider.horizontal.3",
                startsSection: true,
                shortcut: "⌥⌘,"
            ) {
                coordinator.showSettings()
            })
        return PopoverMenuContent(header: String(localized: "Quick AI"), items: items)
    }

    func activate(at selection: Int) {
        if chat.isStreaming {
            coordinator.stopResponse()
        } else if coordinator.send(vm.query) {
            vm.query = ""
        }
    }

    func secondary(at selection: Int) -> Bool { false }

    func perform(_ shortcut: PaletteShortcut, at selection: Int) -> Bool {
        switch shortcut {
        case .newItem: coordinator.startNewChat()
        case .restart where canRegenerate: coordinator.regenerate()
        case .copyFile where chat.lastAssistantText != nil: coordinator.copyLastResponse()
        case .stop where chat.isStreaming: coordinator.stopResponse()
        case .settings: coordinator.showSettings()
        default: return false
        }
        return true
    }

    private var canRegenerate: Bool {
        !chat.isStreaming && chat.session.messages.last?.role == .assistant
    }

    func headerAccessory(
        at selection: Int, focus: FocusState<String?>.Binding
    ) -> PaletteHeaderAccessory? {
        let attachments = chat.pendingAttachments
        guard !attachments.isEmpty else { return nil }
        let width = AttachmentsPill.width(for: attachments, metrics)
        return PaletteHeaderAccessory(
            width: width + metrics.spacing.md,
            fieldNames: [], firstIncompleteField: nil,
            view: AnyView(
                AttachmentsPill(attachments: attachments, onOpen: openAttachments)
                    .padding(.leading, metrics.spacing.md)))
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(
            QuickAIConversationView(
                chat: chat,
                availability: { coordinator.availability() },
                onConfigure: coordinator.showSettings,
                onAppear: coordinator.prepareForChat))
    }
}

private struct QuickAIConversationView: View {
    @Environment(\.metrics) private var metrics
    let chat: QuickAIState
    let availability: () -> String?
    let onConfigure: () -> Void
    let onAppear: () -> Void

    var body: some View {
        Group {
            if chat.session.messages.isEmpty {
                let unavailability = availability()
                AIEmptyState(
                    message: chat.notice ?? unavailability,
                    canConfigure: chat.notice != nil || unavailability != nil,
                    onConfigure: onConfigure)
            } else {
                ChatTranscriptView(
                    messages: chat.session.messages,
                    status: chat.liveStatus,
                    usage: chat.usage,
                    surface: .palette
                )
                .id(chat.session.id)
                .environment(\.chatExpandsReasoning, false)
                .environment(\.chatTypography, ChatTypography(
                    baseSize: 13,
                    fontFamily: BundledFontDefaults.family,
                    codeFontFamily: "",
                    scale: metrics.scale
                ))
            }
        }
        .onAppear(perform: onAppear)
    }
}

private struct AttachmentsPill: View {
    @Environment(\.metrics) private var metrics
    let attachments: [ChatAttachment]
    let onOpen: () -> Void

    private static func labelText(for attachments: [ChatAttachment]) -> String? {
        if attachments.count > 1 { return "+\(attachments.count - 1)" }
        if attachments.count == 1, attachments[0].isSelection {
            return String(localized: "Selected Text")
        }
        return nil
    }

    private static func tooltipText(for attachments: [ChatAttachment]) -> String {
        attachments.map { attachment in
            if let text = attachment.selectionText {
                let preview = String(text.prefix(240))
                let suffix = text.count > 240 ? "…" : ""
                return "\(attachment.name)\n\n\(preview)\(suffix)"
            }
            return attachment.name
        }.joined(separator: "\n")
    }

    static func width(for attachments: [ChatAttachment], _ metrics: InterfaceMetrics) -> CGFloat {
        let pill = metrics.size.chatAttachmentInset * 2 + metrics.size.chatAttachmentThumb
        guard let label = labelText(for: attachments) else { return pill }
        let text = ceil(
            (label as NSString).size(withAttributes: [.font: metrics.typography.chipNSFont]).width)
        return pill + metrics.spacing.xs + text + metrics.spacing.xs + 2
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: metrics.spacing.xs) {
                if let newest = attachments.last { AttachmentGlyph(attachment: newest) }
                if let label = Self.labelText(for: attachments) {
                    Text(label)
                        .font(metrics.typography.chip)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                        .padding(.trailing, metrics.spacing.xs)
                }
            }
            .padding(metrics.size.chatAttachmentInset)
            .background(
                RoundedRectangle(cornerRadius: metrics.radius.attachmentChip, style: .continuous)
                    .fill(Theme.Colors.controlSurface)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tooltip(Self.tooltipText(for: attachments), edge: .bottom)
        .accessibilityLabel(
            attachments.count == 1
                ? "Attached \(attachments[0].name)" : "\(attachments.count) files attached")
    }
}

private struct AttachmentGlyph: View {
    @Environment(\.metrics) private var metrics
    let attachment: ChatAttachment

    var body: some View {
        Image(systemName: attachment.glyph)
            .font(metrics.typography.chip)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Theme.Colors.textSecondary)
            .frame(width: metrics.size.chatAttachmentThumb, height: metrics.size.chatAttachmentThumb)
    }
}

extension ChatAttachment {
    var glyph: String {
        if isSelection { return "text.quote" }
        switch kind {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .wordDocument: return "doc.text"
        case .epub: return "book"
        case .text: return "doc.plaintext"
        }
    }

    var menuIcon: PopoverMenuIcon {
        guard case .image = kind, let preview else { return .symbol(glyph) }
        return .thumbnail(id: id, data: preview)
    }
}

struct AIModelButton: View {
    let title: String
    let icon: PopoverMenuIcon
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        HeaderMenuButton(
            title: title,
            icon: icon,
            isOpen: isOpen,
            help: String(localized: "Switch AI model  ⌘P"),
            action: action
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}
