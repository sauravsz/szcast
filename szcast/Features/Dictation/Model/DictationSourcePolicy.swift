import CryptoKit
import Foundation

enum DictationSourcePolicy: Sendable {
    static let defaultMaxExtractBytes: Int64 = 262_144

    struct Namespace: Hashable, Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let bytes: Data

        init(bytes: Data) {
            self.bytes = bytes
        }

        static func random() -> Namespace {
            SymmetricKey(size: .bits256).withUnsafeBytes { Namespace(bytes: Data($0)) }
        }

        var isValid: Bool { bytes.count >= 16 }
        var description: String { "Namespace(bytes: \(bytes.count))" }
        var debugDescription: String { description }
    }

    struct RootID: Hashable, Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let rawValue: String
        var description: String { rawValue }
        var debugDescription: String { rawValue }
    }

    struct ProjectID: Hashable, Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let rawValue: String
        var description: String { rawValue }
        var debugDescription: String { rawValue }
    }

    struct DocumentID: Hashable, Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let rawValue: String
        var description: String { rawValue }
        var debugDescription: String { rawValue }
    }

    enum SourceKind: String, Codable, CaseIterable, Sendable, Hashable {
        case regularFile
        case directory
        case symlink
        case specialFile
        case appHistory
        case macFilenameMetadata
    }

    enum AccessState: String, Codable, CaseIterable, Sendable, Hashable {
        case readable
        case unreadable
        case unknown
    }

    struct FileIdentity: Hashable, Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let volumeID: String
        let fileNumber: UInt64
        var description: String { "FileIdentity(present)" }
        var debugDescription: String { description }
    }

    /// Supply only after checking the entire path, including enclosing packages and links.
    struct PathEvidence: Hashable, Sendable {
        let hasSymlinkComponent: Bool
        let hasPackageComponent: Bool
        let isDatalessPlaceholder: Bool
    }

    struct SourceDescriptor: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let sourceKind: SourceKind
        let rootID: RootID
        let relativeComponents: [String]
        let fileIdentity: FileIdentity?
        let size: Int64?
        let modifiedAt: Date?
        let policyRevision: UInt64
        let accessState: AccessState
        let pathEvidence: PathEvidence?

        init(
            sourceKind: SourceKind,
            rootID: RootID,
            relativeComponents: [String],
            fileIdentity: FileIdentity? = nil,
            size: Int64? = nil,
            modifiedAt: Date? = nil,
            policyRevision: UInt64 = 1,
            accessState: AccessState = .unknown,
            pathEvidence: PathEvidence? = nil
        ) {
            self.sourceKind = sourceKind
            self.rootID = rootID
            self.relativeComponents = relativeComponents
            self.fileIdentity = fileIdentity
            self.size = size
            self.modifiedAt = modifiedAt
            self.policyRevision = policyRevision
            self.accessState = accessState
            self.pathEvidence = pathEvidence
        }

        // Redact relative path components so descriptors never leak filenames into logs.
        var description: String {
            let kind = sourceKind.rawValue
            return "SourceDescriptor(kind: \(kind), depth: \(relativeComponents.count))"
        }

        var debugDescription: String { description }
    }

    enum RootKind: String, Codable, CaseIterable, Sendable, Hashable {
        case aiosWorkspace
        case obsidianMirror
        case academicRoot
        case researchRoot
        case repositoryRoot
        case customScoped
    }

    struct ApprovedRoot: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let id: RootID
        let kind: RootKind
        let rawPath: String
        let resolvedPath: String
        let isSymlink: Bool
        let isAvailable: Bool
        let defaultProjectKind: ProjectKind?

        init(
            id: RootID,
            kind: RootKind,
            rawPath: String,
            resolvedPath: String,
            isSymlink: Bool = false,
            isAvailable: Bool = true,
            defaultProjectKind: ProjectKind? = nil
        ) {
            self.id = id
            self.kind = kind
            self.rawPath = rawPath
            self.resolvedPath = resolvedPath
            self.isSymlink = isSymlink
            self.isAvailable = isAvailable
            self.defaultProjectKind = defaultProjectKind
        }

        var description: String { "ApprovedRoot(kind: \(kind.rawValue))" }
        var debugDescription: String { description }
    }

    enum SourceCategory: String, Codable, CaseIterable, Sendable, Hashable {
        case projects
        case repositories
        case academic
        case research
        case areas
        case resources
        case archives
        case obsidianMirror
        case customScoped

        static let defaultApproved: Set<SourceCategory> = [
            .projects, .repositories, .academic, .research, .areas, .resources, .archives
        ]
    }

    enum ProjectKind: String, Codable, CaseIterable, Sendable, Hashable {
        case project
        case repository
        case coursework
        case research
        case area
        case mirrorSubtree
        case archive
    }

    struct ProjectBoundary: Hashable, Codable, Sendable {
        let rootID: RootID
        let prefixComponents: [String]
        let kind: ProjectKind

        init(rootID: RootID, prefixComponents: [String], kind: ProjectKind) {
            self.rootID = rootID
            self.prefixComponents = prefixComponents
            self.kind = kind
        }
    }

    struct FocusRule: Hashable, Codable, Sendable {
        let rootID: RootID
        let prefixComponents: [String]
        let mode: DictationWordFolderFocus

        init(rootID: RootID, prefixComponents: [String], mode: DictationWordFolderFocus) {
            self.rootID = rootID
            self.prefixComponents = prefixComponents
            self.mode = mode
        }
    }

    enum Priority: String, Codable, CaseIterable, Sendable, Hashable {
        case normal
        case focused
    }

    enum ContentClass: String, Codable, CaseIterable, Sendable, Hashable {
        case markdown
        case plainText
        case repositorySource
        case pdf
        case officeDocument
        case structuredConfig
        case folderMap
        case sensitive
        case binaryOrMedia
        case directory
        case unknown
    }

    struct DeniedRelativePath: Hashable, Codable, Sendable {
        let rootID: RootID
        let components: [String]
    }

    struct Environment: Sendable, Equatable {
        let namespace: Namespace
        let policyRevision: UInt64
        let roots: [ApprovedRoot]
        let projectBoundaries: [ProjectBoundary]
        let focusRules: [FocusRule]
        let deniedRelativePaths: Set<DeniedRelativePath>
        let deniedDocumentIDs: Set<DocumentID>

        init(
            namespace: Namespace,
            policyRevision: UInt64 = 1,
            roots: [ApprovedRoot],
            projectBoundaries: [ProjectBoundary] = [],
            focusRules: [FocusRule] = [],
            deniedRelativePaths: Set<DeniedRelativePath> = [],
            deniedDocumentIDs: Set<DocumentID> = []
        ) {
            self.namespace = namespace
            self.policyRevision = policyRevision
            self.roots = roots
            self.projectBoundaries = projectBoundaries
            self.focusRules = focusRules
            self.deniedRelativePaths = deniedRelativePaths
            self.deniedDocumentIDs = deniedDocumentIDs
        }
    }

    struct Settings: Sendable, Equatable, Codable {
        let isEnabled: Bool
        let enabledCategories: Set<SourceCategory>
        let markdownEnabled: Bool
        let includeObsidianMirror: Bool
        let repositorySourceEnabled: Bool
        let allowBoundedPDFExtraction: Bool
        let maxExtractBytes: Int64

        init(
            isEnabled: Bool = true,
            enabledCategories: Set<SourceCategory> = SourceCategory.defaultApproved,
            markdownEnabled: Bool = true,
            includeObsidianMirror: Bool = false,
            repositorySourceEnabled: Bool = false,
            allowBoundedPDFExtraction: Bool = false,
            maxExtractBytes: Int64 = defaultMaxExtractBytes
        ) {
            self.isEnabled = isEnabled
            self.enabledCategories = enabledCategories
            self.markdownEnabled = markdownEnabled
            self.includeObsidianMirror = includeObsidianMirror
            self.repositorySourceEnabled = repositorySourceEnabled
            self.allowBoundedPDFExtraction = allowBoundedPDFExtraction
            self.maxExtractBytes = maxExtractBytes
        }
    }

    enum Eligibility: String, Codable, CaseIterable, Sendable, Hashable {
        case reject
        case metadataOnly
        case extractText
    }

    enum Reason: String, Codable, CaseIterable, Sendable, Hashable {
        case policyDisabled
        case invalidNamespace
        case unapprovedRoot
        case rootNotCanonical
        case rootUnavailable
        case stalePolicyRevision
        case categoryDisabled
        case mirrorDisabled
        case invalidPath
        case pathTraversal
        case hiddenComponent
        case outsideApprovedRoot
        case nonLocalDocumentURL
        case missingDocumentURL
        case symlinkDetected
        case packageOrBundle
        case unsupportedSpecialFile
        case datalessPlaceholder
        case ignoredDirectoryTree
        case sensitiveContent
        case deniedByPolicy
        case generatedIndexMap
        case unreadableOrUnknown
        case missingRequiredMetadata
        case emptyFile
        case exceedsExtractSizeLimit
        case separatePreExistingChannel
        case unsupportedContentType
        case metadataOnlyFormat
        case pdfRequiresIsolatedHelper
        case structuredConfigMetadataOnly
        case directoryMetadataOnly
        case eligibleMarkdown
        case eligiblePlainText
        case eligibleRepositorySource
        case eligiblePDFWithHelper
    }

    struct Decision: Hashable, Sendable {
        let eligibility: Eligibility
        let reason: Reason
        let category: SourceCategory?
        let contentClass: ContentClass
        let priority: Priority
        let projectID: ProjectID?
        let projectKind: ProjectKind?
        let documentID: DocumentID?

        static func reject(_ reason: Reason, contentClass: ContentClass = .unknown) -> Decision {
            Decision(
                eligibility: .reject,
                reason: reason,
                category: nil,
                contentClass: contentClass,
                priority: .normal,
                projectID: nil,
                projectKind: nil,
                documentID: nil
            )
        }
    }

    struct ActiveDocumentContext: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        var description: String { "ActiveDocumentContext(redacted)" }
        var debugDescription: String { description }
        let descriptor: SourceDescriptor?
        let bundleID: String?
        let appName: String?
        let windowTitle: String?
        let documentURLString: String?
        let resolvedDocumentURLString: String?
        let hasSymlinkComponent: Bool
        let isPackage: Bool
        let accessState: AccessState

        init(
            bundleID: String? = nil,
            appName: String? = nil,
            windowTitle: String? = nil,
            documentURLString: String?,
            resolvedDocumentURLString: String? = nil,
            descriptor: SourceDescriptor? = nil,
            hasSymlinkComponent: Bool = false,
            isPackage: Bool = false,
            accessState: AccessState = .readable
        ) {
            self.bundleID = bundleID
            self.appName = appName
            self.windowTitle = windowTitle
            self.documentURLString = documentURLString
            self.resolvedDocumentURLString = resolvedDocumentURLString
            self.descriptor = descriptor
            self.hasSymlinkComponent = hasSymlinkComponent
            self.isPackage = isPackage
            self.accessState = accessState
        }
    }

    struct MatchedActiveDocument: Hashable, Sendable {
        let rootID: RootID
        let documentID: DocumentID
        let projectID: ProjectID?
        let projectKind: ProjectKind?
        let category: SourceCategory
        let contentClass: ContentClass
        let pathEligibility: Eligibility
        let priority: Priority
    }

    enum ActiveDocumentResolution: Hashable, Sendable {
        case matched(MatchedActiveDocument)
        case unmatched(Reason)
        case rejected(Reason)
    }

    private enum AIOSFolder {
        static let inbox = "AIOS — 0. Inbox"
        static let projects = "AIOS — 1. Projects"
        static let areas = "AIOS — 2. Areas"
        static let githubRepos = "Github Repos"
        static let resources = "AIOS — 3. Resources"
        static let vault = "Vault"
        static let archives = "AIOS — 4. Archives"
    }

    private static let additionalIgnoredDirectories: Set<String> = [
        "venv", "carthage", "checkouts", "xcuserdata", "vendor", "deriveddata", "pods",
        "audiorecordings", "caches", "cache", "logs", "crashreporter", "trash", "coresimulator"
    ]

    private static let packageExtensions: Set<String> = [
        "app", "appex", "framework", "bundle", "plugin", "kext", "xpc",
        "photoslibrary", "xcodeproj", "xcworkspace", "playground"
    ]

    private static let sensitiveExactNames: Set<String> = [
        "accounts.json", ".env", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"
    ]

    private static let sensitiveExtensions: Set<String> = [
        "kdbx", "kdb", "2fas", "1pux", "p12", "pfx", "pem", "key", "sealed",
        "p8", "mobileprovision", "keystore", "jks"
    ]

    private static let markdownExtensions: Set<String> = ["md", "markdown"]
    private static let plainTextExtensions: Set<String> = ["txt", "text", "rst", "org", "tex", "bib"]
    private static let repositorySourceExtensions: Set<String> = [
        "swift", "py", "ts", "tsx", "js", "jsx", "rs", "go", "java", "kt",
        "c", "cpp", "h", "hpp", "m", "mm", "sql", "sh", "zsh"
    ]
    private static let officeExtensions: Set<String> = [
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "rtf",
        "pages", "numbers", "keynote", "odt", "ods", "odp"
    ]
    private static let structuredConfigExtensions: Set<String> = [
        "json", "yaml", "yml", "toml", "xml", "plist", "csv", "tsv", "ini", "cfg", "conf"
    ]

    static func evaluate(
        _ descriptor: SourceDescriptor,
        environment: Environment,
        settings: Settings
    ) -> Decision {
        if let preCheck = preflightFailure(descriptor: descriptor, environment: environment, settings: settings) {
            return preCheck
        }
        let roots = environment.roots.filter { $0.id == descriptor.rootID }
        guard roots.count == 1, let root = roots.first else {
            return .reject(.unapprovedRoot)
        }
        let components = descriptor.relativeComponents.map(\.precomposedStringWithCanonicalMapping)
        let decision = evaluateInRoot(descriptor, root: root, normalizedComponents: components,
                                      environment: environment, settings: settings)
        guard decision.eligibility != .reject else { return decision }

        // The narrowest approval owns identity. A broader scope can only reduce access.
        let rootPath = pathComponents(root.rawPath)
        let path = rootPath + components
        var result = decision
        for other in environment.roots where other.id != root.id {
            let prefix = pathComponents(other.rawPath)
            guard startsWith(path, prefix: prefix) else { continue }
            guard prefix.count < rootPath.count,
                  environment.roots.filter({ $0.id == other.id }).count == 1 else {
                return .reject(.unapprovedRoot)
            }
            let parent = evaluateInRoot(descriptor, root: other, normalizedComponents: Array(path.dropFirst(prefix.count)),
                                        environment: environment, settings: settings)
            if parent.eligibility == .reject { return parent }
            if parent.eligibility == .metadataOnly && result.eligibility == .extractText {
                result = Decision(
                    eligibility: .metadataOnly, reason: parent.reason, category: decision.category,
                    contentClass: decision.contentClass, priority: decision.priority, projectID: decision.projectID,
                    projectKind: decision.projectKind, documentID: decision.documentID
                )
            }
        }
        return result
    }

    private static func evaluateInRoot(
        _ descriptor: SourceDescriptor, root: ApprovedRoot, normalizedComponents: [String],
        environment: Environment, settings: Settings
    ) -> Decision {
        if let rootFailure = validateRoot(root) { return rootFailure }
        if let pathFailure = validateComponents(
            normalizedComponents,
            isDirectory: descriptor.sourceKind == .directory,
            root: root,
            environment: environment
        ) {
            return pathFailure
        }

        guard let categoryInfo = resolveCategory(
            root: root,
            normalizedComponents: normalizedComponents,
            environment: environment,
            settings: settings
        ) else {
            return .reject(.categoryDisabled)
        }
        if let categoryFailure = categoryInfo.failure {
            return categoryFailure
        }
        guard let category = categoryInfo.category else {
            return .reject(.categoryDisabled)
        }

        if descriptor.sourceKind == .regularFile {
            guard let size = descriptor.size, descriptor.modifiedAt?.timeIntervalSince1970.isFinite == true else {
                return .reject(.missingRequiredMetadata)
            }
            guard size >= 0 else {
                return .reject(.invalidPath)
            }
            if size == 0 {
                return .reject(.emptyFile)
            }
        }

        let contentResolution = resolveContentEligibility(
            isDirectory: descriptor.sourceKind == .directory,
            normalizedComponents: normalizedComponents,
            size: descriptor.size ?? 0,
            category: category,
            rootKind: root.kind,
            settings: settings
        )
        guard contentResolution.eligibility != .reject else {
            return .reject(contentResolution.reason, contentClass: contentResolution.contentClass)
        }

        let docID = deriveDocumentID(
            namespace: environment.namespace,
            rootID: root.id,
            normalizedComponents: normalizedComponents
        )
        if environment.deniedDocumentIDs.contains(docID) || hasDeniedAncestor(
            rootID: root.id, components: normalizedComponents, environment: environment
        ) {
            return .reject(.deniedByPolicy, contentClass: contentResolution.contentClass)
        }

        let boundary = resolveProjectBoundary(
            root: root,
            normalizedComponents: normalizedComponents,
            isDirectory: descriptor.sourceKind == .directory,
            explicitBoundaries: environment.projectBoundaries
        )
        let projectID = boundary.map {
            deriveProjectID(
                namespace: environment.namespace,
                rootID: root.id,
                kind: $0.kind,
                normalizedBoundaryComponents: $0.prefixComponents
            )
        }
        let priority = resolvePriority(
            rootID: root.id,
            normalizedComponents: normalizedComponents,
            focusRules: environment.focusRules
        )

        return Decision(
            eligibility: contentResolution.eligibility,
            reason: contentResolution.reason,
            category: category,
            contentClass: contentResolution.contentClass,
            priority: priority,
            projectID: projectID,
            projectKind: boundary?.kind,
            documentID: docID
        )
    }

    static func resolveActiveDocument(
        _ context: ActiveDocumentContext,
        environment: Environment,
        settings: Settings
    ) -> ActiveDocumentResolution {
        guard settings.isEnabled else { return .rejected(.policyDisabled) }
        guard environment.namespace.isValid else { return .rejected(.invalidNamespace) }
        if DictationVocabularyExtractor.isSensitiveApp(bundleID: context.bundleID, appName: context.appName)
            || DictationVocabularyExtractor.isSensitiveTextOrPath(context.windowTitle)
            || DictationVocabularyExtractor.isSensitiveTextOrPath(context.documentURLString) {
            return .rejected(.sensitiveContent)
        }
        guard !context.hasSymlinkComponent else { return .rejected(.symlinkDetected) }
        guard !context.isPackage else { return .rejected(.packageOrBundle) }
        guard context.accessState == .readable else { return .rejected(.unreadableOrUnknown) }

        guard let rawDoc = context.documentURLString, !rawDoc.isEmpty else {
            return .unmatched(.missingDocumentURL)
        }

        let candidatePath: String
        do {
            candidatePath = try localPath(rawDoc)
            if let resolved = context.resolvedDocumentURLString, try localPath(resolved) != candidatePath {
                return .rejected(.symlinkDetected)
            }
        } catch {
            return .rejected(error.reason)
        }
        let candidateComponents = pathComponents(candidatePath)
        guard let matchedRoot = longestMatchingRoot(for: candidateComponents, in: environment.roots) else {
            return .unmatched(.outsideApprovedRoot)
        }
        if let rootFailure = validateRoot(matchedRoot) {
            return .rejected(rootFailure.reason)
        }

        let rootDepth = pathComponents(matchedRoot.rawPath).count
        let components = Array(candidateComponents.dropFirst(rootDepth))
        guard !components.isEmpty else {
            return .rejected(.invalidPath)
        }

        // A window URL can select existing evidence, never manufacture file metadata or access.
        guard let descriptor = context.descriptor else { return .unmatched(.missingRequiredMetadata) }
        guard descriptor.rootID == matchedRoot.id, descriptor.relativeComponents == components else {
            return .unmatched(.invalidPath)
        }
        let decision = evaluate(descriptor, environment: environment, settings: settings)
        if descriptor.sourceKind == .directory { return .rejected(.invalidPath) }
        guard decision.eligibility != .reject,
              let category = decision.category,
              let docID = decision.documentID else {
            return .rejected(decision.reason)
        }

        return .matched(
            MatchedActiveDocument(
                rootID: matchedRoot.id,
                documentID: docID,
                projectID: decision.projectID,
                projectKind: decision.projectKind,
                category: category,
                contentClass: decision.contentClass,
                pathEligibility: decision.eligibility,
                priority: decision.priority
            )
        )
    }

    static func deriveDocumentID(
        namespace: Namespace,
        rootID: RootID,
        relativeComponents: [String]
    ) -> DocumentID {
        let normalized = relativeComponents.map(\.precomposedStringWithCanonicalMapping)
        return deriveDocumentID(namespace: namespace, rootID: rootID, normalizedComponents: normalized)
    }

    static func deriveProjectID(
        namespace: Namespace,
        rootID: RootID,
        kind: ProjectKind,
        boundaryComponents: [String]
    ) -> ProjectID {
        let normalized = boundaryComponents.map(\.precomposedStringWithCanonicalMapping)
        return deriveProjectID(
            namespace: namespace,
            rootID: rootID,
            kind: kind,
            normalizedBoundaryComponents: normalized
        )
    }

    private static func preflightFailure(
        descriptor: SourceDescriptor,
        environment: Environment,
        settings: Settings
    ) -> Decision? {
        guard settings.isEnabled else { return .reject(.policyDisabled) }
        guard environment.namespace.isValid else { return .reject(.invalidNamespace) }
        guard descriptor.policyRevision == environment.policyRevision else {
            return .reject(.stalePolicyRevision)
        }
        switch descriptor.sourceKind {
        case .appHistory, .macFilenameMetadata:
            return .reject(.separatePreExistingChannel)
        case .symlink:
            return .reject(.symlinkDetected)
        case .specialFile:
            return .reject(.unsupportedSpecialFile)
        case .regularFile, .directory:
            break
        }
        guard descriptor.accessState == .readable else { return .reject(.unreadableOrUnknown) }
        guard let evidence = descriptor.pathEvidence else { return .reject(.missingRequiredMetadata) }
        if evidence.hasSymlinkComponent { return .reject(.symlinkDetected) }
        if evidence.hasPackageComponent { return .reject(.packageOrBundle) }
        if evidence.isDatalessPlaceholder { return .reject(.datalessPlaceholder) }
        return nil
    }

    private static func validateRoot(_ root: ApprovedRoot) -> Decision? {
        let path = root.rawPath
        guard !root.isSymlink, path == root.resolvedPath, path.hasPrefix("/"), !path.hasSuffix("/"),
              !path.contains("//"), !path.contains("\\"), !path.contains("\0"), !hasTraversalSegment(in: path),
              !root.id.rawValue.isEmpty, !root.id.rawValue.contains("\0") else {
            return .reject(.rootNotCanonical)
        }
        for name in pathComponents(path) {
            if isHidden(name) || isIgnoredDirectory(name) || hasPackageExtension(name) || isSensitiveComponent(name) {
                return .reject(.unapprovedRoot)
            }
        }
        guard root.isAvailable else { return .reject(.rootUnavailable) }
        return nil
    }

    private static func hasDeniedAncestor(
        rootID: RootID, components: [String], environment: Environment
    ) -> Bool {
        guard !environment.deniedDocumentIDs.isEmpty else { return false }
        return components.indices.contains { count in
            let id = deriveDocumentID(
                namespace: environment.namespace, rootID: rootID, normalizedComponents: Array(components.prefix(count))
            )
            return environment.deniedDocumentIDs.contains(id)
        }
    }

    private static func validateComponents(
        _ components: [String],
        isDirectory: Bool,
        root: ApprovedRoot,
        environment: Environment
    ) -> Decision? {
        if !isDirectory && components.isEmpty {
            return .reject(.invalidPath)
        }
        let relativePath = components.joined(separator: "/")
        if environment.deniedRelativePaths.contains(where: {
            $0.rootID == root.id && startsWith(components, prefix: $0.components)
        }) {
            return .reject(.deniedByPolicy)
        }

        for (index, rawComponent) in components.enumerated() {
            if rawComponent.isEmpty || rawComponent == "." || rawComponent == ".."
                || rawComponent.utf8.contains(0x2F) || rawComponent.utf8.contains(0x5C) || rawComponent.utf8.contains(0) {
                return .reject(.pathTraversal)
            }
            if isHidden(rawComponent) {
                return .reject(.hiddenComponent)
            }
            let isLastComponent = index == components.count - 1
            let isDirComponent = isDirectory || !isLastComponent
            if isDirComponent && isIgnoredDirectory(rawComponent) {
                return .reject(.ignoredDirectoryTree)
            }
            if isDirComponent && hasPackageExtension(rawComponent) {
                return .reject(.packageOrBundle)
            }
            if isSensitiveComponent(rawComponent) {
                return .reject(.sensitiveContent, contentClass: .sensitive)
            }
        }

        if !relativePath.isEmpty && DictationVocabularyExtractor.isSensitiveTextOrPath(relativePath) {
            return .reject(.sensitiveContent, contentClass: .sensitive)
        }

        let path = pathComponents(root.rawPath) + components
        // A mirror or a more specific approved root may move the Areas boundary deeper in the path.
        let parts = path.map { $0.lowercased() }
        let areas = AIOSFolder.areas.lowercased()
        if zip(parts, parts.dropFirst()).contains(where: { parent, child in
            parent == areas && ["all documents", "holding tax", "cv"].contains(child)
        }) {
            return .reject(.deniedByPolicy)
        }
        return nil
    }

    private static func resolveCategory(
        root: ApprovedRoot,
        normalizedComponents: [String],
        environment: Environment,
        settings: Settings
    ) -> (category: SourceCategory?, failure: Decision?)? {
        let structuralCategory: SourceCategory?
        switch root.kind {
        case .obsidianMirror:
            guard settings.includeObsidianMirror && settings.enabledCategories.contains(.obsidianMirror) else {
                return (nil, .reject(.mirrorDisabled))
            }
            structuralCategory = .obsidianMirror
        case .academicRoot:
            structuralCategory = .academic
        case .researchRoot:
            structuralCategory = .research
        case .repositoryRoot:
            structuralCategory = .repositories
        case .customScoped:
            structuralCategory = .customScoped
        case .aiosWorkspace:
            guard let top = normalizedComponents.first else {
                return (nil, .reject(.categoryDisabled))
            }
            switch top {
            case AIOSFolder.projects:
                structuralCategory = .projects
            case AIOSFolder.areas:
                if normalizedComponents.count >= 2,
                   normalizedComponents[1].lowercased() == AIOSFolder.githubRepos.lowercased() {
                    guard settings.enabledCategories.contains(.areas) else { return (nil, .reject(.categoryDisabled)) }
                    structuralCategory = .repositories
                } else {
                    structuralCategory = .areas
                }
            case AIOSFolder.resources:
                if normalizedComponents.count >= 2 && normalizedComponents[1].lowercased() == AIOSFolder.vault.lowercased() {
                    guard settings.includeObsidianMirror && settings.enabledCategories.contains(.obsidianMirror) else {
                        return (nil, .reject(.mirrorDisabled))
                    }
                    guard settings.enabledCategories.contains(.resources) else { return (nil, .reject(.categoryDisabled)) }
                    structuralCategory = .obsidianMirror
                } else {
                    structuralCategory = .resources
                }
            case AIOSFolder.archives:
                structuralCategory = .archives
            case AIOSFolder.inbox:
                return (nil, .reject(.categoryDisabled))
            default:
                return (nil, .reject(.categoryDisabled))
            }
        }

        guard let category = structuralCategory else { return nil }
        guard settings.enabledCategories.contains(category) else {
            return (nil, .reject(.categoryDisabled))
        }

        // Mirror consent never grants access to disabled categories in the copied hierarchy.
        // Include the root itself so approving a narrower subtree cannot skip its parents.
        if let failure = enclosingCategoryFailure(root: root, components: normalizedComponents, settings: settings) {
            return (nil, .reject(failure))
        }

        // Longest boundary controls identity, but every enclosing restriction still applies.
        if let kind = root.defaultProjectKind {
            if kind == .mirrorSubtree && !settings.includeObsidianMirror { return (nil, .reject(.mirrorDisabled)) }
            guard settings.enabledCategories.contains(requiredCategory(for: kind)) else {
                return (nil, .reject(.categoryDisabled))
            }
        }
        for boundary in environment.projectBoundaries where boundary.rootID == root.id {
            guard startsWith(normalizedComponents, prefix: boundary.prefixComponents) else { continue }
            if boundary.kind == .mirrorSubtree && !settings.includeObsidianMirror {
                return (nil, .reject(.mirrorDisabled))
            }
            guard settings.enabledCategories.contains(requiredCategory(for: boundary.kind)) else {
                return (nil, .reject(.categoryDisabled))
            }
        }
        return (category, nil)
    }

    private static func enclosingCategoryFailure(
        root: ApprovedRoot, components: [String], settings: Settings
    ) -> Reason? {
        let path = pathComponents(root.rawPath.lowercased()) + components.map { $0.lowercased() }
        let enabled = settings.enabledCategories
        for (index, folder) in path.enumerated() {
            let child = index + 1 < path.count ? path[index + 1] : nil
            switch folder {
            case AIOSFolder.inbox.lowercased():
                return .categoryDisabled
            case AIOSFolder.projects.lowercased():
                guard enabled.contains(.projects) else { return .categoryDisabled }
            case AIOSFolder.areas.lowercased():
                guard enabled.contains(.areas) else { return .categoryDisabled }
                if child == AIOSFolder.githubRepos.lowercased(), !enabled.contains(.repositories) {
                    return .categoryDisabled
                }
            case AIOSFolder.resources.lowercased():
                guard enabled.contains(.resources) else { return .categoryDisabled }
                if child == AIOSFolder.vault.lowercased(),
                   !settings.includeObsidianMirror || !enabled.contains(.obsidianMirror) {
                    return .mirrorDisabled
                }
            case AIOSFolder.archives.lowercased():
                guard enabled.contains(.archives) else { return .categoryDisabled }
            default:
                continue
            }
        }
        return nil
    }

    private static func requiredCategory(for kind: ProjectKind) -> SourceCategory {
        switch kind {
        case .project: return .projects
        case .repository: return .repositories
        case .coursework: return .academic
        case .research: return .research
        case .area: return .areas
        case .mirrorSubtree: return .obsidianMirror
        case .archive: return .archives
        }
    }

    private static func resolveContentEligibility(
        isDirectory: Bool,
        normalizedComponents: [String],
        size: Int64,
        category: SourceCategory,
        rootKind: RootKind,
        settings: Settings
    ) -> (eligibility: Eligibility, reason: Reason, contentClass: ContentClass) {
        if isDirectory {
            return (.metadataOnly, .directoryMetadataOnly, .directory)
        }
        let filename = normalizedComponents.last ?? ""
        if filename.lowercased() == "index.md" {
            return (.reject, .generatedIndexMap, .folderMap)
        }
        let ext = fileExtension(of: filename)

        if markdownExtensions.contains(ext) {
            guard settings.markdownEnabled else {
                return (.reject, .categoryDisabled, .markdown)
            }
            if size > settings.maxExtractBytes {
                return (.metadataOnly, .exceedsExtractSizeLimit, .markdown)
            }
            return (.extractText, .eligibleMarkdown, .markdown)
        }

        if plainTextExtensions.contains(ext) {
            if size > settings.maxExtractBytes {
                return (.metadataOnly, .exceedsExtractSizeLimit, .plainText)
            }
            return (.extractText, .eligiblePlainText, .plainText)
        }

        if repositorySourceExtensions.contains(ext) {
            if (category == .repositories || rootKind == .repositoryRoot) && settings.repositorySourceEnabled {
                if size > settings.maxExtractBytes {
                    return (.metadataOnly, .exceedsExtractSizeLimit, .repositorySource)
                }
                return (.extractText, .eligibleRepositorySource, .repositorySource)
            }
            return (.metadataOnly, .metadataOnlyFormat, .repositorySource)
        }

        if ext == "pdf" {
            if settings.allowBoundedPDFExtraction {
                if size > settings.maxExtractBytes {
                    return (.metadataOnly, .exceedsExtractSizeLimit, .pdf)
                }
                return (.extractText, .eligiblePDFWithHelper, .pdf)
            }
            return (.metadataOnly, .pdfRequiresIsolatedHelper, .pdf)
        }

        if officeExtensions.contains(ext) {
            return (.metadataOnly, .metadataOnlyFormat, .officeDocument)
        }

        if structuredConfigExtensions.contains(ext) {
            return (.metadataOnly, .structuredConfigMetadataOnly, .structuredConfig)
        }

        return (.reject, .unsupportedContentType, ext.isEmpty ? .unknown : .binaryOrMedia)
    }

    private struct ResolvedBoundary {
        let prefixComponents: [String]
        let kind: ProjectKind
    }

    private static func resolveProjectBoundary(
        root: ApprovedRoot,
        normalizedComponents: [String],
        isDirectory: Bool,
        explicitBoundaries: [ProjectBoundary]
    ) -> ResolvedBoundary? {
        let explicit = longestExplicitBoundary(
            rootID: root.id,
            normalizedComponents: normalizedComponents,
            in: explicitBoundaries
        )
        let structural = structuralProjectBoundary(
            root: root,
            normalizedComponents: normalizedComponents,
            isDirectory: isDirectory
        )
        switch (explicit, structural) {
        case (.some(let exp), .some(let str)):
            return exp.prefixComponents.count >= str.prefixComponents.count ? exp : str
        case (.some(let exp), .none):
            return exp
        case (.none, .some(let str)):
            return str
        case (.none, .none):
            return nil
        }
    }

    private static func longestExplicitBoundary(
        rootID: RootID,
        normalizedComponents: [String],
        in boundaries: [ProjectBoundary]
    ) -> ResolvedBoundary? {
        var best: ResolvedBoundary?
        for boundary in boundaries where boundary.rootID == rootID {
            let prefix = boundary.prefixComponents.map(\.precomposedStringWithCanonicalMapping)
            // An explicit empty prefix maps the approved root itself.
            guard startsWith(normalizedComponents, prefix: prefix) else { continue }
            if best == nil || prefix.count > (best?.prefixComponents.count ?? 0) {
                best = ResolvedBoundary(prefixComponents: prefix, kind: boundary.kind)
            }
        }
        return best
    }

    private static func structuralProjectBoundary(
        root: ApprovedRoot,
        normalizedComponents: [String],
        isDirectory: Bool
    ) -> ResolvedBoundary? {
        switch root.kind {
        case .repositoryRoot, .academicRoot, .researchRoot:
            let defaultKind: ProjectKind = switch root.kind {
            case .repositoryRoot: .repository
            case .academicRoot: .coursework
            case .researchRoot: .research
            default: .project
            }
            return ResolvedBoundary(prefixComponents: [], kind: root.defaultProjectKind ?? defaultKind)
        case .obsidianMirror, .customScoped:
            return nil
        case .aiosWorkspace:
            let minFileComponentsForProject = isDirectory ? 2 : 3
            if normalizedComponents.count >= minFileComponentsForProject,
               normalizedComponents[0] == AIOSFolder.projects {
                return ResolvedBoundary(
                    prefixComponents: Array(normalizedComponents.prefix(2)),
                    kind: .project
                )
            }
            let minFileComponentsForRepo = isDirectory ? 3 : 4
            if normalizedComponents.count >= minFileComponentsForRepo,
               normalizedComponents[0] == AIOSFolder.areas,
               normalizedComponents[1] == AIOSFolder.githubRepos {
                return ResolvedBoundary(
                    prefixComponents: Array(normalizedComponents.prefix(3)),
                    kind: .repository
                )
            }
            return nil
        }
    }

    private static func resolvePriority(
        rootID: RootID,
        normalizedComponents: [String],
        focusRules: [FocusRule]
    ) -> Priority {
        for rule in focusRules where rule.rootID == rootID && rule.mode == .focus {
            let prefix = rule.prefixComponents.map(\.precomposedStringWithCanonicalMapping)
            if startsWith(normalizedComponents, prefix: prefix) {
                return .focused
            }
        }
        return .normal
    }

    private static func deriveDocumentID(
        namespace: Namespace,
        rootID: RootID,
        normalizedComponents: [String]
    ) -> DocumentID {
        let parts = ["doc", rootID.rawValue.precomposedStringWithCanonicalMapping] + normalizedComponents
        return DocumentID(rawValue: "doc_" + hmacHex(namespace: namespace, parts: parts))
    }

    private static func deriveProjectID(
        namespace: Namespace,
        rootID: RootID,
        kind: ProjectKind,
        normalizedBoundaryComponents: [String]
    ) -> ProjectID {
        let parts = [
            "proj",
            rootID.rawValue.precomposedStringWithCanonicalMapping,
            kind.rawValue
        ] + normalizedBoundaryComponents
        return ProjectID(rawValue: "prj_" + hmacHex(namespace: namespace, parts: parts))
    }

    private static func hmacHex(namespace: Namespace, parts: [String]) -> String {
        let key = SymmetricKey(data: namespace.bytes)
        var mac = HMAC<SHA256>(key: key)
        for (idx, part) in parts.enumerated() {
            if idx > 0 { mac.update(data: Data([0])) }
            mac.update(data: Data(part.utf8))
        }
        let digest = mac.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private struct URLValidationError: Error {
        let reason: Reason
    }

    // Parse lexically. Standardization could erase traversal before validation.
    private static func localPath(_ raw: String) throws(URLValidationError) -> String {
        let path: String
        if raw.hasPrefix("/") {
            path = raw
        } else {
            guard raw.lowercased().hasPrefix("file:///"), !raw.contains("?"), !raw.contains("#") else {
                throw URLValidationError(reason: .nonLocalDocumentURL)
            }
            let encoded = String(raw.dropFirst("file://".count))
            guard !encoded.lowercased().contains("%2f"), let decoded = encoded.removingPercentEncoding else {
                throw URLValidationError(reason: .invalidPath)
            }
            path = decoded
        }
        guard !path.contains("//"), !path.hasSuffix("/"), !path.contains("\\"),
              !path.contains("\0"), !hasTraversalSegment(in: path) else {
            throw URLValidationError(reason: .pathTraversal)
        }
        return path.precomposedStringWithCanonicalMapping
    }

    // Filesystem separators and leading dots are bytes, even next to a combining mark.
    private static func pathComponents(_ path: String) -> [String] {
        path.utf8.split(separator: 0x2F).map { String(bytes: $0, encoding: .utf8) ?? "" }
    }

    private static func isHidden(_ name: String) -> Bool {
        name.utf8.first == 0x2E
    }

    private static func hasTraversalSegment(in path: String) -> Bool {
        pathComponents(path).contains { $0 == "." || $0 == ".." }
    }

    private static func longestMatchingRoot(
        for candidate: [String],
        in roots: [ApprovedRoot]
    ) -> ApprovedRoot? {
        var best: ApprovedRoot?
        var bestDepth = 0
        for root in roots {
            let prefix = pathComponents(root.rawPath)
            if prefix.count > bestDepth, startsWith(candidate, prefix: prefix) {
                best = root
                bestDepth = prefix.count
            }
        }
        return best
    }

    private static func startsWith(_ components: [String], prefix: [String]) -> Bool {
        guard components.count >= prefix.count else { return false }
        for idx in prefix.indices where components[idx] != prefix[idx] {
            return false
        }
        return true
    }

    private static func isIgnoredDirectory(_ name: String) -> Bool {
        DictationVocabularyExtractor.isIgnoredVocabularyDirectoryName(name)
            || DictationVocabularyExtractor.isIgnoredVocabularyDirectoryName(name.lowercased())
            || additionalIgnoredDirectories.contains(name.lowercased())
    }

    private static func hasPackageExtension(_ name: String) -> Bool {
        let ext = fileExtension(of: name)
        return !ext.isEmpty && packageExtensions.contains(ext)
    }

    private static func isSensitiveComponent(_ name: String) -> Bool {
        if DictationVocabularyExtractor.isSensitiveTextOrPath(name) {
            return true
        }
        let lower = name.lowercased()
        if sensitiveExactNames.contains(lower) {
            return true
        }
        // A forbidden suffix also excludes directory packages and all of their descendants.
        return sensitiveExtensions.contains(fileExtension(of: lower))
    }

    private static func fileExtension(of filename: String) -> String {
        guard let dot = filename.lastIndex(of: "."), dot > filename.startIndex else { return "" }
        return String(filename[filename.index(after: dot)...]).lowercased()
    }
}
