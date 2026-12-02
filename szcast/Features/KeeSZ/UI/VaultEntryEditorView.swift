import Foundation
import SwiftUI

/// Inline create/edit form for KeeSZ vault entries with built-in password generator and custom fields.
struct VaultEntryEditorView: View {
    let service: KeeSZService
    @State private var draft: KeeSZService.EntryDraft
    @State private var revealPassword: Bool = false
    @State private var showGenerator: Bool = false
    @State private var genConfig = KdbxPasswordGenerator.Config()
    @State private var genPreview: String = ""
    @State private var attachmentError: String?

    init(draft: KeeSZService.EntryDraft, service: KeeSZService) {
        self.service = service
        _draft = State(initialValue: draft)
    }

    private var availableGroups: [KeeSZService.GroupSummary] {
        service.groupSummaries.filter { !$0.isRecycleBin }
    }

    private var parsedTotpPreview: KdbxTotpParser.Config? {
        let raw = draft.totpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return KdbxTotpParser.parseUserInput(raw)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(VaultPalette.hairline).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    primaryFieldsCard
                    if showGenerator {
                        generatorDrawerCard
                    }
                    customFieldsCard
                    attachmentsCard
                    notesCard
                }
                .padding(16)
            }
            .background(VaultPalette.charcoal)
        }
        .onChange(of: draft) { _, updated in
            service.editorDraft = updated
        }
        .onAppear {
            if genPreview.isEmpty {
                genPreview = KdbxPasswordGenerator.generate(config: genConfig)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Button {
                service.cancelFormFlow()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark")
                    Text(String(localized: "Cancel (Esc)"))
                }
            }
            .buttonStyle(VaultPillButtonStyle(variant: .secondary))

            Text(
                draft.entryUUID == nil
                    ? String(localized: "New Vault Entry")
                    : String(localized: "Edit Entry")
            )
            .font(.headline.weight(.semibold))
            .foregroundStyle(VaultPalette.strongWhite)

            Spacer()

            Button {
                draft.isFavorite.toggle()
            } label: {
                Image(systemName: draft.isFavorite ? "star.fill" : "star")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(draft.isFavorite ? VaultPalette.amber : VaultPalette.silver)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Toggle Favorite"))

            Button {
                saveDraft()
            } label: {
                if service.isSaving {
                    ProgressView().controlSize(.small)
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                        Text(String(localized: "Save (⌘↵)"))
                    }
                }
            }
            .buttonStyle(VaultPillButtonStyle(variant: .primary))
            .disabled(service.isSaving)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(VaultPalette.graphiteWell)
    }

    private var primaryFieldsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    labelText(String(localized: "Title"))
                    TextField("GitHub / Bank / SSH...", text: $draft.title)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(VaultPalette.strongWhite)
                        .vaultInputField()
                }

                if !availableGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        labelText(String(localized: "Folder"))
                        Picker("", selection: $draft.groupUUID) {
                            ForEach(availableGroups) { group in
                                let prefix = String(repeating: "  ", count: group.depth)
                                Text("\(prefix)\(group.name)").tag(group.uuid)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(VaultPalette.graphiteWell)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(VaultPalette.strongHairline, lineWidth: 1)
                        )
                        .frame(maxWidth: 190)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                labelText(String(localized: "Username / Email"))
                TextField("alice@example.com", text: $draft.username)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(VaultPalette.strongWhite)
                    .vaultInputField()
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    labelText(String(localized: "Password"))
                    Spacer()
                    if !draft.password.isEmpty {
                        let strength = KdbxPasswordGenerator.strength(for: draft.password)
                        Text(strength.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VaultPalette.strengthColor(strength))
                    }
                }

                HStack(spacing: 8) {
                    Group {
                        if revealPassword {
                            TextField("Password...", text: $draft.password)
                        } else {
                            SecureField("Password...", text: $draft.password)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.callout.monospaced())
                    .foregroundStyle(VaultPalette.strongWhite)

                    Button {
                        revealPassword.toggle()
                    } label: {
                        Image(systemName: revealPassword ? "eye.slash" : "eye")
                            .font(.caption)
                            .foregroundStyle(VaultPalette.silver)
                    }
                    .buttonStyle(.plain)

                    Button {
                        showGenerator.toggle()
                        if showGenerator {
                            genPreview = KdbxPasswordGenerator.generate(config: genConfig)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "wand.and.stars")
                            Text(String(localized: "Generate"))
                        }
                    }
                    .buttonStyle(VaultPillButtonStyle(variant: showGenerator ? .amber : .secondary))
                }
                .vaultInputField()
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    labelText(String(localized: "Website URL"))
                    TextField("https://example.com", text: $draft.url)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(VaultPalette.vividBlue)
                        .vaultInputField()
                }

                VStack(alignment: .leading, spacing: 4) {
                    labelText(String(localized: "Tags (comma-separated)"))
                    TextField("work, finance", text: $draft.tagsText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(VaultPalette.strongWhite)
                        .vaultInputField()
                        .frame(maxWidth: 185)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    labelText(String(localized: "2FA / TOTP Secret or otpauth:// URI"))
                    Spacer()
                    if let cfg = parsedTotpPreview {
                        let code = KdbxTotpParser.tokenInfo(for: cfg).currentFormatted
                        Text(String(localized: "Valid · \(code)"))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                    } else if !draft.totpInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(String(localized: "Check secret format"))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                TextField("JBSWY3DPEHPK3PXP or otpauth://totp/...", text: $draft.totpInput)
                    .textFieldStyle(.plain)
                    .font(.callout.monospaced())
                    .foregroundStyle(VaultPalette.amber)
                    .vaultInputField()
            }
        }
        .padding(14)
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.hairline, lineWidth: 1)
        )
    }

    private var generatorDrawerCard: some View {
        let bits = Int(KdbxPasswordGenerator.estimateEntropyBits(genPreview))
        let strength = KdbxPasswordGenerator.strength(for: genPreview)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(String(localized: "Password Generator"), systemImage: "die.face.5.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VaultPalette.amber)

                Spacer()

                ForEach(KdbxPasswordGenerator.Mode.allCases, id: \.self) { mode in
                    Button {
                        genConfig.mode = mode
                        genPreview = KdbxPasswordGenerator.generate(config: genConfig)
                    } label: {
                        Text(mode == .random ? String(localized: "Random") : String(localized: "Passphrase"))
                    }
                    .buttonStyle(
                        VaultPillButtonStyle(variant: genConfig.mode == mode ? .amber : .secondary))
                }
            }

            HStack(spacing: 8) {
                Text(genPreview)
                    .font(.callout.monospaced())
                    .foregroundStyle(VaultPalette.strongWhite)
                    .lineLimit(2)
                    .textSelection(.enabled)

                Spacer()

                Button {
                    genPreview = KdbxPasswordGenerator.generate(config: genConfig)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
                .help(String(localized: "Regenerate"))

                Button(String(localized: "Use Password")) {
                    draft.password = genPreview
                    revealPassword = true
                    showGenerator = false
                }
                .buttonStyle(VaultPillButtonStyle(variant: .primary))
            }
            .padding(10)
            .background(VaultPalette.graphiteWell)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            if genConfig.mode == .random {
                HStack(spacing: 12) {
                    Text(String(localized: "Length: \(genConfig.length)"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VaultPalette.silver)
                        .frame(width: 68, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(genConfig.length) },
                            set: {
                                genConfig.length = Int($0)
                                genPreview = KdbxPasswordGenerator.generate(config: genConfig)
                            }
                        ),
                        in: 8...64,
                        step: 1
                    )
                    .tint(VaultPalette.amber)

                    Text("\(strength.rawValue) · ~\(bits) bits")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VaultPalette.strengthColor(strength))
                }

                HStack(spacing: 12) {
                    poolToggle("A-Z", binding: $genConfig.includeUppercase)
                    poolToggle("a-z", binding: $genConfig.includeLowercase)
                    poolToggle("0-9", binding: $genConfig.includeDigits)
                    poolToggle("!@#", binding: $genConfig.includeSymbols)
                    poolToggle(String(localized: "No Ambiguous"), binding: $genConfig.excludeAmbiguous)
                }
            } else {
                HStack(spacing: 12) {
                    Text(String(localized: "Words: \(genConfig.wordCount)"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VaultPalette.silver)
                        .frame(width: 68, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(genConfig.wordCount) },
                            set: {
                                genConfig.wordCount = Int($0)
                                genPreview = KdbxPasswordGenerator.generate(config: genConfig)
                            }
                        ),
                        in: 3...10,
                        step: 1
                    )
                    .tint(VaultPalette.amber)

                    poolToggle(String(localized: "Capitalize"), binding: $genConfig.capitalizeWords)
                    poolToggle(String(localized: "Digit"), binding: $genConfig.includePassphraseDigit)
                }
            }
        }
        .padding(12)
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.amber.opacity(0.35), lineWidth: 1)
        )
    }

    private var customFieldsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                labelText(String(localized: "Custom Fields"))
                Spacer()
                Button {
                    draft.customFields.append(
                        KeeSZService.CustomFieldDraft(key: "", value: "", isProtected: false))
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                        Text(String(localized: "Add Field"))
                    }
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            }

            if draft.customFields.isEmpty {
                Text(String(localized: "Add API tokens, PINs, security answers, or custom attributes."))
                    .font(.caption)
                    .foregroundStyle(VaultPalette.silver.opacity(0.6))
            } else {
                ForEach($draft.customFields) { $field in
                    HStack(spacing: 8) {
                        TextField("Field name", text: $field.key)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(VaultPalette.strongWhite)
                            .vaultInputField()
                            .frame(width: 140)

                        Group {
                            if field.isProtected {
                                SecureField("Protected value", text: $field.value)
                            } else {
                                TextField("Value", text: $field.value)
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.caption.monospaced())
                        .foregroundStyle(VaultPalette.strongWhite)
                        .vaultInputField()

                        Button {
                            field.isProtected.toggle()
                        } label: {
                            Image(systemName: field.isProtected ? "lock.fill" : "lock.open")
                                .font(.caption)
                                .foregroundStyle(
                                    field.isProtected ? VaultPalette.amber : VaultPalette.silver.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Protect in memory"))

                        Button {
                            draft.customFields.removeAll { $0.id == field.id }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.hairline, lineWidth: 1)
        )
    }

    private var attachmentsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                labelText(String(localized: "Attachments"))
                Spacer()
                Button {
                    attachFile()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "paperclip")
                        Text(String(localized: "Attach File…"))
                    }
                }
                .buttonStyle(VaultPillButtonStyle(variant: .secondary))
            }

            if let attachmentError {
                Text(attachmentError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if draft.attachments.isEmpty {
                Text(String(localized: "No files attached."))
                    .font(.caption)
                    .foregroundStyle(VaultPalette.silver.opacity(0.6))
            } else {
                ForEach(Array(draft.attachments.enumerated()), id: \.offset) { index, file in
                    HStack(spacing: 8) {
                        Image(systemName: "doc.fill")
                            .font(.caption)
                            .foregroundStyle(VaultPalette.amber)
                        Text(file.filename)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(VaultPalette.strongWhite)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(VaultPalette.silver.opacity(0.7))
                        Spacer()
                        Button {
                            draft.attachments.remove(at: index)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(VaultPalette.silver.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(VaultPalette.graphiteWell)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.hairline, lineWidth: 1)
        )
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            labelText(String(localized: "Notes"))
            TextEditor(text: $draft.notes)
                .font(.caption)
                .foregroundStyle(VaultPalette.silver)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 74)
                .padding(8)
                .background(VaultPalette.graphiteWell)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(VaultPalette.strongHairline, lineWidth: 1)
                )
        }
        .padding(14)
        .background(VaultPalette.graphite)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(VaultPalette.hairline, lineWidth: 1)
        )
    }

    private func poolToggle(_ title: String, binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding)
            .toggleStyle(.checkbox)
            .font(.caption2)
            .foregroundStyle(VaultPalette.silver)
            .onChange(of: binding.wrappedValue) { _, _ in
                genPreview = KdbxPasswordGenerator.generate(config: genConfig)
            }
    }

    private func labelText(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(VaultPalette.silver.opacity(0.75))
    }

    private func attachFile() {
        attachmentError = nil
        guard let url = KeeSZPanels.chooseAttachment() else { return }
        do {
            let data = try Data(contentsOf: url)
            if data.count > 25 * 1024 * 1024 {
                attachmentError = String(localized: "Attachments are capped at 25 MiB.")
                return
            }
            draft.attachments.append(
                KdbxVault.Attachment(filename: url.lastPathComponent, data: data))
        } catch {
            attachmentError = error.localizedDescription
        }
    }

    private func saveDraft() {
        Task { @MainActor in
            _ = await service.saveEntryDraft(draft)
        }
    }
}
