import Foundation
import OSLog

/// Notetaker AI router: Groq primary, configured szcast AI providers as fallbacks, never S1-mini.
@MainActor
enum NotetakerAIService {
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "NotetakerAI")
    private static let groqEndpoint = URL(string: "https://api.groq.com/openai/v1/chat/completions")!

    enum Failure: LocalizedError {
        case noProvidersAvailable
        case allProvidersFailed(String)

        var errorDescription: String? {
            switch self {
            case .noProvidersAvailable:
                return String(localized: "No AI providers available. Configure Groq or another AI provider in szcast Settings.")
            case .allProvidersFailed(let detail):
                return detail
            }
        }
    }

    struct StructuredNotes: Sendable {
        var title: String
        var summary: String
        var actionItems: [String]
        var decisions: [String]
        var openQuestions: [String]
        var providerLabel: String
    }

    struct CrossMeetingAnswer: Sendable {
        var answer: String
        var citedRecordIDs: [UUID]
        var providerLabel: String
    }

    enum FollowUpFormat: String, CaseIterable, Identifiable, Sendable {
        case email = "Follow-Up Email"
        case slack = "Slack Recap"

        var id: String { rawValue }
        var title: String {
            switch self {
            case .email: String(localized: "Follow-Up Email")
            case .slack: String(localized: "Slack Recap")
            }
        }
    }

    struct RouteCandidate {
        enum Target {
            case directGroq(apiKey: String, model: String)
            case aiSelection(AIModelSelection)
        }

        let label: String
        let isPrimary: Bool
        let target: Target
    }

    static func routeCandidates(
        settings: AppSettings,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager,
        useFallbacks: Bool = false
    ) -> [RouteCandidate] {
        guard let selection = aiSettings.notetakerModel ?? aiSettings.defaultModel else {
            return []
        }
        guard canBuildProvider(selection, aiSettings: aiSettings, subscription: subscription, installedAI: installedAI) else {
            return []
        }
        return [
            RouteCandidate(
                label: label(for: selection, aiSettings: aiSettings),
                isPrimary: true,
                target: .aiSelection(selection)
            )
        ]
    }

    static func hasAnyProvider(
        settings: AppSettings,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) -> Bool {
        !routeCandidates(
            settings: settings,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        ).isEmpty
    }

    static func availableProviderLabels(
        settings: AppSettings,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) -> [String] {
        routeCandidates(
            settings: settings,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        ).map(\.label)
    }

    static func generateStructuredNotes(
        from record: TranscriptRecord,
        template: MeetingNoteTemplate,
        autonomy: MeetingAIAutonomy,
        settings: AppSettings,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) async throws -> StructuredNotes {
        let candidates = routeCandidates(
            settings: settings,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        guard !candidates.isEmpty else { throw Failure.noProvidersAvailable }

        let transcriptText = TranscriptExporter.renderPlainText(record)
        let userThoughts = record.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let chunks = TranscriptAIService.splitIntoWordChunks(transcriptText, maxWords: 2_600)
        guard !chunks.isEmpty || !userThoughts.isEmpty else {
            return StructuredNotes(
                title: record.title,
                summary: "",
                actionItems: [],
                decisions: [],
                openQuestions: [],
                providerLabel: candidates[0].label
            )
        }

        let sectionsList = template.sections.joined(separator: ", ")
        let formatSpec = """
            Use template "\(template.name)" (\(template.guidance)).
            Autonomy policy: \(autonomy.promptDirective)
            Target sections to cover inside SUMMARY: \(sectionsList).

            Formatting rules:
            - Output clean Markdown with plain section labels (TITLE:, SUMMARY:, ACTION ITEMS:, DECISIONS:, OPEN QUESTIONS:).
            - Never wrap those top-level labels in ** or # (no **TITLE:**, no **SUMMARY**, no ## SUMMARY).
            - Inside SUMMARY, use `## Overview` and `## Key Takeaways` (plus concise `###` topic subheadings if helpful).
            - Use crisp `-` bullets with **bold** lead-ins for key themes and facts; avoid walls of prose.
            - In ACTION ITEMS, write `- [ ] **Owner**: concrete action item` (omit owner if unknown). Write `- None` if empty.
            - In DECISIONS and OPEN QUESTIONS, write concise `-` bullets (or `- None` if empty).

            Return strictly in this exact structure:
            TITLE: <concise 3-8 word title>
            SUMMARY:
            ## Overview
            <2-3 sentence executive summary grounded in the transcript and My Thoughts>

            ## Key Takeaways
            - **Topic**: crisp factual takeaway
            ACTION ITEMS:
            - [ ] **Owner**: concrete action item (or - None)
            DECISIONS:
            - key decision made (or - None)
            OPEN QUESTIONS:
            - unresolved question or risk (or - None)
            """

        if chunks.count <= 1 {
            let inputBlock = buildPromptPayload(userThoughts: userThoughts, transcript: chunks.first ?? "")
            let (raw, usedLabel) = try await executeWithFallback(
                system: "You are an expert executive meeting notetaker. "
                    + "Emit crisp, scannable Markdown grounded strictly in the provided notes and transcript. "
                    + "Never invent facts or add conversational preamble.",
                user: "\(formatSpec)\n\n\(inputBlock)",
                candidates: candidates,
                aiSettings: aiSettings,
                subscription: subscription,
                installedAI: installedAI
            )
            return parseStructuredNotes(raw, fallbackTitle: record.title, providerLabel: usedLabel)
        }

        var partials = [String]()
        var activeProvider = candidates[0].label
        for (idx, chunk) in chunks.enumerated() {
            let thoughtsHeader = idx == 0 && !userThoughts.isEmpty ? "MY THOUGHTS:\n\(userThoughts)\n\n" : ""
            let (partial, label) = try await executeWithFallback(
                system: "Extract factual meeting takeaways, decisions, action items, "
                    + "and open questions from this transcript segment.",
                user: "\(formatSpec)\n\n\(thoughtsHeader)TRANSCRIPT PART \(idx + 1)/\(chunks.count):\n\(chunk)",
                candidates: candidates,
                aiSettings: aiSettings,
                subscription: subscription,
                installedAI: installedAI
            )
            activeProvider = label
            if !partial.isEmpty { partials.append(partial) }
        }

        let mergeInput = (userThoughts.isEmpty ? "" : "MY THOUGHTS:\n\(userThoughts)\n\n")
            + "PARTIAL NOTES:\n" + partials.joined(separator: "\n\n---\n\n")
        let (merged, finalLabel) = try await executeWithFallback(
            system: "Merge partial meeting notes into one cohesive, deduplicated note without losing owners or specifics.",
            user: "\(formatSpec)\n\n\(mergeInput)",
            candidates: candidates,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        return parseStructuredNotes(
            merged,
            fallbackTitle: record.title,
            providerLabel: finalLabel.isEmpty ? activeProvider : finalLabel
        )
    }

    static func catchMeUp(
        liveTranscript: String,
        userNotes: String,
        title: String,
        settings: AppSettings,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) async throws -> (summary: String, providerLabel: String) {
        let candidates = routeCandidates(
            settings: settings,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        guard !candidates.isEmpty else { throw Failure.noProvidersAvailable }

        let words = liveTranscript.split(whereSeparator: \.isWhitespace)
        let recentSlice = words.suffix(1_800).joined(separator: " ")
        let payload = buildPromptPayload(userThoughts: userNotes, transcript: recentSlice)
        let prompt = """
            The user is currently in the meeting "\(title)" and just tapped "What did I miss?".
            Summarize what has been discussed so far—especially the most recent points, \
            any decisions made, and whether anyone asked for or assigned something to "Me".
            Respond with 4-6 crisp Markdown bullet points using **bold** lead-ins and no preamble.

            \(payload)
            """
        let (answer, label) = try await executeWithFallback(
            system: "You are a real-time meeting assistant giving a fast, ultra-clear catch-up briefing.",
            user: prompt,
            candidates: candidates,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        return (answer, label)
    }

    static func askQuestion(
        _ question: String,
        about record: TranscriptRecord,
        settings: AppSettings,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) async throws -> (answer: String, providerLabel: String) {
        let candidates = routeCandidates(
            settings: settings,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        guard !candidates.isEmpty else { throw Failure.noProvidersAvailable }

        let contextText = TranscriptExporter.renderPlainText(record)
        let chunks = TranscriptAIService.splitIntoWordChunks(contextText, maxWords: 2_600)
        let selectedContext = selectRelevantChunks(chunks, query: question, maxChunks: 4)
            .joined(separator: "\n\n")
        let thoughts = record.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let notesHeader = thoughts.isEmpty ? "" : "MY THOUGHTS:\n\(thoughts)\n\n"
        let summaryHeader = record.summary.isEmpty ? "" : "SUMMARY:\n\(record.summary)\n\n"

        let prompt = """
            Answer the question accurately using ONLY the meeting context below.
            Format your answer in clean Markdown (short paragraphs, bullet lists, and **bold** key terms).
            Cite speaker names and exact [MM:SS] timestamps in square brackets \
            whenever referencing moments from the transcript so the user can jump straight to them.

            MEETING: \(record.title)
            \(notesHeader)\(summaryHeader)TRANSCRIPT:
            \(selectedContext)

            QUESTION: \(question)
            """
        return try await executeWithFallback(
            system: "You are a precise meeting research assistant. "
                + "Always cite [MM:SS] timestamps when quoting or referencing transcript details.",
            user: prompt,
            candidates: candidates,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
    }

    static func askAcrossMeetings(
        _ question: String,
        records: [TranscriptRecord],
        settings: AppSettings,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) async throws -> CrossMeetingAnswer {
        let candidates = routeCandidates(
            settings: settings,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        guard !candidates.isEmpty else { throw Failure.noProvidersAvailable }

        let topRecords = Array(records.prefix(8))
        var contextBlocks = [String]()
        for (idx, rec) in topRecords.enumerated() {
            let dateStr = rec.createdAt.formatted(date: .abbreviated, time: .shortened)
            let actionsSummary = rec.actionItems.joined(separator: "; ")
            let decisionsSummary = rec.decisions.joined(separator: "; ")
            let excerpt = String(TranscriptExporter.renderPlainText(rec).prefix(1_100))
            let body = rec.summary.isEmpty
                ? String(TranscriptExporter.renderPlainText(rec).prefix(1_600))
                : "\(rec.summary)\nActions: \(actionsSummary)\nDecisions: \(decisionsSummary)\nExcerpt:\n\(excerpt)"
            let thoughts = rec.userNotes.isEmpty ? "" : "\nMy Thoughts: \(rec.userNotes)"
            contextBlocks.append("[\(idx + 1)] TITLE: \(rec.title) (\(dateStr))\n\(body)\(thoughts)")
        }

        let prompt = """
            Answer the user's question across their past meetings and transcripts using ONLY the provided records.
            Format your answer in clean Markdown with short bullet points and **bold** meeting titles.
            Mention the exact meeting title when citing a fact or decision.

            RECORDS:
            \(contextBlocks.joined(separator: "\n\n---\n\n"))

            QUESTION: \(question)
            """
        let (answer, label) = try await executeWithFallback(
            system: "You are a cross-meeting memory assistant. "
                + "Synthesize facts across meetings and name which meeting each point came from.",
            user: prompt,
            candidates: candidates,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        let citedIDs = topRecords.filter { rec in
            answer.localizedCaseInsensitiveContains(rec.title)
        }.map(\.id)
        return CrossMeetingAnswer(
            answer: answer,
            citedRecordIDs: citedIDs.isEmpty ? topRecords.prefix(3).map(\.id) : citedIDs,
            providerLabel: label
        )
    }

    static func draftFollowUp(
        for record: TranscriptRecord,
        format: FollowUpFormat,
        settings: AppSettings,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) async throws -> (draft: String, providerLabel: String) {
        let candidates = routeCandidates(
            settings: settings,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
        guard !candidates.isEmpty else { throw Failure.noProvidersAvailable }

        let styleInstruction = format == .email
            ? "Write a crisp, ready-to-send follow-up email in clean Markdown with a **Subject:** line, "
                + "brief recap, `## Key Decisions`, and `## Next Steps` bullets with owners."
            : "Write a scannable Slack recap message in clean Markdown using concise **bold** section titles, "
                + "short bullets, decisions, and clear next-step owners."

        let plainExcerpt = String(TranscriptExporter.renderPlainText(record).prefix(3_000))
        let summaryBlock = "Summary:\n\(record.summary)\n"
            + "Decisions:\n\(record.decisions.joined(separator: "\n"))\n"
            + "Action Items:\n\(record.actionItems.joined(separator: "\n"))"
        let payload = buildPromptPayload(
            userThoughts: record.userNotes,
            transcript: record.summary.isEmpty ? plainExcerpt : summaryBlock
        )
        return try await executeWithFallback(
            system: "You draft crisp, human-sounding post-meeting communications.",
            user: "\(styleInstruction)\n\nMeeting: \(record.title)\n\(payload)",
            candidates: candidates,
            aiSettings: aiSettings,
            subscription: subscription,
            installedAI: installedAI
        )
    }

    // MARK: - Provider execution

    private static func executeWithFallback(
        system: String,
        user: String,
        candidates: [RouteCandidate],
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) async throws -> (String, String) {
        var lastError = ""
        for candidate in candidates {
            try Task.checkCancellation()
            do {
                let text: String
                switch candidate.target {
                case .directGroq(let apiKey, let model):
                    text = try await callGroqChat(
                        system: system,
                        user: user,
                        apiKey: apiKey,
                        model: model
                    )
                case .aiSelection(let selection):
                    let provider = try AIProviderFactory.make(
                        selection: selection,
                        settings: aiSettings,
                        subscription: subscription,
                        installedAI: installedAI,
                        guardrails: .permissiveContentTransformations
                    )
                    let request = AIRequest(
                        instructions: system,
                        messages: [AIMessage(role: .user, text: user)],
                        maxOutputTokens: 4_096
                    )
                    text = try await collectStream(provider.stream(request))
                }
                let cleaned = (DictationS1Polisher.cleanOutput(text) ?? text)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return (cleaned, candidate.label)
                }
                lastError = "\(candidate.label) returned an empty response."
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlError as URLError where urlError.code == .cancelled && Task.isCancelled {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = "\(candidate.label): \(error.localizedDescription)"
                logger.warning("Notetaker AI route failed (\(candidate.label)): \(error.localizedDescription)")
            }
        }
        throw Failure.allProvidersFailed(
            lastError.isEmpty ? String(localized: "All configured AI providers failed.") : lastError
        )
    }

    private static func collectStream(_ stream: AIProviderStream) async throws -> String {
        var buffer = ""
        for try await event in stream {
            if case .text(let chunk) = event {
                buffer += chunk
            }
        }
        return buffer
    }

    private static func callGroqChat(
        system: String,
        user: String,
        apiKey: String,
        model: String
    ) async throws -> String {
        struct Msg: Encodable {
            let role: String
            let content: String
        }
        struct Body: Encodable {
            let model: String
            let messages: [Msg]
            let temperature: Double
            let max_tokens: Int
            let stream: Bool
            let reasoning_effort: String?
        }
        struct Resp: Decodable {
            struct Choice: Decodable {
                struct Content: Decodable { let content: String }
                let message: Content
            }
            let choices: [Choice]
        }

        let body = Body(
            model: model,
            messages: [
                Msg(role: "system", content: system),
                Msg(role: "user", content: user)
            ],
            temperature: 0.2,
            max_tokens: 4_096,
            stream: false,
            reasoning_effort: GroqPolishService.reasoningEffort(for: model)
        )

        var request = URLRequest(url: groqEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            let detail = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw NSError(
                domain: "NotetakerGroq",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Groq error (\(http.statusCode)): \(detail)"]
            )
        }
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        return decoded.choices.first?.message.content ?? ""
    }

    // MARK: - Helpers

    private static func canBuildProvider(
        _ selection: AIModelSelection,
        aiSettings: AISettingsStore,
        subscription: ChatGPTSubscriptionManager,
        installedAI: InstalledAIManager
    ) -> Bool {
        (try? AIProviderFactory.make(
            selection: selection,
            settings: aiSettings,
            subscription: subscription,
            installedAI: installedAI,
            guardrails: .permissiveContentTransformations
        )) != nil
    }

    private static func label(for selection: AIModelSelection, aiSettings: AISettingsStore) -> String {
        switch selection {
        case .appleIntelligence: return "Apple Intelligence"
        case .localText(let model): return "Local · \(DictationTextModel(rawValue: model)?.title ?? model)"
        case .codex(let model, _): return "Codex · \(model)"
        case .claude(let model, _): return "Claude · \(model)"
        case .grok(let model, _): return "Grok · \(model)"
        case .openCode(let model, _): return "OpenCode · \(model)"
        case .cursor(let model, _): return "Cursor · \(model)"
        case .pi(let model, _): return "Pi · \(model)"
        case .api(let cid, let model, _):
            let title = aiSettings.connection(id: cid)?.title ?? "API"
            return "\(title) · \(model)"
        }
    }

    private static func defaultSelection(
        for kind: InstalledAIKind,
        installedAI: InstalledAIManager,
        subscription: ChatGPTSubscriptionManager
    ) -> AIModelSelection? {
        switch kind {
        case .codex:
            guard let model = subscription.models.first?.id else { return nil }
            return .codex(model: model, effort: nil)
        case .claude:
            guard let model = installedAI.models(for: .claude).first?.id else { return nil }
            return .claude(model: model, effort: nil)
        case .grok:
            guard let model = installedAI.models(for: .grok).first?.id else { return nil }
            return .grok(model: model, effort: nil)
        case .openCode:
            guard let model = installedAI.models(for: .openCode).first?.id else { return nil }
            return .openCode(model: model, effort: nil)
        case .cursor:
            guard let model = installedAI.models(for: .cursor).first?.id else { return nil }
            return .cursor(model: model, effort: nil)
        case .pi:
            guard let model = installedAI.models(for: .pi).first?.id else { return nil }
            return .pi(model: model, effort: nil)
        }
    }

    private static func buildPromptPayload(userThoughts: String, transcript: String) -> String {
        var parts = [String]()
        let cleanThoughts = userThoughts.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanThoughts.isEmpty {
            parts.append("MY THOUGHTS (user's own notes):\n\(cleanThoughts)")
        }
        let cleanTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTranscript.isEmpty {
            parts.append("TRANSCRIPT:\n\(cleanTranscript)")
        }
        return parts.joined(separator: "\n\n")
    }

    private static func selectRelevantChunks(_ chunks: [String], query: String, maxChunks: Int) -> [String] {
        guard chunks.count > maxChunks else { return chunks }
        let terms = Set(
            query.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 3 }
        )
        guard !terms.isEmpty else { return Array(chunks.prefix(maxChunks)) }
        let ranked = chunks.enumerated().sorted { lhs, rhs in
            let lScore = terms.reduce(0) { $0 + (lhs.element.lowercased().contains($1) ? 1 : 0) }
            let rScore = terms.reduce(0) { $0 + (rhs.element.lowercased().contains($1) ? 1 : 0) }
            if lScore == rScore { return lhs.offset < rhs.offset }
            return lScore > rScore
        }
        return ranked.prefix(maxChunks).sorted { $0.offset < $1.offset }.map(\.element)
    }

    static func parseStructuredNotes(
        _ raw: String,
        fallbackTitle: String,
        providerLabel: String
    ) -> StructuredNotes {
        let normalized = NotetakerMarkdownParser.normalizeStructuredOutput(
            raw,
            fallbackTitle: fallbackTitle
        )
        return StructuredNotes(
            title: normalized.title,
            summary: normalized.summary,
            actionItems: normalized.actionItems,
            decisions: normalized.decisions,
            openQuestions: normalized.openQuestions,
            providerLabel: providerLabel
        )
    }
}
