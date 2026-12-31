import SwiftUI

struct WorkflowLibrary: View {
    @Environment(CustomCommandCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings
    let commands: [CustomCommand]

    var body: some View {
        @Bindable var coordinator = coordinator
        DashboardSettingsCard(title: "Workflows", trailingText: "\(commands.count)") {
            if let active = coordinator.runningWorkflow {
                HStack {
                    Text(active.name).lineLimit(1)
                    Spacer()
                    Text("Step \(coordinator.workflowStep) of \(active.workflow?.count ?? 0)")
                        .monospacedDigit().foregroundStyle(.secondary)
                    Button("Stop", role: .cancel) { coordinator.cancelWorkflow() }
                }
                DashboardDivider()
            }
            if commands.isEmpty {
                Text("Chain commands, apps and shortcuts. Run a workflow by name or assign a hotkey.")
                    .foregroundStyle(.secondary)
            }
            ForEach(commands) { command in
                CustomCommandSettingsRow(
                    command: command, showsInLauncher: settings.customCommandsShowInLauncher,
                    isEnabled: Binding(
                        get: { command.isEnabled },
                        set: { coordinator.setCustomCommandEnabled($0, id: command.id) }),
                    onEdit: { coordinator.workflowDraft = command },
                    onDelete: { Task { await coordinator.deleteCustomCommand(id: command.id) } },
                    anchor: .commandsCustomCommands)
                DashboardDivider()
            }
            Button {
                var draft = CustomCommand(name: "", command: "", iconSymbol: "point.3.connected.trianglepath.dotted")
                draft.workflow = []
                coordinator.workflowDraft = draft
            } label: {
                Label("New Workflow", systemImage: "plus")
            }
            .buttonStyle(.brandPrimary(compact: true))
            Text("In Apple Shortcuts, add Run szcast Workflow and choose an enabled workflow.")
                .font(.caption).foregroundStyle(.secondary)
            if !coordinator.workflowHistory.isEmpty {
                DisclosureGroup("Recent runs") {
                    ForEach(coordinator.workflowHistory) { run in
                        HStack {
                            Text(run.startedAt, style: .time).monospacedDigit().foregroundStyle(.secondary)
                            Text(run.workflowName).lineLimit(1)
                            Spacer()
                            Text(runSummary(run)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
        .settingsEnabled(settings.customCommandsEnabled)
        .sheet(item: $coordinator.workflowDraft) { draft in
            WorkflowEditor(draft: draft)
        }
    }

    private func runSummary(_ run: WorkflowRunRecord) -> String {
        switch run.outcome {
        case .succeeded:
            return String(localized: "Completed")
        case .cancelled:
            return String(localized: "Cancelled")
        case .failed:
            if let summary = run.summary, !summary.isEmpty { return summary }
            return String(localized: "Finished with errors: \(run.failureCount)")
        }
    }
}

struct WorkflowRunButton: View {
    @Environment(CustomCommandCoordinator.self) private var coordinator
    let command: CustomCommand

    var body: some View {
        let running = coordinator.runningWorkflow?.id == command.id
        Button {
            if running { coordinator.cancelWorkflow() } else { coordinator.runCustomCommand(id: command.id) }
        } label: {
            Image(systemName: running ? "stop.fill" : "play.fill")
        }
        .buttonStyle(.plain)
        .disabled(!command.isEnabled || (!running && coordinator.runningWorkflow != nil))
        .accessibilityLabel(running ? Text("Stop \(command.name)") : Text("Run \(command.name)"))
        .help(running ? Text("Stop workflow") : Text("Run workflow"))
    }
}

private struct WorkflowEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(CustomCommandStore.self) private var store
    @Environment(CustomCommandCoordinator.self) private var coordinator
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var name: String
    @State private var confirm: Bool
    @State private var showsOutput: Bool
    @State private var steps: [WorkflowStep]
    @State private var failure: String?
    private let original: CustomCommand
    private let creating: Bool

    init(draft: CustomCommand) {
        original = draft
        creating = draft.workflow?.isEmpty == true
        _name = State(initialValue: draft.name)
        _confirm = State(initialValue: draft.requiresConfirmation)
        _showsOutput = State(initialValue: draft.showsOutput)
        _steps = State(initialValue: draft.workflow ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            (creating ? Text("New Workflow") : Text("Edit Workflow"))
                .font(.title2.bold())
            TextField("Workflow name", text: $name).textFieldStyle(.roundedBorder)
            HStack(spacing: 18) {
                Toggle("Ask before running", isOn: $confirm)
                Toggle("Show output", isOn: $showsOutput)
            }
            Text("Use {{last}} for the last output, {{status}} for ok or error, or {{name}} for a saved value.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($steps) { $step in
                    let index = steps.firstIndex { $0.id == step.id } ?? 0
                    VStack(alignment: .leading, spacing: 8) {
                        stepHeader(step, index: index)
                        WorkflowStepFields(step: $step)
                    }
                    .padding(.vertical, 6)
                    .padding(.leading, CGFloat(depth(at: index)) * 14)
                }
                .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.inset)
            .overlay {
                if steps.isEmpty {
                    ContentUnavailableView("Add the first step", systemImage: "list.number")
                }
            }
            if let failure {
                Text(failure).foregroundStyle(DashboardPalette.errorText).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Menu("Add Step") { stepChoices(at: steps.count) }.fixedSize()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || steps.isEmpty)
            }
        }
        .padding(22)
        .frame(minWidth: 560, idealWidth: 610, maxWidth: 840, minHeight: 460, idealHeight: 610, maxHeight: 800)
        .task { if settings.appleShortcutsEnabled { core.appleShortcutCoordinator.refresh() } }
    }

    private func stepHeader(_ step: WorkflowStep, index: Int) -> some View {
        HStack {
            Text("\(index + 1). \(step.kind.title)").font(.headline)
            Spacer()
            Menu {
                stepChoices(at: index + 1)
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Insert a step below")
            .accessibilityLabel("Insert after step \(index + 1)")
            Button { move(step.id, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0).accessibilityLabel("Move step up")
            Button { move(step.id, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(index + 1 >= steps.count).accessibilityLabel("Move step down")
            Button { steps.removeAll { $0.id == step.id } } label: { Image(systemName: "trash") }
                .accessibilityLabel("Remove step")
        }
        .buttonStyle(.borderless)
    }

    private func depth(at index: Int) -> Int {
        var depth = 0
        for step in steps.prefix(index) {
            if [.condition, .repeatLoop, .forEach].contains(step.kind) { depth += 1 }
            if [.end, .endRepeat, .endForEach].contains(step.kind) { depth = max(0, depth - 1) }
        }
        if steps.indices.contains(index),
            [.otherwise, .end, .endRepeat, .endForEach].contains(steps[index].kind)
        {
            depth -= 1
        }
        return min(6, max(0, depth))
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = steps.firstIndex(where: { $0.id == id }), steps.indices.contains(index + offset) else { return }
        steps.swapAt(index, index + offset)
    }

    private func insertionSize(for kind: WorkflowStep.Kind) -> Int {
        switch kind {
        case .condition: 3
        case .repeatLoop, .forEach: 2
        default: 1
        }
    }

    private func stepChoices(at position: Int) -> some View {
        ForEach(WorkflowStep.Kind.allCases, id: \.self) { kind in
            Button(kind.title) { add(kind, at: position) }
                .disabled(steps.count + insertionSize(for: kind) > CommandWorkflow.maxSteps)
        }
    }

    private func add(_ kind: WorkflowStep.Kind, at position: Int) {
        var step = WorkflowStep(kind: kind)
        switch kind {
        case .delay: step.value = "1"
        case .web: step.value = "https://"
        case .condition: step.value = "{{last}}"
        case .repeatLoop: step.value = "3"
        case .forEach:
            step.value = "{{last}}"
            step.output = "item"
            step.delimiter = .newline
        default: break
        }
        var insertion = [step]
        switch kind {
        case .condition:
            insertion.append(WorkflowStep(kind: .otherwise))
            insertion.append(WorkflowStep(kind: .end))
        case .repeatLoop:
            insertion.append(WorkflowStep(kind: .endRepeat))
        case .forEach:
            insertion.append(WorkflowStep(kind: .endForEach))
        default: break
        }
        steps.insert(contentsOf: insertion, at: min(position, steps.count))
    }

    private func save() {
        do {
            try CommandWorkflow.validate(steps)
            for (index, step) in steps.enumerated() where step.kind == .command {
                guard let id = UUID(uuidString: step.value), let command = store.command(id: id),
                    command.workflow == nil, command.isEnabled, step.arguments.count == command.arguments.count,
                    zip(command.arguments, step.arguments).allSatisfy({ $0.isOptional || !$1.isEmpty })
                else {
                    throw CommandWorkflow.Failure(String(localized: "Step \(index + 1): check the command and its inputs."))
                }
            }
            guard creating || store.command(id: original.id) == original else {
                throw CommandWorkflow.Failure(String(localized: "This workflow changed. Close and reopen it before editing."))
            }
            var draft = original
            draft.name = name
            draft.workflow = steps
            draft.requiresConfirmation = confirm
            draft.showsOutput = showsOutput
            if creating {
                _ = try coordinator.addCustomCommand(draft)
            } else {
                try coordinator.updateCustomCommand(draft)
            }
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct WorkflowStepFields: View {
    @Environment(CustomCommandStore.self) private var store
    @Environment(AppIndex.self) private var index
    @Environment(AppCore.self) private var core
    @Binding var step: WorkflowStep

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            inputs
            if step.kind.producesValue {
                TextField("Save output as (optional)", text: $step.output)
            }
            if step.kind.isAction {
                Toggle("Continue after an error", isOn: $step.continueOnError)
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private var inputs: some View {
        switch step.kind {
        case .text: TextField("Text or {{variable}}", text: $step.value)
        case .web:
            TextField("https://example.com/search?q={{last}}", text: $step.value)
            Text("Variables in the path or query are encoded and sent to this site.").font(.caption)
        case .application:
            Picker("App", selection: $step.value) {
                Text("Choose an app").tag("")
                ForEach(index.apps.filter { $0.kind == .application }) { entry in Text(entry.name).tag(entry.id) }
            }
        case .command: commandFields
        case .shortcut:
            Picker("Shortcut", selection: $step.value) {
                Text("Choose a shortcut").tag("")
                ForEach(core.appleShortcutCoordinator.entries) { entry in
                    if let id = AppleShortcut.id(fromEntryID: entry.id) { Text(entry.name).tag(id.uuidString) }
                }
            }
            if core.appleShortcutCoordinator.entries.isEmpty {
                Text("Enable Apple Shortcuts and check that a shortcut is available.").font(.caption)
            }
        case .delay: TextField("Seconds (1–3600)", text: $step.value)
        case .quicklink: quicklinkFields
        case .snippet: snippetFields
        case .quickAction: quickActionFields
        case .windowManagement: windowManagementFields
        case .ai: TextField("Prompt or {{variable}}", text: $step.value)
        case .condition:
            HStack {
                TextField("Value", text: $step.value)
                Picker("Comparison", selection: $step.comparison) {
                    Text("equals").tag(WorkflowStep.Comparison.equals)
                    Text("does not equal").tag(WorkflowStep.Comparison.differs)
                    Text("contains").tag(WorkflowStep.Comparison.contains)
                    Text("is empty").tag(WorkflowStep.Comparison.empty)
                }.labelsHidden().fixedSize()
                if step.comparison != .empty { TextField("Compare with", text: $step.expected) }
            }
        case .repeatLoop:
            HStack {
                TextField("Times (1–50 or {{variable}})", text: $step.value)
                TextField("Index variable (optional)", text: $step.output)
            }
            Text("Use {{index}} inside the loop for the current pass (1-based).")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .forEach:
            TextField("Items or {{variable}}", text: $step.value)
            HStack {
                Picker("Split by", selection: $step.delimiter) {
                    ForEach(WorkflowStep.Delimiter.allCases, id: \.self) { delimiter in
                        Text(delimiter.title).tag(delimiter)
                    }
                }
                .fixedSize()
                TextField("Item variable", text: $step.output)
            }
            Text("Use {{index}} and your item variable inside the loop (max 50 items).")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .otherwise, .end, .endRepeat, .endForEach: EmptyView()
        }
    }

    @ViewBuilder private var commandFields: some View {
        let available = store.commands.filter { $0.workflow == nil && $0.isEnabled }
        Picker("Command", selection: Binding(
            get: { step.value },
            set: { id in
                step.value = id
                let count = available.first { $0.id.uuidString == id }?.arguments.count ?? 0
                step.arguments = Array(repeating: "", count: count)
            })
        ) {
            Text("Choose a custom command").tag("")
            ForEach(available) { command in Text(command.name).tag(command.id.uuidString) }
        }
        if let command = available.first(where: { $0.id.uuidString == step.value }) {
            ForEach(command.arguments.indices, id: \.self) { position in
                let argument = command.arguments[position]
                TextField(argument.name, text: Binding(
                    get: { step.arguments.indices.contains(position) ? step.arguments[position] : "" },
                    set: { value in
                        guard step.arguments.indices.contains(position) else { return }
                        step.arguments[position] = value
                    }))
            }
            if command.arguments.count != step.arguments.count {
                Text("Inputs changed. Choose the command again.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var quicklinkFields: some View {
        let available = core.quicklinks.quicklinks.filter(\.isEnabled)
        Picker("Quicklink", selection: Binding(
            get: { step.value },
            set: { id in
                step.value = id
                let count = available.first { $0.id.uuidString == id }
                    .map { min(CustomCommandArgument.limit, SnippetTemplateEngine.declaredArguments(in: $0.link).count) }
                    ?? 0
                step.arguments = Array(repeating: "", count: count)
            })
        ) {
            Text("Choose a quicklink.").tag("")
            if !step.value.isEmpty, !available.contains(where: { $0.id.uuidString == step.value }) {
                Text(step.value).tag(step.value)
            }
            ForEach(available) { quicklink in
                Text(quicklink.name).tag(quicklink.id.uuidString)
            }
        }
        if let quicklink = available.first(where: { $0.id.uuidString == step.value }) {
            let declared = Array(
                SnippetTemplateEngine.declaredArguments(in: quicklink.link).prefix(CustomCommandArgument.limit))
            argumentFields(names: declared.map(\.name))
        }
    }

    @ViewBuilder private var snippetFields: some View {
        let root = core.snippetsStore.snippetsDirectory
        let available = core.snippetsStore.snippets.filter { $0.snippet.isEnabled }
        let items = available.map { (key: CustomCommandCoordinator.snippetRelativePath(for: $0, root: root), record: $0) }
        Picker("Snippet", selection: Binding(
            get: { step.value },
            set: { key in
                step.value = key
                let count = items.first { $0.key == key }
                    .map {
                        min(
                            CustomCommandArgument.limit,
                            SnippetTemplateEngine.declaredArguments(in: $0.record.snippet.text).count)
                    } ?? 0
                step.arguments = Array(repeating: "", count: count)
            })
        ) {
            Text("Choose a snippet.").tag("")
            if !step.value.isEmpty, !items.contains(where: { $0.key == step.value }) {
                Text(step.value).tag(step.value)
            }
            ForEach(items, id: \.key) { item in
                Text(item.record.snippet.name).tag(item.key)
            }
        }
        if let selected = items.first(where: { $0.key == step.value }) {
            let declared = Array(
                SnippetTemplateEngine.declaredArguments(in: selected.record.snippet.text)
                    .prefix(CustomCommandArgument.limit))
            argumentFields(names: declared.map(\.name))
        }
    }

    @ViewBuilder private var quickActionFields: some View {
        let builtIns = BuiltInQuickAction.allCases
        let customs = core.customQuickActions.actions
        let known = Set(builtIns.map(\.rawValue) + customs.map(\.id.uuidString))
        Picker("Quick Action", selection: $step.value) {
            Text("Choose a quick action.").tag("")
            if !step.value.isEmpty, !known.contains(step.value) {
                Text(step.value).tag(step.value)
            }
            ForEach(builtIns) { action in
                Text(action.title).tag(action.rawValue)
            }
            if !customs.isEmpty {
                Divider()
                ForEach(customs) { action in
                    Text(action.name).tag(action.id.uuidString)
                }
            }
        }
        TextField("Input", text: Binding(
            get: { step.arguments.first ?? "" },
            set: { value in step.arguments = value.isEmpty ? [] : [value] }))
    }

    @ViewBuilder private var windowManagementFields: some View {
        let commands = WindowCommandCatalog.all
        let layouts = core.windowLayouts.layouts
        let sizes = core.customWindowSizes.sizes
        let known = Set(
            commands.map(\.id.rawValue) + layouts.map(\.id.uuidString) + sizes.map(\.id.uuidString))
        Picker("Window Action", selection: $step.value) {
            Text("Choose a window action.").tag("")
            if !step.value.isEmpty, !known.contains(step.value) {
                Text(step.value).tag(step.value)
            }
            ForEach(commands) { command in
                Text(command.name).tag(command.id.rawValue)
            }
            if !layouts.isEmpty {
                Divider()
                ForEach(layouts) { layout in
                    Text(layout.name).tag(layout.id.uuidString)
                }
            }
            if !sizes.isEmpty {
                Divider()
                ForEach(sizes) { size in
                    Text(size.name).tag(size.id.uuidString)
                }
            }
        }
    }

    @ViewBuilder private func argumentFields(names: [String]) -> some View {
        ForEach(names.indices, id: \.self) { position in
            TextField(names[position], text: Binding(
                get: { step.arguments.indices.contains(position) ? step.arguments[position] : "" },
                set: { value in
                    if step.arguments.count <= position {
                        step.arguments += Array(repeating: "", count: position - step.arguments.count + 1)
                    }
                    step.arguments[position] = value
                }))
        }
    }
}
