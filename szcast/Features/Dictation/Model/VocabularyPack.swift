import Foundation

enum VocabularyPackType: String, CaseIterable, Identifiable, Codable, Sendable {
    case common
    case tech
    case aiMl
    case business
    case finance
    case academic
    case medical
    case legal
    case brands
    case names

    var id: Self { self }

    var displayName: String {
        switch self {
        case .common: return "Everyday English"
        case .tech: return "Tech"
        case .aiMl: return "AI & ML"
        case .business: return "Work & Productivity"
        case .finance: return "MBA & Finance"
        case .academic: return "Science & Academic"
        case .medical: return "Medical"
        case .legal: return "Legal"
        case .brands: return "Brands"
        case .names: return "Names"
        }
    }

    var blurb: String {
        switch self {
        case .common: return "Common words, weekdays, typos, and safe contractions."
        case .tech: return "Programming, cloud, security, and developer tools."
        case .aiMl: return "AI models, quantization, CoreML, PyTorch, and tooling."
        case .business: return "Meetings, project workflows, SaaS, and workplace terms."
        case .finance: return "Accounting, valuation, ratios, and capital markets."
        case .academic: return "Math, statistics, physics, biology, and research terms."
        case .medical: return "Medications, conditions, specialties, and clinical terms."
        case .legal: return "Litigation, contracts, IP, compliance, and court terms."
        case .brands: return "Company, product, SaaS, and app names."
        case .names: return "Common first names and surnames."
        }
    }

    var fixesCount: Int {
        switch self {
        case .common: return 505
        case .tech: return 259
        case .aiMl: return 122
        case .business: return 111
        case .finance: return 122
        case .academic: return 109
        case .medical: return 147
        case .legal: return 114
        case .brands: return 180
        case .names: return 141
        }
    }

    var examples: String {
        switch self {
        case .common: return "Tuesday, Wednesday, definitely, schedule..."
        case .tech: return "Kubernetes, PostgreSQL, SwiftUI, GraphQL..."
        case .aiMl: return "PyTorch, CoreML, Anthropic, Hugging Face..."
        case .business: return "OKR, KPI, stakeholder, deliverable..."
        case .finance: return "EBITDA, WACC, CAGR, DCF..."
        case .academic: return "Bayesian, LaTeX, arXiv, CRISPR..."
        case .medical: return "ibuprofen, arrhythmia, MRI, diagnosis..."
        case .legal: return "affidavit, HIPAA, indemnification, subpoena..."
        case .brands: return "Bitwarden, Figma, Notion, Cloudflare..."
        case .names: return "Shubham, Siddharth, Acosta, Aguirre..."
        }
    }
}
