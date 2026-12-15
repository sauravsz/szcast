import Foundation

enum DictationTranscriptionProvider: String, CaseIterable, Identifiable, Sendable {
    case local = "local"
    case cloud = "cloud"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local:
            return String(localized: "Local")
        case .cloud:
            return String(localized: "Cloud")
        }
    }

    var shortTitle: String {
        switch self {
        case .local: return "Local"
        case .cloud: return "Cloud"
        }
    }

    static func fromStored(_ raw: String?) -> Self {
        switch raw?.lowercased() {
        case "cloud", "groq":
            return .cloud
        default:
            return .local
        }
    }
}

enum DictationCloudSpeechProvider: String, CaseIterable, Identifiable, Sendable {
    case groq = "groq"
    case deepgram = "deepgram"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .groq:
            return String(localized: "Groq")
        case .deepgram:
            return String(localized: "Deepgram")
        }
    }
}

enum DictationPolishProvider: String, CaseIterable, Identifiable, Sendable {
    case localS1 = "localS1"
    case aiDefault = "aiDefault"
    case ollama = "ollama"
    case appleIntelligence = "appleIntelligence"
    case groq = "groq"

    var id: Self { self }

    var title: String {
        switch self {
        case .localS1:
            return String(localized: "Local GGUF Model (S1-mini / llama-server)")
        case .aiDefault:
            return String(localized: "szcast AI Default Model")
        case .ollama:
            return String(localized: "Ollama (Local)")
        case .appleIntelligence:
            return String(localized: "Apple Intelligence")
        case .groq:
            return String(localized: "Groq Cloud")
        }
    }

    func permitsVocabulary(sharing: Bool) -> Bool {
        switch self {
        case .localS1, .appleIntelligence: true
        case .aiDefault, .ollama, .groq: sharing
        }
    }

    var shortTitle: String {
        switch self {
        case .localS1: return "Local GGUF"
        case .aiDefault: return "szcast AI"
        case .ollama: return "Ollama"
        case .appleIntelligence: return "Apple AI"
        case .groq: return "Groq Llama"
        }
    }

    /// Resolves the effective polish provider, falling back to local S1 if Groq lacks an API key
    /// or Ollama has no detected local model.
    static func resolved(preferred: Self, groqAPIKey: String, hasOllamaModel: Bool = true) -> Self {
        if preferred == .groq, groqAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .localS1
        }
        if preferred == .ollama, !hasOllamaModel {
            return .localS1
        }
        return preferred
    }
}
