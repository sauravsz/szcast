import AppKit
import SwiftUI

enum BitwardenSignInPresentation {
    case palette
    case settings
}

/// Unified, progressive Bitwarden sign-in view used in both the launcher palette and Settings.
struct BitwardenSignInView: View {
    @Bindable var service: BitwardenService
    let core: AppCore
    let presentation: BitwardenSignInPresentation

    @State private var passwordInput: String = ""
    @State private var apiClientIDInput: String = ""
    @State private var apiClientSecretInput: String = ""
    @State private var twoFactorCodeInput: String = ""
    @State private var rememberTwoFactor: Bool = true
    @State private var showPasswordForm: Bool = false
    @State private var showFullAccountForm: Bool = false
    @State private var canCancelAccountEdit: Bool = false
    @State private var didInitializeViewState: Bool = false

    @State private var passwordFocusTrigger: Int = 0
    @State private var secretFocusTrigger: Int = 0
    @State private var passwordFocused: Bool = false
    @State private var secretFocused: Bool = false

    @State private var connectionTest: Task<Void, Never>?
    @State private var connectionMessage: String?
    @State private var connectionSucceeded: Bool = false

    private enum FocusField: Hashable {
        case serverURL, email, clientID, twoFactorCode
    }

    @FocusState private var focusedField: FocusField?

    private var isPalette: Bool { presentation == .palette }
    private var isTestingConnection: Bool { connectionTest != nil }
    private var isEditingAnyField: Bool { focusedField != nil || passwordFocused || secretFocused }

