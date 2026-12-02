import CryptoKit
import Foundation

/// Reads and writes KDBX 4.0/4.1, KDBX 3.1, and legacy KDB 1.x files natively in Swift.
enum KdbxCodec {
    enum CodecError: LocalizedError, Equatable {
        case invalidFileSignature
        case unsupportedVersion(UInt16, UInt16)
        case unsupportedCipher(String)
        case unsupportedKdf(String)
        case missingRequiredHeader
        case corruptHeader
        case incorrectCredentials
        case corruptPayload
        case missingCredentials

        var errorDescription: String? {
            switch self {
            case .invalidFileSignature:
                return String(localized: "Selected file is not a valid KeePass (.kdbx / .kdb) database.")
            case .unsupportedVersion(let major, let minor):
                return String(localized: "Unsupported KeePass format version \(major).\(minor).")
            case .unsupportedCipher(let id):
                return String(localized: "Unsupported encryption cipher (\(id)).")
            case .unsupportedKdf(let id):
                return String(localized: "Unsupported key derivation function (\(id)).")
            case .missingRequiredHeader, .corruptHeader:
                return String(localized: "Database header is incomplete or corrupted.")
            case .incorrectCredentials:
                return String(localized: "Incorrect master password or keyfile.")
            case .corruptPayload:
                return String(localized: "Database payload integrity check failed.")
            case .missingCredentials:
                return String(localized: "At least a master password or keyfile is required.")
            }
        }
    }

    private static let sig1: UInt32 = 0x9AA2_D903
    private static let kdbxSig2: UInt32 = 0xB54B_FB67
    private static let kdb1Sig2: UInt32 = 0xB54B_FB65
    private static let headerEndMagic = Data("\r\n\r\n".utf8)
    private static let hmacBlockSize = 1 << 20

    private enum HeaderID: UInt8 {
        case end = 0
        case comment = 1
        case cipherID = 2
        case compressionFlags = 3
        case masterSeed = 4
        case transformSeed = 5
        case transformRounds = 6
        case encryptionIV = 7
        case protectedStreamKey = 8
        case streamStartBytes = 9
        case innerRandomStreamID = 10
        case kdfParameters = 11
        case publicCustomData = 12
    }

    static func read(data: Data, password: String?, keyFileData: Data?) throws -> KdbxVault {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { throw CodecError.invalidFileSignature }
        let s1 = loadLE32(bytes, 0)
        let s2 = loadLE32(bytes, 4)
        guard s1 == sig1 else { throw CodecError.invalidFileSignature }

        if s2 == kdb1Sig2 {
            let keyDigest = try keyFileData.map { try KdbxKeyFile.digest(from: $0, checkForXml: false) }
            return try decodeKdb1(bytes: bytes, password: password, keyFileDigest: keyDigest)
        }
        guard s2 == kdbxSig2 else { throw CodecError.invalidFileSignature }

        let minor = loadLE16(bytes, 8)
        let major = loadLE16(bytes, 10)
        let keyDigest = try keyFileData.map { try KdbxKeyFile.digest(from: $0, checkForXml: true) }

        if major == 4, minor <= 1 {
            return try decodeKdbx4(
                bytes: bytes, minor: minor, password: password, keyFileDigest: keyDigest)
        }
        if major == 3, minor <= 1 {
            return try decodeKdbx3(
                bytes: bytes, minor: minor, password: password, keyFileDigest: keyDigest)
        }
        throw CodecError.unsupportedVersion(major, minor)
    }

    static func write(vault: KdbxVault, password: String?, keyFileData: Data?) throws -> Data {
        let hasPassword = password != nil && !(password?.isEmpty ?? true)
        let hasKeyFile = keyFileData != nil
        guard hasPassword || hasKeyFile else { throw CodecError.missingCredentials }

        switch vault.format {
        case .kdbx4:
            let keyDigest = try keyFileData.map { try KdbxKeyFile.digest(from: $0, checkForXml: true) }
            return try encodeKdbx4(vault: vault, password: password, keyFileDigest: keyDigest)
        case .kdbx3:
            let keyDigest = try keyFileData.map { try KdbxKeyFile.digest(from: $0, checkForXml: true) }
            return try encodeKdbx3(vault: vault, password: password, keyFileDigest: keyDigest)
        case .kdb1:
            let keyDigest = try keyFileData.map { try KdbxKeyFile.digest(from: $0, checkForXml: false) }
            return try encodeKdb1(vault: vault, password: password, keyFileDigest: keyDigest)
        }
    }

    // MARK: - KDBX 4.0 / 4.1

