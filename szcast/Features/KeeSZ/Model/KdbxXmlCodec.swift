import CryptoKit
import Foundation

/// Reads and writes KDBX 3.1 and KDBX 4.x inner XML payloads while preserving unknown metadata.
enum KdbxXmlCodec {
    enum XmlError: LocalizedError {
        case invalidXml
        case invalidEncoding
        case unsupportedInnerStream(UInt32)

        var errorDescription: String? {
            switch self {
            case .invalidXml:
                return String(localized: "Vault XML payload could not be parsed.")
            case .invalidEncoding:
                return String(localized: "Vault payload is not valid UTF-8 XML.")
            case .unsupportedInnerStream(let id):
                return String(localized: "Unsupported KDBX inner stream cipher (\(id)).")
            }
        }
    }

    private struct InnerStreamCipher {
        enum Kind {
            case plaintext
            case salsa20(KdbxSalsa20)
            case chaCha20(KdbxChaCha20)
        }

        var kind: Kind

        init(streamKind: KdbxVault.InnerStreamKind, key: Data) throws {
            switch streamKind {
            case .plaintext:
                self.kind = .plaintext
            case .salsa20:
                self.kind = .salsa20(KdbxSalsa20(protectedKey: key))
            case .chaCha20:
                guard let cipher = KdbxChaCha20.innerStream(fromProtectedKey: key) else {
                    throw XmlError.unsupportedInnerStream(streamKind.rawValue)
                }
                self.kind = .chaCha20(cipher)
            case .arc4:
                throw XmlError.unsupportedInnerStream(streamKind.rawValue)
            }
        }

        mutating func process(_ data: Data) -> Data {
            switch kind {
            case .plaintext:
                return data
            case .salsa20(var cipher):
                let result = cipher.process(data)
                kind = .salsa20(cipher)
                return result
            case .chaCha20(var cipher):
                let result = cipher.process(data)
                kind = .chaCha20(cipher)
                return result
            }
        }
    }

    private final class RawElement {
        let name: String
        let attributes: [String: String]
        var text: String = ""
        var rawProtectedBinaryData: Data?
        var children: [RawElement] = []

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        func firstChild(_ name: String) -> RawElement? {
            children.first { $0.name == name }
        }

        func toXmlNode() -> KdbxVault.XmlNode {
            KdbxVault.XmlNode(
                name: name,
                attributes: attributes,
                text: text,
                children: children.map { $0.toXmlNode() })
        }
    }

    private final class KdbxParserDelegate: NSObject, XMLParserDelegate {
        var rootElement: RawElement?
        var parseError: Error?
        private var stack: [RawElement] = []
        private var cipher: InnerStreamCipher

        init(cipher: InnerStreamCipher) {
            self.cipher = cipher
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            let elem = RawElement(name: elementName, attributes: attributeDict)
            stack.append(elem)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text.append(string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            guard let finished = stack.popLast() else { return }
            if isTrue(finished.attributes["Protected"]), !finished.text.isEmpty,
               let ct = Data(base64Encoded: finished.text, options: .ignoreUnknownCharacters) {
                let decrypted = cipher.process(ct)
                if finished.name == "Binary" {
                    finished.rawProtectedBinaryData = decrypted
                    finished.text = ""
                } else {
                    finished.text = String(data: decrypted, encoding: .utf8)
                        ?? String(data: decrypted, encoding: .isoLatin1) ?? ""
                }
            }

            if let parent = stack.last {
                parent.children.append(finished)
            } else {
                rootElement = finished
            }
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            self.parseError = parseError
        }
    }

    // Offset between 0001-01-01T00:00:00Z and 1970-01-01T00:00:00Z in proleptic Gregorian seconds.
    private static let dotNetEpochUnixOffset: Int64 = 62_135_596_800

    static func decode(
        xmlData: Data,
        format: KdbxVault.Format,
        versionMinor: UInt16,
        cipher: KdbxVault.Cipher,
        kdf: KdbxVault.KdfConfig,
        isCompressed: Bool,
        innerStreamKind: KdbxVault.InnerStreamKind,
        innerStreamKey: Data,
        v4Attachments: [KdbxVault.Attachment],
        extraHeaderEntries: [UInt8: Data],
        kdfExtraParameters: [String: KdbxVariantDictionary.Value]
    ) throws -> KdbxVault {
        let streamCipher = try InnerStreamCipher(streamKind: innerStreamKind, key: innerStreamKey)
        let delegate = KdbxParserDelegate(cipher: streamCipher)
        let cleanedXml = stripLeadingNoiseBeforeXmlDeclaration(xmlData)
        let parser = XMLParser(data: cleanedXml)
        parser.delegate = delegate
        guard parser.parse(), delegate.parseError == nil,
              let root = delegate.rootElement, root.name == "KeePassFile"
        else {
            throw delegate.parseError ?? XmlError.invalidXml
        }

        let isV4 = format == .kdbx4
        var attachmentPool = v4Attachments
        var metadata = KdbxVault.Metadata()
        if let metaElem = root.firstChild("Meta") {
            let parsedMeta = parseMeta(metaElem, isV4: isV4)
            metadata = parsedMeta.metadata
            if !parsedMeta.v3Binaries.isEmpty {
                attachmentPool = parsedMeta.v3Binaries
            }
        }

        var rootGroup = KdbxVault.Group(name: "Database", iconId: 49)
        var deletedObjects: [KdbxVault.DeletedObject] = []
        var rootUnmanaged: [KdbxVault.XmlNode] = []

        for child in root.children where child.name != "Meta" && child.name != "Root" {
            rootUnmanaged.append(child.toXmlNode())
        }

        if let rootElem = root.firstChild("Root") {
            if let groupElem = rootElem.firstChild("Group") {
                rootGroup = parseGroup(groupElem, isV4: isV4, attachmentPool: attachmentPool)
            }
            if let deletedElem = rootElem.firstChild("DeletedObjects") {
                deletedObjects = parseDeletedObjects(deletedElem, isV4: isV4)
            }
        }

        return KdbxVault(
            format: format,
            versionMinor: versionMinor,
            cipher: cipher,
            kdf: kdf,
            isCompressed: isCompressed,
            innerStreamKind: innerStreamKind,
            extraHeaderEntries: extraHeaderEntries,
            kdfExtraParameters: kdfExtraParameters,
            metadata: metadata,
            rootGroup: rootGroup,
            deletedObjects: deletedObjects,
            rootUnmanagedChildren: rootUnmanaged)
    }

