import Foundation

enum DictationModel: String, CaseIterable, Identifiable, Codable, Sendable {
    struct ParakeetConfiguration: Sendable {
        let joint: String
        let blankToken: Int
        let encoderUsesGPU: Bool
    }
    enum Family: String, CaseIterable, Identifiable {
        case parakeet = "Parakeet", qwen = "Qwen", sravaani = "SraVaani", specialized = "Specialized"
        var id: Self { self }
        var summary: String {
            switch self {
            case .parakeet:
                return String(localized: "Fast and memory-efficient")
            case .qwen:
                return String(localized: "More languages, but slower")
            case .sravaani:
                return String(localized: "65+ Indian languages offline")
            case .specialized:
                return String(localized: "Direct phonetic Romanization (Hinglish & Banglish)")
            }
        }
    }
    case redux
    case ultra
    case ctcSmall = "parakeet-ctc-110m"
    case qwenSmall = "qwen-0.6b"
    case sravaani = "sravaani-1.0"
    case whisperApex = "whisper-apex"
    case indicFlex = "indic-flex"

    var id: Self { self }
    var title: String {
        switch self {
        case .whisperApex, .indicFlex: variantTitle
        default: "\(family.rawValue) · \(variantTitle)"
        }
    }
    var variantTitle: String {
        switch self {
        case .ultra: "Ultra"
        case .redux: "Redux"
        case .ctcSmall: "CTC 110M (Tiny)"
        case .qwenSmall: "0.6B"
        case .sravaani: "1.0 (Indic TDT)"
        case .whisperApex: "Hinglish Apex"
        case .indicFlex: "Banglish Apex"
        }
    }

    var summary: String {
        switch self {
        case .redux: String(localized: "Lightweight and efficient.")
        case .ultra: String(localized: "Higher accuracy, larger download.")
        case .ctcSmall: String(localized: "Lightweight 110M English Conformer-CTC (~102 MB).")
        case .qwenSmall: String(localized: "Smaller and faster.")
        case .sravaani: String(localized: "IISc/ARTPARK CoreML FastConformer-TDT for Indic languages and English.")
        case .whisperApex: String(localized: "Oriserve Whisper Large-v3-Turbo emitting direct phonetic Hinglish.")
        case .indicFlex: String(localized: "Bodhan AI Canary-1B emitting direct Romanized Banglish.")
        }
    }

    var family: Family {
        switch self {
        case .ultra, .redux, .ctcSmall: .parakeet
        case .qwenSmall: .qwen
        case .sravaani: .sravaani
        case .whisperApex, .indicFlex: .specialized
        }
    }
    var isQwen: Bool { family == .qwen }
    var isSraVaani: Bool { family == .sravaani }
    var isSpecialized: Bool { family == .specialized }
    var isParakeetCTC: Bool { self == .ctcSmall }

    var parakeetConfiguration: ParakeetConfiguration? {
        switch self {
        case .ultra, .redux:
            return .init(joint: "JointDecisionv3", blankToken: 8192, encoderUsesGPU: self == .redux)
        case .ctcSmall, .sravaani, .whisperApex, .indicFlex, .qwenSmall:
            return nil
        }
    }

