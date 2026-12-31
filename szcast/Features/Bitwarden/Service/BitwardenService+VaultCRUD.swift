import Foundation

extension BitwardenService {
    // MARK: - CRUD & Folders

    func beginCreateItem(defaultType: BitwardenItem.ItemType = .login) {
        guard canWrite else { return }
        setRenamingFolder(nil)
        var defaultFolder: String?
        var defaultOrgID: String?
        var defaultCollectionIDs: [String] = []
        switch activeFilter {
        case .folder(let fid, _):
            defaultFolder = fid
        case .organization(let orgID, _):
            if organizationKeys[orgID] != nil {
                defaultOrgID = orgID
            }
        case .collection(let colID, _):
            if let col = collections.first(where: { $0.id == colID }),
               organizationKeys[col.organizationId] != nil
            {
                defaultOrgID = col.organizationId
                defaultCollectionIDs = [colID]
            }
        default:
            break
        }
        let resolvedType: BitwardenItem.ItemType
        switch activeFilter {
        case .notes: resolvedType = .secureNote
        case .cards: resolvedType = .card
        case .identities: resolvedType = .identity
        default: resolvedType = defaultType
        }
        editorDraft = BitwardenItemDraft(
            organizationId: defaultOrgID,
            folderId: defaultFolder,
            collectionIds: defaultCollectionIDs,
            type: resolvedType)
        activeFormMode = .createItem
        recordActivity()
    }

    func openEditor(for item: BitwardenItem, bypassReprompt: Bool = false) {
        guard canWrite, current(item) else { return }
        setRenamingFolder(nil)
        if !bypassReprompt, item.reprompt && !repromptAuthorizedIDs.contains(item.id) {
            pendingReprompt = PendingReprompt(
                itemID: item.id, itemName: item.name, action: .editItem)
            return
        }
        editorDraft = BitwardenItemDraft(
            itemID: item.id,
            serverRevision: item.serverRevision,
            organizationId: item.organizationId,
            folderId: item.folderId,
            collectionIds: item.collectionIds,
            type: item.type,
            name: item.name,
            username: item.username,
            password: item.password,
            urisText: item.uris.map(\.uri).joined(separator: "\n"),
            uriMatches: Dictionary(
                item.uris.compactMap { uri in uri.match.map { (uri.uri, $0) } },
                uniquingKeysWith: { first, _ in first }),
            totpInput: item.totpRaw,
            notes: item.notes,
            card: item.card ?? .init(),
            identity: item.identity ?? .init(),
            sshKey: item.sshKey ?? .init(),
            fields: item.fields.map {
                BitwardenItemDraft.CustomFieldDraft(name: $0.name, value: $0.value, type: $0.type)
            },
            favorite: item.favorite,
            reprompt: item.reprompt,
            preservedRawData: item.preservedRawData)
        activeFormMode = .editItem(item.id)
        recordActivity()
    }

    func cancelForm() {
        guard !isSaving else { return }
        setRenamingFolder(nil)
        activeFormMode = .none
        editorDraft = nil
        errorMessage = nil
    }

    func current(_ item: BitwardenItem) -> Bool {
        items.contains { $0.id == item.id && $0.serverRevision == item.serverRevision && $0.isInTrash == item.isInTrash }
    }

    private func changedElsewhere() -> Bool {
        errorMessage = String(localized: "This item changed. Sync, then reopen it before editing.")
        if let errorMessage { onShowError?(errorMessage) }
        return false
    }

    private func finishWrite(_ ticket: UUID) async -> Bool {
        guard session.accepts(ticket) else { return false }
        let refreshed = await refresh(silent: true)
        guard session.accepts(ticket) else { return false }
        if !refreshed {
            setNeedsRefresh(true)
            onShowError?(String(localized: "Saved on the server. Sync again to refresh this view."))
        }
        return true
    }

