import Foundation

/// Pure value representation of an open KDBX 3.1/4.x or KDB 1.x vault and its CRUD operations.
struct KdbxVault: Sendable, Equatable {
    enum Format: String, Sendable, Equatable {
        case kdbx4
        case kdbx3
        case kdb1
    }

    enum Cipher: String, Sendable, Equatable, CaseIterable {
        case aes256
        case chaCha20
        case twofish

        var uuid: UUID {
            switch self {
            case .aes256: UUID(uuidString: "31C1F2E6-BF71-4350-BE58-05216AFC5AFF") ?? UUID()
            case .chaCha20: UUID(uuidString: "D6038A2B-8B6F-4CB5-A524-339A31DBB59A") ?? UUID()
            case .twofish: UUID(uuidString: "AD68F29F-576F-4BB9-A36A-D47AF965346C") ?? UUID()
            }
        }

        var displayName: String {
            switch self {
            case .aes256: "AES-256"
            case .chaCha20: "ChaCha20"
            case .twofish: "Twofish-256"
            }
        }

        init?(uuid: UUID) {
            if let match = Self.allCases.first(where: { $0.uuid == uuid }) {
                self = match
            } else {
                return nil
            }
        }
    }

    enum KdfConfig: Sendable, Equatable {
        case argon2id(
            salt: Data,
            memoryBytes: UInt64,
            iterations: UInt64,
            parallelism: UInt32,
            secretKey: Data?,
            assocData: Data?
        )
        case argon2d(
            salt: Data,
            memoryBytes: UInt64,
            iterations: UInt64,
            parallelism: UInt32,
            secretKey: Data?,
            assocData: Data?
        )
        case aes(seed: Data, rounds: UInt64, kdbx4: Bool)

        static let argon2dUUID = UUID(uuidString: "EF636DDF-8C29-444B-91F7-A9A403E30A0C") ?? UUID()
        static let argon2idUUID = UUID(uuidString: "9E298B19-56DB-4773-B23D-FC3EC6F0A1E6") ?? UUID()
        static let aesKdbx3UUID = UUID(uuidString: "C9D9F39A-628A-4460-BF74-0D08C18A4FEA") ?? UUID()
        static let aesKdbx4UUID = UUID(uuidString: "7C02BB82-79A7-4AC0-927D-114A00648238") ?? UUID()

        static func defaultArgon2id() -> KdfConfig {
            .argon2id(
                salt: KdbxVault.randomBytes(32),
                memoryBytes: 64 * 1024 * 1024,
                iterations: 2,
                parallelism: 2,
                secretKey: nil,
                assocData: nil)
        }

        var displayName: String {
            switch self {
            case .argon2id(_, let mem, let iters, let lanes, _, _):
                return "Argon2id (\(mem / (1024 * 1024)) MiB · \(iters)×\(lanes))"
            case .argon2d(_, let mem, let iters, let lanes, _, _):
                return "Argon2d (\(mem / (1024 * 1024)) MiB · \(iters)×\(lanes))"
            case .aes(_, let rounds, _):
                return "AES-KDF (\(rounds) rounds)"
            }
        }
    }

    enum InnerStreamKind: UInt32, Sendable, Equatable {
        case plaintext = 0
        case arc4 = 1
        case salsa20 = 2
        case chaCha20 = 3
    }

    struct StringField: Sendable, Equatable, Hashable {
        var key: String
        var value: String
        var isProtected: Bool

        init(key: String, value: String, isProtected: Bool = false) {
            self.key = key
            self.value = value
            self.isProtected = isProtected
        }
    }

    struct Attachment: Sendable, Equatable, Hashable {
        var filename: String
        var data: Data
        var isProtectedInMemory: Bool
        var isCompressed: Bool

        init(
            filename: String,
            data: Data,
            isProtectedInMemory: Bool = false,
            isCompressed: Bool = true
        ) {
            self.filename = filename
            self.data = data
            self.isProtectedInMemory = isProtectedInMemory
            self.isCompressed = isCompressed
        }
    }

    struct Times: Sendable, Equatable, Hashable {
        var creationTime: Date
        var lastModificationTime: Date
        var lastAccessTime: Date
        var expiryTime: Date?
        var expires: Bool
        var usageCount: Int?
        var locationChanged: Date?

        init(now: Date = Date()) {
            self.creationTime = now
            self.lastModificationTime = now
            self.lastAccessTime = now
            self.expiryTime = nil
            self.expires = false
            self.usageCount = 0
            self.locationChanged = now
        }
    }

