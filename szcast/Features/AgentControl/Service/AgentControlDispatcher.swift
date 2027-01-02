import AppKit
import Foundation
import SzcastAgentControlCore
import SzcastCalcCore
import SzcastNotesCore
import SzcastURLCore

/// `@MainActor` adapter executing Tier 0–3 `szcast-cli` commands against live `AppCore` stores.
@MainActor
final class AgentControlDispatcher {
    private typealias JSONValue = SzcastAgentControlCore.JSONValue
    private static let defaultLimit = 25
    private static let maxLimit = 100
    private static let previewLimit = 512
    private static let fullContentLimit = 32 * 1024
    private static let allowedQuicklinkSchemes: Set<String> = ["http", "https", "mailto"]

    private weak var core: AppCore?
    let channel: AgentControlChannel
    let socketPath: String

    init(core: AppCore, channel: AgentControlChannel, socketPath: String) {
        self.core = core
        self.channel = channel
        self.socketPath = socketPath
    }

    /// Exhaustive `CommandID` allowlist so new commands fail to compile until classified.
    static func isCommandAllowed(_ id: CommandID) -> Bool {
        switch id {
        case .runShellCommand, .totp, .generateDuckAddress, .keesz, .bitwarden, .autofillLogin, .quit:
            return false
        case .quickAI, .fixGrammar, .rewrite, .makeShorter, .makeLonger, .simplify, .changeTone,
             .toneProfessional, .toneCasual, .toneDirect, .toneAcademic, .toneDiplomatic, .translate,
             .summarize, .explain, .findActionItems, .convertTypeScript, .slackReply, .emailReply,
             .summarizeYouTube, .calculatorHistory, .clipboardHistory, .pasteSequentially,
             .searchEmoji, .searchFiles, .searchMenuItems, .rexNewSession, .rexNewTab, .rexTabInFolder,
             .rexSplitRight, .rexSplitBelow, .switchWindows, .switchWindowsBackwards, .openCamera,
             .openInBrowser, .createCustomCommand, .searchCustomCommands, .define, .joinNextMeeting,
             .mySchedule, .createEvent, .copyMeetingLink, .openInCalendar, .showNotes, .createNote,
             .createDailyNote, .searchNotes, .createWindowLayout, .captureWindowLayout, .switchRoom,
             .createRoom, .switchToPreviousRoom, .tidyCurrentRoom, .createQuicklink,
             .searchQuicklinks, .importQuicklinks, .exportQuicklinks, .searchSnippets, .createSnippet,
             .exportSettings, .importSettings, .importFromRaycast, .checkForUpdates, .settings,
             .about, .changelog, .focusTimer, .captureScreenText, .askAIAboutScreenArea, .scanQRCode,
             .cleanClipboardURL, .saveToSystemsReader, .saveBrowserTabToSystemsReader,
             .saveClipboardToSystemsReader, .saveSelectionToSystemsReader, .cleanKeyboard,
             .systemStats, .wrapped2026, .dictationInsights, .switchTranscriptionModel,
             .transcriptStudio, .recordMeeting, .transcribeMediaURL:
            return true
        }
    }