    func saveDraft() async -> Bool {
        guard let draft = editorDraft else { return false }
        guard canWrite else { return false }
        let existingItem: BitwardenItem?
        if let id = draft.itemID {
            guard let live = items.first(where: { $0.id == id }), !live.isInTrash,
                live.serverRevision == draft.serverRevision else { return changedElsewhere() }
            existingItem = live
        } else {
            existingItem = nil
        }
        let ticket = session.generation
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = String(localized: "Item name is required.")
            return false
        }
        guard let endpoints = resolvedEndpoints else {
            errorMessage = BitwardenError.invalidServerURL.errorDescription
            return false
        }
        let normalizedOrgID = draft.organizationId.flatMap { $0.isEmpty ? nil : $0 }
        let existingOrgID = existingItem?.organizationId.flatMap { $0.isEmpty ? nil : $0 }
        if existingItem != nil && normalizedOrgID != existingOrgID {
            errorMessage = String(localized: "Moving an existing item between organizations isn't supported yet.")
            return false
        }
        let sanitizedCollections = BitwardenAssignmentPolicy.sanitizedCollectionIDs(
            draft.collectionIds,
            organizationID: normalizedOrgID,
            availableCollections: collections,
            existingCollectionIDs: existingItem?.collectionIds ?? [])
        let keys = encryptionKeys(forOrganizationID: normalizedOrgID)
        if let validationError = BitwardenAssignmentPolicy.validate(
            draftOrganizationID: normalizedOrgID,
            existingOrganizationID: existingOrgID,
            collectionIDs: sanitizedCollections,
            hasOrganizationKey: keys != nil,
            existingCollectionIDs: existingItem?.collectionIds ?? []
        ) {
            switch validationError {
            case .organizationChangeUnsupported:
                errorMessage = String(localized: "Moving an existing item between organizations isn't supported yet.")
            case .missingOrganizationKey:
                errorMessage = String(localized: "Organization encryption key is unavailable.")
            case .collectionRequired:
                errorMessage = String(localized: "Select at least one collection for an organization item.")
            }
            return false
        }
        guard let keys else {
            errorMessage = BitwardenError.cryptoFailed("Vault encryption keys are unavailable.").errorDescription
            return false
        }

        isSaving = true
        defer { isSaving = false }
        errorMessage = nil

        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            var cleanDraft = draft
            cleanDraft.name = trimmedName
            cleanDraft.organizationId = normalizedOrgID
            cleanDraft.collectionIds = sanitizedCollections
            let payload = try BitwardenCipherCodec.encodeCipherRequest(draft: cleanDraft, keys: keys)

            let responseDict: [String: Any]
            if let existingID = draft.itemID {
                responseDict = try await apiClient.updateCipher(
                    id: existingID, payload: payload, accessToken: token, endpoints: endpoints)
                if normalizedOrgID != nil,
                   Set(sanitizedCollections) != Set(existingItem?.collectionIds ?? [])
                {
                    do {
                        try await apiClient.updateCipherCollections(
                            id: existingID,
                            collectionIDs: sanitizedCollections,
                            accessToken: token,
                            endpoints: endpoints)
                    } catch {
                        setNeedsRefresh(true)
                        throw error
                    }
                }
            } else {
                responseDict = try await apiClient.createCipher(
                    payload,
                    organizationID: normalizedOrgID,
                    collectionIDs: sanitizedCollections,
                    accessToken: token,
                    endpoints: endpoints)
            }

            let createdOrUpdatedID = (responseDict["id"] as? String)
                ?? (responseDict["Id"] as? String)
                ?? draft.itemID