    private static func decodeKdbx4(
        bytes: [UInt8], minor: UInt16, password: String?, keyFileDigest: Data?
    ) throws -> KdbxVault {
        var offset = 12
        var headers: [UInt8: Data] = [:]

        while true {
            guard offset + 5 <= bytes.count else { throw CodecError.corruptHeader }
            let id = bytes[offset]
            let length = Int(loadLE32(bytes, offset + 1))
            offset += 5
            guard length >= 0, offset + length <= bytes.count else { throw CodecError.corruptHeader }
            let payload = Data(bytes[offset..<(offset + length)])
            offset += length
            if id == HeaderID.end.rawValue { break }
            headers[id] = payload
        }

        let headerBytes = Data(bytes[0..<offset])
        guard offset + 64 <= bytes.count else { throw CodecError.corruptHeader }
        let expectedHeaderHash = Data(bytes[offset..<(offset + 32)])
        let expectedHeaderHmac = Data(bytes[(offset + 32)..<(offset + 64)])
        offset += 64

        guard Data(SHA256.hash(data: headerBytes)) == expectedHeaderHash else {
            throw CodecError.corruptHeader
        }

        guard let masterSeed = headers[HeaderID.masterSeed.rawValue], masterSeed.count == 32,
              let iv = headers[HeaderID.encryptionIV.rawValue],
              let kdfRaw = headers[HeaderID.kdfParameters.rawValue],
              let cipherData = headers[HeaderID.cipherID.rawValue], cipherData.count == 16
        else { throw CodecError.missingRequiredHeader }

        let cipherUUID = uuidFromBytes(cipherData)
        guard let cipher = KdbxVault.Cipher(uuid: cipherUUID) else {
            throw CodecError.unsupportedCipher(cipherUUID.uuidString)
        }

        let kdfDict = try KdbxVariantDictionary.decode(kdfRaw)
        let parsedKdf = try parseKdfParameters(kdfDict)
        let compositeKey = KdbxKeyFile.compositeKey(
            password: password, keyFileDigest: keyFileDigest, isKdb1: false)
        let transformKey = try deriveKdfKey(kdf: parsedKdf.config, compositeKey: compositeKey)
        let masterKey = deriveMasterKey(masterSeed: masterSeed, transformKey: transformKey)
        let hmacKey = deriveHmacKey(masterSeed: masterSeed, transformKey: transformKey)

        let actualHeaderHmac = computeBlockHmac(
            data: headerBytes, hmacKey: hmacKey, blockIndex: UInt64.max, includeMetadata: false)
        guard actualHeaderHmac == expectedHeaderHmac else {
            throw CodecError.incorrectCredentials
        }

        let encryptedPayload = try decodeHmacBlockStream(
            bytes: Array(bytes[offset..<bytes.count]), hmacKey: hmacKey)
        let decrypted = try decryptOuter(
            encryptedPayload, cipher: cipher, key: masterKey, iv: iv)

        let compressionFlags = headers[HeaderID.compressionFlags.rawValue].map {
            loadLE32([UInt8]($0), 0)
        } ?? 1
        let isCompressed = compressionFlags == 1
        let decompressed = isCompressed ? try Zlib.gunzip(decrypted) : decrypted

        let inner = try parseInnerHeaders(decompressed)
        var extraHeaders = headers
        for known in [
            HeaderID.cipherID, .compressionFlags, .masterSeed, .encryptionIV, .kdfParameters
        ] {
            extraHeaders.removeValue(forKey: known.rawValue)
        }

        return try KdbxXmlCodec.decode(
            xmlData: inner.xmlData,
            format: .kdbx4,
            versionMinor: minor,
            cipher: cipher,
            kdf: parsedKdf.config,
            isCompressed: isCompressed,
            innerStreamKind: inner.streamKind,
            innerStreamKey: inner.streamKey,
            v4Attachments: inner.attachments,
            extraHeaderEntries: extraHeaders,
            kdfExtraParameters: parsedKdf.extra)
    }

    private static func encodeKdbx4(
        vault: KdbxVault, password: String?, keyFileDigest: Data?
    ) throws -> Data {
        let masterSeed = KdbxVault.randomBytes(32)
        let iv = KdbxVault.randomBytes(vault.cipher == .chaCha20 ? 12 : 16)
        let streamKind: KdbxVault.InnerStreamKind = switch vault.innerStreamKind {
        case .plaintext: .plaintext
        case .salsa20: .salsa20
        case .chaCha20, .arc4: .chaCha20
        }
        let streamKey = KdbxVault.randomBytes(streamKind == .salsa20 ? 32 : 64)
        let freshKdf = refreshKdfSalt(vault.kdf)

        let compositeKey = KdbxKeyFile.compositeKey(
            password: password, keyFileDigest: keyFileDigest, isKdb1: false)
        let transformKey = try deriveKdfKey(kdf: freshKdf, compositeKey: compositeKey)
        let masterKey = deriveMasterKey(masterSeed: masterSeed, transformKey: transformKey)
        let hmacKey = deriveHmacKey(masterSeed: masterSeed, transformKey: transformKey)

        let xmlResult = try KdbxXmlCodec.encode(
            vault: vault, streamKind: streamKind, innerStreamKey: streamKey)
        var plaintext = serializeInnerHeaders(
            streamKind: streamKind, streamKey: streamKey, attachments: xmlResult.attachmentPool)
        plaintext.append(xmlResult.xmlData)

        let payload = vault.isCompressed ? try Zlib.gzip(plaintext) : plaintext
        let encrypted = try encryptOuter(payload, cipher: vault.cipher, key: masterKey, iv: iv)
        let hmacPayload = encodeHmacBlockStream(encrypted, hmacKey: hmacKey)

        var headerMap = vault.extraHeaderEntries
        headerMap[HeaderID.cipherID.rawValue] = uuidBytes(vault.cipher.uuid)
        headerMap[HeaderID.compressionFlags.rawValue] = le32Data(vault.isCompressed ? 1 : 0)
        headerMap[HeaderID.masterSeed.rawValue] = masterSeed
        headerMap[HeaderID.encryptionIV.rawValue] = iv
        headerMap[HeaderID.kdfParameters.rawValue] = encodeKdfParameters(
            freshKdf, extra: vault.kdfExtraParameters)

        var headerBytes = Data()
        headerBytes.append(le32Data(sig1))
        headerBytes.append(le32Data(kdbxSig2))
        headerBytes.append(le16Data(max(vault.versionMinor, 0)))
        headerBytes.append(le16Data(4))

        for key in headerMap.keys.sorted() {
            if let value = headerMap[key] {
                headerBytes.append(key)
                headerBytes.append(le32Data(UInt32(value.count)))
                headerBytes.append(value)
            }
        }
        headerBytes.append(HeaderID.end.rawValue)
        headerBytes.append(le32Data(UInt32(headerEndMagic.count)))
        headerBytes.append(headerEndMagic)

        let headerHash = Data(SHA256.hash(data: headerBytes))
        let headerHmac = computeBlockHmac(
            data: headerBytes, hmacKey: hmacKey, blockIndex: UInt64.max, includeMetadata: false)

        var out = headerBytes
        out.append(headerHash)
        out.append(headerHmac)
        out.append(hmacPayload)
        return out
    }

    // MARK: - KDBX 3.1

