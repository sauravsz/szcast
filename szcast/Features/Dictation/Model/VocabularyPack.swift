import Foundation

enum VocabularyPackType: String, CaseIterable, Identifiable, Codable, Sendable {
    case common
    case tech
    case aiMl
    case finance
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
        case .finance: return "MBA & Finance"
        case .medical: return "Medical"
        case .legal: return "Legal"
        case .brands: return "Brands"
        case .names: return "Names"
        }
    }

    var blurb: String {
        switch self {
        case .common: return "Common words, weekdays, typos, and safe contractions."
        case .tech: return "Programming, cloud, and developer tools."
        case .aiMl: return "AI models, CoreML, PyTorch, vectors, and tooling."
        case .finance: return "Accounting, valuation, strategy, and financial ratios."
        case .medical: return "Medications, conditions, and clinical terms."
        case .legal: return "Litigation, contract, and court terminology."
        case .brands: return "Company, product, and app names."
        case .names: return "Common first names and surnames."
        }
    }

    var fixesCount: Int {
        switch self {
        case .common: return 154
        case .tech: return 76
        case .aiMl: return 16
        case .finance: return 16
        case .medical: return 87
        case .legal: return 32
        case .brands: return 106
        case .names: return 90
        }
    }

    var examples: String {
        switch self {
        case .common: return "Tuesday, Wednesday, definitely, schedule..."
        case .tech: return "AngularJS, Bazel, Blazor, async..."
        case .aiMl: return "PyTorch, CoreML, Claude, Parakeet..."
        case .finance: return "EBITDA, WACC, CAGR, DCF..."
        case .medical: return "Celexa, Fosamax, Humira..."
        case .legal: return "FERPA, NLRB, accord..."
        case .brands: return "ASUS, Adyen, Aetna..."
        case .names: return "Acosta, Adeline, Aguirre..."
        }
    }
}
