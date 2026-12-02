import Foundation

enum TOTPImportError: Error, Equatable, LocalizedError {
    case passwordRequired(formatName: String)
    case incorrectPassword(formatName: String)
    case unrecognizedFormat
    case invalidPayload(String)

    var errorDescription: String? {
        switch self {
        case .passwordRequired(let format):
            String(localized: "Password required to decrypt \(format).")
        case .incorrectPassword(let format):
            String(localized: "Incorrect password for \(format).")
        case .unrecognizedFormat:
            String(localized: "No valid 2FA accounts or URIs found in input.")
        case .invalidPayload(let message):
            message
        }
    }
}

struct TOTPImportResult: Sendable, Equatable {
    let formatLabel: String
    let accounts: [TOTPAccount]
    let skippedCount: Int
    let warnings: [String]
}

/// Pure Swift universal 2FA import parser across URIs, Google migration batches, CSVs, JSONs, ZIPs, and encrypted backups.
enum TOTPImporter {
    // MARK: - Public Entry Points

    static func parseData(
        _ data: Data,
        fileName: String? = nil,
        password: String? = nil
    ) throws -> TOTPImportResult {
        let lowerName = fileName?.lowercased() ?? ""
        if lowerName.hasSuffix(".kdbx") || lowerName.hasSuffix(".kdb") {
            throw TOTPImportError.invalidPayload(
                String(localized: "KeePass database files (.kdbx/.kdb) are managed inside the KeeSZ extension.")
            )
        }

        // ZIP archives (.1pux, Proton Pass .zip, Raivo .zip)
        if data.count >= 4,
           data[data.startIndex] == 0x50,
           data[data.startIndex + 1] == 0x4B,
           data[data.startIndex + 2] == 0x03,
           data[data.startIndex + 3] == 0x04
        {
            return try parseZipArchive(data, password: password)
        }

        if let utf8 = String(data: data, encoding: .utf8) {
            return try parseText(utf8, password: password)
        }

        // Non-UTF8 binary backup -> try andOTP `.aes` encrypted container
        let entries = try TOTPEncryptedBackupDecoder.decryptAndOTPBinary(data, password: password)
        return try parseAndOTPEntries(entries, label: "andOTP (Encrypted)")
    }

    static func parseText(_ rawText: String, password: String? = nil) throws -> TOTPImportResult {
        let cleaned = stripUTF8BOM(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw TOTPImportError.unrecognizedFormat }

        // 1. JSON containers
        if cleaned.first == "{" || cleaned.first == "[" {
            if let data = cleaned.data(using: .utf8),
               let jsonObj = try? JSONSerialization.jsonObject(with: data)
            {
                if let dict = jsonObj as? [String: Any] {
                    return try parseJSONDictionary(dict, password: password)
                }
                if let array = jsonObj as? [Any] {
                    return try parseJSONArray(array)
                }
            }
        }

        // 2. Structured CSV / TSV tables (run before URI scraping so notes, folders, and metadata stay intact)
        if cleaned.contains("\n") || cleaned.contains(",") || cleaned.contains(";") || cleaned.contains("\t") {
            if let csvResult = parseCSV(cleaned, requireHeader: true), !csvResult.accounts.isEmpty {
                return csvResult
            }
        }

        // 3. Embedded or multi-line otpauth:// & otpauth-migration:// URIs
        let uriResult = parseURIsAndMigrations(from: cleaned)
        if !uriResult.accounts.isEmpty {
            return uriResult
        }

        // 4. Headerless CSV fallback
        if cleaned.contains("\n") || cleaned.contains(",") || cleaned.contains(";") || cleaned.contains("\t") {
            if let csvResult = parseCSV(cleaned, requireHeader: false), !csvResult.accounts.isEmpty {
                return csvResult
            }
        }

        // 4. Raw Base32 manual secret fallback (require >= 8 chars so plain English words aren't misread)
        let compact = TOTPEngine.normalizeBase32(cleaned)
        if compact.count >= 8, TOTPEngine.decodeBase32(compact) != nil {
            let acc = TOTPAccount(issuer: "Account", username: "", secret: compact)
            return TOTPImportResult(formatLabel: "Secret Key", accounts: [acc], skippedCount: 0, warnings: [])
        }

        throw TOTPImportError.unrecognizedFormat
    }

    // MARK: - ZIP Containers (.1pux, Proton Pass .zip, Raivo .zip)

    private static func parseZipArchive(_ data: Data, password: String?) throws -> TOTPImportResult {
        guard let entries = try? TOTPCrypto.extractZipEntries(from: data), !entries.isEmpty else {
            throw TOTPImportError.invalidPayload(String(localized: "Unable to read ZIP archive."))
        }

        if let onePassData = entries["export.data"],
           let json = try? JSONSerialization.jsonObject(with: onePassData) as? [String: Any]
        {
            return parse1PUXDictionary(json)
        }

        // Prioritize data.json / *.json inside archive (Proton Pass / Raivo exports)
        let sortedNames = entries.keys.sorted { a, b in
            let aScore = a.lowercased().hasSuffix(".json") ? 0 : 1
            let bScore = b.lowercased().hasSuffix(".json") ? 0 : 1
            return aScore < bScore
        }
        var combined: [TOTPAccount] = []
        var skipped = 0
        var labels: [String] = []

        for name in sortedNames {
            guard let fileData = entries[name] else { continue }
            if let parsed = try? parseData(fileData, fileName: name, password: password), !parsed.accounts.isEmpty {
                combined.append(contentsOf: parsed.accounts)
                skipped += parsed.skippedCount
                labels.append(parsed.formatLabel)
            }
        }
        guard !combined.isEmpty else { throw TOTPImportError.unrecognizedFormat }
        return TOTPImportResult(
            formatLabel: labels.first ?? "Archive Export",
            accounts: combined,
            skippedCount: skipped,
            warnings: []
        )
    }

    // MARK: - JSON Providers