    private static func decodeKdbx3(
        bytes: [UInt8], minor: UInt16, password: String?, keyFileDigest: Data?
    ) throws -> KdbxVault {
        var offset = 12
        var headers: [UInt8: Data] = [:]

        while true {
            guard offset + 3 <= bytes.count else { throw CodecError.corruptHeader }
            let id = bytes[offset]
            let length = Int(loadLE16(bytes, offset + 1))
            offset += 3
            guard length >= 0, offset + length <= bytes.count else { throw CodecError.corruptHeader }
            let payload = Data(bytes[offset..<(offset + length)])
            offset += length
            if id == HeaderID.end.rawValue { break }
            headers[id] = payload
        }

        let headerHash = Data(SHA256.hash(data: Data(bytes[0..<offset]))).base64EncodedString()
        guard let masterSeed = headers[HeaderID.masterSeed.rawValue], masterSeed.count == 32,
              let transformSeed = headers[HeaderID.transformSeed.rawValue], transformSeed.count == 32,
              let roundsData = headers[HeaderID.transformRounds.rawValue], roundsData.count == 8,
              let iv = headers[HeaderID.encryptionIV.rawValue],
              let startBytes = headers[HeaderID.streamStartBytes.rawValue],
              let cipherData = headers[HeaderID.cipherID.rawValue], cipherData.count == 16
        else { throw CodecError.missingRequiredHeader }

        let rounds = loadLE64([UInt8](roundsData), 0)
        let cipherUUID = uuidFromBytes(cipherData)
        guard let cipher = KdbxVault.Cipher(uuid: cipherUUID) else {
            throw CodecError.unsupportedCipher(cipherUUID.uuidString)
        }

        let compositeKey = KdbxKeyFile.compositeKey(
            password: password, keyFileDigest: keyFileDigest, isKdb1: false)
        let transformKey = try KdbxAesCipher.deriveTransformKey(
            compositeKey: compositeKey, seed: transformSeed, rounds: rounds)
        let masterKey = deriveMasterKey(masterSeed: masterSeed, transformKey: transformKey)

        let encrypted = Data(bytes[offset..<bytes.count])
        let decrypted = try decryptOuter(encrypted, cipher: cipher, key: masterKey, iv: iv)
        guard decrypted.count >= startBytes.count,
              decrypted.prefix(startBytes.count) == startBytes
        else { throw CodecError.incorrectCredentials }

        let blocksPayload = try decodeHashedBlockStream(
            bytes: Array(decrypted.dropFirst(startBytes.count)))
        let compressionFlags = headers[HeaderID.compressionFlags.rawValue].map {
            loadLE32([UInt8]($0), 0)
        } ?? 1
        let isCompressed = compressionFlags == 1
        let xmlData = isCompressed ? try Zlib.gunzip(blocksPayload) : blocksPayload

        let streamIDRaw = headers[HeaderID.innerRandomStreamID.rawValue].map {
            loadLE32([UInt8]($0), 0)
        } ?? KdbxVault.InnerStreamKind.salsa20.rawValue
        let streamKind = KdbxVault.InnerStreamKind(rawValue: streamIDRaw) ?? .salsa20
        let streamKey = headers[HeaderID.protectedStreamKey.rawValue] ?? Data()

        var extraHeaders = headers
        for known in [
            HeaderID.cipherID, .compressionFlags, .masterSeed, .transformSeed,
            .transformRounds, .encryptionIV, .protectedStreamKey, .streamStartBytes,
            .innerRandomStreamID
        ] {
            extraHeaders.removeValue(forKey: known.rawValue)
        }

        let vault = try KdbxXmlCodec.decode(
            xmlData: xmlData,
            format: .kdbx3,
            versionMinor: minor,
            cipher: cipher,
            kdf: .aes(seed: transformSeed, rounds: rounds, kdbx4: false),
            isCompressed: isCompressed,
            innerStreamKind: streamKind,
            innerStreamKey: streamKey,
            v4Attachments: [],
            extraHeaderEntries: extraHeaders,
            kdfExtraParameters: [:])

        if let xmlHash = vault.metadata.headerHash, !xmlHash.isEmpty, xmlHash != headerHash {
            throw CodecError.corruptHeader
        }
        return vault
    }

    private static func encodeKdbx3(
        vault: KdbxVault, password: String?, keyFileDigest: Data?
    ) throws -> Data {
        let masterSeed = KdbxVault.randomBytes(32)
        let transformSeed = KdbxVault.randomBytes(32)
        let rounds: UInt64 = switch vault.kdf {
        case .aes(_, let r, _): max(1, r)
        default: 60_000
        }
        let iv = KdbxVault.randomBytes(vault.cipher == .chaCha20 ? 12 : 16)
        let startBytes = KdbxVault.randomBytes(32)
        let streamKind: KdbxVault.InnerStreamKind = vault.innerStreamKind == .plaintext
            ? .plaintext
            : .salsa20
        let streamKey = KdbxVault.randomBytes(32)

        var headerMap = vault.extraHeaderEntries
        headerMap[HeaderID.cipherID.rawValue] = uuidBytes(vault.cipher.uuid)
        headerMap[HeaderID.compressionFlags.rawValue] = le32Data(vault.isCompressed ? 1 : 0)
        headerMap[HeaderID.masterSeed.rawValue] = masterSeed
        headerMap[HeaderID.transformSeed.rawValue] = transformSeed
        headerMap[HeaderID.transformRounds.rawValue] = le64Data(rounds)
        headerMap[HeaderID.encryptionIV.rawValue] = iv
        headerMap[HeaderID.protectedStreamKey.rawValue] = streamKey
        headerMap[HeaderID.streamStartBytes.rawValue] = startBytes
        headerMap[HeaderID.innerRandomStreamID.rawValue] = le32Data(streamKind.rawValue)

        var headerBytes = Data()
        headerBytes.append(le32Data(sig1))
        headerBytes.append(le32Data(kdbxSig2))
        headerBytes.append(le16Data(max(vault.versionMinor, 1)))
        headerBytes.append(le16Data(3))

        for key in headerMap.keys.sorted() {
            if let value = headerMap[key] {
                headerBytes.append(key)
                headerBytes.append(le16Data(UInt16(value.count)))
                headerBytes.append(value)
            }
        }
        headerBytes.append(HeaderID.end.rawValue)
        headerBytes.append(le16Data(UInt16(headerEndMagic.count)))
        headerBytes.append(headerEndMagic)

        let headerHash = Data(SHA256.hash(data: headerBytes)).base64EncodedString()
        let xmlResult = try KdbxXmlCodec.encode(
            vault: vault, streamKind: streamKind, innerStreamKey: streamKey,
            headerHashBase64: headerHash)
        let compressedXml = vault.isCompressed ? try Zlib.gzip(xmlResult.xmlData) : xmlResult.xmlData

        var toEncrypt = Data(startBytes)
        toEncrypt.append(encodeHashedBlockStream(compressedXml))

        let compositeKey = KdbxKeyFile.compositeKey(
            password: password, keyFileDigest: keyFileDigest, isKdb1: false)
        let transformKey = try KdbxAesCipher.deriveTransformKey(
            compositeKey: compositeKey, seed: transformSeed, rounds: rounds)
        let masterKey = deriveMasterKey(masterSeed: masterSeed, transformKey: transformKey)
        let encrypted = try encryptOuter(toEncrypt, cipher: vault.cipher, key: masterKey, iv: iv)

        var out = headerBytes
        out.append(encrypted)
        return out
    }

