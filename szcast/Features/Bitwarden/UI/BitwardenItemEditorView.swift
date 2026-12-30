import SwiftUI

/// Create and Edit form for Bitwarden Logins, Secure Notes, Cards, and Identities.
struct BitwardenItemEditorView: View {
    @Environment(\.metrics) private var metrics
    @Bindable var service: BitwardenService
    @Environment(PaletteState.self) private var palette
    @FocusState private var nameFocused: Bool

    @State private var showGenerator: Bool = false
    @State private var generatorConfig = KdbxPasswordGenerator.Config()

    var body: some View {
        VStack(spacing: 0) {
            editorHeader
            Divider().overlay(BitwardenPalette.borderSubtle)
            ScrollView {
                VStack(alignment: .leading, spacing: metrics.spacing.md) {
                    commonFields
                    typeSpecificFields
                    customFieldsEditor
                    notesEditor
                    if let errorMessage = service.errorMessage {
                        Text(errorMessage)
                            .font(editorFont(size: 11.5))
                            .foregroundStyle(BitwardenPalette.danger)
                    }
                }
                .padding(metrics.spacing.lg)
            }
            Divider().overlay(BitwardenPalette.borderSubtle)
            editorFooter
        }
        .onAppear {
            palette.noteEditingField(true)
            nameFocused = true
        }
        .onDisappear {
            palette.noteEditingField(false)
        }
    }

    private var isCreating: Bool {
        if case .createItem = service.activeFormMode { return true }
        return false
    }

    private var draftBinding: Binding<BitwardenItemDraft> {
        Binding(
            get: { service.editorDraft ?? BitwardenItemDraft() },
            set: { service.editorDraft = $0 })
    }

