import Foundation

@main
@MainActor
struct DictationSourcePolicyTest {
    typealias Policy = DictationSourcePolicy

    static var failures = 0
    static var checks = 0
    static let checkedPath = Policy.PathEvidence(
        hasSymlinkComponent: false, hasPackageComponent: false, isDatalessPlaceholder: false
    )

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        let fixedDate = Date(timeIntervalSince1970: 1_765_000_000)
        let namespace = Policy.Namespace(bytes: Data(repeating: 0x42, count: 32))
        let altNamespace = Policy.Namespace(bytes: Data(repeating: 0x99, count: 32))

        let aiosRootID = Policy.RootID(rawValue: "aios-main")
        let mirrorRootID = Policy.RootID(rawValue: "aios-mirror-dedicated")
        let repoRootID = Policy.RootID(rawValue: "external-repo")

        let aiosRoot = Policy.ApprovedRoot(
            id: aiosRootID,
            kind: .aiosWorkspace,
            rawPath: "/example/AIOS", resolvedPath: "/example/AIOS"
        )
        let mirrorRoot = Policy.ApprovedRoot(
            id: mirrorRootID,
            kind: .obsidianMirror,
            rawPath: "/example/MirrorVault", resolvedPath: "/example/MirrorVault"
        )
        let repoRoot = Policy.ApprovedRoot(
            id: repoRootID,
            kind: .repositoryRoot,
            rawPath: "/example/OtherRepo", resolvedPath: "/example/OtherRepo"
        )