    struct CustomDataItem: Sendable, Equatable, Hashable {
        var key: String
        var value: String
        var lastModificationTime: Date?
    }

    struct CustomIcon: Sendable, Equatable, Hashable {
        var uuid: UUID
        var data: Data
        var name: String?
        var lastModificationTime: Date?
    }

    struct DeletedObject: Sendable, Equatable, Hashable {
        var uuid: UUID
        var deletionTime: Date
    }

    struct AutoTypeAssociation: Sendable, Equatable, Hashable {
        var window: String
        var keystrokeSequence: String
    }

    struct AutoType: Sendable, Equatable, Hashable {
        var enabled: Bool
        var dataTransferObfuscation: Int
        var defaultSequence: String
        var associations: [AutoTypeAssociation]
    }

    struct MemoryProtection: Sendable, Equatable, Hashable {
        var protectTitle: Bool?
        var protectUsername: Bool?
        var protectPassword: Bool?
        var protectURL: Bool?
        var protectNotes: Bool?
    }

    struct XmlNode: Sendable, Equatable, Hashable {
        var name: String
        var attributes: [String: String]
        var text: String
        var children: [XmlNode]
    }

    struct Entry: Sendable, Equatable, Identifiable {
        var id: UUID { uuid }
        var uuid: UUID
        var iconId: Int?
        var customIconUUID: UUID?
        var fields: [StringField]
        var attachments: [Attachment]
        var times: Times
        var tags: [String]
        var customData: [CustomDataItem]
        var foregroundColor: String?
        var backgroundColor: String?
        var overrideURL: String?
        var qualityCheck: Bool
        var autoType: AutoType?
        var previousParentGroup: UUID?
        var history: [Entry]
        var unmanagedChildren: [XmlNode]
        var kdb1GroupId: UInt32?

        static let reservedKeys: Set<String> = ["Title", "UserName", "Password", "URL", "Notes"]
        static let favoriteTag = "Favorite"

        init(
            uuid: UUID = UUID(),
            title: String = "",
            username: String = "",
            password: String = "",
            url: String = "",
            notes: String = "",
            iconId: Int? = 0,
            now: Date = Date()
        ) {
            self.uuid = uuid
            self.iconId = iconId
            self.customIconUUID = nil
            self.fields = [
                StringField(key: "Title", value: title, isProtected: false),
                StringField(key: "UserName", value: username, isProtected: false),
                StringField(key: "Password", value: password, isProtected: true),
                StringField(key: "URL", value: url, isProtected: false),
                StringField(key: "Notes", value: notes, isProtected: false)
            ]
            self.attachments = []
            self.times = Times(now: now)
            self.tags = []
            self.customData = []
            self.foregroundColor = nil
            self.backgroundColor = nil
            self.overrideURL = nil
            self.qualityCheck = true
            self.autoType = nil
            self.previousParentGroup = nil
            self.history = []
            self.unmanagedChildren = []
            self.kdb1GroupId = nil
        }

        func stringValue(for key: String) -> String {
            fields.first(where: { $0.key == key })?.value ?? ""
        }

        mutating func setString(_ value: String, for key: String, isProtected: Bool? = nil) {
            if let idx = fields.firstIndex(where: { $0.key == key }) {
                fields[idx].value = value
                if let isProtected {
                    fields[idx].isProtected = isProtected
                }
            } else {
                let protect = isProtected ?? (key == "Password")
                fields.append(StringField(key: key, value: value, isProtected: protect))
            }
        }

        var title: String {
            get { stringValue(for: "Title") }
            set { setString(newValue, for: "Title", isProtected: false) }
        }

        var username: String {
            get { stringValue(for: "UserName") }
            set { setString(newValue, for: "UserName", isProtected: false) }
        }

        var password: String {
            get { stringValue(for: "Password") }
            set { setString(newValue, for: "Password", isProtected: true) }
        }

        var url: String {
            get { stringValue(for: "URL") }
            set { setString(newValue, for: "URL", isProtected: false) }
        }

        var notes: String {
            get { stringValue(for: "Notes") }
            set { setString(newValue, for: "Notes", isProtected: false) }
        }

        var customFields: [StringField] {
            fields.filter { !Self.reservedKeys.contains($0.key) }
        }

        var isFavorite: Bool {
            tags.contains { $0.caseInsensitiveCompare(Self.favoriteTag) == .orderedSame }
        }