    // MARK: - Legacy KDB 1.x

    private static func decodeKdb1(
        bytes: [UInt8], password: String?, keyFileDigest: Data?
    ) throws -> KdbxVault {
        guard bytes.count >= 124 else { throw CodecError.corruptHeader }
        let flags = loadLE32(bytes, 8)
        let masterSeed = Data(bytes[16..<32])
        let iv = Data(bytes[32..<48])
        let numGroups = Int(loadLE32(bytes, 48))
        let numEntries = Int(loadLE32(bytes, 52))
        let contentsHash = Data(bytes[56..<88])
        let transformSeed = Data(bytes[88..<120])
        let rounds = UInt64(loadLE32(bytes, 120))

        let cipher: KdbxVault.Cipher
        if (flags & 2) != 0 {
            cipher = .aes256
        } else if (flags & 8) != 0 {
            cipher = .twofish
        } else {
            throw CodecError.unsupportedCipher("KDB1 flags=\(flags)")
        }

        let compositeKey = KdbxKeyFile.compositeKey(
            password: password, keyFileDigest: keyFileDigest, isKdb1: true)
        let transformKey = try KdbxAesCipher.deriveTransformKey(
            compositeKey: compositeKey, seed: transformSeed, rounds: rounds)
        let masterKey = deriveMasterKey(masterSeed: masterSeed, transformKey: transformKey)

        let ct = Data(bytes[124..<bytes.count])
        let pt: Data
        do {
            pt = try decryptOuter(ct, cipher: cipher, key: masterKey, iv: iv)
        } catch {
            throw CodecError.incorrectCredentials
        }
        guard Data(SHA256.hash(data: pt)) == contentsHash else {
            throw CodecError.incorrectCredentials
        }

        let ptBytes = [UInt8](pt)
        var pos = 0
        var parsedGroups: [(group: KdbxVault.Group, level: UInt16, id: UInt32)] = []
        for _ in 0..<numGroups {
            let parsed = try readKdb1Group(bytes: ptBytes, offset: &pos)
            parsedGroups.append(parsed)
        }

        var groupEntries: [UInt32: [KdbxVault.Entry]] = [:]
        for _ in 0..<numEntries {
            let entry = try readKdb1Entry(bytes: ptBytes, offset: &pos)
            if entry.title == "Meta-Info" && entry.username == "SYSTEM" && entry.url == "$" {
                continue
            }
            let gid = entry.kdb1GroupId ?? 0
            groupEntries[gid, default: []].append(entry)
        }

        var root = KdbxVault.Group(name: "Database", iconId: 49)
        var stack: [(level: Int, group: KdbxVault.Group)] = [(-1, root)]

        for item in parsedGroups {
            var grp = item.group
            grp.entries = groupEntries[item.id] ?? []
            let lvl = Int(item.level)
            while stack.count > 1, let last = stack.last, last.level >= lvl {
                let completed = stack.removeLast()
                stack[stack.count - 1].group.subgroups.append(completed.group)
            }
            stack.append((lvl, grp))
        }
        while stack.count > 1 {
            let completed = stack.removeLast()
            stack[stack.count - 1].group.subgroups.append(completed.group)
        }
        root = stack[0].group

        return KdbxVault(
            format: .kdb1,
            versionMinor: 0,
            cipher: cipher,
            kdf: .aes(seed: transformSeed, rounds: rounds, kdbx4: false),
            isCompressed: false,
            innerStreamKind: .plaintext,
            extraHeaderEntries: [:],
            kdfExtraParameters: [:],
            metadata: KdbxVault.Metadata(),
            rootGroup: root,
            deletedObjects: [],
            rootUnmanagedChildren: [])
    }

