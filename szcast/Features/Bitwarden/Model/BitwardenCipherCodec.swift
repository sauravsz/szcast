import Foundation

/// Decodes Bitwarden `/api/sync` payloads and encodes encrypted cipher/folder requests.
enum BitwardenCipherCodec {
    struct DecodedSync: Sendable {
        let email: String
        let userKeys: BitwardenCrypto.SymmetricKeyPair
        let organizationKeys: [String: BitwardenCrypto.SymmetricKeyPair]
        let folders: [BitwardenFolder]
        let collections: [BitwardenCollection]
        let items: [BitwardenItem]
        var organizationNames: [String: String] = [:]
    }

    static func decodeSync(
        data: Data,
        stretchedKey: BitwardenCrypto.SymmetricKeyPair
    ) throws -> DecodedSync {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BitwardenError.cryptoFailed("Invalid Bitwarden sync JSON.")
        }
        guard let profile = stringDict(root, key: "profile") ?? stringDict(root, key: "Profile"),
              let protectedSymKey = stringValue(profile, keys: ["key", "Key"])
        else {
            throw BitwardenError.cryptoFailed("Missing Bitwarden profile symmetric key.")
        }

        let userKeys = try BitwardenCrypto.unwrapSymmetricKey(
            protectedKey: protectedSymKey,
            stretchedKey: stretchedKey)
        let email = stringValue(profile, keys: ["email", "Email"]) ?? ""

        // Unwrap RSA private key + organization keys if present
        var orgKeys: [String: BitwardenCrypto.SymmetricKeyPair] = [:]
        var organizationNames: [String: String] = [:]
        if let encryptedPrivateKey = stringValue(profile, keys: ["privateKey", "PrivateKey"]),
           !encryptedPrivateKey.isEmpty,
           let rsaPrivateKey = try? BitwardenCrypto.unwrapRSAPrivateKey(
               encryptedPrivateKey: encryptedPrivateKey, userKeys: userKeys)
        {
            let orgs = dictArray(profile, keys: ["organizations", "Organizations"])
            for org in orgs {
                if let orgId = stringValue(org, keys: ["id", "Id"]),
                   let encOrgKey = stringValue(org, keys: ["key", "Key"]),
                   let orgPair = try? BitwardenCrypto.unwrapOrganizationKey(
                       encryptedOrgKey: encOrgKey, privateKey: rsaPrivateKey)
                {
                    orgKeys[orgId] = orgPair
                    organizationNames[orgId] = stringValue(org, keys: ["name", "Name"]) ?? orgId
                }
            }
        }

        // Decode folders
        let rawFolders = dictArray(root, keys: ["folders", "Folders"])
        var folders: [BitwardenFolder] = []
        var folderMap: [String: String] = [:]
        for raw in rawFolders {
            guard let id = stringValue(raw, keys: ["id", "Id"]),
                  let encName = stringValue(raw, keys: ["name", "Name"]),
                  let name = try? BitwardenCrypto.decryptEncString(encName, keys: userKeys)
            else { continue }
            folders.append(BitwardenFolder(id: id, name: name))
            folderMap[id] = name
        }
        folders.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // Decode collections
        let rawCollections = dictArray(root, keys: ["collections", "Collections"])
        var collections: [BitwardenCollection] = []
        for raw in rawCollections {
            guard let id = stringValue(raw, keys: ["id", "Id"]),
                  let orgId = stringValue(raw, keys: ["organizationId", "OrganizationId"]),
                  let encName = stringValue(raw, keys: ["name", "Name"])
            else { continue }
            let keys = orgKeys[orgId] ?? userKeys
            let readOnly = (raw["readOnly"] as? Bool) ?? (raw["ReadOnly"] as? Bool) ?? false
            if let name = try? BitwardenCrypto.decryptEncString(encName, keys: keys) {
                collections.append(BitwardenCollection(
                    id: id, organizationId: orgId, name: name, readOnly: readOnly))
            }
        }

        // Decode ciphers
        let rawCiphers = dictArray(root, keys: ["ciphers", "Ciphers"])
        var items: [BitwardenItem] = []
        items.reserveCapacity(rawCiphers.count)
        for raw in rawCiphers {
            if let item = decodeCipher(
                raw, userKeys: userKeys, orgKeys: orgKeys, folderMap: folderMap)
            {
                items.append(item)
            }
        }
        items.sort {
            if $0.favorite != $1.favorite { return $0.favorite && !$1.favorite }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        return DecodedSync(
            email: email,
            userKeys: userKeys,
            organizationKeys: orgKeys,
            folders: folders,
            collections: collections,
            items: items, organizationNames: organizationNames)
    }