    static func encode(
        vault: KdbxVault,
        streamKind: KdbxVault.InnerStreamKind? = nil,
        innerStreamKey: Data,
        headerHashBase64: String? = nil
    ) throws -> (xmlData: Data, attachmentPool: [KdbxVault.Attachment]) {
        let resolvedKind = streamKind ?? vault.innerStreamKind
        var cipher = try InnerStreamCipher(streamKind: resolvedKind, key: innerStreamKey)
        let isV4 = vault.format == .kdbx4
        let poolResult = buildMinimalAttachmentPool(rootGroup: vault.rootGroup)

        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        xml.append("<KeePassFile>\n")

        var meta = vault.metadata
        if isV4 {
            meta.headerHash = nil
        } else if let headerHashBase64 {
            meta.headerHash = headerHashBase64
        }
        appendMeta(
            meta, isV4: isV4, v3Binaries: isV4 ? [] : poolResult.pool, to: &xml)

        xml.append("\t<Root>\n")
        appendGroup(
            vault.rootGroup, isV4: isV4, indent: "\t\t",
            refMap: poolResult.refByKey, cipher: &cipher, to: &xml)
        if !vault.deletedObjects.isEmpty {
            xml.append("\t\t<DeletedObjects>\n")
            for item in vault.deletedObjects {
                xml.append("\t\t\t<DeletedObject>\n")
                xml.append("\t\t\t\t<UUID>\(encodeUUID(item.uuid))</UUID>\n")
                xml.append(
                    "\t\t\t\t<DeletionTime>\(encodeDate(item.deletionTime, isV4: isV4))</DeletionTime>\n")
                xml.append("\t\t\t</DeletedObject>\n")
            }
            xml.append("\t\t</DeletedObjects>\n")
        }
        xml.append("\t</Root>\n")
        for node in vault.rootUnmanagedChildren {
            appendXmlNode(node, indent: "\t", to: &xml)
        }
        xml.append("</KeePassFile>\n")
        return (Data(xml.utf8), poolResult.pool)
    }

    // MARK: - Parse Helpers

    private static func stripLeadingNoiseBeforeXmlDeclaration(_ data: Data) -> Data {
        let marker = Data("<?xml".utf8)
        if let range = data.range(of: marker), range.lowerBound > data.startIndex {
            return data.subdata(in: range.lowerBound..<data.endIndex)
        }
        return data
    }