    private static func encodeKdb1(
        vault: KdbxVault, password: String?, keyFileDigest: Data?
    ) throws -> Data {
        var flatGroups: [(group: KdbxVault.Group, level: UInt16, id: UInt32)] = []
        var flatEntries: [(entry: KdbxVault.Entry, groupId: UInt32)] = []
        var nextGroupId: UInt32 = 1

        func flatten(_ group: KdbxVault.Group, level: Int, includeSelf: Bool) {
            let gid: UInt32
            if includeSelf {
                gid = group.kdb1GroupId ?? nextGroupId
                nextGroupId = max(nextGroupId + 1, gid + 1)
                flatGroups.append((group, UInt16(max(0, level)), gid))
            } else {
                gid = nextGroupId
                if !group.entries.isEmpty {
                    nextGroupId += 1
                    flatGroups.append((group, 0, gid))
                }
            }
            for entry in group.entries {
                flatEntries.append((entry, gid))
            }
            for sub in group.subgroups {
                flatten(sub, level: includeSelf ? level + 1 : 0, includeSelf: true)
            }
        }
        flatten(vault.rootGroup, level: 0, includeSelf: !vault.rootGroup.subgroups.isEmpty ? false : true)
        if flatGroups.isEmpty {
            flatGroups.append((vault.rootGroup, 0, 1))
        }

        var pt = Data()
        for item in flatGroups {
            pt.append(writeKdb1Group(item.group, id: item.id, level: item.level))
        }
        for item in flatEntries {
            pt.append(writeKdb1Entry(item.entry, groupId: item.groupId))
        }

        let contentsHash = Data(SHA256.hash(data: pt))
        let masterSeed = KdbxVault.randomBytes(16)
        let iv = KdbxVault.randomBytes(16)
        let transformSeed = KdbxVault.randomBytes(32)
        let rounds: UInt64 = switch vault.kdf {
        case .aes(_, let r, _): max(1, min(UInt64(UInt32.max), r))
        default: 60_000
        }
        let compositeKey = KdbxKeyFile.compositeKey(
            password: password, keyFileDigest: keyFileDigest, isKdb1: true)
        let transformKey = try KdbxAesCipher.deriveTransformKey(
            compositeKey: compositeKey, seed: transformSeed, rounds: rounds)
        let masterKey = deriveMasterKey(masterSeed: masterSeed, transformKey: transformKey)
        let targetCipher: KdbxVault.Cipher = vault.cipher == .twofish ? .twofish : .aes256
        let flags: UInt32 = 1 | (targetCipher == .twofish ? 8 : 2)
        let ct = try encryptOuter(pt, cipher: targetCipher, key: masterKey, iv: iv)

        var header = Data()
        header.append(le32Data(sig1))
        header.append(le32Data(kdb1Sig2))
        header.append(le32Data(flags))
        header.append(le32Data(0x0003_0003))
        header.append(masterSeed)
        header.append(iv)
        header.append(le32Data(UInt32(flatGroups.count)))
        header.append(le32Data(UInt32(flatEntries.count)))
        header.append(contentsHash)
        header.append(transformSeed)
        header.append(le32Data(UInt32(rounds)))
        header.append(ct)
        return header
    }

    private static func readKdb1Group(
        bytes: [UInt8], offset: inout Int
    ) throws -> (group: KdbxVault.Group, level: UInt16, id: UInt32) {
        var group = KdbxVault.Group(name: "")
        var level: UInt16 = 0
        var gid: UInt32 = 0
        while true {
            guard offset + 6 <= bytes.count else { throw CodecError.corruptPayload }
            let type = loadLE16(bytes, offset)
            let len = Int(loadLE32(bytes, offset + 2))
            offset += 6
            if type == 0xFFFF { break }
            guard len >= 0, offset + len <= bytes.count else { throw CodecError.corruptPayload }
            let slice = Array(bytes[offset..<(offset + len)])
            offset += len
            switch type {
            case 0x0001 where slice.count >= 4:
                gid = loadLE32(slice, 0)
                group.kdb1GroupId = gid
            case 0x0002:
                group.name = cString(slice)
            case 0x0003 where slice.count == 5:
                group.times.creationTime = decodeKdb1Date(slice) ?? group.times.creationTime
            case 0x0004 where slice.count == 5:
                group.times.lastModificationTime = decodeKdb1Date(slice) ?? group.times.lastModificationTime
            case 0x0005 where slice.count == 5:
                group.times.lastAccessTime = decodeKdb1Date(slice) ?? group.times.lastAccessTime
            case 0x0006 where slice.count == 5:
                group.times.expiryTime = decodeKdb1Date(slice)
            case 0x0007 where slice.count >= 4:
                group.iconId = Int(loadLE32(slice, 0))
            case 0x0008 where slice.count >= 2:
                level = loadLE16(slice, 0)
            default: break
            }
        }
        return (group, level, gid)
    }

    private static func readKdb1Entry(bytes: [UInt8], offset: inout Int) throws -> KdbxVault.Entry {
        var entry = KdbxVault.Entry()
        var binaryName: String?
        var binaryData: Data?
        while true {
            guard offset + 6 <= bytes.count else { throw CodecError.corruptPayload }
            let type = loadLE16(bytes, offset)
            let len = Int(loadLE32(bytes, offset + 2))
            offset += 6
            if type == 0xFFFF { break }
            guard len >= 0, offset + len <= bytes.count else { throw CodecError.corruptPayload }
            let slice = Array(bytes[offset..<(offset + len)])
            offset += len
            switch type {
            case 0x0001 where slice.count == 16:
                entry.uuid = uuidFromBytes(Data(slice))
            case 0x0002 where slice.count >= 4:
                entry.kdb1GroupId = loadLE32(slice, 0)
            case 0x0003 where slice.count >= 4:
                entry.iconId = Int(loadLE32(slice, 0))
            case 0x0004: entry.title = cString(slice)
            case 0x0005: entry.url = cString(slice)
            case 0x0006: entry.username = cString(slice)
            case 0x0007: entry.password = cString(slice)
            case 0x0008: entry.notes = cString(slice)
            case 0x0009 where slice.count == 5:
                entry.times.creationTime = decodeKdb1Date(slice) ?? entry.times.creationTime
            case 0x000A where slice.count == 5:
                entry.times.lastModificationTime = decodeKdb1Date(slice) ?? entry.times.lastModificationTime
            case 0x000B where slice.count == 5:
                entry.times.lastAccessTime = decodeKdb1Date(slice) ?? entry.times.lastAccessTime
            case 0x000C where slice.count == 5:
                entry.times.expiryTime = decodeKdb1Date(slice)
            case 0x000D: binaryName = cString(slice)
            case 0x000E: binaryData = Data(slice)
            default: break
            }
        }
        if let binaryName, !binaryName.isEmpty, let binaryData {
            entry.attachments.append(KdbxVault.Attachment(filename: binaryName, data: binaryData))
        }
        return entry
    }

    private static func writeKdb1Group(_ group: KdbxVault.Group, id: UInt32, level: UInt16) -> Data {
        var out = Data()
        func field(_ type: UInt16, _ data: Data) {
            out.append(le16Data(type))
            out.append(le32Data(UInt32(data.count)))
            out.append(data)
        }
        field(0x0001, le32Data(id))
        field(0x0002, cData(group.name))
        field(0x0003, encodeKdb1Date(group.times.creationTime))
        field(0x0004, encodeKdb1Date(group.times.lastModificationTime))
        field(0x0005, encodeKdb1Date(group.times.lastAccessTime))
        field(0x0006, encodeKdb1Date(group.times.expiryTime))
        field(0x0007, le32Data(UInt32(group.iconId ?? 48)))
        field(0x0008, le16Data(level))
        field(0x0009, le32Data(0))
        field(0xFFFF, Data())
        return out
    }