    static func decodeCipher(
        _ raw: [String: Any],
        userKeys: BitwardenCrypto.SymmetricKeyPair,
        orgKeys: [String: BitwardenCrypto.SymmetricKeyPair],
        folderMap: [String: String]
    ) -> BitwardenItem? {
        guard let id = stringValue(raw, keys: ["id", "Id"]),
              let typeInt = intValue(raw, keys: ["type", "Type"]),
              let itemType = BitwardenItem.ItemType(rawValue: typeInt)
        else { return nil }

        let orgId = stringValue(raw, keys: ["organizationId", "OrganizationId"])
        let keys: BitwardenCrypto.SymmetricKeyPair
        if let orgId, !orgId.isEmpty {
            guard let orgPair = orgKeys[orgId] else {
                // Org key not decrypted — skip undecipherable cipher safely.
                return nil
            }
            keys = orgPair
        } else {
            keys = userKeys
        }

        let rawCipherKey = stringValue(raw, keys: ["key", "Key"])
        let encryptedCipherKey = (rawCipherKey?.isEmpty == false) ? rawCipherKey : nil
        let cipherKeyOverride: BitwardenCrypto.SymmetricKeyPair
        if let perCipherEncKey = encryptedCipherKey,
           let unwrapped = try? BitwardenCrypto.unwrapSymmetricKey(
               protectedKey: perCipherEncKey, stretchedKey: keys)
        {
            cipherKeyOverride = unwrapped
        } else {
            cipherKeyOverride = keys
        }

        let name = (try? BitwardenCrypto.decryptEncString(
            stringValue(raw, keys: ["name", "Name"]), keys: cipherKeyOverride)) ?? ""
        let notes = (try? BitwardenCrypto.decryptEncString(
            stringValue(raw, keys: ["notes", "Notes"]), keys: cipherKeyOverride)) ?? ""
        let folderId = stringValue(raw, keys: ["folderId", "FolderId"])
        let folderName = folderId.flatMap { folderMap[$0] }
        let collectionIds = (raw["collectionIds"] as? [String])
            ?? (raw["CollectionIds"] as? [String]) ?? []
        let favorite = (raw["favorite"] as? Bool) ?? (raw["Favorite"] as? Bool) ?? false
        let repromptVal = intValue(raw, keys: ["reprompt", "Reprompt"]) ?? 0
        let deletedDate = parseDate(stringValue(raw, keys: ["deletedDate", "DeletedDate"]))
        let serverRevision = stringValue(raw, keys: ["revisionDate", "RevisionDate"])
        let revisionDate = parseDate(serverRevision)
        let creationDate = parseDate(stringValue(raw, keys: ["creationDate", "CreationDate"]))

        var username = ""
        var password = ""
        var uris: [BitwardenItem.URIItem] = []
        var totpRaw = ""
        var cardData: BitwardenItem.CardData?
        var identityData: BitwardenItem.IdentityData?
        var sshKeyData: BitwardenSSHKey?
        var passkeys: [BitwardenPasskeyMetadata] = []
        var attachments: [BitwardenAttachment] = []

        if let login = stringDict(raw, key: "login") ?? stringDict(raw, key: "Login") {
            username = (try? BitwardenCrypto.decryptEncString(
                stringValue(login, keys: ["username", "Username"]), keys: cipherKeyOverride)) ?? ""
            password = (try? BitwardenCrypto.decryptEncString(
                stringValue(login, keys: ["password", "Password"]), keys: cipherKeyOverride)) ?? ""
            totpRaw = (try? BitwardenCrypto.decryptEncString(
                stringValue(login, keys: ["totp", "Totp"]), keys: cipherKeyOverride)) ?? ""
            for uriObj in dictArray(login, keys: ["uris", "Uris"]) {
                if let uri = try? BitwardenCrypto.decryptEncString(
                    stringValue(uriObj, keys: ["uri", "Uri"]), keys: cipherKeyOverride),
                   !uri.isEmpty
                {
                    let match = intValue(uriObj, keys: ["match", "Match"])
                    uris.append(BitwardenItem.URIItem(uri: uri, match: match))
                }
            }
            for (index, credObj) in dictArray(login, keys: ["fido2Credentials", "Fido2Credentials"]).enumerated() {
                let credID = decodeEncOrPlain(credObj, ["credentialId", "CredentialId"], cipherKeyOverride)
                let rpId = decodeEncOrPlain(credObj, ["rpId", "RpId"], cipherKeyOverride)
                let rpName = decodeEncOrPlain(credObj, ["rpName", "RpName"], cipherKeyOverride)
                let userName = decodeEncOrPlain(credObj, ["userName", "UserName"], cipherKeyOverride)
                let displayName = decodeEncOrPlain(
                    credObj, ["userDisplayName", "UserDisplayName"], cipherKeyOverride)
                let created = parseDate(
                    decodeEncOrPlain(credObj, ["creationDate", "CreationDate"], cipherKeyOverride))
                let discoverable = parseBoolValue(
                    credObj, fieldKeys: ["discoverable", "Discoverable"], symKeys: cipherKeyOverride)
                passkeys.append(BitwardenPasskeyMetadata(
                    id: credID.isEmpty ? "passkey-\(index)" : credID,
                    credentialId: credID,
                    rpId: rpId,
                    rpName: rpName,
                    userName: userName,
                    userDisplayName: displayName,
                    creationDate: created,
                    discoverable: discoverable))
            }
        }

        if itemType == .card, let card = stringDict(raw, key: "card") ?? stringDict(raw, key: "Card") {
            cardData = BitwardenItem.CardData(
                cardholderName: dec(card, ["cardholderName", "CardholderName"], cipherKeyOverride),
                brand: dec(card, ["brand", "Brand"], cipherKeyOverride),
                number: dec(card, ["number", "Number"], cipherKeyOverride),
                expMonth: dec(card, ["expMonth", "ExpMonth"], cipherKeyOverride),
                expYear: dec(card, ["expYear", "ExpYear"], cipherKeyOverride),
                code: dec(card, ["code", "Code"], cipherKeyOverride))
        }

        if itemType == .identity,
           let identity = stringDict(raw, key: "identity") ?? stringDict(raw, key: "Identity")
        {
            identityData = BitwardenItem.IdentityData(
                title: dec(identity, ["title", "Title"], cipherKeyOverride),
                firstName: dec(identity, ["firstName", "FirstName"], cipherKeyOverride),
                middleName: dec(identity, ["middleName", "MiddleName"], cipherKeyOverride),
                lastName: dec(identity, ["lastName", "LastName"], cipherKeyOverride),
                username: dec(identity, ["username", "Username"], cipherKeyOverride),
                company: dec(identity, ["company", "Company"], cipherKeyOverride),
                email: dec(identity, ["email", "Email"], cipherKeyOverride),
                phone: dec(identity, ["phone", "Phone"], cipherKeyOverride),
                address1: dec(identity, ["address1", "Address1"], cipherKeyOverride),
                address2: dec(identity, ["address2", "Address2"], cipherKeyOverride),
                city: dec(identity, ["city", "City"], cipherKeyOverride),
                state: dec(identity, ["state", "State"], cipherKeyOverride),
                postalCode: dec(identity, ["postalCode", "PostalCode"], cipherKeyOverride),
                country: dec(identity, ["country", "Country"], cipherKeyOverride),
                ssn: dec(identity, ["ssn", "SSN"], cipherKeyOverride),
                passportNumber: dec(identity, ["passportNumber", "PassportNumber"], cipherKeyOverride),
                licenseNumber: dec(identity, ["licenseNumber", "LicenseNumber"], cipherKeyOverride))
        }

        if itemType == .sshKey,
           let sshObj = stringDict(raw, key: "sshKey") ?? stringDict(raw, key: "SSHKey")
        {
            sshKeyData = BitwardenSSHKey(
                privateKey: dec(sshObj, ["privateKey", "PrivateKey"], cipherKeyOverride),
                publicKey: dec(sshObj, ["publicKey", "PublicKey"], cipherKeyOverride),
                keyFingerprint: dec(sshObj, ["keyFingerprint", "KeyFingerprint"], cipherKeyOverride))
        }

        let rawAttachments = dictArray(raw, keys: ["attachments", "Attachments"])
        for attObj in rawAttachments {
            guard let attID = stringValue(attObj, keys: ["id", "Id"]), !attID.isEmpty else { continue }
            let rawName = stringValue(attObj, keys: ["fileName", "FileName"])
            let fileName = (try? BitwardenCrypto.decryptEncString(rawName, keys: cipherKeyOverride)) ?? ""
            let size = int64Value(attObj, keys: ["size", "Size"])
            let sizeName = stringValue(attObj, keys: ["sizeName", "SizeName"]) ?? ""
            let attKey = stringValue(attObj, keys: ["key", "Key"])
            let attURL = stringValue(attObj, keys: ["url", "Url"])
            attachments.append(BitwardenAttachment(
                id: attID, fileName: fileName, size: size, sizeName: sizeName, key: attKey, url: attURL))
        }

        var fields: [BitwardenItem.CustomField] = []
        for fieldObj in dictArray(raw, keys: ["fields", "Fields"]) {
            let fName = dec(fieldObj, ["name", "Name"], cipherKeyOverride)
            let fValue = dec(fieldObj, ["value", "Value"], cipherKeyOverride)
            let fTypeRaw = intValue(fieldObj, keys: ["type", "Type"]) ?? 0
            let fType = BitwardenItem.FieldType(rawValue: fTypeRaw) ?? .text
            if !fName.isEmpty || !fValue.isEmpty {
                fields.append(BitwardenItem.CustomField(name: fName, value: fValue, type: fType))
            }
        }

        let totpConfig = totpRaw.isEmpty ? nil : KdbxTotpParser.parseUserInput(totpRaw)
        var preserved: [String: Any] = [:]
        if let login = stringDict(raw, key: "login") ?? stringDict(raw, key: "Login"),
           let fido2 = login["fido2Credentials"] ?? login["Fido2Credentials"]
        {
            preserved["fido2Credentials"] = fido2
        }
        if !rawAttachments.isEmpty {
            preserved["attachments"] = rawAttachments
        }
        if let sshObj = stringDict(raw, key: "sshKey") ?? stringDict(raw, key: "SSHKey") {
            preserved["sshKey"] = sshObj
        }
        if let pwHistory = raw["passwordHistory"] ?? raw["PasswordHistory"] {
            preserved["passwordHistory"] = pwHistory
        }
        let preservedRawData = preserved.isEmpty
            ? nil
            : (try? JSONSerialization.data(withJSONObject: preserved))

        return BitwardenItem(
            id: id,
            organizationId: orgId,
            folderId: folderId,
            folderName: folderName,
            collectionIds: collectionIds,
            type: itemType,
            name: name.isEmpty ? String(localized: "Untitled") : name,
            username: username,
            password: password,
            uris: uris,
            totpRaw: totpRaw,
            totpConfig: totpConfig,
            notes: notes,
            card: cardData,
            identity: identityData,
            fields: fields,
            favorite: favorite,
            reprompt: repromptVal > 0,
            deletedDate: deletedDate,
            revisionDate: revisionDate,
            creationDate: creationDate,
            preservedRawData: preservedRawData,
            hasPasskey: !passkeys.isEmpty || (preserved["fido2Credentials"] as? [Any])?.isEmpty == false,
            serverRevision: serverRevision,
            sshKey: sshKeyData,
            attachments: attachments,
            passkeys: passkeys,
            encryptedKey: encryptedCipherKey)
    }

