import CoreGraphics
import Foundation

@main
@MainActor
struct CompletionQueryTest {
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

    static func main() {
        testQueryParsing()
        testDeletionLength()
        testTriggerDetector()
        testKeyRouting()
        testPopupPositioning()
        testAppearanceClamping()
        testCompletionItemsAndScopes()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    private static func testQueryParsing() {
        let empty = CompletionQuery.parse("")
        expect(empty.mode == .empty && empty.isEmpty && !empty.isTypingPath, "empty query parses as .empty")
        expect(empty.searchTerm.isEmpty, "empty query searchTerm is empty")

        let search = CompletionQuery.parse("hello world")
        expect(search.mode == .search("hello world"), "plain text parses as .search")
        expect(search.searchTerm == "hello world", "search searchTerm preserves query")

        let help = CompletionQuery.parse("?")
        expect(help.mode == .cheatSheet && help.searchTerm.isEmpty, "? parses as .cheatSheet")

        let atOnly = CompletionQuery.parse("@")
        expect(atOnly.mode == .scopePicker(filter: ""), "@ opens empty scope picker")
        expect(atOnly.isCompletingScopeSeparator, "@ is completing scope separator")

        let atPartial = CompletionQuery.parse("@g")
        expect(atPartial.mode == .scopePicker(filter: "g"), "@g filters scope picker")
        expect(atPartial.isCompletingScopeSeparator, "@g is completing scope separator")

        let gitSpace = CompletionQuery.parse("@git br")
        expect(
            gitSpace.mode == .scoped(source: .git, query: "br", rawScope: "git"),
            "@git br parses as scoped git query")
        expect(gitSpace.searchTerm == "br", "@git br searchTerm is br")
        expect(!gitSpace.isCompletingScopeSeparator, "@git br already has separator")

        let gitSlash = CompletionQuery.parse("@git/br")
        expect(
            gitSlash.mode == .scoped(source: .git, query: "br", rawScope: "git"),
            "@git/br parses as scoped git query")

        let gitAlias = CompletionQuery.parse("@g br")
        expect(
            gitAlias.mode == .scoped(source: .git, query: "br", rawScope: "g"),
            "@g alias resolves to .git")

        let fileAlias = CompletionQuery.parse("@f src/main.swift")
        expect(
            fileAlias.mode == .scoped(source: .files, query: "src/main.swift", rawScope: "f"),
            "@f resolves to .files with remainder")

        let skillsAlias = CompletionQuery.parse("@s swift")
        expect(
            skillsAlias.mode == .scoped(source: .skills, query: "swift", rawScope: "s"),
            "@s resolves to .skills")

        let branchAlias = CompletionQuery.parse("@b main")
        expect(
            branchAlias.mode == .scoped(source: .branch, query: "main", rawScope: "b"),
            "@b resolves to .branch")

        let remoteAlias = CompletionQuery.parse("@r origin")
        expect(
            remoteAlias.mode == .scoped(source: .remote, query: "origin", rawScope: "r"),
            "@r resolves to .remote")

        let aiDocsAlias = CompletionQuery.parse("@ai guide")
        expect(
            aiDocsAlias.mode == .scoped(source: .docs, query: "guide", rawScope: "ai"),
            "@ai resolves to .docs")

        let urlAlias = CompletionQuery.parse("@l docs")
        expect(
            urlAlias.mode == .scoped(source: .url, query: "docs", rawScope: "l"),
            "@l resolves to .url")

        let unknown = CompletionQuery.parse("@unknown")
        expect(unknown.mode == .scopePicker(filter: "unknown"), "@unknown stays in scope picker")

        let unknownWithSpace = CompletionQuery.parse("@unknown foo")
        expect(
            unknownWithSpace.mode == .scopePicker(filter: "unknown foo"),
            "@unknown foo stays in scope picker when scope is unresolved")

        let literalAt = CompletionQuery.parse("@@foo")
        expect(literalAt.mode == .literalAt("foo"), "@@foo parses as literalAt")
        expect(!literalAt.isCompletingScopeSeparator, "@@foo is not completing scope separator")

        let bareLiteralAt = CompletionQuery.parse("@@")
        expect(bareLiteralAt.mode == .literalAt(""), "@@ parses as empty literalAt")

        let tilde = CompletionQuery.parse("~/dev/app")
        expect(tilde.mode == .path(raw: "~/dev/app", prefix: .tilde) && tilde.isTypingPath, "~/ parses as tilde path")

        let abs = CompletionQuery.parse("/etc/hosts")
        expect(abs.mode == .path(raw: "/etc/hosts", prefix: .absolute) && abs.isTypingPath, "/ parses as absolute path")

        let relCur = CompletionQuery.parse("./src")
        expect(
            relCur.mode == .path(raw: "./src", prefix: .relativeCurrent) && relCur.isTypingPath,
            "./ parses as relativeCurrent path")

        let relPar = CompletionQuery.parse("../lib")
        expect(
            relPar.mode == .path(raw: "../lib", prefix: .relativeParent) && relPar.isTypingPath,
            "../ parses as relativeParent path")

        let customMap: [String: CompletionSourceID] = ["Jira": .custom("jira")]
        let custom = CompletionQuery.parse("@jira PROJ-1", customScopes: customMap)
        expect(
            custom.mode == .scoped(source: .custom("jira"), query: "PROJ-1", rawScope: "jira"),
            "custom scope resolves case-insensitively")

        let unicode = CompletionQuery.parse("café 日本語")
        expect(unicode.mode == .search("café 日本語"), "unicode search preserves text")
    }

    private static func testDeletionLength() {
        expect(
            CompletionQuery.totalDeletionLength(trigger: ";;", rawQuery: "abc") == 2,
            "default consumeTypedQuery=true deletes only trigger")
        expect(
            CompletionQuery.totalDeletionLength(trigger: ";;", rawQuery: "abc", consumeTypedQuery: false) == 5,
            "consumeTypedQuery=false deletes trigger and rawQuery")
    }

    private static func testTriggerDetector() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000)
        var detector = CompletionTriggerDetector()
        expect(detector.trigger == ";;", "default trigger is ;;")
        expect(detector.process(.text(";"), at: t0) == nil, "first semicolon does not fire")
        expect(detector.process(.text(";"), at: t0.addingTimeInterval(0.2)) == ";;", "second semicolon fires ;;")
        expect(detector.process(.text(";"), at: t0.addingTimeInterval(0.4)) == nil, "buffer resets after firing")

