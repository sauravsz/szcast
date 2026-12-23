import Foundation

enum DictationModel: String, CaseIterable, Identifiable, Codable, Sendable {
    struct ParakeetConfiguration: Sendable {
        let joint: String
        let blankToken: Int
        let encoderUsesGPU: Bool
    }
    enum Family: String, CaseIterable, Identifiable {
        case parakeet = "Parakeet", qwen = "Qwen"
        var id: Self { self }
        var summary: String {
            switch self {
            case .parakeet:
                return String(localized: "Fast and memory-efficient")
            case .qwen:
                return String(localized: "More languages, but slower")
            }
        }
    }
    case redux
    case ultra
    case ctcSmall = "parakeet-ctc-110m"
    case qwenSmall = "qwen-0.6b"

    var id: Self { self }
    var title: String {
        "\(family.rawValue) · \(variantTitle)"
    }
    var variantTitle: String {
        switch self {
        case .ultra: "Ultra"
        case .redux: "Redux"
        case .ctcSmall: "CTC 110M (Tiny)"
        case .qwenSmall: "0.6B"
        }
    }

    var summary: String {
        switch self {
        case .redux: String(localized: "Lightweight and efficient.")
        case .ultra: String(localized: "Higher accuracy, larger download.")
        case .ctcSmall: String(localized: "Lightweight 110M English Conformer-CTC (~102 MB).")
        case .qwenSmall: String(localized: "Smaller and faster.")
        }
    }

    var family: Family {
        switch self {
        case .ultra, .redux, .ctcSmall: .parakeet
        case .qwenSmall: .qwen
        }
    }
    var isQwen: Bool { family == .qwen }
    var isParakeetCTC: Bool { self == .ctcSmall }

    var parakeetConfiguration: ParakeetConfiguration? {
        switch self {
        case .ultra, .redux:
            return .init(joint: "JointDecisionv3", blankToken: 8192, encoderUsesGPU: self == .redux)
        case .ctcSmall, .qwenSmall:
            return nil
        }
    }

    /// Recommends the optimal local ASR model for this Mac's memory.
    static func recommended(
        forLanguage language: String?,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> DictationModel {
        _ = language
        let gigabytes = physicalMemoryBytes / 1_073_741_824
        if gigabytes >= 16 { return .ultra }
        return .redux
    }
    var coverage: String {
        switch self {
        case .ultra, .redux: String(localized: "25 languages")
        case .ctcSmall: String(localized: "English")
        case .qwenSmall: String(localized: "30 languages and 22 Chinese dialects")
        }
    }
    var folderName: String {
        switch self {
        case .ultra, .redux: "parakeet-\(rawValue)"
        case .ctcSmall, .qwenSmall: rawValue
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
        }
    }
    var approximateInstalledMegabytes: Int {
        switch self {
        case .ultra: 632
        case .redux: 220
        case .ctcSmall: 102
        case .qwenSmall: 940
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
        }
    }

    var requiredFiles: Set<String> {
        switch self {
        case .ultra, .redux, .ctcSmall:
            return components
        case .qwenSmall:
            return components.union(["vocab.json", "merges.txt"])
        }
    }

    var repository: String {
        switch self {
        case .ultra, .redux: "FluidInference/\(folderName)-coreml"
        case .ctcSmall: "FluidInference/parakeet-ctc-110m-coreml"
        case .qwenSmall: "UniMocha/Qwen3-ASR-0.6B-CoreML-INT8"
        }
    }

    var revision: String {
        switch self {
        case .ultra: "95eaa59a39d4394f047a4dc5cce480388a60d1b6"
        case .redux: "8c5ef97a29cd120dc76b354b3f22b7fec3b486f9"
        case .ctcSmall: "accdafd8cf8a2ff1cabe3c11e54416b405d409aa"
        case .qwenSmall: "27b7a26835d7c2cd1cf774b4c490eb5519ca71a0"
        }
    }
}
