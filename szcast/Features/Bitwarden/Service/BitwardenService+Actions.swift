import AppKit
import Foundation

extension BitwardenService {
    // MARK: - Search, Selection, Filtering & Navigation

    func selectItem(_ item: BitwardenItem?) {
        selectedItem = item
        recordActivity()
    }

    func moveSelection(by delta: Int) {
        guard !filteredItems.isEmpty else { return }
        recordActivity()
        guard let current = selectedItem,
              let idx = filteredItems.firstIndex(where: { $0.id == current.id })
        else {
            selectedItem = delta >= 0 ? filteredItems.first : filteredItems.last
            return
        }
        let nextIdx = max(0, min(filteredItems.count - 1, idx + delta))
        selectedItem = filteredItems[nextIdx]
    }

    func setFilter(_ filter: BitwardenFilter) {
        activeFilter = filter
        recordActivity()
    }

    func isRevealed(_ item: BitwardenItem) -> Bool {
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            return false
        }
        return revealedItemIDs.contains(item.id)
    }

    func toggleRevealSecrets(for item: BitwardenItem) {
        recordActivity()
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .revealSecrets)
            return
        }
        if revealedItemIDs.contains(item.id) {
            revealedItemIDs.remove(item.id)
        } else {
            revealedItemIDs.insert(item.id)
        }
    }

    // MARK: - Reprompt Verification

    func submitReprompt(vaultPassword: String) -> Bool {
        guard let req = pendingReprompt else { return false }
        guard verifyVaultPassword(vaultPassword) else {
            return false
        }
        repromptAuthorizedIDs.insert(req.itemID)
        pendingReprompt = nil
        if let item = items.first(where: { $0.id == req.itemID }) {
            performAuthorizedAction(req.action, on: item)
        }
        return true
    }

    func cancelReprompt() {
        pendingReprompt = nil
    }

    private func verifyVaultPassword(_ candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        if let activePwd = sessionVaultPassword, !activePwd.isEmpty {
            return TOTPCrypto.constantTimeEqual(Data(candidate.utf8), Data(activePwd.utf8))
        }
        let cleanEmail = (unlockedEmail ?? email).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let derived = try? BitwardenCrypto.deriveAccountKey(
            password: candidate, email: cleanEmail, kdf: loadCachedKdfConfig()),
              let stretched = try? BitwardenCrypto.stretchAccountKey(derived),
              let existing = stretchedKey
        else { return false }
        let a = existing.encKey.withUnsafeBytes { Data($0) }
        let b = stretched.encKey.withUnsafeBytes { Data($0) }
        return TOTPCrypto.constantTimeEqual(a, b)
    }

    private func performAuthorizedAction(_ action: PendingReprompt.Action, on item: BitwardenItem) {
        switch action {
        case .revealSecrets:
            revealedItemIDs.insert(item.id)
        case .autofill:
            requestAutofill(for: item)
        case .autoType(let pressReturn):
            requestAutoType(for: item, pressReturn: pressReturn)
        case .copyPassword:
            if resumeOnReopen { resumedItem = item }
            copySecretToPasteboard(item.password, label: String(localized: "Password"))
        case .copyTotp:
            copyTotpCode(for: item, bypassReprompt: true)
        case .copyCardNumber:
            if resumeOnReopen { resumedItem = item }
            copySecretToPasteboard(item.card?.number ?? "", label: String(localized: "Card Number"))
        case .copyCardCode:
            if resumeOnReopen { resumedItem = item }
            copySecretToPasteboard(item.card?.code ?? "", label: String(localized: "Security Code"))
        case .copySSHPrivateKey:
            if resumeOnReopen { resumedItem = item }
            copySecretToPasteboard(item.sshKey?.privateKey ?? "", label: String(localized: "SSH Private Key"))
        case .downloadAttachment(let attachmentID):
            if let attachment = item.attachments.first(where: { $0.id == attachmentID }) {
                Task { await self.saveAttachment(attachment, for: item) }
            }
        case .copyCustomField(let index):
            if item.fields.indices.contains(index) {
                let field = item.fields[index]
                if resumeOnReopen { resumedItem = item }
                copySecretToPasteboard(field.value, label: field.name)
            }
        case .editItem:
            openEditor(for: item, bypassReprompt: true)
        case .addSite(let site, let revision):
            editAddingSite(site, id: item.id, revision: revision)
        }
    }

    // MARK: - Copy Actions

    func copyUsername(for item: BitwardenItem) {
        let value: String
        if item.type == .identity, let identity = item.identity {
            let candidate = identity.username.isEmpty ? identity.email : identity.username
            value = candidate.isEmpty ? item.username : candidate
        } else {
            value = item.username
        }
        guard !value.isEmpty else { return }
        if resumeOnReopen { resumedItem = item }
        writeToPasteboard(value, conceal: false)
        recordActivity()
        onHidePalette?()
        onShowMessage?(String(localized: "Copied username"))
    }

    var isPickingLogin: Bool { autofillPicker != nil && resumedItem == nil }

    func shouldFill(_ item: BitwardenItem) -> Bool {
        guard let destination = autofillPicker?.destination else { return false }
        return matchesAutofill(item, at: destination)
    }

    func activateSuggestion(_ item: BitwardenItem) {
        enforceAutoLockDeadlineIfNeeded()
        guard isPickingLogin, isUnlocked, !isFormActive, pendingReprompt == nil,
              let live = filteredItems.first(where: { $0.id == item.id }),
              live.serverRevision == item.serverRevision, live.type == .login, !live.isInTrash else { return }
        selectItem(live)
        if shouldFill(live) {
            requestAutofill(for: live)
        } else {
            resumedItem = live
        }
    }

    func canAddSite(to item: BitwardenItem) -> Bool {
        guard canWrite, item.type == .login, !item.isInTrash, !shouldFill(item),
              let site = autofillPicker?.webOrigin else { return false }
        // Never override a narrower or disabled match rule for an existing origin.
        return !item.uris.contains { saved in
            guard let url = URL(string: saved.uri.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
            return AutofillDestination.origin(url) == site
        }
    }

    func editAddingSite(_ site: String, id: String, revision: String?) {
        enforceAutoLockDeadlineIfNeeded()
        guard !isFormActive, pendingReprompt == nil, autofillPicker?.webOrigin == site,
              resumedItem?.id == id, let item = items.first(where: { $0.id == id }),
              item.serverRevision == revision, canAddSite(to: item) else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(id) {
            pendingReprompt = PendingReprompt(itemID: id, itemName: item.name, action: .addSite(site, revision))
            return
        }
        openEditor(for: item)
        guard var draft = editorDraft, draft.itemID == id else { return }
        draft.urisText += (draft.urisText.isEmpty ? "" : "\n") + site
        draft.uriMatches[site] = 1
        editorDraft = draft
    }

    func requestAutofill(for item: BitwardenItem) {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isFormActive, pendingReprompt == nil, current(item),
              item.type == .login, !item.isInTrash, !item.password.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(itemID: item.id, itemName: item.name, action: .autofill)
            return
        }
        onAutofill?(item.id, item.serverRevision, session.generation)
    }

    func requestAutoType(for item: BitwardenItem, pressReturn: Bool = false) {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isFormActive, pendingReprompt == nil, current(item),
              item.type == .login, !item.isInTrash, !item.password.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .autoType(pressReturn: pressReturn))
            return
        }
        onAutoType?(item.id, item.serverRevision, session.generation, pressReturn)
    }

    func copySSHPublicKey(for item: BitwardenItem) {
        guard let publicKey = item.sshKey?.publicKey, !publicKey.isEmpty else { return }
        copyPlainValue(publicKey, label: String(localized: "SSH Public Key"))
    }

    func copySSHFingerprint(for item: BitwardenItem) {
        guard let fingerprint = item.sshKey?.keyFingerprint, !fingerprint.isEmpty else { return }
        copyPlainValue(fingerprint, label: String(localized: "SSH Key Fingerprint"))
    }

    func copySSHPrivateKey(for item: BitwardenItem) {
        guard let privateKey = item.sshKey?.privateKey, !privateKey.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copySSHPrivateKey)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(privateKey, label: String(localized: "SSH Private Key"))
    }

    func downloadAttachment(
        _ attachment: BitwardenAttachment,
        for item: BitwardenItem
    ) async -> Result<(fileName: String, data: Data), Error> {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isOfflineSession, current(item) else {
            return .failure(BitwardenError.serverError(String(localized: "Reconnect online to download attachments.")))
        }
        guard let safeName = BitwardenAttachmentPolicy.sanitizedFileName(attachment.fileName) else {
            return .failure(BitwardenError.serverError(String(localized: "Attachment filename is unsafe.")))
        }
        if let size = attachment.size, !BitwardenAttachmentPolicy.isWithinSizeLimit(size) {
            return .failure(BitwardenError.serverError(String(localized: "Attachment exceeds the maximum allowed size.")))
        }
        guard let endpoints = resolvedEndpoints else {
            return .failure(BitwardenError.invalidServerURL)
        }
        guard let baseKeys = encryptionKeys(forOrganizationID: item.organizationId) else {
            return .failure(BitwardenError.cryptoFailed("Vault encryption keys are unavailable."))
        }
        let cipherKeys: BitwardenCrypto.SymmetricKeyPair
        if let encCipherKey = item.encryptedKey, !encCipherKey.isEmpty {
            guard let unwrapped = try? BitwardenCrypto.unwrapSymmetricKey(
                protectedKey: encCipherKey, stretchedKey: baseKeys)
            else {
                return .failure(BitwardenError.cryptoFailed("Could not unwrap cipher key for attachment."))
            }
            cipherKeys = unwrapped
        } else {
            cipherKeys = baseKeys
        }
        let ticket = session.generation
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return .failure(BitwardenError.sessionExpired) }
            let meta = try await apiClient.fetchAttachmentMetadata(
                cipherID: item.id, attachmentID: attachment.id,
                accessToken: token, endpoints: endpoints)
            guard session.accepts(ticket) else { return .failure(BitwardenError.sessionExpired) }
            if let metaSize = meta.size, !BitwardenAttachmentPolicy.isWithinSizeLimit(metaSize) {
                return .failure(BitwardenError.serverError(String(localized: "Attachment exceeds the maximum allowed size.")))
            }
            guard let encryptedKey = meta.key ?? attachment.key, !encryptedKey.isEmpty else {
                return .failure(BitwardenError.cryptoFailed("Missing encrypted Bitwarden attachment key."))
            }
            guard let downloadURL = meta.url ?? attachment.url, !downloadURL.isEmpty else {
                return .failure(BitwardenError.serverError(String(localized: "Attachment download URL is missing.")))
            }
            let encryptedBytes = try await apiClient.downloadAttachmentData(
                from: downloadURL, accessToken: token, endpoints: endpoints)
            guard session.accepts(ticket) else { return .failure(BitwardenError.sessionExpired) }
            let plaintext = try BitwardenCrypto.decryptAttachmentData(
                encryptedBytes, encryptedAttachmentKey: encryptedKey, cipherKeys: cipherKeys)
            recordActivity()
            return .success((safeName, plaintext))
        } catch {
            return .failure(error)
        }
    }

    func saveAttachment(_ attachment: BitwardenAttachment, for item: BitwardenItem) async {
        enforceAutoLockDeadlineIfNeeded()
        guard isUnlocked, !isOfflineSession, current(item) else {
            onShowError?(String(localized: "Reconnect online to download attachments."))
            return
        }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .downloadAttachment(attachment.id))
            return
        }
        guard let safeName = BitwardenAttachmentPolicy.sanitizedFileName(attachment.fileName) else {
            onShowError?(String(localized: "Attachment filename is unsafe."))
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        let result = await downloadAttachment(attachment, for: item)
        switch result {
        case .success(let payload):
            var mutableData = payload.data
            defer {
                mutableData.resetBytes(in: mutableData.startIndex..<mutableData.endIndex)
            }
            do {
                try BitwardenAttachmentPolicy.writeSecureFile(mutableData, to: destinationURL)
                onShowMessage?(String(localized: "Saved attachment"))
            } catch {
                onShowError?(error.localizedDescription)
            }
        case .failure(let error):
            onShowError?(error.localizedDescription)
        }
    }

    func authorizedLogin(id: String, revision: String?, generation: UUID,
                         destination: AutofillDestination) -> BitwardenItem? {
        enforceAutoLockDeadlineIfNeeded()
        guard session.accepts(generation), isUnlocked, !isFormActive, pendingReprompt == nil,
              let item = items.first(where: { $0.id == id }), item.serverRevision == revision,
              !item.reprompt || repromptAuthorizedIDs.contains(item.id),
              matchesAutofill(item, at: destination) else { return nil }
        return item
    }

    func matchesAutofill(_ item: BitwardenItem, at destination: AutofillDestination) -> Bool {
        !item.isInTrash && item.type == .login && !item.password.isEmpty
            && item.uris.contains { destination.accepts($0.uri, match: $0.match) }
    }

    func copyPassword(for item: BitwardenItem) {
        guard !item.password.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyPassword)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(item.password, label: String(localized: "Password"))
    }

    func copyTotpCode(for item: BitwardenItem, bypassReprompt: Bool = false) {
        guard let config = item.totpConfig else { return }
        if !bypassReprompt, item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyTotp)
            return
        }
        let token = KdbxTotpParser.tokenInfo(for: config, at: Date())
        guard !token.currentCode.isEmpty else { return }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(token.currentCode, label: String(localized: "2FA Code"))
    }

    func copyCardNumber(for item: BitwardenItem) {
        guard let number = item.card?.number, !number.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyCardNumber)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(number, label: String(localized: "Card Number"))
    }

    func copyCardCode(for item: BitwardenItem) {
        guard let code = item.card?.code, !code.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyCardCode)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(code, label: String(localized: "Security Code"))
    }

    func copyCustomField(item: BitwardenItem, index: Int) {
        guard item.fields.indices.contains(index) else { return }
        let field = item.fields[index]
        guard !field.value.isEmpty else { return }
        if field.isProtected && item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .copyCustomField(index))
            return
        }
        if resumeOnReopen { resumedItem = item }
        if field.isProtected {
            copySecretToPasteboard(field.value, label: field.name)
        } else {
            writeToPasteboard(field.value, conceal: false)
            recordActivity()
            onHidePalette?()
            onShowMessage?(String(localized: "Copied \(field.name)"))
        }
    }

    func copyPlainValue(_ value: String, label: String) {
        guard !value.isEmpty else { return }
        if resumeOnReopen, let current = resumedItem ?? selectedItem {
            resumedItem = current
        }
        writeToPasteboard(value, conceal: false)
        recordActivity()
        onHidePalette?()
        onShowMessage?(String(localized: "Copied \(label)"))
    }

    func copySensitiveIdentityValue(_ value: String, label: String, item: BitwardenItem) {
        guard !value.isEmpty else { return }
        if item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .revealSecrets)
            return
        }
        if resumeOnReopen { resumedItem = item }
        copySecretToPasteboard(value, label: label)
    }

    func openPrimaryURL(for item: BitwardenItem) {
        guard let raw = item.uris.first?.uri.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return }
        let normalized = raw.contains("://") ? raw : "https://\(raw)"
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return }
        if resumeOnReopen { resumedItem = item }
        recordActivity()
        NSWorkspace.shared.open(url)
        onHidePalette?()
    }

    func applyFilters(preserveSelection: Bool = false) {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if let picker = autofillPicker, query.isEmpty {
            // Detection has no rows yet. Once verified, sort only the site's matches.
            var matches = picker.results(items, query: query) { matchesAutofill($0, at: $1) }
            matches.sort(by: order.precedes)
            publishResults(matches, preserveSelection: false)
            return
        }
        var list = items.filter { item in
            if autofillPicker != nil {
                return item.type == .login && !item.isInTrash
            }
            switch activeFilter {
            case .all:
                return !item.isInTrash
            case .favorites:
                return !item.isInTrash && item.favorite
            case .totp:
                return !item.isInTrash && item.totpConfig != nil
            case .logins:
                return !item.isInTrash && item.type == .login
            case .notes:
                return !item.isInTrash && item.type == .secureNote
            case .cards:
                return !item.isInTrash && item.type == .card
            case .identities:
                return !item.isInTrash && item.type == .identity
            case .sshKeys:
                return !item.isInTrash && item.type == .sshKey
            case .folder(let id, _):
                return !item.isInTrash && item.folderId == id
            case .collection(let id, _):
                return !item.isInTrash && item.collectionIds.contains(id)
            case .organization(let id, _):
                return !item.isInTrash && item.organizationId == id
            case .trash:
                return item.isInTrash
            }
        }

        if !query.isEmpty {
            let search = BitwardenQuery(query)
            list = list.filter(search.matches)
        }

        list.sort(by: order.precedes)
        if let autofillPicker {
            list = autofillPicker.results(list, query: query) { matchesAutofill($0, at: $1) }
        }
        publishResults(list, preserveSelection: autofillPicker == nil || preserveSelection)
    }

    private func publishResults(_ list: [BitwardenItem], preserveSelection: Bool) {
        filteredItems = list
        if preserveSelection, let sel = selectedItem, let match = list.first(where: { $0.id == sel.id }) {
            selectedItem = match
        } else {
            selectedItem = list.first
        }
        if let id = resumedItem?.id { resumedItem = items.first { $0.id == id && !$0.isInTrash } }
    }
}
