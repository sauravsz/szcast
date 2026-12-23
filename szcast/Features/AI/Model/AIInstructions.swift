import Foundation

/// Controls how verbose AI replies should be in Quick AI and AI Chat.
enum AIResponseLength: String, CaseIterable, Identifiable, Sendable {
    case concise
    case balanced
    case detailed

    var id: Self { self }

    var title: String {
        switch self {
        case .concise: String(localized: "Concise")
        case .balanced: String(localized: "Balanced")
        case .detailed: String(localized: "Detailed")
        }
    }

    var instruction: String {
        switch self {
        case .concise:
            "Keep answers short and direct. For simple questions or definitions, reply in 1-3 plain "
                + "sentences with no preamble, headings, unasked-for examples, or follow-ups. Expand "
                + "only when asked for detail, steps, or code."
        case .balanced:
            "Match response length to the question. Give brief answers for simple questions and "
                + "structured detail when the topic warrants it. Skip filler and unnecessary preamble."
        case .detailed:
            "Give thorough, well-structured answers with relevant context, reasoning, and concrete "
                + "examples while avoiding empty filler."
        }
    }
}

/// A turn carries `AIPreamble` then the user's or a preset's text; on device it carries neither.
enum AIInstructions {
    /// The user's own text goes last, so it can qualify the preamble rather than fight it.
    static func compose(
        userPrompt: String?, isEnabled: Bool, offersChoices: Bool,
        artifactsEnabled: Bool = false, responseLength: AIResponseLength? = nil,
        model: AIModelSelection?
    ) -> String? {
        guard model?.isOnDevice != true else { return nil }
        guard isEnabled else { return responseLength?.instruction }
        let trimmed = userPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [
            AIPreamble.text,
            offersChoices ? AIPreamble.choices : "",
            artifactsEnabled ? AIPreamble.artifacts : "",
            responseLength?.instruction ?? "",
            trimmed
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    /// A preset's text rides even with the system prompt off; the preamble keeps its own switch.
    static func compose(
        presetInstructions: String, preambleEnabled: Bool, offersChoices: Bool,
        artifactsEnabled: Bool = false, responseLength: AIResponseLength? = nil,
        model: AIModelSelection?
    ) -> String? {
        guard model?.isOnDevice != true else { return nil }
        let trimmed = presetInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preambleEnabled else {
            return [
                responseLength?.instruction ?? "",
                artifactsEnabled ? AIPreamble.artifacts : "",
                trimmed
            ]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
            .nilIfEmpty
        }
        return compose(
            userPrompt: trimmed, isEnabled: true, offersChoices: offersChoices,
            artifactsEnabled: artifactsEnabled, responseLength: responseLength, model: model)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
