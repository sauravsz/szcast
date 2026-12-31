import AppKit
import SwiftUI

// MARK: - Inspector View

struct BitwardenInspectorView: View {
    @Environment(\.metrics) private var metrics
    let item: BitwardenItem
    @Bindable var service: BitwardenService
    @State private var autoTypePressReturn = false

    var body: some View {
        let revealed = service.isRevealed(item)
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.scaled(14)) {
                inspectorHeader(revealed: revealed)

                if item.reprompt && !revealed {
                    repromptBanner
                }

                if item.hasPasskey {
                    passkeysSection
                }

                switch item.type {
                case .login:
                    loginFields(revealed: revealed)
                case .secureNote:
                    EmptyView()
                case .card:
                    cardFields(revealed: revealed)
                case .identity:
                    identityFields(revealed: revealed)
                case .sshKey:
                    sshKeyFields(revealed: revealed)
                }

                if let config = item.totpConfig {
                    BitwardenTotpCard(
                        config: config,
                        onCopy: { service.copyTotpCode(for: item) })
                }

                if !item.attachments.isEmpty {
                    attachmentsSection
                }

                if !item.fields.isEmpty {
                    customFieldsSection(revealed: revealed)
                }

                if !item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    notesSection(revealed: revealed)
                }

                inspectorFooterActions
            }
            .padding(metrics.spacing.lg)
        }
        .onChange(of: item.id) { _, _ in
            autoTypePressReturn = false
        }
    }

    private func inspectorHeader(revealed: Bool) -> some View {
        HStack(alignment: .top, spacing: metrics.scaled(10)) {
            ZStack {
                let iconBox = metrics.scaled(36)
                RoundedRectangle(cornerRadius: metrics.scaled(10), style: .continuous)
                    .fill(BitwardenPalette.accentSoft)
                    .frame(width: iconBox, height: iconBox)
                Image(systemName: item.type.symbolName)
                    .font(bitwardenFont(metrics, size: 16, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.accentMutedText)
            }
            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                HStack(spacing: metrics.scaled(6)) {
                    Text(item.name)
                        .font(bitwardenFont(metrics, size: 15, weight: .semibold))
                    if item.organizationId != nil {
                        Text(String(localized: "Org"))
                            .font(bitwardenFont(metrics, size: 9.5, weight: .semibold))
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                            .padding(.horizontal, metrics.scaled(6))
                            .padding(.vertical, metrics.spacing.xxs)
                            .background(Capsule().fill(BitwardenPalette.accentSoft))
                    }
                }
                Text(item.folderName ?? item.type.displayName)
                    .font(bitwardenFont(metrics, size: 11))
                    .foregroundStyle(BitwardenPalette.textSecondary)
            }
            Spacer(minLength: 0)

            Button {
                service.toggleRevealSecrets(for: item)
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            .accessibilityLabel(revealed ? String(localized: "Hide secrets") : String(localized: "Reveal secrets"))
            .tooltip(String(localized: "Reveal or Hide Secrets (⌘⇧R)"), edge: .bottom)

            Button {
                Task { _ = await service.toggleFavorite(for: item) }
            } label: {
                Image(systemName: item.favorite ? "star.fill" : "star")
                    .foregroundStyle(item.favorite ? BitwardenPalette.warning : BitwardenPalette.textSecondary)
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            .disabled(!service.canWrite || item.isInTrash)
            .accessibilityLabel(String(localized: "Toggle Favorite"))
            .accessibilityValue(item.favorite ? String(localized: "Favorite") : "")
            .tooltip(String(localized: "Toggle Favorite"), alignment: .trailing, edge: .bottom)
        }
    }

    private var repromptBanner: some View {
        HStack(spacing: metrics.spacing.sm) {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(BitwardenPalette.accentMutedText)
            Text(String(localized: "Master password reprompt enabled for this item."))
                .font(bitwardenFont(metrics, size: 11))
                .foregroundStyle(BitwardenPalette.textSecondary)
            Spacer(minLength: 0)
            Button(String(localized: "Verify")) {
                service.toggleRevealSecrets(for: item)
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
        }
        .padding(metrics.scaled(10))
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(BitwardenPalette.accentSoft)
        )
    }

    @ViewBuilder
    private func loginFields(revealed: Bool) -> some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            if !item.isInTrash, !item.password.isEmpty {
                HStack(spacing: metrics.spacing.sm) {
                    Button {
                        service.requestAutofill(for: item)
                    } label: {
                        Label("Autofill Login", systemImage: "rectangle.and.pencil.and.ellipsis")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        service.requestAutoType(for: item, pressReturn: autoTypePressReturn)
                    } label: {
                        Label(String(localized: "Auto-Type"), systemImage: "keyboard")
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                }
                Toggle(String(localized: "Press Return after Auto-Type"), isOn: $autoTypePressReturn)
                    .toggleStyle(.checkbox)
                    .font(bitwardenFont(metrics, size: 10.5))
                    .foregroundStyle(BitwardenPalette.textSecondary)
            }
            if !item.username.isEmpty {
                fieldCard(
                    label: String(localized: "Username"),
                    value: item.username,
                    shortcutHint: "⌘B",
                    onCopy: { service.copyUsername(for: item) })
            }
            if !item.password.isEmpty {
                fieldCard(
                    label: String(localized: "Password"),
                    value: revealed ? item.password : "••••••••••••",
                    isMonospaced: true,
                    isSensitive: true,
                    isMasked: !revealed,
                    shortcutHint: "⌘C",
                    onCopy: { service.copyPassword(for: item) })
            }
            ForEach(Array(item.uris.enumerated()), id: \.offset) { idx, uriItem in
                HStack {
                    VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                        Text(idx == 0 ? String(localized: "Website") : String(localized: "URI \(idx + 1)"))
                            .font(bitwardenFont(metrics, size: 10, weight: .medium))
                            .foregroundStyle(BitwardenPalette.textMuted)
                        Text(uriItem.uri)
                            .font(bitwardenFont(metrics, size: 12))
                            .foregroundStyle(BitwardenPalette.accentMutedText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: metrics.spacing.sm)
                    Button(String(localized: "Open")) {
                        let raw = uriItem.uri.trimmingCharacters(in: .whitespacesAndNewlines)
                        let normalized = raw.contains("://") ? raw : "https://\(raw)"
                        if let url = URL(string: normalized),
                           let scheme = url.scheme?.lowercased(),
                           scheme == "http" || scheme == "https"
                        {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                    Button(String(localized: "Copy")) {
                        service.copyPlainValue(uriItem.uri, label: String(localized: "URL"))
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                }
                .padding(metrics.scaled(10))
                .background(RoundedRectangle(cornerRadius: metrics.radius.row).fill(BitwardenPalette.surfaceElevated))
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.radius.row)
                        .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
            }
        }
    }

    @ViewBuilder
    private func cardFields(revealed: Bool) -> some View {
        if let card = item.card {
            VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                if !card.cardholderName.isEmpty {
                    fieldCard(label: String(localized: "Cardholder"), value: card.cardholderName) {
                        service.copyPlainValue(card.cardholderName, label: String(localized: "Cardholder"))
                    }
                }
                if !card.number.isEmpty {
                    let masked = card.number.count > 4
                        ? "•••• •••• •••• \(card.number.suffix(4))"
                        : "••••"
                    fieldCard(
                        label: card.brand.isEmpty ? String(localized: "Card Number") : "\(card.brand) Number",
                        value: revealed ? card.number : masked,
                        isMonospaced: true,
                        isSensitive: true,
                        isMasked: !revealed) {
                        service.copyCardNumber(for: item)
                    }
                }
                if !card.expMonth.isEmpty || !card.expYear.isEmpty {
                    let exp = "\(card.expMonth)/\(card.expYear)"
                    fieldCard(label: String(localized: "Expiration"), value: exp) {
                        service.copyPlainValue(exp, label: String(localized: "Expiration"))
                    }
                }
                if !card.code.isEmpty {
                    fieldCard(
                        label: String(localized: "Security Code (CVV)"),
                        value: revealed ? card.code : "•••",
                        isMonospaced: true,
                        isSensitive: true,
                        isMasked: !revealed) {
                        service.copyCardCode(for: item)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func identityFields(revealed: Bool) -> some View {
        if let identity = item.identity {
            let publicPairs: [(String, String)] = [
                (String(localized: "Full Name"), identity.fullName),
                (String(localized: "Username"), identity.username),
                (String(localized: "Company"), identity.company),
                (String(localized: "Email"), identity.email),
                (String(localized: "Phone"), identity.phone),
                (String(localized: "Address"), [
                    identity.address1, identity.address2, identity.city,
                    identity.state, identity.postalCode, identity.country
                ].filter { !$0.isEmpty }.joined(separator: ", "))
            ].filter { !$0.1.isEmpty }
            let sensitivePairs: [(String, String)] = [
                (String(localized: "SSN"), identity.ssn),
                (String(localized: "Passport Number"), identity.passportNumber),
                (String(localized: "License Number"), identity.licenseNumber)
            ].filter { !$0.1.isEmpty }
            VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                ForEach(Array(publicPairs.enumerated()), id: \.offset) { _, pair in
                    fieldCard(label: pair.0, value: pair.1) {
                        service.copyPlainValue(pair.1, label: pair.0)
                    }
                }
                ForEach(Array(sensitivePairs.enumerated()), id: \.offset) { _, pair in
                    fieldCard(
                        label: pair.0,
                        value: revealed ? pair.1 : "••••••••",
                        isMonospaced: true,
                        isSensitive: true,
                        isMasked: !revealed) {
                        service.copySensitiveIdentityValue(pair.1, label: pair.0, item: item)
                    }
                }
            }
        }
    }

    private var passkeysSection: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.xs) {
            HStack(spacing: metrics.spacing.sm) {
                Image(systemName: "person.badge.key")
                    .foregroundStyle(BitwardenPalette.accentMutedText)
                Text(String(localized: "Passkeys"))
                    .font(bitwardenFont(metrics, size: 11, weight: .semibold))
                Spacer(minLength: 0)
                if !item.passkeys.isEmpty {
                    Text("\(item.passkeys.count)")
                        .font(bitwardenFont(metrics, size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(BitwardenPalette.textSecondary)
                }
            }
            Text(String(localized: "Passkey sign-in requires a browser or OS passkey provider."))
                .font(bitwardenFont(metrics, size: 10.5))
                .foregroundStyle(BitwardenPalette.textSecondary)
            ForEach(item.passkeys) { passkey in
                VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                    let party = passkey.rpName.isEmpty ? passkey.rpId : passkey.rpName
                    if !party.isEmpty {
                        Text(party)
                            .font(bitwardenFont(metrics, size: 11.5, weight: .medium))
                    }
                    if !passkey.rpId.isEmpty && passkey.rpId != party {
                        Text(passkey.rpId)
                            .font(bitwardenFont(metrics, size: 10.5, design: .monospaced))
                            .foregroundStyle(BitwardenPalette.textSecondary)
                    }
                    let account = passkey.userDisplayName.isEmpty ? passkey.userName : passkey.userDisplayName
                    if !account.isEmpty {
                        Text(account)
                            .font(bitwardenFont(metrics, size: 10.5))
                            .foregroundStyle(BitwardenPalette.textSecondary)
                    }
                    if !passkey.credentialId.isEmpty {
                        Text(passkey.credentialId)
                            .font(bitwardenFont(metrics, size: 10, design: .monospaced))
                            .foregroundStyle(BitwardenPalette.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    HStack(spacing: metrics.spacing.sm) {
                        if let created = passkey.creationDate {
                            Text(created.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let discoverable = passkey.discoverable {
                            Text(discoverable
                                ? String(localized: "Discoverable")
                                : String(localized: "Non-discoverable"))
                        }
                    }
                    .font(bitwardenFont(metrics, size: 10))
                    .foregroundStyle(BitwardenPalette.textMuted)
                }
                .padding(.top, metrics.spacing.xxs)
            }
        }
        .padding(metrics.scaled(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                .fill(BitwardenPalette.accentSoft)
        )
    }

    @ViewBuilder
    private func sshKeyFields(revealed: Bool) -> some View {
        if let sshKey = item.sshKey {
            VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                if !sshKey.keyFingerprint.isEmpty {
                    fieldCard(
                        label: String(localized: "Fingerprint"),
                        value: sshKey.keyFingerprint,
                        isMonospaced: true
                    ) {
                        service.copySSHFingerprint(for: item)
                    }
                }
                if !sshKey.publicKey.isEmpty {
                    fieldCard(
                        label: String(localized: "Public Key"),
                        value: sshKey.publicKey,
                        isMonospaced: true
                    ) {
                        service.copySSHPublicKey(for: item)
                    }
                }
                if !sshKey.privateKey.isEmpty {
                    fieldCard(
                        label: String(localized: "Private Key"),
                        value: revealed ? sshKey.privateKey : "••••••••••••••••",
                        isMonospaced: true,
                        isSensitive: true,
                        isMasked: !revealed
                    ) {
                        service.copySSHPrivateKey(for: item)
                    }
                }
            }
        }
    }

    private var attachmentsSection: some View {
        VStack(alignment: .leading, spacing: metrics.scaled(6)) {
            Text(String(localized: "Attachments"))
                .font(bitwardenFont(metrics, size: 10.5, weight: .semibold))
                .foregroundStyle(BitwardenPalette.textSecondary)
            ForEach(item.attachments) { attachment in
                let displayName = BitwardenAttachmentPolicy.sanitizedFileName(attachment.fileName)
                    ?? String(localized: "Unsafe filename")
                let sizeLabel = BitwardenAttachmentPolicy.displaySize(
                    size: attachment.size, sizeName: attachment.sizeName)
                let canDownload = !service.isOfflineSession && !service.isSyncing && !service.isSaving
                    && attachment.key != nil
                    && BitwardenAttachmentPolicy.sanitizedFileName(attachment.fileName) != nil
                HStack(spacing: metrics.spacing.sm) {
                    VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                        Text(verbatim: displayName)
                            .font(bitwardenFont(metrics, size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: metrics.spacing.xs) {
                            Text(verbatim: sizeLabel)
                            if attachment.key == nil {
                                Text(String(localized: "Unsupported legacy attachment"))
                            }
                        }
                        .font(bitwardenFont(metrics, size: 10))
                        .foregroundStyle(BitwardenPalette.textMuted)
                    }
                    Spacer(minLength: metrics.spacing.sm)
                    Button(String(localized: "Save…")) {
                        Task { await service.saveAttachment(attachment, for: item) }
                    }
                    .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                    .disabled(!canDownload)
                }
                .padding(metrics.scaled(10))
                .background(RoundedRectangle(cornerRadius: metrics.radius.row).fill(BitwardenPalette.surfaceElevated))
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.radius.row)
                        .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
            }
        }
    }

    private func customFieldsSection(revealed: Bool) -> some View {
        VStack(alignment: .leading, spacing: metrics.scaled(6)) {
            Text(String(localized: "Custom Fields"))
                .font(bitwardenFont(metrics, size: 10.5, weight: .semibold))
                .foregroundStyle(BitwardenPalette.textSecondary)
            ForEach(Array(item.fields.enumerated()), id: \.offset) { index, field in
                let isMasked = field.isProtected && !revealed
                let display = isMasked ? "••••••••" : field.value
                fieldCard(
                    label: field.name.isEmpty ? String(localized: "Field") : field.name,
                    value: display,
                    isMonospaced: field.isProtected,
                    isSensitive: field.isProtected,
                    isMasked: isMasked) {
                    service.copyCustomField(item: item, index: index)
                }
            }
        }
    }

    private func notesSection(revealed: Bool) -> some View {
        let isMasked = item.reprompt && !revealed
        return VStack(alignment: .leading, spacing: metrics.scaled(6)) {
            HStack {
                Text(String(localized: "Notes"))
                    .font(bitwardenFont(metrics, size: 10.5, weight: .semibold))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                Spacer(minLength: 0)
                Button(String(localized: "Copy")) {
                    if item.reprompt {
                        service.copySensitiveIdentityValue(
                            item.notes, label: String(localized: "Notes"), item: item)
                    } else {
                        service.copyPlainValue(item.notes, label: String(localized: "Notes"))
                    }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            }
            Text(isMasked ? "••••••••••••" : item.notes)
                .font(bitwardenFont(metrics, size: 12))
                .foregroundStyle(BitwardenPalette.textPrimary)
                .optionalTextSelection(!isMasked)
                .privacySensitive()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(metrics.scaled(10))
                .background(RoundedRectangle(cornerRadius: metrics.radius.row).fill(BitwardenPalette.surfaceElevated))
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.radius.row)
                        .strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        }
    }

    private var inspectorFooterActions: some View {
        HStack(spacing: metrics.spacing.sm) {
            if item.isInTrash {
                Button(String(localized: "Restore")) {
                    Task { _ = await service.restoreItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
                .disabled(service.isSaving)

                Button(String(localized: "Delete Permanently")) {
                    Task { _ = await service.deleteItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .danger))
                .disabled(service.isSaving)
            } else {
                Button {
                    service.openEditor(for: item)
                } label: {
                    Label(String(localized: "Edit (⌘E)"), systemImage: "pencil")
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))

                Spacer(minLength: 0)

                Button(String(localized: "Move to Trash")) {
                    Task { _ = await service.deleteItem(item) }
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .danger))
                .disabled(service.isSaving)
            }
        }
        .disabled(!service.canWrite)
        .padding(.top, metrics.spacing.xs)
    }

    private func fieldCard(
        label: String,
        value: String,
        isMonospaced: Bool = false,
        isSensitive: Bool = false,
        isMasked: Bool = false,
        shortcutHint: String? = nil,
        onCopy: @escaping () -> Void
    ) -> some View {
        HStack(spacing: metrics.spacing.sm) {
            VStack(alignment: .leading, spacing: metrics.spacing.xxs) {
                Text(label)
                    .font(bitwardenFont(metrics, size: 10, weight: .medium))
                    .foregroundStyle(BitwardenPalette.textMuted)
                Text(value)
                    .font(bitwardenFont(metrics, size: 12.5, design: isMonospaced ? .monospaced : .default))
                    .optionalTextSelection(!isSensitive)
                    .privacySensitive(isSensitive)
                    .lineLimit(isSensitive && !isMasked ? nil : 2)
                    .fixedSize(horizontal: false, vertical: isSensitive && !isMasked)
            }
            Spacer(minLength: metrics.spacing.sm)
            if let shortcutHint {
                Text(shortcutHint)
                    .font(bitwardenFont(metrics, size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(BitwardenPalette.textMuted)
            }
            Button(String(localized: "Copy"), action: onCopy)
                .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
        }
        .padding(metrics.scaled(10))
        .background(RoundedRectangle(cornerRadius: metrics.radius.row).fill(BitwardenPalette.surfaceElevated))
        .overlay(RoundedRectangle(cornerRadius: metrics.radius.row).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
    }
}

struct BitwardenTotpCard: View {
    let config: KdbxTotpParser.Config
    let onCopy: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let token = KdbxTotpParser.tokenInfo(for: config, at: context.date)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Authenticator Code (TOTP)"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(BitwardenPalette.textMuted)
                    Text(formattedCode(token.currentCode))
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(BitwardenPalette.accentMutedText)
                }
                Spacer(minLength: 0)
                Text("\(token.timeRemaining)s")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        token.timeRemaining <= 5 ? BitwardenPalette.danger : BitwardenPalette.textSecondary)
                Text("⌘T")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(BitwardenPalette.textMuted)
                Button(String(localized: "Copy"), action: onCopy)
                    .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(BitwardenPalette.surfaceElevated))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BitwardenPalette.accent.opacity(0.3), lineWidth: 1))
        }
    }

    private func formattedCode(_ raw: String) -> String {
        guard raw.count == 6 else { return raw }
        return "\(raw.prefix(3)) \(raw.suffix(3))"
    }
}