    static func isPaletteModeAllowed(_ mode: PaletteMode) -> Bool {
        switch mode {
        case .totp, .duckDuckGoEmail, .keesz, .bitwarden:
            return false
        default:
            return true
        }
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
        // MARK: Tier 0 — Discovery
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

        // MARK: Tier 1 — Read-Only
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
            return ok(
                request, truncated: items.count > slice.count,
                data: .array(slice.map { snippetJSON($0, store: core.snippetsStore) }))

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
            return ok(
                request, truncated: matches.count > slice.count,
                data: .array(slice.map { snippetJSON($0, store: core.snippetsStore) }))

        case "snippets.get":
            guard let id = request.args["id"]?.stringValue, !id.isEmpty else {
                return missingArg(request, name: "id")
            }
            guard let item = resolveSnippet(id, store: core.snippetsStore) else {
                return notFound(request, what: "snippet '\(id)'")
            }
            return ok(request, data: snippetJSON(item, includeText: true, store: core.snippetsStore))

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
                return invalidArg(request, message: "Could not evaluate '\(expr)'.")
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
                return invalidArg(request, message: message)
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
            let source: [WindowSwitchEntry]
            if !core.windowSwitch.snapshot.isEmpty {
                source = core.windowSwitch.snapshot
            } else if Permissions.isAccessibilityTrusted() {
                source = WindowSwitchOrder.sorted(
                    WindowSwitchSweep.snapshot(ranks: WindowZOrder.appRanks()).entries)
            } else {
                source = []
            }
            let items = Array(source.prefix(limit))
            return ok(request, truncated: source.count > items.count,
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
            return ok(request, data: focusStatusJSON(core.focusTimerCoordinator))

        case "commands.list":
            let builtIn = CommandID.allCases
                .filter(Self.isCommandAllowed)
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
                .object(["id": .string(model.rawValue), "title": .string(model.title)])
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

        // MARK: Tier 2 — Safe Headless Mutations
        case "notes.create":
            return handleNotesCreate(request, core: core)
        case "notes.append":
            return handleNotesAppend(request, core: core)
        case "notes.update":
            return handleNotesUpdate(request, core: core)
        case "snippets.create":
            return await handleSnippetsCreate(request, core: core)
        case "snippets.update":
            return await handleSnippetsUpdate(request, core: core)
        case "snippets.delete":
            return await handleSnippetsDelete(request, core: core)
        case "quicklinks.create":
            return handleQuicklinksCreate(request, core: core)
        case "quicklinks.delete":
            return handleQuicklinksDelete(request, core: core)
        case "clipboard.copy":
            return handleClipboardCopy(request)
        case "clipboard.pin":
            return handleClipboardPin(request, core: core, pin: true)
        case "clipboard.unpin":
            return handleClipboardPin(request, core: core, pin: false)
        case "clipboard.clean-url":
            guard let raw = request.args["url"]?.stringValue, !raw.isEmpty else {
                return missingArg(request, name: "url")
            }
            let result = URLSanitizer.sanitize(raw)
            return ok(request, data: .object([
                "originalURL": .string(result.originalURL),
                "cleanURL": .string(result.cleanURL),
                "removedParameters": .array(result.removedParameters.map(JSONValue.string)),
                "wasUnwrapped": .bool(result.wasUnwrapped)
            ]))
        case "focus.start":
            let minutes = request.args["minutes"]?.intValue.map { max(1, min(Int($0), 240)) }
            if request.dryRun {
                return ok(request, data: .object([
                    "action": .string("focus.start"),
                    "minutes": minutes.map { .int(Int64($0)) } ?? .null
                ]))
            }
            core.focusTimerCoordinator.start(mode: .work, customDuration: minutes.map { $0 * 60 })
            return ok(request, data: focusStatusJSON(core.focusTimerCoordinator))
        case "focus.pause":
            if !request.dryRun { core.focusTimerCoordinator.pause() }
            return ok(request, data: focusStatusJSON(core.focusTimerCoordinator))
        case "focus.resume":
            if !request.dryRun { core.focusTimerCoordinator.resume() }
            return ok(request, data: focusStatusJSON(core.focusTimerCoordinator))
        case "focus.stop":
            if !request.dryRun { core.focusTimerCoordinator.reset() }
            return ok(request, data: focusStatusJSON(core.focusTimerCoordinator))
        case "rooms.switch":
            return handleRoomsSwitch(request, core: core)
        case "rooms.previous":
            if !request.dryRun { core.roomCoordinator.enterPreviousRoom() }
            return ok(request, data: .object(["action": .string("rooms.previous")]))
        case "rooms.tidy":
            if !request.dryRun { core.roomCoordinator.tidyCurrentRoom() }
            return ok(request, data: .object(["action": .string("rooms.tidy")]))
        case "layouts.apply":
            return handleLayoutsApply(request, core: core)
        case "window.move":
            return handleWindowMove(request, core: core)
        case "dictation.start":
            guard core.dictationCoordinator.phase == .idle else {
                return conflict(request, message: "Dictation is already active.")
            }
            if !request.dryRun { _ = core.dictationCoordinator.startFromIntent() }
            return ok(request, data: .object(["action": .string("dictation.start")]))
        case "dictation.stop":
            if !request.dryRun { core.dictationCoordinator.released() }
            return ok(request, data: .object(["action": .string("dictation.stop")]))
        case "dictation.cancel":
            if !request.dryRun { core.dictationCoordinator.cancel() }
            return ok(request, data: .object(["action": .string("dictation.cancel")]))
        case "system.volume":
            guard let level = request.args["level"]?.intValue, (0...100).contains(level) else {
                return invalidArg(request, message: "'level' must be an integer between 0 and 100.")
            }
            if !request.dryRun { core.systemActionCoordinator.setVolume(Double(level)) }
            return ok(request, data: .object(["level": .int(level)]))
        case "system.mute":
            guard let state = request.args["state"]?.stringValue?.lowercased(),
                  state == "on" || state == "off" else {
                return invalidArg(request, message: "'state' must be 'on' or 'off'.")
            }
            let muted = state == "on"
            if !request.dryRun {
                do {
                    try SystemActionRunner.setOutputMuted(muted)
                } catch {
                    return internalError(request, message: String(describing: error))
                }
            }
            return ok(request, data: .object(["muted": .bool(muted)]))

        // MARK: Tier 3 — UI, External & AI Actions
        case "palette.open":
            return handlePaletteOpen(request, core: core)
        case "quicklink.open":
            return handleQuicklinkOpen(request, core: core)
        case "app.open":
            return handleAppOpen(request)
        case "shortcut.run":
            return await handleShortcutRun(request)
        case "command.run":
            return handleCommandRun(request, core: core)
        case "ai.prompt":
            return await handleAIPrompt(request, core: core)

        default:
            return invalidArg(request, message: "Unhandled command '\(command)'.")
        }
    }