    private static func parseMeta(
        _ elem: RawElement, isV4: Bool
    ) -> (metadata: KdbxVault.Metadata, v3Binaries: [KdbxVault.Attachment]) {
        var meta = KdbxVault.Metadata()
        var binariesByID: [Int: KdbxVault.Attachment] = [:]
        var unmanaged: [KdbxVault.XmlNode] = []

        for child in elem.children {
            switch child.name {
            case "Generator": meta.generator = child.text
            case "HeaderHash": meta.headerHash = child.text
            case "DatabaseName": meta.databaseName = child.text
            case "DatabaseNameChanged": meta.databaseNameChanged = decodeDate(child.text, isV4: isV4)
            case "DatabaseDescription": meta.databaseDescription = child.text
            case "DatabaseDescriptionChanged":
                meta.databaseDescriptionChanged = decodeDate(child.text, isV4: isV4)
            case "DefaultUserName": meta.defaultUserName = child.text
            case "DefaultUserNameChanged":
                meta.defaultUserNameChanged = decodeDate(child.text, isV4: isV4)
            case "SettingsChanged": meta.settingsChanged = decodeDate(child.text, isV4: isV4)
            case "Color": meta.color = child.text
            case "MaintenanceHistoryDays": meta.maintenanceHistoryDays = Int(child.text)
            case "MasterKeyChanged": meta.masterKeyChanged = decodeDate(child.text, isV4: isV4)
            case "MasterKeyChangeRec": meta.masterKeyChangeRec = Int(child.text)
            case "MasterKeyChangeForce": meta.masterKeyChangeForce = Int(child.text)
            case "MasterKeyChangeForceOnce": meta.masterKeyChangeForceOnce = optionalBool(child.text)
            case "HistoryMaxItems": meta.historyMaxItems = Int(child.text) ?? 10
            case "HistoryMaxSize": meta.historyMaxSize = Int(child.text) ?? (6 * 1024 * 1024)
            case "RecycleBinEnabled": meta.recycleBinEnabled = isTrue(child.text)
            case "RecycleBinUUID":
                meta.recycleBinUUID = decodeUUID(child.text) ?? KdbxVault.zeroUUID
            case "RecycleBinChanged": meta.recycleBinChanged = decodeDate(child.text, isV4: isV4)
            case "EntryTemplatesGroup": meta.entryTemplatesGroup = decodeUUID(child.text)
            case "EntryTemplatesGroupChanged":
                meta.entryTemplatesGroupChanged = decodeDate(child.text, isV4: isV4)
            case "LastSelectedGroup": meta.lastSelectedGroup = decodeUUID(child.text)
            case "LastTopVisibleGroup": meta.lastTopVisibleGroup = decodeUUID(child.text)
            case "MemoryProtection":
                meta.memoryProtection = parseMemoryProtection(child)
            case "CustomIcons":
                meta.customIcons = parseCustomIcons(child, isV4: isV4)
            case "CustomData":
                meta.customData = parseCustomData(child, isV4: isV4)
            case "Binaries":
                for binElem in child.children where binElem.name == "Binary" {
                    let id = Int(binElem.attributes["ID"] ?? "") ?? binariesByID.count
                    let compressed = isTrue(binElem.attributes["Compressed"])
                    let rawBytes: Data?
                    if let decrypted = binElem.rawProtectedBinaryData {
                        rawBytes = decrypted
                    } else {
                        rawBytes = Data(base64Encoded: binElem.text, options: .ignoreUnknownCharacters)
                    }
                    if let rawBytes {
                        let payload = compressed ? ((try? Zlib.gunzip(rawBytes)) ?? rawBytes) : rawBytes
                        binariesByID[id] = KdbxVault.Attachment(
                            filename: "", data: payload,
                            isProtectedInMemory: binElem.rawProtectedBinaryData != nil,
                            isCompressed: compressed)
                    }
                }
            default:
                unmanaged.append(child.toXmlNode())
            }
        }
        meta.unmanagedChildren = unmanaged
        let orderedBinaries = binariesByID.keys.sorted().compactMap { binariesByID[$0] }
        return (meta, orderedBinaries)
    }

    private static func parseMemoryProtection(_ elem: RawElement) -> KdbxVault.MemoryProtection {
        KdbxVault.MemoryProtection(
            protectTitle: elem.firstChild("ProtectTitle").flatMap { optionalBool($0.text) },
            protectUsername: elem.firstChild("ProtectUserName").flatMap { optionalBool($0.text) },
            protectPassword: elem.firstChild("ProtectPassword").flatMap { optionalBool($0.text) },
            protectURL: elem.firstChild("ProtectURL").flatMap { optionalBool($0.text) },
            protectNotes: elem.firstChild("ProtectNotes").flatMap { optionalBool($0.text) })
    }

    private static func parseCustomIcons(_ elem: RawElement, isV4: Bool) -> [KdbxVault.CustomIcon] {
        elem.children.compactMap { iconElem in
            guard iconElem.name == "Icon",
                  let uuidStr = iconElem.firstChild("UUID")?.text,
                  let uuid = decodeUUID(uuidStr),
                  let b64 = iconElem.firstChild("Data")?.text,
                  let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
            else { return nil }
            let name = iconElem.firstChild("Name")?.text
            let mod = iconElem.firstChild("LastModificationTime")
                .flatMap { decodeDate($0.text, isV4: isV4) }
            return KdbxVault.CustomIcon(
                uuid: uuid, data: data, name: name, lastModificationTime: mod)
        }
    }

    private static func parseCustomData(_ elem: RawElement, isV4: Bool) -> [KdbxVault.CustomDataItem] {
        elem.children.compactMap { itemElem in
            guard itemElem.name == "Item",
                  let key = itemElem.firstChild("Key")?.text
            else { return nil }
            let value = itemElem.firstChild("Value")?.text ?? ""
            let mod = itemElem.firstChild("LastModificationTime")
                .flatMap { decodeDate($0.text, isV4: isV4) }
            return KdbxVault.CustomDataItem(key: key, value: value, lastModificationTime: mod)
        }
    }

    private static func parseGroup(
        _ elem: RawElement, isV4: Bool, attachmentPool: [KdbxVault.Attachment]
    ) -> KdbxVault.Group {
        var group = KdbxVault.Group(name: "")
        var unmanaged: [KdbxVault.XmlNode] = []

        for child in elem.children {
            switch child.name {
            case "UUID":
                if let uuid = decodeUUID(child.text) { group.uuid = uuid }
            case "Name":
                group.name = child.text
            case "Notes":
                group.notes = child.text
            case "IconID":
                group.iconId = Int(child.text)
            case "CustomIconUUID":
                group.customIconUUID = decodeUUID(child.text)
            case "Times":
                group.times = parseTimes(child, isV4: isV4)
            case "IsExpanded":
                group.isExpanded = child.text.isEmpty ? true : isTrue(child.text)
            case "DefaultAutoTypeSequence":
                group.defaultAutoTypeSequence = child.text
            case "EnableAutoType":
                group.enableAutoType = optionalBool(child.text)
            case "EnableSearching":
                group.enableSearching = optionalBool(child.text)
            case "LastTopVisibleEntry":
                group.lastTopVisibleEntry = decodeUUID(child.text)
            case "PreviousParentGroup":
                group.previousParentGroup = decodeUUID(child.text)
            case "Tags":
                group.tags = parseTags(child.text)
            case "CustomData":
                group.customData = parseCustomData(child, isV4: isV4)
            case "Group":
                group.subgroups.append(
                    parseGroup(child, isV4: isV4, attachmentPool: attachmentPool))
            case "Entry":
                group.entries.append(
                    parseEntry(child, isV4: isV4, attachmentPool: attachmentPool))
            default:
                unmanaged.append(child.toXmlNode())
            }
        }
        group.unmanagedChildren = unmanaged
        return group
    }

