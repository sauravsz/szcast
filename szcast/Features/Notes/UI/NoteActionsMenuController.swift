import AppKit
import Carbon.HIToolbox
import SwiftUI

struct NoteActionMenuItem: Identifiable {
    enum Section: String, CaseIterable {
        case note
        case format
        case copyExport
        case view
        case danger

        var title: String {
            switch self {
            case .note: "Note"
            case .format: "Format"
            case .copyExport: "Copy & Export"
            case .view: "View & Settings"
            case .danger: "Danger Zone"
            }
        }
    }

    let id: String
    let title: String
    let section: Section
    let symbol: String
    let shortcut: [String]
    let isDestructive: Bool
    let perform: () -> Void
}

@Observable
@MainActor
final class NoteActionsMenuState {
    var query = "" {
        didSet { selection = 0 }
    }
    var selection = 0
    var allItems: [NoteActionMenuItem] = []
    var learningSnapshot = LearningScopeSnapshot.empty(scope: .actionMenu)
    var learningContext: LearningContext?

    var filteredItems: [NoteActionMenuItem] {
        let q = ActionMenuSearchQuery(query)
        guard !q.isEmpty else { return allItems }
        let snap = learningSnapshot
        let ctx = learningContext
        return allItems
            .compactMap { item -> (item: NoteActionMenuItem, score: Double)? in
                guard let base = q.score(item.title) else { return nil }
                let boost = snap.items.isEmpty
                    ? 0
                    : AdaptiveRanker.boost(
                        for: "notes:" + item.id, query: query, snapshot: snap, context: ctx,
                        queryMatchBoost: 1_800, frecencyScale: 450, contextScale: 240, skipScale: 1_200
                    ).total
                return (item, Double(base) + boost)
            }
            .sorted { $0.score > $1.score }
            .map(\.item)
    }

    func moveSelection(by delta: Int) {
        let items = filteredItems
        guard !items.isEmpty else {
            selection = 0
            return
        }
        selection = (selection + delta + items.count) % items.count
    }

    var selectedItem: NoteActionMenuItem? {
        let items = filteredItems
        guard items.indices.contains(selection) else { return nil }
        return items[selection]
    }
}

/// Floating searchable ⌘K Action Panel attached to the Notes window.
@MainActor
final class NoteActionsMenuWindowController: NSObject, NSWindowDelegate {
    private unowned let coordinator: NotesCoordinator
    private let state = NoteActionsMenuState()
    private var panel: NoteActionsMenuPanel?

    var isOpen: Bool { panel?.isVisible == true }

    init(coordinator: NotesCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    func toggle(under host: NSWindow, items: [NoteActionMenuItem]) {
        if isOpen {
            close(restoreParentFocus: true)
        } else {
            open(under: host, items: items)
        }
    }

    func open(under host: NSWindow, items: [NoteActionMenuItem]) {
        state.allItems = items
        state.learningSnapshot = coordinator.actionMenuSnapshot()
        state.learningContext = coordinator.currentActionMenuContext()
        state.query = ""
        state.selection = 0
        let panel = ensurePanel()
        panel.applyThemeAppearance(Theme.activePreset)
        if panel.parent !== host {
            panel.parent?.removeChildWindow(panel)
            host.addChildWindow(panel, ordered: .above)
        }
        anchor(panel, under: host)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
    }

    func close(restoreParentFocus: Bool = false) {
        guard let panel, panel.isVisible else { return }
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        InheritedKey.suppress { panel.orderOut(nil) }
        if restoreParentFocus, let parent, parent.isVisible {
            parent.makeKeyAndOrderFront(nil)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        close(restoreParentFocus: false)
    }

    private func ensurePanel() -> NoteActionsMenuPanel {
        if let panel { return panel }
        let preset = Theme.activePreset
        let root = NoteActionsMenuView(
            state: state,
            onCommit: { [weak self] item in
                self?.commit(item)
            },
            onCancel: { [weak self] in self?.close(restoreParentFocus: true) }
        )
        .environment(\.paletteThemePreset, preset)
        .environment(\.themeTokens, ThemeTokens.tokens(for: preset))
        .preferredColorScheme(ThemeAppearancePolicy.colorScheme(for: preset))
        .motionScope()
        let hosting = NSHostingView(rootView: root)
        let panel = NoteActionsMenuPanel(contentRect: NSRect(origin: .zero, size: CGSize(width: 316, height: 390)))
        panel.applyThemeAppearance(preset)
        panel.delegate = self
        panel.contentView = hosting
        panel.onNavigate = { [weak self] delta in
            self?.state.moveSelection(by: delta)
        }
        panel.onCommit = { [weak self] in
            guard let self, let item = self.state.selectedItem else { return }
            self.commit(item)
        }
        panel.onDismiss = { [weak self] in self?.close(restoreParentFocus: true) }
        self.panel = panel
        return panel
    }

    private func commit(_ item: NoteActionMenuItem) {
        let query = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        coordinator.recordActionMenuChoice(id: item.id, query: query)
        close(restoreParentFocus: false)
        item.perform()
    }

    private func anchor(_ panel: NSWindow, under host: NSWindow) {
        let size = CGSize(width: 316, height: 390)
        let hostFrame = host.frame
        var x = hostFrame.maxX - size.width - Theme.Spacing.md
        var y = hostFrame.minY + Theme.Spacing.xl + 16
        if let screen = host.screen?.visibleFrame {
            x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
            y = min(max(y, screen.minY + 8), screen.maxY - size.height - 8)
        }
        panel.setFrame(NSRect(origin: CGPoint(x: x, y: y), size: size), display: true)
    }
}

private final class NoteActionsMenuPanel: NSPanel, ThemeAppearancePanel {
    var onNavigate: ((Int) -> Void)?
    var onCommit: (() -> Void)?
    var onDismiss: (() -> Void)?

    override var canBecomeKey: Bool { !InheritedKey.isRefused }

    override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel],
        backing: NSWindow.BackingStoreType = .buffered,
        defer flag: Bool = false
    ) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        isFloatingPanel = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        applyThemeAppearance(Theme.activePreset)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "k" {
                if !event.isARepeat { onDismiss?() }
                return
            }
            let hasMarkedText = (firstResponder as? NSTextView)?.hasMarkedText() == true
            if !hasMarkedText, mods.isEmpty {
                switch Int(event.keyCode) {
                case kVK_UpArrow:
                    onNavigate?(-1)
                    return
                case kVK_DownArrow:
                    onNavigate?(1)
                    return
                case kVK_Return, kVK_ANSI_KeypadEnter:
                    if !event.isARepeat { onCommit?() }
                    return
                case kVK_Escape:
                    if !event.isARepeat { onDismiss?() }
                    return
                default:
                    break
                }
            }
        }
        super.sendEvent(event)
    }
}