    private static func writeKdb1Entry(_ entry: KdbxVault.Entry, groupId: UInt32) -> Data {
        var out = Data()
        func field(_ type: UInt16, _ data: Data) {
            out.append(le16Data(type))
            out.append(le32Data(UInt32(data.count)))
            out.append(data)
        }
        field(0x0001, uuidBytes(entry.uuid))
        field(0x0002, le32Data(groupId))
        field(0x0003, le32Data(UInt32(entry.iconId ?? 0)))
        field(0x0004, cData(entry.title))
        field(0x0005, cData(entry.url))
        field(0x0006, cData(entry.username))
        field(0x0007, cData(entry.password))
        field(0x0008, cData(entry.notes))
        field(0x0009, encodeKdb1Date(entry.times.creationTime))
        field(0x000A, encodeKdb1Date(entry.times.lastModificationTime))
        field(0x000B, encodeKdb1Date(entry.times.lastAccessTime))
        field(0x000C, encodeKdb1Date(entry.times.expiryTime))
        if let firstAtt = entry.attachments.first {
            field(0x000D, cData(firstAtt.filename))
            field(0x000E, firstAtt.data)
        }
        field(0xFFFF, Data())
        return out
    }

    // MARK: - Crypto & Stream Helpers

    private static func parseKdfParameters(
        _ dict: [String: KdbxVariantDictionary.Value]
    ) throws -> (config: KdbxVault.KdfConfig, extra: [String: KdbxVariantDictionary.Value]) {
        guard let uuidBytes = dict["$UUID"]?.dataValue, uuidBytes.count == 16 else {
            throw CodecError.missingRequiredHeader
        }
        let kdfUUID = uuidFromBytes(uuidBytes)
        var extra = dict
        for key in ["$UUID", "S", "P", "I", "V", "M", "K", "A", "R"] {
            extra.removeValue(forKey: key)
        }

        if kdfUUID == KdbxVault.KdfConfig.argon2idUUID || kdfUUID == KdbxVault.KdfConfig.argon2dUUID {
            guard let salt = dict["S"]?.dataValue else { throw CodecError.missingRequiredHeader }
            let parallelism = dict["P"]?.uint32Value ?? 2
            let memory = dict["M"]?.uint64Value ?? (16 * 1024 * 1024)
            let iterations = dict["I"]?.uint64Value ?? 2
            let secretKey = dict["K"]?.dataValue
            let assocData = dict["A"]?.dataValue
            let config: KdbxVault.KdfConfig = kdfUUID == KdbxVault.KdfConfig.argon2idUUID
                ? .argon2id(
                    salt: salt, memoryBytes: memory, iterations: iterations,
                    parallelism: parallelism, secretKey: secretKey, assocData: assocData)
                : .argon2d(
                    salt: salt, memoryBytes: memory, iterations: iterations,
                    parallelism: parallelism, secretKey: secretKey, assocData: assocData)
            return (config, extra)
        }
        if kdfUUID == KdbxVault.KdfConfig.aesKdbx4UUID || kdfUUID == KdbxVault.KdfConfig.aesKdbx3UUID {
            guard let salt = dict["S"]?.dataValue else { throw CodecError.missingRequiredHeader }
            let rounds = dict["R"]?.uint64Value ?? 60_000
            return (.aes(seed: salt, rounds: rounds, kdbx4: true), extra)
        }
        throw CodecError.unsupportedKdf(kdfUUID.uuidString)
    }

    private static func encodeKdfParameters(
        _ kdf: KdbxVault.KdfConfig,
        extra: [String: KdbxVariantDictionary.Value]
    ) -> Data {
        var dict = extra
        switch kdf {
        case .argon2id(let salt, let mem, let iters, let lanes, let secret, let ad):
            dict["$UUID"] = .data(uuidBytes(KdbxVault.KdfConfig.argon2idUUID))
            dict["S"] = .data(salt)
            dict["P"] = .uint32(lanes)
            dict["M"] = .uint64(mem)
            dict["I"] = .uint64(iters)
            dict["V"] = .uint32(19)
            if let secret { dict["K"] = .data(secret) }
            if let ad { dict["A"] = .data(ad) }
        case .argon2d(let salt, let mem, let iters, let lanes, let secret, let ad):
            dict["$UUID"] = .data(uuidBytes(KdbxVault.KdfConfig.argon2dUUID))
            dict["S"] = .data(salt)
            dict["P"] = .uint32(lanes)
            dict["M"] = .uint64(mem)
            dict["I"] = .uint64(iters)
            dict["V"] = .uint32(19)
            if let secret { dict["K"] = .data(secret) }
            if let ad { dict["A"] = .data(ad) }
        case .aes(let seed, let rounds, _):
            dict["$UUID"] = .data(uuidBytes(KdbxVault.KdfConfig.aesKdbx4UUID))
            dict["S"] = .data(seed)
            dict["R"] = .uint64(rounds)
        }
        return KdbxVariantDictionary.encode(dict)
    }

    private static func refreshKdfSalt(_ kdf: KdbxVault.KdfConfig) -> KdbxVault.KdfConfig {
        switch kdf {
        case .argon2id(_, let mem, let iters, let lanes, let secret, let ad):
            return .argon2id(
                salt: KdbxVault.randomBytes(32), memoryBytes: mem, iterations: iters,
                parallelism: lanes, secretKey: secret, assocData: ad)
        case .argon2d(_, let mem, let iters, let lanes, let secret, let ad):
            return .argon2d(
                salt: KdbxVault.randomBytes(32), memoryBytes: mem, iterations: iters,
                parallelism: lanes, secretKey: secret, assocData: ad)
        case .aes(_, let rounds, let kdbx4):
            return .aes(seed: KdbxVault.randomBytes(32), rounds: rounds, kdbx4: kdbx4)
        }
    }