    /// Recommends the optimal local ASR model for this Mac's memory and selected language.
    static func recommended(
        forLanguage language: String?,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> DictationModel {
        let lowerLang = language?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if lowerLang.contains("hinglish") { return .whisperApex }
        if lowerLang.contains("banglish") { return .indicFlex }
        if lowerLang == "hindi" || lowerLang == "bengali" { return .sravaani }
        let gigabytes = physicalMemoryBytes / 1_073_741_824
        if gigabytes >= 16 { return .ultra }
        return .redux
    }
    var coverage: String {
        switch self {
        case .ultra, .redux: String(localized: "25 languages")
        case .ctcSmall: String(localized: "English")
        case .qwenSmall: String(localized: "30 languages and 22 Chinese dialects")
        case .sravaani: String(localized: "65 Indian languages and English")
        case .whisperApex: String(localized: "Hindi & Conversational Hinglish")
        case .indicFlex: String(localized: "Bengali (Banglish) & 22 Indic Languages")
        }
    }
    var folderName: String {
        switch self {
        case .ultra, .redux: "parakeet-\(rawValue)"
        case .ctcSmall, .qwenSmall: rawValue
        case .sravaani: "sravaani-1.0"
        case .whisperApex: "whisper-hindi2hinglish-apex"
        case .indicFlex: "indic-transcribe-flex"
        }
    }
    var possibleFolderNames: [String] {
        switch self {
        case .ultra:
            return ["parakeet-ultra", "parakeet-ultra-coreml"]
        case .redux:
            return ["parakeet-redux", "parakeet-tdt-0.6b-v3", "parakeet-tdt-0.6b-v3-coreml"]
        case .ctcSmall:
            return ["parakeet-ctc-110m", "parakeet-ctc-110m-coreml"]
        case .qwenSmall:
            return ["qwen-0.6b", "Qwen3-ASR-0.6B-CoreML-INT8"]
        case .sravaani:
            return ["sravaani-1.0", "sravaani-1.0-coreml", "SraVaani-1.0-CoreML", "SraVaani-1.0"]
        case .whisperApex:
            return ["whisper-hindi2hinglish-apex", "whisper-hindi2hinglish-apex-coreml"]
        case .indicFlex:
            return ["indic-transcribe-flex", "indic-transcribe-flex-coreml"]
        }
    }
    var approximateInstalledMegabytes: Int {
        switch self {
        case .ultra: 632
        case .redux: 220
        case .ctcSmall: 102
        case .qwenSmall: 940
        case .sravaani: 892
        case .whisperApex: 825
        case .indicFlex: 1220
        }
    }

    var components: Set<String> {
        switch self {
        case .ultra, .redux:
            guard let configuration = parakeetConfiguration else { return [] }
            return [
                "Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc",
                configuration.joint + ".mlmodelc", "parakeet_vocab.json"
            ]
        case .ctcSmall:
            return ["MelSpectrogram.mlmodelc", "AudioEncoder.mlmodelc", "vocab.json"]
        case .qwenSmall:
            return ["encoder.mlmodelc", "decoder.mlmodelc", "embedding.mlmodelc", "config.json"]
        case .sravaani:
            return ["SraVaaniEncoder.mlmodelc", "SraVaaniDecoder.mlmodelc", "tokenizer.model"]
        case .whisperApex:
            return ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc", "config.json"]
        case .indicFlex:
            return [
                "int8/indic_flex_preprocessor.mlpackage",
                "int8/indic_flex_encoder.mlpackage",
                "int8/indic_flex_decoder_stateful.mlpackage",
                "int8/metadata.json"
            ]
        }
    }

    var requiredFiles: Set<String> {
        switch self {
        case .ultra, .redux, .ctcSmall:
            return components
        case .qwenSmall:
            return components.union(["vocab.json", "merges.txt"])
        case .sravaani:
            return components.union(["config.json"])
        case .whisperApex:
            return components.union(["vocab.json", "merges.txt"])
        case .indicFlex:
            return components.union(["int8/vocab.json", "int8/tokenizer_config.json"])
        }
    }

    var repository: String {
        switch self {
        case .ultra, .redux: "FluidInference/\(folderName)-coreml"
        case .ctcSmall: "FluidInference/parakeet-ctc-110m-coreml"
        case .qwenSmall: "UniMocha/Qwen3-ASR-0.6B-CoreML-INT8"
        case .sravaani: "spashii/SraVaani-1.0-CoreML"
        case .whisperApex: "kumargaurav9013/whisper-hindi2hinglish-apex-coreml"
        case .indicFlex: "sookie90/indic-transcribe-flex-coreml"
        }
    }

    var revision: String {
        switch self {
        case .ultra: "95eaa59a39d4394f047a4dc5cce480388a60d1b6"
        case .redux: "8c5ef97a29cd120dc76b354b3f22b7fec3b486f9"
        case .ctcSmall: "accdafd8cf8a2ff1cabe3c11e54416b405d409aa"
        case .qwenSmall: "27b7a26835d7c2cd1cf774b4c490eb5519ca71a0"
        case .sravaani: "3f3daa338ee3f25c878fc6863d96943959cc14a9"
        case .whisperApex: "668ef2d23517d6f3da41622aff6b46089e466104"
        case .indicFlex: "c7bf7a566a555083466399b0c9072db2202486a1"
        }
    }
}