    private static func parseEntry(
        _ elem: RawElement, isV4: Bool, attachmentPool: [KdbxVault.Attachment]
    ) -> KdbxVault.Entry {
        var entry = KdbxVault.Entry()
        entry.fields = []
        var unmanaged: [KdbxVault.XmlNode] = []

        for child in elem.children {
            switch child.name {
            case "UUID":
                if let uuid = decodeUUID(child.text) { entry.uuid = uuid }
            case "IconID":
                entry.iconId = Int(child.text)
            case "CustomIconUUID":
                entry.customIconUUID = decodeUUID(child.text)
            case "ForegroundColor":
                entry.foregroundColor = child.text
            case "BackgroundColor":
                entry.backgroundColor = child.text
            case "OverrideURL":
                entry.overrideURL = child.text
            case "QualityCheck":
                entry.qualityCheck = child.text.isEmpty ? true : isTrue(child.text)
            case "PreviousParentGroup":
                entry.previousParentGroup = decodeUUID(child.text)
            case "Tags":
                entry.tags = parseTags(child.text)
            case "Times":
                entry.times = parseTimes(child, isV4: isV4)
            case "CustomData":
                entry.customData = parseCustomData(child, isV4: isV4)
            case "String":
                let key = child.firstChild("Key")?.text ?? ""
                let valueElem = child.firstChild("Value")
                let value = valueElem?.text ?? ""
                let protected = isTrue(valueElem?.attributes["Protected"])
                entry.fields.append(
                    KdbxVault.StringField(key: key, value: value, isProtected: protected))
            case "Binary":
                let filename = child.firstChild("Key")?.text ?? ""
                if let refStr = child.firstChild("Value")?.attributes["Ref"],
                   let refIndex = Int(refStr), attachmentPool.indices.contains(refIndex) {
                    var att = attachmentPool[refIndex]
                    att.filename = filename
                    entry.attachments.append(att)
                }
            case "AutoType":
                entry.autoType = parseAutoType(child)
            case "History":
                for histElem in child.children where histElem.name == "Entry" {
                    entry.history.append(
                        parseEntry(histElem, isV4: isV4, attachmentPool: attachmentPool))
                }
            default:
                unmanaged.append(child.toXmlNode())
            }
        }
        entry.unmanagedChildren = unmanaged
        return entry
    }

    private static func parseAutoType(_ elem: RawElement) -> KdbxVault.AutoType {
        let enabled = elem.firstChild("Enabled").map { isTrue($0.text) } ?? false
        let obf = elem.firstChild("DataTransferObfuscation").flatMap { Int($0.text) } ?? 0
        let seq = elem.firstChild("DefaultSequence")?.text ?? ""
        let associations: [KdbxVault.AutoTypeAssociation] = elem.children.compactMap { child in
            guard child.name == "Association" else { return nil }
            let window = child.firstChild("Window")?.text ?? ""
            let ks = child.firstChild("KeystrokeSequence")?.text ?? ""
            return KdbxVault.AutoTypeAssociation(window: window, keystrokeSequence: ks)
        }
        return KdbxVault.AutoType(
            enabled: enabled, dataTransferObfuscation: obf,
            defaultSequence: seq, associations: associations)
    }

    private static func parseTimes(_ elem: RawElement, isV4: Bool) -> KdbxVault.Times {
        var times = KdbxVault.Times()
        for child in elem.children {
            switch child.name {
            case "CreationTime":
                if let d = decodeDate(child.text, isV4: isV4) { times.creationTime = d }
            case "LastModificationTime":
                if let d = decodeDate(child.text, isV4: isV4) { times.lastModificationTime = d }
            case "LastAccessTime":
                if let d = decodeDate(child.text, isV4: isV4) { times.lastAccessTime = d }
            case "ExpiryTime":
                times.expiryTime = decodeDate(child.text, isV4: isV4)
            case "Expires":
                times.expires = isTrue(child.text)
            case "UsageCount":
                times.usageCount = Int(child.text)
            case "LocationChanged":
                times.locationChanged = decodeDate(child.text, isV4: isV4)
            default:
                break
            }
        }
        return times
    }

    private static func parseDeletedObjects(
        _ elem: RawElement, isV4: Bool
    ) -> [KdbxVault.DeletedObject] {
        elem.children.compactMap { child in
            guard child.name == "DeletedObject",
                  let uuidStr = child.firstChild("UUID")?.text,
                  let uuid = decodeUUID(uuidStr)
            else { return nil }
            let time = child.firstChild("DeletionTime")
                .flatMap { decodeDate($0.text, isV4: isV4) } ?? Date()
            return KdbxVault.DeletedObject(uuid: uuid, deletionTime: time)
        }
    }

