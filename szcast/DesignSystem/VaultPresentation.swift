import SwiftUI

struct VaultColumns<Sidebar: View, ListContent: View, Inspector: View>: View {
    let divider: Color
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let list: () -> ListContent
    @ViewBuilder let inspector: () -> Inspector

    var body: some View {
        HStack(spacing: 0) {
            sidebar().frame(width: 172)
            Divider().overlay(divider)
            list().frame(width: 244)
            Divider().overlay(divider)
            inspector().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct VaultEmptyState: View {
    let symbol: String
    let title: LocalizedStringResource

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tertiary).accessibilityHidden(true)
            Text(title).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct VaultFilterRow: View {
    let name: String
    let symbol: String
    let count: Int
    let selected: Bool
    let highlight: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11)).frame(width: 14)
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                Text(name).font(.system(size: 11.5, weight: selected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 {
                    Text(count, format: .number).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? highlight : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .adaptiveHelp(name)
    }
}
