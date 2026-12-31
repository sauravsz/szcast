import SwiftUI

// MARK: - Resumed Quick View & Helpers

extension BitwardenService {
    func copyNotes(for item: BitwardenItem) {
        if item.reprompt {
            copySensitiveIdentityValue(item.notes, label: String(localized: "Notes"), item: item)
        } else {
            copyPlainValue(item.notes, label: String(localized: "Notes"))
        }
    }
}

struct BitwardenResumedCard: View {
    @Environment(\.metrics) private var metrics
    let item: BitwardenItem
    @Bindable var service: BitwardenService
    let onShowAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.scaled(14)) {
            HStack(spacing: metrics.scaled(10)) {
                Image(systemName: item.type.symbolName)
                    .font(bitwardenFont(metrics, size: 18, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
                VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                    Text(item.name)
                        .font(bitwardenFont(metrics, size: 15, weight: .semibold))
                    Text(item.subtitle)
                        .font(bitwardenFont(metrics, size: 12))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
                Spacer(minLength: 0)
                Button(String(localized: "All Items"), action: onShowAll)
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            }

            HStack(spacing: metrics.spacing.sm) {
                if !item.username.isEmpty || !(item.identity?.email.isEmpty ?? true) {
                    Button(String(localized: "Copy Username (⌘B)")) {
                        service.copyUsername(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if !item.password.isEmpty {
                    Button(String(localized: "Copy Password (⌘C)")) {
                        service.copyPassword(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.totpConfig != nil {
                    Button(String(localized: "Copy 2FA (⌘T)")) {
                        service.copyTotpCode(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.type == .card, let number = item.card?.number, !number.isEmpty {
                    Button(String(localized: "Copy Card Number")) {
                        service.copyCardNumber(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if item.type == .card, let code = item.card?.code, !code.isEmpty {
                    Button(String(localized: "Copy CVV")) {
                        service.copyCardCode(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                if item.type == .secureNote, !item.notes.isEmpty {
                    Button(String(localized: "Copy Notes")) {
                        service.copyNotes(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                }
                if item.type == .sshKey, let sshKey = item.sshKey {
                    if !sshKey.publicKey.isEmpty {
                        Button(String(localized: "Copy Public Key")) {
                            service.copySSHPublicKey(for: item)
                        }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                    }
                    if !sshKey.keyFingerprint.isEmpty {
                        Button(String(localized: "Copy Fingerprint")) {
                            service.copySSHFingerprint(for: item)
                        }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                    }
                    if !sshKey.privateKey.isEmpty {
                        Button(String(localized: "Copy Private Key")) {
                            service.copySSHPrivateKey(for: item)
                        }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                    }
                }
                if !item.uris.isEmpty {
                    Button(String(localized: "Open URL (⌘U)")) {
                        service.openPrimaryURL(for: item)
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                }
            }
        }
        .padding(metrics.scaled(18))
        .frame(maxWidth: metrics.scaled(520))
        .background(RoundedRectangle(cornerRadius: metrics.radius.card).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: metrics.radius.card).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        .padding(metrics.spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct BitwardenNewFolderView: View {
    @Environment(\.metrics) private var metrics
    @Bindable var service: BitwardenService
    @Environment(PaletteState.self) private var palette
    @State private var folderName: String = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let inputRadius = metrics.scaled(7)
        VStack(alignment: .leading, spacing: metrics.spacing.md) {
            Text(service.renamingFolder == nil ? String(localized: "New Bitwarden Folder") : String(localized: "Rename Folder"))
                .font(bitwardenFont(metrics, size: 15, weight: .semibold))
            TextField(String(localized: "Folder name"), text: $folderName)
                .textFieldStyle(.plain)
                .padding(metrics.spacing.sm)
                .background(RoundedRectangle(cornerRadius: inputRadius).fill(BitwardenPalette.surfaceInput))
                .overlay(RoundedRectangle(cornerRadius: inputRadius).strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))
                .focused($nameFocused)
                .onSubmit { save() }

            HStack {
                Button(String(localized: "Cancel")) { service.cancelForm() }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                Spacer(minLength: 0)
                Button(service.renamingFolder == nil ? String(localized: "Create Folder") : String(localized: "Rename")) {
                    save()
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !service.canWrite)
            }
        }
        .padding(metrics.scaled(18))
        .frame(maxWidth: metrics.scaled(400))
        .background(RoundedRectangle(cornerRadius: metrics.radius.card).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: metrics.radius.card).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        .padding(metrics.spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            folderName = service.renamingFolder?.name ?? ""
            nameFocused = true
        }
        .onChange(of: nameFocused) { _, focused in
            palette.noteEditingField(focused)
        }
        .onDisappear {
            palette.noteEditingField(false)
        }
    }

    private func save() {
        Task { _ = await service.createFolder(name: folderName) }
    }
}

struct BitwardenRepromptOverlay: View {
    @Environment(\.metrics) private var metrics
    @Bindable var service: BitwardenService
    @Environment(PaletteState.self) private var palette
    @State private var passwordInput: String = ""
    @State private var failedAttempt: Bool = false
    @State private var passwordFocusTrigger: Int = 0

    var body: some View {
        let inputRadius = metrics.scaled(7)
        ZStack {
            Color.black.opacity(0.60).ignoresSafeArea()
            VStack(alignment: .leading, spacing: metrics.spacing.md) {
                HStack(spacing: metrics.spacing.sm) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(BitwardenPalette.accentMutedText)
                    Text(String(localized: "Master Password Reprompt"))
                        .font(bitwardenFont(metrics, size: 14, weight: .semibold))
                }
                if let pending = service.pendingReprompt {
                    Text(String(localized: "Re-enter your master password to access \"\(pending.itemName)\"."))
                        .font(bitwardenFont(metrics, size: 12))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
                RevealableSecureField(
                    title: String(localized: "Master Password"),
                    text: $passwordInput,
                    prompt: Text(String(localized: "Master Password")),
                    focusTrigger: passwordFocusTrigger,
                    onFocusChange: { palette.noteEditingField($0) })
                .onSubmit { verify() }
                .padding(metrics.spacing.sm)
                .background(RoundedRectangle(cornerRadius: inputRadius).fill(BitwardenPalette.surfaceInput))
                .overlay(RoundedRectangle(cornerRadius: inputRadius).strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))

                if failedAttempt {
                    Text(String(localized: "Incorrect master password."))
                        .font(bitwardenFont(metrics, size: 11.5))
                        .foregroundStyle(BitwardenPalette.danger)
                }

                HStack {
                    Button(String(localized: "Cancel")) { service.cancelReprompt() }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                    Spacer(minLength: 0)
                    Button(String(localized: "Verify")) { verify() }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
                        .disabled(passwordInput.isEmpty)
                }
            }
            .padding(metrics.scaled(18))
            .frame(maxWidth: metrics.scaled(380))
            .background(RoundedRectangle(cornerRadius: metrics.radius.card).fill(BitwardenPalette.surfaceElevated))
            .overlay(
                RoundedRectangle(cornerRadius: metrics.radius.card)
                    .strokeBorder(BitwardenPalette.borderStrong, lineWidth: 1))
        }
        .onAppear { passwordFocusTrigger += 1 }
        .onDisappear { palette.noteEditingField(false) }
    }

    private func verify() {
        let ok = service.submitReprompt(vaultPassword: passwordInput)
        if ok {
            passwordInput = ""
            failedAttempt = false
        } else {
            failedAttempt = true
        }
    }
}