    // MARK: - Serialize Helpers

    private struct AttachmentPoolKey: Hashable {
        let sha256: Data
        let isProtectedInMemory: Bool
        let isCompressed: Bool
    }

    private static func buildMinimalAttachmentPool(
        rootGroup: KdbxVault.Group
    ) -> (pool: [KdbxVault.Attachment], refByKey: [AttachmentPoolKey: Int]) {
        var pool: [KdbxVault.Attachment] = []
        var refByKey: [AttachmentPoolKey: Int] = [:]

        func collect(from entry: KdbxVault.Entry) {
            for att in entry.attachments {
                let key = AttachmentPoolKey(
                    sha256: Data(SHA256.hash(data: att.data)),
                    isProtectedInMemory: att.isProtectedInMemory,
                    isCompressed: att.isCompressed)
                if refByKey[key] == nil {
                    refByKey[key] = pool.count
                    pool.append(att)
                }
            }
            for hist in entry.history {
                collect(from: hist)
            }
        }

        func walk(_ group: KdbxVault.Group) {
            for entry in group.entries { collect(from: entry) }
            for sub in group.subgroups { walk(sub) }
        }
        walk(rootGroup)
        return (pool, refByKey)
    }

    private static func appendMeta(
        _ meta: KdbxVault.Metadata,
        isV4: Bool,
        v3Binaries: [KdbxVault.Attachment],
        to xml: inout String
    ) {
        xml.append("\t<Meta>\n")
        xml.append("\t\t<Generator>\(escapeText(meta.generator))</Generator>\n")
        if let hash = meta.headerHash, !isV4 {
            xml.append("\t\t<HeaderHash>\(escapeText(hash))</HeaderHash>\n")
        }
        if let name = meta.databaseName {
            xml.append("\t\t<DatabaseName>\(escapeText(name))</DatabaseName>\n")
        }
        if let d = meta.databaseNameChanged {
            xml.append("\t\t<DatabaseNameChanged>\(encodeDate(d, isV4: isV4))</DatabaseNameChanged>\n")
        }
        if let desc = meta.databaseDescription {
            xml.append("\t\t<DatabaseDescription>\(escapeText(desc))</DatabaseDescription>\n")
        }
        if let d = meta.databaseDescriptionChanged {
            xml.append(
                "\t\t<DatabaseDescriptionChanged>\(encodeDate(d, isV4: isV4))</DatabaseDescriptionChanged>\n")
        }
        if let user = meta.defaultUserName {
            xml.append("\t\t<DefaultUserName>\(escapeText(user))</DefaultUserName>\n")
        }
        if let d = meta.defaultUserNameChanged {
            xml.append(
                "\t\t<DefaultUserNameChanged>\(encodeDate(d, isV4: isV4))</DefaultUserNameChanged>\n")
        }
        if let d = meta.settingsChanged {
            xml.append("\t\t<SettingsChanged>\(encodeDate(d, isV4: isV4))</SettingsChanged>\n")
        }
        if let color = meta.color, !color.isEmpty {
            xml.append("\t\t<Color>\(escapeText(color))</Color>\n")
        }
        xml.append("\t\t<HistoryMaxItems>\(meta.historyMaxItems)</HistoryMaxItems>\n")
        xml.append("\t\t<HistoryMaxSize>\(meta.historyMaxSize)</HistoryMaxSize>\n")
        if let days = meta.maintenanceHistoryDays {
            xml.append("\t\t<MaintenanceHistoryDays>\(days)</MaintenanceHistoryDays>\n")
        }
        xml.append(
            "\t\t<RecycleBinEnabled>\(meta.recycleBinEnabled ? "True" : "False")</RecycleBinEnabled>\n")
        xml.append("\t\t<RecycleBinUUID>\(encodeUUID(meta.recycleBinUUID))</RecycleBinUUID>\n")
        if let d = meta.recycleBinChanged {
            xml.append("\t\t<RecycleBinChanged>\(encodeDate(d, isV4: isV4))</RecycleBinChanged>\n")
        }
        if let d = meta.masterKeyChanged {
            xml.append("\t\t<MasterKeyChanged>\(encodeDate(d, isV4: isV4))</MasterKeyChanged>\n")
        }
        if let rec = meta.masterKeyChangeRec {
            xml.append("\t\t<MasterKeyChangeRec>\(rec)</MasterKeyChangeRec>\n")
        }
        if let force = meta.masterKeyChangeForce {
            xml.append("\t\t<MasterKeyChangeForce>\(force)</MasterKeyChangeForce>\n")
        }
        if let forceOnce = meta.masterKeyChangeForceOnce {
            xml.append(
                "\t\t<MasterKeyChangeForceOnce>\(forceOnce ? "True" : "False")</MasterKeyChangeForceOnce>\n")
        }
        if let tpl = meta.entryTemplatesGroup {
            xml.append("\t\t<EntryTemplatesGroup>\(encodeUUID(tpl))</EntryTemplatesGroup>\n")
        }
        if let d = meta.entryTemplatesGroupChanged {
            xml.append(
                "\t\t<EntryTemplatesGroupChanged>\(encodeDate(d, isV4: isV4))</EntryTemplatesGroupChanged>\n")
        }
        if let sel = meta.lastSelectedGroup {
            xml.append("\t\t<LastSelectedGroup>\(encodeUUID(sel))</LastSelectedGroup>\n")
        }
        if let top = meta.lastTopVisibleGroup {
            xml.append("\t\t<LastTopVisibleGroup>\(encodeUUID(top))</LastTopVisibleGroup>\n")
        }
        appendMemoryProtection(meta.memoryProtection, to: &xml)
        if !meta.customIcons.isEmpty {
            xml.append("\t\t<CustomIcons>\n")
            for icon in meta.customIcons {
                xml.append("\t\t\t<Icon>\n")
                xml.append("\t\t\t\t<UUID>\(encodeUUID(icon.uuid))</UUID>\n")
                xml.append("\t\t\t\t<Data>\(icon.data.base64EncodedString())</Data>\n")
                if let name = icon.name, !name.isEmpty {
                    xml.append("\t\t\t\t<Name>\(escapeText(name))</Name>\n")
                }
                if let d = icon.lastModificationTime {
                    xml.append(
                        "\t\t\t\t<LastModificationTime>\(encodeDate(d, isV4: isV4))</LastModificationTime>\n")
                }
                xml.append("\t\t\t</Icon>\n")
            }
            xml.append("\t\t</CustomIcons>\n")
        }
        if !v3Binaries.isEmpty {
            xml.append("\t\t<Binaries>\n")
            for (idx, att) in v3Binaries.enumerated() {
                let payload = att.isCompressed ? ((try? Zlib.gzip(att.data)) ?? att.data) : att.data
                let compAttr = att.isCompressed ? " Compressed=\"True\"" : ""
                xml.append(
                    "\t\t\t<Binary ID=\"\(idx)\"\(compAttr)>\(payload.base64EncodedString())</Binary>\n")
            }
            xml.append("\t\t</Binaries>\n")
        }
        if !meta.customData.isEmpty {
            appendCustomData(meta.customData, isV4: isV4, indent: "\t\t", to: &xml)
        }
        for node in meta.unmanagedChildren {
            appendXmlNode(node, indent: "\t\t", to: &xml)
        }
        xml.append("\t</Meta>\n")
    }