    static func encodeCipherRequest(
        draft: BitwardenItemDraft,
        keys: BitwardenCrypto.SymmetricKeyPair
    ) throws -> [String: Any] {
        var payload: [String: Any] = [
            "type": draft.type.rawValue,
            "name": try BitwardenCrypto.encryptEncString(draft.name, keys: keys) ?? "",
            "favorite": draft.favorite,
            "reprompt": draft.reprompt ? 1 : 0
        ]
        if draft.itemID != nil, let revision = draft.serverRevision {
            payload["lastKnownRevisionDate"] = revision
        }
        if let folderId = draft.folderId, !folderId.isEmpty {
            payload["folderId"] = folderId
        } else {
            payload["folderId"] = NSNull()
        }
        if let orgId = draft.organizationId, !orgId.isEmpty {
            payload["organizationId"] = orgId
            if !draft.collectionIds.isEmpty {
                payload["collectionIds"] = draft.collectionIds
            }
        }
        let cleanNotes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanNotes.isEmpty {
            payload["notes"] = try BitwardenCrypto.encryptEncString(draft.notes, keys: keys) ?? NSNull()
        } else {
            payload["notes"] = NSNull()
        }

        switch draft.type {
        case .login:
            let uriLines = draft.urisText
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let encodedURIs: [[String: Any]] = try uriLines.map { line in
                [
                    "uri": try BitwardenCrypto.encryptEncString(line, keys: keys) ?? "",
                    "match": draft.uriMatches[line].map { $0 as Any } ?? NSNull()
                ]
            }
            var loginDict: [String: Any] = [
                "username": try BitwardenCrypto.encryptEncString(nonEmpty(draft.username), keys: keys) ?? NSNull(),
                "password": try BitwardenCrypto.encryptEncString(nonEmpty(draft.password), keys: keys) ?? NSNull(),
                "totp": try BitwardenCrypto.encryptEncString(nonEmpty(draft.totpInput), keys: keys) ?? NSNull(),
                "uris": encodedURIs
            ]
            if let data = draft.preservedRawData,
               let preserved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let fido2 = preserved["fido2Credentials"]
            {
                loginDict["fido2Credentials"] = fido2
            }
            payload["login"] = loginDict

        case .secureNote:
            payload["secureNote"] = ["type": 0]

        case .card:
            let c = draft.card
            payload["card"] = [
                "cardholderName": try BitwardenCrypto.encryptEncString(nonEmpty(c.cardholderName), keys: keys) ?? NSNull(),
                "brand": try BitwardenCrypto.encryptEncString(nonEmpty(c.brand), keys: keys) ?? NSNull(),
                "number": try BitwardenCrypto.encryptEncString(nonEmpty(c.number), keys: keys) ?? NSNull(),
                "expMonth": try BitwardenCrypto.encryptEncString(nonEmpty(c.expMonth), keys: keys) ?? NSNull(),
                "expYear": try BitwardenCrypto.encryptEncString(nonEmpty(c.expYear), keys: keys) ?? NSNull(),
                "code": try BitwardenCrypto.encryptEncString(nonEmpty(c.code), keys: keys) ?? NSNull()
            ] as [String: Any]

        case .identity:
            let i = draft.identity
            payload["identity"] = [
                "title": try BitwardenCrypto.encryptEncString(nonEmpty(i.title), keys: keys) ?? NSNull(),
                "firstName": try BitwardenCrypto.encryptEncString(nonEmpty(i.firstName), keys: keys) ?? NSNull(),
                "middleName": try BitwardenCrypto.encryptEncString(nonEmpty(i.middleName), keys: keys) ?? NSNull(),
                "lastName": try BitwardenCrypto.encryptEncString(nonEmpty(i.lastName), keys: keys) ?? NSNull(),
                "username": try BitwardenCrypto.encryptEncString(nonEmpty(i.username), keys: keys) ?? NSNull(),
                "company": try BitwardenCrypto.encryptEncString(nonEmpty(i.company), keys: keys) ?? NSNull(),
                "email": try BitwardenCrypto.encryptEncString(nonEmpty(i.email), keys: keys) ?? NSNull(),
                "phone": try BitwardenCrypto.encryptEncString(nonEmpty(i.phone), keys: keys) ?? NSNull(),
                "address1": try BitwardenCrypto.encryptEncString(nonEmpty(i.address1), keys: keys) ?? NSNull(),
                "address2": try BitwardenCrypto.encryptEncString(nonEmpty(i.address2), keys: keys) ?? NSNull(),
                "city": try BitwardenCrypto.encryptEncString(nonEmpty(i.city), keys: keys) ?? NSNull(),
                "state": try BitwardenCrypto.encryptEncString(nonEmpty(i.state), keys: keys) ?? NSNull(),
                "postalCode": try BitwardenCrypto.encryptEncString(nonEmpty(i.postalCode), keys: keys) ?? NSNull(),
                "country": try BitwardenCrypto.encryptEncString(nonEmpty(i.country), keys: keys) ?? NSNull(),
                "ssn": try BitwardenCrypto.encryptEncString(nonEmpty(i.ssn), keys: keys) ?? NSNull(),
                "passportNumber": try BitwardenCrypto.encryptEncString(nonEmpty(i.passportNumber), keys: keys) ?? NSNull(),
                "licenseNumber": try BitwardenCrypto.encryptEncString(nonEmpty(i.licenseNumber), keys: keys) ?? NSNull()
            ] as [String: Any]

        case .sshKey:
            var sshDict: [String: Any] = [:]
            if let data = draft.preservedRawData,
               let preserved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let rawSSH = preserved["sshKey"] as? [String: Any]
            {
                sshDict = rawSSH
            }
            if !draft.sshKey.isEmpty {
                sshDict["privateKey"] = try BitwardenCrypto.encryptEncString(
                    nonEmpty(draft.sshKey.privateKey), keys: keys) ?? NSNull()
                sshDict["publicKey"] = try BitwardenCrypto.encryptEncString(
                    nonEmpty(draft.sshKey.publicKey), keys: keys) ?? NSNull()
                sshDict["keyFingerprint"] = try BitwardenCrypto.encryptEncString(
                    nonEmpty(draft.sshKey.keyFingerprint), keys: keys) ?? NSNull()
            }
            payload["sshKey"] = sshDict
        }

        if let data = draft.preservedRawData,
           let preserved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        {
            if let pwHistory = preserved["passwordHistory"] {
                payload["passwordHistory"] = pwHistory
            }
            if let rawAttachments = preserved["attachments"] {
                payload["attachments"] = rawAttachments
            }
        }

        let cleanFields = draft.fields.filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        payload["fields"] = try cleanFields.map { field -> [String: Any] in
            [
                "name": try BitwardenCrypto.encryptEncString(nonEmpty(field.name), keys: keys) ?? NSNull(),
                "value": try BitwardenCrypto.encryptEncString(nonEmpty(field.value), keys: keys) ?? NSNull(),
                "type": field.type.rawValue
            ]
        }
        return payload
    }

