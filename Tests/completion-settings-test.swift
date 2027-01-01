import Foundation

@main
@MainActor
struct CompletionSettingsTest {
    static var passes = 0
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func expectError(
        _ expected: CompletionConfigEditorError,
        _ message: String,
        _ block: () throws -> Void
    ) {
        do {
            try block()
            failures += 1
            print("FAIL: expected error \(expected) — \(message)")
        } catch let error as CompletionConfigEditorError {
            expect(error == expected, "\(message) (got \(error))")
        } catch {
            failures += 1
            print("FAIL: expected \(expected), got \(error) — \(message)")
        }
    }

    static func main() {
        testConfigPathsAndDisplay()
        testTriggerSanitizationAndHexValidation()
        testReadOnlyTOMLRefusesWrites()
        testPreservesUnknownKeysAndUpdatesSettings()
        testAppearanceClampingAndNestedObjectHandling()
        testCategoryOrderingAndCustomProviderPreservation()
        testAtomicWritePermissions()
        testDiagnosticsSummary()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    private static func testConfigPathsAndDisplay() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        expect(
            CompletionConfigPaths.defaultGlobalJSONURL(homeDirectory: home).path
                == "/Users/example/.config/szcast/completion.json",
            "global JSON path matches ~/.config/szcast/completion.json")
        expect(
            CompletionConfigPaths.defaultGlobalTOMLURL(homeDirectory: home).path
                == "/Users/example/.config/szcast/completion.toml",
            "global TOML path matches ~/.config/szcast/completion.toml")
        expect(
            CompletionConfigPaths.displayPath(
                URL(fileURLWithPath: "/Users/example/.config/szcast/completion.json"),
                homeDirectory: home)
                == "~/.config/szcast/completion.json",
            "displayPath abbreviates home directory")
        expect(
            CompletionConfigPaths.displayPath(
                URL(fileURLWithPath: "/tmp/other/completion.json"),
                homeDirectory: home)
                == "/tmp/other/completion.json",
            "displayPath leaves non-home paths intact")
    }

    private static func testTriggerSanitizationAndHexValidation() {
        expect(CompletionConfigEditor.sanitizedTrigger("  ;;  ") == ";;", "trims surrounding whitespace")
        expect(CompletionConfigEditor.sanitizedTrigger("") == nil, "rejects empty trigger")
        expect(CompletionConfigEditor.sanitizedTrigger("a b") == nil, "rejects trigger with space")
        expect(CompletionConfigEditor.sanitizedTrigger("123456789") == nil, "rejects trigger longer than 8 chars")
        expect(CompletionConfigEditor.sanitizedTrigger("::") == "::", "accepts valid punctuation trigger")

        expect(CompletionConfigEditor.normalizedHexColor("#ff5a5f") == "#FF5A5F", "normalizes lowercase hex")
        expect(CompletionConfigEditor.normalizedHexColor("0a1b2c") == "#0A1B2C", "adds missing hash prefix")
        expect(CompletionConfigEditor.normalizedHexColor("#123") == nil, "rejects shorthand hex")
        expect(CompletionConfigEditor.normalizedHexColor("#GGGGGG") == nil, "rejects non-hex digits")
    }

    private static func testReadOnlyTOMLRefusesWrites() {
        expectError(.readOnlyTOMLActive, "setTrigger blocked when TOML active") {
            _ = try CompletionConfigEditor.setTrigger("::", in: nil, isGlobalReadOnlyInGUI: true)
        }
        expectError(.readOnlyTOMLActive, "setPopupPosition blocked when TOML active") {
            _ = try CompletionConfigEditor.setPopupPosition(.center, in: nil, isGlobalReadOnlyInGUI: true)
        }
        expectError(.readOnlyTOMLActive, "setCaseSensitive blocked when TOML active") {
            _ = try CompletionConfigEditor.setCaseSensitive(true, in: nil, isGlobalReadOnlyInGUI: true)
        }
        expectError(.readOnlyTOMLActive, "setMaxBranchAgeDays blocked when TOML active") {
            _ = try CompletionConfigEditor.setMaxBranchAgeDays(30, in: nil, isGlobalReadOnlyInGUI: true)
        }
        expectError(.readOnlyTOMLActive, "setSkillInsertionMode blocked when TOML active") {
            _ = try CompletionConfigEditor.setSkillInsertionMode(.name, in: nil, isGlobalReadOnlyInGUI: true)
        }
        expectError(.readOnlyTOMLActive, "setAppearance blocked when TOML active") {
            _ = try CompletionConfigEditor.setAppearance(.init(), in: nil, isGlobalReadOnlyInGUI: true)
        }
        expectError(.readOnlyTOMLActive, "setProviders blocked when TOML active") {
            _ = try CompletionConfigEditor.setProviders(
                CompletionConfigEditor.categoryStates(from: .default),
                existingProviders: nil,
                in: nil,
                isGlobalReadOnlyInGUI: true)
        }
    }