        mutating func setFavorite(_ favorite: Bool) {
            tags.removeAll { $0.caseInsensitiveCompare(Self.favoriteTag) == .orderedSame }
            if favorite {
                tags.append(Self.favoriteTag)
            }
        }
    }

    struct Group: Sendable, Equatable, Identifiable {
        var id: UUID { uuid }
        var uuid: UUID
        var name: String
        var iconId: Int?
        var customIconUUID: UUID?
        var notes: String?
        var times: Times
        var isExpanded: Bool
        var tags: [String]
        var customData: [CustomDataItem]
        var defaultAutoTypeSequence: String?
        var enableAutoType: Bool?
        var enableSearching: Bool?
        var lastTopVisibleEntry: UUID?
        var previousParentGroup: UUID?
        var subgroups: [Group]
        var entries: [Entry]
        var unmanagedChildren: [XmlNode]
        var kdb1GroupId: UInt32?

        init(
            uuid: UUID = UUID(),
            name: String,
            iconId: Int? = 48,
            now: Date = Date()
        ) {
            self.uuid = uuid
            self.name = name
            self.iconId = iconId
            self.customIconUUID = nil
            self.notes = nil
            self.times = Times(now: now)
            self.isExpanded = true
            self.tags = []
            self.customData = []
            self.defaultAutoTypeSequence = nil
            self.enableAutoType = nil
            self.enableSearching = nil
            self.lastTopVisibleEntry = nil
            self.previousParentGroup = nil
            self.subgroups = []
            self.entries = []
            self.unmanagedChildren = []
            self.kdb1GroupId = nil
        }
    }

    struct Metadata: Sendable, Equatable {
        var generator: String = "szcast KeeSZ"
        var headerHash: String?
        var databaseName: String?
        var databaseNameChanged: Date?
        var databaseDescription: String?
        var databaseDescriptionChanged: Date?
        var defaultUserName: String?
        var defaultUserNameChanged: Date?
        var settingsChanged: Date?
        var color: String?
        var maintenanceHistoryDays: Int?
        var masterKeyChanged: Date?
        var masterKeyChangeRec: Int?
        var masterKeyChangeForce: Int?
        var masterKeyChangeForceOnce: Bool?
        var historyMaxItems: Int = 10
        var historyMaxSize: Int = 6 * 1024 * 1024
        var recycleBinEnabled: Bool = true
        var recycleBinUUID: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID()
        var recycleBinChanged: Date?
        var entryTemplatesGroup: UUID?
        var entryTemplatesGroupChanged: Date?
        var lastSelectedGroup: UUID?
        var lastTopVisibleGroup: UUID?
        var memoryProtection: MemoryProtection = MemoryProtection(
            protectTitle: nil, protectUsername: nil, protectPassword: true,
            protectURL: nil, protectNotes: nil)
        var customIcons: [CustomIcon] = []
        var customData: [CustomDataItem] = []
        var unmanagedChildren: [XmlNode] = []
    }

    static let zeroUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID()

    var format: Format
    var versionMinor: UInt16
    var cipher: Cipher
    var kdf: KdfConfig
    var isCompressed: Bool
    var innerStreamKind: InnerStreamKind
    var extraHeaderEntries: [UInt8: Data]
    var kdfExtraParameters: [String: KdbxVariantDictionary.Value]
    var metadata: Metadata
    var rootGroup: Group
    var deletedObjects: [DeletedObject]
    var rootUnmanagedChildren: [XmlNode]

    static func createNew(
        name: String,
        cipher: Cipher = .aes256,
        kdf: KdfConfig = .defaultArgon2id(),
        now: Date = Date()
    ) -> KdbxVault {
        let root = Group(uuid: UUID(), name: name.isEmpty ? "Database" : name, iconId: 49, now: now)
        let recycleUUID = UUID()
        var recycleGroup = Group(uuid: recycleUUID, name: "Recycle Bin", iconId: 43, now: now)
        recycleGroup.enableAutoType = false
        recycleGroup.enableSearching = false

        var populatedRoot = root
        populatedRoot.subgroups.append(recycleGroup)

        var meta = Metadata()
        meta.databaseName = name.isEmpty ? "Database" : name
        meta.databaseNameChanged = now
        meta.recycleBinEnabled = true
        meta.recycleBinUUID = recycleUUID
        meta.recycleBinChanged = now
        meta.masterKeyChanged = now
        meta.settingsChanged = now

        return KdbxVault(
            format: .kdbx4,
            versionMinor: 1,
            cipher: cipher,
            kdf: kdf,
            isCompressed: true,
            innerStreamKind: .chaCha20,
            extraHeaderEntries: [:],
            kdfExtraParameters: [:],
            metadata: meta,
            rootGroup: populatedRoot,
            deletedObjects: [],
            rootUnmanagedChildren: [])
    }

