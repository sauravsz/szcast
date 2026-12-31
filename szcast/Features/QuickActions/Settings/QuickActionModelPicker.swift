import SwiftUI

/// One action's own route from the models configured in Quick AI, staged until Save.
struct QuickActionModelPicker: View {
    @Binding var selection: AIModelSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text("Model")
                .font(.callout.weight(.medium))
            AIModelSelectionRows(
                selection: selection,
                inheritedTitle: String(localized: "Same as Quick AI"),
                showsEffortPicker: false,
                select: { selection = $0 },
                modelLabel: { Text("Model") },
                effortLabel: { EmptyView() })
                .labelsHidden()
        }
    }
}