    private static func deriveKdfKey(kdf: KdbxVault.KdfConfig, compositeKey: Data) throws -> Data {
        switch kdf {
        case .argon2id(let salt, let mem, let iters, let lanes, let secret, let ad):
            let out = try KdbxArgon2.derive(
                password: [UInt8](compositeKey), salt: [UInt8](salt), variant: .argon2id,
                memoryBytes: mem, iterations: iters, parallelism: lanes,
                secretKey: secret.map { [UInt8]($0) } ?? [],
                associatedData: ad.map { [UInt8]($0) } ?? [],
                outputLength: 32)
            return Data(out)
        case .argon2d(let salt, let mem, let iters, let lanes, let secret, let ad):
            let out = try KdbxArgon2.derive(
                password: [UInt8](compositeKey), salt: [UInt8](salt), variant: .argon2d,
                memoryBytes: mem, iterations: iters, parallelism: lanes,
                secretKey: secret.map { [UInt8]($0) } ?? [],
                associatedData: ad.map { [UInt8]($0) } ?? [],
                outputLength: 32)
            return Data(out)
        case .aes(let seed, let rounds, _):
            return try KdbxAesCipher.deriveTransformKey(
                compositeKey: compositeKey, seed: seed, rounds: rounds)
        }
    }

    private static func deriveMasterKey(masterSeed: Data, transformKey: Data) -> Data {
        var hasher = SHA256()
        hasher.update(data: masterSeed)
        hasher.update(data: transformKey)
        return Data(hasher.finalize())
    }

    private static func deriveHmacKey(masterSeed: Data, transformKey: Data) -> Data {
        var hasher = SHA512()
        hasher.update(data: masterSeed)
        hasher.update(data: transformKey)
        hasher.update(data: Data([0x01]))
        return Data(hasher.finalize())
    }

    private static func computeBlockHmac(
        data: Data, hmacKey: Data, blockIndex: UInt64, includeMetadata: Bool
    ) -> Data {
        var sha = SHA512()
        sha.update(data: le64Data(blockIndex))
        sha.update(data: hmacKey)
        let blockKey = Data(sha.finalize())

        var mac = HMAC<SHA256>(key: SymmetricKey(data: blockKey))
        if includeMetadata {
            mac.update(data: le64Data(blockIndex))
            mac.update(data: le32Data(UInt32(data.count)))
        }
        if !data.isEmpty {
            mac.update(data: data)
        }
        return Data(mac.finalize())
    }

    private static func decodeHmacBlockStream(bytes: [UInt8], hmacKey: Data) throws -> Data {
        var offset = 0
        var blockIndex: UInt64 = 0
        var out = Data()

        while offset < bytes.count {
            guard offset + 36 <= bytes.count else { throw CodecError.corruptPayload }
            let expectedMac = Data(bytes[offset..<(offset + 32)])
            let length = Int(loadLE32(bytes, offset + 32))
            offset += 36
            guard length >= 0, offset + length <= bytes.count else { throw CodecError.corruptPayload }
            let blockData = Data(bytes[offset..<(offset + length)])
            offset += length

            let actualMac = computeBlockHmac(
                data: blockData, hmacKey: hmacKey, blockIndex: blockIndex, includeMetadata: true)
            guard actualMac == expectedMac else { throw CodecError.corruptPayload }

            if length == 0 { break }
            out.append(blockData)
            blockIndex += 1
        }
        return out
    }

    private static func encodeHmacBlockStream(_ data: Data, hmacKey: Data) -> Data {
        var out = Data()
        var blockIndex: UInt64 = 0
        var offset = 0
        while offset < data.count {
            let chunkLen = min(hmacBlockSize, data.count - offset)
            let chunk = data.subdata(in: offset..<(offset + chunkLen))
            let mac = computeBlockHmac(
                data: chunk, hmacKey: hmacKey, blockIndex: blockIndex, includeMetadata: true)
            out.append(mac)
            out.append(le32Data(UInt32(chunkLen)))
            out.append(chunk)
            offset += chunkLen
            blockIndex += 1
        }
        let endMac = computeBlockHmac(
            data: Data(), hmacKey: hmacKey, blockIndex: blockIndex, includeMetadata: true)
        out.append(endMac)
        out.append(le32Data(0))
        return out
    }

    private static func decodeHashedBlockStream(bytes: [UInt8]) throws -> Data {
        var offset = 0
        var expectedIndex: UInt32 = 0
        var out = Data()

        while offset < bytes.count {
            guard offset + 40 <= bytes.count else { throw CodecError.corruptPayload }
            let index = loadLE32(bytes, offset)
            let expectedHash = Data(bytes[(offset + 4)..<(offset + 36)])
            let length = Int(loadLE32(bytes, offset + 36))
            offset += 40
            guard index == expectedIndex, length >= 0, offset + length <= bytes.count else {
                throw CodecError.corruptPayload
            }
            if length == 0 { break }
            let block = Data(bytes[offset..<(offset + length)])
            offset += length
            guard Data(SHA256.hash(data: block)) == expectedHash else {
                throw CodecError.corruptPayload
            }
            out.append(block)
            expectedIndex += 1
        }
        return out
    }

    private static func encodeHashedBlockStream(_ data: Data) -> Data {
        var out = Data()
        var blockIndex: UInt32 = 0
        var offset = 0
        while offset < data.count {
            let chunkLen = min(hmacBlockSize, data.count - offset)
            let chunk = data.subdata(in: offset..<(offset + chunkLen))
            out.append(le32Data(blockIndex))
            out.append(Data(SHA256.hash(data: chunk)))
            out.append(le32Data(UInt32(chunkLen)))
            out.append(chunk)
            offset += chunkLen
            blockIndex += 1
        }
        out.append(le32Data(blockIndex))
        out.append(Data(repeating: 0, count: 32))
        out.append(le32Data(0))
        return out
    }

    private static func decryptOuter(
        _ data: Data, cipher: KdbxVault.Cipher, key: Data, iv: Data
    ) throws -> Data {
        switch cipher {
        case .aes256:
            return try KdbxAesCipher.decryptCBC(data, key: key, iv: iv)
        case .chaCha20:
            guard var stream = KdbxChaCha20(key: key, nonce: iv) else {
                throw CodecError.corruptHeader
            }
            return stream.process(data)
        case .twofish:
            let tf = try KdbxTwofish(key: key)
            return try tf.decryptCBC(data, iv: iv)
        }
    }

