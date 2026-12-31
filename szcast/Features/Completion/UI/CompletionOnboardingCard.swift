import SwiftUI

/// Interactive onboarding card letting users try `;;` completion locally before opting in globally.
struct CompletionOnboardingCard: View {
    @Environment(AppSettings.self) private var settings
    let accessibilityTrusted: Bool
    let onOpenAccessibility: () -> Void

    @State private var draft = ""
    @State private var lastInserted: String?

    private static let samples = [";;", ";;date", ";;shrug", ";;@skill", ";;?"]

    private var trigger: String {
        CompletionTriggerDetector.normalizeTrigger(settings.contextualCompletionTrigger)
    }

    private var activeQuery: String? {
        guard let range = draft.range(of: trigger, options: .backwards) else { return nil }
        return String(draft[range.upperBound...])
    }

    private var matches: [CompletionMatch] {
        guard let query = activeQuery else { return [] }
        let parsed = CompletionQuery.parse(query)
        let starters = CompletionItem.builtInStarterItems(clipboard: "https://szcast.app")
        switch parsed.mode {
        case .cheatSheet:
            return Array(CompletionItem.cheatSheetItems.prefix(4)).map {
                CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
            }
        case .scopePicker(let filter):
            return Array(CompletionItem.scopePickerItems(filter: filter).prefix(4)).map {
                CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
            }
        case .scoped(let source, _, _):
            let scoped = CompletionItem.scopePickerItems(filter: source.scopeName)
            return Array(scoped.prefix(4)).map {
                CompletionMatch(item: $0, score: 0, labelHighlights: [], matchedField: .none)
            }
        case .empty, .literalAt, .path, .search:
            return Array(
                CompletionFuzzyRanker.rank(
                    items: starters,
                    query: parsed.searchTerm,
                    learningSnapshot: nil,
                    context: nil
                ).prefix(4)
            )
        }
    }

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            OnboardingCard {
                tryItSection
                if !matches.isEmpty {
                    OnboardingDivider()
                    previewList
                }
                OnboardingDivider()
                enableRow(settings: $settings)
                if settings.contextualCompletionEnabled && !accessibilityTrusted {
                    OnboardingDivider()
                    accessibilityRow
                }
            }
            Text("The try-it box runs only inside this window and never listens to other apps.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Theme.Spacing.xs)
        }
    }

    private var tryItSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                TextField("Type ;;date, ;;shrug, ;;@skill, or ;;?", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                    .onSubmit {
                        if let first = matches.first?.item {
                            applySampleItem(first)
                        }
                    }
                    .accessibilityLabel("Try contextual completion")
                if let lastInserted {
                    DashboardStatusBadge(text: lastInserted, style: .greenSoft)
                }
            }
            HStack(spacing: Theme.Spacing.xs) {
                Text("Try:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Self.samples, id: \.self) { sample in
                    Button(sample) {
                        draft = sample
                        lastInserted = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .font(.system(size: 11, design: .monospaced))
                    .accessibilityLabel("Insert sample \(sample)")
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.lg)
    }

    private var previewList: some View {
        VStack(spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.item.id) { index, match in
                if index > 0 {
                    Rectangle()
                        .fill(Theme.Colors.cardStroke)
                        .frame(height: Theme.Size.hairline)
                        .padding(.leading, Theme.Spacing.xl)
                }
                Button {
                    applySampleItem(match.item)
                } label: {
                    HStack(spacing: Theme.Spacing.md) {
                        Text(match.item.label)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                        if let desc = match.item.description {
                            Text(desc)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        DashboardStatusBadge(text: match.item.badge, style: .neutral)
                    }
                    .padding(.horizontal, Theme.Spacing.xl)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Inserts this preview item into the try-it field.")
            }
        }
    }

    private func enableRow(settings: Bindable<AppSettings>) -> some View {
        OnboardingRow(
            title: String(localized: "Enable contextual completion"),
            subtitle: String(localized: "Optional — pauses automatically during Secure Input."),
            systemImage: "text.append",
            tint: .indigo
        ) {
            Toggle("", isOn: settings.contextualCompletionEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(String(localized: "Enable contextual completion"))
        }
    }

    private var accessibilityRow: some View {
        OnboardingRow(
            title: PrivacySettings.current.appControl.resolved(),
            subtitle: String(localized: "Needed before ;; works inside other apps."),
            systemImage: "accessibility",
            tint: .blue
        ) {
            Button("Grant Access…", action: onOpenAccessibility)
                .controlSize(.small)
        }
    }

    private func applySampleItem(_ item: CompletionItem) {
        guard let range = draft.range(of: trigger, options: .backwards) else { return }
        switch item.kind {
        case .scopePicker:
            draft = String(draft[..<range.lowerBound]) + "\(trigger)\(item.key) "
            lastInserted = nil
        case .cheatSheet:
            lastInserted = "Preview only"
        default:
            draft = String(draft[..<range.lowerBound]) + item.insertionText
            lastInserted = "Inserted"
        }
    }
}
