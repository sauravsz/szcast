import Foundation

/// A turn carries `AIPreamble` then the user's or a preset's text; on device it carries neither.
enum AIInstructions {
    /// The user's own text goes last, so it can qualify the preamble rather than fight it.
    static func compose(
        userPrompt: String?, isEnabled: Bool, offersChoices: Bool,
        artifactsEnabled: Bool = false, model: AIModelSelection?
    ) -> String? {
        guard isEnabled, model?.isOnDevice != true else { return nil }
        let trimmed = userPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [
            AIPreamble.text,
            offersChoices ? AIPreamble.choices : "",
            artifactsEnabled ? AIPreamble.artifacts : "",
            trimmed
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    /// A preset's text rides even with the system prompt off; the preamble keeps its own switch.
    static func compose(
        presetInstructions: String, preambleEnabled: Bool, offersChoices: Bool,
        artifactsEnabled: Bool = false, model: AIModelSelection?
    ) -> String? {
        guard model?.isOnDevice != true else { return nil }
        let trimmed = presetInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preambleEnabled else {
            return [artifactsEnabled ? AIPreamble.artifacts : "", trimmed]
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
                .nilIfEmpty
        }
        return compose(
            userPrompt: trimmed, isEnabled: true, offersChoices: offersChoices,
            artifactsEnabled: artifactsEnabled, model: model)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
