import Foundation
import SwiftUI

/// Inline native .kdbx database creation form styled with VaultPalette tokens.
struct VaultCreateFormView: View {
    let service: KeeSZService
    let showCancelButton: Bool
    let onCancel: (() -> Void)?

    @State private var vaultName: String = "Passwords"
    @State private var targetPath: String = ""
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var revealPassword: Bool = false
    @State private var cipher: KdbxVault.Cipher = .aes256
    @State private var kdfPreset: KeeSZService.KdfPreset = .argon2idStandard
    @State private var keyfileURL: URL?
    @State private var storeInKeychain: Bool = true
    @State private var localError: String?

    private var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
    }

    private var strengthLabel: KdbxPasswordGenerator.Strength {
        KdbxPasswordGenerator.strength(for: password)
    }

    private var canCreate: Bool {
        let hasCreds = !password.isEmpty || keyfileURL != nil
        let matches = password.isEmpty || password == confirmPassword
        return hasCreds && matches && !service.isSaving
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            fieldGroup(label: String(localized: "Vault Name")) {
                TextField("Passwords", text: $vaultName)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(VaultPalette.strongWhite)
                    .vaultInputField()
            }

            fieldGroup(label: String(localized: "Save Location (.kdbx)")) {
                HStack(spacing: 8) {
                    TextField(defaultTargetPath, text: $targetPath)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(VaultPalette.strongWhite)
                        .vaultInputField()

                    Button(String(localized: "Choose…")) {
                        let base = vaultName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let suggested = base.isEmpty ? "Passwords.kdbx" : "\(base).kdbx"
                        if let url = KeeSZPanels.saveNewDatabase(defaultName: suggested) {
                            targetPath = url.path
                        }
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                }
            }

            fieldGroup(label: String(localized: "Master Password")) {
                HStack(spacing: 8) {
                    Group {
                        if revealPassword {
                            TextField("Master password...", text: $password)
                        } else {
                            SecureField("Master password...", text: $password)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(VaultPalette.strongWhite)

                    if !password.isEmpty {
                        Text(strengthLabel.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VaultPalette.strengthColor(strengthLabel))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(VaultPalette.strengthColor(strengthLabel).opacity(0.15))
                            .clipShape(Capsule())
                    }

                    Button {
                        revealPassword.toggle()
                    } label: {
                        Image(systemName: revealPassword ? "eye.slash" : "eye")
                            .font(.caption)
                            .foregroundStyle(VaultPalette.silver)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Reveal Password"))

                    Button {
                        let generated = KdbxPasswordGenerator.generate(
                            config: .init(mode: .random, length: 22))
                        password = generated
                        confirmPassword = generated
                        revealPassword = true
                    } label: {
                        Image(systemName: "die.face.5")
                            .font(.caption)
                            .foregroundStyle(VaultPalette.amber)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Generate Strong Password"))
                }
                .vaultInputField()

                if !password.isEmpty {
                    Group {
                        if revealPassword {
                            TextField("Confirm password...", text: $confirmPassword)
                        } else {
                            SecureField("Confirm password...", text: $confirmPassword)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(VaultPalette.strongWhite)
                    .vaultInputField()
                }
            }

            HStack(spacing: 10) {
                fieldGroup(label: String(localized: "Cipher")) {
                    Picker("", selection: $cipher) {
                        ForEach(KdbxVault.Cipher.allCases, id: \.self) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(VaultPalette.graphiteWell)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(VaultPalette.strongHairline, lineWidth: 1)
                    )
                }

                fieldGroup(label: String(localized: "Key Derivation")) {
                    Picker("", selection: $kdfPreset) {
                        ForEach(KeeSZService.KdfPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(VaultPalette.graphiteWell)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(VaultPalette.strongHairline, lineWidth: 1)
                    )
                }
            }

            fieldGroup(label: String(localized: "Keyfile (Optional Second Factor)")) {
                HStack(spacing: 8) {
                    Text(keyfileURL?.lastPathComponent ?? String(localized: "None"))
                        .font(.caption)
                        .foregroundStyle(
                            keyfileURL == nil ? VaultPalette.silver.opacity(0.6) : VaultPalette.amber)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(String(localized: "Attach…")) {
                        if let picked = KeeSZPanels.chooseKeyfile() {
                            keyfileURL = picked
                        }
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))

                    Button(String(localized: "Generate…")) {
                        let base = vaultName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let def = base.isEmpty ? "KeeSZ.keyx" : "\(base).keyx"
                        if let dest = KeeSZPanels.saveNewKeyfile(defaultName: def) {
                            do {
                                try service.generateKeyfile(at: dest, attachToCurrentConfig: false)
                                keyfileURL = dest
                                localError = nil
                            } catch {
                                localError = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: .secondary))

                    if keyfileURL != nil {
                        Button(String(localized: "Clear")) {
                            keyfileURL = nil
                        }
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VaultPalette.graphiteWell)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(VaultPalette.strongHairline, lineWidth: 1)
                )
            }

            if let errorMsg = localError ?? passwordMismatchError {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Toggle(String(localized: "Save in Keychain (Touch ID)"), isOn: $storeInKeychain)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .foregroundStyle(VaultPalette.silver)

                Spacer()

                if showCancelButton, let onCancel {
                    Button(String(localized: "Cancel"), action: onCancel)
                        .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                }

                Button {
                    submitCreateVault()
                } label: {
                    if service.isSaving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(String(localized: "Create Vault"))
                    }
                }
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
                .disabled(!canCreate)
            }
        }
    }

    private var defaultTargetPath: String {
        let base = vaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = base.isEmpty ? "Passwords" : base
        return defaultDirectory.appendingPathComponent("\(name).kdbx").path
    }

    private var passwordMismatchError: String? {
        guard !password.isEmpty, !confirmPassword.isEmpty, password != confirmPassword else {
            return nil
        }
        return String(localized: "Passwords do not match.")
    }

    private func submitCreateVault() {
        localError = nil
        let rawPath = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPath = rawPath.isEmpty ? defaultTargetPath : rawPath
        let destURL = URL(
            fileURLWithPath: resolvedPath.hasSuffix(".kdbx") ? resolvedPath : "\(resolvedPath).kdbx")
        Task { @MainActor in
            let ok = await service.createVault(
                at: destURL,
                name: vaultName,
                password: password,
                cipher: cipher,
                kdfPreset: kdfPreset,
                keyfileURL: keyfileURL,
                storeInKeychain: storeInKeychain)
            if !ok {
                localError = service.errorMessage
            }
        }
    }

    @ViewBuilder
    private func fieldGroup<Content: View>(
        label: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(VaultPalette.silver.opacity(0.75))
            content()
        }
    }
}
