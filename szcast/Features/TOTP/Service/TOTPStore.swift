import AppKit
import Foundation
import OSLog
import UniformTypeIdentifiers

@Observable
@MainActor
final class TOTPStore {
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "TOTP")
    private static let storeAccountKey = "accounts.v1"

    enum MergePolicy: String, CaseIterable, Identifiable, Sendable {
        case skipDuplicates
        case updateExisting
        case keepAll

        var id: String { rawValue }

        var title: String {
            switch self {
            case .skipDuplicates: String(localized: "Skip duplicates")
            case .updateExisting: String(localized: "Update matching entries")
            case .keepAll: String(localized: "Keep all copies")
            }
        }
    }

    struct ImportSummary: Equatable, Sendable {
        let added: Int
        let updated: Int
        let skipped: Int
        let formatLabel: String

        var message: String {
            if updated > 0 && skipped > 0 {
                return String(
                    localized: "Added \(added), updated \(updated), skipped \(skipped) duplicate(s) from \(formatLabel)."
                )
            } else if updated > 0 {
                return String(localized: "Added \(added) and updated \(updated) account(s) from \(formatLabel).")
            } else if skipped > 0 {
                return String(localized: "Imported \(added) account(s) from \(formatLabel) (\(skipped) skipped).")
            }
            return String(localized: "Imported \(added) account(s) from \(formatLabel).")
        }
    }

    struct EditorDraft: Equatable {
        var editingAccountID: UUID?
        var issuer: String
        var username: String
        var secretOrURI: String
        var kind: OTPEncodingKind
        var algorithm: TOTPAlgorithm
        var digits: Int
        var period: Int
        var counter: Int64
        var tagsText: String
        var notes: String
        var isFavorite: Bool

        static var blank: Self {
            EditorDraft(
                editingAccountID: nil,
                issuer: "",
                username: "",
                secretOrURI: "",
                kind: .totp,
                algorithm: .sha1,
                digits: 6,
                period: 30,
                counter: 0,
                tagsText: "",
                notes: "",
                isFavorite: false
            )
        }

        init(account: TOTPAccount) {
            editingAccountID = account.id
            issuer = account.issuer
            username = account.username
            secretOrURI = account.secret
            kind = account.kind
            algorithm = account.algorithm
            digits = account.digits
            period = account.period
            counter = account.counter
            tagsText = account.tags.joined(separator: ", ")
            notes = account.notes ?? ""
            isFavorite = account.isFavorite
        }

        init(
            editingAccountID: UUID?,
            issuer: String,
            username: String,
            secretOrURI: String,
            kind: OTPEncodingKind,
            algorithm: TOTPAlgorithm,
            digits: Int,
            period: Int,
            counter: Int64,
            tagsText: String,
            notes: String,
            isFavorite: Bool
        ) {
            self.editingAccountID = editingAccountID
            self.issuer = issuer
            self.username = username
            self.secretOrURI = secretOrURI
            self.kind = kind
            self.algorithm = algorithm
            self.digits = digits
            self.period = period
            self.counter = counter
            self.tagsText = tagsText
            self.notes = notes
            self.isFavorite = isFavorite
        }
    }

    struct ImportSession: Equatable {
        var id = UUID()
        var sourceTitle: String
        var rawData: Data?
        var rawText: String
        var fileName: String?
        var needsPassword: Bool = false
        var passwordFormatName: String = ""
        var passwordInput: String = ""
        var isDecrypting: Bool = false
        var errorMessage: String?
        var previewResult: TOTPImportResult?
        var mergePolicy: MergePolicy = .skipDuplicates
    }

    enum ActivePaletteFlow: Equatable {
        case editor(EditorDraft)
        case pasteOrImportText
        case importReview
    }

    private let secretStore: KeychainSecretStore
    private(set) var accounts: [TOTPAccount] = []
    var activeFlow: ActivePaletteFlow?
    var editorDraft: EditorDraft?
    var importSession: ImportSession?
    var lastStatusMessage: String?
    var isPresentingExternalPicker: Bool = false
    @ObservationIgnored private var importTaskGeneration: UInt64 = 0

    var isFormActive: Bool { activeFlow != nil }

    init(secretStore: KeychainSecretStore = .totpSecrets) {
        self.secretStore = secretStore
        load()
    }

    // MARK: - Persistence (Encrypted at Rest via SealedSecretVault)

    func load() {
        do {
            guard let jsonString = try secretStore.secret(for: Self.storeAccountKey),
                  let data = jsonString.data(using: .utf8)
            else {
                accounts = []
                return
            }
            accounts = try JSONDecoder().decode([TOTPAccount].self, from: data)
        } catch {
            Self.logger.error("Failed to load TOTP accounts: \(error.localizedDescription)")
            accounts = []
        }
    }

    private func save() {
        do {
            if accounts.isEmpty {
                try secretStore.removeSecret(for: Self.storeAccountKey)
                return
            }
            let data = try JSONEncoder().encode(accounts)
            guard let jsonString = String(bytes: data, encoding: .utf8) else { return }
            try secretStore.setSecret(jsonString, for: Self.storeAccountKey)
        } catch {
            Self.logger.error("Failed to save TOTP accounts: \(error.localizedDescription)")
        }
    }

    // MARK: - CRUD & Token Lifecycle

    func addAccount(_ account: TOTPAccount) {
        upsertAccount(account)
    }

    func upsertAccount(_ account: TOTPAccount) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        save()
    }

    func deleteAccount(id: UUID) {
        accounts.removeAll { $0.id == id }
        save()
    }

    func deleteAllAccounts() {
        accounts.removeAll()
        save()
    }

    func toggleFavorite(id: UUID) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].isFavorite.toggle()
        save()
    }

    func recordUsage(id: UUID, advanceHOTPIfCounterBased: Bool = false) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].useCount += 1
        accounts[index].lastUsedAt = Date()
        if advanceHOTPIfCounterBased && accounts[index].kind == .hotp {
            accounts[index].counter += 1
        }
        save()
    }

    func incrementCounter(id: UUID) {
        guard let index = accounts.firstIndex(where: { $0.id == id }),
              accounts[index].kind == .hotp
        else { return }
        accounts[index].counter += 1
        save()
    }

    struct DraftValidationError: Error, LocalizedError, Equatable, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - Draft Save & Validation

    func buildAccount(from draft: EditorDraft) -> Result<TOTPAccount, DraftValidationError> {
        let trimmedInput = draft.secretOrURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            return .failure(DraftValidationError(message: String(localized: "Enter a Base32 secret key or otpauth:// URI.")))
        }

        if trimmedInput.lowercased().hasPrefix("otpauth://") {
            guard var parsed = TOTPImporter.parseOTPAuthURI(trimmedInput) else {
                return .failure(DraftValidationError(message: String(localized: "Invalid otpauth:// URI or Base32 secret.")))
            }
            let overrideIssuer = draft.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !overrideIssuer.isEmpty { parsed.issuer = overrideIssuer }
            let overrideUser = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !overrideUser.isEmpty { parsed.username = overrideUser }
            let tags = parseTags(draft.tagsText)
            if !tags.isEmpty { parsed.tags = tags }
            let note = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { parsed.notes = note }
            parsed.isFavorite = draft.isFavorite
            if let existingID = draft.editingAccountID,
               let existing = accounts.first(where: { $0.id == existingID })
            {
                return .success(TOTPAccount(
                    id: existing.id,
                    issuer: parsed.issuer,
                    username: parsed.username,
                    secret: parsed.secret,
                    kind: parsed.kind,
                    algorithm: parsed.algorithm,
                    digits: parsed.digits,
                    period: parsed.period,
                    counter: parsed.counter,
                    tags: parsed.tags,
                    notes: parsed.notes,
                    isFavorite: parsed.isFavorite,
                    useCount: existing.useCount,
                    lastUsedAt: existing.lastUsedAt
                ))
            }
            return .success(parsed)
        }

        guard TOTPEngine.decodeBase32(trimmedInput) != nil else {
            return .failure(DraftValidationError(message: String(localized: "Invalid Base32 secret key. Expected A–Z and 2–7.")))
        }

        let trimmedIssuer = draft.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIssuer = trimmedIssuer.isEmpty ? (trimmedUser.isEmpty ? "Account" : trimmedUser) : trimmedIssuer
        let trimmedNote = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = draft.editingAccountID.flatMap { id in accounts.first(where: { $0.id == id }) }

        return .success(TOTPAccount(
            id: existing?.id ?? UUID(),
            issuer: resolvedIssuer,
            username: trimmedUser,
            secret: trimmedInput,
            kind: draft.kind,
            algorithm: draft.algorithm,
            digits: draft.digits,
            period: draft.period,
            counter: draft.counter,
            tags: parseTags(draft.tagsText),
            notes: trimmedNote.isEmpty ? nil : trimmedNote,
            isFavorite: draft.isFavorite,
            useCount: existing?.useCount ?? 0,
            lastUsedAt: existing?.lastUsedAt
        ))
    }

    private func parseTags(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Import & Merge

    func beginCreateAccount() {
        let draft = EditorDraft.blank
        editorDraft = draft
        activeFlow = .editor(draft)
    }

    func beginEditAccount(_ account: TOTPAccount) {
        let draft = EditorDraft(account: account)
        editorDraft = draft
        activeFlow = .editor(draft)
    }

    func beginPasteImport(initialText: String = "") {
        importSession = ImportSession(
            sourceTitle: String(localized: "Paste 2FA Import"),
            rawData: nil,
            rawText: initialText,
            fileName: nil
        )
        activeFlow = .pasteOrImportText
    }

    func cancelActiveFlow() {
        importTaskGeneration &+= 1
        activeFlow = nil
        editorDraft = nil
        importSession = nil
    }

    func importMerged(
        _ incoming: [TOTPAccount],
        formatLabel: String,
        policy: MergePolicy = .skipDuplicates
    ) -> ImportSummary {
        var added = 0
        var updated = 0
        var skipped = 0

        for candidate in incoming {
            let matchingIndex = accounts.firstIndex { existing in
                let sameSecret = existing.secret == candidate.secret && existing.kind == candidate.kind
                if policy == .skipDuplicates {
                    return sameSecret
                }
                if policy == .updateExisting {
                    let sameIssuer = existing.issuer.caseInsensitiveCompare(candidate.issuer) == .orderedSame
                    let sameUser = existing.username.caseInsensitiveCompare(candidate.username) == .orderedSame
                    return sameSecret && (sameIssuer || sameUser || (existing.username.isEmpty && candidate.username.isEmpty))
                }
                return false
            }

            switch policy {
            case .skipDuplicates:
                if matchingIndex != nil {
                    skipped += 1
                } else {
                    accounts.append(candidate)
                    added += 1
                }
            case .updateExisting:
                if let idx = matchingIndex {
                    let prev = accounts[idx]
                    accounts[idx] = TOTPAccount(
                        id: prev.id,
                        issuer: candidate.issuer.isEmpty ? prev.issuer : candidate.issuer,
                        username: candidate.username.isEmpty ? prev.username : candidate.username,
                        secret: candidate.secret,
                        kind: candidate.kind,
                        algorithm: candidate.algorithm,
                        digits: candidate.digits,
                        period: candidate.period,
                        counter: max(prev.counter, candidate.counter),
                        tags: candidate.tags.isEmpty ? prev.tags : candidate.tags,
                        notes: candidate.notes ?? prev.notes,
                        isFavorite: prev.isFavorite || candidate.isFavorite,
                        useCount: prev.useCount,
                        lastUsedAt: prev.lastUsedAt
                    )
                    updated += 1
                } else {
                    accounts.append(candidate)
                    added += 1
                }
            case .keepAll:
                accounts.append(candidate)
                added += 1
            }
        }

        if added > 0 || updated > 0 {
            save()
        }
        let summary = ImportSummary(added: added, updated: updated, skipped: skipped, formatLabel: formatLabel)
        lastStatusMessage = summary.message
        return summary
    }

    func inspectAndPrepareImport(
        data: Data,
        fileName: String?,
        sourceTitle: String,
        openReviewFlow: Bool
    ) {
        if let fileName, TOTPQRScanner.isSupportedImageExtension((fileName as NSString).pathExtension) {
            let qrStrings = TOTPQRScanner.decodeQRCodes(in: data)
            guard !qrStrings.isEmpty else {
                lastStatusMessage = String(localized: "No QR code found in image.")
                if openReviewFlow {
                    importSession = ImportSession(
                        sourceTitle: sourceTitle,
                        rawData: data,
                        rawText: "",
                        fileName: fileName,
                        errorMessage: String(localized: "No QR code detected in \(fileName).")
                    )
                    activeFlow = .importReview
                }
                return
            }
            let joined = qrStrings.joined(separator: "\n")
            prepareTextImport(joined, sourceTitle: sourceTitle, openReviewFlow: openReviewFlow)
            return
        }

        var session = ImportSession(
            sourceTitle: sourceTitle,
            rawData: data,
            rawText: String(data: data, encoding: .utf8) ?? "",
            fileName: fileName,
            isDecrypting: true
        )
        importSession = session
        if openReviewFlow { activeFlow = .importReview }

        let gen = nextGeneration()
        let sessionID = session.id
        Task.detached { [weak self] in
            let outcome = Self.runParser(data: data, fileName: fileName, password: nil)
            await MainActor.run {
                guard let self, self.importTaskGeneration == gen, self.importSession?.id == sessionID else { return }
                self.applyParserOutcome(outcome, to: &session)
                self.importSession = session
            }
        }
    }

    func prepareTextImport(_ text: String, sourceTitle: String, openReviewFlow: Bool) {
        let data = Data(text.utf8)
        var session = ImportSession(
            sourceTitle: sourceTitle,
            rawData: data,
            rawText: text,
            fileName: nil,
            isDecrypting: true
        )
        importSession = session
        if openReviewFlow { activeFlow = .importReview }

        let gen = nextGeneration()
        let sessionID = session.id
        Task.detached { [weak self] in
            let outcome = Self.runParser(data: data, fileName: nil, password: nil)
            await MainActor.run {
                guard let self, self.importTaskGeneration == gen, self.importSession?.id == sessionID else { return }
                self.applyParserOutcome(outcome, to: &session)
                self.importSession = session
            }
        }
    }

    func unlockCurrentImportWithPassword(_ password: String) {
        guard var session = importSession else { return }
        let payloadData = session.rawData ?? Data(session.rawText.utf8)
        let fileName = session.fileName
        session.passwordInput = password
        session.errorMessage = nil
        session.isDecrypting = true
        importSession = session

        let gen = nextGeneration()
        let sessionID = session.id
        Task.detached { [weak self] in
            let outcome = Self.runParser(data: payloadData, fileName: fileName, password: password)
            await MainActor.run {
                guard let self,
                      self.importTaskGeneration == gen,
                      var live = self.importSession,
                      live.id == sessionID
                else { return }
                self.applyParserOutcome(outcome, to: &live)
                self.importSession = live
            }
        }
    }

    @discardableResult
    func commitImportSession() -> ImportSummary? {
        guard let session = importSession,
              let preview = session.previewResult,
              !preview.accounts.isEmpty
        else { return nil }
        let summary = importMerged(
            preview.accounts,
            formatLabel: preview.formatLabel,
            policy: session.mergePolicy
        )
        cancelActiveFlow()
        return summary
    }

    func chooseAndImportFile(openReviewFlow: Bool) {
        isPresentingExternalPicker = true
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import 2FA Accounts")
        panel.message = String(localized: "Select an export file (.txt, .json, .csv, .2fas, .1pux, .zip, .aes) or QR screenshot.")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            .plainText, .json, .commaSeparatedText, .zip, .data, .image, .png, .jpeg, .tiff
        ]
        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        isPresentingExternalPicker = false
        guard response == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            inspectAndPrepareImport(
                data: data,
                fileName: url.lastPathComponent,
                sourceTitle: url.lastPathComponent,
                openReviewFlow: openReviewFlow
            )
        } catch {
            lastStatusMessage = error.localizedDescription
        }
    }

    func importFromClipboard(openReviewFlow: Bool) {
        let qrPayloads = TOTPQRScanner.decodeQRCodesFromPasteboard()
        if !qrPayloads.isEmpty {
            prepareTextImport(
                qrPayloads.joined(separator: "\n"),
                sourceTitle: String(localized: "Clipboard QR Code"),
                openReviewFlow: openReviewFlow
            )
            return
        }
        if let string = NSPasteboard.general.string(forType: .string),
           !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            prepareTextImport(string, sourceTitle: String(localized: "Clipboard"), openReviewFlow: openReviewFlow)
            return
        }
        lastStatusMessage = String(localized: "Clipboard contains no 2FA URIs, exports, or QR images.")
    }

    func exportPlaintextURIsText() -> String {
        accounts.map { $0.otpAuthURI() }.joined(separator: "\n")
    }

    func exportToFile() -> (success: Bool, message: String) {
        guard !accounts.isEmpty else {
            return (false, String(localized: "No 2FA accounts to export."))
        }
        isPresentingExternalPicker = true
        let panel = NSSavePanel()
        panel.title = String(localized: "Export TOTP URIs")
        panel.message = String(localized: "Warning: Exported otpauth:// URIs are unencrypted secrets.")
        panel.nameFieldStringValue = "totp-backup.txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        isPresentingExternalPicker = false
        guard response == .OK, let url = panel.url else {
            return (false, String(localized: "Export cancelled."))
        }
        do {
            let text = exportPlaintextURIsText() + "\n"
            try Data(text.utf8).write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return (true, String(localized: "Exported \(accounts.count) 2FA accounts to \(url.lastPathComponent)."))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Helpers

    private func nextGeneration() -> UInt64 {
        importTaskGeneration &+= 1
        return importTaskGeneration
    }

    private nonisolated static func runParser(
        data: Data,
        fileName: String?,
        password: String?
    ) -> Result<TOTPImportResult, TOTPImportError> {
        do {
            return .success(try TOTPImporter.parseData(data, fileName: fileName, password: password))
        } catch let error as TOTPImportError {
            return .failure(error)
        } catch {
            return .failure(.invalidPayload(error.localizedDescription))
        }
    }

    private func applyParserOutcome(_ outcome: Result<TOTPImportResult, TOTPImportError>, to session: inout ImportSession) {
        session.isDecrypting = false
        switch outcome {
        case .success(let result):
            session.needsPassword = false
            session.errorMessage = nil
            session.previewResult = result
        case .failure(let error):
            switch error {
            case .passwordRequired(let format):
                session.needsPassword = true
                session.passwordFormatName = format
                session.errorMessage = nil
                session.previewResult = nil
            case .incorrectPassword(let format):
                session.needsPassword = true
                session.passwordFormatName = format
                session.errorMessage = error.localizedDescription
                session.previewResult = nil
            case .unrecognizedFormat, .invalidPayload:
                session.needsPassword = false
                session.errorMessage = error.localizedDescription
                session.previewResult = nil
            }
        }
    }
}