    // MARK: - Tier 2 Implementations

    private func handleNotesCreate(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let title = request.args["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return missingArg(request, name: "title")
        }
        let body = request.args["body"]?.stringValue ?? ""
        if request.dryRun {
            return ok(request, data: .object([
                "action": .string("notes.create"),
                "title": .string(title),
                "bodyBytes": .int(Int64(body.utf8.count))
            ]))
        }
        do {
            let doc = try core.notesStore.createHeadless(title: title, source: body)
            return ok(request, data: .object(["id": .string(doc.id.rawValue), "title": .string(title)]))
        } catch {
            return internalError(request, message: "Could not create note: \(error)")
        }
    }

    private func handleNotesAppend(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let rawID = request.args["id"]?.stringValue, !rawID.isEmpty else {
            return missingArg(request, name: "id")
        }
        guard let text = request.args["text"]?.stringValue, !text.isEmpty else {
            return missingArg(request, name: "text")
        }
        let noteID = NoteID(rawValue: rawID)
        guard let loaded = core.notesStore.readDocumentWithRevision(id: noteID) else {
            return notFound(request, what: "note '\(rawID)'")
        }
        let separator = loaded.document.source.isEmpty || loaded.document.source.hasSuffix("\n") ? "" : "\n"
        let updated = loaded.document.source + separator + text
        if request.dryRun {
            return ok(request, data: .object([
                "action": .string("notes.append"),
                "id": .string(rawID),
                "addedBytes": .int(Int64(text.utf8.count))
            ]))
        }
        do {
            _ = try core.notesStore.saveHeadless(
                id: noteID,
                source: updated,
                expectation: .matching(loaded.revision)
            )
            return ok(request, data: .object(["id": .string(rawID), "bytes": .int(Int64(updated.utf8.count))]))
        } catch let failure {
            if case .externalConflict = failure {
                return conflict(request, message: "Note '\(rawID)' changed concurrently; re-read and retry.")
            }
            return internalError(request, message: String(describing: failure))
        }
    }