    private static func testPreservesUnknownKeysAndUpdatesSettings() {
        let initial = """
        {
          "snippets": [{ "key": "sig", "expand": "Best" }],
          "custom_providers": [{ "id": "jira", "command": "echo hi" }],
          "rex_hosts": [{ "server": "mac-mini", "ssh": "dev@mac-mini.local" }],
          "max_branch_age_days": 30
        }
        """
        do {
            var data = try CompletionConfigEditor.setTrigger(
                "::",
                in: Data(initial.utf8),
                isGlobalReadOnlyInGUI: false)
            data = try CompletionConfigEditor.setPopupPosition(
                .bottomRight,
                in: data,
                isGlobalReadOnlyInGUI: false)
            data = try CompletionConfigEditor.setCaseSensitive(
                true,
                in: data,
                isGlobalReadOnlyInGUI: false)
            data = try CompletionConfigEditor.setMaxBranchAgeDays(
                -15,
                in: data,
                isGlobalReadOnlyInGUI: false)
            data = try CompletionConfigEditor.setSkillInsertionMode(
                .name,
                in: data,
                isGlobalReadOnlyInGUI: false)

            let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            expect(parsed?["trigger"] as? String == "::", "updated trigger written")
            expect(parsed?["popup_position"] as? String == "bottom-right", "updated popup_position written")
            expect(parsed?["case_sensitive"] as? Bool == true, "updated case_sensitive written")
            expect(parsed?["max_branch_age_days"] as? Int == 0, "negative max_branch_age_days clamped to 0")
            expect(parsed?["skill_insertion_mode"] as? String == "name", "updated skill_insertion_mode written")
            expect((parsed?["snippets"] as? [[String: Any]])?.count == 1, "snippets preserved")
            expect((parsed?["custom_providers"] as? [[String: Any]])?.count == 1, "custom_providers preserved")
            expect((parsed?["rex_hosts"] as? [[String: Any]])?.count == 1, "rex_hosts preserved")
            expect(String(data: data, encoding: .utf8)?.hasSuffix("\n") == true, "trailing newline written")

            let resolved = CompletionConfig.resolve(
                inputs: [CompletionConfigInput(layer: .global, format: .json, data: data)])
            expect(resolved.trigger == "::", "resolved config reads written trigger")
            expect(resolved.popupPosition == .bottomRight, "resolved config reads written popup_position")
            expect(resolved.caseSensitive == true, "resolved config reads written case_sensitive")
            expect(resolved.maxBranchAgeDays == 0, "resolved config reads clamped max_branch_age_days")
        } catch {
            failures += 1
            print("FAIL: unexpected error \(error)")
        }

        expectError(.invalidTrigger, "empty trigger throws invalidTrigger") {
            _ = try CompletionConfigEditor.setTrigger("   ", in: nil, isGlobalReadOnlyInGUI: false)
        }
        expectError(.invalidExistingJSON("Top-level JSON value must be an object."), "array JSON rejected") {
            _ = try CompletionConfigEditor.setTrigger("::", in: Data("[]".utf8), isGlobalReadOnlyInGUI: false)
        }
    }

