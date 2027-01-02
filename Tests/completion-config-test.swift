import Foundation

@main
@MainActor
struct CompletionConfigTest {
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

    static func expectThrows(_ message: String, _ block: () throws -> Void) {
        do {
            try block()
            failures += 1
            print("FAIL: expected throw — \(message)")
        } catch {
            passes += 1
        }
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    static func main() async {
        testTOMLCommentsKeysTablesAndArraysOfTables()
        testTOMLStringsAndEscapes()
        testTOMLNumbersBooleansArraysAndInlineTables()
        testTOMLMalformedSyntaxAndDepthLimit()
        testLayeredPrecedenceAndDualCompatibility()
        testRexHostsAndProjectBoundaries()
        testTOMLWinsOverJSONAndInvalidLayerSkipped()
        testSnippetsAndCustomProvidersMerging()
        testProvidersAndIncludePathsConfinement()
        testRestrictedProjectKeysAndAppearanceClamping()
        testGitWorktreeInheritanceAndHelpers()
        await testConfigLoaderDiscoveryAndHotReload()
        testTabTypeConfigFilenamesAndAppSnippetsAndTOMLEdges()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    // MARK: - TOML Parser Tests

    private static func testTOMLCommentsKeysTablesAndArraysOfTables() {
        let doc = """
        # Leading comment
        trigger = ";;" # trailing comment
        simple-key_1 = "ok"
        "quoted.key" = 42
        'literal key' = true
        a.b.c = "dotted"

        [section]
        value = "hello"

        [nested.sub]
        flag = false

        [nested]
        parent = "allowed"

        ["com.apple.Terminal"]
        pos = "top-left"

        [[snippets]]
        key = "sig"
        expand = "Best"

        [[snippets]]
        key = "bye"
        expand = "Cheers"

        [[custom_providers]]
        id = "jira"
        command = "echo hi"

        [[app_snippets."com.apple.Terminal"]]
        key = "ll"
        expand = "ls -la"

        [[app_snippets."com.apple.Terminal"]]
        key = "gst"
        expand = "git status"
        """

        do {
            let parsed = try CompletionTOMLParser.parse(doc)
            expect(parsed["trigger"]?.stringValue == ";;", "top-level string parsed")
            expect(parsed["simple-key_1"]?.stringValue == "ok", "bare key with hyphen/underscore/digit")
            expect(parsed["quoted.key"]?.intValue == 42, "double-quoted key with dot")
            expect(parsed["literal key"]?.boolValue == true, "single-quoted key with space")
            expect(parsed["a"]?["b"]?["c"]?.stringValue == "dotted", "dotted key path")
            expect(parsed["section"]?["value"]?.stringValue == "hello", "standard table")
            expect(parsed["nested"]?["sub"]?["flag"]?.boolValue == false, "nested implicit table")
            expect(parsed["nested"]?["parent"]?.stringValue == "allowed", "explicit table after implicit subtable")
            expect(parsed["com.apple.Terminal"]?["pos"]?.stringValue == "top-left", "quoted table header")

            let snippets = parsed["snippets"]?.arrayValue ?? []
            expect(snippets.count == 2, "two [[snippets]] entries")
            expect(snippets.first?["key"]?.stringValue == "sig", "first snippet key")
            expect(snippets.last?["expand"]?.stringValue == "Cheers", "second snippet expand")

            let providers = parsed["custom_providers"]?.arrayValue ?? []
            expect(providers.count == 1 && providers[0]["id"]?.stringValue == "jira", "[[custom_providers]] parsed")

            let appSnips = parsed["app_snippets"]?["com.apple.Terminal"]?.arrayValue ?? []
            expect(appSnips.count == 2, "two [[app_snippets.\"com.apple.Terminal\"]] entries")
            expect(appSnips[1]["expand"]?.stringValue == "git status", "app snippet entry value")
        } catch {
            expect(false, "unexpected TOML parse error: \(error)")
        }
    }

    private static func testTOMLStringsAndEscapes() {
        let doc = #"""
        escapes = "\b\t\n\f\r\"\\\u00E9\U0001F680"
        literal = 'C:\path\no\escape'
        multi_basic = """
        line1
        line2 \
           joined
        kept "" quotes"""""
        multi_literal = '''
        raw \n \t
        line2'''
        multi_empty = """"""
        multi_lit_quotes = '''has '' inner'''''
        """#

        do {
            let parsed = try CompletionTOMLParser.parse(doc)
            expect(
                parsed["escapes"]?.stringValue == "\u{08}\t\n\u{0C}\r\"\\é🚀",
                "basic string escapes incl. \\uXXXX and \\UXXXXXXXX"
            )
            expect(parsed["literal"]?.stringValue == #"C:\path\no\escape"#, "literal string has no escapes")
            expect(
                parsed["multi_basic"]?.stringValue == "line1\nline2 joined\nkept \"\" quotes\"\"",
                "multiline basic strips leading newline, trims line-ending backslash, handles 5 closing quotes"
            )
            expect(
                parsed["multi_literal"]?.stringValue == "raw \\n \\t\nline2",
                "multiline literal strips leading newline and preserves backslashes"
            )
            expect(parsed["multi_empty"]?.stringValue == "", "empty multiline basic string")
            expect(
                parsed["multi_lit_quotes"]?.stringValue == "has '' inner''",
                "multiline literal handles 5 closing quotes"
            )
        } catch {
            expect(false, "unexpected TOML string parse error: \(error)")
        }
    }

    private static func testTOMLNumbersBooleansArraysAndInlineTables() {
        let doc = """
        pos_int = +1_234
        neg_int = -42
        hex_int = 0xDE_AD
        oct_int = 0o7_5_5
        bin_int = 0b1010_0101
        dec_float = 1_000.25
        exp_float = -2.5e+2
        int_exp = 5E-1
        yes = true
        no = false
        nested_arr = [
            [1, 2,], # trailing comma & comment
            ["a", "b"],
        ]
        inline = { a = 1, b = { nested = "yes" }, c.d = true }
        empty_inline = {}
        """

        do {
            let parsed = try CompletionTOMLParser.parse(doc)
            expect(parsed["pos_int"]?.intValue == 1_234, "positive int with underscore")
            expect(parsed["neg_int"]?.intValue == -42, "negative int")
            expect(parsed["hex_int"]?.intValue == 0xDEAD, "hex int")
            expect(parsed["oct_int"]?.intValue == 0o755, "octal int")
            expect(parsed["bin_int"]?.intValue == 0b1010_0101, "binary int")
            expect(parsed["dec_float"]?.doubleValue == 1_000.25, "decimal float with underscore")
            expect(parsed["exp_float"]?.doubleValue == -250.0, "exponent float")
            expect(parsed["int_exp"]?.doubleValue == 0.5, "uppercase exponent float")
            expect(parsed["yes"]?.boolValue == true && parsed["no"]?.boolValue == false, "booleans")

            let nested = parsed["nested_arr"]?.arrayValue ?? []
            expect(nested.count == 2, "nested multiline array with trailing comma")
            expect(nested[0].arrayValue?.compactMap(\.intValue) == [1, 2], "first inner array")
            expect(nested[1].arrayValue?.compactMap(\.stringValue) == ["a", "b"], "second inner array")

            expect(parsed["inline"]?["a"]?.intValue == 1, "inline table int")
            expect(parsed["inline"]?["b"]?["nested"]?.stringValue == "yes", "nested inline table")
            expect(parsed["inline"]?["c"]?["d"]?.boolValue == true, "dotted key inside inline table")
            expect(parsed["empty_inline"]?.tableValue?.isEmpty == true, "empty inline table")
        } catch {
            expect(false, "unexpected TOML value parse error: \(error)")
        }
    }

    private static func testTOMLMalformedSyntaxAndDepthLimit() {
        let cases: [(String, String)] = [
            ("duplicate key", "a = 1\na = 2"),
            ("redefined table", "[a]\nx = 1\n[a]\ny = 2"),
            ("reopen dotted table", "a.b = 1\n[a]\nc = 2"),
            ("extend inline table", "a = { b = 1 }\na.c = 2"),
            ("table redefined as array", "[a]\nx = 1\n[[a]]\ny = 2"),
            ("array redefined as table", "[[a]]\nx = 1\n[a]\ny = 2"),
            ("invalid escape", #"a = "\q""#),
            ("invalid surrogate escape", #"a = "\uD800""#),
            ("unclosed basic string", #"a = "hello"#),
            ("unclosed literal string", "a = 'hello"),
            ("unclosed multiline string", #"a = """hello"#),
            ("unclosed array", "a = [1, 2"),
            ("unclosed inline table", "a = { x = 1"),
            ("trailing comma in inline table", "a = { x = 1, }"),
            ("trailing garbage", "a = 1 garbage"),
            ("leading zero int", "a = 01"),
            ("trailing underscore int", "a = 1_"),
            ("signed hex int", "a = +0xff"),
            ("missing equals", "a 1"),
            ("bad bool suffix", "a = true_x"),
            ("missing dot segment", "a..b = 1")
        ]

        for (name, input) in cases {
            expectThrows(name) {
                _ = try CompletionTOMLParser.parse(input)
            }
        }

        // Verify error line/column accuracy.
        do {
            _ = try CompletionTOMLParser.parse("ok = 1\nbad = \"\\z\"")
            expect(false, "invalid escape should fail with line/col")
        } catch let err as CompletionTOMLParseError {
            expect(err.line == 2 && err.column >= 8, "parse error reports line 2 column \(err.column)")
        } catch {
            expect(false, "unexpected error type: \(error)")
        }

        // Depth cap (64).
        let tooDeepArray = "a = " + String(repeating: "[", count: 70) + String(repeating: "]", count: 70)
        expectThrows("nesting depth cap on arrays") {
            _ = try CompletionTOMLParser.parse(tooDeepArray)
        }

        let tooDeepHeader = "[" + Array(repeating: "k", count: 70).joined(separator: ".") + "]"
        expectThrows("nesting depth cap on table header") {
            _ = try CompletionTOMLParser.parse(tooDeepHeader)
        }
    }

    // MARK: - Config Resolution Tests

    private static func testRexHostsAndProjectBoundaries() {
        func input(_ layer: CompletionConfigLayer, _ text: String,
                   format: CompletionConfigFormat = .json, prefix: CompletionConfigPrefix = .szcast) -> CompletionConfigInput {
            CompletionConfigInput(layer: layer, prefix: prefix, format: format, filePath: "fixture", data: Data(text.utf8))
        }
        let base = input(.global, #"{"rex_hosts":[{"server":"Home","ssh":"home.local"}]}"#, prefix: .tabtype)
        let shadowed = input(.global, #"{"rex_hosts":[{"server":"Ignored","ssh":"ignored.local"}]}"#)
        let global = input(.global, """
            trigger = "::"
            [[rex_hosts]]
            server = " Work Mac "
            ssh = "work.local"
            """, format: .toml)
        let local = input(.globalLocal, #"""
            {"rex_hosts":[{"server":"work mac","ssh":"dev@studio.local"},
                          {"server":"invalid","ssh":"-J jump inner"},{"ssh":"missing.local"},42]}
            """#)
        let config = CompletionConfig.resolve(inputs: [local, shadowed, global, base])
        expect(config.rexHosts.count == 2, "TOML wins and global-local replaces a case-insensitive server")
        expect(RexHostMapping.match(server: "Work Mac", in: config.rexHosts)?.ssh == "dev@studio.local",
               "later mapping wins over earlier spelling")
        expect(config.rexHosts.first?.server == "Home", "unrelated mapping survives overlay")
        expect(config.warnings.filter { $0.message.contains("rex_hosts[") }.count == 3, "invalid rows warned separately")
        let malformed = input(.globalLocal, #"{"rex_hosts":false}"#)
        let invalid = CompletionConfig.resolve(inputs: [global, malformed])
        expect(invalid.rexHosts.first?.server == "Work Mac", "malformed array cannot erase valid rows")
        expect(invalid.warnings.contains { $0.message.contains("Expected array for 'rex_hosts'") }, "wrong shape warns")
        let clear = input(.globalLocal, #"{"rex_hosts":[]}"#)
        expect(CompletionConfig.resolve(inputs: [global, clear]).rexHosts.isEmpty, "an explicit empty list clears mappings")

        let defaults = input(.global, #"{"snippets":{"shared":"global","manual":"keep"}}"#, prefix: .tabtype)
        let personal = input(.globalLocal, #"""
            {"snippets":{"shared":"personal"},"app_snippets":{"Rex":{"app":"keep"}}}
            """#)
        for layer in CompletionConfigLayer.allCases where layer.isProjectLayer {
            let overlay = input(layer, #"{"snippets":{"shared":"project","private":"project"}}"#)
            let layered = CompletionConfig.resolve(inputs: [overlay, personal, global, defaults])
            let nonlocal = layered.snippets(forBundleID: nil, appName: "Rex", includeProject: false)
            expect(Set(nonlocal.map(\.key)) == ["shared", "manual", "app"], "nonlocal Rex excludes \(layer) snippets")
            expect(nonlocal.first { $0.key == "shared" }?.expand == "personal", "restore global-local override")
            expect(layered.rexHosts.first?.ssh == "work.local", "host mapping remains available")
            let resumed = layered.snippets(forBundleID: nil, appName: "Rex", includeProject: true)
            expect(resumed.first { $0.key == "shared" }?.expand == "project" && resumed.contains { $0.key == "private" },
                   "local Rex resumes project snippets without reloading")

            let project = input(layer, #"""
                {"trigger":"!!","app_snippets":{"Editor":[{"key":"x","expand":"bad"}]},
                 "rex_hosts":[{"server":"Work Mac","ssh":"other.local"}],"case_sensitive":true}
                """#)
            let resolved = CompletionConfig.resolve(inputs: [global, project])
            expect(resolved.trigger == "::" && resolved.appSnippets.isEmpty, "project cannot override global settings")
            expect(resolved.rexHosts.first?.ssh == "work.local", "project cannot redirect a Rex host")
            expect(resolved.caseSensitive == true, "permitted project settings still work")
            for key in ["trigger", "app_snippets", "rex_hosts"] {
                expect(resolved.warnings.contains { $0.layer == layer && $0.message.contains("restricted key '\(key)'") },
                       "restricted project key gets a layer-specific warning")
            }
        }
    }

    private static func testLayeredPrecedenceAndDualCompatibility() {
        let globalTabtype = CompletionConfigInput(
            layer: .global,
            prefix: .tabtype,
            format: .json,
            filePath: "/home/.config/tabtype/config.json",
            data: Data(#"{"trigger": "tt", "case_sensitive": true, "max_branch_age_days": 30}"#.utf8))
        let globalSzcast = CompletionConfigInput(
            layer: .global,
            prefix: .szcast,
            format: .toml,
            filePath: "/home/.config/szcast/completion.toml",
            data: Data("""
            trigger = "::"
            max_branch_age_days = 14
            file_insertion_mode = "at_relative"
            """.utf8))
        let globalLocal = CompletionConfigInput(
            layer: .globalLocal,
            prefix: .szcast,
            format: .toml,
            filePath: "/home/.config/szcast/completion.local.toml",
            data: Data("""
            case_sensitive = false
            popup_position = "bottom_right"
            """.utf8))
        let project = CompletionConfigInput(
            layer: .project,
            prefix: .szcast,
            format: .json,
            filePath: "/repo/.szcast-completion.json",
            data: Data(#"{"max_branch_age_days": 0}"#.utf8))

        let resolved = CompletionConfig.resolve(inputs: [globalTabtype, globalSzcast, globalLocal, project])
        expect(resolved.trigger == "::", "szcast overrides tabtype in same layer")
        expect(resolved.caseSensitive == false, "globalLocal overrides global")
        expect(resolved.maxBranchAgeDays == 0, "max_branch_age_days allows 0 (all branches)")
        let negativeAge = CompletionConfigInput(
            layer: .project,
            prefix: .szcast,
            format: .json,
            filePath: "/repo/.szcast-completion.json",
            data: Data(#"{"max_branch_age_days": -3}"#.utf8))
        let resolvedNegative = CompletionConfig.resolve(inputs: [negativeAge])
        expect(resolvedNegative.maxBranchAgeDays == 0, "negative max_branch_age_days clamped >= 0")
        expect(resolved.fileInsertionMode == .atRelative, "file_insertion_mode parsed")
        expect(resolved.popupPosition == .bottomRight, "popup_position snake_case alias parsed")
        expect(resolved.effectiveGlobalFormat == .toml, "effectiveGlobalFormat is .toml")
        expect(resolved.isGlobalReadOnlyInGUI, "TOML global config is read-only in GUI")
        expect(
            resolved.warnings.contains(where: { $0.message.contains("szcast overrides tabtype") }),
            "dual tabtype+szcast warning emitted"
        )
        expect(
            resolvedNegative.warnings.contains(where: { $0.message.contains("clamped to minimum 0") }),
            "max_branch_age_days clamping warning emitted"
        )
    }

    private static func testTOMLWinsOverJSONAndInvalidLayerSkipped() {
        let globalJSON = CompletionConfigInput(
            layer: .global,
            prefix: .szcast,
            format: .json,
            filePath: "/home/.config/szcast/completion.json",
            data: Data(#"{"trigger": "jj", "case_sensitive": true}"#.utf8))
        let globalTOML = CompletionConfigInput(
            layer: .global,
            prefix: .szcast,
            format: .toml,
            filePath: "/home/.config/szcast/completion.toml",
            data: Data("trigger = \"tm\"".utf8))
        let brokenProject = CompletionConfigInput(
            layer: .project,
            prefix: .szcast,
            format: .toml,
            filePath: "/repo/.szcast-completion.toml",
            data: Data("not = [valid".utf8))
        let validLocal = CompletionConfigInput(
            layer: .projectLocal,
            prefix: .szcast,
            format: .json,
            filePath: "/repo/.szcast-completion.local.json",
            data: Data(#"{"max_branch_age_days": 7}"#.utf8))

        let resolved = CompletionConfig.resolve(inputs: [globalJSON, globalTOML, brokenProject, validLocal])
        expect(resolved.trigger == "tm", "TOML wins over JSON in same layer and prefix")
        expect(resolved.caseSensitive == nil, "overridden JSON file is ignored")
        expect(resolved.maxBranchAgeDays == 7, "valid layer still applies despite invalid project layer")
        expect(
            resolved.warnings.contains(where: { $0.message.contains("TOML config overrides JSON") }),
            "TOML-over-JSON warning emitted"
        )
        expect(
            resolved.warnings.contains(where: { $0.message.contains("Skipped invalid TOML") }),
            "malformed layer warning emitted"
        )

        let jsonOnlyGlobal = CompletionConfig.resolve(inputs: [globalJSON])
        expect(jsonOnlyGlobal.effectiveGlobalFormat == .json, "JSON-only global format detected")
        expect(!jsonOnlyGlobal.isGlobalReadOnlyInGUI, "JSON global config editable in GUI")
    }

    private static func testSnippetsAndCustomProvidersMerging() {
        let globalTOML = """
        [[snippets]]
        key = "sig"
        label = "Global Sig"
        expand = "Global"

        [[snippets]]
        key = "alt"
        expansion = "Expanded via alias"

        [[snippets]]
        key = "both"
        expand = "x"
        url = "https://example.com"

        [[snippets]]
        key = "badurl"
        url = "javascript:alert(1)"

        [[snippets]]
        key = "neither"
        label = "Missing payload"

        [[snippets]]
        key = ""
        expand = "empty key"

        [[custom_providers]]
        id = "jira"
        label = "Jira"
        command = "jira-old"
        mode = "async"
        ttl = 30
        debounce = 150
        scope = "j"
        badge = "JIR"
        description = "Tickets"
        empty_hint = "No tickets"

        [[custom_providers]]
        id = "linear"
        command = "linear-cli"

        [[app_snippets."com.apple.Terminal"]]
        key = "sig"
        expand = "Terminal Sig"

        [[app_snippets."com.apple.Terminal"]]
        key = "term"
        expand = "echo $TERM"
        """

        let projectTOML = """
        [[snippets]]
        key = "sig"
        label = "Project Sig"
        expand = "Project"

        [[custom_providers]]
        id = "jira"
        command = "jira-new"
        """

        let resolved = CompletionConfig.resolve(inputs: [
            CompletionConfigInput(layer: .global, format: .toml, data: Data(globalTOML.utf8)),
            CompletionConfigInput(layer: .project, format: .toml, data: Data(projectTOML.utf8))
        ])

        expect(resolved.snippets.count == 2, "only valid snippets retained (sig, alt)")
        expect(resolved.snippets[0].key == "sig" && resolved.snippets[0].expand == "Project", "project overrides sig")
        expect(resolved.snippets[1].key == "alt" && resolved.snippets[1].expand == "Expanded via alias", "expansion alias")
        expect(resolved.warnings.count >= 4, "invalid snippets emit warnings")

        let terminalSnippets = resolved.snippets(forBundleID: "com.apple.Terminal")
        expect(terminalSnippets.first(where: { $0.key == "sig" })?.expand == "Terminal Sig", "app snippet wins on key")
        expect(terminalSnippets.first(where: { $0.key == "term" })?.source == .app, "app snippet uses .app source")
        expect(resolved.appSnippets["com.apple.Terminal"]?.allSatisfy { $0.source == .app } == true, "all app records .app")

        expect(resolved.customProviders.count == 2, "custom_providers replaced by id")
        expect(resolved.customProviders[0].id == "jira", "order preserved on custom_provider replace")
        expect(resolved.customProviders[0].command == "jira-new", "custom_provider replaced completely")
        expect(resolved.customProviders[0].label == nil, "full replacement clears omitted old fields")
        expect(resolved.customProviders[1].id == "linear", "second custom_provider retained")
    }

    private static func testProvidersAndIncludePathsConfinement() {
        let projectRoot = URL(fileURLWithPath: "/virtual/repo", isDirectory: true)
        let fakeResolver: (String) -> String = { path in
            if path.hasPrefix("/virtual/repo/evil-link") {
                return "/etc"
            }
            return path
        }

        let global = CompletionConfigInput(
            layer: .global,
            format: .json,
            data: Data(#"{"providers": ["files", "git"]}"#.utf8))
        let projectJSON = """
        {
          "providers": [],
          "include_paths": [
            "docs", "./docs", "", "../outside", "/etc/passwd",
            "evil-link", "/virtual/repo/sub/../../escape",
            "a", "b", "c", "d", "e"
          ]
        }
        """
        let project = CompletionConfigInput(
            layer: .project,
            format: .json,
            data: Data(projectJSON.utf8))
        let local = CompletionConfigInput(
            layer: .projectLocal,
            format: .json,
            data: Data(#"{"include_paths": ["docs", "f", "g", "h", "i", "j", "k"]}"#.utf8))

        let resolved = CompletionConfig.resolve(
            inputs: [global, project, local],
            projectRoot: projectRoot,
            resolveSymlinks: fakeResolver)

        expect(resolved.providers == [], "empty providers array replaces global list")
        expect(resolved.allowedSourceIDs() == Set<CompletionSourceID>(), "empty allowedSourceIDs")
        expect(resolved.includePaths?.count == 10, "include_paths capped at 10 total")
        expect(
            resolved.includePaths == ["docs", "a", "b", "c", "d", "e", "f", "g", "h", "i"],
            "include_paths deduped in order with .local appended"
        )
        expect(
            resolved.warnings.contains(where: { $0.message.contains("exceeded maximum of 10") }),
            "include_paths cap-10 warning emitted"
        )
        expect(
            resolved.warnings.contains(where: { $0.message.contains("evil-link") }),
            "symlink escape warning emitted"
        )
        expect(
            resolved.warnings.contains(where: { $0.message.contains("../outside") }),
            "parent traversal warning emitted"
        )

        // Real filesystem symlink test with non-existent tail!
        do {
            let root = try makeTempDir(prefix: "proj")
            let outside = try makeTempDir(prefix: "outside")
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: outside)
            }
            let symlinkURL = root.appendingPathComponent("escape_link")
            try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outside)
            let insideDir = root.appendingPathComponent("notes")
            try FileManager.default.createDirectory(at: insideDir, withIntermediateDirectories: true)

            let realProject = CompletionConfigInput(
                layer: .project,
                format: .toml,
                data: Data("""
                include_paths = ["notes", "escape_link/future/sub", "missing_inside/child"]
                """.utf8))
            let realResolved = CompletionConfig.resolve(inputs: [realProject], projectRoot: root)
            expect(
                realResolved.includePaths == ["notes", "missing_inside/child"],
                "real symlink escape with non-existent tail rejected while valid non-existent tail accepted"
            )
        } catch {
            expect(false, "real symlink test setup failed: \(error)")
        }
    }

    private static func testRestrictedProjectKeysAndAppearanceClamping() {
        let global = CompletionConfigInput(
            layer: .global,
            format: .toml,
            data: Data("""
            [appearance]
            material = "solid"
            solid_tone = "light"
            font_size = 99
            font_color_hex = "#112233"
            row_height = 10
            popup_width = 900
            detail_width = 50
            """.utf8))
        let globalLocal = CompletionConfigInput(
            layer: .globalLocal,
            format: .toml,
            data: Data("""
            [appearance]
            row_padding = 30
            badge_palette = "saturated"
            """.utf8))
        let project = CompletionConfigInput(
            layer: .project,
            format: .toml,
            data: Data("""
            trigger = "evil"
            popup_position = "center"
            app_popup_positions = { "com.apple.Terminal" = "top-left" }
            popup_position_by_app = { "com.apple.Safari" = "bottom-left" }
            file_insertion_mode = "absolute"
            material = "glass"
            solid_tone = "dark"
            font_size = 11
            font_color = "#ff0000"
            font_color_hex = "#ff0000"
            row_padding = 2
            row_height = 24
            badge_palette = "pastel"
            popup_width = 300
            detail_width = 200
            [appearance]
            font_size = 12
            [app_snippets."com.apple.Terminal".hi]
            expand = "nope"
            """.utf8))

        let resolved = CompletionConfig.resolve(inputs: [global, globalLocal, project])
        expect(resolved.trigger == nil, "restricted trigger ignored in project layer")
        expect(resolved.popupPosition == nil, "restricted popup_position ignored in project layer")
        expect(resolved.appPopupPositions.isEmpty, "restricted app_popup_positions ignored in project layer")
        expect(resolved.fileInsertionMode == nil, "restricted file_insertion_mode ignored in project layer")
        expect(resolved.appSnippets.isEmpty, "restricted app_snippets ignored in project layer")

        // Partial merge + clamping from global + globalLocal only.
        expect(resolved.appearance.material == .solid, "material kept from global")
        expect(resolved.appearance.solidTone == .light, "solidTone kept from global")
        expect(resolved.appearance.fontSize == 20, "fontSize clamped to max 20")
        expect(resolved.appearance.fontColorHex == "#112233", "fontColorHex preserved on solid material")
        expect(resolved.appearance.rowHeight == 24, "rowHeight clamped to min 24")
        expect(resolved.appearance.rowPadding == 20, "rowPadding clamped to max 20")
        expect(resolved.appearance.popupWidth == 600, "popupWidth clamped to max 600")
        expect(resolved.appearance.detailWidth == 180, "detailWidth clamped to min 180")
        expect(resolved.appearance.badgePalette == .saturated, "badgePalette merged from globalLocal")

        let expectedRestricted = [
            "trigger", "popup_position", "app_popup_positions", "popup_position_by_app",
            "file_insertion_mode", "appearance", "app_snippets", "material", "solid_tone",
            "font_size", "font_color", "font_color_hex", "row_padding", "row_height",
            "badge_palette", "popup_width", "detail_width"
        ]
        for key in expectedRestricted {
            expect(
                resolved.warnings.contains(where: { $0.message.contains("'\(key)'") }),
                "restricted key '\(key)' emitted warning"
            )
        }
        expect(
            resolved.warnings.contains(where: { $0.message.contains("appearance: fontSize") }),
            "appearance clamping warning emitted"
        )
    }

    private static func testGitWorktreeInheritanceAndHelpers() {
        do {
            let home = try makeTempDir(prefix: "home")
            let mainRepo = try makeTempDir(prefix: "main-repo")
            let worktree = try makeTempDir(prefix: "worktree")
            defer {
                try? FileManager.default.removeItem(at: home)
                try? FileManager.default.removeItem(at: mainRepo)
                try? FileManager.default.removeItem(at: worktree)
            }

            // Set up main repo .git/worktrees/wt metadata.
            let wtGitDir = mainRepo.appendingPathComponent(".git/worktrees/wt", isDirectory: true)
            try FileManager.default.createDirectory(at: wtGitDir, withIntermediateDirectories: true)
            try write("../..\n", to: wtGitDir.appendingPathComponent("commondir"))
            try write("gitdir: \(wtGitDir.path)\n", to: worktree.appendingPathComponent(".git"))

            let detectedMain = CompletionConfig.discoverMainCheckoutRoot(for: worktree)
            let expectedMain = CompletionConfig.normalizeLexicalPath(
                CompletionConfig.defaultResolveSymlinks(mainRepo.path))
            expect(detectedMain?.path == expectedMain, "worktree resolves main checkout root via commondir")

            try write(
                """
                max_branch_age_days = 60
                providers = ["files", "git"]
                snippets = { shared = "global" }
                rex_hosts = [{ server = "Studio", ssh = "studio.local" }]
                popup_position = "center"
                [app_popup_positions]
                "com.apple.Terminal" = "top-right"
                """,
                to: home.appendingPathComponent(".config/szcast/completion.toml"))
            try write(
                """
                case_sensitive = true
                snippets = { shared = "personal" }
                max_branch_age_days = 30
                """,
                to: home.appendingPathComponent(".config/szcast/completion.local.toml"))
            try write(
                """
                include_paths = ["docs"]
                providers = []
                snippets = { shared = "project", private = "local" }
                max_branch_age_days = 20
                """,
                to: worktree.appendingPathComponent(".szcast-completion.toml"))
            try write(
                """
                include_paths = ["main-local"]
                custom_providers = [{ id = "local", command = "fixture" }]
                max_branch_age_days = 10
                """,
                to: mainRepo.appendingPathComponent(".szcast-completion.local.toml"))
            try write(
                """
                include_paths = ["wt-local"]
                case_sensitive = false
                max_branch_age_days = 5
                """,
                to: worktree.appendingPathComponent(".szcast-completion.local.toml"))

            let loader = CompletionConfigLoader(homeDirectory: home)
            var reloads = 0
            loader.onChange = { _ in reloads += 1 }
            loader.start()
            defer { loader.stop() }
            let globals = loader.lastResult
            guard let result = loader.setProjectRoot(worktree) else {
                expect(false, "entering a worktree loads its configuration")
                return
            }
            expect(result.mainCheckoutRoot?.path == expectedMain, "loader discovers mainCheckoutRoot")
            expect(result.config.maxBranchAgeDays == 5, "worktree .local > main .local > worktree > global .local > global")
            expect(result.config.caseSensitive == false && result.config.providers == [], "worktree overrides globals")
            expect(result.config.customProviders.first?.id == "local", "main checkout contributes a custom provider")
            expect(result.config.snippets.contains { $0.key == "private" }, "project snippet present locally")
            expect(
                result.config.includePaths == ["docs", "main-local", "wt-local"],
                "main .local and worktree .local both append to committed project include_paths"
            )
            expect(
                result.config.popupPosition(forBundleID: "com.apple.Terminal") == .topRight,
                "per-app popup_position resolved"
            )
            expect(
                result.config.popupPosition(forBundleID: "com.apple.Notes") == .center,
                "global popup_position fallback"
            )

            let nonlocal = loader.setProjectRoot(nil)
            expect(nonlocal == globals && loader.lastResult == globals, "unavailable pane restores only global layers")
            expect(nonlocal?.config.providers == ["files", "git"], "remote request uses global providers")
            expect(nonlocal?.config.caseSensitive == true && nonlocal?.config.maxBranchAgeDays == 30,
                   "remote matching and branch age use personal settings")
            expect(nonlocal?.config.snippets.map(\.expand) == ["personal"], "personal snippet restored without local keys")
            expect(nonlocal?.config.rexHosts.first?.ssh == "studio.local", "explicit mapping remains available")
            expect(loader.setProjectRoot(nil) == nil, "unavailable to remote needs no second reload")
            loader.reload()
            expect(loader.lastResult == globals && reloads == 1, "nonlocal reload cannot revive worktree settings")
            expect(loader.setProjectRoot(worktree) == result, "returning to local restores every worktree layer")
            expect(loader.setProjectRoot(worktree) == nil, "unchanged local root avoids a reload")
            expect(reloads == 1, "root transitions never reenter the reload callback")
        } catch {
            expect(false, "worktree test failed: \(error)")
        }
    }

    // MARK: - Loader & Hot Reload Tests

    private static func testConfigLoaderDiscoveryAndHotReload() async {
        do {
            let root = try makeTempDir(prefix: "discover")
            let home = try makeTempDir(prefix: "loader-home")
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: home)
            }

            let nested = root.appendingPathComponent("a/b/c", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try write("{}", to: root.appendingPathComponent(".tabtype.local.json"))

            let discovered = CompletionConfigLoader.discoverProjectRoot(startingAt: nested)
            expect(
                discovered?.standardizedFileURL.path == root.standardizedFileURL.path,
                ".tabtype.local.json alone serves as project root marker"
            )

            let fileURL = root.appendingPathComponent(".szcast-completion.toml")
            try write("max_branch_age_days = 12\n", to: fileURL)

            let globalURL = home.appendingPathComponent(".config/szcast/completion.json")
            try write(#"{"rex_hosts":[{"server":"Studio","ssh":"studio.local"}]}"#, to: globalURL)
            let loader = CompletionConfigLoader(
                homeDirectory: home,
                projectRoot: root,
                debounceDelay: .milliseconds(60))
            var reloadedValue: Int?
            loader.onChange = { result in
                reloadedValue = result.config.maxBranchAgeDays
            }
            loader.start()
            expect(loader.lastResult?.config.maxBranchAgeDays == 12, "initial load reads project TOML")

            expect(loader.lastResult?.config.rexHosts.first?.server == "Studio", "initial mapping loads from global JSON")
            try write("{}", to: globalURL)
            let reloadDeadline = ContinuousClock.now + .seconds(3)
            while loader.lastResult?.config.rexHosts.isEmpty != true && ContinuousClock.now < reloadDeadline {
                try? await Task.sleep(for: .milliseconds(25))
            }
            expect(loader.lastResult?.config.rexHosts.isEmpty == true, "deleted mapping disappears on reload")

            // Perform atomic save-via-rename to verify directory/file hot reload.
            let tempWrite = root.appendingPathComponent(".szcast-completion.toml.tmp")
            try write("max_branch_age_days = 4\n", to: tempWrite)
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempWrite)

            let deadline = ContinuousClock.now + .seconds(3)
            while reloadedValue != 4 && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(25))
            }
            expect(reloadedValue == 4, "atomic save-via-rename triggers hot reload callback")

            loader.stop()
            reloadedValue = nil
            try write("max_branch_age_days = 99\n", to: fileURL)
            try? await Task.sleep(for: .milliseconds(180))
            expect(reloadedValue == nil, "stop() disables further hot reload callbacks")
        } catch {
            expect(false, "loader test failed: \(error)")
        }
    }

    private static func testTabTypeConfigFilenamesAndAppSnippetsAndTOMLEdges() {
        // Case-insensitive bundle ID merge + app name fallback + skill_insertion_mode.
        let g1 = """
        skill_insertion_mode = "name"
        [app_snippets."com.apple.Terminal"]
        greet = "hello-upper"
        [app_snippets."VS Code"]
        fmt = "prettier"
        """
        let g2 = """
        [app_snippets."com.apple.terminal"]
        bye = "see-ya"
        """
        let merged = CompletionConfig.resolve(inputs: [
            CompletionConfigInput(layer: .global, format: .toml, data: Data(g1.utf8)),
            CompletionConfigInput(layer: .globalLocal, format: .toml, data: Data(g2.utf8))
        ])
        expect(merged.skillInsertionMode == .name, "skill_insertion_mode parses cleanly")
        expect(merged.isGlobalReadOnlyInGUI, "globalLocal TOML marks GUI read-only")
        let termSnippets = merged.snippets(forBundleID: "com.apple.Terminal", appName: "Terminal")
        let termKeys = Set(termSnippets.map(\.key))
        expect(termKeys.contains("greet") && termKeys.contains("bye"), "case-insensitive app_snippets merge cleanly")
        let codeSnippets = merged.snippets(forBundleID: "com.microsoft.VSCode", appName: "VS Code")
        expect(codeSnippets.contains(where: { $0.key == "fmt" }), "app display name fallback matches app_snippets")

        // TOML UTF-8 BOM, ISO date, inf/nan should not abort file loading.
        let bomTOML = "\u{FEFF}updated_at = 2026-12-31T12:00:00Z\n[snippets]\nping = \"pong\"\n"
        let bomResolved = CompletionConfig.resolve(inputs: [
            CompletionConfigInput(layer: .global, format: .toml, data: Data(bomTOML.utf8))
        ])
        expect(bomResolved.snippets.contains(where: { $0.key == "ping" }), "TOML BOM + ISO date still loads snippets")
        expect(bomResolved.warnings.contains(where: { $0.message.contains("unknown key 'updated_at'") }), "unknown key warns")

        // Unquoted dotted bundle ID warning.
        let dotted = "[app_snippets.com.apple.Terminal]\nrun = \"echo hi\"\n"
        let dottedResolved = CompletionConfig.resolve(inputs: [
            CompletionConfigInput(layer: .global, format: .toml, data: Data(dotted.utf8))
        ])
        expect(
            dottedResolved.warnings.contains(where: { $0.message.contains("unquoted bundle ID") }),
            "unquoted dotted bundle ID emits actionable warning")

        // Project discovery recognizes .tabtype.config.toml even without .git.
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("szcast-ttcfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        let nested = temp.appendingPathComponent("sub/dir", isDirectory: true)
        try? fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try? Data("[[snippets]]\nkey = \"p\"\nexpand = \"proj\"\n".utf8)
            .write(to: temp.appendingPathComponent(".tabtype.config.toml"))
        let found = CompletionConfigLoader.discoverProjectRoot(startingAt: nested)
        expect(
            found?.resolvingSymlinksInPath().path == temp.resolvingSymlinksInPath().path,
            ".tabtype.config.toml discovered as project root")
        let disc = CompletionConfigLoader.discoverCandidateFiles(homeDirectory: temp, projectRoot: temp)
        expect(
            disc.files.contains(where: { $0.url.lastPathComponent == ".tabtype.config.toml" }),
            ".tabtype.config.toml listed in discovered files")
    }
}
