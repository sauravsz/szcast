import SwiftUI

/// A titled metadata block displaying label/value rows separated by hairline dividers.
struct MetadataInfoSection: View {
    struct Row: Identifiable {
        let label: String
        let value: Text
        var id: String { label }

        init(label: String, value: String) {
            self.label = label
            self.value = Text(value)
        }

        init(label: String, keycaps: [String]) {
            self.label = label
            self.value = KeyCapChip.inlineText(keycaps)
        }
    }

    @Environment(\.metrics) private var metrics
    let title: LocalizedStringKey
    let rows: [Row]

    init(title: LocalizedStringKey = "Information", rows: [Row]) {
        self.title = title
        self.rows = rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            Text(title)
                .font(metrics.typography.sectionHeader)
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider() }
                    HStack(spacing: metrics.spacing.sm) {
                        Text(row.label).foregroundStyle(.secondary)
                        Spacer(minLength: metrics.spacing.lg)
                        row.value.lineLimit(1).truncationMode(.middle)
                    }
                    .font(metrics.typography.keyCap)
                    .padding(.vertical, metrics.spacing.xs)
                }
            }
        }
        .padding(.vertical, metrics.spacing.md)
    }
}