        let deniedPath = Policy.DeniedRelativePath(
            rootID: aiosRootID,
            components: ["AIOS — 1. Projects", "CedarDesk", "Denied.md"]
        )
        let deniedByIDDescriptor = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "CedarDesk", "Suppressed.md"],
            size: 120,
            modifiedAt: fixedDate,
            accessState: .readable, pathEvidence: checkedPath
        )
        let suppressedDocID = Policy.deriveDocumentID(
            namespace: namespace,
            rootID: aiosRootID,
            relativeComponents: deniedByIDDescriptor.relativeComponents
        )

        let env = Policy.Environment(
            namespace: namespace,
            policyRevision: 1,
            roots: [aiosRoot, mirrorRoot, repoRoot],
            projectBoundaries: [
                Policy.ProjectBoundary(
                    rootID: aiosRootID,
                    prefixComponents: ["AIOS — 1. Projects", "4th Sem"],
                    kind: .coursework
                ),
                Policy.ProjectBoundary(
                    rootID: aiosRootID,
                    prefixComponents: ["AIOS — 1. Projects", "4th Sem", "Corporate Finance"],
                    kind: .coursework
                ),
                Policy.ProjectBoundary(
                    rootID: aiosRootID,
                    prefixComponents: ["AIOS — 3. Resources", "Vault", "Projects", "CedarDesk"],
                    kind: .mirrorSubtree
                )
            ],
            focusRules: [
                Policy.FocusRule(
                    rootID: aiosRootID,
                    prefixComponents: ["AIOS — 1. Projects", "CedarDesk"],
                    mode: .include
                ),
                Policy.FocusRule(
                    rootID: aiosRootID,
                    prefixComponents: ["AIOS — 1. Projects", "CedarDesk", "Specs"],
                    mode: .focus
                ),
                Policy.FocusRule(
                    rootID: aiosRootID,
                    prefixComponents: ["AIOS — 3. Resources", "Vault"],
                    mode: .focus
                )
            ],
            deniedRelativePaths: [
                deniedPath,
                Policy.DeniedRelativePath(
                    rootID: aiosRootID, components: ["AIOS — 1. Projects", "CedarDesk", "Specs", "Excluded"]
                )
            ],
            deniedDocumentIDs: [suppressedDocID]
        )

        let baseSettings = Policy.Settings(
            isEnabled: true,
            enabledCategories: Policy.SourceCategory.defaultApproved.union([.obsidianMirror]),
            markdownEnabled: true,
            includeObsidianMirror: true,
            repositorySourceEnabled: true,
            allowBoundedPDFExtraction: false,
            maxExtractBytes: 262_144
        )

        runEligibilityMatrixFixtures(
            env: env,
            baseSettings: baseSettings,
            fixedDate: fixedDate,
            aiosRootID: aiosRootID,
            mirrorRootID: mirrorRootID,
            repoRootID: repoRootID,
            deniedByIDDescriptor: deniedByIDDescriptor
        )
        runProjectIdentityAndNormalizationTests(
            env: env,
            baseSettings: baseSettings,
            namespace: namespace,
            altNamespace: altNamespace,
            fixedDate: fixedDate,
            aiosRootID: aiosRootID,
            repoRootID: repoRootID
        )
        runActiveDocumentURLTests(
            env: env,
            baseSettings: baseSettings,
            fixedDate: fixedDate,
            aiosRootID: aiosRootID
        )
        runRedactionAndParityTests(
            env: env,
            baseSettings: baseSettings,
            fixedDate: fixedDate,
            aiosRootID: aiosRootID
        )

        print(
            failures == 0
                ? "Dictation source policy tests passed (\(checks) checks)"
                : "\(failures) dictation source policy tests failed"
        )
        exit(failures == 0 ? 0 : 1)
    }

    static func runEligibilityMatrixFixtures(
        env: Policy.Environment,
        baseSettings: Policy.Settings,
        fixedDate: Date,
        aiosRootID: Policy.RootID,
        mirrorRootID: Policy.RootID,
        repoRootID: Policy.RootID,
        deniedByIDDescriptor: Policy.SourceDescriptor
    ) {
        let mirrorOff = Policy.Settings(
            isEnabled: true,
            enabledCategories: Policy.SourceCategory.defaultApproved,
            markdownEnabled: true,
            includeObsidianMirror: false,
            repositorySourceEnabled: true,
            allowBoundedPDFExtraction: false
        )
        let markdownOff = Policy.Settings(
            isEnabled: true,
            enabledCategories: Policy.SourceCategory.defaultApproved,
            markdownEnabled: false,
            includeObsidianMirror: false,
            repositorySourceEnabled: true,
            allowBoundedPDFExtraction: false
        )
        let repoCodeOff = Policy.Settings(
            isEnabled: true,
            enabledCategories: Policy.SourceCategory.defaultApproved,
            markdownEnabled: true,
            includeObsidianMirror: false,
            repositorySourceEnabled: false,
            allowBoundedPDFExtraction: false
        )
        let pdfEnabled = Policy.Settings(
            isEnabled: true,
            enabledCategories: Policy.SourceCategory.defaultApproved,
            markdownEnabled: true,
            includeObsidianMirror: false,
            repositorySourceEnabled: true,
            allowBoundedPDFExtraction: true
        )
        let academicDisabled = Policy.Settings(
            isEnabled: true,
            enabledCategories: [.projects, .repositories, .research, .areas, .resources, .archives],
            markdownEnabled: true,
            includeObsidianMirror: false,
            repositorySourceEnabled: true,
            allowBoundedPDFExtraction: false
        )
        let projectsDisabled = Policy.Settings(
            isEnabled: true,
            enabledCategories: [.academic, .repositories, .research, .areas, .resources, .archives],
            markdownEnabled: true,
            includeObsidianMirror: false,
            repositorySourceEnabled: true,
            allowBoundedPDFExtraction: false
        )
        let policyDisabled = Policy.Settings(isEnabled: false)

        func file(
            _ components: [String],
            rootID: Policy.RootID = aiosRootID,
            kind: Policy.SourceKind = .regularFile,
            size: Int64? = 512,
            modifiedAt: Date? = fixedDate,
            revision: UInt64 = 1,
            access: Policy.AccessState = .readable,
            symlink: Bool = false,
            package: Bool = false,
            dataless: Bool = false
        ) -> Policy.SourceDescriptor {
            Policy.SourceDescriptor(
                sourceKind: kind,
                rootID: rootID,
                relativeComponents: components,
                fileIdentity: Policy.FileIdentity(volumeID: "vol-1", fileNumber: 100),
                size: size,
                modifiedAt: modifiedAt,
                policyRevision: revision,
                accessState: access,
                pathEvidence: .init(
                    hasSymlinkComponent: symlink, hasPackageComponent: package, isDatalessPlaceholder: dataless
                )
            )
        }

        struct Fixture {
            let name: String
            let descriptor: Policy.SourceDescriptor
            let settings: Policy.Settings
            let expectedEligibility: Policy.Eligibility
            let expectedReason: Policy.Reason
            let expectedPriority: Policy.Priority
            let expectProjectID: Bool
        }

        let fixtures: [Fixture] = [
            Fixture(
                name: "CedarDesk Plan.md",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Plan.md"]),
                settings: baseSettings,
                expectedEligibility: .extractText,
                expectedReason: .eligibleMarkdown,
                expectedPriority: .normal,
                expectProjectID: true
            ),
            Fixture(
                name: "CedarDisk Plan.md",
                descriptor: file(["AIOS — 1. Projects", "CedarDisk", "Plan.md"]),
                settings: baseSettings,
                expectedEligibility: .extractText,
                expectedReason: .eligibleMarkdown,
                expectedPriority: .normal,
                expectProjectID: true
            ),
            Fixture(
                name: "Nested focused folder",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Specs", "API.md"]),
                settings: baseSettings,
                expectedEligibility: .extractText,
                expectedReason: .eligibleMarkdown,
                expectedPriority: .focused,
                expectProjectID: true
            ),
            Fixture(
                name: "Dated project with alphanumeric tag",
                descriptor: file(["AIOS — 1. Projects", "2026-12-05-bcg", "CaseNotes.md"]),
                settings: baseSettings,
                expectedEligibility: .extractText,
                expectedReason: .eligibleMarkdown,
                expectedPriority: .normal,
                expectProjectID: true
            ),
            Fixture(
                name: "Mirror enabled",
                descriptor: file(["AIOS — 3. Resources", "Vault", "Notes", "Topic.md"]),
                settings: baseSettings,
                expectedEligibility: .extractText,
                expectedReason: .eligibleMarkdown,
                expectedPriority: .focused,
                expectProjectID: false
            ),
            Fixture(
                name: "Mirror disabled beats focus rule",
                descriptor: file(["AIOS — 3. Resources", "Vault", "Notes", "Topic.md"]),
                settings: mirrorOff,
                expectedEligibility: .reject,
                expectedReason: .mirrorDisabled,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Dedicated mirror root disabled",
                descriptor: file(["Notes", "Daily.md"], rootID: mirrorRootID),
                settings: mirrorOff,
                expectedEligibility: .reject,
                expectedReason: .mirrorDisabled,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Hidden directory inside enabled mirror",
                descriptor: file(["AIOS — 3. Resources", "Vault", ".obsidian", "app.json"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .hiddenComponent,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Markdown disabled rejects markdown",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Plan.md"]),
                settings: markdownOff,
                expectedEligibility: .reject,
                expectedReason: .categoryDisabled,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Policy disabled rejects focused folder",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Specs", "API.md"]),
                settings: policyDisabled,
                expectedEligibility: .reject,
                expectedReason: .policyDisabled,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Coursework disabled rejects coursework inside Projects",
                descriptor: file(["AIOS — 1. Projects", "4th Sem", "Corporate Finance", "Notes.md"]),
                settings: academicDisabled,
                expectedEligibility: .reject,
                expectedReason: .categoryDisabled,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Projects disabled rejects coursework inside Projects",
                descriptor: file(["AIOS — 1. Projects", "4th Sem", "Corporate Finance", "Notes.md"]),
                settings: projectsDisabled,
                expectedEligibility: .reject,
                expectedReason: .categoryDisabled,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Repository Swift file extracts when enabled",
                descriptor: file(["AIOS — 2. Areas", "Github Repos", "szcast", "Model", "Policy.swift"]),
                settings: baseSettings,
                expectedEligibility: .extractText,
                expectedReason: .eligibleRepositorySource,
                expectedPriority: .normal,
                expectProjectID: true
            ),
            Fixture(
                name: "Repository Swift file metadataOnly when repo source disabled",
                descriptor: file(["AIOS — 2. Areas", "Github Repos", "szcast", "Model", "Policy.swift"]),
                settings: repoCodeOff,
                expectedEligibility: .metadataOnly,
                expectedReason: .metadataOnlyFormat,
                expectedPriority: .normal,
                expectProjectID: true
            ),
            Fixture(
                name: "Dedicated repo root Swift file",
                descriptor: file(["Sources", "App.swift"], rootID: repoRootID),
                settings: baseSettings,
                expectedEligibility: .extractText,
                expectedReason: .eligibleRepositorySource,
                expectedPriority: .normal,
                expectProjectID: true
            ),
            Fixture(
                name: "PDF defaults to metadataOnly",
                descriptor: file(["AIOS — 3. Resources", "Books", "Valuation.pdf"]),
                settings: baseSettings,
                expectedEligibility: .metadataOnly,
                expectedReason: .pdfRequiresIsolatedHelper,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "PDF extracts when isolated helper approved",
                descriptor: file(["AIOS — 3. Resources", "Books", "Valuation.pdf"]),
                settings: pdfEnabled,
                expectedEligibility: .extractText,
                expectedReason: .eligiblePDFWithHelper,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Office document stays metadataOnly",
                descriptor: file(["AIOS — 4. Archives", "MBA", "Slides.pptx"]),
                settings: baseSettings,
                expectedEligibility: .metadataOnly,
                expectedReason: .metadataOnlyFormat,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Structured config stays metadataOnly",
                descriptor: file(["AIOS — 2. Areas", "Github Repos", "szcast", "package.json"]),
                settings: baseSettings,
                expectedEligibility: .metadataOnly,
                expectedReason: .structuredConfigMetadataOnly,
                expectedPriority: .normal,
                expectProjectID: true
            ),
            Fixture(
                name: "Oversized markdown downgrades to metadataOnly",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Huge.md"], size: 500_000),
                settings: baseSettings,
                expectedEligibility: .metadataOnly,
                expectedReason: .exceedsExtractSizeLimit,
                expectedPriority: .normal,
                expectProjectID: true
            ),
            Fixture(
                name: "Generated Index.md rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Index.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .generatedIndexMap,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Ignored node_modules rejected",
                descriptor: file(["AIOS — 2. Areas", "Github Repos", "szcast", "node_modules", "pkg", "README.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .ignoredDirectoryTree,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Ignored build tree inside focused folder rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Specs", "build", "Notes.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .ignoredDirectoryTree,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Hidden component inside focused folder rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Specs", ".private", "Note.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .hiddenComponent,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Package bundle rejected",
                descriptor: file(["AIOS — 2. Areas", "Github Repos", "szcast", "Szcast.xcodeproj", "README.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .packageOrBundle,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Sensitive kdbx rejected",
                descriptor: file(["AIOS — 2. Areas", "Personal", "vault.kdbx"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .sensitiveContent,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Sensitive key extension rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "signing.key"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .sensitiveContent,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Sensitive accounts.json rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "accounts.json"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .sensitiveContent,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Inbox excluded by default",
                descriptor: file(["AIOS — 0. Inbox", "Draft.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .categoryDisabled,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "AIOS root file outside approved subtrees rejected",
                descriptor: file(["MEMORY.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .categoryDisabled,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Path traversal component rejected",
                descriptor: file(["AIOS — 1. Projects", "..", "AIOS-copy", "Plan.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .pathTraversal,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Symlink descriptor rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Link.md"], kind: .symlink),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .symlinkDetected,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Symlink intermediate component rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Alias", "Plan.md"], symlink: true),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .symlinkDetected,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Special file rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "pipe.fifo"], kind: .specialFile),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .unsupportedSpecialFile,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Dataless placeholder rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Cloud.md"], dataless: true),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .datalessPlaceholder,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Unreadable file rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Plan.md"], access: .unreadable),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .unreadableOrUnknown,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Unknown access state rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Plan.md"], access: .unknown),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .unreadableOrUnknown,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Missing size rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Plan.md"], size: nil),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .missingRequiredMetadata,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Zero byte file rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Empty.md"], size: 0),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .emptyFile,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Stale policy revision rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Plan.md"], revision: 99),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .stalePolicyRevision,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Unapproved root rejected",
                descriptor: file(["Plan.md"], rootID: Policy.RootID(rawValue: "unknown-root")),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .unapprovedRoot,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Denied relative path rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Denied.md"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .deniedByPolicy,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Denied document ID rejected",
                descriptor: deniedByIDDescriptor,
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .deniedByPolicy,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Binary image rejected",
                descriptor: file(["AIOS — 1. Projects", "CedarDesk", "Diagram.png"]),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .unsupportedContentType,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Pre-existing app history channel not widened",
                descriptor: file(["History"], kind: .appHistory),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .separatePreExistingChannel,
                expectedPriority: .normal,
                expectProjectID: false
            ),
            Fixture(
                name: "Pre-existing Mac filename channel not widened",
                descriptor: file(["Filename"], kind: .macFilenameMetadata),
                settings: baseSettings,
                expectedEligibility: .reject,
                expectedReason: .separatePreExistingChannel,
                expectedPriority: .normal,
                expectProjectID: false
            )
        ]

        // Simulated dispatch only: this batch has no filesystem reader.
        func simulatedReads(_ decision: Policy.Decision) -> Int {
            var reads = 0
            if decision.eligibility == .extractText { reads += 1 }
            return reads
        }
        func expectRejected(_ decision: Policy.Decision, _ reason: Policy.Reason, _ name: String) {
            expect(decision.eligibility == .reject, "\(name): expected rejection")
            expect(decision.reason == reason, "\(name): expected \(reason), got \(decision.reason)")
            expect(simulatedReads(decision) == 0, "\(name): rejected fixture dispatched a read")
            expect(decision.documentID == nil && decision.projectID == nil, "\(name): rejection leaked IDs")
        }
        for fixture in fixtures {
            let decision = Policy.evaluate(fixture.descriptor, environment: env, settings: fixture.settings)
            expect(decision.priority == fixture.expectedPriority, "\(fixture.name): priority mismatch")
            if fixture.expectedEligibility == .reject {
                expectRejected(decision, fixture.expectedReason, fixture.name)
                continue
            }
            expect(
                decision.eligibility == fixture.expectedEligibility,
                "\(fixture.name): expected eligibility \(fixture.expectedEligibility), got \(decision.eligibility)"
            )
            expect(
                decision.reason == fixture.expectedReason,
                "\(fixture.name): expected reason \(fixture.expectedReason), got \(decision.reason)"
            )
            expect((decision.projectID != nil) == fixture.expectProjectID, "\(fixture.name): projectID mismatch")
            expect(decision.documentID != nil, "\(fixture.name): missing documentID")
            let expectedReads = fixture.expectedEligibility == .extractText ? 1 : 0
            expect(simulatedReads(decision) == expectedReads, "\(fixture.name): dispatch mismatch")
        }

        let project = ["AIOS — 1. Projects", "CedarDesk", "Specs"]
        let area = "AIOS — 2. Areas"
        let resources = "AIOS — 3. Resources"
        let repository = [area, "Github Repos", "Sample", "Tool.swift"]
        func evaluate(
            _ path: [String], _ settings: Policy.Settings = Policy.Settings(), in scope: Policy.Environment = env
        ) -> Policy.Decision {
            Policy.evaluate(file(path), environment: scope, settings: settings)
        }
        for folder in ["All Documents", "Holding Tax", "CV", "cv"] {
            let personal = [area, folder, "Draft.md"]
            expectRejected(evaluate(personal), .deniedByPolicy, "Personal folder excluded")
            expectRejected(evaluate([resources, "Vault"] + personal, baseSettings), .deniedByPolicy, "Embedded mirror")
            let mirrored = Policy.evaluate(file(personal, rootID: mirrorRootID), environment: env, settings: baseSettings)
            expectRejected(mirrored, .deniedByPolicy, "Dedicated mirror")
        }
        let hidden = ".\u{0301}Note.md"
        expectRejected(evaluate(project + [hidden]), .hiddenComponent, "Combining mark on leading file dot")
        expectRejected(evaluate(project + [hidden, "Note.md"]), .hiddenComponent, "Combining mark on directory dot")
        expectRejected(evaluate(project + ["A/\u{0301}Note.md"]), .pathTraversal, "Combining mark on path separator")
        let narrowPath = "/example/AIOS/AIOS — 1. Projects/CedarDesk/Specs"
        let narrowRoot = Policy.ApprovedRoot(
            id: .init(rawValue: "narrow"), kind: .academicRoot, rawPath: narrowPath, resolvedPath: narrowPath
        )
        let overlap = Policy.Environment(namespace: env.namespace, roots: env.roots + [narrowRoot])
        let leadingMark = "\u{0301}Note.md"
        let sharedFile = file(project + [leadingMark])
        let broadDecision = Policy.evaluate(sharedFile, environment: overlap, settings: academicDisabled)
        expectRejected(broadDecision, .unapprovedRoot, "Overlapping root cannot bypass a narrower scope")
        let active = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(documentURLString: narrowPath + "/" + leadingMark, descriptor: sharedFile),
            environment: overlap, settings: academicDisabled
        )
        expect(active == .unmatched(.invalidPath), "Active URL chooses narrower root despite combining mark")
        expect(evaluate(project + [leadingMark]).eligibility == .extractText, "Distinct combining-mark name stays valid")
        let narrowFile = file([leadingMark], rootID: narrowRoot.id)
        let narrowContext = Policy.ActiveDocumentContext(
            documentURLString: narrowPath + "/" + leadingMark, descriptor: narrowFile
        )
        let narrowDecision = Policy.evaluate(narrowFile, environment: overlap, settings: baseSettings)
        expect(narrowDecision.eligibility == .extractText && narrowDecision.projectKind == .coursework,
               "Narrowest approved root owns identity")
        if case .matched(let match) = Policy.resolveActiveDocument(narrowContext, environment: overlap, settings: baseSettings) {
            expect(match.rootID == narrowRoot.id && match.documentID == narrowDecision.documentID,
                   "Combining mark preserves narrower root for active document")
        } else {
            expect(false, "Eligible narrow document must match")
        }
        let unavailable = Policy.ApprovedRoot(
            id: narrowRoot.id, kind: .academicRoot, rawPath: narrowPath, resolvedPath: narrowPath, isAvailable: false
        )
        let offline = Policy.Environment(namespace: env.namespace, roots: env.roots + [unavailable])
        let offlineActive = Policy.resolveActiveDocument(narrowContext, environment: offline, settings: baseSettings)
        expect(offlineActive == .rejected(.rootUnavailable), "Unavailable narrow root cannot match")
        let mismatchedActive = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(documentURLString: narrowPath + "/" + leadingMark, descriptor: sharedFile),
            environment: offline, settings: baseSettings
        )
        expect(mismatchedActive == .rejected(.rootUnavailable), "Validate narrow root before descriptor comparison")
        expectRejected(Policy.evaluate(narrowFile, environment: overlap, settings: projectsDisabled),
                       .categoryDisabled, "Narrow approval must retain parent category gate")
        let parentDenied = Policy.Environment(
            namespace: env.namespace, roots: overlap.roots,
            deniedRelativePaths: [.init(rootID: aiosRootID, components: project)]
        )
        expectRejected(Policy.evaluate(narrowFile, environment: parentDenied, settings: baseSettings),
                       .deniedByPolicy, "Narrow approval cannot override parent path denial")
        let defaultCourse = Policy.ApprovedRoot(
            id: narrowRoot.id, kind: .researchRoot, rawPath: narrowPath, resolvedPath: narrowPath,
            defaultProjectKind: .coursework
        )
        let courseScope = Policy.Environment(namespace: env.namespace, roots: [defaultCourse])
        expectRejected(Policy.evaluate(narrowFile, environment: courseScope, settings: academicDisabled),
                       .categoryDisabled, "Default coursework boundary requires academic consent")
        let custom = Policy.ApprovedRoot(
            id: narrowRoot.id, kind: .customScoped, rawPath: "/example/Study", resolvedPath: "/example/Study"
        )
        let mapped = Policy.Environment(
            namespace: env.namespace, roots: [custom],
            projectBoundaries: [.init(rootID: custom.id, prefixComponents: [], kind: .research)]
        )
        let mappedSettings = Policy.Settings(enabledCategories: [.customScoped, .research])
        let mappedDecision = Policy.evaluate(narrowFile, environment: mapped, settings: mappedSettings)
        let expectedResearchID = Policy.deriveProjectID(
            namespace: env.namespace, rootID: custom.id, kind: .research, boundaryComponents: []
        )
        expect(mappedDecision.eligibility == .extractText && mappedDecision.projectID == expectedResearchID,
               "Explicit empty boundary maps root to research project")
        let hiddenRootPath = "/example/\(hidden)/AIOS"
        let hiddenRoot = Policy.ApprovedRoot(
            id: aiosRootID, kind: .aiosWorkspace, rawPath: hiddenRootPath, resolvedPath: hiddenRootPath
        )
        let hiddenEnv = Policy.Environment(namespace: env.namespace, roots: [hiddenRoot])
        expectRejected(evaluate(repository, in: hiddenEnv), .unapprovedRoot, "Combining mark on approved root dot")
        expectRejected(evaluate(project + ["Slides.KEY", "Notes.txt"]), .sensitiveContent, "Package descendant")
        let package = file(project + ["Slides", "Notes.txt"], package: true)
        expectRejected(Policy.evaluate(package, environment: env, settings: baseSettings), .packageOrBundle, "Package flag")
        let unchecked = Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: aiosRootID, relativeComponents: project + ["Draft.md"],
            size: 100, modifiedAt: fixedDate, accessState: .readable
        )
        expectRejected(Policy.evaluate(unchecked, environment: env, settings: baseSettings),
                       .missingRequiredMetadata, "Readable file without path evidence")
        expect(evaluate([resources, "YouTube Transcripts", "Lesson.md"]).eligibility == .extractText, "Transcript allowed")
        expect(evaluate(repository).eligibility == .metadataOnly, "Repository text requires opt-in")
        expectRejected(evaluate(project + ["Excluded", "Draft.md"]), .deniedByPolicy, "Parent denial beats focus")
        expect(evaluate(project + ["Excluded2", "Draft.md"]).eligibility == .extractText, "Sibling prefix not denied")
        for folder in ["Vendor", "BUILD", "Cache", "deriveddata"] {
            expectRejected(evaluate(project + [folder, "Draft.md"]), .ignoredDirectoryTree, "Ignore generated trees")
        }
        let parentID = Policy.deriveDocumentID(namespace: env.namespace, rootID: aiosRootID, relativeComponents: project)
        let suppressed = Policy.Environment(namespace: env.namespace, roots: env.roots, deniedDocumentIDs: [parentID])
        expectRejected(evaluate(project + ["Draft.md"], in: suppressed), .deniedByPolicy, "Folder ID suppresses descendants")
        let nested = Policy.Environment(namespace: env.namespace, roots: env.roots, projectBoundaries: [
            Policy.ProjectBoundary(rootID: aiosRootID, prefixComponents: Array(project.prefix(2)), kind: .coursework),
            Policy.ProjectBoundary(rootID: aiosRootID, prefixComponents: project, kind: .project)
        ])
        expectRejected(evaluate(project + ["Plan.md"], academicDisabled, in: nested), .categoryDisabled,
                       "Child mapping cannot restore disabled parent")
        let mirrorOnly = Policy.Settings(enabledCategories: [.obsidianMirror], includeObsidianMirror: true)
        expectRejected(evaluate([resources, "Vault", "Draft.md"], mirrorOnly), .categoryDisabled,
                       "Disabled parent blocks mirror")
        let mirrorCases: [([String], Policy.SourceCategory)] = [
            (["AIOS — 1. Projects", "CedarDesk", "Plan.md"], .projects),
            (["Nested", "aios — 1. projects", "Plan.md"], .projects),
            ([area, "Course", "Notes.md"], .areas),
            ([area, "Github Repos", "Sample", "README.md"], .repositories),
            ([resources, "Reading", "Lesson.md"], .resources),
            (["AIOS — 4. Archives", "Earlier.md"], .archives)
        ]
        for (relative, category) in mirrorCases {
            let disabled = Policy.Settings(
                enabledCategories: baseSettings.enabledCategories.subtracting([category]), includeObsidianMirror: true
            )
            for (id, prefix) in [(mirrorRootID, [String]()), (aiosRootID, [resources, "Vault"])] {
                let mirrored = file(prefix + relative, rootID: id)
                let rejected = Policy.evaluate(mirrored, environment: env, settings: disabled)
                expectRejected(rejected, .categoryDisabled, "Mirror cannot restore excluded category")
                let allowed = Policy.evaluate(mirrored, environment: env, settings: baseSettings)
                expect(allowed.eligibility == .extractText && allowed.category == .obsidianMirror,
                       "Allowed mirrored Markdown retains mirror identity")
            }
        }
        let mirrorInbox = file(["AIOS — 0. Inbox", "Draft.md"], rootID: mirrorRootID)
        expectRejected(Policy.evaluate(mirrorInbox, environment: env, settings: baseSettings),
                       .categoryDisabled, "Mirror cannot authorize inbox")
        let neutral = file(["Notes", "Lesson.md"], rootID: mirrorRootID)
        expect(Policy.evaluate(neutral, environment: env, settings: mirrorOnly).eligibility == .extractText,
               "Mirror-only consent still allows ordinary mirror notes")
        let repoOnly = Policy.Settings(enabledCategories: [.repositories], repositorySourceEnabled: true)
        expectRejected(evaluate(repository, repoOnly), .categoryDisabled, "Disabled parent blocks repositories")
        let unverified = Policy.SourceDescriptor(
            sourceKind: .regularFile, rootID: aiosRootID, relativeComponents: project + ["Draft.md"],
            size: 100, modifiedAt: fixedDate
        )
        expectRejected(Policy.evaluate(unverified, environment: env, settings: baseSettings), .unreadableOrUnknown,
                       "Absent access evidence must not grant read permission")
        for path in ["relative", "/", "/example/../AIOS", "/example/.hidden/AIOS"] {
            let root = Policy.ApprovedRoot(id: aiosRootID, kind: .aiosWorkspace, rawPath: path, resolvedPath: path)
            let invalid = Policy.Environment(namespace: env.namespace, roots: [root])
            let reason: Policy.Reason = path.contains(".hidden") ? .unapprovedRoot : .rootNotCanonical
            expectRejected(evaluate(repository, in: invalid), reason, "Invalid root not eligible")
        }
        let duplicate = Policy.Environment(namespace: env.namespace, roots: env.roots + env.roots)
        expectRejected(evaluate(repository, in: duplicate), .unapprovedRoot, "Duplicate root IDs must not resolve")

        let symlinkRootEnv = Policy.Environment(
            namespace: env.namespace,
            roots: [
                Policy.ApprovedRoot(
                    id: Policy.RootID(rawValue: "symlink-root"),
                    kind: .aiosWorkspace,
                    rawPath: "/example/LinkAIOS",
                    resolvedPath: "/example/RealAIOS"
                )
            ]
        )
        let rootDecision = Policy.evaluate(
            file(["AIOS — 1. Projects", "CedarDesk", "Plan.md"], rootID: Policy.RootID(rawValue: "symlink-root")),
            environment: symlinkRootEnv,
            settings: baseSettings
        )
        expectRejected(rootDecision, .rootNotCanonical, "Non-canonical symlinked root must reject")
    }

    static func runProjectIdentityAndNormalizationTests(
        env: Policy.Environment,
        baseSettings: Policy.Settings,
        namespace: Policy.Namespace,
        altNamespace: Policy.Namespace,
        fixedDate: Date,
        aiosRootID: Policy.RootID,
        repoRootID: Policy.RootID
    ) {
        let deskPlan = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "CedarDesk", "Plan.md"],
            size: 200,
            modifiedAt: fixedDate, accessState: .readable, pathEvidence: checkedPath
        )
        let diskPlan = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "CedarDisk", "Plan.md"],
            size: 200,
            modifiedAt: fixedDate, accessState: .readable, pathEvidence: checkedPath
        )
        let deskDecision = Policy.evaluate(deskPlan, environment: env, settings: baseSettings)
        let deskRepeat = Policy.evaluate(deskPlan, environment: env, settings: baseSettings)
        let diskDecision = Policy.evaluate(diskPlan, environment: env, settings: baseSettings)

        expect(deskDecision == deskRepeat, "Same input and scope produce identical decision and IDs")
        expect(deskDecision.projectID != diskDecision.projectID, "Two projects get distinct ProjectIDs")
        expect(deskDecision.documentID != diskDecision.documentID, "Same filename in two projects gets distinct DocumentIDs")

        let deskSpecsPlan = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "CedarDesk", "Specs", "API.md"],
            size: 200,
            modifiedAt: fixedDate, accessState: .readable, pathEvidence: checkedPath
        )
        let deskSpecsDecision = Policy.evaluate(deskSpecsPlan, environment: env, settings: baseSettings)
        expect(
            deskSpecsDecision.projectID == deskDecision.projectID && deskSpecsDecision.priority == .focused,
            "Focused subfolder preserves parent ProjectID while changing priority"
        )

        let fourthSemFile = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "4th Sem", "Overview.md"],
            size: 200,
            modifiedAt: fixedDate, accessState: .readable, pathEvidence: checkedPath
        )
        let corpFinFile = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "4th Sem", "Corporate Finance", "Cases.md"],
            size: 200,
            modifiedAt: fixedDate, accessState: .readable, pathEvidence: checkedPath
        )
        let fourthSemDecision = Policy.evaluate(fourthSemFile, environment: env, settings: baseSettings)
        let corpFinDecision = Policy.evaluate(corpFinFile, environment: env, settings: baseSettings)
        expect(
            fourthSemDecision.projectKind == .coursework && corpFinDecision.projectKind == .coursework,
            "Registered coursework boundaries classify as coursework"
        )
        expect(
            fourthSemDecision.projectID != corpFinDecision.projectID,
            "Longest matching approved project boundary wins"
        )

        let looseProjectsFile = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "Scratch.md"],
            size: 100,
            modifiedAt: fixedDate, accessState: .readable, pathEvidence: checkedPath
        )
        let looseDecision = Policy.evaluate(looseProjectsFile, environment: env, settings: baseSettings)
        expect(
            looseDecision.eligibility == .extractText && looseDecision.projectID == nil,
            "Top-level file without project boundary stays unscoped"
        )

        let rootADoc = Policy.deriveDocumentID(
            namespace: namespace,
            rootID: aiosRootID,
            relativeComponents: ["Plan.md"]
        )
        let rootBDoc = Policy.deriveDocumentID(
            namespace: namespace,
            rootID: repoRootID,
            relativeComponents: ["Plan.md"]
        )
        expect(rootADoc != rootBDoc, "Different roots produce different document IDs")

        let altNsDoc = Policy.deriveDocumentID(
            namespace: altNamespace,
            rootID: aiosRootID,
            relativeComponents: ["Plan.md"]
        )
        expect(rootADoc != altNsDoc, "Different install namespaces produce different document IDs")

        let nfcDoc = Policy.deriveDocumentID(
            namespace: namespace,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "CedarDesk", "Résumé.md"]
        )
        let nfdDoc = Policy.deriveDocumentID(
            namespace: namespace,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "CedarDesk", "Re\u{0301}sume\u{0301}.md"]
        )
        expect(nfcDoc == nfdDoc, "NFC and NFD Unicode spellings produce identical DocumentID")

        let upperDoc = Policy.deriveDocumentID(
            namespace: namespace,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "CedarDesk", "Plan.md"]
        )
        let lowerDoc = Policy.deriveDocumentID(
            namespace: namespace,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "CedarDesk", "plan.md"]
        )
        expect(upperDoc != lowerDoc, "Case-distinct filenames remain distinct DocumentIDs")

        let upperProj = Policy.deriveProjectID(
            namespace: namespace,
            rootID: aiosRootID,
            kind: .project,
            boundaryComponents: ["AIOS — 1. Projects", "CedarDesk"]
        )
        let lowerProj = Policy.deriveProjectID(
            namespace: namespace,
            rootID: aiosRootID,
            kind: .project,
            boundaryComponents: ["AIOS — 1. Projects", "cedardesk"]
        )
        expect(upperProj != lowerProj, "Case-distinct project boundaries remain distinct ProjectIDs")
    }

    static func runActiveDocumentURLTests(
        env: Policy.Environment,
        baseSettings: Policy.Settings,
        fixedDate: Date,
        aiosRootID: Policy.RootID
    ) {
        let validURL = "file:///example/AIOS/AIOS%20%E2%80%94%201.%20Projects/CedarDesk/Plan.md"
        func evidence(
            _ name: String = "Plan.md", access: Policy.AccessState = .readable, revision: UInt64 = 1,
            size: Int64 = 512, linked: Bool = false
        ) -> Policy.SourceDescriptor {
            Policy.SourceDescriptor(
                sourceKind: .regularFile, rootID: aiosRootID,
                relativeComponents: ["AIOS — 1. Projects", "CedarDesk", name], size: size,
                modifiedAt: fixedDate, policyRevision: revision, accessState: access,
                pathEvidence: .init(hasSymlinkComponent: linked, hasPackageComponent: false, isDatalessPlaceholder: false)
            )
        }
        func resolve(_ url: String, _ descriptor: Policy.SourceDescriptor?) -> Policy.ActiveDocumentResolution {
            Policy.resolveActiveDocument(
                Policy.ActiveDocumentContext(documentURLString: url, descriptor: descriptor),
                environment: env, settings: baseSettings
            )
        }
        expect(resolve(validURL, nil) == .unmatched(.missingRequiredMetadata), "URL alone cannot supply evidence")
        expect(resolve(validURL, evidence("plan.md")) == .unmatched(.invalidPath), "Exact path case required")
        expect(resolve(validURL, evidence(revision: 2)) == .rejected(.stalePolicyRevision), "Stale evidence rejected")
        expect(resolve(validURL, evidence(access: .unknown)) == .rejected(.unreadableOrUnknown), "Unknown access rejected")
        expect(resolve(validURL, evidence(linked: true)) == .rejected(.symlinkDetected), "Linked evidence rejected")
        expect(resolve(validURL + "?x", evidence()) == .rejected(.nonLocalDocumentURL), "URL queries rejected")
        expect(resolve(validURL + "#x", evidence()) == .rejected(.nonLocalDocumentURL), "URL fragments rejected")
        expect(resolve("file:///example/AIOS/%2e%2e/Plan.md", evidence()) == .rejected(.pathTraversal),
               "Encoded traversal rejected before normalization")
        expect(resolve("file:///example/AIOS/A%2FB.md", evidence()) == .rejected(.invalidPath), "Encoded slash rejected")
        if case .matched(let oversized) = resolve(validURL, evidence(size: 500_000)) {
            expect(oversized.pathEligibility == .metadataOnly, "Active matches preserve real size limits")
        } else {
            expect(false, "Expected metadata-only active match")
        }
        let validRes = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(
                bundleID: "com.microsoft.VSCode",
                appName: "Visual Studio Code",
                windowTitle: "CedarDesk — Plan.md",
                documentURLString: validURL, descriptor: evidence()
            ),
            environment: env,
            settings: baseSettings
        )
        let expectedDecision = Policy.evaluate(evidence(), environment: env, settings: baseSettings)
        if case .matched(let matched) = validRes {
            expect(
                matched.documentID == expectedDecision.documentID && matched.projectID == expectedDecision.projectID,
                "Active document URL resolves to exact DocumentID and ProjectID"
            )
        } else {
            expect(false, "Expected valid active document URL to match")
        }

        let titleOnly = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(
                bundleID: "md.obsidian",
                appName: "Obsidian",
                windowTitle: "CedarDesk — Plan.md",
                documentURLString: nil
            ),
            environment: env,
            settings: baseSettings
        )
        expect(titleOnly == .unmatched(.missingDocumentURL), "Display title alone cannot activate a project")

        for remote in [
            "https://example.com/AIOS/CedarDesk/Plan.md",
            "obsidian://open?vault=Vault&file=Plan.md",
            "file://nas.local/example/AIOS/AIOS%20%E2%80%94%201.%20Projects/CedarDesk/Plan.md"
        ] {
            let res = Policy.resolveActiveDocument(
                Policy.ActiveDocumentContext(windowTitle: "Plan.md", documentURLString: remote),
                environment: env,
                settings: baseSettings
            )
            expect(res == .rejected(.nonLocalDocumentURL), "Remote URL must reject: \(remote)")
        }

        let sibling = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(
                documentURLString: "file:///example/AIOS-copy/AIOS%20%E2%80%94%201.%20Projects/CedarDesk/Plan.md"
            ),
            environment: env,
            settings: baseSettings
        )
        expect(sibling == .unmatched(.outsideApprovedRoot), "Similar-prefix sibling must not match AIOS root")

        let traversal = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(
                documentURLString: "file:///example/AIOS/../AIOS-copy/Plan.md"
            ),
            environment: env,
            settings: baseSettings
        )
        expect(traversal == .rejected(.pathTraversal), "Dot-dot traversal in document URL must reject")

        let symlinkReplaced = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(
                documentURLString: validURL,
                resolvedDocumentURLString: "/private/tmp/outside/Plan.md"
            ),
            environment: env,
            settings: baseSettings
        )
        expect(symlinkReplaced == .rejected(.symlinkDetected), "Symlink replacement must reject")

        let sensitiveApp = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(
                bundleID: "com.sauravsz.szcast.keesz",
                appName: "KeeSZ",
                windowTitle: "Vault",
                documentURLString: validURL
            ),
            environment: env,
            settings: baseSettings
        )
        expect(sensitiveApp == .rejected(.sensitiveContent), "Sensitive app context must reject")

        let unscoped = Policy.resolveActiveDocument(
            Policy.ActiveDocumentContext(
                documentURLString: "file:///example/AIOS/AIOS%20%E2%80%94%204.%20Archives/OldNote.md",
                descriptor: Policy.SourceDescriptor(
                    sourceKind: .regularFile, rootID: aiosRootID, relativeComponents: ["AIOS — 4. Archives", "OldNote.md"],
                    size: 200, modifiedAt: fixedDate, accessState: .readable, pathEvidence: checkedPath
                )
            ),
            environment: env,
            settings: baseSettings
        )
        if case .matched(let matched) = unscoped {
            expect(matched.projectID == nil, "Unmapped archive stays unscoped instead of borrowing project")
        } else {
            expect(false, "Expected eligible archive document to match as unscoped")
        }
    }

    static func runRedactionAndParityTests(
        env: Policy.Environment,
        baseSettings: Policy.Settings,
        fixedDate: Date,
        aiosRootID: Policy.RootID
    ) {
        let descriptor = Policy.SourceDescriptor(
            sourceKind: .regularFile,
            rootID: aiosRootID,
            relativeComponents: ["AIOS — 1. Projects", "SecretProjectName", "PrivateDraft.md"],
            size: 100,
            modifiedAt: fixedDate, accessState: .readable, pathEvidence: checkedPath
        )
        let descText = String(describing: descriptor)
        let debugText = String(reflecting: descriptor)
        expect(
            !descText.contains("SecretProjectName") && !descText.contains("PrivateDraft"),
            "Descriptor description must not print relative components"
        )
        expect(
            !debugText.contains("SecretProjectName") && !debugText.contains("PrivateDraft"),
            "Descriptor debugDescription must not print relative components"
        )

        let decision = Policy.evaluate(descriptor, environment: env, settings: baseSettings)
        let docIDText = decision.documentID?.rawValue ?? ""
        let projIDText = decision.projectID?.rawValue ?? ""
        expect(
            !docIDText.isEmpty && !projIDText.isEmpty
                && !docIDText.contains("PrivateDraft") && !projIDText.contains("SecretProjectName"),
            "Derived IDs remain opaque pseudonyms"
        )
    }
}
