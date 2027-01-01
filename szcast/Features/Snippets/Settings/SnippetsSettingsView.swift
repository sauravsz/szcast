import SwiftUI

private enum SnippetCollectionSelection: Hashable {
    case all
    case root
    case folder(String)

    var folderPath: String? {
        if case let .folder(path) = self { return path }
        return nil
    }
}

private enum SnippetsPaneSection: Hashable {
    case library
    case settings
}

private enum PendingSnippetAction {
    case select(StoredSnippet)
    case newSnippet(folder: String?)
    case duplicate(StoredSnippet)
}

private struct SnippetFolderCounts {
    let all: Int
    let unfiled: Int
    let directByPath: [String: Int]
}

struct SnippetsSettingsView: View {
    @Binding var draft: SnippetEditorSession?
    @Environment(AppCore.self) private var core
    @Environment(SnippetCoordinator.self) private var coordinator
    @Environment(SnippetsStore.self) private var snippetsStore
    @Environment(AppSettings.self) private var settings
    @Environment(SettingsNavigationState.self) private var navigation

    @State private var section: SnippetsPaneSection = .library
    @State private var selection: SnippetCollectionSelection = .all
    @State private var selectedID: StoredSnippet.ID?
    @State private var filterText = ""
    @State private var collapsedFolders: Set<String> = []
    @State private var pendingAction: PendingSnippetAction?
    @State private var confirmingDiscard = false
    @AppStorage("snippets.foldersPaneWidth") private var foldersPaneWidth: Double = 192
    @AppStorage("snippets.listPaneWidth") private var listPaneWidth: Double = 256

    private enum PaneMetrics {
        static let defaultFoldersWidth: Double = 192
        static let defaultListWidth: Double = 256
        static let minFoldersWidth: CGFloat = 136
        static let maxFoldersWidth: CGFloat = 340
        static let minListWidth: CGFloat = 176
        static let maxListWidth: CGFloat = 460
        static let minEditorWidth: CGFloat = 260
    }

    private var knownFolderPaths: Set<String> {
        Set(snippetsStore.folders.map(\.path))
    }

    private var folderCounts: SnippetFolderCounts {
        var unfiled = 0
        var direct: [String: Int] = [:]
        for record in snippetsStore.snippets {
            if let folder = record.snippet.folder, knownFolderPaths.contains(folder) {
                direct[folder, default: 0] += 1
            } else {
                unfiled += 1
            }
        }
        return SnippetFolderCounts(all: snippetsStore.snippets.count, unfiled: unfiled, directByPath: direct)
    }

    private var parentFolderPaths: Set<String> {
        Set(snippetsStore.folders.compactMap(\.parentPath))
    }

    private var allFoldersOrdered: [SnippetFolder] {
        var result: [SnippetFolder] = []
        func appendChildren(of parent: String?) {
            for child in snippetsStore.childFolders(in: parent, includeDisabled: true) {
                result.append(child)
                appendChildren(of: child.path)
            }
        }
        appendChildren(of: nil)
        return result
    }

    private var visibleFolders: [SnippetFolder] {
        var result: [SnippetFolder] = []
        func appendChildren(of parent: String?) {
            for child in snippetsStore.childFolders(in: parent, includeDisabled: true) {
                result.append(child)
                if !collapsedFolders.contains(child.path) {
                    appendChildren(of: child.path)
                }
            }
        }
        appendChildren(of: nil)
        return result
    }

    private var unfiledSnippets: [StoredSnippet] {
        snippetsStore.snippets.filter { record in
            guard let folder = record.snippet.folder else { return true }
            return !knownFolderPaths.contains(folder)
        }.sorted(by: nameOrder)
    }

    private var collectionSnippets: [StoredSnippet] {
        switch selection {
        case .all: return snippetsStore.snippets.sorted(by: nameOrder)
        case .root: return unfiledSnippets
        case .folder(let path): return snippetsStore.directSnippets(in: path, includeDisabled: true).sorted(by: nameOrder)
        }
    }

