import Foundation

/// Lightweight local GGUF text models runnable via the bundled `llama-server` daemon.
enum DictationTextModel: String, CaseIterable, Identifiable, Codable, Sendable {
    case s1Mini = "s1-mini"
    case smolLM2 = "smollm2-360m"
    case qwen25Small = "qwen2.5-0.5b"
    case qwen3Small = "qwen3-0.6b"
    case llama32OneB = "llama-3.2-1b"
    case gemma3OneB = "gemma-3-1b"
    case lfm25Instruct = "lfm2.5-1.2b-instruct"
    case qwen35Small = "qwen3.5-0.8b"
    case qwen25OneHalfB = "qwen2.5-1.5b"
    case olmo2OneB = "olmo-2-1b"

    var id: Self { self }

    var title: String {
        switch self {
        case .s1Mini: "S1-mini 1.0"
        case .smolLM2: "SmolLM2 360M Instruct"
        case .qwen25Small: "Qwen 2.5 0.5B Instruct"
        case .qwen3Small: "Qwen 3 0.6B"
        case .llama32OneB: "Llama 3.2 1B Instruct"
        case .gemma3OneB: "Gemma 3 1B IT"
        case .lfm25Instruct: "LFM2.5 1.2B Instruct"
        case .qwen35Small: "Qwen 3.5 0.8B"
        case .qwen25OneHalfB: "Qwen 2.5 1.5B Instruct"
        case .olmo2OneB: "OLMo 2 1B Instruct"
        }
    }

    var quantizationBadge: String {
        switch self {
        case .s1Mini, .qwen25Small, .gemma3OneB, .qwen25OneHalfB, .olmo2OneB: "Q4_K_M"
        case .lfm25Instruct: "Q5_K_M"
        case .smolLM2, .qwen3Small, .qwen35Small: "Q8_0"
        case .llama32OneB: "Q4_0"
        }
    }

    var summary: String {
        switch self {
        case .s1Mini:
            String(localized: "Purpose-built for ultra-fast speech cleanup, grammar, and formatting.")
        case .smolLM2:
            String(localized: "HuggingFaceTB smallest fast instruct model under 400 MB.")
        case .qwen25Small:
            String(localized: "Lightweight multilingual instruct model for clean rewrites.")
        case .qwen3Small:
            String(localized: "Compact multilingual reasoning & instruction model.")
        case .llama32OneB:
            String(localized: "Meta 1B instruction-tuned model for higher quality polishing.")
        case .gemma3OneB:
            String(localized: "Google 1B lightweight text generation and cleanup model.")
        case .lfm25Instruct:
            String(localized: "Liquid AI hybrid model tuned for accurate, strict transcript cleanup.")
        case .qwen35Small:
            String(localized: "Compact 2026 multilingual Qwen model in 8-bit for punctuation and cleanup.")
        case .qwen25OneHalfB:
            String(localized: "High-accuracy 1.5B instruct model for reliable speech cleanup and formatting.")
        case .olmo2OneB:
            String(localized: "AllenAI open 1B instruct model for clean English prose and punctuation.")
        }
    }

    var approximateMegabytes: Int {
        switch self {
        case .smolLM2: 369
        case .s1Mini: 462
        case .qwen25Small: 469
        case .qwen3Small: 610
        case .llama32OneB: 737
        case .gemma3OneB: 769
        case .qwen35Small: 774
        case .lfm25Instruct: 804
        case .olmo2OneB: 892
        case .qwen25OneHalfB: 940
        }
    }

    var expectedBytes: Int64 {
        switch self {
        case .s1Mini: 484_219_808
        case .smolLM2: 386_404_992
        case .qwen25Small: 491_400_032
        case .qwen3Small: 639_446_688
        case .llama32OneB: 773_025_920
        case .gemma3OneB: 806_058_240
        case .lfm25Instruct: 843_354_944
        case .qwen35Small: 811_843_840
        case .qwen25OneHalfB: 986_048_768
        case .olmo2OneB: 935_515_360
        }
    }

    var fileName: String {
        switch self {
        case .s1Mini: "s1-mini-1.0.gguf"
        case .smolLM2: "smollm2-360m-instruct-q8_0.gguf"
        case .qwen25Small: "qwen2.5-0.5b-instruct-q4_k_m.gguf"
        case .qwen3Small: "Qwen3-0.6B-Q8_0.gguf"
        case .llama32OneB: "Llama-3.2-1B-Instruct-Q4_0.gguf"
        case .gemma3OneB: "gemma-3-1b-it-Q4_K_M.gguf"
        case .lfm25Instruct: "LFM2.5-1.2B-Instruct-Q5_K_M.gguf"
        case .qwen35Small: "Qwen3.5-0.8B-Q8_0.gguf"
        case .qwen25OneHalfB: "Qwen2.5-1.5B-Instruct-Q4_K_M.gguf"
        case .olmo2OneB: "OLMo-2-0425-1B-Instruct-Q4_K_M.gguf"
        }
    }

    private var huggingFaceSource: (repo: String, pinnedRevision: String, remoteFile: String) {
        switch self {
        case .s1Mini:
            ("superwhisper/s1-mini-GGUF", "34add00a48a2e5d24e5a4ee5405a99620a3a240c", "s1-mini-q4_k_m.gguf")
        case .smolLM2:
            ("HuggingFaceTB/SmolLM2-360M-Instruct-GGUF", "593b5a2e04c8f3e4ee880263f93e0bd2901ad47f", fileName)
        case .qwen25Small:
            ("Qwen/Qwen2.5-0.5B-Instruct-GGUF", "9217f5db79a29953eb74d5343926648285ec7e67", fileName)
        case .qwen3Small:
            ("Qwen/Qwen3-0.6B-GGUF", "23749fefcc72300e3a2ad315e1317431b06b590a", fileName)
        case .llama32OneB:
            ("bartowski/Llama-3.2-1B-Instruct-GGUF", "067b946cf014b7c697f3654f621d577a3e3afd1c", fileName)
        case .gemma3OneB:
            ("ggml-org/gemma-3-1b-it-GGUF", "f9c28bcd85737ffc5aef028638d3341d49869c27", fileName)
        case .lfm25Instruct:
            ("LiquidAI/LFM2.5-1.2B-Instruct-GGUF", "8ed288026e23958ad9dfa92d53ed773a8eee7125", fileName)
        case .qwen35Small:
            ("unsloth/Qwen3.5-0.8B-GGUF", "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0", fileName)
        case .qwen25OneHalfB:
            ("bartowski/Qwen2.5-1.5B-Instruct-GGUF", "9eadc66189c7641e1ddd226b8267a9119b2ce2d4", fileName)
        case .olmo2OneB:
            ("unsloth/OLMo-2-0425-1B-Instruct-GGUF", "d224b117fade51a5c5bfbe4d043052a79305b2c2", fileName)
        }
    }

    var downloadURLs: [URL] {
        let source = huggingFaceSource
        let hfBase = "https://huggingface.co/\(source.repo)/resolve"
        let hfMirrors = [
            URL(string: "\(hfBase)/\(source.pinnedRevision)/\(source.remoteFile)")!,
            URL(string: "\(hfBase)/main/\(source.remoteFile)")!
        ]
        if self == .s1Mini {
            return [URL(string: "https://github.com/sauravsz/szcast/releases/download/v1.1.2/s1-mini-1.0.gguf")!] + hfMirrors
        }
        return hfMirrors
    }
}