    private static func parseJSONDictionary(
        _ root: [String: Any],
        password: String?
    ) throws -> TOTPImportResult {
        // Encrypted Argon2id + SecretStream Backup
        if TOTPEncryptedBackupDecoder.isEncryptedStreamBackup(root) {
            let decryptedText = try TOTPEncryptedBackupDecoder.decryptStreamBackup(object: root, password: password)
            let inner = try parseText(decryptedText, password: password)
            return TOTPImportResult(
                formatLabel: "Encrypted Backup (\(inner.formatLabel))",
                accounts: inner.accounts,
                skippedCount: inner.skippedCount,
                warnings: inner.warnings
            )
        }

        // Aegis Vault (encrypted or unencrypted envelope)
        if root["header"] is [String: Any], root["db"] != nil {
            let db = try TOTPEncryptedBackupDecoder.decryptAegisDatabase(root: root, password: password)
            let isEncrypted = (root["header"] as? [String: Any])?["slots"] != nil
            return parseAegisDatabase(db, label: isEncrypted ? "Aegis (Encrypted)" : "Aegis")
        }
        if root["entries"] is [[String: Any]], root["version"] as? Int != 1 {
            return parseAegisDatabase(root, label: "Aegis")
        }

        // 2FAS (.2fas v3/v4 encrypted or plaintext)
        if root["schemaVersion"] != nil || root["servicesEncrypted"] != nil || root["services"] is [[String: Any]] {
            let services = try TOTPEncryptedBackupDecoder.decryptTwoFASServices(root: root, password: password)
            let isEncrypted = root["servicesEncrypted"] is String
            return parseTwoFAS(root: root, services: services, label: isEncrypted ? "2FAS (Encrypted)" : "2FAS")
        }

        // Bitwarden (password-protected encrypted or plaintext)
        if (root["encrypted"] as? Bool) == true {
            let vault = try TOTPEncryptedBackupDecoder.decryptBitwardenExport(root: root, password: password)
            return parseBitwarden(vault, label: "Bitwarden (Encrypted)")
        }
        if root["items"] is [[String: Any]] {
            return parseBitwarden(root, label: "Bitwarden")
        }

        // Proton Authenticator (encrypted or plaintext v1 `entries`)
        if (root["version"] as? Int) == 1, root["salt"] is String, root["content"] is String {
            let decrypted = try TOTPEncryptedBackupDecoder.decryptProtonAuthenticator(root: root, password: password)
            return parseProtonAuthenticator(decrypted, label: "Proton Authenticator (Encrypted)")
        }
        if (root["version"] as? Int) == 1, root["entries"] is [[String: Any]] {
            return parseProtonAuthenticator(root, label: "Proton Authenticator")
        }

        // Proton Pass JSON (`vaults` -> `items[].data.content.totpUri`)
        if let vaults = root["vaults"] as? [[String: Any]] {
            return parseProtonPassVaults(vaults)
        }

        // Open Authenticator encrypted backup
        if root["totps"] is [[String: Any]], root["passwordSignature"] is String {
            let accounts = try TOTPEncryptedBackupDecoder.decryptOpenAuthenticator(root: root, password: password)
            return TOTPImportResult(
                formatLabel: "Open Authenticator (Encrypted)",
                accounts: accounts,
                skippedCount: 0,
                warnings: []
            )
        }

        // LastPass Authenticator JSON (`accounts[]`)
        if let accounts = root["accounts"] as? [[String: Any]] {
            return parseLastPassAccounts(accounts)
        }

        // 1Password JSON (`vaults` nested inside account keys)
        let onePass = parse1PUXDictionary(root)
        if !onePass.accounts.isEmpty {
            return onePass
        }

        // Generic deep JSON fallback (any arbitrary backup format containing secrets/URIs)
        var discovered: [TOTPAccount] = []
        collectAccountsFromGenericJSON(root, fallbackIssuer: "", fallbackTags: [], into: &discovered)
        guard !discovered.isEmpty else { throw TOTPImportError.unrecognizedFormat }
        return TOTPImportResult(formatLabel: "JSON Backup", accounts: discovered, skippedCount: 0, warnings: [])
    }

    private static func parseJSONArray(_ array: [Any]) throws -> TOTPImportResult {
        if let dictArray = array as? [[String: Any]] {
            if let first = dictArray.first {
                if first["kind"] != nil && first["timer"] != nil {
                    return parseRaivoEntries(dictArray)
                }
                if first["type"] != nil && first["secret"] != nil {
                    return try parseAndOTPEntries(dictArray, label: "andOTP")
                }
            }
            var discovered: [TOTPAccount] = []
            collectAccountsFromGenericJSON(dictArray, fallbackIssuer: "", fallbackTags: [], into: &discovered)
            if !discovered.isEmpty {
                return TOTPImportResult(formatLabel: "JSON Export", accounts: discovered, skippedCount: 0, warnings: [])
            }
        }
        if let strings = array as? [String] {
            return parseURIsAndMigrations(from: strings.joined(separator: "\n"))
        }
        throw TOTPImportError.unrecognizedFormat
    }

    // MARK: - Provider JSON Mappers