    private static func testAppearanceClampingAndNestedObjectHandling() {
        let initial = """
        {
          "material": "solid",
          "appearance": {
            "badge_palette": "pastel",
            "font_size": 12
          }
        }
        """
        let desired = CompletionAppearance(
            material: .solid,
            solidTone: .light,
            fontSize: 99,
            fontColorHex: "112233",
            rowPadding: -5,
            rowHeight: 50,
            badgePalette: .saturated,
            popupWidth: 900,
            detailWidth: 100)

        do {
            let data = try CompletionConfigEditor.setAppearance(
                desired,
                in: Data(initial.utf8),
                isGlobalReadOnlyInGUI: false)
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            expect(obj?["material"] == nil, "stale flat material removed when updating nested appearance")
            let resolved = CompletionConfig.resolve(
                inputs: [CompletionConfigInput(layer: .global, format: .json, data: data)])
            expect(resolved.appearance.material == .solid, "material round-trips")
            expect(resolved.appearance.solidTone == .light, "solidTone round-trips")
            expect(resolved.appearance.fontSize == 20, "fontSize clamped to 20")
            expect(resolved.appearance.fontColorHex == "#112233", "solid font color normalized")
            expect(resolved.appearance.rowPadding == 0, "rowPadding clamped to 0")
            expect(resolved.appearance.rowHeight == 40, "rowHeight clamped to 40")
            expect(resolved.appearance.badgePalette == .saturated, "badgePalette round-trips")
            expect(resolved.appearance.popupWidth == 600, "popupWidth clamped to 600")
            expect(resolved.appearance.detailWidth == 180, "detailWidth clamped to 180")
            expect(resolved.warnings.isEmpty, "clamped saved config produces zero warnings")
        } catch {
            failures += 1
            print("FAIL: unexpected error \(error)")
        }

        // Glass mode clears font color cleanly.
        do {
            let glass = CompletionAppearance(material: .glass, fontColorHex: "#ABCDEF")
            let data = try CompletionConfigEditor.setAppearance(
                glass,
                in: nil,
                isGlobalReadOnlyInGUI: false)
            let resolved = CompletionConfig.resolve(
                inputs: [CompletionConfigInput(layer: .global, format: .json, data: data)])
            expect(resolved.appearance.material == .glass, "glass mode round-trips")
            expect(resolved.appearance.fontColorHex == nil, "glass mode omits fontColorHex")
        } catch {
            failures += 1
            print("FAIL: unexpected error \(error)")
        }
    }

    private static func testCategoryOrderingAndCustomProviderPreservation() {
        var config = CompletionResolvedConfig.default
        config.providers = ["skills", "git", "custom:jira", "manual"]

        let states = CompletionConfigEditor.categoryStates(from: config)
        expect(states.prefix(3).map(\.category) == [.skills, .git, .manual], "preserves configured category order")
        expect(states.prefix(3).allSatisfy(\.isEnabled), "configured categories marked enabled")
        expect(states.dropFirst(3).allSatisfy { !$0.isEnabled }, "omitted categories marked disabled")

        let extras = CompletionConfigEditor.extraProviderEntries(from: config.providers)
        expect(extras == ["custom:jira"], "preserves custom provider entries")

        let moved = CompletionConfigEditor.moveCategory(at: 1, by: -1, in: states)
        expect(moved[0].category == .git && moved[1].category == .skills, "moveCategory swaps adjacent rows")
        expect(
            CompletionConfigEditor.moveCategory(at: 0, by: -1, in: states) == states,
            "moveCategory clamps at top boundary")

        let reordered = CompletionConfigEditor.reorderCategory(from: 0, to: 2, in: states)
        expect(
            reordered.prefix(3).map(\.category) == [.git, .manual, .skills],
            "reorderCategory moves item forward cleanly")
        let reorderedBack = CompletionConfigEditor.reorderCategory(from: 2, to: 0, in: reordered)
        expect(
            reorderedBack.prefix(3).map(\.category) == [.skills, .git, .manual],
            "reorderCategory moves item backward cleanly")
        expect(
            CompletionConfigEditor.reorderCategory(from: 0, to: 99, in: states) == states,
            "reorderCategory rejects out-of-bounds destination")

        do {
            let data = try CompletionConfigEditor.setProviders(
                moved,
                existingProviders: config.providers,
                in: nil,
                isGlobalReadOnlyInGUI: false)
            let resolved = CompletionConfig.resolve(
                inputs: [CompletionConfigInput(layer: .global, format: .json, data: data)])
            let allowed = resolved.allowedSourceIDs() ?? []
            expect(allowed.contains(.git), "git retained")
            expect(allowed.contains(.skills), "skills retained")
            expect(allowed.contains(.manual), "manual retained")
            expect(allowed.contains(.custom("jira")), "custom:jira preserved")
            expect(!allowed.contains(.docs), "disabled docs omitted")

            let visible = CompletionConfigEditor.orderedVisibleCategories(
                from: resolved,
                allowedSources: allowed)
            expect(visible == [.git, .skills, .manual], "orderedVisibleCategories reflects saved order")

            // Narrow allow-lists like ["branch", "npm"] must stay narrow after toggling another category.
            let narrowConfig = CompletionResolvedConfig(providers: ["branch", "npm"])
            var narrowStates = CompletionConfigEditor.categoryStates(from: narrowConfig)
            if let docsIdx = narrowStates.firstIndex(where: { $0.category == .docs }) {
                narrowStates[docsIdx].isEnabled = true
            }
            let narrowData = try CompletionConfigEditor.setProviders(
                narrowStates,
                existingProviders: narrowConfig.providers,
                in: nil,
                isGlobalReadOnlyInGUI: false)
            let narrowResolved = CompletionConfig.resolve(
                inputs: [CompletionConfigInput(layer: .global, format: .json, data: narrowData)])
            let narrowAllowed = narrowResolved.allowedSourceIDs() ?? []
            expect(narrowAllowed.contains(.branch), "narrow allow-list keeps branch")
            expect(!narrowAllowed.contains(.tag), "narrow allow-list does not widen to tag")
            expect(narrowAllowed.contains(.npm), "narrow allow-list keeps npm")
            expect(!narrowAllowed.contains(.make), "narrow allow-list does not widen to make")
            expect(narrowAllowed.contains(.docs), "newly enabled docs added cleanly")
        } catch {
            failures += 1
            print("FAIL: unexpected error \(error)")
        }
    }

