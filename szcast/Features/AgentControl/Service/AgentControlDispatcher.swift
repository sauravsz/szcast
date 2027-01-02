import Foundation
import SzcastAgentControlCore
import SzcastCalcCore
import SzcastNotesCore

/// `@MainActor` adapter executing Tier 0 discovery and Tier 1 read-only commands against live `AppCore` stores.
@MainActor
final class AgentControlDispatcher {
    private typealias JSONValue = SzcastAgentControlCore.JSONValue
    private static let defaultLimit = 25
    private static let maxLimit = 100
    private static let previewLimit = 512
    private static let fullContentLimit = 32 * 1024

    private weak var core: AppCore?
    let channel: AgentControlChannel
    let socketPath: String

    init(core: AppCore, channel: AgentControlChannel, socketPath: String) {
        self.core = core
        self.channel = channel
        self.socketPath = socketPath
    }

    func handle(_ request: AgentControlRequest) async -> AgentControlResponse {
        guard let core else {
            return .failure(
                id: request.id,
                channel: channel,
                command: request.command,
                dryRun: request.dryRun,
                error: AgentControlError(
                    code: .appUnreachable,
                    message: "szcast application core is shutting down.",
                    suggestedFix: "Relaunch szcast and retry."
                )
            )
        }

        let settingsSnapshot = makeSettingsSnapshot(core.settings)
        if let policyError = AgentControlPolicy.evaluate(
            command: request.command,
            args: request.args,
            dryRun: request.dryRun,
            settings: settingsSnapshot
        ) {
            return .failure(
                id: request.id,
                channel: channel,
                command: request.command,
                dryRun: request.dryRun,
                error: policyError
            )
        }

        let normalized = AgentControlCatalog.normalizeCommandID(request.command)
        let response = await dispatchAllowed(
            command: normalized,
            request: request,
            core: core,
            settingsSnapshot: settingsSnapshot
        )
        guard response.ok, let fields = request.fields, !fields.isEmpty else {
            return response
        }
        return .success(
            id: response.id,
            channel: response.channel,
            command: response.command,
            dryRun: response.dryRun,
            truncated: response.truncated,
            data: response.data?.projecting(fields: fields)
        )
    }

    private func makeSettingsSnapshot(_ settings: AppSettings) -> AgentControlSettingsSnapshot {
        var disabled: Set<String> = []
        if !settings.calendarEnabled { disabled.insert("calendar") }
        if !settings.dictationEnabled { disabled.insert("dictation") }
        return AgentControlSettingsSnapshot(
            enabled: settings.agentControlEnabled,
            allowRead: settings.agentControlAllowRead,
            allowWrite: settings.agentControlAllowWrite,
            allowUIActions: settings.agentControlAllowUIActions,
            allowAI: settings.agentControlAllowAI,
            disabledFeatures: disabled
        )
    }