    private var trimmedEmail: String {
        service.email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasCompleteAccount: Bool {
        guard !trimmedEmail.isEmpty, service.resolvedEndpoints != nil else { return false }
        if service.authMethod == .apiKey {
            return service.hasStoredAPIKey
                || (!apiClientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !apiClientSecretInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        return true
    }

    private var canSubmitStepOne: Bool {
        guard !service.isLoading, !trimmedEmail.isEmpty, service.resolvedEndpoints != nil,
              !passwordInput.isEmpty else { return false }
        if service.authMethod == .apiKey {
            let cid = apiClientIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
            let csec = apiClientSecretInput.trimmingCharacters(in: .whitespacesAndNewlines)
            return (!cid.isEmpty && !csec.isEmpty) || service.hasStoredAPIKey
        }
        return true
    }

    private var canSubmitTwoFactor: Bool {
        !service.isLoading
            && service.selectedTwoFactorProvider.isCodeSupported
            && service.selectedTwoFactorProvider.isValidCode(twoFactorCodeInput)
    }

    var body: some View {
        Group {
            if let challenge = service.pendingTwoFactor {
                twoFactorCard(challenge: challenge)
            } else if service.canAttemptTouchIDUnlock() && !showPasswordForm && !showFullAccountForm {
                touchIDCard
            } else if showFullAccountForm {
                fullSignInCard
            } else {
                returningPasswordCard
            }
        }
        .onAppear {
            initializeIfNeeded()
        }
        .onChange(of: service.pendingTwoFactor) { oldValue, newValue in
            if newValue != nil && oldValue == nil {
                twoFactorCodeInput = ""
                focusTwoFactorCode()
            } else if newValue == nil && oldValue != nil {
                twoFactorCodeInput = ""
                focusInitialInput()
            }
        }
        .onChange(of: service.selectedTwoFactorProvider) { _, _ in
            twoFactorCodeInput = ""
            if service.pendingTwoFactor != nil {
                service.errorMessage = nil
                focusTwoFactorCode()
            }
        }
        .onChange(of: service.serverPreset) { _, _ in resetConnectionTest() }
        .onChange(of: service.customServerURL) { _, _ in resetConnectionTest() }
        .onChange(of: service.email) { _, _ in resetConnectionTest() }
        .onChange(of: isEditingAnyField) { _, editing in
            if isPalette {
                core.palette.noteEditingField(editing)
            }
        }
        .onDisappear {
            resetConnectionTest()
            if isPalette {
                core.palette.noteEditingField(false)
            }
        }
    }

    // MARK: - Touch ID Unlock

    private var touchIDCard: some View {
        cardContainer {
            VStack(spacing: 12) {
                Image(systemName: "touchid")
                    .signInFont(isPalette: isPalette, size: isPalette ? 32 : 28)
                    .foregroundStyle(accentTextColor)
                    .padding(.top, isPalette ? 4 : 2)

                Text(String(localized: "Unlock Bitwarden"))
                    .signInFont(isPalette: isPalette, size: 14, weight: .semibold)
                    .foregroundStyle(primaryTextColor)

                Text("\(trimmedEmail) · \(service.activeServerLabel)")
                    .signInFont(isPalette: isPalette, size: 11.5)
                    .foregroundStyle(secondaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let touchIDError = service.touchIDErrorMessage {
                    Text(touchIDError)
                        .signInFont(isPalette: isPalette, size: 11.5)
                        .foregroundStyle(dangerColor)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 8) {
                    primaryButton(
                        title: String(localized: "Unlock with Touch ID"),
                        systemImage: "touchid",
                        disabled: service.isAuthenticatingTouchID || service.isLoading
                    ) {
                        Task { _ = await service.unlockWithTouchID() }
                    }

                    secondaryButton(title: String(localized: "Use Master Password")) {
                        showPasswordForm = true
                        passwordFocusTrigger += 1
                    }
                }

                if hasCompleteAccount {
                    linkButton(title: String(localized: "Change account")) {
                        canCancelAccountEdit = true
                        showFullAccountForm = true
                        focusFullFormFirstField()
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Step 2: Two-Step Verification

    private func twoFactorCard(challenge: BitwardenTwoFactorChallenge) -> some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: challenge.isNewDeviceVerification ? "envelope.badge.fill" : "lock.shield.fill")
                        .signInFont(isPalette: isPalette, size: 19, weight: .semibold)
                        .foregroundStyle(warningColor)
                        .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(service.selectedTwoFactorProvider.challengeTitle)
                            .signInFont(isPalette: isPalette, size: 14, weight: .semibold)
                            .foregroundStyle(primaryTextColor)
                        Text("\(trimmedEmail) · \(service.activeServerLabel)")
                            .signInFont(isPalette: isPalette, size: 11.5)
                            .foregroundStyle(secondaryTextColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Text(service.selectedTwoFactorProvider.challengeHint)
                    .signInFont(isPalette: isPalette, size: 12)
                    .foregroundStyle(secondaryTextColor)
                    .fixedSize(horizontal: false, vertical: true)

                if challenge.providers.count > 1 {
                    HStack(spacing: 8) {
                        Text(String(localized: "Method"))
                            .signInFont(isPalette: isPalette, size: 11.5, weight: .medium)
                            .foregroundStyle(secondaryTextColor)
                        Picker("", selection: $service.selectedTwoFactorProvider) {
                            ForEach(challenge.providers) { method in
                                Text(method.displayName).tag(method)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 220, alignment: .leading)
                        .accessibilityLabel(String(localized: "Method"))
                    }
                }

                if service.selectedTwoFactorProvider.isCodeSupported {
                    HStack(spacing: 8) {
                        codeInputField
                        secondaryButton(title: String(localized: "Paste")) {
                            pasteTwoFactorCode()
                        }
                    }

                    if !challenge.isNewDeviceVerification {
                        Toggle(String(localized: "Trust this Mac for 30 days"), isOn: $rememberTwoFactor)
                            .toggleStyle(.checkbox)
                            .signInFont(isPalette: isPalette, size: 11.5)
                            .foregroundStyle(secondaryTextColor)
                    }
                }

                if let errorMessage = service.errorMessage {
                    Text(errorMessage)
                        .signInFont(isPalette: isPalette, size: 11.5)
                        .foregroundStyle(dangerColor)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    secondaryButton(title: String(localized: "Back")) {
                        service.cancelTwoFactor()
                        twoFactorCodeInput = ""
                    }
                    .disabled(service.isLoading)

                    Spacer(minLength: 0)

                    if service.selectedTwoFactorProvider.isCodeSupported {
                        primaryButton(
                            title: service.isLoading
                                ? String(localized: "Checking…")
                                : String(localized: "Verify & Sign In"),
                            isLoading: service.isLoading,
                            disabled: !canSubmitTwoFactor
                        ) {
                            submitTwoFactor()
                        }
                    } else {
                        primaryButton(title: String(localized: "Use API Key")) {
                            service.cancelTwoFactor()
                            service.authMethod = .apiKey
                            twoFactorCodeInput = ""
                            showFullAccountForm = true
                            canCancelAccountEdit = false
                            focusedField = .clientID
                        }
                    }
                }
            }
        }
    }

    private var codeInputField: some View {
        let field = TextField(
            service.selectedTwoFactorProvider.codePlaceholder,
            text: $twoFactorCodeInput
        )
        .textFieldStyle(.plain)
        .textContentType(.oneTimeCode)
        .autocorrectionDisabled()
        .signInFont(isPalette: isPalette, size: 15, weight: .semibold, design: .monospaced)
        .focused($focusedField, equals: .twoFactorCode)
        .onSubmit {
            if canSubmitTwoFactor { submitTwoFactor() }
        }
        return styledInputBox(borderColor: warningColor.opacity(0.45)) { field }
    }

    // MARK: - Returning User (Password Only)

    private var returningPasswordCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(trimmedEmail)
                            .signInFont(isPalette: isPalette, size: 12.5, weight: .semibold)
                            .foregroundStyle(primaryTextColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(service.activeServerLabel)
                            .signInFont(isPalette: isPalette, size: 11)
                            .foregroundStyle(secondaryTextColor)
                    }
                    Spacer(minLength: 0)
                    linkButton(title: String(localized: "Change")) {
                        service.errorMessage = nil
                        canCancelAccountEdit = true
                        showFullAccountForm = true
                        focusFullFormFirstField()
                    }
                }

                fieldBlock(label: String(localized: "Master Password")) {
                    styledInputBox(borderColor: strongBorderColor) {
                        RevealableSecureField(
                            title: String(localized: "Master Password"),
                            text: $passwordInput,
                            prompt: Text(String(localized: "Enter master password")),
                            focusTrigger: passwordFocusTrigger,
                            onFocusChange: { passwordFocused = $0 }
                        )
                        .onSubmit { submitSignIn() }
                    }
                }

                if let errorMessage = service.errorMessage {
                    Text(errorMessage)
                        .signInFont(isPalette: isPalette, size: 11.5)
                        .foregroundStyle(dangerColor)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    primaryButton(
                        title: service.isLoading
                            ? String(localized: "Signing In…")
                            : (service.hasCachedOfflineVault
                                ? String(localized: "Unlock")
                                : String(localized: "Sign In")),
                        isLoading: service.isLoading,
                        disabled: !canSubmitStepOne
                    ) {
                        submitSignIn()
                    }

                    if service.hasCachedOfflineVault {
                        secondaryButton(title: String(localized: "Unlock Offline")) {
                            Task { _ = await service.unlockFromOfflineCache(masterPassword: passwordInput) }
                        }
                        .disabled(service.isLoading || passwordInput.isEmpty)
                    }

                    Spacer(minLength: 0)

                    if service.canAttemptTouchIDUnlock() {
                        Button {
                            showPasswordForm = false
                            Task { _ = await service.unlockWithTouchID() }
                        } label: {
                            Image(systemName: "touchid")
                        }
                        .buttonStyle(BitwardenSignInSubtleStyle(isPalette: isPalette))
                        .accessibilityLabel(String(localized: "Unlock with Touch ID"))
                        .adaptiveHelp(String(localized: "Unlock with Touch ID"))
                    }

                    if isPalette {
                        linkButton(title: String(localized: "Settings")) {
                            core.settingsCoordinator.showSettings(tab: .bitwarden)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Step 1: Full Account Setup

    private var fullSignInCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                fieldBlock(label: String(localized: "Server")) {
                    Picker("", selection: $service.serverPreset) {
                        ForEach(BitwardenServerPreset.allCases) { preset in
                            Text(preset.shortDisplayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(String(localized: "Server"))
                    .onChange(of: service.serverPreset) { _, preset in
                        service.errorMessage = nil
                        if preset == .custom && service.customServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            focusedField = .serverURL
                        }
                    }
                }

                if service.serverPreset == .custom {
                    customServerSection
                }

                fieldBlock(label: String(localized: "Email")) {
                    styledInputBox {
                        TextField("you@example.com", text: $service.email)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            .signInFont(isPalette: isPalette, size: 12.5)
                            .focused($focusedField, equals: .email)
                            .onSubmit {
                                if service.authMethod == .apiKey {
                                    focusedField = .clientID
                                } else {
                                    passwordFocusTrigger += 1
                                }
                            }
                    }
                }

                if service.authMethod == .apiKey {
                    apiKeyFieldsSection
                }

                fieldBlock(label: String(localized: "Master Password")) {
                    styledInputBox(borderColor: strongBorderColor) {
                        RevealableSecureField(
                            title: String(localized: "Master Password"),
                            text: $passwordInput,
                            prompt: Text(String(localized: "Enter master password")),
                            focusTrigger: passwordFocusTrigger,
                            onFocusChange: { passwordFocused = $0 }
                        )
                        .onSubmit { submitSignIn() }
                    }
                }

                if let errorMessage = service.errorMessage {
                    Text(errorMessage)
                        .signInFont(isPalette: isPalette, size: 11.5)
                        .foregroundStyle(dangerColor)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    primaryButton(
                        title: service.isLoading
                            ? String(localized: "Signing In…")
                            : (service.hasCachedOfflineVault
                                ? String(localized: "Unlock")
                                : String(localized: "Sign In")),
                        isLoading: service.isLoading,
                        disabled: !canSubmitStepOne
                    ) {
                        submitSignIn()
                    }

                    if service.hasCachedOfflineVault {
                        secondaryButton(title: String(localized: "Unlock Offline")) {
                            Task { _ = await service.unlockFromOfflineCache(masterPassword: passwordInput) }
                        }
                        .disabled(service.isLoading || passwordInput.isEmpty)
                    }

                    Spacer(minLength: 0)

                    if canCancelAccountEdit && hasCompleteAccount {
                        linkButton(title: String(localized: "Cancel")) {
                            service.errorMessage = nil
                            showFullAccountForm = false
                            canCancelAccountEdit = false
                            focusInitialInput()
                        }
                    }
                    if isPalette {
                        linkButton(title: String(localized: "Settings")) {
                            core.settingsCoordinator.showSettings(tab: .bitwarden)
                        }
                    }
                }

                HStack {
                    linkButton(
                        title: service.authMethod == .apiKey
                            ? String(localized: "Use email and password instead")
                            : String(localized: "Use API key instead")
                    ) {
                        service.errorMessage = nil
                        if service.authMethod == .apiKey {
                            service.authMethod = .password
                            passwordFocusTrigger += 1
                        } else {
                            service.authMethod = .apiKey
                            focusedField = .clientID
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var customServerSection: some View {
        let rawURL = service.customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = service.resolvedEndpoints
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(String(localized: "Server Address"))
                    .signInFont(isPalette: isPalette, size: 11, weight: .medium)
                    .foregroundStyle(secondaryTextColor)
                Spacer(minLength: 0)
                if parsed != nil && !trimmedEmail.isEmpty {
                    if isTestingConnection {
                        ProgressView().controlSize(.mini)
                    } else {
                        linkButton(title: String(localized: "Test")) {
                            testCustomServer()
                        }
                    }
                }
            }

            styledInputBox {
                TextField("vault.example.com", text: $service.customServerURL)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .signInFont(isPalette: isPalette, size: 12.5)
                    .focused($focusedField, equals: .serverURL)
                    .onSubmit { focusedField = .email }
            }

            if let connectionMessage {
                Text(connectionMessage)
                    .signInFont(isPalette: isPalette, size: 11)
                    .foregroundStyle(connectionSucceeded ? successColor : dangerColor)
                    .fixedSize(horizontal: false, vertical: true)
            } else if rawURL.isEmpty {
                Text(
                    String(
                        localized: "Paste your Vaultwarden or Bitwarden web link. Extra parts like /login or #/vault are ignored."
                    )
                )
                    .signInFont(isPalette: isPalette, size: 11)
                    .foregroundStyle(secondaryTextColor)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let parsed {
                Text(String(localized: "Will connect to \(parsed.hostLabel)"))
                    .signInFont(isPalette: isPalette, size: 11)
                    .foregroundStyle(accentTextColor)
            } else {
                Text(String(localized: "Enter a valid web address, like vault.example.com."))
                    .signInFont(isPalette: isPalette, size: 11)
                    .foregroundStyle(dangerColor)
            }
        }
    }

    private var apiKeyFieldsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Find your API key in the Bitwarden web vault under Account Settings, Security, Keys."))
                .signInFont(isPalette: isPalette, size: 11)
                .foregroundStyle(secondaryTextColor)
                .fixedSize(horizontal: false, vertical: true)

            fieldBlock(label: String(localized: "API Client ID")) {
                styledInputBox {
                    TextField("user.xxxxxxxx-...", text: $apiClientIDInput)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .signInFont(isPalette: isPalette, size: 12, design: .monospaced)
                        .focused($focusedField, equals: .clientID)
                        .onSubmit { secretFocusTrigger += 1 }
                }
            }

            fieldBlock(label: String(localized: "API Client Secret")) {
                styledInputBox {
                    RevealableSecureField(
                        title: String(localized: "API Client Secret"),
                        text: $apiClientSecretInput,
                        prompt: Text("client_secret"),
                        focusTrigger: secretFocusTrigger,
                        onFocusChange: { secretFocused = $0 }
                    )
                    .onSubmit { passwordFocusTrigger += 1 }
                }
            }
        }
    }

    // MARK: - Actions

    private func initializeIfNeeded() {
        service.refreshCredentialPresence()
        if apiClientIDInput.isEmpty && apiClientSecretInput.isEmpty {
            let creds = service.loadSavedAPIKeyCredentials()
            apiClientIDInput = creds.clientID
            apiClientSecretInput = creds.clientSecret
        }
        guard !didInitializeViewState else {
            if service.pendingTwoFactor != nil { focusTwoFactorCode() }
            return
        }
        didInitializeViewState = true
        showFullAccountForm = !hasCompleteAccount
        focusInitialInput()
    }

    private func focusInitialInput() {
        if service.pendingTwoFactor != nil {
            focusTwoFactorCode()
        } else if service.canAttemptTouchIDUnlock() && !showPasswordForm && !showFullAccountForm {
            focusedField = nil
        } else if showFullAccountForm {
            focusFullFormFirstField()
        } else {
            focusedField = nil
            passwordFocusTrigger += 1
        }
    }

    private func focusFullFormFirstField() {
        if service.serverPreset == .custom && service.resolvedEndpoints == nil {
            focusedField = .serverURL
        } else if trimmedEmail.isEmpty {
            focusedField = .email
        } else if service.authMethod == .apiKey
            && (apiClientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || apiClientSecretInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        {
            focusedField = .clientID
        } else {
            focusedField = nil
            passwordFocusTrigger += 1
        }
    }

    private func focusTwoFactorCode() {
        guard service.selectedTwoFactorProvider.isCodeSupported else {
            focusedField = nil
            return
        }
        focusedField = .twoFactorCode
    }

    private func pasteTwoFactorCode() {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return }
        twoFactorCodeInput = service.selectedTwoFactorProvider.sanitizeCode(raw)
        service.errorMessage = nil
        focusedField = .twoFactorCode
    }

    private func submitSignIn() {
        guard canSubmitStepOne else { return }
        Task {
            let ok = await service.unlock(
                masterPassword: passwordInput,
                apiClientID: service.authMethod == .apiKey ? apiClientIDInput : nil,
                apiClientSecret: service.authMethod == .apiKey ? apiClientSecretInput : nil,
                rememberTwoFactor: rememberTwoFactor)
            if ok {
                passwordInput = ""
                twoFactorCodeInput = ""
            }
        }
    }

    private func submitTwoFactor() {
        guard canSubmitTwoFactor else { return }
        let cleaned = service.selectedTwoFactorProvider.sanitizeCode(twoFactorCodeInput)
        Task {
            let ok = await service.unlock(
                masterPassword: passwordInput,
                twoFactorCode: cleaned,
                twoFactorProvider: service.selectedTwoFactorProvider,
                rememberTwoFactor: rememberTwoFactor)
            if ok {
                passwordInput = ""
                twoFactorCodeInput = ""
            }
        }
    }

    private func resetConnectionTest() {
        connectionTest?.cancel()
        connectionTest = nil
        connectionMessage = nil
    }

    private func testCustomServer() {
        resetConnectionTest()
        let host = service.activeServerLabel
        connectionTest = Task { @MainActor in
            let result = await service.testConnection()
            guard !Task.isCancelled else { return }
            connectionTest = nil
            switch result {
            case .success:
                connectionSucceeded = true
                connectionMessage = String(localized: "Connected to \(host).")
            case .failure(let error):
                connectionSucceeded = false
                connectionMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Styling Helpers

    @ViewBuilder
    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if isPalette {
            content()
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(BitwardenPalette.surfaceElevated)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1)
                )
        } else {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fieldBlock<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .signInFont(isPalette: isPalette, size: 11, weight: .medium)
                .foregroundStyle(secondaryTextColor)
            content()
        }
    }

    private func styledInputBox<Content: View>(
        borderColor: Color? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(inputFillColor))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(borderColor ?? subtleBorderColor, lineWidth: 1)
            )
    }

    @ViewBuilder
    private func primaryButton(
        title: String,
        systemImage: String? = nil,
        isLoading: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let label = HStack(spacing: 6) {
            if isLoading {
                ProgressView().controlSize(.small)
            } else if let systemImage {
                Image(systemName: systemImage)
            }
            Text(title)
        }
        if isPalette {
            Button(action: action) { label }
                .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                .disabled(disabled)
        } else {
            Button(action: action) { label }
                .buttonStyle(DashboardActionButtonStyle(kind: .primary, compact: true))
                .disabled(disabled)
        }
    }

    @ViewBuilder
    private func secondaryButton(
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        if isPalette {
            Button(title, action: action)
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
        } else {
            Button(title, action: action)
                .buttonStyle(DashboardActionButtonStyle(kind: .secondary, compact: true))
        }
    }

    @ViewBuilder
    private func linkButton(
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .signInFont(isPalette: isPalette, size: 11.5, weight: .medium)
            .foregroundStyle(accentTextColor)
    }

    private var primaryTextColor: Color {
        isPalette ? BitwardenPalette.textPrimary : DashboardPalette.ink
    }

    private var secondaryTextColor: Color {
        isPalette ? BitwardenPalette.textSecondary : DashboardPalette.muted
    }

    private var accentTextColor: Color {
        isPalette ? BitwardenPalette.accentMutedText : Theme.Colors.settingsAccent
    }

    private var successColor: Color {
        isPalette ? BitwardenPalette.success : Color.green
    }

    private var dangerColor: Color {
        isPalette ? BitwardenPalette.danger : Color.red
    }

    private var warningColor: Color {
        isPalette ? BitwardenPalette.warning : Color.orange
    }

    private var inputFillColor: Color {
        isPalette ? BitwardenPalette.surfaceInput : DashboardPalette.hairlineSoft.opacity(0.45)
    }

    private var subtleBorderColor: Color {
        isPalette ? BitwardenPalette.borderSubtle : DashboardPalette.hairlineSoft
    }

    private var strongBorderColor: Color {
        isPalette ? BitwardenPalette.borderStrong : DashboardPalette.hairlineSoft
    }
}

private struct BitwardenSignInFont: ViewModifier {
    @Environment(\.metrics) private var metrics
    let isPalette: Bool
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        if isPalette {
            let scaled = metrics.scaled(size)
            if design == .default, let family = metrics.typography.fontFamily, !family.isEmpty {
                content.font(.custom(family, size: scaled).weight(weight))
            } else {
                content.font(.system(size: scaled, weight: weight, design: design))
            }
        } else if design == .monospaced {
            content.font(.system(size: size, weight: weight, design: .monospaced))
        } else {
            content.dashboardFont(size: size, weight: weight)
        }
    }
}

private extension View {
    func signInFont(
        isPalette: Bool, size: CGFloat, weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> some View {
        modifier(BitwardenSignInFont(isPalette: isPalette, size: size, weight: weight, design: design))
    }
}

private struct BitwardenSignInSubtleStyle: ButtonStyle {
    let isPalette: Bool

    func makeBody(configuration: Configuration) -> some View {
        SubtleBody(configuration: configuration, isPalette: isPalette)
    }

    private struct SubtleBody: View {
        let configuration: Configuration
        let isPalette: Bool

        var body: some View {
            if isPalette {
                configuration.label
                    .signInFont(isPalette: true, size: 11.5, weight: .semibold)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .foregroundStyle(BitwardenPalette.textSecondary)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(configuration.isPressed ? 0.08 : 0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1)
                    )
            } else {
                configuration.label
                    .signInFont(isPalette: false, size: 12, weight: .medium)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundStyle(DashboardPalette.muted)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(DashboardPalette.hairlineSoft.opacity(configuration.isPressed ? 0.9 : 0.5))
                    )
            }
        }
    }
}
