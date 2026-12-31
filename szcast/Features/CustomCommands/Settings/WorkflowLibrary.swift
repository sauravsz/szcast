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
                DisclosureGroup("Recent runs this session") {
                    ForEach(coordinator.workflowHistory) { run in
                        HStack {
                            Text(run.date, style: .time).monospacedDigit().foregroundStyle(.secondary)
                            Text(run.name).lineLimit(1)
                            Spacer()
                            Text(run.result).foregroundStyle(.secondary)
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
    @State private var steps: [WorkflowStep]
    @State private var failure: String?
    private let original: CustomCommand
    private let creating: Bool

    init(draft: CustomCommand) {
        original = draft
        creating = draft.workflow?.isEmpty == true
        _name = State(initialValue: draft.name)
        _confirm = State(initialValue: draft.requiresConfirmation)
        _steps = State(initialValue: draft.workflow ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            (creating ? Text("New Workflow") : Text("Edit Workflow"))
                .font(.title2.bold())
            TextField("Workflow name", text: $name).textFieldStyle(.roundedBorder)
            Toggle("Ask before running", isOn: $confirm)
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
            if step.kind == .condition { depth += 1 }
            if step.kind == .end { depth = max(0, depth - 1) }
        }
        if steps.indices.contains(index), [.otherwise, .end].contains(steps[index].kind) { depth -= 1 }
        return min(6, max(0, depth))
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = steps.firstIndex(where: { $0.id == id }), steps.indices.contains(index + offset) else { return }
        steps.swapAt(index, index + offset)
    }

    private func stepChoices(at position: Int) -> some View {
        ForEach(WorkflowStep.Kind.allCases, id: \.self) { kind in
            Button(kind.title) { add(kind, at: position) }
                .disabled(steps.count + (kind == .condition ? 3 : 1) > CommandWorkflow.maxSteps)
        }
    }

    private func add(_ kind: WorkflowStep.Kind, at position: Int) {
        var step = WorkflowStep(kind: kind)
        switch kind {
        case .delay: step.value = "1"
        case .web: step.value = "https://"
        case .condition: step.value = "{{last}}"
        default: break
        }
        var insertion = [step]
        if kind == .condition {
            insertion.append(WorkflowStep(kind: .otherwise))
            insertion.append(WorkflowStep(kind: .end))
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
        case .quicklink: TextField("Quicklink ID", text: $step.value)
        case .snippet: TextField("Snippet ID", text: $step.value)
        case .quickAction: TextField("Quick Action ID", text: $step.value)
        case .windowManagement: TextField("Window action or layout ID", text: $step.value)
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
        case .otherwise, .end: EmptyView()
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
}