private struct NoteActionsMenuView: View {
    @Bindable var state: NoteActionsMenuState
    let onCommit: (NoteActionMenuItem) -> Void
    let onCancel: () -> Void
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let items = state.filteredItems
        VStack(spacing: 0) {
            if items.isEmpty {
                Spacer()
                Text(String(localized: "No matching actions"))
                    .font(Theme.Typography.keyCap)
                    .foregroundStyle(Theme.Colors.textTertiary)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: Theme.Spacing.xxs) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                if state.query.isEmpty,
                                    index == 0 || items[index - 1].section != item.section
                                {
                                    Text(item.section.title)
                                        .font(Theme.Typography.sectionHeader)
                                        .foregroundStyle(Theme.Colors.textTertiary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, Theme.Spacing.sm)
                                        .padding(.top, index == 0 ? Theme.Spacing.xs : Theme.Spacing.sm)
                                        .padding(.bottom, 2)
                                }
                                NoteActionRow(
                                    item: item,
                                    isSelected: index == state.selection
                                ) {
                                    onCommit(item)
                                }
                                .id(index)
                            }
                        }
                        .padding(.horizontal, Theme.Spacing.xs)
                        .padding(.vertical, Theme.Spacing.xs)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: state.selection) { _, idx in
                        proxy.scrollTo(idx)
                    }
                }
            }

            Rectangle()
                .fill(Theme.Colors.separator)
                .frame(height: Theme.Size.hairline)

            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.Colors.textTertiary)
                TextField(String(localized: "Search actions…"), text: $state.query)
                    .textFieldStyle(.plain)
                    .font(Theme.Typography.rowTitle)
                    .focused($isSearchFocused)
                if !state.query.isEmpty {
                    Button {
                        state.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, Theme.Spacing.md)
            .frame(height: 36)
        }
        .background(GlassEffectView())
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.menu))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.menu)
                .strokeBorder(Theme.Colors.border, lineWidth: Theme.Size.hairline))
        .onAppear { isSearchFocused = true }
    }
}

private struct NoteActionRow: View {
    let item: NoteActionMenuItem
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: item.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(
                        item.isDestructive
                            ? Theme.Colors.destructive
                            : (isSelected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary))
                    .frame(width: 16)
                Text(item.title)
                    .font(Theme.Typography.rowTitle)
                    .foregroundStyle(item.isDestructive ? Theme.Colors.destructive : Theme.Colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    ForEach(Array(item.shortcut.enumerated()), id: \.offset) { _, key in
                        KeyCapChip(text: key, style: .outline, scale: .compact)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.sm)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.menu)
                    .fill(isSelected ? Theme.Colors.selection : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