    // MARK: - Queries & Projections

    func groupTreeSummaries() -> [(uuid: UUID, name: String, path: String, depth: Int, isRecycleBin: Bool)] {
        var result: [(UUID, String, String, Int, Bool)] = []
        func walk(_ group: Group, parentPath: String?, depth: Int) {
            let isBin = isRecycleBinGroup(group)
            let path = parentPath.map { "\($0)/\(group.name)" } ?? group.name
            result.append((group.uuid, group.name, path, depth, isBin))
            for child in group.subgroups {
                walk(child, parentPath: path, depth: depth + 1)
            }
        }
        walk(rootGroup, parentPath: nil, depth: 0)
        return result
    }

    func isRecycleBinGroup(_ group: Group) -> Bool {
        if metadata.recycleBinEnabled, metadata.recycleBinUUID != Self.zeroUUID {
            if group.uuid == metadata.recycleBinUUID { return true }
        }
        return group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("Recycle Bin") == .orderedSame
    }

    func projectedEntries(includeRecycleBin: Bool = false) -> [KeeSZEntry] {
        var collected: [KeeSZEntry] = []
        func walk(_ group: Group, groupPathParts: [String], inRecycleBin: Bool) {
            let groupIsBin = inRecycleBin || isRecycleBinGroup(group)
            let currentParts = groupPathParts + [group.name]
            let displayParts = currentParts.count > 1 ? Array(currentParts.dropFirst()) : currentParts
            let groupLabel = displayParts.isEmpty ? nil : displayParts.joined(separator: "/")

            for entry in group.entries {
                if groupIsBin && !includeRecycleBin { continue }
                let entryTitle = entry.title.isEmpty ? "Untitled" : entry.title
                let fullPath = displayParts.isEmpty
                    ? entryTitle
                    : (displayParts + [entryTitle]).joined(separator: "/")
                let totpInfo = KdbxTotpParser.extractConfig(from: entry)
                let projected = KeeSZEntry(
                    path: fullPath,
                    title: entryTitle,
                    username: entry.username,
                    password: entry.password,
                    url: entry.url,
                    notes: entry.notes,
                    uuid: entry.uuid.uuidString,
                    group: groupLabel,
                    groupUUID: group.uuid,
                    customFields: entry.customFields.map {
                        KeeSZEntry.CustomField(
                            key: $0.key, value: $0.value, isProtected: $0.isProtected)
                    },
                    attachments: entry.attachments.map {
                        KeeSZEntry.AttachmentSummary(filename: $0.filename, byteCount: $0.data.count)
                    },
                    tags: entry.tags,
                    isFavorite: entry.isFavorite,
                    isInRecycleBin: groupIsBin,
                    totpConfig: totpInfo,
                    historyCount: entry.history.count,
                    creationTime: entry.times.creationTime,
                    lastModificationTime: entry.times.lastModificationTime
                )
                collected.append(projected)
            }

            for subgroup in group.subgroups {
                walk(subgroup, groupPathParts: currentParts, inRecycleBin: groupIsBin)
            }
        }
        walk(rootGroup, groupPathParts: [], inRecycleBin: false)
        return collected
    }

    func findEntry(uuid: UUID) -> (entry: Entry, groupUUID: UUID, inRecycleBin: Bool)? {
        func search(_ group: Group, inRecycleBin: Bool) -> (Entry, UUID, Bool)? {
            let isBin = inRecycleBin || isRecycleBinGroup(group)
            if let hit = group.entries.first(where: { $0.uuid == uuid }) {
                return (hit, group.uuid, isBin)
            }
            for sub in group.subgroups {
                if let hit = search(sub, inRecycleBin: isBin) { return hit }
            }
            return nil
        }
        return search(rootGroup, inRecycleBin: false)
    }

    // MARK: - Mutations

    mutating func addEntry(_ entry: Entry, toGroupUUID groupUUID: UUID? = nil, now: Date = Date()) {
        var newEntry = entry
        newEntry.times.creationTime = now
        newEntry.times.lastModificationTime = now
        newEntry.times.lastAccessTime = now
        newEntry.times.locationChanged = now
        let target = groupUUID ?? rootGroup.uuid
        if !Self.mutateGroup(uuid: target, in: &rootGroup, { group in
            group.entries.append(newEntry)
        }) {
            rootGroup.entries.append(newEntry)
        }
    }