    private var displayedSnippets: [StoredSnippet] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return collectionSnippets }
        return collectionSnippets.filter { record in
            let keyword = snippetsStore.effectiveKeyword(for: record) ?? record.snippet.keyword ?? ""
            let folder = record.snippet.folder ?? ""
            return record.snippet.name.localizedCaseInsensitiveContains(query)
                || keyword.localizedCaseInsensitiveContains(query)
                || record.snippet.text.localizedCaseInsensitiveContains(query)
                || record.fileURL.lastPathComponent.localizedCaseInsensitiveContains(query)
                || folder.localizedCaseInsensitiveContains(query)
        }
    }

    private var currentCollectionTitle: String {
        switch selection {
        case .all: return String(localized: "All Snippets")
        case .root: return String(localized: "Unfiled")
        case .folder(let path): return SnippetFolderPath.name(of: path)
        }
    }

    private func nameOrder(_ lhs: StoredSnippet, _ rhs: StoredSnippet) -> Bool {
        lhs.snippet.name.localizedCaseInsensitiveCompare(rhs.snippet.name) == .orderedAscending
    }

    private func isDraftDirty(_ session: SnippetEditorSession?) -> Bool {
        guard let session else { return false }
        if let record = session.record {
            return session.snippet != record.snippet
        }
        return !session.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !session.text.isEmpty
            || !session.keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !session.icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(DashboardPalette.hairlineSoft).frame(height: 1)
            statusStrips

            Group {
                switch section {
                case .library: libraryWorkspace
                case .settings: SnippetsSettingsOptionsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(DashboardPalette.canvas)
        .onAppear {
            if let draft {
                selectedID = draft.record?.id
            } else if navigation.scrollRequest == nil, let first = displayedSnippets.first {
                selectedID = first.id
                draft = SnippetEditorSession(record: first)
            }
        }
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            handleScrollRequest(request)
        }
        .onChange(of: snippetsStore.folders) { _, _ in
            guard let path = selection.folderPath, snippetsStore.folder(at: path) == nil else { return }
            if let parent = SnippetFolderPath.parent(of: path), snippetsStore.folder(at: parent) != nil {
                selection = .folder(parent)
            } else {
                selection = .all
            }
        }
        .onChange(of: snippetsStore.snippets) { _, records in
            guard let selectedID, !records.contains(where: { $0.id == selectedID }) else { return }
            self.selectedID = nil
            if draft?.record?.id == selectedID { draft = nil }
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $confirmingDiscard) {
            Button("Discard", role: .destructive) {
                if let pendingAction { applyAction(pendingAction) }
                pendingAction = nil
            }
            Button("Keep Editing", role: .cancel) { pendingAction = nil }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Snippets")
                        .dashboardFont(size: 22, weight: .medium)
                        .tracking(-0.44)
                        .foregroundStyle(DashboardPalette.ink)
                    if section == .library {
                        Text("\(snippetsStore.snippets.count)")
                            .dashboardFont(size: 12, weight: .medium)
                            .monospacedDigit()
                            .foregroundStyle(DashboardPalette.muted)
                    }
                }
                Spacer(minLength: 12)
                if section == .library {
                    Button { requestAction(.newSnippet(folder: selection.folderPath)) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                            SettingsRowTitle(.snippetsLibrary, "New Snippet")
                        }
                    }
                    .buttonStyle(.brandPrimary(compact: true))
                    .keyboardShortcut("n", modifiers: .command)
                }
            }

            HStack(spacing: 20) {
                DashboardUnderlineTab(title: String(localized: "Library"), isSelected: section == .library) {
                    section = .library
                }
                DashboardUnderlineTab(title: String(localized: "Settings"), isSelected: section == .settings) {
                    section = .settings
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    @ViewBuilder
    private var statusStrips: some View {
        if !settings.snippetsEnabled {
            SnippetStatusStrip(
                icon: "pause.circle",
                tint: DashboardPalette.muted,
                title: String(localized: "Snippets are turned off"),
                message: String(
                    localized: "Browse your library here. Turn Snippets on to save changes or expand keywords."
                ),
                actionTitle: String(localized: "Turn On"),
                action: { coordinator.setSnippetsEnabled(true) }
            )
        } else if core.snippetListener.status == .needsAccessibility {
            SnippetStatusStrip(
                icon: "exclamationmark.triangle.fill",
                tint: DashboardPalette.errorText,
                title: String(localized: "Keyword expansion needs Accessibility access"),
                message: String(localized: "Launcher search still works."),
                actionTitle: String(localized: "Grant Access…"),
                action: { Permissions.openAccessibilitySettings() }
            )
        }

        if case .failed(let message) = snippetsStore.state {
            SnippetStatusStrip(
                icon: "exclamationmark.triangle", tint: DashboardPalette.rawAmber,
                title: String(localized: "Couldn’t load the snippet library"), message: message,
                actionTitle: String(localized: "Retry"), action: snippetsStore.retry
            )
        }

        if !snippetsStore.issues.isEmpty {
            SnippetStatusStrip(
                icon: "exclamationmark.triangle", tint: DashboardPalette.rawAmber,
                title: snippetIssueTitle, message: snippetIssueMessage,
                actionTitle: String(localized: "Retry"), action: snippetsStore.retry
            )
        }

        if let operationError = snippetsStore.operationError {
            SnippetStatusStrip(
                icon: "exclamationmark.triangle", tint: DashboardPalette.errorText,
                title: String(localized: "The snippet operation failed"), message: operationError,
                actionTitle: nil, action: nil
            )
        }
    }

    private var libraryWorkspace: some View {
        let counts = folderCounts
        let records = displayedSnippets
        let activeFolder = selection.folderPath.flatMap { snippetsStore.folder(at: $0) }
        return GeometryReader { proxy in
            let available = max(0, proxy.size.width - 2)
            let maxFoldersNow = min(
                PaneMetrics.maxFoldersWidth,
                max(PaneMetrics.minFoldersWidth, available - PaneMetrics.minListWidth - PaneMetrics.minEditorWidth)
            )
            let clampedFolders = min(max(CGFloat(foldersPaneWidth), PaneMetrics.minFoldersWidth), maxFoldersNow)
            let maxListNow = min(
                PaneMetrics.maxListWidth,
                max(PaneMetrics.minListWidth, available - clampedFolders - PaneMetrics.minEditorWidth)
            )
            let clampedList = min(max(CGFloat(listPaneWidth), PaneMetrics.minListWidth), maxListNow)

            HStack(spacing: 0) {
                SnippetFoldersPane(
                    selection: $selection,
                    counts: counts,
                    folders: visibleFolders,
                    parentPaths: parentFolderPaths,
                    collapsedFolders: $collapsedFolders,
                    onCreateFolder: { createFolder(in: $0) },
                    onNewSnippet: { requestAction(.newSnippet(folder: $0)) }
                )
                .frame(width: clampedFolders)

                SnippetPaneResizeHandle(
                    label: String(localized: "Resize folders pane"),
                    currentWidth: clampedFolders,
                    range: PaneMetrics.minFoldersWidth...maxFoldersNow,
                    onChange: { foldersPaneWidth = Double($0) },
                    onReset: { foldersPaneWidth = PaneMetrics.defaultFoldersWidth }
                )
                .zIndex(2)

                SnippetListPane(
                    collectionTitle: currentCollectionTitle,
                    records: records,
                    selectedID: selectedID,
                    filterText: $filterText,
                    showsFolderLabel: selection == .all,
                    activeFolder: activeFolder,
                    orderedFolders: allFoldersOrdered,
                    onSelect: { requestAction(.select($0)) },
                    onNewSnippet: { requestAction(.newSnippet(folder: selection.folderPath)) },
                    onCreateFolder: { createFolder(in: $0) },
                    onDuplicate: { requestAction(.duplicate($0)) }
                )
                .frame(width: clampedList)

                SnippetPaneResizeHandle(
                    label: String(localized: "Resize snippets list pane"),
                    currentWidth: clampedList,
                    range: PaneMetrics.minListWidth...maxListNow,
                    onChange: { listPaneWidth = Double($0) },
                    onReset: { listPaneWidth = PaneMetrics.defaultListWidth }
                )
                .zIndex(2)

                Group {
                    if let draft {
                        SnippetDetailEditorPane(
                            editor: draft,
                            folders: allFoldersOrdered,
                            isDirty: isDraftDirty(draft),
                            snippetsEnabled: settings.snippetsEnabled,
                            onSaved: { saved in
                                filterText = ""
                                selection = saved.snippet.folder.map(SnippetCollectionSelection.folder) ?? .root
                                selectedID = saved.id
                                self.draft = SnippetEditorSession(record: saved)
                            },
                            onCancelOrRevert: {
                                if let record = draft.record {
                                    self.draft = SnippetEditorSession(record: record)
                                } else if let first = displayedSnippets.first {
                                    selectedID = first.id
                                    self.draft = SnippetEditorSession(record: first)
                                } else {
                                    selectedID = nil
                                    self.draft = nil
                                }
                            },
                            onDuplicate: { requestAction(.duplicate($0)) },
                            onReveal: { coordinator.showSnippetInFinder($0) },
                            onDelete: { record in Task { await coordinator.deleteSnippet(id: record.id) } }
                        )
                        .id(draft.record?.id ?? "new-snippet")
                    } else {
                        SnippetEditorEmptyState { requestAction(.newSnippet(folder: selection.folderPath)) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func requestAction(_ action: PendingSnippetAction) {
        if case .select(let record) = action, draft?.record?.id == record.id {
            selectedID = record.id
            return
        }
        if isDraftDirty(draft) {
            pendingAction = action
            confirmingDiscard = true
        } else {
            applyAction(action)
        }
    }

    private func applyAction(_ action: PendingSnippetAction) {
        switch action {
        case .select(let record):
            selectedID = record.id
            draft = SnippetEditorSession(record: record)
        case .newSnippet(let folder):
            selectedID = nil
            let session = SnippetEditorSession(record: nil)
            session.folder = folder ?? ""
            draft = session
        case .duplicate(let record):
            selectedID = nil
            let copy = SnippetEditorSession(record: nil)
            copy.name = String(localized: "\(record.snippet.name) (Copy)")
            copy.text = record.snippet.text
            copy.folder = record.snippet.folder ?? ""
            copy.icon = record.snippet.icon ?? ""
            copy.isEnabled = record.snippet.isEnabled
            copy.showsConfirmation = record.snippet.showsConfirmation
            draft = copy
        }
    }

    private func createFolder(in parent: String?) {
        Task {
            if let created = await coordinator.createFolder(parentPath: parent) {
                if let parent { collapsedFolders.remove(parent) }
                selection = .folder(created.path)
            }
        }
    }

    private func handleScrollRequest(_ request: SettingsScrollRequest?) {
        guard let request else { return }
        switch request.target {
        case .section(.snippetsSnippets), .row(.snippetsSnippets, _),
             .section(.snippetsCommands), .row(.snippetsCommands, _),
             .row(.snippetsLibrary, "Snippets Folder"):
            section = .settings
        case .row(.snippetsLibrary, "New Snippet"):
            section = .library
            requestAction(.newSnippet(folder: selection.folderPath))
        case .row(.snippetsLibrary, let name):
            section = .library
            if !collectionSnippets.contains(where: { $0.snippet.name == name }) { selection = .all }
            if !displayedSnippets.contains(where: { $0.snippet.name == name }), !filterText.isEmpty {
                filterText = ""
            }
            if let match = snippetsStore.snippets.first(where: { $0.snippet.name == name }) {
                requestAction(.select(match))
            }
        default:
            break
        }
    }

    private var snippetIssueTitle: String {
        String(localized: "\(snippetsStore.issues.count) snippet files couldn’t be loaded")
    }

    private var snippetIssueMessage: String {
        let first = snippetsStore.issues[0]
        if snippetsStore.issues.count == 1 { return "\(first.fileURL.lastPathComponent): \(first.message)" }
        let remaining = snippetsStore.issues.count - 1
        return String(localized: "\(first.fileURL.lastPathComponent): \(first.message) Plus \(remaining) more.")
    }
}

private struct SnippetPaneResizeHandle: View {
    let label: String
    let currentWidth: CGFloat
    let range: ClosedRange<CGFloat>
    let onChange: (CGFloat) -> Void
    let onReset: () -> Void

    @State private var isHovered = false
    @State private var dragStartWidth: CGFloat?

    private var isDragging: Bool { dragStartWidth != nil }

    var body: some View {
        Rectangle()
            .fill(DashboardPalette.hairlineSoft)
            .frame(width: 1)
            .overlay {
                ZStack {
                    Color.clear
                    if isDragging {
                        Rectangle()
                            .fill(DashboardPalette.rausch.opacity(0.8))
                            .frame(width: 2)
                    } else if isHovered {
                        Rectangle()
                            .fill(DashboardPalette.hairlineHover)
                            .frame(width: 2)
                    }
                }
                .frame(width: 9)
                .contentShape(Rectangle())
                .pointerStyle(.columnResize)
                .onHover { isHovered = $0 }
                .onTapGesture(count: 2, perform: onReset)
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .onChanged { value in
                            let start = dragStartWidth ?? currentWidth
                            if dragStartWidth == nil { dragStartWidth = start }
                            let next = min(max(start + value.translation.width, range.lowerBound), range.upperBound)
                            onChange(next)
                        }
                        .onEnded { _ in
                            dragStartWidth = nil
                        }
                )
            }
            .help("Drag to resize. Double-click to reset.")
            .accessibilityLabel(label)
    }
}

private struct SnippetFolderMenuItems: View {
    @Environment(SnippetCoordinator.self) private var coordinator
    let folder: SnippetFolder
    let onNewSnippet: (String?) -> Void
    let onCreateFolder: (String?) -> Void

    var body: some View {
        Button(String(localized: "New Snippet in Folder…")) { onNewSnippet(folder.path) }
        if folder.depth < SnippetFolderPath.maxDepth {
            Button(String(localized: "New Subfolder…")) { onCreateFolder(folder.path) }
        }
        Divider()
        Button(String(localized: "Configure Folder…")) { coordinator.configureFolder(at: folder.path) }
        Button(folder.isEnabled ? String(localized: "Disable Folder") : String(localized: "Enable Folder")) {
            Task { await coordinator.setFolderEnabled(!folder.isEnabled, at: folder.path) }
        }
        Button(String(localized: "Show in Finder")) { coordinator.showFolderInFinder(at: folder.path) }
        Divider()
        Button(String(localized: "Delete Folder…"), role: .destructive) {
            Task { await coordinator.deleteFolder(at: folder.path) }
        }
    }
}

private struct SnippetStatusStrip: View {
    let icon: String
    let tint: Color
    let title: String
    let message: String
    let actionTitle: String?
    let action: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                Text(verbatim: title)
                    .dashboardFont(size: 12, weight: .semibold)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(1)
                Text(verbatim: message).dashboardFont(size: 12).foregroundStyle(DashboardPalette.muted).lineLimit(1)
                Spacer(minLength: 8)
                if let actionTitle, let action {
                    Button(actionTitle, action: action).buttonStyle(.brandSecondary(compact: true))
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            .background(DashboardPalette.surfaceSoft)
            Rectangle().fill(DashboardPalette.hairlineSoft).frame(height: 1)
        }
    }
}

private struct SnippetFoldersPane: View {
    @Environment(SnippetCoordinator.self) private var coordinator
    @Environment(SnippetsStore.self) private var snippetsStore
    @Binding var selection: SnippetCollectionSelection
    let counts: SnippetFolderCounts
    let folders: [SnippetFolder]
    let parentPaths: Set<String>
    @Binding var collapsedFolders: Set<String>
    let onCreateFolder: (String?) -> Void
    let onNewSnippet: (String?) -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 2) {
                Text("COLLECTIONS")
                    .dashboardFont(size: 10, weight: .bold).tracking(0.5)
                    .foregroundStyle(DashboardPalette.muted)
                    .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)

                SnippetFolderRowView(
                    title: String(localized: "All Snippets"), systemImage: "tray.full", customIcon: nil,
                    count: counts.all, indent: 0, isSelected: selection == .all, isEnabled: true,
                    hasChildren: false, isExpanded: false, onToggleExpand: nil, onSelect: { selection = .all }
                )

                SnippetFolderRowView(
                    title: String(localized: "Unfiled"), systemImage: "tray", customIcon: nil,
                    count: counts.unfiled, indent: 0, isSelected: selection == .root, isEnabled: true,
                    hasChildren: false, isExpanded: false, onToggleExpand: nil, onSelect: { selection = .root }
                )
                .dropDestination(for: String.self) { items, _ in handleDrop(items: items, toFolder: nil) }

                HStack {
                    Text("FOLDERS")
                        .dashboardFont(size: 10, weight: .bold).tracking(0.5)
                        .foregroundStyle(DashboardPalette.muted)
                    Spacer()
                    Button { onCreateFolder(nil) } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DashboardPalette.muted)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New Folder")
                    .accessibilityLabel("New Folder")
                }
                .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)

                if folders.isEmpty {
                    Text("No folders yet")
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.mutedSoft)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                } else {
                    ForEach(folders) { folder in
                        let hasChildren = parentPaths.contains(folder.path)
                        let isExpanded = !collapsedFolders.contains(folder.path)
                        SnippetFolderRowView(
                            title: folder.name,
                            systemImage: selection == .folder(folder.path) ? "folder.fill" : "folder",
                            customIcon: folder.icon,
                            count: counts.directByPath[folder.path] ?? 0,
                            indent: CGFloat(max(0, folder.depth - 1)) * 12,
                            isSelected: selection == .folder(folder.path),
                            isEnabled: snippetsStore.isFolderEffectivelyEnabled(folder.path),
                            hasChildren: hasChildren,
                            isExpanded: isExpanded,
                            onToggleExpand: hasChildren ? {
                                if isExpanded {
                                    collapsedFolders.insert(folder.path)
                                } else {
                                    collapsedFolders.remove(folder.path)
                                }
                            } : nil,
                            onSelect: { selection = .folder(folder.path) }
                        )
                        .help(folder.path)
                        .contextMenu {
                            SnippetFolderMenuItems(
                                folder: folder, onNewSnippet: onNewSnippet, onCreateFolder: onCreateFolder
                            )
                        }
                        .dropDestination(for: String.self) { items, _ in handleDrop(items: items, toFolder: folder.path) }
                    }
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 12)
        }
        .background(DashboardPalette.surfaceCard.opacity(0.45))
        .accessibilityLabel("Snippet folders")
    }

    private func handleDrop(items: [String], toFolder folderPath: String?) {
        let validIDs = items.filter { snippetsStore.record(id: $0) != nil }
        guard !validIDs.isEmpty else { return }
        Task {
            for id in validIDs { await coordinator.moveSnippet(id: id, toFolder: folderPath) }
        }
    }
}

