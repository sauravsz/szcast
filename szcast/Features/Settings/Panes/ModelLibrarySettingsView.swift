import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ModelLibraryCategory: String, CaseIterable, Identifiable {
    case models = "Models"
    case byok = "BYOK & Routing"

    var id: Self { self }
}

struct BYOKTextModelEntry: Identifiable {
    let connection: AIConnection
    let model: String

    var id: String { "\(connection.id.uuidString):\(model)" }
}

enum CloudVoiceProviderTarget: String, Identifiable {
    case groq
    case deepgram

    var id: String { rawValue }
}

struct ModelLibrarySettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) var settings
    @Environment(AISettingsStore.self) var aiSettings
    @Environment(ChatGPTSubscriptionManager.self) var subscription
    @Environment(InstalledAIManager.self) var installedAI
    @Environment(QuickActionSettingsStore.self) var quickActionSettings
    @Environment(DictationCoordinator.self) var coordinator
    @Environment(SettingsNavigationState.self) private var navigation

    @State var selectedCategory: ModelLibraryCategory = .models
    @State var searchQuery = ""
    @State var installedOnly = false

    @State var modelSizes: [DictationModel: Int64] = [:]
    @State var textModelSizes: [DictationTextModel: Int64] = [:]
    @State var providersPresented = false
    @State var byokEditor: AIConnectionEditorTarget?
    @State var cloudVoiceEditor: CloudVoiceProviderTarget?
    @State var byokModelEditor: BYOKTextModelEntry?
    @State var pendingRemoval: AIConnection?
    @State var byokKeyStatuses: [UUID: Bool] = [:]
    @State var byokErrorMessage: String?
    @State var downloadErrorMessage: String?

    var body: some View {
        @Bindable var bSettings = settings

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 22) {
                headerAndBentoStrip
                searchAndCategoryBar

                if let errorText = downloadErrorMessage ?? byokErrorMessage {
                    errorBanner(errorText)
                }

                if isEmptySearchResult {
                    emptySearchCard
                } else {
                    if showsModelsSection {
                        modelsSection(bSettings: $bSettings)
                    }
                    if showsBYOKSection {
                        byokAndRoutingSection
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .settingsScrollTarget(.modelLibrary)
        .onChange(of: navigation.scrollRequest, initial: true) { _, request in
            applyScrollRequest(request)
        }
        .settingsEditorPanel(isPresented: $providersPresented) {
            AIProvidersPanel(onDone: {
                providersPresented = false
                refreshBYOKSnapshots()
            })
        }
        .settingsEditorPanel(item: $byokEditor) { target in
            AIConnectionEditorPanel(
                target: target,
                onSave: saveBYOKConnection,
                onCancel: { byokEditor = nil }
            )
        }
        .settingsEditorPanel(item: $cloudVoiceEditor) { target in
            CloudVoiceSetupPanel(
                target: target,
                hasBYOKGroqKey: hasEnabledBYOKGroqConnection,
                onActivate: {
                    switch target {
                    case .groq:
                        settings.dictationCloudSpeechProvider = .groq
                        settings.dictationTranscriptionProvider = .cloud
                    case .deepgram:
                        settings.dictationCloudSpeechProvider = .deepgram
                        settings.dictationTranscriptionProvider = .cloud
                    }
                    cloudVoiceEditor = nil
                },
                onClose: { cloudVoiceEditor = nil }
            )
        }
        .settingsEditorPanel(item: $byokModelEditor) { entry in
            BYOKModelNameEditorPanel(
                connection: entry.connection,
                modelID: entry.model,
                onSave: { displayName in
                    saveBYOKModelDisplayName(displayName, model: entry.model, connectionID: entry.connection.id)
                },
                onEditConnection: {
                    byokModelEditor = nil
                    openBYOKEditor(for: entry.connection)
                },
                onCancel: { byokModelEditor = nil }
            )
        }
        .confirmationDialog(
            pendingRemoval.map { String(localized: "Remove “\($0.title)”?") }
                ?? String(localized: "Remove connection?"),
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove Connection", role: .destructive) {
                if let target = pendingRemoval {
                    if !AIConnectionKeychainHelper.remove(target, settings: aiSettings) {
                        byokErrorMessage = String(localized: "Could not remove saved API credentials.")
                    }
                    pendingRemoval = nil
                    refreshBYOKSnapshots()
                }
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Its saved API key will also be deleted.")
        }
        .task {
            core.applyInstalledAILifecycle()
            refreshBYOKSnapshots()
            await refreshLibraryStatus()
        }
        .onChange(of: settings.aiEnabled) {
            core.applyInstalledAILifecycle()
            syncAISelection()
        }
        .onChange(of: aiSettings.enabledInstalledProviders) {
            core.applyInstalledAILifecycle()
            syncAISelection()
        }
        .onChange(of: aiSettings.connections) { refreshBYOKSnapshots() }
        .onChange(of: subscription.models) { syncAISelection() }
        .onChange(of: subscription.phase) { syncAISelection() }
        .onChange(of: installedAI.statuses) { syncAISelection() }
    }

    // MARK: - Header & Active Pipeline Strip

    private var headerAndBentoStrip: some View {
        VStack(alignment: .leading, spacing: 14) {
            DashboardPageHeader("Model Library")

            HStack(spacing: 0) {
                LibraryPipelineSegment(
                    eyebrow: String(localized: "VOICE"),
                    value: activeVoiceLabel,
                    meta: activeVoiceIsCloud ? String(localized: "Cloud BYOK") : String(localized: "On-Device"),
                    dotColor: activeVoiceIsCloud ? DashboardPalette.rausch : DashboardPalette.liveGreen
                ) {
                    selectCategory(.models)
                }

                Divider().overlay(DashboardPalette.hairline).frame(height: 36)

                LibraryPipelineSegment(
                    eyebrow: String(localized: "CLEANUP"),
                    value: activeCleanupSummary,
                    meta: activeCleanupScope,
                    dotColor: settings.dictationS1Enabled ? DashboardPalette.liveGreen : DashboardPalette.muted
                ) {
                    selectCategory(.models)
                }

                Divider().overlay(DashboardPalette.hairline).frame(height: 36)

                LibraryPipelineSegment(
                    eyebrow: String(localized: "API KEYS"),
                    value: byokBentoTitle,
                    meta: providerSummary,
                    dotColor: readyBYOKCount > 0 ? DashboardPalette.liveGreen : DashboardPalette.muted
                ) {
                    selectCategory(.byok)
                }
            }
            .padding(.vertical, 4)
            .background(DashboardPalette.surfaceCard)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DashboardPalette.hairline, lineWidth: 1)
            )
        }
    }

    private func applyScrollRequest(_ request: SettingsScrollRequest?) {
        guard request?.target.tab == .modelLibrary else { return }
        switch request?.target.anchor {
        case .modelLibraryAIModels:
            selectedCategory = .byok
        case .modelLibrarySpeech, .modelLibraryTextModels, .none:
            selectedCategory = .models
        default:
            selectedCategory = .models
        }
        searchQuery = ""
        installedOnly = false
    }

    private func selectCategory(_ category: ModelLibraryCategory) {
        withAnimation(DashboardCardMotion.gentle) {
            selectedCategory = category
        }
    }

    private var searchAndCategoryBar: some View {
        HStack(alignment: .center, spacing: 16) {
            HStack(spacing: 18) {
                ForEach(ModelLibraryCategory.allCases) { category in
                    DashboardUnderlineTab(
                        title: category.rawValue,
                        isSelected: selectedCategory == category
                    ) {
                        withAnimation(DashboardCardMotion.gentle) { selectedCategory = category }
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DashboardPalette.muted)
                        .accessibilityHidden(true)

                    TextField("Search models or providers…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .dashboardFont(size: 12)
                        .foregroundStyle(DashboardPalette.ink)
                        .accessibilityLabel(String(localized: "Search models or providers"))

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(DashboardPalette.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Clear model search"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minWidth: 190, maxWidth: 260)
                .background(DashboardPalette.surfaceCard)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(DashboardPalette.hairline, lineWidth: 1))

                Button {
                    withAnimation(DashboardCardMotion.gentle) { installedOnly.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(installedOnly ? DashboardPalette.liveGreen : DashboardPalette.muted.opacity(0.45))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text("Installed")
                            .dashboardFont(size: 11.5, weight: .medium)
                    }
                    .foregroundStyle(installedOnly ? DashboardPalette.selectedSegmentInk : DashboardPalette.body)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(installedOnly ? DashboardPalette.selectedSegmentBg : DashboardPalette.surfaceSoft)
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            installedOnly ? DashboardPalette.selectedSegmentBg : DashboardPalette.hairline,
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Filter installed models only"))
                .accessibilityAddTraits(installedOnly ? .isSelected : [])
            }
            .padding(.bottom, 6)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DashboardPalette.hairline)
                .frame(height: 1)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DashboardPalette.rausch)
            Text(message)
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.ink)
            Spacer()
            Button("Dismiss") {
                downloadErrorMessage = nil
                byokErrorMessage = nil
            }
            .buttonStyle(.plain)
            .dashboardFont(size: 11, weight: .medium)
            .foregroundStyle(DashboardPalette.rausch)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DashboardPalette.rauschSoft)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DashboardPalette.rauschGlowStroke, lineWidth: 1)
        )
    }

    private var emptySearchCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .dashboardFont(size: 24)
                .foregroundStyle(DashboardPalette.muted)
            Text("No matching models")
                .dashboardFont(size: 15, weight: .semibold)
                .foregroundStyle(DashboardPalette.ink)
            Text("Try another search term or show all models.")
                .dashboardFont(size: 12)
                .foregroundStyle(DashboardPalette.muted)
            Button("Reset Filters") {
                searchQuery = ""
                installedOnly = false
            }
            .buttonStyle(.plain)
            .dashboardFont(size: 12, weight: .medium)
            .foregroundStyle(DashboardPalette.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(DashboardPalette.rausch))
        }
        .dashboardSurfaceCard(padding: 28, alignment: .center)
    }
}