        // Timeout reset after 15 seconds
        expect(detector.process(.text(";"), at: t0.addingTimeInterval(20)) == nil, "semicolon after reset")
        expect(
            detector.process(.text(";"), at: t0.addingTimeInterval(35.1)) == nil,
            "timeout > 15s resets buffered first semicolon")
        expect(
            detector.process(.text(";"), at: t0.addingTimeInterval(36.0)) == ";;",
            "consecutive semicolons after timeout fire cleanly")

        // Backspace cancels buffered prefix
        _ = detector.process(.text(";"), at: t0.addingTimeInterval(40))
        _ = detector.process(.deleteBackward, at: t0.addingTimeInterval(40.1))
        expect(
            detector.process(.text(";"), at: t0.addingTimeInterval(40.2)) == nil,
            "deleteBackward removes buffered semicolon")

        // Custom trigger and normalization
        detector.updateTrigger("  ::  ")
        expect(detector.trigger == "::", "updateTrigger trims whitespace")
        _ = detector.process(.text(":"), at: t0.addingTimeInterval(50))
        expect(detector.process(.text(":"), at: t0.addingTimeInterval(50.1)) == "::", "custom trigger fires")

        detector.updateTrigger("   ")
        expect(detector.trigger == ";;", "blank trigger falls back to ;;")

        detector.updateTrigger(String(repeating: "x", count: 24))
        expect(detector.trigger.count == 16, "trigger caps at 16 characters")

        // Classification rules
        let synthetic = CompletionTriggerDetector.classifyInput(
            text: ";", isSynthetic: true, secureEventInputEnabled: false, isFlagsChanged: false,
            isKeyDown: true, hasCommandOrControl: false, isResetKey: false, isDeleteBackward: false)
        expect(synthetic == .ignored, "synthetic events are ignored")

        let secure = CompletionTriggerDetector.classifyInput(
            text: ";", isSynthetic: false, secureEventInputEnabled: true, isFlagsChanged: false,
            isKeyDown: true, hasCommandOrControl: false, isResetKey: false, isDeleteBackward: false)
        expect(secure == .reset, "secure event input resets buffer")

        let flags = CompletionTriggerDetector.classifyInput(
            text: nil, isSynthetic: false, secureEventInputEnabled: false, isFlagsChanged: true,
            isKeyDown: false, hasCommandOrControl: false, isResetKey: false, isDeleteBackward: false)
        expect(flags == .ignored, "flagsChanged is ignored")