    private static func encryptOuter(
        _ data: Data, cipher: KdbxVault.Cipher, key: Data, iv: Data
    ) throws -> Data {
        switch cipher {
        case .aes256:
            return try KdbxAesCipher.encryptCBC(data, key: key, iv: iv)
        case .chaCha20:
            guard var stream = KdbxChaCha20(key: key, nonce: iv) else {
                throw CodecError.corruptHeader
            }
            return stream.process(data)
        case .twofish:
            let tf = try KdbxTwofish(key: key)
            return try tf.encryptCBC(data, iv: iv)
        }
    }

    private static func parseInnerHeaders(
        _ data: Data
    ) throws -> (
        streamKind: KdbxVault.InnerStreamKind,
        streamKey: Data,
        attachments: [KdbxVault.Attachment],
        xmlData: Data
    ) {
        let bytes = [UInt8](data)
        var offset = 0
        var streamKind: KdbxVault.InnerStreamKind = .chaCha20
        var streamKey = Data()
        var attachments: [KdbxVault.Attachment] = []

        while true {
            guard offset + 5 <= bytes.count else { throw CodecError.corruptPayload }
            let type = bytes[offset]
            let length = Int(loadLE32(bytes, offset + 1))
            offset += 5
            if type == 0 {
                offset += max(0, length)
                break
            }
            guard length >= 0, offset + length <= bytes.count else {
                throw CodecError.corruptPayload
            }
            let payload = Data(bytes[offset..<(offset + length)])
            offset += length

            switch type {
            case 1 where payload.count >= 4:
                let rawID = loadLE32([UInt8](payload), 0)
                streamKind = KdbxVault.InnerStreamKind(rawValue: rawID) ?? .chaCha20
            case 2:
                streamKey = payload
            case 3 where !payload.isEmpty:
                let protected = payload[payload.startIndex] == 1
                let attData = payload.dropFirst()
                attachments.append(
                    KdbxVault.Attachment(
                        filename: "", data: Data(attData),
                        isProtectedInMemory: protected, isCompressed: false))
            default:
                break
            }
        }
        return (streamKind, streamKey, attachments, Data(bytes[offset..<bytes.count]))
    }

    private static func serializeInnerHeaders(
        streamKind: KdbxVault.InnerStreamKind,
        streamKey: Data,
        attachments: [KdbxVault.Attachment]
    ) -> Data {
        var out = Data()
        func appendEntry(type: UInt8, payload: Data) {
            out.append(type)
            out.append(le32Data(UInt32(payload.count)))
            out.append(payload)
        }
        appendEntry(type: 1, payload: le32Data(streamKind.rawValue))
        appendEntry(type: 2, payload: streamKey)
        for att in attachments {
            var payload = Data([att.isProtectedInMemory ? 1 : 0])
            payload.append(att.data)
            appendEntry(type: 3, payload: payload)
        }
        appendEntry(type: 0, payload: Data())
        return out
    }

    // MARK: - Binary Helpers

    private static func loadLE16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func loadLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func loadLE64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(loadLE32(bytes, offset)) | (UInt64(loadLE32(bytes, offset + 4)) << 32)
    }

    private static func le16Data(_ value: UInt16) -> Data {
        var le = value.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    private static func le32Data(_ value: UInt32) -> Data {
        var le = value.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    private static func le64Data(_ value: UInt64) -> Data {
        var le = value.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    private static func uuidFromBytes(_ data: Data) -> UUID {
        let b = [UInt8](data)
        return UUID(uuid: (
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
        ))
    }

    private static func uuidBytes(_ uuid: UUID) -> Data {
        var raw = uuid.uuid
        return withUnsafeBytes(of: &raw) { Data($0) }
    }

    private static func cString(_ bytes: [UInt8]) -> String {
        let trimmed = bytes.prefix { $0 != 0 }
        return String(bytes: trimmed, encoding: .utf8)
            ?? String(bytes: trimmed, encoding: .isoLatin1) ?? ""
    }

    private static func cData(_ string: String) -> Data {
        var data = Data(string.utf8)
        data.append(0)
        return data
    }

    private static func decodeKdb1Date(_ bytes: [UInt8]) -> Date? {
        guard bytes.count == 5 else { return nil }
        let dw1 = UInt32(bytes[0]), dw2 = UInt32(bytes[1]), dw3 = UInt32(bytes[2])
        let dw4 = UInt32(bytes[3]), dw5 = UInt32(bytes[4])
        let year = Int((dw1 << 6) | (dw2 >> 2))
        let month = Int(((dw2 & 0x03) << 2) | (dw3 >> 6))
        let day = Int((dw3 >> 1) & 0x1F)
        let hour = Int(((dw3 & 0x01) << 4) | (dw4 >> 4))
        let minute = Int(((dw4 & 0x0F) << 2) | (dw5 >> 6))
        let second = Int(dw5 & 0x3F)
        if year == 2999 && month == 12 && day == 28 { return nil }
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year; comps.month = month; comps.day = day
        comps.hour = hour; comps.minute = minute; comps.second = second
        return comps.date
    }

    private static func encodeKdb1Date(_ date: Date?) -> Data {
        guard let date else {
            return Data([0x2E, 0xDF, 0x39, 0x7E, 0xFB])
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let y = UInt32(max(0, c.year ?? 2026))
        let m = UInt32(max(1, c.month ?? 1))
        let d = UInt32(max(1, c.day ?? 1))
        let h = UInt32(c.hour ?? 0)
        let minVal = UInt32(c.minute ?? 0)
        let s = UInt32(c.second ?? 0)
        return Data([
            UInt8((y >> 6) & 0xFF),
            UInt8(((y & 0x3F) << 2) | ((m >> 2) & 0x03)),
            UInt8(((m & 0x03) << 6) | ((d & 0x1F) << 1) | ((h >> 4) & 0x01)),
            UInt8(((h & 0x0F) << 4) | ((minVal >> 2) & 0x0F)),
            UInt8(((minVal & 0x03) << 6) | (s & 0x3F))
        ])
    }
}