    private func handleNotesUpdate(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let rawID = request.args["id"]?.stringValue, !rawID.isEmpty else {
            return missingArg(request, name: "id")
        }
        let noteID = NoteID(rawValue: rawID)
        guard let loaded = core.notesStore.readDocumentWithRevision(id: noteID) else {
            return notFound(request, what: "note '\(rawID)'")
        }
        let newSource = request.args["body"]?.stringValue ?? loaded.document.source
        if request.dryRun {
            return ok(request, data: .object([
                "action": .string("notes.update"),
                "id": .string(rawID),
                "bytes": .int(Int64(newSource.utf8.count))
            ]))
        }
        do {
            _ = try core.notesStore.saveHeadless(
                id: noteID,
                source: newSource,
                expectation: .matching(loaded.revision)
            )
            return ok(request, data: .object(["id": .string(rawID), "bytes": .int(Int64(newSource.utf8.count))]))
        } catch let failure {
            if case .externalConflict = failure {
                return conflict(request, message: "Note '\(rawID)' changed concurrently; re-read and retry.")
            }
            return internalError(request, message: String(describing: failure))
        }
    }

    private func handleSnippetsCreate(_ request: AgentControlRequest, core: AppCore) async -> AgentControlResponse {
        guard let name = request.args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return missingArg(request, name: "name")
        }
        guard let text = request.args["text"]?.stringValue, !text.isEmpty else {
            return missingArg(request, name: "text")
        }
        let keyword = request.args["keyword"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let keyword, !keyword.isEmpty,
           core.snippetsStore.snippets.contains(where: { $0.snippet.keyword == keyword }) {
            return conflict(request, message: "Snippet keyword '\(keyword)' is already in use.")
        }
        if request.dryRun {
            var obj: [String: JSONValue] = ["action": .string("snippets.create"), "name": .string(name)]
            if let keyword, !keyword.isEmpty { obj["keyword"] = .string(keyword) }
            return ok(request, data: .object(obj))
        }
        let snippet = Snippet(name: name, text: text, keyword: (keyword?.isEmpty == false) ? keyword : nil)
        do {
            let stored = try await core.snippetsStore.create(snippet)
            return ok(request, data: snippetJSON(stored, includeText: true, store: core.snippetsStore))
        } catch {
            return internalError(request, message: String(describing: error))
        }
    }

    private func handleSnippetsUpdate(_ request: AgentControlRequest, core: AppCore) async -> AgentControlResponse {
        guard let id = request.args["id"]?.stringValue, !id.isEmpty else {
            return missingArg(request, name: "id")
        }
        guard var stored = resolveSnippet(id, store: core.snippetsStore) else {
            return notFound(request, what: "snippet '\(id)'")
        }
        if let name = request.args["name"]?.stringValue { stored.snippet.name = name }
        if let text = request.args["text"]?.stringValue { stored.snippet.text = text }
        if let keyword = request.args["keyword"]?.stringValue {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, core.snippetsStore.snippets.contains(where: {
                $0.id != stored.id && $0.snippet.keyword == trimmed
            }) {
                return conflict(request, message: "Snippet keyword '\(trimmed)' is already in use.")
            }
            stored.snippet.keyword = trimmed.isEmpty ? nil : trimmed
        }
        if request.dryRun {
            return ok(request, data: snippetJSON(stored, includeText: true, store: core.snippetsStore))
        }
        do {
            let saved = try await core.snippetsStore.save(stored)
            return ok(request, data: snippetJSON(saved, includeText: true, store: core.snippetsStore))
        } catch {
            return internalError(request, message: String(describing: error))
        }
    }