    private static func appendMemoryProtection(
        _ mp: KdbxVault.MemoryProtection, to xml: inout String
    ) {
        if mp.protectTitle == nil && mp.protectUsername == nil && mp.protectPassword == nil
            && mp.protectURL == nil && mp.protectNotes == nil {
            return
        }
        xml.append("\t\t<MemoryProtection>\n")
        if let v = mp.protectTitle {
            xml.append("\t\t\t<ProtectTitle>\(v ? "True" : "False")</ProtectTitle>\n")
        }
        if let v = mp.protectUsername {
            xml.append("\t\t\t<ProtectUserName>\(v ? "True" : "False")</ProtectUserName>\n")
        }
        if let v = mp.protectPassword {
            xml.append("\t\t\t<ProtectPassword>\(v ? "True" : "False")</ProtectPassword>\n")
        }
        if let v = mp.protectURL {
            xml.append("\t\t\t<ProtectURL>\(v ? "True" : "False")</ProtectURL>\n")
        }
        if let v = mp.protectNotes {
            xml.append("\t\t\t<ProtectNotes>\(v ? "True" : "False")</ProtectNotes>\n")
        }
        xml.append("\t\t</MemoryProtection>\n")
    }

    private static func appendGroup(
        _ group: KdbxVault.Group,
        isV4: Bool,
        indent: String,
        refMap: [AttachmentPoolKey: Int],
        cipher: inout InnerStreamCipher,
        to xml: inout String
    ) {
        xml.append("\(indent)<Group>\n")
        let inner = indent + "\t"
        xml.append("\(inner)<UUID>\(encodeUUID(group.uuid))</UUID>\n")
        xml.append("\(inner)<Name>\(escapeText(group.name))</Name>\n")
        if let notes = group.notes, !notes.isEmpty {
            xml.append("\(inner)<Notes>\(escapeText(notes))</Notes>\n")
        }
        if let iconId = group.iconId {
            xml.append("\(inner)<IconID>\(iconId)</IconID>\n")
        }
        if let customIcon = group.customIconUUID {
            xml.append("\(inner)<CustomIconUUID>\(encodeUUID(customIcon))</CustomIconUUID>\n")
        }
        appendTimes(group.times, isV4: isV4, indent: inner, to: &xml)
        xml.append("\(inner)<IsExpanded>\(group.isExpanded ? "True" : "False")</IsExpanded>\n")
        if let seq = group.defaultAutoTypeSequence, !seq.isEmpty {
            xml.append("\(inner)<DefaultAutoTypeSequence>\(escapeText(seq))</DefaultAutoTypeSequence>\n")
        }
        if let enableAuto = group.enableAutoType {
            xml.append("\(inner)<EnableAutoType>\(enableAuto ? "True" : "False")</EnableAutoType>\n")
        }
        if let enableSearch = group.enableSearching {
            xml.append("\(inner)<EnableSearching>\(enableSearch ? "True" : "False")</EnableSearching>\n")
        }
        if let top = group.lastTopVisibleEntry, top != KdbxVault.zeroUUID {
            xml.append("\(inner)<LastTopVisibleEntry>\(encodeUUID(top))</LastTopVisibleEntry>\n")
        }
        if let prev = group.previousParentGroup {
            xml.append("\(inner)<PreviousParentGroup>\(encodeUUID(prev))</PreviousParentGroup>\n")
        }
        if !group.tags.isEmpty {
            xml.append("\(inner)<Tags>\(escapeText(group.tags.joined(separator: ";")))</Tags>\n")
        }
        if !group.customData.isEmpty {
            appendCustomData(group.customData, isV4: isV4, indent: inner, to: &xml)
        }
        for entry in group.entries {
            appendEntry(
                entry, isV4: isV4, indent: inner, includeHistory: true,
                refMap: refMap, cipher: &cipher, to: &xml)
        }
        for sub in group.subgroups {
            appendGroup(sub, isV4: isV4, indent: inner, refMap: refMap, cipher: &cipher, to: &xml)
        }
        for node in group.unmanagedChildren {
            appendXmlNode(node, indent: inner, to: &xml)
        }
        xml.append("\(indent)</Group>\n")
    }