        let cmd = CompletionTriggerDetector.classifyInput(
            text: "c", isSynthetic: false, secureEventInputEnabled: false, isFlagsChanged: false,
            isKeyDown: true, hasCommandOrControl: true, isResetKey: false, isDeleteBackward: false)
        expect(cmd == .reset, "command/control resets buffer")

        let resetKey = CompletionTriggerDetector.classifyInput(
            text: "\r", isSynthetic: false, secureEventInputEnabled: false, isFlagsChanged: false,
            isKeyDown: true, hasCommandOrControl: false, isResetKey: true, isDeleteBackward: false)
        expect(resetKey == .reset, "reset key resets buffer")

        let deleteKey = CompletionTriggerDetector.classifyInput(
            text: nil, isSynthetic: false, secureEventInputEnabled: false, isFlagsChanged: false,
            isKeyDown: true, hasCommandOrControl: false, isResetKey: false, isDeleteBackward: true)
        expect(deleteKey == .deleteBackward, "deleteBackward classified")

        let normal = CompletionTriggerDetector.classifyInput(
            text: ";", isSynthetic: false, secureEventInputEnabled: false, isFlagsChanged: false,
            isKeyDown: true, hasCommandOrControl: false, isResetKey: false, isDeleteBackward: false)
        expect(normal == .text(";"), "normal keyDown classified as .text")