    private func handleSnippetsDelete(_ request: AgentControlRequest, core: AppCore) async -> AgentControlResponse {
        guard let id = request.args["id"]?.stringValue, !id.isEmpty else {
            return missingArg(request, name: "id")
        }
        guard let stored = resolveSnippet(id, store: core.snippetsStore) else {
            return notFound(request, what: "snippet '\(id)'")
        }
        let publicID = snippetPublicID(stored, store: core.snippetsStore)
        if request.dryRun {
            return ok(request, data: .object(["action": .string("snippets.delete"), "id": .string(publicID)]))
        }
        do {
            try await core.snippetsStore.delete(id: stored.id)
            return ok(request, data: .object(["deleted": .bool(true), "id": .string(publicID)]))
        } catch {
            return internalError(request, message: String(describing: error))
        }
    }

    private func handleQuicklinksCreate(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let name = request.args["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return missingArg(request, name: "name")
        }
        guard let rawURL = request.args["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              let scheme = URL(string: rawURL)?.scheme?.lowercased(),
              Self.allowedQuicklinkSchemes.contains(scheme) else {
            return invalidArg(request, message: "Quicklink URL must use http, https, or mailto.")
        }
        if request.dryRun {
            return ok(request, data: .object([
                "action": .string("quicklinks.create"),
                "name": .string(name),
                "link": .string(rawURL)
            ]))
        }
        let draft = Quicklink(id: UUID(), name: name, link: rawURL)
        do {
            let added = try core.quicklinks.add(draft)
            core.quicklinkCoordinator.applyQuicklinksPresence()
            return ok(request, data: quicklinkJSON(added))
        } catch {
            return internalError(request, message: String(describing: error))
        }
    }

    private func handleQuicklinksDelete(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let idString = request.args["id"]?.stringValue, let uuid = UUID(uuidString: idString) else {
            return missingArg(request, name: "id")
        }
        guard core.quicklinks.quicklink(id: uuid) != nil else {
            return notFound(request, what: "quicklink '\(idString)'")
        }
        if request.dryRun {
            return ok(request, data: .object(["action": .string("quicklinks.delete"), "id": .string(idString)]))
        }
        do {
            try core.quicklinks.remove(id: uuid)
            core.quicklinkCoordinator.applyQuicklinksPresence()
            return ok(request, data: .object(["deleted": .bool(true), "id": .string(idString)]))
        } catch {
            return internalError(request, message: String(describing: error))
        }
    }

    private func handleClipboardCopy(_ request: AgentControlRequest) -> AgentControlResponse {
        guard let text = request.args["text"]?.stringValue else {
            return missingArg(request, name: "text")
        }
        let concealed = request.args["concealed"]?.boolValue == true
        if request.dryRun {
            return ok(request, data: .object([
                "action": .string("clipboard.copy"),
                "bytes": .int(Int64(text.utf8.count)),
                "concealed": .bool(concealed)
            ]))
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if concealed {
            pasteboard.setString("", forType: .init("org.nspasteboard.ConcealedType"))
            pasteboard.setString("", forType: .init("de.petermaurer.TransientPasteboardType"))
        }
        return ok(request, data: .object([
            "copied": .bool(true),
            "bytes": .int(Int64(text.utf8.count)),
            "concealed": .bool(concealed)
        ]))
    }

    private func handleClipboardPin(
        _ request: AgentControlRequest,
        core: AppCore,
        pin: Bool
    ) -> AgentControlResponse {
        guard let idString = request.args["id"]?.stringValue, let uuid = UUID(uuidString: idString) else {
            return missingArg(request, name: "id")
        }
        guard let item = core.clipboardStore.items.first(where: { $0.id == uuid }) else {
            return notFound(request, what: "clipboard entry '\(idString)'")
        }
        if !request.dryRun && item.isPinned != pin {
            core.clipboardStore.togglePinned(item)
        }
        return ok(request, data: .object(["id": .string(idString), "isPinned": .bool(pin)]))
    }

    private func handleRoomsSwitch(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let target = request.args["target"]?.stringValue, !target.isEmpty else {
            return missingArg(request, name: "target")
        }
        let room = UUID(uuidString: target).flatMap { core.rooms.room(id: $0) }
            ?? core.rooms.room(named: target)
        guard let room else { return notFound(request, what: "room '\(target)'") }
        if !request.dryRun { core.roomCoordinator.enterRoom(id: room.id) }
        return ok(request, data: .object(["id": .string(room.id.uuidString), "name": .string(room.name)]))
    }

    private func handleLayoutsApply(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let target = request.args["target"]?.stringValue, !target.isEmpty else {
            return missingArg(request, name: "target")
        }
        let layout = UUID(uuidString: target).flatMap { core.windowLayouts.layout(id: $0) }
            ?? core.windowLayouts.layouts.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
        guard let layout else { return notFound(request, what: "layout '\(target)'") }
        if !request.dryRun { core.windowLayoutCoordinator.runWindowLayout(id: layout.id) }
        return ok(request, data: .object(["id": .string(layout.id.uuidString), "name": .string(layout.name)]))
    }

    private func handleWindowMove(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let placement = request.args["placement"]?.stringValue, !placement.isEmpty else {
            return missingArg(request, name: "placement")
        }
        guard let preset = WindowCommand.ID(rawValue: placement) else {
            return invalidArg(request, message: "Unknown window preset '\(placement)'.")
        }
        if !request.dryRun { core.windowCommandCoordinator.runWindowCommand(id: preset) }
        return ok(request, data: .object(["placement": .string(preset.rawValue)]))
    }

    // MARK: - Tier 3 Implementations

    private func handlePaletteOpen(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        let modeName = request.args["mode"]?.stringValue ?? "launcher"
        guard let mode = PaletteMode(rawValue: modeName) else {
            return invalidArg(request, message: "Unknown palette mode '\(modeName)'.")
        }
        guard Self.isPaletteModeAllowed(mode) else {
            return .failure(
                id: request.id, channel: channel, command: request.command,
                error: AgentControlError(
                    code: .hardDenied,
                    message: "Palette mode '\(modeName)' is permanently blocked by security policy.",
                    suggestedFix: "Open sensitive vaults directly in the szcast UI."
                )
            )
        }
        let query = request.args["query"]?.stringValue
        if !request.dryRun {
            core.paletteCoordinator.togglePalette(mode: mode, seeding: query)
        }
        return ok(request, data: .object(["mode": .string(mode.rawValue)]))
    }

    private func handleQuicklinkOpen(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let target = request.args["target"]?.stringValue, !target.isEmpty else {
            return missingArg(request, name: "target")
        }
        let link = UUID(uuidString: target).flatMap { core.quicklinks.quicklink(id: $0) }
            ?? core.quicklinks.quicklinks.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
        guard let link else { return notFound(request, what: "quicklink '\(target)'") }
        if !request.dryRun {
            core.quicklinkCoordinator.openQuicklink(id: link.id, filling: "")
        }
        return ok(request, data: quicklinkJSON(link))
    }

    private func handleAppOpen(_ request: AgentControlRequest) -> AgentControlResponse {
        guard let target = request.args["target"]?.stringValue, !target.isEmpty else {
            return missingArg(request, name: "target")
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) else {
            return notFound(request, what: "application '\(target)'")
        }
        if !request.dryRun {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        }
        return ok(request, data: .object(["bundleID": .string(target), "path": .string(appURL.path)]))
    }

    private func handleShortcutRun(_ request: AgentControlRequest) async -> AgentControlResponse {
        guard let target = request.args["target"]?.stringValue, !target.isEmpty else {
            return missingArg(request, name: "target")
        }
        do {
            let list = try await AppleShortcutRunner.list()
            guard let shortcut = list.first(where: {
                $0.id.uuidString.caseInsensitiveCompare(target) == .orderedSame
                    || $0.name.caseInsensitiveCompare(target) == .orderedSame
            }) else {
                return notFound(request, what: "Apple Shortcut '\(target)'")
            }
            if !request.dryRun {
                try await AppleShortcutRunner.run(id: shortcut.id)
            }
            return ok(request, data: .object([
                "id": .string(shortcut.id.uuidString),
                "name": .string(shortcut.name)
            ]))
        } catch {
            return internalError(request, message: String(describing: error))
        }
    }

    private func handleCommandRun(_ request: AgentControlRequest, core: AppCore) -> AgentControlResponse {
        guard let target = request.args["target"]?.stringValue, !target.isEmpty else {
            return missingArg(request, name: "target")
        }
        guard let commandID = CommandID(rawValue: target) else {
            return notFound(request, what: "command '\(target)'")
        }
        guard Self.isCommandAllowed(commandID) else {
            return .failure(
                id: request.id, channel: channel, command: request.command,
                error: AgentControlError(
                    code: .hardDenied,
                    message: "Command '\(target)' is permanently blocked by security policy.",
                    suggestedFix: "Use the szcast app UI directly."
                )
            )
        }
        if !request.dryRun {
            core.launcherCoordinator.runCommand(commandID)
        }
        return ok(request, data: .object(["id": .string(commandID.rawValue)]))
    }

    private func handleAIPrompt(_ request: AgentControlRequest, core: AppCore) async -> AgentControlResponse {
        guard let text = request.args["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return missingArg(request, name: "text")
        }
        if request.dryRun {
            return ok(request, data: .object([
                "action": .string("ai.prompt"),
                "promptBytes": .int(Int64(text.utf8.count))
            ]))
        }
        do {
            let answer = try await core.runWorkflowAIPrompt(text)
            return ok(request, data: .object(["output": .string(truncate(answer, maxBytes: Self.fullContentLimit))]))
        } catch {
            return internalError(request, message: String(describing: error))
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

    private func invalidArg(_ request: AgentControlRequest, message: String) -> AgentControlResponse {
        .failure(
            id: request.id, channel: channel, command: request.command,
            error: AgentControlError(
                code: .invalidInput,
                message: message,
                suggestedFix: "Run 'szcast-cli schema \(request.command)' to inspect valid values."
            )
        )
    }

    private func conflict(_ request: AgentControlRequest, message: String) -> AgentControlResponse {
        .failure(
            id: request.id, channel: channel, command: request.command,
            error: AgentControlError(
                code: .conflictOrBusy,
                message: message,
                suggestedFix: "Re-read state and retry."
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

    private func internalError(_ request: AgentControlRequest, message: String) -> AgentControlResponse {
        .failure(
            id: request.id, channel: channel, command: request.command,
            error: AgentControlError(
                code: .internalError,
                message: message,
                suggestedFix: "Inspect szcast logs and retry."
            )
        )
    }

    private func focusStatusJSON(_ focus: FocusTimerCoordinator) -> JSONValue {
        .object([
            "mode": .string(String(describing: focus.mode)),
            "status": .string(String(describing: focus.status)),
            "remainingSeconds": .int(Int64(focus.remainingSeconds)),
            "totalSeconds": .int(Int64(focus.totalSeconds)),
            "isActive": .bool(focus.isActive),
            "formattedRemaining": .string(focus.formattedRemaining)
        ])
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

    private func snippetPublicID(_ item: StoredSnippet, store: SnippetsStore) -> String {
        let rootPath = store.snippetsDirectory.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let fullPath = item.fileURL.standardizedFileURL.path
        if fullPath.hasPrefix(prefix) {
            return String(fullPath.dropFirst(prefix.count))
        }
        return item.fileURL.lastPathComponent
    }

    private func resolveSnippet(_ rawID: String, store: SnippetsStore) -> StoredSnippet? {
        store.snippets.first {
            $0.id == rawID || snippetPublicID($0, store: store) == rawID
        }
    }

    private func snippetJSON(
        _ item: StoredSnippet, includeText: Bool = false, store: SnippetsStore
    ) -> JSONValue {
        var obj: [String: JSONValue] = [
            "id": .string(snippetPublicID(item, store: store)),
            "name": .string(item.snippet.name),
            "isEnabled": .bool(item.snippet.isEnabled),
            "isPinned": .bool(item.snippet.isPinned),
            "preview": .string(truncate(item.snippet.text, maxBytes: Self.previewLimit))
        ]
        if includeText { obj["text"] = .string(item.snippet.text) }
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