    private static func appendEntry(
        _ entry: KdbxVault.Entry,
        isV4: Bool,
        indent: String,
        includeHistory: Bool,
        refMap: [AttachmentPoolKey: Int],
        cipher: inout InnerStreamCipher,
        to xml: inout String
    ) {
        xml.append("\(indent)<Entry>\n")
        let inner = indent + "\t"
        xml.append("\(inner)<UUID>\(encodeUUID(entry.uuid))</UUID>\n")
        if let iconId = entry.iconId {
            xml.append("\(inner)<IconID>\(iconId)</IconID>\n")
        }
        if let customIcon = entry.customIconUUID {
            xml.append("\(inner)<CustomIconUUID>\(encodeUUID(customIcon))</CustomIconUUID>\n")
        }
        if let fg = entry.foregroundColor, !fg.isEmpty {
            xml.append("\(inner)<ForegroundColor>\(escapeText(fg))</ForegroundColor>\n")
        }
        if let bg = entry.backgroundColor, !bg.isEmpty {
            xml.append("\(inner)<BackgroundColor>\(escapeText(bg))</BackgroundColor>\n")
        }
        if let override = entry.overrideURL, !override.isEmpty {
            xml.append("\(inner)<OverrideURL>\(escapeText(override))</OverrideURL>\n")
        }
        if !entry.qualityCheck {
            xml.append("\(inner)<QualityCheck>False</QualityCheck>\n")
        }
        if let prev = entry.previousParentGroup {
            xml.append("\(inner)<PreviousParentGroup>\(encodeUUID(prev))</PreviousParentGroup>\n")
        }
        if !entry.tags.isEmpty {
            xml.append("\(inner)<Tags>\(escapeText(entry.tags.joined(separator: ";")))</Tags>\n")
        }
        appendTimes(entry.times, isV4: isV4, indent: inner, to: &xml)

        for field in entry.fields {
            if !field.isProtected && field.value.isEmpty && KdbxVault.Entry.reservedKeys.contains(field.key) {
                continue
            }
            xml.append("\(inner)<String>\n")
            xml.append("\(inner)\t<Key>\(escapeText(field.key))</Key>\n")
            if field.isProtected {
                if field.value.isEmpty {
                    xml.append("\(inner)\t<Value Protected=\"True\" />\n")
                } else {
                    let encrypted = cipher.process(Data(field.value.utf8)).base64EncodedString()
                    xml.append("\(inner)\t<Value Protected=\"True\">\(encrypted)</Value>\n")
                }
            } else {
                xml.append("\(inner)\t<Value>\(escapeText(field.value))</Value>\n")
            }
            xml.append("\(inner)</String>\n")
        }

        for att in entry.attachments {
            let poolKey = AttachmentPoolKey(
                sha256: Data(SHA256.hash(data: att.data)),
                isProtectedInMemory: att.isProtectedInMemory,
                isCompressed: att.isCompressed)
            if let ref = refMap[poolKey] {
                xml.append("\(inner)<Binary>\n")
                xml.append("\(inner)\t<Key>\(escapeText(att.filename))</Key>\n")
                xml.append("\(inner)\t<Value Ref=\"\(ref)\" />\n")
                xml.append("\(inner)</Binary>\n")
            }
        }

        if !entry.customData.isEmpty {
            appendCustomData(entry.customData, isV4: isV4, indent: inner, to: &xml)
        }
        if let autoType = entry.autoType {
            xml.append("\(inner)<AutoType>\n")
            xml.append("\(inner)\t<Enabled>\(autoType.enabled ? "True" : "False")</Enabled>\n")
            xml.append(
                "\(inner)\t<DataTransferObfuscation>\(autoType.dataTransferObfuscation)</DataTransferObfuscation>\n")
            if !autoType.defaultSequence.isEmpty {
                xml.append("\(inner)\t<DefaultSequence>\(escapeText(autoType.defaultSequence))</DefaultSequence>\n")
            }
            for assoc in autoType.associations {
                xml.append("\(inner)\t<Association>\n")
                xml.append("\(inner)\t\t<Window>\(escapeText(assoc.window))</Window>\n")
                xml.append(
                    "\(inner)\t\t<KeystrokeSequence>\(escapeText(assoc.keystrokeSequence))</KeystrokeSequence>\n")
                xml.append("\(inner)\t</Association>\n")
            }
            xml.append("\(inner)</AutoType>\n")
        }
        if includeHistory, !entry.history.isEmpty {
            xml.append("\(inner)<History>\n")
            for snap in entry.history {
                appendEntry(
                    snap, isV4: isV4, indent: inner + "\t", includeHistory: false,
                    refMap: refMap, cipher: &cipher, to: &xml)
            }
            xml.append("\(inner)</History>\n")
        }
        for node in entry.unmanagedChildren {
            appendXmlNode(node, indent: inner, to: &xml)
        }
        xml.append("\(indent)</Entry>\n")
    }