    @discardableResult
    mutating func updateEntry(
        _ updated: Entry,
        saveHistory: Bool = true,
        targetGroupUUID: UUID? = nil,
        now: Date = Date()
    ) -> Bool {
        guard let current = findEntry(uuid: updated.uuid) else { return false }
        var next = updated
        next.times.lastModificationTime = now
        next.times.lastAccessTime = now

        if saveHistory {
            var snapshot = current.entry
            snapshot.history = []
            next.history.append(snapshot)
            trimHistory(&next)
        }

        if let targetGroupUUID, targetGroupUUID != current.groupUUID {
            next.times.locationChanged = now
            _ = Self.removeEntryFromTree(uuid: updated.uuid, in: &rootGroup)
            if !Self.mutateGroup(uuid: targetGroupUUID, in: &rootGroup, { $0.entries.append(next) }) {
                rootGroup.entries.append(next)
            }
            return true
        }

        return Self.mutateGroup(uuid: current.groupUUID, in: &rootGroup) { group in
            if let idx = group.entries.firstIndex(where: { $0.uuid == updated.uuid }) {
                group.entries[idx] = next
            }
        }
    }

    @discardableResult
    mutating func restoreHistoryEntry(
        entryUUID: UUID, historyIndex: Int, now: Date = Date()
    ) -> Bool {
        guard let current = findEntry(uuid: entryUUID),
              current.entry.history.indices.contains(historyIndex)
        else { return false }
        let archived = current.entry.history[historyIndex]
        var restored = archived
        restored.uuid = entryUUID
        restored.history = current.entry.history
        restored.previousParentGroup = current.entry.previousParentGroup
        return updateEntry(restored, saveHistory: true, now: now)
    }

    @discardableResult
    mutating func recycleOrDeleteEntry(uuid: UUID, now: Date = Date()) -> Bool {
        guard let found = findEntry(uuid: uuid) else { return false }
        if !metadata.recycleBinEnabled || found.inRecycleBin {
            return deleteEntryPermanently(uuid: uuid, now: now)
        }
        let binUUID = ensureRecycleBinGroup(now: now)
        guard var removed = Self.removeEntryFromTree(uuid: uuid, in: &rootGroup) else { return false }
        removed.previousParentGroup = found.groupUUID
        removed.times.locationChanged = now
        return Self.mutateGroup(uuid: binUUID, in: &rootGroup) { $0.entries.append(removed) }
    }

    @discardableResult
    mutating func restoreEntryFromRecycleBin(uuid: UUID, now: Date = Date()) -> Bool {
        guard let found = findEntry(uuid: uuid), found.inRecycleBin else { return false }
        guard var removed = Self.removeEntryFromTree(uuid: uuid, in: &rootGroup) else { return false }
        let destination = removed.previousParentGroup ?? rootGroup.uuid
        removed.previousParentGroup = nil
        removed.times.locationChanged = now
        if !Self.mutateGroup(uuid: destination, in: &rootGroup, { $0.entries.append(removed) }) {
            rootGroup.entries.append(removed)
        }
        return true
    }

    @discardableResult
    mutating func deleteEntryPermanently(uuid: UUID, now: Date = Date()) -> Bool {
        guard Self.removeEntryFromTree(uuid: uuid, in: &rootGroup) != nil else { return false }
        recordDeletion(uuid: uuid, now: now)
        return true
    }

    mutating func emptyRecycleBin(now: Date = Date()) {
        guard let binUUID = findRecycleBinUUID() else { return }
        var removedEntries: [Entry] = []
        var removedSubgroups: [Group] = []
        _ = Self.mutateGroup(uuid: binUUID, in: &rootGroup) { bin in
            removedEntries = bin.entries
            removedSubgroups = bin.subgroups
            bin.entries.removeAll()
            bin.subgroups.removeAll()
        }
        for entry in removedEntries {
            recordDeletion(uuid: entry.uuid, now: now)
        }
        for sub in removedSubgroups {
            recordSubtreeDeletions(sub, now: now)
        }
    }

    @discardableResult
    mutating func addGroup(name: String, parentUUID: UUID? = nil, now: Date = Date()) -> UUID {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = Group(uuid: UUID(), name: clean.isEmpty ? "New Folder" : clean, iconId: 48, now: now)
        let target = parentUUID ?? rootGroup.uuid
        if !Self.mutateGroup(uuid: target, in: &rootGroup, { $0.subgroups.append(group) }) {
            rootGroup.subgroups.append(group)
        }
        return group.uuid
    }