    // MARK: - Helpers

    private static func dec(
        _ dict: [String: Any],
        _ keys: [String],
        _ symKeys: BitwardenCrypto.SymmetricKeyPair
    ) -> String {
        (try? BitwardenCrypto.decryptEncString(stringValue(dict, keys: keys), keys: symKeys)) ?? ""
    }

    private static func decodeEncOrPlain(
        _ dict: [String: Any],
        _ keys: [String],
        _ symKeys: BitwardenCrypto.SymmetricKeyPair
    ) -> String {
        guard let raw = stringValue(dict, keys: keys), !raw.isEmpty else { return "" }
        if raw.hasPrefix("0.") || raw.hasPrefix("2.") {
            return (try? BitwardenCrypto.decryptEncString(raw, keys: symKeys)) ?? ""
        }
        return raw
    }

    private static func parseBoolValue(
        _ dict: [String: Any],
        fieldKeys: [String],
        symKeys: BitwardenCrypto.SymmetricKeyPair
    ) -> Bool? {
        for key in fieldKeys {
            if let boolVal = dict[key] as? Bool {
                return boolVal
            }
        }
        let raw = decodeEncOrPlain(dict, fieldKeys, symKeys).lowercased()
        if raw == "true" { return true }
        if raw == "false" { return false }
        return nil
    }