private struct SnippetFolderRowView: View {
    let title: String
    let systemImage: String
    let customIcon: String?
    let count: Int
    let indent: CGFloat
    let isSelected: Bool
    let isEnabled: Bool
    let hasChildren: Bool
    let isExpanded: Bool
    let onToggleExpand: (() -> Void)?
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            if let onToggleExpand {
                Button(action: onToggleExpand) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(DashboardPalette.muted)
                        .frame(width: 12, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse folder" : "Expand folder")
            } else if indent > 0 || hasChildren {
                Color.clear.frame(width: 12, height: 16)
            }

            if let customIcon, !customIcon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SnippetFolderIconView(icon: customIcon, size: 14)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? DashboardPalette.rausch : DashboardPalette.muted)
                    .frame(width: 15)
            }

            Text(verbatim: title)
                .dashboardFont(size: 13, weight: isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? DashboardPalette.ink : DashboardPalette.body)
                .lineLimit(1)
            Spacer(minLength: 4)
            if count > 0 {
                Text("\(count)").dashboardFont(size: 11).monospacedDigit()
                    .foregroundStyle(isSelected ? DashboardPalette.body : DashboardPalette.muted)
            }
        }
        .padding(.leading, 8 + indent).padding(.trailing, 8).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? DashboardPalette.surfaceStrong : (isHovered ? DashboardPalette.surfaceSoft : .clear))
        )
        .opacity(isEnabled ? 1 : 0.55)
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SnippetListPane: View {
    @Environment(SnippetCoordinator.self) private var coordinator
    @Environment(SnippetsStore.self) private var snippetsStore
    @Environment(SettingsNavigationState.self) private var navigation
    let collectionTitle: String
    let records: [StoredSnippet]
    let selectedID: StoredSnippet.ID?
    @Binding var filterText: String
    let showsFolderLabel: Bool
    let activeFolder: SnippetFolder?
    let orderedFolders: [SnippetFolder]
    let onSelect: (StoredSnippet) -> Void
    let onNewSnippet: () -> Void
    let onCreateFolder: (String?) -> Void
    let onDuplicate: (StoredSnippet) -> Void

    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DashboardPalette.muted)
                    TextField("Search snippets…", text: $filterText)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .focusEffectDisabled()
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.ink)
                    if !filterText.isEmpty {
                        Button { filterText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear snippet search")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(DashboardPalette.surfaceSoft))

                Menu {
                    Button("New Folder…") { onCreateFolder(nil) }
                    if let activeFolder {
                        Divider()
                        SnippetFolderMenuItems(
                            folder: activeFolder,
                            onNewSnippet: { _ in onNewSnippet() },
                            onCreateFolder: onCreateFolder
                        )
                    }
                    Divider()
                    Menu("Import…") {
                        Button("macOS Text Replacements…") { Task { await coordinator.importSystemTextReplacements() } }
                        Button("Alfred Snippets…") { Task { await coordinator.importAlfredSnippets() } }
                    }
                    Button("Open Snippets Folder", action: coordinator.revealSnippetsInFinder)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 13)).foregroundStyle(DashboardPalette.muted)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Folder and import actions")
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 8)

            HStack {
                Text(verbatim: collectionTitle)
                    .dashboardFont(size: 11, weight: .semibold)
                    .foregroundStyle(DashboardPalette.muted).lineLimit(1)
                Spacer()
                Text("\(records.count)")
                    .dashboardFont(size: 11).monospacedDigit()
                    .foregroundStyle(DashboardPalette.mutedSoft)
            }
            .padding(.horizontal, 12).padding(.bottom, 8)

            Rectangle().fill(DashboardPalette.hairlineSoft).frame(height: 1)

            if records.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: filterText.isEmpty ? "text.quote" : "magnifyingglass")
                        .font(.system(size: 20, weight: .light)).foregroundStyle(DashboardPalette.muted)
                    Text(filterText.isEmpty ? "No snippets" : "No matches")
                        .dashboardFont(size: 13, weight: .medium).foregroundStyle(DashboardPalette.body)
                    if filterText.isEmpty {
                        Button("New Snippet", action: onNewSnippet)
                            .buttonStyle(.brandSecondary(compact: true)).padding(.top, 2)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(records) { record in
                                SnippetListRowView(
                                    record: record,
                                    keyword: snippetsStore.effectiveKeyword(for: record),
                                    folderLabel: showsFolderLabel ? record.snippet.folder : nil,
                                    isSelected: selectedID == record.id,
                                    onSelect: { onSelect(record) }
                                )
                                .id(record.id)
                                .draggable(record.id)
                                .contextMenu {
                                    Button("Duplicate Snippet…") { onDuplicate(record) }
                                    Button(
                                        record.snippet.isEnabled
                                            ? String(localized: "Disable Snippet")
                                            : String(localized: "Enable Snippet")
                                    ) {
                                        Task { await coordinator.setSnippetEnabled(!record.snippet.isEnabled, id: record.id) }
                                    }
                                    Menu("Move to Folder") {
                                        Button("Unfiled") {
                                            Task { await coordinator.moveSnippet(id: record.id, toFolder: nil) }
                                        }
                                        ForEach(orderedFolders) { folder in
                                            Button(folder.path) {
                                                Task { await coordinator.moveSnippet(id: record.id, toFolder: folder.path) }
                                            }
                                        }
                                    }
                                    Button("Show in Finder") { coordinator.showSnippetInFinder(record) }
                                    Divider()
                                    Button("Delete Snippet…", role: .destructive) {
                                        Task { await coordinator.deleteSnippet(id: record.id) }
                                    }
                                }
                            }
                        }
                        .padding(8)
                    }
                    .task(id: navigation.scrollRequest) {
                        guard let request = navigation.scrollRequest,
                              case .row(.snippetsLibrary, let name) = request.target,
                              let targetID = records.first(where: { $0.snippet.name == name })?.id
                        else { return }
                        await Task.yield()
                        withAnimation(Motion.isEnabled ? .easeOut(duration: Theme.Duration.settingsReveal) : nil) {
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(DashboardPalette.canvas)
        .accessibilityLabel("Snippets")
    }
}