    @discardableResult
    mutating func renameGroup(uuid: UUID, name: String, now: Date = Date()) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        return Self.mutateGroup(uuid: uuid, in: &rootGroup) { group in
            group.name = clean
            group.times.lastModificationTime = now
        }
    }

    mutating func upgradeToKdbx4(now: Date = Date()) {
        format = .kdbx4
        versionMinor = 1
        if case .aes = kdf {
            kdf = .defaultArgon2id()
        }
        innerStreamKind = .chaCha20
        isCompressed = true
        metadata.headerHash = nil
        metadata.settingsChanged = now
        extraHeaderEntries.removeAll()
    }

    private mutating func ensureRecycleBinGroup(now: Date) -> UUID {
        if let existing = findRecycleBinUUID() {
            return existing
        }
        let binUUID = UUID()
        var bin = Group(uuid: binUUID, name: "Recycle Bin", iconId: 43, now: now)
        bin.enableAutoType = false
        bin.enableSearching = false
        rootGroup.subgroups.append(bin)
        metadata.recycleBinUUID = binUUID
        metadata.recycleBinChanged = now
        return binUUID
    }

    private func findRecycleBinUUID() -> UUID? {
        if metadata.recycleBinUUID != Self.zeroUUID, groupExists(uuid: metadata.recycleBinUUID, in: rootGroup) {
            return metadata.recycleBinUUID
        }
        return findGroupUUIDNamedRecycleBin(in: rootGroup)
    }

    private func groupExists(uuid: UUID, in group: Group) -> Bool {
        if group.uuid == uuid { return true }
        return group.subgroups.contains { groupExists(uuid: uuid, in: $0) }
    }

    private func findGroupUUIDNamedRecycleBin(in group: Group) -> UUID? {
        if group.name.caseInsensitiveCompare("Recycle Bin") == .orderedSame {
            return group.uuid
        }
        for sub in group.subgroups {
            if let hit = findGroupUUIDNamedRecycleBin(in: sub) { return hit }
        }
        return nil
    }

    private mutating func recordSubtreeDeletions(_ group: Group, now: Date) {
        for entry in group.entries { recordDeletion(uuid: entry.uuid, now: now) }
        for sub in group.subgroups { recordSubtreeDeletions(sub, now: now) }
        recordDeletion(uuid: group.uuid, now: now)
    }

    private mutating func recordDeletion(uuid: UUID, now: Date) {
        if let idx = deletedObjects.firstIndex(where: { $0.uuid == uuid }) {
            deletedObjects[idx].deletionTime = now
        } else {
            deletedObjects.append(DeletedObject(uuid: uuid, deletionTime: now))
        }
    }

    private func trimHistory(_ entry: inout Entry) {
        let maxItems = max(0, metadata.historyMaxItems)
        if entry.history.count > maxItems {
            entry.history.removeFirst(entry.history.count - maxItems)
        }
        let maxSize = max(0, metadata.historyMaxSize)
        guard maxSize > 0 else { return }
        func estimatedSize(_ item: Entry) -> Int {
            item.fields.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
                + item.attachments.reduce(0) { $0 + $1.data.count }
        }
        var total = entry.history.reduce(0) { $0 + estimatedSize($1) }
        while total > maxSize, !entry.history.isEmpty {
            total -= estimatedSize(entry.history[0])
            entry.history.removeFirst()
        }
    }

    private static func mutateGroup(
        uuid: UUID, in group: inout Group, _ mutate: (inout Group) -> Void
    ) -> Bool {
        if group.uuid == uuid {
            mutate(&group)
            return true
        }
        for i in group.subgroups.indices
            where Self.mutateGroup(uuid: uuid, in: &group.subgroups[i], mutate)
        {
            return true
        }
        return false
    }

    private static func removeEntryFromTree(uuid: UUID, in group: inout Group) -> Entry? {
        if let idx = group.entries.firstIndex(where: { $0.uuid == uuid }) {
            return group.entries.remove(at: idx)
        }
        for i in group.subgroups.indices {
            if let hit = Self.removeEntryFromTree(uuid: uuid, in: &group.subgroups[i]) {
                return hit
            }
        }
        return nil
    }
    static func randomBytes(_ count: Int) -> Data {
        var rng = SystemRandomNumberGenerator()
        var buf = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            buf[i] = UInt8.random(in: 0...255, using: &rng)
        }
        return Data(buf)
    }
}
