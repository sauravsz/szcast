import Foundation

/// Lightweight local GGUF text model runnable via the bundled `llama-server` daemon.
enum DictationTextModel: String, CaseIterable, Identifiable, Codable, Sendable {
    case s1Mini = "s1-mini"

    var id: Self { self }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = Self(rawValue: rawValue) ?? .s1Mini
    }

    var title: String {
        switch self {
        case .s1Mini: "S1-mini 1.0"
        }
    }

    var quantizationBadge: String {
        switch self {
        case .s1Mini: "Q4_K_M"
        }
    }

    var summary: String {
        switch self {
        case .s1Mini:
            String(localized: "Purpose-built for ultra-fast speech cleanup, grammar, and formatting.")
        }
    }

    var approximateMegabytes: Int {
        switch self {
        case .s1Mini: 462
        }
    }

    var expectedBytes: Int64 {
        switch self {
        case .s1Mini: 484_219_808
        }
    }

    /// Optional pinned SHA-256 digest; keep nil until a verified release checksum is recorded.
    var expectedSHA256: String? { nil }

    var fileName: String {
        switch self {
        case .s1Mini: "s1-mini-1.0.gguf"
        }
    }

    private var huggingFaceSource: (repo: String, pinnedRevision: String, remoteFile: String) {
        switch self {
        case .s1Mini:
            ("superwhisper/s1-mini-GGUF", "34add00a48a2e5d24e5a4ee5405a99620a3a240c", "s1-mini-q4_k_m.gguf")
        }
    }

    var downloadURLs: [URL] {
        let source = huggingFaceSource
        let hfBase = "https://huggingface.co/\(source.repo)/resolve"
        let githubURL = URL(
            string: "https://github.com/sauravsz/szcast/releases/download/v1.1.2/s1-mini-1.0.gguf"
        )!
        return [
            githubURL,
            URL(string: "\(hfBase)/\(source.pinnedRevision)/\(source.remoteFile)")!,
            URL(string: "\(hfBase)/main/\(source.remoteFile)")!
        ]
    }
}