private struct SnippetListRowView: View {
    let record: StoredSnippet
    let keyword: String?
    let folderLabel: String?
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    private var hasCustomIcon: Bool {
        guard let icon = record.snippet.icon else { return false }
        return !icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var previewText: String {
        record.snippet.text
            .prefix(120)
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Group {
                if hasCustomIcon {
                    EntryIconView(source: SnippetFaviconService.resolveIcon(for: record.snippet))
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "curlybraces")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isSelected ? DashboardPalette.rausch : DashboardPalette.muted)
                        .frame(width: 16, height: 16)
                }
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: record.snippet.name)
                        .dashboardFont(size: 13, weight: isSelected ? .semibold : .medium)
                        .foregroundStyle(DashboardPalette.ink).lineLimit(1)
                        .settingsSearchPill(.row(.snippetsLibrary, record.snippet.name))
                    Spacer(minLength: 2)
                    if !record.snippet.isEnabled {
                        Text("Off").dashboardFont(size: 10, weight: .medium).foregroundStyle(DashboardPalette.muted)
                    }
                }

                if let keyword, !keyword.isEmpty {
                    HStack(spacing: 6) {
                        Text(verbatim: keyword)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(isSelected ? DashboardPalette.body : DashboardPalette.muted).lineLimit(1)
                        if let folderLabel, !folderLabel.isEmpty {
                            Text(verbatim: SnippetFolderPath.name(of: folderLabel))
                                .dashboardFont(size: 10).foregroundStyle(DashboardPalette.mutedSoft).lineLimit(1)
                        }
                    }
                } else if !previewText.isEmpty {
                    Text(verbatim: previewText)
                        .dashboardFont(size: 11).foregroundStyle(DashboardPalette.mutedSoft).lineLimit(1)
                } else if let folderLabel, !folderLabel.isEmpty {
                    Text(verbatim: SnippetFolderPath.name(of: folderLabel))
                        .dashboardFont(size: 10).foregroundStyle(DashboardPalette.mutedSoft).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? DashboardPalette.surfaceStrong : (isHovered ? DashboardPalette.surfaceSoft : .clear))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSelected ? DashboardPalette.hairlineHover : .clear, lineWidth: 1)
                )
        )
        .opacity(record.snippet.isEnabled ? 1 : 0.6)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SnippetDetailEditorPane: View {
    @Environment(SnippetsStore.self) private var store
    @Bindable var editor: SnippetEditorSession
    let folders: [SnippetFolder]
    let isDirty: Bool
    let snippetsEnabled: Bool
    let onSaved: (StoredSnippet) -> Void
    let onCancelOrRevert: () -> Void
    let onDuplicate: (StoredSnippet) -> Void
    let onReveal: (StoredSnippet) -> Void
    let onDelete: (StoredSnippet) -> Void

    @FocusState private var focus: SnippetEditorSession.Field?

    private static let placeholders = [
        "{cursor}", "{clipboard}", "{selection}", "{uuid}", "{date}", "{time}", "{datetime}", "{day}",
        "{argument name=\"Name\"}", "{snippet name=\"Name\"}"
    ]

    private var folderPrefix: String {
        store.effectivePrefix(for: editor.folder.isEmpty ? nil : editor.folder)
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            horizontalRule
            metadataStrip
            horizontalRule
            templateEditor
            if let message = editor.errorMessage {
                Text(verbatim: message)
                    .dashboardFont(size: 12)
                    .foregroundStyle(DashboardPalette.errorText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(DashboardPalette.surfaceSoft)
            }
            horizontalRule
            footerBar
        }
        .background(DashboardPalette.surfaceCard.opacity(0.62))
        .disabled(editor.isSaving)
        .onAppear { if editor.record == nil { focus = .name } }
    }

    private var horizontalRule: some View {
        Rectangle().fill(DashboardPalette.hairlineSoft).frame(height: 1)
    }

    private var titleBar: some View {
        HStack(spacing: 10) {
            TextField("Snippet name", text: $editor.name)
                .textFieldStyle(.plain)
                .dashboardFont(size: 17, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
                .focused($focus, equals: .name)
                .focusEffectDisabled()

            Spacer(minLength: 8)

            if editor.isSaving {
                ProgressView().controlSize(.small)
            } else if isDirty {
                HStack(spacing: 5) {
                    Circle().fill(DashboardPalette.rawAmber).frame(width: 6, height: 6)
                    Text("Unsaved").dashboardFont(size: 11, weight: .medium).foregroundStyle(DashboardPalette.muted)
                }
            } else if editor.record == nil {
                DashboardStatusBadge(text: String(localized: "New"), style: .neutral)
            }

            if editor.record == nil || isDirty {
                Button(editor.record == nil ? String(localized: "Cancel") : String(localized: "Revert"),
                       action: onCancelOrRevert)
                    .buttonStyle(.brandSecondary(compact: true))
            }

            Button("Save") {
                guard editor.canSave, snippetsEnabled else { return }
                editor.isSaving = true
                Task { await save() }
            }
            .keyboardShortcut("s", modifiers: .command)
            .buttonStyle(.brandPrimary(compact: true))
            .disabled(!editor.canSave || !snippetsEnabled || (editor.record != nil && !isDirty))
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var metadataStrip: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("Folder").dashboardFont(size: 11, weight: .medium)
                        .foregroundStyle(DashboardPalette.muted).frame(width: 48, alignment: .leading)
                    Picker("Folder", selection: $editor.folder) {
                        Text("Unfiled").tag("")
                        ForEach(folders) { folder in Text(verbatim: folder.path).tag(folder.path) }
                        if !editor.folder.isEmpty, !folders.contains(where: { $0.path == editor.folder }) {
                            Text(verbatim: editor.folder).tag(editor.folder)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 190)
                }

                HStack(spacing: 6) {
                    Text("Keyword").dashboardFont(size: 11, weight: .medium).foregroundStyle(DashboardPalette.muted)
                    HStack(spacing: 4) {
                        if !folderPrefix.isEmpty {
                            Text(verbatim: folderPrefix)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        TextField("keyword", text: $editor.keyword)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(DashboardPalette.ink)
                            .focused($focus, equals: .keyword)
                            .focusEffectDisabled()
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DashboardPalette.surfaceSoft))
                    .frame(maxWidth: 200)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("Icon").dashboardFont(size: 11, weight: .medium)
                        .foregroundStyle(DashboardPalette.muted).frame(width: 48, alignment: .leading)
                    TextField("Domain, URL, or symbol", text: $editor.icon)
                        .textFieldStyle(.plain).dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.ink)
                        .focused($focus, equals: .icon).focusEffectDisabled()
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DashboardPalette.surfaceSoft))
                        .frame(maxWidth: 190)
                }

                if let record = editor.record {
                    HStack(spacing: 6) {
                        Text("Hotkey").dashboardFont(size: 11, weight: .medium).foregroundStyle(DashboardPalette.muted)
                        ShortcutRecorder(action: .snippet(id: record.id)).settingsEnabled(record.snippet.isEnabled)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private var templateEditor: some View {
        ZStack(alignment: .topLeading) {
            if editor.text.isEmpty {
                Text("Write your snippet template…")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(DashboardPalette.mutedSoft)
                    .padding(.horizontal, 22).padding(.vertical, 16)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $editor.text, selection: $editor.selection)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(DashboardPalette.ink)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .focused($focus, equals: .template)
                .accessibilityLabel("Snippet text")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Menu("Insert Placeholder") {
                ForEach(Self.placeholders, id: \.self) { token in
                    Button(token) {
                        editor.insert(token)
                        focus = .template
                    }
                }
            }
            .menuStyle(.borderlessButton).fixedSize()

            Toggle("Enabled", isOn: $editor.isEnabled)
                .toggleStyle(.checkbox).dashboardFont(size: 12).foregroundStyle(DashboardPalette.body)
            Toggle("Confirm before expanding", isOn: $editor.showsConfirmation)
                .toggleStyle(.checkbox).dashboardFont(size: 12).foregroundStyle(DashboardPalette.body)

            Spacer(minLength: 8)

            if let record = editor.record {
                Button { onReveal(record) } label: {
                    Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(DashboardPalette.muted)
                }
                .buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show in Finder")

                Button { onDuplicate(record) } label: {
                    Image(systemName: "plus.square.on.square").font(.system(size: 12)).foregroundStyle(DashboardPalette.muted)
                }
                .buttonStyle(.plain).help("Duplicate Snippet").accessibilityLabel("Duplicate Snippet")

                Button { onDelete(record) } label: {
                    Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(DashboardPalette.errorText)
                }
                .buttonStyle(.plain).help("Delete Snippet").accessibilityLabel("Delete Snippet")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private func save() async {
        defer { editor.isSaving = false }
        guard snippetsEnabled else { return }
        editor.errorMessage = nil
        do {
            let saved: StoredSnippet
            if var record = editor.record {
                record.snippet = editor.snippet
                saved = try await store.save(record)
            } else {
                saved = try await store.create(editor.snippet)
            }
            onSaved(saved)
        } catch {
            editor.errorMessage = error.localizedDescription
        }
    }
}

private struct SnippetEditorEmptyState: View {
    let onNewSnippet: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "curlybraces").font(.system(size: 28, weight: .light)).foregroundStyle(DashboardPalette.mutedSoft)
            Text("Select a snippet to edit").dashboardFont(size: 15, weight: .medium).foregroundStyle(DashboardPalette.body)
            Text("Or create a new snippet with Command+N.").dashboardFont(size: 12).foregroundStyle(DashboardPalette.muted)
            Button("New Snippet", action: onNewSnippet)
                .buttonStyle(.brandSecondary(compact: true)).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DashboardPalette.surfaceCard.opacity(0.62))
    }
}

private struct SnippetsSettingsOptionsView: View {
    @Environment(SnippetCoordinator.self) private var coordinator
    @Environment(SnippetsStore.self) private var snippetsStore
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsPage(tab: .snippets) {
            DashboardFeatureSwitchCard(
                anchor: .snippetsSnippets,
                enableTitle: "Enable snippets",
                isEnabled: Binding(
                    get: { settings.snippetsEnabled },
                    set: { coordinator.setSnippetsEnabled($0) }),
                showsInLauncher: $settings.snippetsShowInLauncher,
                showsIcon: true,
                showsHeader: false
            )

            Group {
                DashboardSettingsCard(anchor: .snippetsSnippets) {
                    DashboardLabeledRow {
                        SettingsRowTitle(.snippetsSnippets, "Default action")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                    } control: {
                        Picker("", selection: $settings.snippetsDefaultAction) {
                            ForEach(SnippetDefaultAction.allCases) { action in
                                Text(action.title).tag(action)
                            }
                        }
                        .labelsHidden().frame(maxWidth: 180)
                        .help("↵ performs this action.")
                    }
                }

                DashboardSettingsCard(anchor: .snippetsLibrary) {
                    DashboardLabeledRow {
                        SettingsRowTitle(.snippetsLibrary, "Snippets Folder")
                            .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                            .foregroundStyle(DashboardPalette.ink)
                        Text((snippetsStore.snippetsDirectory.path as NSString).abbreviatingWithTildeInPath)
                            .dashboardFont(size: settings.settingsRowSubtitleFontSize)
                            .foregroundStyle(DashboardPalette.muted)
                            .lineLimit(1).truncationMode(.middle)
                    } control: {
                        HStack(spacing: 8) {
                            if settings.snippetsFolder != nil {
                                Button(
                                    String(localized: "snippets-use-default-folder", defaultValue: "Use Default"),
                                    action: coordinator.resetSnippetsFolder
                                )
                                .buttonStyle(.brandSecondary(compact: true))
                            }
                            Button("Choose…", action: coordinator.chooseSnippetsFolder)
                                .buttonStyle(.brandSecondary(compact: true))
                            Button("Open Folder", action: coordinator.revealSnippetsInFinder)
                                .buttonStyle(.brandSecondary(compact: true))
                                .accessibilityHint("Reveals the snippets folder in Finder.")
                        }
                    }
                }

                FeatureCommandsCard(owner: .snippets, anchor: .snippetsCommands)
            }
            .settingsEnabled(settings.snippetsEnabled)
        }
    }
}