    private var editorHeader: some View {
        HStack(spacing: metrics.scaled(10)) {
            Text(isCreating ? String(localized: "New Bitwarden Item") : String(localized: "Edit Bitwarden Item"))
                .font(editorFont(size: 13.5, weight: .semibold))

            if isCreating {
                Picker("", selection: draftBinding.type) {
                    ForEach(BitwardenItem.ItemType.allCases) { type in
                        Text(type.displayName).tag(type)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel(String(localized: "Item type"))
            }

            Spacer(minLength: 0)

            Toggle(String(localized: "Favorite"), isOn: draftBinding.favorite)
                .toggleStyle(.checkbox)
                .font(editorFont(size: 11.5))

            Toggle(String(localized: "Reprompt"), isOn: draftBinding.reprompt)
                .toggleStyle(.checkbox)
                .font(editorFont(size: 11.5))
        }
        .padding(.horizontal, metrics.scaled(14))
        .padding(.vertical, metrics.scaled(9))
        .background(BitwardenPalette.surfaceElevated.opacity(0.6))
    }

    private var commonFields: some View {
        HStack(spacing: metrics.scaled(10)) {
            labeledField(String(localized: "Name")) {
                TextField(String(localized: "Item name"), text: draftBinding.name)
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
            }
            VStack(alignment: .leading, spacing: metrics.spacing.xs) {
                Text(String(localized: "Folder"))
                    .font(editorFont(size: 10.5, weight: .medium))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                Picker("", selection: draftBinding.folderId) {
                    Text(String(localized: "No Folder")).tag(String?.none)
                    ForEach(service.folders) { folder in
                        Text(folder.name).tag(String?.some(folder.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(minWidth: metrics.scaled(150))
                .accessibilityLabel(String(localized: "Folder"))
            }
        }
    }

    @ViewBuilder
    private var typeSpecificFields: some View {
        let type = draftBinding.wrappedValue.type
        switch type {
        case .login:
            VStack(alignment: .leading, spacing: 10) {
                labeledField(String(localized: "Username")) {
                    TextField("username or email", text: draftBinding.username)
                        .textFieldStyle(.plain)
                }
                VStack(alignment: .leading, spacing: metrics.spacing.xs) {
                    HStack {
                        Text(String(localized: "Password"))
                            .font(editorFont(size: 10.5, weight: .medium))
                            .foregroundStyle(BitwardenPalette.textSecondary)
                        Spacer(minLength: 0)
                        strengthBadge(for: draftBinding.wrappedValue.password)
                        Button(String(localized: "Generate")) {
                            showGenerator.toggle()
                        }
                        .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
                        .popover(isPresented: $showGenerator, arrowEdge: .trailing) {
                            generatorPopover
                        }
                    }
                    RevealableSecureField(
                        title: String(localized: "Password"),
                        text: draftBinding.password,
                        prompt: Text(String(localized: "Password")))
                    .padding(metrics.spacing.sm)
                    .background(RoundedRectangle(cornerRadius: metrics.scaled(7)).fill(BitwardenPalette.surfaceInput))
                    .overlay(RoundedRectangle(cornerRadius: metrics.scaled(7)).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
                }
                labeledField(String(localized: "Website URIs (one per line)")) {
                    TextEditor(text: draftBinding.urisText)
                        .font(editorFont(size: 12, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .frame(height: metrics.scaled(52))
                }
                ForEach(websites, id: \.self) { site in
                    HStack {
                        Text(site).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: metrics.spacing.xs)
                        Picker("Match", selection: matchMode(for: site)) {
                            Text("Default").tag(-1)
                            Text("Base domain").tag(0)
                            Text("Host").tag(1)
                            Text("Starts with").tag(2)
                            Text("Exact").tag(3)
                            Text("Regular expression").tag(4)
                            Text("Never").tag(5)
                        }
                        .labelsHidden()
                        .frame(minWidth: metrics.scaled(145), maxWidth: metrics.scaled(210))
                        .accessibilityLabel("Match for \(site)")
                    }
                }
                labeledField(String(localized: "Authenticator Secret (TOTP or otpauth://)")) {
                    TextField("JBSWY3DPEHPK3PXP", text: draftBinding.totpInput)
                        .textFieldStyle(.plain)
                        .font(editorFont(size: 12, design: .monospaced))
                }
            }

        case .secureNote:
            EmptyView()

        case .card:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    labeledField(String(localized: "Cardholder Name")) {
                        TextField("", text: draftBinding.card.cardholderName).textFieldStyle(.plain)
                    }
                    labeledField(String(localized: "Brand")) {
                        TextField("Visa / Mastercard", text: draftBinding.card.brand).textFieldStyle(.plain)
                    }
                }
                labeledField(String(localized: "Number")) {
                    TextField("4111...", text: draftBinding.card.number)
                        .textFieldStyle(.plain)
                        .font(editorFont(size: 12, design: .monospaced))
                }
                HStack(spacing: 10) {
                    labeledField(String(localized: "Exp. Month")) {
                        TextField("01..12", text: draftBinding.card.expMonth).textFieldStyle(.plain)
                    }
                    labeledField(String(localized: "Exp. Year")) {
                        TextField("2028", text: draftBinding.card.expYear).textFieldStyle(.plain)
                    }
                    labeledField(String(localized: "Security Code (CVV)")) {
                        RevealableSecureField(
                            title: String(localized: "CVV"),
                            text: draftBinding.card.code)
                    }
                }
            }

        case .identity:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    labeledField(String(localized: "First Name")) {
                        TextField("", text: draftBinding.identity.firstName).textFieldStyle(.plain)
                    }
                    labeledField(String(localized: "Last Name")) {
                        TextField("", text: draftBinding.identity.lastName).textFieldStyle(.plain)
                    }
                }
                HStack(spacing: 10) {
                    labeledField(String(localized: "Email")) {
                        TextField("", text: draftBinding.identity.email).textFieldStyle(.plain)
                    }
                    labeledField(String(localized: "Phone")) {
                        TextField("", text: draftBinding.identity.phone).textFieldStyle(.plain)
                    }
                }
                HStack(spacing: 10) {
                    labeledField(String(localized: "Username")) {
                        TextField("", text: draftBinding.identity.username).textFieldStyle(.plain)
                    }
                    labeledField(String(localized: "Company")) {
                        TextField("", text: draftBinding.identity.company).textFieldStyle(.plain)
                    }
                }
                labeledField(String(localized: "Address Line 1")) {
                    TextField("", text: draftBinding.identity.address1).textFieldStyle(.plain)
                }
                HStack(spacing: 10) {
                    labeledField(String(localized: "City")) {
                        TextField("", text: draftBinding.identity.city).textFieldStyle(.plain)
                    }
                    labeledField(String(localized: "Postal Code")) {
                        TextField("", text: draftBinding.identity.postalCode).textFieldStyle(.plain)
                    }
                    labeledField(String(localized: "Country")) {
                        TextField("", text: draftBinding.identity.country).textFieldStyle(.plain)
                    }
                }
                HStack(spacing: 10) {
                    labeledField(String(localized: "SSN")) {
                        RevealableSecureField(title: String(localized: "SSN"), text: draftBinding.identity.ssn)
                    }
                    labeledField(String(localized: "Passport Number")) {
                        RevealableSecureField(
                            title: String(localized: "Passport Number"),
                            text: draftBinding.identity.passportNumber)
                    }
                    labeledField(String(localized: "License Number")) {
                        RevealableSecureField(
                            title: String(localized: "License Number"),
                            text: draftBinding.identity.licenseNumber)
                    }
                }
            }
        }
    }

    private var websites: [String] {
        var seen = Set<String>()
        return draftBinding.wrappedValue.urisText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func matchMode(for site: String) -> Binding<Int> {
        Binding(
            get: { service.editorDraft?.uriMatches[site] ?? -1 },
            set: { service.editorDraft?.uriMatches[site] = $0 < 0 ? nil : $0 })
    }

    private var customFieldsEditor: some View {
        VStack(alignment: .leading, spacing: metrics.scaled(6)) {
            HStack {
                Text(String(localized: "Custom Fields"))
                    .font(editorFont(size: 10.5, weight: .medium))
                    .foregroundStyle(BitwardenPalette.textSecondary)
                Spacer(minLength: 0)
                Button(String(localized: "Add Field")) {
                    service.editorDraft?.fields.append(
                        BitwardenItemDraft.CustomFieldDraft(name: "", value: "", type: .text))
                }
                .buttonStyle(BitwardenPillButtonStyle(kind: .subtle))
            }

            ForEach(draftBinding.fields) { $field in
                let fieldPad = metrics.scaled(6)
                let fieldRadius = metrics.scaled(6)
                HStack(spacing: fieldPad) {
                    TextField(String(localized: "Name"), text: $field.name)
                        .textFieldStyle(.plain)
                        .padding(fieldPad)
                        .background(RoundedRectangle(cornerRadius: fieldRadius).fill(BitwardenPalette.surfaceInput))
                    Group {
                        if field.type == .hidden {
                            RevealableSecureField(
                                title: field.name.isEmpty ? String(localized: "Value") : field.name,
                                text: $field.value,
                                prompt: Text(String(localized: "Value")))
                        } else {
                            TextField(String(localized: "Value"), text: $field.value)
                                .textFieldStyle(.plain)
                        }
                    }
                    .padding(fieldPad)
                    .background(RoundedRectangle(cornerRadius: fieldRadius).fill(BitwardenPalette.surfaceInput))
                    Picker("", selection: $field.type) {
                        Text(String(localized: "Text")).tag(BitwardenItem.FieldType.text)
                        Text(String(localized: "Hidden")).tag(BitwardenItem.FieldType.hidden)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(minWidth: metrics.scaled(82))
                    .accessibilityLabel(String(localized: "Custom field type"))
                    Button {
                        service.editorDraft?.fields.removeAll { $0.id == field.id }
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(BitwardenPalette.danger)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Remove field"))
                }
            }
        }
    }

    private var notesEditor: some View {
        labeledField(String(localized: "Notes")) {
            TextEditor(text: draftBinding.notes)
                .font(editorFont(size: 12))
                .scrollContentBackground(.hidden)
                .frame(height: metrics.scaled(76))
        }
    }

    private var editorFooter: some View {
        HStack {
            Button(String(localized: "Cancel")) { service.cancelForm() }
                .buttonStyle(BitwardenPillButtonStyle(kind: .secondary))
            Spacer(minLength: 0)
            Button {
                Task { _ = await service.saveDraft() }
            } label: {
                if service.isSaving {
                    HStack(spacing: metrics.scaled(6)) {
                        ProgressView().controlSize(.small)
                        Text(String(localized: "Saving…"))
                    }
                } else {
                    Text(String(localized: "Save (⌘↵)"))
                }
            }
            .buttonStyle(BitwardenPillButtonStyle(kind: .primary))
            .disabled(!service.canWrite)
        }
        .padding(.horizontal, metrics.scaled(14))
        .padding(.vertical, metrics.scaled(9))
        .background(BitwardenPalette.surfaceElevated.opacity(0.6))
    }

    private var generatorPopover: some View {
        VStack(alignment: .leading, spacing: metrics.scaled(10)) {
            HStack {
                Text(String(localized: "Password Generator"))
                    .font(editorFont(size: 12.5, weight: .semibold))
                Spacer(minLength: 0)
                Text("\(generatorConfig.length) characters")
                    .font(editorFont(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(generatorConfig.length) },
                    set: { generatorConfig.length = Int($0) }),
                in: 12...40,
                step: 1)
            .accessibilityLabel(String(localized: "Password length"))
            Toggle(String(localized: "Uppercase (A-Z)"), isOn: $generatorConfig.includeUppercase)
            Toggle(String(localized: "Lowercase (a-z)"), isOn: $generatorConfig.includeLowercase)
            Toggle(String(localized: "Digits (0-9)"), isOn: $generatorConfig.includeDigits)
            Toggle(String(localized: "Symbols (!@#$)"), isOn: $generatorConfig.includeSymbols)
            Button(String(localized: "Generate & Use")) {
                service.editorDraft?.password = KdbxPasswordGenerator.generate(config: generatorConfig)
                showGenerator = false
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(metrics.scaled(14))
        .frame(minWidth: metrics.scaled(240), maxWidth: metrics.scaled(320))
    }

    private func strengthBadge(for password: String) -> some View {
        let strength = KdbxPasswordGenerator.strength(for: password)
        let color: Color = switch strength {
        case .weak: BitwardenPalette.danger
        case .fair: BitwardenPalette.warning
        case .strong: BitwardenPalette.accentMutedText
        case .veryStrong: BitwardenPalette.success
        }
        let label: String = switch strength {
        case .weak: String(localized: "Weak")
        case .fair: String(localized: "Fair")
        case .strong: String(localized: "Strong")
        case .veryStrong: String(localized: "Very Strong")
        }
        return Text(label)
            .font(editorFont(size: 10, weight: .semibold))
            .foregroundStyle(color)
    }

    private func labeledField<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let radius = metrics.scaled(7)
        return VStack(alignment: .leading, spacing: metrics.spacing.xs) {
            Text(title)
                .font(editorFont(size: 10.5, weight: .medium))
                .foregroundStyle(BitwardenPalette.textSecondary)
            content()
                .font(editorFont(size: 12))
                .padding(metrics.spacing.sm)
                .background(RoundedRectangle(cornerRadius: radius).fill(BitwardenPalette.surfaceInput))
                .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(BitwardenPalette.borderSubtle, lineWidth: 1))
        }
    }

    private func editorFont(
        size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default
    ) -> Font {
        let scaled = metrics.scaled(size)
        if design == .default, let family = metrics.typography.fontFamily, !family.isEmpty {
            return .custom(family, size: scaled).weight(weight)
        }
        return .system(size: scaled, weight: weight, design: design)
    }
}