        // Buffer cap 256 does not lose trigger suffix
        var capDetector = CompletionTriggerDetector(trigger: "abc")
        for idx in 0..<300 {
            let res = capDetector.process(.text("z"), at: t0.addingTimeInterval(Double(idx) * 0.01))
            expect(res == nil, "filler does not trigger at \(idx)")
        }
        _ = capDetector.process(.text("a"), at: t0.addingTimeInterval(4))
        _ = capDetector.process(.text("b"), at: t0.addingTimeInterval(4.01))
        expect(capDetector.process(.text("c"), at: t0.addingTimeInterval(4.02)) == "abc", "fires after buffer cap")
    }

    private static func testKeyRouting() {
        func route(
            _ keyCode: Int,
            text: String? = nil,
            cmd: Bool = false,
            ctrl: Bool = false,
            opt: Bool = false,
            path: Bool = false,
            empty: Bool = false,
            detail: Bool = false,
            rawEmpty: Bool = false,
            spaceLiteral: Bool = false
        ) -> CompletionKeyAction {
            CompletionKeyEvent.routeKey(
                keyCode: keyCode, text: text, hasCommand: cmd, hasControl: ctrl, hasOption: opt,
                isTypingPath: path, isEmptyMode: empty, detailFocused: detail,
                rawQueryIsEmpty: rawEmpty, spaceInsertsLiteral: spaceLiteral)
        }

        expect(route(CompletionKeyCode.escape) == .dismissOrBack, "Esc dismisses or backs out")
        expect(route(CompletionKeyCode.tab) == .accept, "Tab accepts")
        expect(route(CompletionKeyCode.returnKey) == .accept, "Return accepts")
        expect(route(CompletionKeyCode.keypadEnter) == .accept, "Keypad Enter accepts")

        expect(route(CompletionKeyCode.upArrow) == .moveSelection(-1), "Up moves selection -1")
        expect(route(CompletionKeyCode.downArrow) == .moveSelection(1), "Down moves selection +1")
        expect(route(CompletionKeyCode.upArrow, detail: true) == .scrollDetail(-1), "Up scrolls detail -1")
        expect(route(CompletionKeyCode.downArrow, detail: true) == .scrollDetail(1), "Down scrolls detail +1")

        expect(route(CompletionKeyCode.leftArrow, empty: true) == .focusSidebar, "Left focuses sidebar in empty mode")
        expect(route(CompletionKeyCode.rightArrow, empty: true) == .focusList, "Right focuses list in empty mode")
        expect(route(CompletionKeyCode.leftArrow, empty: false) == .passThrough, "Left passes through while searching")
        expect(route(CompletionKeyCode.leftArrow, detail: true) == .dismissOrBack, "Left exits detail focus")

        expect(route(CompletionKeyCode.space, text: " ") == .toggleDetailFocus, "Space toggles detail focus")
        expect(
            route(CompletionKeyCode.space, text: " ", path: true) == .appendText(" "),
            "Space inserts literal space in path mode")
        expect(
            route(CompletionKeyCode.space, text: " ", spaceLiteral: true) == .appendText(" "),
            "Space inserts literal space when completing scope separator")
        expect(
            route(CompletionKeyCode.space, text: " ", ctrl: true, path: true) == .toggleDetailFocus,
            "Ctrl+Space toggles detail focus even in path mode")

        expect(route(CompletionKeyCode.c, text: "c", cmd: true) == .copyRaw, "Cmd+C copies raw")
        expect(route(CompletionKeyCode.s, text: "s", cmd: true) == .saveSnippet, "Cmd+S saves snippet")
        expect(route(CompletionKeyCode.o, text: "o", cmd: true) == .openURL, "Cmd+O opens URL")
        expect(route(CompletionKeyCode.r, text: "r", cmd: true) == .rescan, "Cmd+R rescans")
        expect(route(99, text: "x", cmd: true) == .passThroughAndDismiss, "other Cmd dismisses")
        expect(route(99, text: "x", ctrl: true) == .passThroughAndDismiss, "other Ctrl dismisses")

        expect(route(CompletionKeyCode.delete) == .deleteBackward, "Delete routes to deleteBackward")
        expect(route(0, text: "é") == .appendText("é"), "printable Unicode appends text")
        expect(route(0, text: "\u{F700}") == .passThrough, "PUA function key passes through")
    }

    private static func testPopupPositioning() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 460, height: 320)

        let topLeft = CompletionPopupPosition.frameForPopup(
            size: size, position: .topLeft, visibleFrame: visible, caretRect: nil)
        expect(topLeft == CGRect(x: 14, y: 900 - 14 - 320, width: 460, height: 320), "topLeft uses 14pt margin")

        let topRight = CompletionPopupPosition.frameForPopup(
            size: size, position: .topRight, visibleFrame: visible, caretRect: nil)
        expect(
            topRight == CGRect(x: 1440 - 14 - 460, y: 900 - 14 - 320, width: 460, height: 320),
            "topRight uses 14pt margin")

        let bottomLeft = CompletionPopupPosition.frameForPopup(
            size: size, position: .bottomLeft, visibleFrame: visible, caretRect: nil)
        expect(bottomLeft == CGRect(x: 14, y: 14, width: 460, height: 320), "bottomLeft uses 14pt margin")

        let bottomRight = CompletionPopupPosition.frameForPopup(
            size: size, position: .bottomRight, visibleFrame: visible, caretRect: nil)
        expect(
            bottomRight == CGRect(x: 1440 - 14 - 460, y: 14, width: 460, height: 320),
            "bottomRight uses 14pt margin")

        let center = CompletionPopupPosition.frameForPopup(
            size: size, position: .center, visibleFrame: visible, caretRect: nil)
        expect(center == CGRect(x: (1440 - 460) / 2, y: (900 - 320) / 2, width: 460, height: 320), "center frame")

        let bottomCenter = CompletionPopupPosition.frameForPopup(
            size: size, position: .bottomCenter, visibleFrame: visible, caretRect: nil)
        expect(bottomCenter == CGRect(x: (1440 - 460) / 2, y: 14, width: 460, height: 320), "bottomCenter frame")

        let highCaret = CGRect(x: 200, y: 700, width: 2, height: 18)
        let autoBelow = CompletionPopupPosition.frameForPopup(
            size: size, position: .auto, visibleFrame: visible, caretRect: highCaret)
        expect(autoBelow.maxY < highCaret.minY && autoBelow.minX == 200, "auto places below caret when space allows")

        let lowCaret = CGRect(x: 1300, y: 100, width: 2, height: 18)
        let autoFlip = CompletionPopupPosition.frameForPopup(
            size: size, position: .auto, visibleFrame: visible, caretRect: lowCaret)
        expect(autoFlip.minY > lowCaret.maxY, "auto flips above caret near bottom edge")
        expect(autoFlip.maxX == 1440 - 14, "auto clamps right edge inside visibleFrame")

        let autoFallback = CompletionPopupPosition.frameForPopup(
            size: size, position: .auto, visibleFrame: visible, caretRect: nil)
        expect(autoFallback == center, "auto falls back to center when caretRect is nil")

        let tinyScreen = CGRect(x: 100, y: 50, width: 300, height: 200)
        let clampedSize = CompletionPopupPosition.frameForPopup(
            size: size, position: .auto, visibleFrame: tinyScreen, caretRect: nil)
        expect(tinyScreen.contains(clampedSize), "oversized popup clamps cleanly inside visibleFrame")
    }

    private static func testAppearanceClamping() {
        let defaults = CompletionAppearance()
        let checked = defaults.clamped()
        expect(checked.value == defaults && checked.warnings.isEmpty, "default appearance has no warnings")

        let outOfRange = CompletionAppearance(
            material: .glass,
            solidTone: .light,
            fontSize: 42,
            fontColorHex: "#FF0000",
            rowPadding: -5,
            rowHeight: 12,
            badgePalette: .pastel,
            popupWidth: 999,
            detailWidth: 100
        )
        let clamped = outOfRange.clamped()
        expect(clamped.value.fontSize == 20, "fontSize clamps to 20")
        expect(clamped.value.rowPadding == 0, "rowPadding clamps to 0")
        expect(clamped.value.rowHeight == 24, "rowHeight clamps to 24")
        expect(clamped.value.popupWidth == 600, "popupWidth clamps to 600")
        expect(clamped.value.detailWidth == 180, "detailWidth clamps to 180")
        expect(clamped.value.fontColorHex == nil, "fontColorHex cleared under glass")
        expect(clamped.warnings.count == 6, "all 6 issues produce warnings")

        let solidWithColor = CompletionAppearance(material: .solid, fontColorHex: " #112233 ")
        let solidClamped = solidWithColor.clamped()
        expect(solidClamped.value.fontColorHex == "#112233", "solid keeps trimmed fontColorHex")
        expect(solidClamped.warnings.isEmpty, "solid with fontColorHex emits no warning")
    }

    private static func testCompletionItemsAndScopes() {
        let fixedDate = Date(timeIntervalSince1970: 1_767_225_600)
        let starters = CompletionItem.builtInStarterItems(
            now: fixedDate, uuid: { "00000000-0000-0000-0000-000000000001" }, clipboard: "clip-val")
        expect(starters.count == 5, "5 built-in starter items")
        expect(starters.map(\.key) == ["date", "now", "uuid", "paste", "shrug"], "starter keys match spec")
        expect(starters.allSatisfy { $0.source == .manual && $0.isRecordableInLearning }, "starters are manual")
        expect(starters[2].expansion == "00000000-0000-0000-0000-000000000001", "uuid closure used")
        expect(starters[3].expansion == "clip-val", "clipboard value used")
        expect(starters[4].expansion == #"¯\_(ツ)_/¯"#, "shrug expansion exact")

        let allScopes = CompletionItem.scopePickerItems(filter: "")
        expect(allScopes.count == CompletionSourceID.builtInScopes.count, "empty filter lists all built-in scopes")
        let gitPicker = CompletionItem.scopePickerItems(filter: "br")
        expect(gitPicker.first?.source == .branch, "branch prefix ranks first for br filter")
        let customPicker = CompletionItem.scopePickerItems(filter: "jir", customScopes: [.custom("jira")])
        expect(customPicker.contains { $0.source == .custom("jira") }, "custom scope appears in picker")

        let cheatKeys = Set(CompletionItem.cheatSheetItems.map(\.key))
        for required in ["@file", "@git", "@branch", "@tag", "@remote", "@npm", "@make", "@skill",
                         "@doc", "@user", "@app", "@url", "~/", "/", "./", "../", "@@"] {
            expect(cheatKeys.contains(required), "cheatSheet includes \(required)")
        }
        expect(
            CompletionItem.cheatSheetItems.allSatisfy { !$0.isRecordableInLearning },
            "cheatSheet excluded from learning")

        let pathItem = CompletionItem(
            id: "path:/tmp", source: .path, kind: .path, key: "/tmp", label: "/tmp", filePath: "/tmp")
        let sensitiveItem = CompletionItem(
            id: "sec:1", source: .manual, kind: .text, key: "tok", label: "tok", isSensitive: true)
        let urlItem = CompletionItem(
            id: "url:1", source: .url, kind: .url, key: "docs", label: "Docs", url: "https://example.com")
        expect(!pathItem.isRecordableInLearning, "@path items are never recordable in learning")
        expect(!sensitiveItem.isRecordableInLearning, "sensitive items are never recordable in learning")
        expect(urlItem.isRecordableInLearning && urlItem.isURL, "url items are recordable and flagged isURL")
        expect(CompletionCategory.allCases.map(\.rawValue) == [
            "recent", "files", "app", "manual", "skills", "git", "docs", "scripts"
        ], "categories match TabType order")
    }
}