    private static func testAtomicWritePermissions() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-cc-settings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let target = tempDir.appendingPathComponent("nested/completion.json")
        do {
            let starter = try CompletionConfigEditor.starterJSONData(trigger: ";;")
            try CompletionConfigEditor.writeAtomically(starter, to: target)
            let fileAttrs = try FileManager.default.attributesOfItem(atPath: target.path)
            let filePerms = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
            expect(filePerms == 0o600, "config file written with 0600 permissions")

            let dirAttrs = try FileManager.default.attributesOfItem(
                atPath: target.deletingLastPathComponent().path)
            let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
            expect(dirPerms == 0o700, "config parent directory created with 0700 permissions")

            let readBack = try Data(contentsOf: target)
            let resolved = CompletionConfig.resolve(
                inputs: [CompletionConfigInput(layer: .global, format: .json, data: readBack)])
            expect(resolved.trigger == ";;", "starter JSON parses cleanly")
            expect(resolved.warnings.isEmpty, "starter JSON has zero warnings")
        } catch {
            failures += 1
            print("FAIL: unexpected error \(error)")
        }
    }

    private static func testDiagnosticsSummary() {
        let paused = CompletionConfigEditor.buildDiagnostics(
            isEnabled: true,
            accessibilityTrusted: false,
            isSecureInputPaused: true,
            activeRemoteHost: "mac-studio.local",
            rexHostCount: 2,
            customProviderCount: 1,
            configWarningCount: 3)

        expect(paused.first(where: { $0.id == "secure-input" })?.severity == .warning, "secure input warns")
        expect(paused.first(where: { $0.id == "accessibility" })?.severity == .warning, "missing AX warns when enabled")
        expect(
            paused.first(where: { $0.id == "remote" })?.status == "mac-studio.local",
            "active remote host surfaced")
        expect(
            paused.first(where: { $0.id == "warnings" })?.status == "3",
            "warning count surfaced")

        let healthy = CompletionConfigEditor.buildDiagnostics(
            isEnabled: false,
            accessibilityTrusted: true,
            isSecureInputPaused: false,
            activeRemoteHost: nil,
            rexHostCount: 0,
            customProviderCount: 0,
            configWarningCount: 0)
        expect(healthy.allSatisfy { $0.severity != .warning }, "disabled healthy state has no warnings")
        expect(healthy.first(where: { $0.id == "remote" })?.status == "Local", "local session status")
    }
}