    private func dispatchAllowed(
        command: String,
        request: AgentControlRequest,
        core: AppCore,
        settingsSnapshot: AgentControlSettingsSnapshot
    ) async -> AgentControlResponse {
        let limit = resolvedLimit(request.args)

        switch command {
        case "status":
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
            return ok(request, data: .object([
                "running": .bool(true),
                "channel": .string(channel.rawValue),
                "bundleVersion": .string(version),
                "protocolVersion": .int(Int64(AgentControlProtocol.version)),
                "socketPath": .string(socketPath),
                "tiers": .object([
                    "enabled": .bool(settingsSnapshot.enabled),
                    "read": .bool(settingsSnapshot.allowRead),
                    "write": .bool(settingsSnapshot.allowWrite),
                    "ui": .bool(settingsSnapshot.allowUIActions),
                    "ai": .bool(settingsSnapshot.allowAI)
                ]),
                "disabledFeatures": .array(settingsSnapshot.disabledFeatures.sorted().map(JSONValue.string))
            ]))

        case "version":
            return ok(request, data: .object([
                "protocolVersion": .int(Int64(AgentControlProtocol.version)),
                "bundleVersion": .string(
                    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
                )
            ]))

        case "schema":
            return ok(request, data: AgentControlCatalog.schemaJSON(for: request.args["command"]?.stringValue))

        case "clipboard.list":
            let kindFilter = request.args["kind"]?.stringValue?.lowercased()
            let filtered = core.clipboardStore.items.filter { item in
                guard let kindFilter, !kindFilter.isEmpty else { return true }
                return item.kind.rawValue == kindFilter
            }
            let slice = Array(filtered.prefix(limit))
            return ok(request, truncated: filtered.count > slice.count,
                      data: .array(slice.map { clipboardJSON($0, maxText: Self.previewLimit) }))

        case "clipboard.search":
            guard let query = request.args["query"]?.stringValue, !query.isEmpty else {
                return missingArg(request, name: "query")
            }
            let matches = core.clipboardStore.search(query, filter: .all)
            let slice = Array(matches.prefix(limit))
            return ok(request, truncated: matches.count > slice.count,
                      data: .array(slice.map { clipboardJSON($0, maxText: Self.previewLimit) }))

        case "clipboard.get":
            guard let idString = request.args["id"]?.stringValue, let uuid = UUID(uuidString: idString) else {
                return missingArg(request, name: "id")
            }
            guard let item = core.clipboardStore.items.first(where: { $0.id == uuid }) else {
                return notFound(request, what: "clipboard entry '\(idString)'")
            }
            return ok(request, data: clipboardJSON(item, maxText: Self.fullContentLimit))

        case "notes.list":
            let summaries = core.notesStore.summaries
            let slice = Array(summaries.prefix(limit))
            return ok(request, truncated: summaries.count > slice.count, data: .array(slice.map(noteSummaryJSON)))

        case "notes.search":
            guard let query = request.args["query"]?.stringValue?.lowercased(), !query.isEmpty else {
                return missingArg(request, name: "query")
            }
            let matches = core.notesStore.summaries.filter {
                $0.title.lowercased().contains(query) || ($0.firstLine?.lowercased().contains(query) ?? false)
            }
            let slice = Array(matches.prefix(limit))
            return ok(request, truncated: matches.count > slice.count, data: .array(slice.map(noteSummaryJSON)))

        case "notes.get":
            guard let rawID = request.args["id"]?.stringValue, !rawID.isEmpty else {
                return missingArg(request, name: "id")
            }
            let noteID = NoteID(rawValue: rawID)
            guard let doc = core.notesStore.readDocument(id: noteID) else {
                return notFound(request, what: "note '\(rawID)'")
            }
            return ok(request, data: .object([
                "id": .string(doc.id.rawValue),
                "source": .string(truncate(doc.source, maxBytes: Self.fullContentLimit))
            ]))

        case "snippets.list":
            let items = core.snippetsStore.snippets
            let slice = Array(items.prefix(limit))
            return ok(request, truncated: items.count > slice.count, data: .array(slice.map(snippetJSON)))

        case "snippets.search":
            guard let query = request.args["query"]?.stringValue?.lowercased(), !query.isEmpty else {
                return missingArg(request, name: "query")
            }
            let matches = core.snippetsStore.snippets.filter {
                $0.snippet.name.lowercased().contains(query)
                    || ($0.snippet.keyword?.lowercased().contains(query) ?? false)
                    || $0.snippet.text.lowercased().contains(query)
            }
            let slice = Array(matches.prefix(limit))
            return ok(request, truncated: matches.count > slice.count, data: .array(slice.map(snippetJSON)))

        case "snippets.get":
            guard let id = request.args["id"]?.stringValue, !id.isEmpty else {
                return missingArg(request, name: "id")
            }
            guard let item = core.snippetsStore.snippets.first(where: { $0.id == id }) else {
                return notFound(request, what: "snippet '\(id)'")
            }
            return ok(request, data: snippetJSON(item))

        case "quicklinks.list":
            let items = core.quicklinks.quicklinks
            let slice = Array(items.prefix(limit))
            return ok(request, truncated: items.count > slice.count, data: .array(slice.map(quicklinkJSON)))

        case "quicklinks.get":
            guard let idString = request.args["id"]?.stringValue, let uuid = UUID(uuidString: idString) else {
                return missingArg(request, name: "id")
            }
            guard let item = core.quicklinks.quicklink(id: uuid) else {
                return notFound(request, what: "quicklink '\(idString)'")
            }
            return ok(request, data: quicklinkJSON(item))

        case "calc.eval":
            guard let expr = request.args["expression"]?.stringValue, !expr.isEmpty else {
                return missingArg(request, name: "expression")
            }
            guard let result = CalcEngine.evaluate(
                expr,
                now: Date(),
                calendar: Calendar.current,
                rates: core.currencyRates.rates,
                region: Locale.current.region?.identifier
            ) else {
                return .failure(
                    id: request.id, channel: channel, command: request.command,
                    error: AgentControlError(
                        code: .invalidInput,
                        message: "Could not evaluate '\(expr)'.",
                        suggestedFix: "Pass a valid arithmetic, unit, date, or currency expression."
                    )
                )
            }
            switch result.payload {
            case .value(let display, let copyText):
                return ok(request, data: .object([
                    "expression": .string(result.expression),
                    "display": .string(display),
                    "copyText": .string(copyText),
                    "isCurrency": .bool(result.isCurrency)
                ]))
            case .error(let message):
                return .failure(
                    id: request.id, channel: channel, command: request.command,
                    error: AgentControlError(
                        code: .invalidInput,
                        message: message,
                        suggestedFix: "Adjust the expression and retry."
                    )
                )
            }

        case "dict.define":
            guard let term = request.args["term"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !term.isEmpty else {
                return missingArg(request, name: "term")
            }
            let entry = await Task.detached(priority: .userInitiated) {
                DictionaryService.entry(for: term, in: .dictionary)
            }.value
            guard let entry else {
                return notFound(request, what: "definition for '\(term)'")
            }
            let lines = entry.blocks.compactMap { block -> String? in
                switch block {
                case .headword(let word, _, let pronunciation):
                    return [word, pronunciation].compactMap { $0 }.joined(separator: " ")
                case .partOfSpeech(let runs), .sense(_, let runs), .subsense(let runs),
                     .note(let runs), .phrase(let runs), .example(let runs), .paragraph(let runs):
                    let joined = runs.map(\.text).joined()
                    return joined.isEmpty ? nil : joined
                case .section(let title):
                    return title
                }
            }
            return ok(request, data: .object([
                "term": .string(entry.term),
                "entries": .array(lines.prefix(40).map(JSONValue.string))
            ]))

        case "files.search":
            guard let query = request.args["query"]?.stringValue,
                  let prepared = FileSearchQuery.prepare(query) else {
                return missingArg(request, name: "query")
            }
            let matches = core.fileIndexer.index.search(prepared, filter: .all)
            let slice = Array(matches.prefix(limit))
            return ok(request, truncated: matches.count > slice.count, data: .array(slice.map { item in
                .object([
                    "path": .string(item.id),
                    "name": .string(item.name),
                    "parentPath": .string(item.parentPath),
                    "isDirectory": .bool(item.isDirectory)
                ])
            }))

        case "calendar.list":
            let fromDate = request.args["from"]?.stringValue.flatMap(parseISO)
            let toDate = request.args["to"]?.stringValue.flatMap(parseISO)
            let events = core.calendarStore.events.filter { event in
                if let fromDate, event.end < fromDate { return false }
                if let toDate, event.start > toDate { return false }
                return true
            }
            let slice = Array(events.prefix(limit))
            let iso = ISO8601DateFormatter()
            return ok(request, truncated: events.count > slice.count, data: .array(slice.map { event in
                .object([
                    "id": .string(event.id),
                    "title": .string(event.title),
                    "start": .string(iso.string(from: event.start)),
                    "end": .string(iso.string(from: event.end)),
                    "isAllDay": .bool(event.isAllDay),
                    "isDeclined": .bool(event.isDeclined),
                    "calendarName": .string(event.calendarName)
                ])
            }))

        case "windows.list":
            let items = Array(core.windowSwitch.snapshot.prefix(limit))
            return ok(request, truncated: core.windowSwitch.snapshot.count > items.count,
                      data: .array(items.map { win in
                          .object([
                              "handle": .int(Int64(win.handle)),
                              "appName": .string(win.appName),
                              "bundleID": .string(win.bundleID),
                              "title": .string(win.title),
                              "isMinimized": .bool(win.isMinimized)
                          ])
                      }))

        case "rooms.list":
            return ok(request, data: .array(core.rooms.rooms.map { room in
                .object([
                    "id": .string(room.id.uuidString),
                    "name": .string(room.name),
                    "windowCount": .int(Int64(room.windows.count)),
                    "layout": .string(room.layout.rawValue)
                ])
            }))

        case "layouts.list":
            return ok(request, data: .array(core.windowLayouts.layouts.map { layout in
                .object([
                    "id": .string(layout.id.uuidString),
                    "name": .string(layout.name),
                    "entryCount": .int(Int64(layout.entries.count))
                ])
            }))

        case "focus.status":
            let focus = core.focusTimerCoordinator
            return ok(request, data: .object([
                "mode": .string(String(describing: focus.mode)),
                "status": .string(String(describing: focus.status)),
                "remainingSeconds": .int(Int64(focus.remainingSeconds)),
                "totalSeconds": .int(Int64(focus.totalSeconds)),
                "isActive": .bool(focus.isActive),
                "formattedRemaining": .string(focus.formattedRemaining)
            ]))

        case "commands.list":
            let builtIn = CommandID.allCases
                .filter { !AgentControlCatalog.isHardDenied($0.rawValue) }
                .map { JSONValue.object(["id": .string($0.rawValue), "kind": .string("builtIn")]) }
            let custom = core.customCommands.commands
                .filter { !AgentControlCatalog.isHardDenied($0.name) }
                .map { JSONValue.object([
                    "id": .string($0.id.uuidString),
                    "name": .string($0.name),
                    "kind": .string("custom")
                ]) }
            let combined = builtIn + custom
            return ok(request, truncated: combined.count > limit, data: .array(Array(combined.prefix(limit))))

        case "dictation.models":
            return ok(request, data: .array(DictationModel.allCases.map { model in
                .object([
                    "id": .string(model.rawValue),
                    "title": .string(model.title)
                ])
            }))

        case "dictation.history":
            let records = TranscriptStore().search(query: "", limit: limit)
            let iso = ISO8601DateFormatter()
            return ok(request, data: .array(records.map { rec in
                .object([
                    "id": .string(rec.id.uuidString),
                    "kind": .string(String(describing: rec.kind)),
                    "title": .string(rec.title),
                    "createdAt": .string(iso.string(from: rec.createdAt)),
                    "duration": .double(rec.duration),
                    "preview": .string(truncate(rec.text, maxBytes: Self.previewLimit))
                ])
            }))

        case "dictation.export":
            guard let idString = request.args["id"]?.stringValue, let uuid = UUID(uuidString: idString) else {
                return missingArg(request, name: "id")
            }
            let record = TranscriptStore().search(query: "", limit: 200).first(where: { $0.id == uuid })
            guard let record else {
                return notFound(request, what: "transcript '\(idString)'")
            }
            let format = request.args["format"]?.stringValue?.lowercased() ?? "md"
            return ok(request, data: .object([
                "id": .string(record.id.uuidString),
                "title": .string(record.title),
                "format": .string(format),
                "content": .string(truncate(record.text, maxBytes: Self.fullContentLimit))
            ]))

        case "stats.summary":
            return ok(request, data: .object([
                "clipboardCount": .int(Int64(core.clipboardStore.items.count)),
                "notesCount": .int(Int64(core.notesStore.summaries.count)),
                "snippetsCount": .int(Int64(core.snippetsStore.snippets.count)),
                "quicklinksCount": .int(Int64(core.quicklinks.quicklinks.count)),
                "roomsCount": .int(Int64(core.rooms.rooms.count)),
                "layoutsCount": .int(Int64(core.windowLayouts.layouts.count))
            ]))

        default:
            return .failure(
                id: request.id,
                channel: channel,
                command: request.command,
                dryRun: request.dryRun,
                error: AgentControlError(
                    code: .tierDisabled,
                    message: "Command '\(request.command)' is not yet wired in the read-only MVP dispatcher.",
                    suggestedFix: "Use Tier 0/1 read-only commands for now; Phase 4 adds write/UI/AI handlers."
                )
            )
        }
    }

    // MARK: - Helpers

    private func resolvedLimit(_ args: [String: JSONValue]) -> Int {
        guard let raw = args["limit"]?.intValue else { return Self.defaultLimit }
        return max(1, min(Int(raw), Self.maxLimit))
    }

    private func ok(_ request: AgentControlRequest, truncated: Bool = false, data: JSONValue) -> AgentControlResponse {
        .success(id: request.id, channel: channel, command: request.command,
                 dryRun: request.dryRun, truncated: truncated, data: data)
    }

    private func missingArg(_ request: AgentControlRequest, name: String) -> AgentControlResponse {
        .failure(
            id: request.id, channel: channel, command: request.command,
            error: AgentControlError(
                code: .invalidInput,
                message: "Missing or invalid required argument '\(name)'.",
                suggestedFix: "Run 'szcast-cli schema \(request.command)' to check arguments."
            )
        )
    }

    private func notFound(_ request: AgentControlRequest, what: String) -> AgentControlResponse {
        .failure(
            id: request.id, channel: channel, command: request.command,
            error: AgentControlError(
                code: .notFound,
                message: "Could not find \(what).",
                suggestedFix: "Run the corresponding list command to get valid IDs."
            )
        )
    }

    private func clipboardJSON(_ item: ClipboardItem, maxText: Int) -> JSONValue {
        let iso = ISO8601DateFormatter()
        var obj: [String: JSONValue] = [
            "id": .string(item.id.uuidString),
            "kind": .string(item.kind.rawValue),
            "createdAt": .string(iso.string(from: item.createdAt)),
            "isPinned": .bool(item.isPinned)
        ]
        if let bundle = item.sourceBundleID { obj["sourceBundleID"] = .string(bundle) }
        if let text = item.text { obj["text"] = .string(truncate(text, maxBytes: maxText)) }
        if let filePath = item.filePath { obj["filePath"] = .string(filePath) }
        return .object(obj)
    }

    private func noteSummaryJSON(_ note: NoteSummary) -> JSONValue {
        let iso = ISO8601DateFormatter()
        var obj: [String: JSONValue] = [
            "id": .string(note.id.rawValue),
            "title": .string(note.title),
            "modifiedAt": .string(iso.string(from: note.modifiedAt))
        ]
        if let firstLine = note.firstLine { obj["firstLine"] = .string(firstLine) }
        return .object(obj)
    }

    private func snippetJSON(_ item: StoredSnippet) -> JSONValue {
        var obj: [String: JSONValue] = [
            "id": .string(item.id),
            "name": .string(item.snippet.name),
            "isEnabled": .bool(item.snippet.isEnabled),
            "isPinned": .bool(item.snippet.isPinned),
            "preview": .string(truncate(item.snippet.text, maxBytes: Self.previewLimit))
        ]
        if let keyword = item.snippet.keyword { obj["keyword"] = .string(keyword) }
        if let folder = item.snippet.folder { obj["folder"] = .string(folder) }
        return .object(obj)
    }

    private func quicklinkJSON(_ item: Quicklink) -> JSONValue {
        var obj: [String: JSONValue] = [
            "id": .string(item.id.uuidString),
            "name": .string(item.name),
            "link": .string(item.link),
            "isEnabled": .bool(item.isEnabled)
        ]
        if let bundle = item.openWithBundleID { obj["openWithBundleID"] = .string(bundle) }
        return .object(obj)
    }

    private func truncate(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var used = 0
        var end = text.startIndex
        for ch in text {
            let size = String(ch).utf8.count
            if used + size > maxBytes { break }
            used += size
            end = text.index(after: end)
        }
        return String(text[..<end]) + "…"
    }

    private func parseISO(_ value: String) -> Date? {
        ISO8601DateFormatter().date(from: value)
    }
}
