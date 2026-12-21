import SwiftUI

@MainActor
enum AIModelMenu {
    struct MenuSnapshot {
        let content: PopoverMenuContent
        let snapshot: PaletteState.ModelMenuSnapshot<AIModelOption>
        let initialHighlight: Int
    }

    /// Every model configured for chat; selecting one moves this chat and the default with it.
    static func models(coordinator: AIChatCoordinator, chat: AIChatState) -> MenuSnapshot {
        let groups = coordinator.modelGroups
        let loading = coordinator.isModelCatalogLoading
        let options = groups.flatMap(\.options)
        let loadingTitle = String(localized: "Loading models…")
        let configureTitle = String(localized: "Configure AI")
        let snapshot = PaletteState.ModelMenuSnapshot(
            options: options, isLoading: loading, loadingTitle: loadingTitle,
            configureTitle: configureTitle, title: \.title)
        let initialHighlight = modelHighlight(
            in: options, loading: loading, selected: coordinator.model(for: chat))
        var items = groups.flatMap { group in
            group.options.enumerated().map { index, option in
                PopoverMenuItem(
                    title: option.title, icon: option.menuIcon,
                    sectionTitle: index == 0 ? group.title : nil
                ) {}
            }
        }
        if loading {
            items.insert(
                PopoverMenuItem(title: loadingTitle, icon: .blank, isLoading: true) {}, at: 0)
        }
        if items.isEmpty {
            items = [
                PopoverMenuItem(title: configureTitle, systemImage: "slider.horizontal.3") {}
            ]
        }
        return MenuSnapshot(
            content: PopoverMenuContent(items: items), snapshot: snapshot,
            initialHighlight: initialHighlight)
    }

    static func reasoning(coordinator: AIChatCoordinator, chat: AIChatState) -> PopoverMenuContent {
        let selected = coordinator.model(for: chat)?.effort
        return PopoverMenuContent(
            items: coordinator.reasoningEfforts(for: chat).map { effort in
                PopoverMenuItem(
                    title: effort.title, icon: .blank,
                    detail: effort.id == selected ? "✓" : nil
                ) {
                    coordinator.selectReasoningEffort(effort, in: chat)
                }
            })
    }

    /// One row per staged file, its ✕ beside the name: picking one takes that file back alone.
    static func attachments(coordinator: AIChatCoordinator, chat: AIChatState) -> PopoverMenuContent {
        var items = chat.pendingAttachments.map { attachment in
            PopoverMenuItem(
                title: attachment.name, icon: attachment.menuIcon, detail: "✕"
            ) {
                coordinator.removeAttachment(attachment.id, in: chat)
            }
        }
        if items.count > 1 {
            items.append(
                PopoverMenuItem(
                    title: String(localized: "Remove All"), systemImage: "xmark.circle",
                    startsSection: true
                ) {
                    coordinator.clearAttachments(in: chat)
                })
        }
        return PopoverMenuContent(header: String(localized: "Attached"), items: items)
    }

    static func modelHighlight(
        in options: [AIModelOption], loading: Bool, selected: AIModelSelection?
    ) -> Int {
        // With nothing to choose yet, the loading row is the only row the menu has.
        guard !options.isEmpty else { return 0 }
        let offset = loading ? 1 : 0
        let selectedIndex =
            selected.flatMap { selected in
                options.firstIndex(where: { $0.matches(selected) })
            } ?? 0
        return offset + selectedIndex
    }

    static func reasoningHighlight(coordinator: AIChatCoordinator, chat: AIChatState) -> Int {
        let selected = coordinator.model(for: chat)?.effort
        return coordinator.reasoningEfforts(for: chat).firstIndex { $0.id == selected } ?? 0
    }
}