            guard await finishWrite(ticket) else { return false }
            if let targetID = createdOrUpdatedID {
                let updated = items.first { $0.id == targetID }
                selectedItem = updated
                if resumeOnReopen { resumedItem = updated }
            }
            activeFormMode = .none
            editorDraft = nil
            onShowMessage?(
                draft.itemID == nil
                    ? String(localized: "Bitwarden item created")
                    : String(localized: "Bitwarden item updated"))
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            errorMessage = error.localizedDescription
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func toggleFavorite(for item: BitwardenItem) async -> Bool {
        guard canWrite, !item.isInTrash, current(item) else { return false }
        let ticket = session.generation
        isSaving = true
        defer { isSaving = false }
        let draft = BitwardenItemDraft(
            itemID: item.id,
            serverRevision: item.serverRevision,
            organizationId: item.organizationId,
            folderId: item.folderId,
            collectionIds: item.collectionIds,
            type: item.type,
            name: item.name,
            username: item.username,
            password: item.password,
            urisText: item.uris.map(\.uri).joined(separator: "\n"),
            uriMatches: Dictionary(
                item.uris.compactMap { uri in uri.match.map { (uri.uri, $0) } },
                uniquingKeysWith: { first, _ in first }),
            totpInput: item.totpRaw,
            notes: item.notes,
            card: item.card ?? .init(),
            identity: item.identity ?? .init(),
            sshKey: item.sshKey ?? .init(),
            fields: item.fields.map {
                BitwardenItemDraft.CustomFieldDraft(name: $0.name, value: $0.value, type: $0.type)
            },
            favorite: !item.favorite,
            reprompt: item.reprompt,
            preservedRawData: item.preservedRawData)
        guard let endpoints = resolvedEndpoints,
              let keys = encryptionKeys(forOrganizationID: draft.organizationId)
        else { return false }

        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            let payload = try BitwardenCipherCodec.encodeCipherRequest(draft: draft, keys: keys)
            _ = try await apiClient.updateCipher(
                id: item.id, payload: payload, accessToken: token, endpoints: endpoints)
            guard await finishWrite(ticket) else { return false }
            selectedItem = items.first { $0.id == item.id }
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func deleteItem(_ item: BitwardenItem) async -> Bool {
        guard let endpoints = resolvedEndpoints else { return false }
        guard canWrite, current(item) else { return false }
        let ticket = session.generation
        if item.isInTrash {
            guard let onConfirm else { return false }
            let confirmed = await onConfirm(
                String(localized: "Delete Permanently?"),
                String(localized: "Permanently delete \"\(item.name)\"? This cannot be undone."),
                String(localized: "Delete"))
            guard confirmed, session.accepts(ticket), canWrite, current(item) else { return false }
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            if item.isInTrash {
                try await apiClient.deleteCipherPermanently(
                    id: item.id, accessToken: token, endpoints: endpoints)
            } else {
                try await apiClient.softDeleteCipher(
                    id: item.id, accessToken: token, endpoints: endpoints)
            }
            guard await finishWrite(ticket) else { return false }
            if resumedItem?.id == item.id {
                resumedItem = nil
            }
            onShowMessage?(
                item.isInTrash
                    ? String(localized: "Item permanently deleted")
                    : String(localized: "Moved to Trash"))
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            errorMessage = error.localizedDescription
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func restoreItem(_ item: BitwardenItem) async -> Bool {
        guard canWrite, item.isInTrash, current(item) else { return false }
        let ticket = session.generation
        guard let endpoints = resolvedEndpoints else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            try await apiClient.restoreCipher(id: item.id, accessToken: token, endpoints: endpoints)
            guard await finishWrite(ticket) else { return false }
            selectedItem = items.first { $0.id == item.id }
            onShowMessage?(String(localized: "Restored item"))
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func beginCreateFolder(renaming folder: BitwardenFolder? = nil) {
        guard canWrite else { return }
        setRenamingFolder(folder)
        activeFormMode = .createFolder
        recordActivity()
    }

    func createFolder(name: String) async -> Bool {
        guard canWrite else { return false }
        let ticket = session.generation
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let keys = userKeys,
              let endpoints = resolvedEndpoints
        else { return false }

        isSaving = true
        defer { isSaving = false }
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return false }
            guard let encName = try BitwardenCrypto.encryptEncString(trimmed, keys: keys) else {
                return false
            }
            let createdID: String?
            let renaming = renamingFolder
            if let folder = renaming {
                guard folders.contains(folder) else { return false }
                try await apiClient.renameFolder(
                    id: folder.id, encryptedName: encName, accessToken: token, endpoints: endpoints)
                createdID = folder.id
            } else {
                createdID = try await apiClient.createFolder(
                    encryptedName: encName, accessToken: token, endpoints: endpoints)
            }
            guard await finishWrite(ticket) else { return false }
            activeFormMode = .none
            setRenamingFolder(nil)
            if let createdID,
               let folder = folders.first(where: { $0.id == createdID })
            {
                activeFilter = .folder(folder.id, folder.name)
            }
            onShowMessage?(renaming == nil ? String(localized: "Folder created") : String(localized: "Folder renamed"))
            return true
        } catch {
            guard session.accepts(ticket) else { return false }
            errorMessage = error.localizedDescription
            onShowError?(error.localizedDescription)
            return false
        }
    }

    func deleteFolder(_ folder: BitwardenFolder) async {
        guard canWrite, folders.contains(folder), let onConfirm, let endpoints = resolvedEndpoints else { return }
        let ticket = session.generation
        guard await onConfirm(
            String(localized: "Delete folder?"),
            String(localized: "Items in “\(folder.name)” will be kept without a folder."),
            String(localized: "Delete")), session.accepts(ticket), canWrite, folders.contains(folder) else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let token = try await ensureAccessToken(endpoints: endpoints)
            guard session.accepts(ticket) else { return }
            try await apiClient.deleteFolder(id: folder.id, accessToken: token, endpoints: endpoints)
            guard await finishWrite(ticket) else { return }
            if case .folder(let id, _) = activeFilter, id == folder.id { activeFilter = .all }
        } catch {
            guard session.accepts(ticket) else { return }
            onShowError?(error.localizedDescription)
        }
    }
}
