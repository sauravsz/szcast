import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class DuckDuckGoEmailDraft {
    var inputToken: String = ""
    var isSubmitting: Bool = false
    var errorMessage: String?

    private struct Entry {
        weak var service: DuckDuckGoEmailService?
        let draft: DuckDuckGoEmailDraft
    }

    private static var registry: [ObjectIdentifier: Entry] = [:]

    static func forService(_ service: DuckDuckGoEmailService) -> DuckDuckGoEmailDraft {
        let id = ObjectIdentifier(service)
        if let entry = registry[id], entry.service === service {
            return entry.draft
        }
        registry = registry.filter { $0.value.service != nil }
        let draft = DuckDuckGoEmailDraft()
        registry[id] = Entry(service: service, draft: draft)
        return draft
    }
}

struct DuckDuckGoEmailScreen: PaletteScreen {
    let service: DuckDuckGoEmailService
    let core: AppCore
    let vm: PaletteState

    private var draft: DuckDuckGoEmailDraft {
        DuckDuckGoEmailDraft.forService(service)
    }

    struct Row: Identifiable {
        let id: String
        let title: String
    }

    var rows: [Row] {
        if service.hasToken {
            return [Row(id: "generate", title: String(localized: "Generate Address"))]
        } else {
            return [Row(id: "save", title: String(localized: "Save Token"))]
        }
    }

    var primaryActionTitle: String {
        service.hasToken ? String(localized: "Generate Address") : String(localized: "Save Token")
    }

    func isPrimaryActionEnabled(at selection: Int) -> Bool {
        !draft.isSubmitting
    }

    func activate(at selection: Int) {
        let draft = self.draft
        guard !draft.isSubmitting else { return }

        if service.hasToken {
            draft.isSubmitting = true
            Task { @MainActor in
                defer { draft.isSubmitting = false }
                core.paletteCoordinator.hidePalette()
                let result = await service.generateAndCopy()
                core.showMessage(result.message, tone: result.success ? .success : .danger)
            }
        } else {
            guard let clean = DuckDuckGoEmailService.normalizeToken(draft.inputToken) else {
                draft.errorMessage = String(localized: "Please enter a valid token.")
                return
            }
            draft.errorMessage = nil
            draft.isSubmitting = true
            service.token = clean
            draft.inputToken = ""
            Task { @MainActor in
                defer { draft.isSubmitting = false }
                core.paletteCoordinator.hidePalette()
                let result = await service.generateAndCopy()
                core.showMessage(result.message, tone: result.success ? .success : .danger)
            }
        }
    }

    func secondary(at selection: Int) -> Bool {
        return false
    }

    func tab(at selection: Int, backwards: Bool) -> Bool {
        true
    }

    func body(selection: Int, scroll: ScrollIntent) -> AnyView {
        AnyView(
            DuckDuckGoEmailContentView(
                service: service,
                draft: draft,
                onActivate: { activate(at: 0) }
            )
        )
    }
}

private struct DuckDuckGoEmailContentView: View {
    let service: DuckDuckGoEmailService
    @Bindable var draft: DuckDuckGoEmailDraft
    let onActivate: () -> Void
    @Environment(PaletteState.self) private var palette
    @FocusState private var tokenFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: "envelope.badge.shield.half.filled")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(DashboardPalette.rawAmber)
                    .frame(width: 44, height: 44)
                    .background(DashboardPalette.rawAmber.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "DuckDuckGo Email Protection"))
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text(String(localized: "Generate on-demand private @duck.com forwarding addresses."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Theme.Spacing.lg)
            .padding(.top, Theme.Spacing.lg)

            Divider()

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                if service.hasToken {
                    HStack(spacing: Theme.Spacing.sm) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(DashboardPalette.liveGreen)
                        Text(String(localized: "DuckDuckGo Token is configured in Keychain."))
                            .font(.callout)
                            .foregroundStyle(.primary)
                    }

                    Button {
                        onActivate()
                    } label: {
                        Label(
                            String(localized: "Generate & Copy New Duck Address (Hyper + D)"),
                            systemImage: "sparkles"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.orange)
                    .disabled(draft.isSubmitting)

                    Button(role: .destructive) {
                        service.token = nil
                        draft.inputToken = ""
                        draft.errorMessage = nil
                    } label: {
                        Text(String(localized: "Reset Token…"))
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text(String(localized: "Paste your DuckDuckGo Email Bearer token below:"))
                        .font(.callout.weight(.medium))

                    SecureField("Bearer token...", text: $draft.inputToken)
                        .textFieldStyle(.roundedBorder)
                        .focused($tokenFocused)
                        .onSubmit { onActivate() }
                        .onChange(of: draft.inputToken) { _, _ in
                            if draft.errorMessage != nil {
                                draft.errorMessage = nil
                            }
                        }

                    if let err = draft.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(DashboardPalette.errorText)
                    }

                    HStack(spacing: Theme.Spacing.md) {
                        Button {
                            if let url = URL(string: "https://duckduckgo.com/email") {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Label(String(localized: "Get Token (duckduckgo.com/email)"), systemImage: "arrow.up.right")
                        }
                        .buttonStyle(.link)
                        .font(.caption)

                        Spacer()

                        Button(String(localized: "Save & Generate Address")) {
                            onActivate()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.orange)
                        .disabled(
                            draft.isSubmitting
                                || DuckDuckGoEmailService.normalizeToken(draft.inputToken) == nil
                        )
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.lg)
            .padding(.bottom, Theme.Spacing.xl)

            Spacer()
        }
        .onChange(of: tokenFocused) { _, focused in
            palette.noteEditingField(focused)
        }
        .onChange(of: service.hasToken) { _, hasToken in
            if hasToken { palette.noteEditingField(false) }
        }
        .onDisappear {
            palette.noteEditingField(false)
            draft.errorMessage = nil
        }
    }
}
