import AVFoundation
import AppKit
import Combine
import SwiftUI

/// The first-launch wizard, built from the app's own controls; re-runnable from Settings.
struct OnboardingView: View {
    @State private var step = 0
    @State private var model = OnboardingModel()
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(HotKeyManager.self) private var hotKeys

    @State private var accessibilityTrusted = Permissions.isAccessibilityTrusted()
    @State private var microphoneAccess = Permissions.microphoneAccess()
    @State private var fullDiskAccess = Permissions.hasFullDiskAccess()
    @State private var isRefreshingPermissions = false
    private let refreshTimer = Timer.publish(every: 1, tolerance: 0.25, on: .main, in: .common).autoconnect()

    private static let lastStep = 5
    private static let permissionsStep = 1
    private static let dictationStep = 2
    private static let raycastStepIndex = 3
    private static let completionStepIndex = 4
    private static let modelChoices = DictationModel.allCases.sorted {
        $0.approximateInstalledMegabytes < $1.approximateInstalledMegabytes
    }
    static let width: CGFloat = 520
    private static let privacyDetailsURL = URL(string: "https://szcast-docs.vercel.app/privacy")!
    /// Only until the first layout measures the real one, which is what the window then takes.
    static let initialSize = CGSize(width: width, height: 352)

    var body: some View {
        VStack(spacing: Theme.Spacing.lg) {
            hero
            stepContent
            footer
        }
        // Less on top: the title bar adds 32pt, and the lights must be cleared.
        .padding(.top, Theme.Spacing.xs)
        .padding([.horizontal, .bottom], Theme.Spacing.xxl)
        .frame(maxWidth: .infinity)
        // The ideal height, not the window's, so sizing to it converges instead of feeding back.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            core.onboardingCoordinator.fit(height: $0)
        }
        // Only the gradient reaches under the titlebar; the content stays in the safe area.
        .background(
            LinearGradient(
                colors: [Theme.Colors.sheen, Color.clear],
                startPoint: .top, endPoint: .center
            )
            .ignoresSafeArea()
        )
        // Onboarding's shortcut step has a recorder too, and it isn't inside a `SettingsPane`.
        .shortcutRecorderPopoverHost()
        .tint(Theme.Colors.settingsAccent)
        .animation(.easeInOut(duration: 0.2), value: step)
        .onAppear { refreshPermissions() }
        .onChange(of: step) { _, newStep in
            if newStep == Self.permissionsStep || newStep == Self.completionStepIndex { refreshPermissions() }
        }
        .onReceive(refreshTimer) { _ in
            guard step == Self.permissionsStep || step == Self.completionStepIndex else { return }
            refreshPermissions()
        }
    }

    // MARK: - Hero (icon/glyph + title + subtitle)

    private var hero: some View {
        VStack(spacing: Theme.Spacing.md) {
            heroMark
            VStack(spacing: Theme.Spacing.xs) {
                Text(title)
                    .font(.title2.weight(.bold))
                subtitle
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var heroMark: some View {
        if step == 0 {
            Image(nsImage: Self.appIcon)
                .resizable()
                .frame(width: 60, height: 60)
                .accessibilityHidden(true)
        } else {
            Image(systemName: heroSymbol)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(heroTint)
                .frame(width: 60, height: 60)
                .background(Circle().fill(heroTint.opacity(0.14)))
                .accessibilityHidden(true)
        }
    }

    private var title: String {
        switch step {
        case 0: String(localized: "Welcome to szcast")
        case Self.permissionsStep: String(localized: "Permissions")
        case Self.dictationStep: String(localized: "Choose a dictation model")
        case Self.raycastStepIndex: String(localized: "Import from Raycast")
        case Self.completionStepIndex: String(localized: "Try quick completion")
        default: String(localized: "You're all set")
        }
    }

    private var subtitle: Text {
        switch step {
        case 0: Text("Set a shortcut to summon the launcher from anywhere.")
        case Self.permissionsStep:
            Text("Grant only what you need — macOS asks for these so szcast can paste, listen, or search.")
        case Self.dictationStep:
            Text("Pick the local speech model that fits your Mac. Nothing downloads during setup.")
        case Self.raycastStepIndex:
            Text("Bring your shortcuts, favorites, and clipboard history along.")
        case Self.completionStepIndex:
            Text("Type ;; in any app to search snippets, files, Git refs, or paths. It stays off until you turn it on.")
        default: readyMessage
        }
    }

    private var heroSymbol: String {
        switch step {
        case Self.permissionsStep: "lock.shield"
        case Self.dictationStep: "waveform"
        case Self.raycastStepIndex: "wand.and.stars"
        case Self.completionStepIndex: "text.append"
        default: "checkmark"
        }
    }

    private var heroTint: Color {
        switch step {
        case Self.permissionsStep: .blue
        case Self.dictationStep: .pink
        case Self.raycastStepIndex: .orange
        case Self.completionStepIndex: .indigo
        default: .green
        }
    }

    private var readyMessage: Text {
        if let caps = hotKeys.binding(for: .togglePalette)?.keycaps {
            return Text("Press \(KeyCapChip.inlineText(caps)) anytime to start using szcast.")
        }
        return Text("szcast is ready. Set a shortcut in Settings to summon it.")
    }

    // MARK: - Step content

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case 0: shortcutStep
        case Self.permissionsStep: permissionsStep
        case Self.dictationStep: dictationModelStep
        case Self.raycastStepIndex: raycastStep
        case Self.completionStepIndex:
            CompletionOnboardingCard(
                accessibilityTrusted: accessibilityTrusted,
                onOpenAccessibility: { Permissions.openAccessibilitySettings() }
            )
        default: doneStep
        }
    }

    private var shortcutStep: some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            OnboardingCard {
                OnboardingRow(
                    title: String(localized: "onboarding-open-launcher", defaultValue: "App Launcher"),
                    subtitle: String(localized: "No default shortcut is set — record one to open szcast."),
                    systemImage: "magnifyingglass", tint: .blue
                ) {
                    ShortcutRecorder(action: .togglePalette)
                }
                OnboardingDivider()
                OnboardingRow(
                    title: String(localized: "Launch at login"),
                    subtitle: String(localized: "Start szcast automatically when you log in."),
                    systemImage: "power", tint: .green
                ) {
                    Toggle("", isOn: $settings.launchAtLogin)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .accessibilityLabel(String(localized: "Launch at login"))
                }
                OnboardingDivider()
                OnboardingRow(
                    title: String(localized: "Share daily usage count"),
                    subtitle: String(
                        localized: """
                            Sends a random installation ID and app version once per active day. \
                            No vault or activity details.
                            """
                    ),
                    systemImage: "chart.bar", tint: .secondary
                ) {
                    Toggle("", isOn: $settings.usageCountEnabled)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .accessibilityLabel(String(localized: "Share daily usage count"))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.md) {
                caption(String(localized: "You can change these anytime in Settings."))
                Spacer(minLength: 0)
                Link(destination: Self.privacyDetailsURL) {
                    HStack(spacing: 3) {
                        Text(String(localized: "Read privacy details"))
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.settingsAccent)
                }
                .padding(.trailing, Theme.Spacing.xs)
            }
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            OnboardingCard {
                accessibilityPermissionRow
                OnboardingDivider()
                microphonePermissionRow
                OnboardingDivider()
                fullDiskAccessPermissionRow
            }
            caption(String(localized: "Every permission is optional — you can change them anytime in Settings › Permissions."))
        }
    }

    private var accessibilityPermissionRow: some View {
        OnboardingRow(
            title: PrivacySettings.current.appControl.resolved(),
            subtitle: String(
                localized: "Allows pasting clipboard items, expanded snippets, and dictation into active apps."
            ),
            systemImage: "accessibility", tint: .blue
        ) {
            permissionControl(
                statusText: accessibilityTrusted ? String(localized: "Granted") : String(localized: "Not granted"),
                style: accessibilityTrusted ? .greenSoft : .amberSoft,
                buttonTitle: accessibilityTrusted ? String(localized: "Open…") : String(localized: "Grant Access…"),
                action: { Permissions.openAccessibilitySettings() }
            )
        }
    }

    private var microphonePermissionRow: some View {
        let isGranted = microphoneAccess == .authorized
        let needsPrompt = microphoneAccess == .notDetermined
        let statusText: String =
            isGranted
            ? String(localized: "Granted")
            : (needsPrompt ? String(localized: "Not asked yet") : String(localized: "Not granted"))
        let style: DashboardStatusBadge.Style = isGranted ? .greenSoft : (needsPrompt ? .neutral : .amberSoft)
        return OnboardingRow(
            title: String(localized: "Microphone"),
            subtitle: String(
                localized: """
                    Optional — records speech locally for dictation and meetings. \
                    Audio stays on your Mac unless you choose a cloud provider.
                    """
            ),
            systemImage: "mic.fill", tint: .pink
        ) {
            permissionControl(
                statusText: statusText,
                style: style,
                buttonTitle: needsPrompt ? String(localized: "Grant Access…") : String(localized: "Open…"),
                action: requestOrOpenMicrophone
            )
        }
    }

    private var fullDiskAccessPermissionRow: some View {
        OnboardingRow(
            title: String(localized: "Full Disk Access"),
            subtitle: String(
                localized: """
                    Optional — only needed for whole-disk File Search and protected folders in Uninstall. \
                    Skip for now if you don't need them.
                    """
            ),
            systemImage: "internaldrive.fill", tint: .secondary
        ) {
            permissionControl(
                statusText: fullDiskAccess ? String(localized: "Granted") : String(localized: "Not granted"),
                style: fullDiskAccess ? .greenSoft : .amberSoft,
                buttonTitle: String(localized: "Open…"),
                action: { Permissions.openFullDiskAccessSettings() }
            )
        }
    }

    private var dictationModelStep: some View {
        let recommended = DictationModel.recommended(forLanguage: nil)
        let isCloudActive = settings.dictationTranscriptionProvider == .cloud
        return VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            if isCloudActive {
                caption(
                    String(
                        localized: """
                            Cloud transcription is active. Select a model to switch to local dictation, \
                            or continue to keep it.
                            """
                    )
                )
            }
            OnboardingCard {
                ForEach(Array(Self.modelChoices.enumerated()), id: \.element.id) { index, choice in
                    if index > 0 { OnboardingDivider() }
                    modelChoiceRow(
                        choice,
                        isSelected: !isCloudActive && settings.dictationModel == choice,
                        isRecommended: choice == recommended
                    )
                }
            }
            caption(
                String(
                    localized: """
                        No download starts now. Download locally later — or switch to cloud \
                        with your own API key — in Settings › Dictation & AI.
                        """
                )
            )
        }
    }

    private func modelChoiceRow(_ choice: DictationModel, isSelected: Bool, isRecommended: Bool) -> some View {
        Button {
            settings.dictationTranscriptionProvider = .local
            settings.dictationModel = choice
        } label: {
            HStack(spacing: Theme.Spacing.lg) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isSelected ? Theme.Colors.settingsAccent : Color.secondary)
                    .frame(width: Theme.Size.settingsRowIcon)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs / 2) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(choice.title)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        if isRecommended {
                            DashboardStatusBadge(text: String(localized: "Recommended"), style: .rauschSoft)
                        }
                    }
                    Text(Self.modelDetail(for: choice))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.vertical, Theme.Spacing.md + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.Colors.settingsAccent.opacity(0.08) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var raycastStep: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            OnboardingCard {
                OnboardingRow(
                    title: String(localized: "Raycast Export"),
                    subtitle: model.fileSubtitle,
                    systemImage: "doc.badge.gearshape", tint: .orange
                ) {
                    Button("Choose…") { model.chooseFile() }.controlSize(.small)
                }
                OnboardingDivider()
                OnboardingRow(
                    title: String(localized: "Passphrase"),
                    subtitle: String(localized: "The password you set when exporting from Raycast."),
                    systemImage: "key", tint: .gray
                ) {
                    RevealableSecureField(title: String(localized: "Passphrase"), text: $model.passphrase)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .onSubmit { model.run(core: core) }
                }
            }
            RaycastImportSelection(selection: $model.selection)
                .padding(.horizontal, Theme.Spacing.xs)
            if let status = model.status {
                importStatus(status)
            } else {
                caption(String(localized: "Optional — you can import later in Settings › Backup."))
            }
        }
    }

    private var doneStep: some View {
        caption(String(localized: "Everything's ready. Hit Get Started to open the launcher."))
            .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Footer (step dots + navigation)

    private var footer: some View {
        VStack(spacing: Theme.Spacing.lg) {
            HStack(spacing: Theme.Spacing.sm) {
                ForEach(0...Self.lastStep, id: \.self) { index in
                    Circle()
                        .fill(index == step ? Color.primary : Color.primary.opacity(0.2))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Step \(step + 1) of \(Self.lastStep + 1)"))
            HStack {
                if step > 0 {
                    Button {
                        step -= 1
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if showsSkip {
                    Button("Skip") { advance() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                if step == Self.raycastStepIndex && model.importing {
                    Button(action: primaryAction) {
                        HStack(spacing: Theme.Spacing.sm) {
                            ProgressView().controlSize(.small)
                            Text("Importing…")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(true)
                    .accessibilityLabel(String(localized: "Importing…"))
                } else {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(primaryDisabled)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var showsSkip: Bool {
        step == Self.raycastStepIndex && !model.didImport
    }

    private var primaryTitle: String {
        switch step {
        case Self.raycastStepIndex:
            if model.didImport {
                String(localized: "Continue")
            } else if model.importing {
                String(localized: "Importing…")
            } else {
                String(localized: "Import")
            }
        case Self.lastStep:
            String(localized: "Get Started")
        default:
            String(localized: "Continue")
        }
    }

    private var primaryDisabled: Bool {
        step == Self.raycastStepIndex && !model.didImport && !model.canImport
    }

    private func primaryAction() {
        switch step {
        case Self.raycastStepIndex where !model.didImport:
            model.run(core: core)
        case Self.lastStep:
            core.onboardingCoordinator.finishOnboarding()
        default:
            advance()
        }
    }

    private func advance() {
        step = min(step + 1, Self.lastStep)
    }

    // MARK: - Permissions helpers

    private func requestOrOpenMicrophone() {
        if microphoneAccess == .notDetermined {
            Task {
                _ = await Permissions.requestMicrophoneAccess()
                microphoneAccess = Permissions.microphoneAccess()
            }
        } else {
            Permissions.openMicrophoneSettings()
        }
    }

    private func refreshPermissions() {
        guard !isRefreshingPermissions else { return }
        isRefreshingPermissions = true
        Task {
            defer { isRefreshingPermissions = false }
            let trusted = Permissions.isAccessibilityTrusted()
            if trusted != accessibilityTrusted { accessibilityTrusted = trusted }
            let mic = Permissions.microphoneAccess()
            if mic != microphoneAccess { microphoneAccess = mic }
            let disk = await Permissions.checkFullDiskAccessAsync()
            if disk != fullDiskAccess { fullDiskAccess = disk }
        }
    }

    private func permissionControl(
        statusText: String,
        style: DashboardStatusBadge.Style,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
            DashboardStatusBadge(text: statusText, style: style)
            Button(buttonTitle, action: action)
                .controlSize(.small)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Shared bits

    private static func modelDetail(for choice: DictationModel) -> String {
        let size = choice.approximateInstalledMegabytes
        switch choice {
        case .ctcSmall:
            return String(localized: "English only · Fastest, smallest download (~\(size) MB).")
        case .redux:
            return String(localized: "25 languages · Fast and lightweight (~\(size) MB).")
        case .ultra:
            return String(localized: "25 languages · Higher accuracy, larger download (~\(size) MB).")
        case .qwenSmall:
            return String(localized: "30 languages and 22 Chinese dialects · Broadest coverage, slower (~\(size) MB).")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Theme.Spacing.xs)
    }

    @ViewBuilder
    private func importStatus(_ status: OnboardingModel.ImportStatus) -> some View {
        switch status {
        case .success(let message):
            statusLine(message, systemImage: "checkmark.circle.fill", tint: .green)
        case .failure(let message):
            statusLine(message, systemImage: "exclamationmark.triangle.fill", tint: .orange)
        }
    }

    private func statusLine(_ message: String, systemImage: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.sm) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(message).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.Spacing.xs)
    }

    // Read the bundle directly: the app icon is generic until LaunchServices registers.
    private static let appIcon: NSImage = {
        if let name = Bundle.main.infoDictionary?["CFBundleIconFile"] as? String,
            let url = Bundle.main.url(forResource: name, withExtension: "icns"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return NSApp.applicationIconImage
    }()
}

/// The import step's state and async call, off the view so the body stays declarative.
@MainActor
@Observable
final class OnboardingModel {
    enum ImportStatus {
        case success(String)
        case failure(String)
    }

    var file: URL?
    var passphrase = ""
    var importing = false
    var status: ImportStatus?
    var selection: RaycastImportOptions = .all
    var isRaycastExport = false

    var canImport: Bool {
        isRaycastExport && !passphrase.isEmpty && !selection.isEmpty && !importing
    }
    var didImport: Bool {
        if case .success = status { return true }
        return false
    }

    var fileSubtitle: String {
        guard let name = file?.lastPathComponent else {
            return String(localized: "Choose a .rayconfig file exported from Raycast v2.0 or newer.")
        }
        return isRaycastExport
            ? String(localized: "\(name) — Raycast export")
            : String(localized: "\(name) — not a Raycast export")
    }

    func chooseFile() {
        Task {
            guard let url = await BackupActions.pickRaycastFile() else { return }
            file = url
            isRaycastExport = BackupActions.isRaycastExport(url)
            status = nil
        }
    }

    func run(core: AppCore) {
        guard canImport, let file else { return }
        importing = true
        status = nil
        Task {
            defer { importing = false }
            do {
                let outcome = try await BackupActions.importRaycast(
                    core: core, file: file, passphrase: passphrase, options: selection)
                status = .success(BackupActions.raycastText(outcome))
                passphrase = ""
            } catch {
                status = .failure(error.localizedDescription)
            }
        }
    }
}
