import Foundation

struct BitwardenSession: Sendable {
    private(set) var generation = UUID()

    mutating func invalidate() { generation = UUID() }

    func accepts(_ ticket: UUID) -> Bool {
        ticket == generation && !Task.isCancelled
    }

    static func mayWrite(unlocked: Bool, offline: Bool, busy: Bool, needsRefresh: Bool) -> Bool {
        unlocked && !offline && !busy && !needsRefresh
    }
}

enum BitwardenOrder: String, CaseIterable {
    case name, recent, favorites

    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .recent: String(localized: "Recently updated")
        case .favorites: String(localized: "Favorites first")
        }
    }

    func precedes(_ left: BitwardenItem, _ right: BitwardenItem) -> Bool {
        switch self {
        case .favorites where left.favorite != right.favorite: return left.favorite
        case .recent where left.revisionDate != right.revisionDate:
            return (left.revisionDate ?? .distantPast) > (right.revisionDate ?? .distantPast)
        default:
            let result = left.name.localizedStandardCompare(right.name)
            return result == .orderedSame ? left.id < right.id : result == .orderedAscending
        }
    }
}

struct BitwardenQuery {
    private let terms: [String]

    init(_ text: String) {
        terms = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    func matches(_ item: BitwardenItem) -> Bool {
        let sites = item.uris.map(\.uri).joined(separator: " ")
        let fields = [item.name, item.username, sites, item.folderName ?? "", item.notes,
                      item.identity?.fullName ?? "", item.identity?.email ?? "", item.card?.brand ?? ""]
        let text = fields.joined(separator: " ").lowercased()
        return terms.allSatisfy { term in
            let pair = term.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, !pair[1].isEmpty else { return text.contains(term) }
            let value = String(pair[1])
            switch pair[0] {
            case "name": return item.name.lowercased().contains(value)
            case "user": return item.username.lowercased().contains(value)
            case "site": return sites.lowercased().contains(value)
            case "folder": return item.folderName?.lowercased().contains(value) == true
            case "is" where value == "favorite": return item.favorite
            case "has" where value == "passkey": return item.hasPasskey
            default: return text.contains(term)
            }
        }
    }
}