    private static func parseAegisDatabase(_ db: [String: Any], label: String) -> TOTPImportResult {
        var groupNames: [String: String] = [:]
        if let groups = db["groups"] as? [[String: Any]] {
            for g in groups {
                if let uuid = g["uuid"] as? String, let name = g["name"] as? String, !name.isEmpty {
                    groupNames[uuid] = name
                }
            }
        }
        let entries = (db["entries"] as? [[String: Any]]) ?? []
        var accounts: [TOTPAccount] = []
        var skipped = 0

        for entry in entries {
            guard let rawType = (entry["type"] as? String)?.lowercased(),
                  let info = entry["info"] as? [String: Any],
                  let rawSecret = info["secret"] as? String,
                  TOTPEngine.decodeBase32(rawSecret) != nil
            else {
                skipped += 1
                continue
            }
            let kind: OTPEncodingKind
            switch rawType {
            case "totp": kind = .totp
            case "hotp": kind = .hotp
            case "steam": kind = .steam
            default:
                skipped += 1
                continue
            }
            let issuer = ((entry["issuer"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = ((entry["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let algo = TOTPEncryptedBackupDecoder.parseAlgorithm(info["algo"] as? String)
            let digits = (info["digits"] as? Int) ?? (kind == .steam ? 5 : 6)
            let period = (info["period"] as? Int) ?? 30
            let counter = (info["counter"] as? NSNumber)?.int64Value ?? 0
            let tags = ((entry["groups"] as? [String]) ?? []).compactMap { groupNames[$0] }
            let note = (entry["note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let favorite = (entry["favorite"] as? Bool) ?? false

            accounts.append(TOTPAccount(
                issuer: issuer.isEmpty ? (name.isEmpty ? "Account" : name) : issuer,
                username: name,
                secret: rawSecret,
                kind: kind,
                algorithm: algo,
                digits: digits,
                period: period,
                counter: counter,
                tags: tags,
                notes: note,
                isFavorite: favorite
            ))
        }
        return TOTPImportResult(formatLabel: label, accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parseTwoFAS(
        root: [String: Any],
        services: [[String: Any]],
        label: String
    ) -> TOTPImportResult {
        var groupNames: [String: String] = [:]
        if let groups = root["groups"] as? [[String: Any]] {
            for g in groups {
                if let id = g["id"] as? String, let name = g["name"] as? String, !name.isEmpty {
                    groupNames[id] = name
                }
            }
        }
        var accounts: [TOTPAccount] = []
        var skipped = 0

        for service in services {
            guard let secret = service["secret"] as? String,
                  TOTPEngine.decodeBase32(secret) != nil
            else {
                skipped += 1
                continue
            }
            let otp = (service["otp"] as? [String: Any]) ?? [:]
            let rawType = (otp["tokenType"] as? String)?.uppercased() ?? "TOTP"
            let kind: OTPEncodingKind
            switch rawType {
            case "HOTP": kind = .hotp
            case "STEAM": kind = .steam
            case "TOTP": kind = .totp
            default:
                skipped += 1
                continue
            }

            var issuer = nonEmpty(service["name"] as? String) ?? nonEmpty(otp["issuer"] as? String)
            var username = nonEmpty(otp["account"] as? String) ?? nonEmpty(otp["label"] as? String)
            if (otp["source"] as? String)?.lowercased() == "link",
               issuer == nil || username == nil,
               let link = otp["link"] as? String,
               let parsedLink = parseOTPAuthURI(link)
            {
                if issuer == nil { issuer = nonEmpty(parsedLink.issuer) }
                if username == nil { username = nonEmpty(parsedLink.username) }
            }

            let tags: [String] = if let gid = service["groupId"] as? String, let groupName = groupNames[gid] {
                [groupName]
            } else { [] }

            accounts.append(TOTPAccount(
                issuer: issuer ?? (username ?? "Account"),
                username: username ?? "",
                secret: secret,
                kind: kind,
                algorithm: TOTPEncryptedBackupDecoder.parseAlgorithm(otp["algorithm"] as? String),
                digits: (otp["digits"] as? Int) ?? (kind == .steam ? 5 : 6),
                period: (otp["period"] as? Int) ?? 30,
                counter: (otp["counter"] as? NSNumber)?.int64Value ?? 0,
                tags: tags
            ))
        }
        return TOTPImportResult(formatLabel: label, accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parseBitwarden(_ root: [String: Any], label: String) -> TOTPImportResult {
        var folderNames: [String: String] = [:]
        if let folders = root["folders"] as? [[String: Any]] {
            for f in folders {
                if let id = f["id"] as? String, let name = f["name"] as? String, !name.isEmpty {
                    folderNames[id] = name
                }
            }
        }
        let items = (root["items"] as? [[String: Any]]) ?? []
        var accounts: [TOTPAccount] = []
        var skipped = 0

        for item in items {
            guard let login = item["login"] as? [String: Any],
                  let rawTotp = nonEmpty(login["totp"] as? String)
            else { continue }

            let itemName = nonEmpty(item["name"] as? String)
            let loginUser = nonEmpty(login["username"] as? String)
            let note = nonEmpty(item["notes"] as? String)
            let folder = (item["folderId"] as? String).flatMap { folderNames[$0] }
            let favorite = (item["favorite"] as? Bool) ?? false

            if let account = parseOTPFieldValue(
                rawTotp,
                fallbackIssuer: itemName,
                fallbackUsername: loginUser,
                extraTags: folder.map { [$0] } ?? [],
                extraNotes: note,
                isFavorite: favorite
            ) {
                accounts.append(account)
            } else {
                skipped += 1
            }
        }
        return TOTPImportResult(formatLabel: label, accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parseProtonAuthenticator(_ root: [String: Any], label: String) -> TOTPImportResult {
        let entries = (root["entries"] as? [[String: Any]]) ?? []
        var accounts: [TOTPAccount] = []
        var skipped = 0

        for entry in entries {
            guard let content = entry["content"] as? [String: Any],
                  let entryType = (content["entry_type"] as? String)?.lowercased(),
                  let sourceURI = nonEmpty(content["uri"] as? String)
            else {
                skipped += 1
                continue
            }
            let note = nonEmpty(entry["note"] as? String)
            let nameFallback = nonEmpty(content["name"] as? String)

            switch entryType {
            case "steam":
                let rawSecret = sourceURI.hasPrefix("steam://") ? String(sourceURI.dropFirst("steam://".count)) : sourceURI
                guard TOTPEngine.decodeBase32(rawSecret) != nil else {
                    skipped += 1
                    continue
                }
                accounts.append(TOTPAccount(
                    issuer: nameFallback ?? "Steam",
                    username: "",
                    secret: rawSecret,
                    kind: .steam,
                    algorithm: .sha1,
                    digits: 5,
                    period: 30,
                    notes: note
                ))
            case "totp", "hotp":
                guard var parsed = parseOTPAuthURI(sourceURI) else {
                    skipped += 1
                    continue
                }
                if parsed.notes == nil { parsed.notes = note }
                accounts.append(parsed)
            default:
                skipped += 1
            }
        }
        return TOTPImportResult(formatLabel: label, accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parseProtonPassVaults(_ vaults: [[String: Any]]) -> TOTPImportResult {
        var accounts: [TOTPAccount] = []
        var skipped = 0

        for vault in vaults {
            let vaultName = nonEmpty(vault["name"] as? String)
            let items = (vault["items"] as? [[String: Any]]) ?? []
            for item in items {
                guard let data = item["data"] as? [String: Any],
                      let content = data["content"] as? [String: Any]
                else { continue }
                let meta = (data["metadata"] as? [String: Any]) ?? [:]
                let title = nonEmpty(meta["name"] as? String)
                let note = nonEmpty(meta["note"] as? String)
                let username = nonEmpty(content["username"] as? String) ?? nonEmpty(content["email"] as? String)

                var foundOTPInItem = false
                if let totpUri = nonEmpty(content["totpUri"] as? String) {
                    foundOTPInItem = true
                    if let acc = parseOTPFieldValue(
                        totpUri,
                        fallbackIssuer: title,
                        fallbackUsername: username,
                        extraTags: vaultName.map { [$0] } ?? [],
                        extraNotes: note
                    ) {
                        accounts.append(acc)
                    } else {
                        skipped += 1
                    }
                }
                if let extraFields = content["extraFields"] as? [[String: Any]] {
                    for field in extraFields where (field["type"] as? String)?.lowercased() == "totp" {
                        let rawVal: String? = (field["data"] as? [String: Any])?["content"] as? String
                            ?? (field["value"] as? String)
                        if let rawVal = nonEmpty(rawVal) {
                            foundOTPInItem = true
                            if let acc = parseOTPFieldValue(
                                rawVal,
                                fallbackIssuer: title,
                                fallbackUsername: username,
                                extraTags: vaultName.map { [$0] } ?? [],
                                extraNotes: note
                            ) {
                                accounts.append(acc)
                            } else {
                                skipped += 1
                            }
                        }
                    }
                }
                _ = foundOTPInItem
            }
        }
        return TOTPImportResult(formatLabel: "Proton Pass", accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parseAndOTPEntries(_ entries: [[String: Any]], label: String) throws -> TOTPImportResult {
        var accounts: [TOTPAccount] = []
        var skipped = 0
        for entry in entries {
            guard let rawType = (entry["type"] as? String)?.lowercased(),
                  let secret = entry["secret"] as? String,
                  TOTPEngine.decodeBase32(secret) != nil
            else {
                skipped += 1
                continue
            }
            let kind: OTPEncodingKind
            switch rawType {
            case "totp": kind = .totp
            case "hotp": kind = .hotp
            case "steam": kind = .steam
            default:
                skipped += 1
                continue
            }
            let issuer = (entry["issuer"] as? String) ?? ""
            let username = (entry["label"] as? String) ?? ""
            let tags = ((entry["tags"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
            let digits = (entry["digits"] as? Int) ?? (kind == .steam ? 5 : 6)
            let period = (entry["period"] as? Int) ?? 30
            let counter = (entry["counter"] as? NSNumber)?.int64Value ?? 0

            accounts.append(TOTPAccount(
                issuer: issuer.isEmpty ? (username.isEmpty ? "Account" : username) : issuer,
                username: username,
                secret: secret,
                kind: kind,
                algorithm: TOTPEncryptedBackupDecoder.parseAlgorithm(entry["algorithm"] as? String),
                digits: digits == 0 ? 6 : digits,
                period: period <= 0 ? 30 : period,
                counter: counter,
                tags: tags
            ))
        }
        return TOTPImportResult(formatLabel: label, accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parseLastPassAccounts(_ entries: [[String: Any]]) -> TOTPImportResult {
        var accounts: [TOTPAccount] = []
        var skipped = 0
        for entry in entries {
            guard let secret = entry["secret"] as? String,
                  TOTPEngine.decodeBase32(secret) != nil
            else {
                skipped += 1
                continue
            }
            let issuer = (entry["issuerName"] as? String) ?? ""
            let username = (entry["userName"] as? String) ?? ""
            accounts.append(TOTPAccount(
                issuer: issuer.isEmpty ? (username.isEmpty ? "Account" : username) : issuer,
                username: username,
                secret: secret,
                kind: .totp,
                algorithm: TOTPEncryptedBackupDecoder.parseAlgorithm(entry["algorithm"] as? String),
                digits: (entry["digits"] as? Int) ?? 6,
                period: (entry["timeStep"] as? Int) ?? 30
            ))
        }
        return TOTPImportResult(formatLabel: "LastPass Authenticator", accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parseRaivoEntries(_ entries: [[String: Any]]) -> TOTPImportResult {
        var accounts: [TOTPAccount] = []
        var skipped = 0
        for entry in entries {
            guard let secret = entry["secret"] as? String,
                  TOTPEngine.decodeBase32(secret) != nil
            else {
                skipped += 1
                continue
            }
            let rawKind = (entry["kind"] as? String)?.lowercased() ?? "totp"
            let kind: OTPEncodingKind = rawKind == "hotp" ? .hotp : .totp
            let issuer = (entry["issuer"] as? String) ?? ""
            let username = (entry["account"] as? String) ?? ""
            accounts.append(TOTPAccount(
                issuer: issuer.isEmpty ? (username.isEmpty ? "Account" : username) : issuer,
                username: username,
                secret: secret,
                kind: kind,
                algorithm: TOTPEncryptedBackupDecoder.parseAlgorithm(entry["algorithm"] as? String),
                digits: (entry["digits"] as? Int) ?? 6,
                period: (entry["timer"] as? Int) ?? 30,
                counter: (entry["counter"] as? NSNumber)?.int64Value ?? 0
            ))
        }
        return TOTPImportResult(formatLabel: "Raivo OTP", accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parse1PUXDictionary(_ root: [String: Any]) -> TOTPImportResult {
        var accounts: [TOTPAccount] = []
        var skipped = 0

        func scanVaults(_ vaults: [[String: Any]]) {
            for vault in vaults {
                let vaultName = nonEmpty(vault["name"] as? String)
                let items = (vault["items"] as? [[String: Any]]) ?? []
                for item in items {
                    let overview = (item["overview"] as? [String: Any]) ?? [:]
                    let details = (item["details"] as? [String: Any]) ?? [:]
                    let title = nonEmpty(overview["title"] as? String) ?? nonEmpty(item["title"] as? String)
                    let tags = (overview["tags"] as? [String]) ?? vaultName.map { [$0] } ?? []
                    let note = nonEmpty(details["notesPlain"] as? String)

                    var username: String?
                    if let loginFields = details["loginFields"] as? [[String: Any]] {
                        for lf in loginFields where (lf["designation"] as? String) == "username" {
                            if let val = nonEmpty(lf["value"] as? String) {
                                username = val
                                break
                            }
                        }
                    }

                    let sections = (details["sections"] as? [[String: Any]]) ?? (item["sections"] as? [[String: Any]]) ?? []
                    for section in sections {
                        let fields = (section["fields"] as? [[String: Any]]) ?? []
                        for field in fields {
                            let isOTP = (field["type"] as? String)?.uppercased() == "OTP"
                            var candidate: String?
                            if let valObj = field["value"] as? [String: Any] {
                                candidate = nonEmpty(valObj["totp"] as? String) ?? nonEmpty(valObj["secret"] as? String)
                            } else if let strVal = field["value"] as? String,
                                      isOTP || strVal.lowercased().contains("otpauth://")
                            {
                                candidate = nonEmpty(strVal)
                            }
                            if let candidate {
                                if let acc = parseOTPFieldValue(
                                    candidate,
                                    fallbackIssuer: title,
                                    fallbackUsername: username,
                                    extraTags: tags,
                                    extraNotes: note
                                ) {
                                    accounts.append(acc)
                                } else {
                                    skipped += 1
                                }
                            }
                        }
                    }
                }
            }
        }

        if let accountsArray = root["accounts"] as? [[String: Any]] {
            for accObj in accountsArray {
                if let vaults = accObj["vaults"] as? [[String: Any]] {
                    scanVaults(vaults)
                }
            }
        } else {
            for value in root.values {
                if let accObj = value as? [String: Any], let vaults = accObj["vaults"] as? [[String: Any]] {
                    scanVaults(vaults)
                }
            }
            if let directVaults = root["vaults"] as? [[String: Any]] {
                scanVaults(directVaults)
            }
        }
        return TOTPImportResult(formatLabel: "1Password", accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func collectAccountsFromGenericJSON(
        _ node: Any,
        fallbackIssuer: String,
        fallbackTags: [String],
        into accounts: inout [TOTPAccount]
    ) {
        if let str = node as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("otpauth-migration://") {
                accounts.append(contentsOf: parseGoogleMigrationURI(trimmed))
            } else if trimmed.lowercased().hasPrefix("otpauth://"), let parsed = parseOTPAuthURI(trimmed) {
                accounts.append(parsed)
            }
            return
        }
        if let arr = node as? [Any] {
            for item in arr {
                collectAccountsFromGenericJSON(
                    item,
                    fallbackIssuer: fallbackIssuer,
                    fallbackTags: fallbackTags,
                    into: &accounts
                )
            }
            return
        }
        guard let dict = node as? [String: Any] else { return }
        let title = nonEmpty(dict["issuer"] as? String)
            ?? nonEmpty(dict["service"] as? String)
            ?? nonEmpty(dict["name"] as? String)
            ?? nonEmpty(dict["title"] as? String)
            ?? fallbackIssuer
        let user = nonEmpty(dict["username"] as? String)
            ?? nonEmpty(dict["account"] as? String)
            ?? nonEmpty(dict["email"] as? String)
            ?? nonEmpty(dict["label"] as? String)
            ?? ""

        if let secret = nonEmpty(dict["secret"] as? String), TOTPEngine.decodeBase32(secret) != nil {
            let rawKind = (dict["type"] as? String ?? dict["kind"] as? String ?? "totp").lowercased()
            let kind: OTPEncodingKind = rawKind == "hotp" ? .hotp : (rawKind == "steam" ? .steam : .totp)
            accounts.append(TOTPAccount(
                issuer: title.isEmpty ? (user.isEmpty ? "Account" : user) : title,
                username: user,
                secret: secret,
                kind: kind,
                algorithm: TOTPEncryptedBackupDecoder.parseAlgorithm(dict["algorithm"] as? String ?? dict["algo"] as? String),
                digits: (dict["digits"] as? Int) ?? 6,
                period: (dict["period"] as? Int) ?? (dict["timeStep"] as? Int) ?? 30,
                counter: (dict["counter"] as? NSNumber)?.int64Value ?? 0,
                tags: fallbackTags
            ))
            return
        }

        for val in dict.values {
            collectAccountsFromGenericJSON(val, fallbackIssuer: title, fallbackTags: fallbackTags, into: &accounts)
        }
    }

    // MARK: - URI & Google Migration Parsing

    static func parseURIsAndMigrations(from text: String) -> TOTPImportResult {
        var accounts: [TOTPAccount] = []
        var detectedLabel = "OTPAuth URIs"
        var hasGoogle = false
        var hasStandard = false
        var skipped = 0

        let lines = text.components(separatedBy: .newlines)
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }

            if trimmed.lowercased().hasPrefix("otpauth-migration://") {
                let batch = parseGoogleMigrationURI(trimmed)
                if batch.isEmpty {
                    skipped += 1
                } else {
                    hasGoogle = true
                    accounts.append(contentsOf: batch)
                }
                continue
            }

            if trimmed.lowercased().hasPrefix("otpauth://") {
                if let parsed = parseOTPAuthURI(trimmed) {
                    hasStandard = true
                    accounts.append(parsed)
                } else {
                    skipped += 1
                }
                continue
            }

            // Fallback regex extract for pasted blobs, HTML `<a href="otpauth://...">`, or notes
            let extracted = extractURIsInArbitraryText(trimmed)
            for uri in extracted {
                if uri.lowercased().hasPrefix("otpauth-migration://") {
                    let batch = parseGoogleMigrationURI(uri)
                    if !batch.isEmpty {
                        hasGoogle = true
                        accounts.append(contentsOf: batch)
                    } else {
                        skipped += 1
                    }
                } else if let parsed = parseOTPAuthURI(uri) {
                    hasStandard = true
                    accounts.append(parsed)
                } else {
                    skipped += 1
                }
            }
        }

        if hasGoogle && !hasStandard {
            detectedLabel = "Google Authenticator Migration"
        } else if hasGoogle && hasStandard {
            detectedLabel = "OTPAuth & Google Migration"
        }
        return TOTPImportResult(formatLabel: detectedLabel, accounts: accounts, skippedCount: skipped, warnings: [])
    }

    static func parseOTPAuthURI(_ line: String) -> TOTPAccount? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("otpauth://") else { return nil }

        // Strip fragment (`#suffix`) safely without corrupting `#` inside unencoded paths/issuers
        var clean = trimmed
        clean = clean
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "[", with: "%5B")
            .replacingOccurrences(of: "]", with: "%5D")

        guard let components = URLComponents(string: clean),
              let host = components.host?.lowercased(),
              host == "totp" || host == "hotp",
              let queryItems = components.queryItems
        else { return nil }

        func param(_ name: String) -> String? {
            queryItems.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        guard let rawSecret = param("secret"),
              TOTPEngine.decodeBase32(rawSecret) != nil
        else { return nil }

        let encoder = param("encoder")?.lowercased()
        let kind: OTPEncodingKind
        if encoder == "steam" {
            kind = .steam
        } else if host == "hotp" {
            kind = .hotp
        } else {
            kind = .totp
        }

        var path = components.path
        if path.hasPrefix("/") { path.removeFirst() }
        if let unescaped = path.removingPercentEncoding { path = unescaped }

        let rawQueryIssuer = param("issuer")?.removingPercentEncoding ?? param("issuer")
        var parsedIssuer = rawQueryIssuer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var parsedUser = ""

        if let colonIndex = path.firstIndex(of: ":") {
            let prefix = String(path[..<colonIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = String(path[path.index(after: colonIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if parsedIssuer.isEmpty { parsedIssuer = prefix }
            parsedUser = suffix
        } else {
            parsedUser = path.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if parsedIssuer.isEmpty {
            parsedIssuer = parsedUser.isEmpty ? "Account" : parsedUser
            if parsedUser == parsedIssuer { parsedUser = "" }
        }

        let algo: TOTPAlgorithm = switch (param("algorithm") ?? "SHA1").uppercased() {
        case "SHA256": .sha256
        case "SHA512": .sha512
        default: .sha1
        }

        if let digitsRaw = param("digits"), Int(digitsRaw) == nil { return nil }
        if let periodRaw = param("period"), Int(periodRaw) == nil { return nil }

        let parsedDigits = param("digits").flatMap(Int.init)
        let digits = kind == .steam ? 5 : ((parsedDigits ?? 0) <= 0 ? 6 : parsedDigits ?? 6)
        let parsedPeriod = param("period").flatMap(Int.init)
        let period = (parsedPeriod ?? 0) <= 0 ? 30 : parsedPeriod ?? 30
        let counter = param("counter").flatMap(Int64.init) ?? 0

        var tags: [String] = []
        if let tagsVal = param("tags"), !tagsVal.isEmpty {
            tags = tagsVal.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        var notes: String?
        var favorite = false
        if let codeDisplay = param("codeDisplay"),
           let displayData = codeDisplay.data(using: .utf8),
           let displayJSON = try? JSONSerialization.jsonObject(with: displayData) as? [String: Any]
        {
            if let noteStr = displayJSON["note"] as? String, !noteStr.isEmpty { notes = noteStr }
            if let pinned = displayJSON["pinned"] as? Bool { favorite = pinned }
            if let embeddedTags = displayJSON["tags"] as? [String], tags.isEmpty {
                tags = embeddedTags
            }
        }

        return TOTPAccount(
            issuer: parsedIssuer,
            username: parsedUser,
            secret: rawSecret,
            kind: kind,
            algorithm: algo,
            digits: digits,
            period: period,
            counter: counter,
            tags: tags,
            notes: notes,
            isFavorite: favorite
        )
    }

    static func parseGoogleMigrationURI(_ raw: String) -> [TOTPAccount] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "otpauth-migration",
              let dataParam = comps.queryItems?.first(where: { $0.name == "data" })?.value
        else { return [] }

        // URLComponents already percent-decodes `.queryItems`, restore spaces to '+' if unencoded '+' came through
        let normalizedB64 = dataParam
            .replacingOccurrences(of: " ", with: "+")
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let paddedLen = normalizedB64.count + ((4 - (normalizedB64.count % 4)) % 4)
        let paddedB64 = normalizedB64.padding(toLength: paddedLen, withPad: "=", startingAt: 0)
        guard let payloadData = Data(base64Encoded: paddedB64) else { return [] }
        return decodeGoogleMigrationPayload(payloadData)
    }

    static func decodeGoogleMigrationPayload(_ data: Data) -> [TOTPAccount] {
        var reader = ProtobufReader(bytes: [UInt8](data))
        var results: [TOTPAccount] = []
        while let (field, wire) = try? reader.nextKey() {
            if field == 1 && wire == 2, let msgBytes = try? reader.readLengthDelimited() {
                if let account = decodeGoogleOtpParameters(msgBytes) {
                    results.append(account)
                }
            } else {
                guard (try? reader.skip(wireType: wire)) != nil else { break }
            }
        }
        return results
    }

    private static func decodeGoogleOtpParameters(_ bytes: [UInt8]) -> TOTPAccount? {
        var reader = ProtobufReader(bytes: bytes)
        var secretBytes = Data()
        var name = ""
        var issuer = ""
        var rawAlgorithm = 0
        var rawDigits = 0
        var rawType = 0
        var counter: Int64 = 0

        while let (field, wire) = try? reader.nextKey() {
            switch (field, wire) {
            case (1, 2):
                guard let b = try? reader.readLengthDelimited() else { return nil }
                secretBytes = Data(b)
            case (2, 2):
                guard let b = try? reader.readLengthDelimited() else { return nil }
                name = String(bytes: b, encoding: .utf8) ?? ""
            case (3, 2):
                guard let b = try? reader.readLengthDelimited() else { return nil }
                issuer = String(bytes: b, encoding: .utf8) ?? ""
            case (4, 0):
                rawAlgorithm = Int((try? reader.readVarint()) ?? 0)
            case (5, 0):
                rawDigits = Int((try? reader.readVarint()) ?? 0)
            case (6, 0):
                rawType = Int((try? reader.readVarint()) ?? 0)
            case (7, 0):
                counter = Int64(bitPattern: (try? reader.readVarint()) ?? 0)
            default:
                guard (try? reader.skip(wireType: wire)) != nil else { return nil }
            }
        }

        guard !secretBytes.isEmpty else { return nil }
        let secret = TOTPEngine.encodeBase32(secretBytes)

        let algorithm: TOTPAlgorithm
        switch rawAlgorithm {
        case 0, 1: algorithm = .sha1
        case 2: algorithm = .sha256
        case 3: algorithm = .sha512
        default: return nil
        }

        let digits: Int
        switch rawDigits {
        case 0, 1: digits = 6
        case 2: digits = 8
        default: return nil
        }

        let kind: OTPEncodingKind
        switch rawType {
        case 0, 2: kind = .totp
        case 1: kind = .hotp
        default: return nil
        }

        var resolvedIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedUser = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = resolvedUser.firstIndex(of: ":") {
            let prefix = String(resolvedUser[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = String(resolvedUser[resolvedUser.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if resolvedIssuer.isEmpty { resolvedIssuer = prefix }
            resolvedUser = suffix
        }
        if resolvedIssuer.isEmpty {
            resolvedIssuer = resolvedUser.isEmpty ? "Account" : resolvedUser
        }

        return TOTPAccount(
            issuer: resolvedIssuer,
            username: resolvedUser,
            secret: secret,
            kind: kind,
            algorithm: algorithm,
            digits: digits,
            period: 30,
            counter: counter
        )
    }

    // MARK: - CSV Parser (Apple Passwords, Bitwarden, 1Password, Proton Pass, LastPass, Generic)

    private static func parseCSV(_ text: String, requireHeader: Bool) -> TOTPImportResult? {
        let delimiter = detectCSVDelimiter(in: text)
        let rows = parseCSVRows(text, delimiter: delimiter)
        guard !rows.isEmpty else { return nil }

        let firstRowLower = rows[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let hasHeader = firstRowLower.contains { col in
            ["otpauth", "secret", "totp", "login_totp", "one-time password", "uri", "key", "issuer", "title", "name"]
                .contains(col)
        }

        if requireHeader && !hasHeader { return nil }

        var accounts: [TOTPAccount] = []
        var skipped = 0

        if !hasHeader {
            for row in rows {
                for cell in row {
                    if let acc = parseOTPFieldValue(cell, fallbackIssuer: nil, fallbackUsername: nil) {
                        accounts.append(acc)
                    }
                }
            }
            return accounts.isEmpty
                ? nil
                : TOTPImportResult(formatLabel: "CSV Export", accounts: accounts, skippedCount: skipped, warnings: [])
        }

        let colIndex: ([String]) -> Int? = { candidates in
            for candidate in candidates {
                if let idx = firstRowLower.firstIndex(where: { $0 == candidate }) {
                    return idx
                }
            }
            for candidate in candidates {
                if let idx = firstRowLower.firstIndex(where: { $0.contains(candidate) }) {
                    return idx
                }
            }
            return nil
        }

        let otpIdx = colIndex(["otpauth", "login_totp", "totp", "one-time password", "otp", "secret", "key"])
        let issuerIdx = colIndex(["issuer", "service", "title", "name", "url", "website"])
        let urlIdx = colIndex(["url", "website", "login_uri"])
        let userIdx = colIndex(["username", "login_username", "account", "email", "user", "login"])
        let algoIdx = colIndex(["algorithm", "algo"])
        let digitsIdx = colIndex(["digits"])
        let periodIdx = colIndex(["period", "timestep", "interval"])
        let typeIdx = colIndex(["type", "kind"])
        let counterIdx = colIndex(["counter"])
        let notesIdx = colIndex(["notes", "note", "extra"])
        let tagsIdx = colIndex(["tags", "tag", "folder", "group", "grouping", "vault"])

        for row in rows.dropFirst() {
            func cell(_ idx: Int?) -> String? {
                guard let idx, row.indices.contains(idx) else { return nil }
                return nonEmpty(row[idx])
            }

            let rawTitle = (cell(issuerIdx) ?? cell(urlIdx)).map(cleanDomainIfURL)
            let rawUser = cell(userIdx)
            let note = cell(notesIdx)
            let tags = cell(tagsIdx).map {
                $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            } ?? []

            var rawOTP = cell(otpIdx)
            if rawOTP == nil {
                rawOTP = row.first {
                    let lower = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return lower.hasPrefix("otpauth://") || lower.hasPrefix("otpauth-migration://")
                }
            }
            guard let rawOTP else { continue }

            let rawType = cell(typeIdx)?.lowercased()
            let explicitKind: OTPEncodingKind = rawType == "hotp" ? .hotp : (rawType == "steam" ? .steam : .totp)
            let explicitAlgo = TOTPEncryptedBackupDecoder.parseAlgorithm(cell(algoIdx))
            let explicitDigits = cell(digitsIdx).flatMap(Int.init)
            let explicitPeriod = cell(periodIdx).flatMap(Int.init)
            let explicitCounter = cell(counterIdx).flatMap(Int64.init) ?? 0

            if let parsed = parseOTPFieldValue(
                rawOTP,
                fallbackIssuer: rawTitle,
                fallbackUsername: rawUser,
                fallbackKind: explicitKind,
                fallbackAlgo: explicitAlgo,
                fallbackDigits: explicitDigits,
                fallbackPeriod: explicitPeriod,
                fallbackCounter: explicitCounter,
                extraTags: tags,
                extraNotes: note
            ) {
                accounts.append(parsed)
            } else {
                skipped += 1
            }
        }
        guard !accounts.isEmpty || skipped > 0 else { return nil }
        return TOTPImportResult(formatLabel: "CSV Export", accounts: accounts, skippedCount: skipped, warnings: [])
    }

    private static func parseCSVRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(c)
                }
            } else {
                if c == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if c == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if c == "\r" {
                    if i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    if currentRow.contains(where: { !$0.isEmpty }) { rows.append(currentRow) }
                    currentRow = []
                    currentField = ""
                } else if c == "\n" {
                    currentRow.append(currentField)
                    if currentRow.contains(where: { !$0.isEmpty }) { rows.append(currentRow) }
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(c)
                }
            }
            i += 1
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if currentRow.contains(where: { !$0.isEmpty }) { rows.append(currentRow) }
        }
        return rows
    }

    private static func detectCSVDelimiter(in text: String) -> Character {
        let firstLine = text.prefix { $0 != "\n" && $0 != "\r" }
        let commas = firstLine.filter { $0 == "," }.count
        let semicolons = firstLine.filter { $0 == ";" }.count
        let tabs = firstLine.filter { $0 == "\t" }.count
        if tabs > commas && tabs > semicolons { return "\t" }
        if semicolons > commas { return ";" }
        return ","
    }

    // MARK: - Helpers

    private static func parseOTPFieldValue(
        _ raw: String,
        fallbackIssuer: String?,
        fallbackUsername: String?,
        fallbackKind: OTPEncodingKind = .totp,
        fallbackAlgo: TOTPAlgorithm = .sha1,
        fallbackDigits: Int? = nil,
        fallbackPeriod: Int? = nil,
        fallbackCounter: Int64 = 0,
        extraTags: [String] = [],
        extraNotes: String? = nil,
        isFavorite: Bool = false
    ) -> TOTPAccount? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("otpauth://"), var uriAccount = parseOTPAuthURI(trimmed) {
            if uriAccount.issuer.isEmpty || uriAccount.issuer == "Account", let fallbackIssuer, !fallbackIssuer.isEmpty {
                uriAccount.issuer = fallbackIssuer
            }
            if uriAccount.username.isEmpty, let fallbackUsername, !fallbackUsername.isEmpty {
                uriAccount.username = fallbackUsername
            }
            for tag in extraTags where !uriAccount.tags.contains(tag) {
                uriAccount.tags.append(tag)
            }
            if uriAccount.notes == nil, let extraNotes {
                uriAccount.notes = extraNotes
            }
            if isFavorite { uriAccount.isFavorite = true }
            return uriAccount
        }

        if trimmed.lowercased().hasPrefix("steam://") {
            let secret = String(trimmed.dropFirst("steam://".count))
            guard TOTPEngine.decodeBase32(secret) != nil else { return nil }
            return TOTPAccount(
                issuer: fallbackIssuer ?? "Steam",
                username: fallbackUsername ?? "",
                secret: secret,
                kind: .steam,
                algorithm: .sha1,
                digits: 5,
                period: 30,
                tags: extraTags,
                notes: extraNotes,
                isFavorite: isFavorite
            )
        }

        // Reject unsupported otpauth:// strings that failed URI parsing rather than treating them as raw secrets
        if trimmed.lowercased().contains("otpauth://") {
            return nil
        }

        guard TOTPEngine.decodeBase32(trimmed) != nil else { return nil }
        return TOTPAccount(
            issuer: fallbackIssuer ?? (fallbackUsername ?? "Account"),
            username: fallbackUsername ?? "",
            secret: trimmed,
            kind: fallbackKind,
            algorithm: fallbackAlgo,
            digits: fallbackDigits ?? (fallbackKind == .steam ? 5 : 6),
            period: fallbackPeriod ?? 30,
            counter: fallbackCounter,
            tags: extraTags,
            notes: extraNotes,
            isFavorite: isFavorite
        )
    }

    private static func extractURIsInArbitraryText(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"otpauth(?:-migration)?://[^\s"'<>]+"#,
            options: [.caseInsensitive]
        ) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: text) else { return nil }
            return String(text[swiftRange])
        }
    }

    private static func cleanDomainIfURL(_ value: String) -> String {
        if let url = URL(string: value), let host = url.host, !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return value
    }

    private static func nonEmpty(_ string: String?) -> String? {
        guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func stripUTF8BOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    // MARK: - Minimal Wire-Format Protobuf Reader

    private struct ProtobufReader {
        let bytes: [UInt8]
        var cursor = 0

        mutating func nextKey() throws -> (field: Int, wireType: Int)? {
            guard cursor < bytes.count else { return nil }
            let tag = try readVarint()
            return (Int(tag >> 3), Int(tag & 0x07))
        }

        mutating func readVarint() throws -> UInt64 {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while cursor < bytes.count {
                let byte = bytes[cursor]
                cursor += 1
                value |= UInt64(byte & 0x7F) << shift
                if (byte & 0x80) == 0 {
                    return value
                }
                shift += 7
                if shift >= 64 { throw TOTPCryptoError.invalidParameters }
            }
            throw TOTPCryptoError.invalidParameters
        }

        mutating func readLengthDelimited() throws -> [UInt8] {
            let length = Int(try readVarint())
            guard length >= 0, cursor + length <= bytes.count else {
                throw TOTPCryptoError.invalidParameters
            }
            let slice = Array(bytes[cursor..<(cursor + length)])
            cursor += length
            return slice
        }

        mutating func skip(wireType: Int) throws {
            switch wireType {
            case 0: _ = try readVarint()
            case 1:
                guard cursor + 8 <= bytes.count else { throw TOTPCryptoError.invalidParameters }
                cursor += 8
            case 2: _ = try readLengthDelimited()
            case 5:
                guard cursor + 4 <= bytes.count else { throw TOTPCryptoError.invalidParameters }
                cursor += 4
            default:
                throw TOTPCryptoError.invalidParameters
            }
        }
    }
}