    private static func appendTimes(
        _ times: KdbxVault.Times, isV4: Bool, indent: String, to xml: inout String
    ) {
        xml.append("\(indent)<Times>\n")
        xml.append("\(indent)\t<CreationTime>\(encodeDate(times.creationTime, isV4: isV4))</CreationTime>\n")
        xml.append(
            "\(indent)\t<LastModificationTime>\(encodeDate(times.lastModificationTime, isV4: isV4))</LastModificationTime>\n")
        xml.append(
            "\(indent)\t<LastAccessTime>\(encodeDate(times.lastAccessTime, isV4: isV4))</LastAccessTime>\n")
        if let expiry = times.expiryTime {
            xml.append("\(indent)\t<ExpiryTime>\(encodeDate(expiry, isV4: isV4))</ExpiryTime>\n")
        }
        xml.append("\(indent)\t<Expires>\(times.expires ? "True" : "False")</Expires>\n")
        if let usage = times.usageCount {
            xml.append("\(indent)\t<UsageCount>\(usage)</UsageCount>\n")
        }
        if let loc = times.locationChanged {
            xml.append("\(indent)\t<LocationChanged>\(encodeDate(loc, isV4: isV4))</LocationChanged>\n")
        }
        xml.append("\(indent)</Times>\n")
    }

    private static func appendCustomData(
        _ items: [KdbxVault.CustomDataItem], isV4: Bool, indent: String, to xml: inout String
    ) {
        xml.append("\(indent)<CustomData>\n")
        for item in items {
            xml.append("\(indent)\t<Item>\n")
            xml.append("\(indent)\t\t<Key>\(escapeText(item.key))</Key>\n")
            xml.append("\(indent)\t\t<Value>\(escapeText(item.value))</Value>\n")
            if let d = item.lastModificationTime {
                xml.append(
                    "\(indent)\t\t<LastModificationTime>\(encodeDate(d, isV4: isV4))</LastModificationTime>\n")
            }
            xml.append("\(indent)\t</Item>\n")
        }
        xml.append("\(indent)</CustomData>\n")
    }

    private static func appendXmlNode(_ node: KdbxVault.XmlNode, indent: String, to xml: inout String) {
        var attrs = ""
        for key in node.attributes.keys.sorted() {
            if let value = node.attributes[key] {
                attrs.append(" \(key)=\"\(escapeAttribute(value))\"")
            }
        }
        if node.children.isEmpty {
            if node.text.isEmpty {
                xml.append("\(indent)<\(node.name)\(attrs) />\n")
            } else {
                xml.append("\(indent)<\(node.name)\(attrs)>\(escapeText(node.text))</\(node.name)>\n")
            }
            return
        }
        xml.append("\(indent)<\(node.name)\(attrs)>\n")
        for child in node.children {
            appendXmlNode(child, indent: indent + "\t", to: &xml)
        }
        xml.append("\(indent)</\(node.name)>\n")
    }

    // MARK: - Primitive Encodings

    private static func isTrue(_ text: String?) -> Bool {
        guard let text else { return false }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return clean == "true" || clean == "1"
    }

    private static func optionalBool(_ text: String) -> Bool? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean == "true" || clean == "1" { return true }
        if clean == "false" || clean == "0" { return false }
        return nil
    }

    private static func parseTags(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ";,"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func decodeUUID(_ base64: String) -> UUID? {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              data.count == 16
        else { return nil }
        return data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            return UUID(uuid: (
                b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
            ))
        }
    }

    private static func encodeUUID(_ uuid: UUID) -> String {
        var raw = uuid.uuid
        return withUnsafeBytes(of: &raw) { Data($0).base64EncodedString() }
    }

    private static func decodeDate(_ text: String, isV4: Bool) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isV4, let data = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
           data.count == 8 {
            let bytes = [UInt8](data)
            let raw = UInt64(bytes[0])
                | (UInt64(bytes[1]) << 8)
                | (UInt64(bytes[2]) << 16)
                | (UInt64(bytes[3]) << 24)
                | (UInt64(bytes[4]) << 32)
                | (UInt64(bytes[5]) << 40)
                | (UInt64(bytes[6]) << 48)
                | (UInt64(bytes[7]) << 56)
            let secs = Int64(bitPattern: raw) &- dotNetEpochUnixOffset
            return Date(timeIntervalSince1970: TimeInterval(secs))
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: trimmed)
    }

    private static func encodeDate(_ date: Date, isV4: Bool) -> String {
        if isV4 {
            let secs = Int64(date.timeIntervalSince1970.rounded()) &+ dotNetEpochUnixOffset
            var le = UInt64(bitPattern: secs).littleEndian
            return withUnsafeBytes(of: &le) { Data($0).base64EncodedString() }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(secondsFromGMT: 0)
        return iso.string(from: date)
    }

    private static func escapeText(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.append(ch)
            }
        }
        return out
    }

    private static func escapeAttribute(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&apos;")
            default: out.append(ch)
            }
        }
        return out
    }
}