    private static func int64Value(_ dict: [String: Any], keys: [String]) -> Int64? {
        for key in keys {
            if let val = dict[key] as? Int64 {
                return val
            }
            if let val = dict[key] as? Int {
                return Int64(val)
            }
            if let val = dict[key] as? NSNumber {
                return val.int64Value
            }
            if let str = dict[key] as? String, let parsed = Int64(str.trimmingCharacters(in: .whitespaces)) {
                return parsed
            }
        }
        return nil
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : value
    }

    private static func stringDict(_ dict: [String: Any], key: String) -> [String: Any]? {
        dict[key] as? [String: Any]
    }

    private static func dictArray(_ dict: [String: Any], keys: [String]) -> [[String: Any]] {
        for key in keys {
            if let arr = dict[key] as? [[String: Any]] {
                return arr
            }
        }
        return []
    }

    private static func stringValue(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let val = dict[key] as? String {
                return val
            }
        }
        return nil
    }

    private static func intValue(_ dict: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            if let val = dict[key] as? Int {
                return val
            }
            if let val = dict[key] as? NSNumber {
                return val.intValue
            }
        }
        return nil
    }

    private static let fractionalISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plainISO = Date.ISO8601FormatStyle()

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return (try? fractionalISO.parse(raw)) ?? (try? plainISO.parse(raw))
    }
}
