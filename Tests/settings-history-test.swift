import Foundation

/// Compiles the shipped `SettingsHistory`, so a new pane can't change navigation.
@main
@MainActor
struct SettingsHistoryTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        startsEmpty()
        selectingPushes()
        reselectingIsNotANavigation()
        roundTrips()
        aNewBranchDiscardsTheOldOne()
        clampsAtBothEnds()
        sidebarCoversEveryPane()
        sidebarIdentityNamespacesAreDisjoint()
        catalogCoversEveryPane()
        catalogIdentitiesAreUnique()
        catalogFindsKnownRows()
        catalogRanksTitlesFirst()
        catalogAnchorsMatchTheirPane()
        dictationSectionRoutingAndUniqueCommandsAnchors()
        notetakerAndWindowCatalogRouting()
        slugRoutesPreserveSubTabsAndSections()
        revealingRecordsANewRequestEachTime()
        flashOutlivesThePaneThatLitIt()
        adjacentTabClampsAndSteps()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func startsEmpty() {
        let history = SettingsHistory(current: .general)
        expect(!history.canGoBack, "and has nowhere to go back to")
        expect(!history.canGoForward, "or forward to")
    }

    static func selectingPushes() {
        var history = SettingsHistory(current: .general)
        history.select(.clipboard)
        expect(history.current == .clipboard, "selecting shows the new pane")
        expect(history.canGoBack, "and leaves the old one behind us")
        expect(!history.canGoForward, "with nothing ahead")
    }

    /// Reselecting must not stack entries, or Back walks the same pane repeatedly.
    static func reselectingIsNotANavigation() {
        var history = SettingsHistory(current: .general)
        history.select(.general)
        expect(!history.canGoBack, "re-selecting the current pane pushes nothing")

        history.select(.backup)
        history.select(.backup)
        history.goBack()
        expect(history.current == .general, "and one Back still reaches the pane before it")
    }

    static func roundTrips() {
        var history = SettingsHistory(current: .general)
        history.select(.snippets)
        history.select(.emoji)

        history.goBack()
        expect(history.current == .snippets, "Back walks one entry at a time")
        expect(history.canGoForward, "and what we left becomes reachable again")

        history.goBack()
        expect(history.current == .general, "Back reaches the pane we opened on")

        history.goForward()
        history.goForward()
        expect(history.current == .emoji, "Forward retraces the same path")
        expect(!history.canGoForward, "and stops where we had got to")
    }

    static func aNewBranchDiscardsTheOldOne() {
        var history = SettingsHistory(current: .general)
        history.select(.snippets)
        history.select(.emoji)
        history.goBack()
        history.goBack()

        history.select(.about)
        expect(history.current == .about, "selecting after going back moves there")
        expect(!history.canGoForward, "and drops the branch we had backed out of")

        history.goBack()
        expect(history.current == .general, "while Back still reaches where we branched from")
    }

    static func clampsAtBothEnds() {
        var history = SettingsHistory(current: .general)
        history.goBack()
        expect(history.current == .general, "Back at the start is a no-op")
        history.goForward()
        expect(history.current == .general, "Forward with nothing ahead is a no-op")

        history.select(.about)
        history.goForward()
        expect(history.current == .about, "Forward at the tip is a no-op too")
    }

    // MARK: - Sidebar taxonomy
    static func sidebarCoversEveryPane() {
        expect(SettingsTab.sidebarTabs == [
            .general, .appearance, .coreFeatures, .dictationAndAI, .extensions, .snippets,
            .extendedFeatures, .backup, .changelog, .about
        ], "flat sidebar follows the intended order")
        expect(SettingsTab.coreFeatureTabs == [
            .applications, .clipboard, .commands, .emoji, .fileSearch,
            .notes, .quicklinks, .windowManagement
        ], "core features follow the intended order")
        let sidebarSet = Set(SettingsTab.sidebarTabs)
        expect(sidebarSet.count == SettingsTab.sidebarTabs.count, "no duplicate sidebar rows")
        for tab in SettingsTab.allCases {
            expect(sidebarSet.contains(tab.sidebarTab), "\(tab.title) maps to a sidebar row")
        }
        let grouped = [.general, .appearance, .dictationAndAI, .extensions, .snippets, .backup, .changelog, .about]
            + SettingsTab.coreFeatureTabs
            + SettingsTab.extendedFeatureTabs
        let standalone = SettingsTab.allCases.filter { $0.commandSection == nil && $0 != .coreFeatures }
        expect(Set(grouped) == Set(standalone), "every standalone pane belongs to the sidebar or a tabbed group")
        expect(grouped.count == standalone.count, "no pane appears in two groups")
        expect(SettingsTab(slug: "core-features") == .coreFeatures, "core-features slug resolves")

        let coreNavigation = SettingsNavigationState(tab: .coreFeatures)
        expect(coreNavigation.tab == .applications, "opening Core Features lands on Applications initially")
        coreNavigation.select(.clipboard)
        coreNavigation.select(.general)
        coreNavigation.select(.coreFeatures)
        expect(coreNavigation.tab == .clipboard, "returning to Core Features remembers the last tab")
        coreNavigation.goBack()
        coreNavigation.goBack()
        expect(coreNavigation.tab == .clipboard, "Back returns to the concrete Core Features tab")
        coreNavigation.select(.general)
        coreNavigation.select(.coreFeatures)
        expect(coreNavigation.tab == .clipboard, "Back preserves lastCoreFeatureTab")

        let routes: [(SettingsTab, SettingsAnchor)] = [
            (.appleShortcuts, .appleShortcutsAppleShortcuts), (.systemActions, .systemActionsSystemActions),
            (.systemSettings, .systemSettingsSystemSettings)
        ]
        for (legacy, anchor) in routes {
            let navigation = SettingsNavigationState(tab: legacy)
            expect(navigation.tab == .commands, "old URLs open Commands")
            expect(navigation.tab.sidebarTab == .coreFeatures, "Commands belongs to Core Features")
            expect(navigation.scrollRequest?.target == .section(anchor), "old URLs reveal their subsection")
            navigation.select(.general)
            navigation.select(legacy, revealing: .row(anchor, "Example"))
            expect(navigation.tab == .commands && navigation.scrollRequest?.target == .row(anchor, "Example"),
                   "launcher jumps preserve the specific command")
        }
    }

    static func sidebarIdentityNamespacesAreDisjoint() {
        let tabs = Set(SettingsTab.allCases.map { AnyHashable($0.id) })
        expect(tabs.count == SettingsTab.allCases.count, "every pane's identity is its own")
        expect(
            Set(SettingsTab.coreFeatureTabs).isDisjoint(with: Set(SettingsTab.extendedFeatureTabs)),
            "Core and Extended tabs do not overlap")
    }

    // MARK: - Search catalog
    // A `Form` can't be asked what rows it holds, so the catalog is hand-written and can drift.

    static func catalogCoversEveryPane() {
        let covered = Set(SettingsSearchCatalog.entries.map(\.tab))
        expect(
            covered == Set(SettingsTab.allCases.filter { $0.commandSection == nil }),
            "every pane is reachable from Settings search")
    }

    /// The results `List` is keyed by `id`; a duplicate would make two rows select as one.
    static func catalogIdentitiesAreUnique() {
        let ids = SettingsSearchCatalog.entries.map(\.id)
        expect(Set(ids).count == ids.count, "no two catalog entries share an identity")
    }

    static func catalogFindsKnownRows() {
        let cases: [(String, SettingsTab)] = [
            ("hyper", .general),
            ("caps lock", .general),
            ("launch at login", .general),
            ("deeplinks", .general),
            ("popup", .completion),
            ("fallbacks", .general),
            ("navigation", .general),
            ("accessibility", .general),
            ("theme preset", .appearance),
            ("launch szcast", .general),
            ("paste history", .clipboard),
            ("window manage", .windowManagement),
            ("skin tone", .emoji),
            ("quick ai", .dictationAndAI),
            ("shortcut", .dictationAndAI),
            ("shortcuts", .dictationAndAI),
            ("apple shortcuts", .commands),
            ("system actions", .commands),
            ("system settings", .commands),
            ("ignore patterns", .fileSearch)
        ]
        for (query, tab) in cases {
            let found = SettingsSearchCatalog.results(for: query).first
            expect(found?.tab == tab, "“\(query)” lands on \(tab.title)")
        }
        let shortcutFirst = SettingsSearchCatalog.results(for: "shortcut").first
        expect(
            shortcutFirst?.tab == .dictationAndAI && shortcutFirst?.title == "Shortcut",
            "“shortcut” ranks Dictation & AI › Shortcut first")
        let shortcutsResults = SettingsSearchCatalog.results(for: "shortcuts")
        expect(
            shortcutsResults.first?.tab == .dictationAndAI && shortcutsResults.first?.title == "Shortcut"
                && shortcutsResults.contains(where: { $0.anchor == .appleShortcutsAppleShortcuts }),
            "“shortcuts” ranks Dictation & AI › Shortcut first while keeping Apple Shortcuts")
        let retired = Set([
            "Automatically check for updates", "Auto-switch input source", "Number format",
            "Enable Flight Tracker", "Enable navigation", "Show Apple menu items", "Suggested Shortcuts"
        ])
        expect(!SettingsSearchCatalog.entries.contains { retired.contains($0.title) }, "retired controls are gone")
        expect(SettingsSearchCatalog.entries.filter { $0.tab == .fileSearch }.compactMap(\.anchor)
               == [.fileSearchCommands, .fileSearchIgnorePatterns], "File Search exposes only commands and ignore patterns")
        expect(SettingsSearchCatalog.results(for: "deeplinks").first?.anchor == .generalPermissions,
               "deeplinks lead to Permissions")
    }

    /// The anchor carries the pane, so a row filed under the wrong one cannot be written.
    static func catalogAnchorsMatchTheirPane() {
        for entry in SettingsSearchCatalog.entries {
            guard let anchor = entry.anchor else { continue }
            expect(anchor.tab == entry.tab, "“\(entry.title)” is filed under its anchor's pane")
        }
        let panes = SettingsSearchCatalog.entries.filter { $0.anchor == nil }.map(\.tab)
        expect(Set(panes).count == panes.count, "and each pane is listed as a result exactly once")
    }

    /// A term found in the title has to beat the same term found only in a breadcrumb.
    static func catalogRanksTitlesFirst() {
        let results = SettingsSearchCatalog.results(for: "extensions")
        expect(results.first?.tab == .extensions, "“extensions” opens on its own pane")
        expect(
            SettingsSearchCatalog.results(for: "nothing here matches at all").isEmpty,
            "and an unmatched query returns nothing")
    }

    // MARK: - Revealing a section

    /// Picking the same result twice has to scroll and pulse again, not compare equal and do nothing.
    static func revealingRecordsANewRequestEachTime() {
        let navigation = SettingsNavigationState(tab: .general)
        expect(navigation.scrollRequest == nil, "a fresh window has nothing to reveal")

        navigation.select(.clipboard)
        expect(navigation.scrollRequest == nil, "and a plain pane selection asks for no scroll")

        navigation.select(.general, revealing: .section(.generalHyperKey))
        let first = navigation.scrollRequest
        expect(first?.target == .section(.generalHyperKey), "a result records what it wants revealed")
        expect(navigation.tab == .general, "and navigates to that section's pane")

        navigation.select(.general, revealing: .section(.generalHyperKey))
        expect(navigation.scrollRequest != first, "asking twice is two distinct requests")

        // A stale request must not clear the one that replaced it.
        if let first { navigation.clear(first) }
        expect(navigation.scrollRequest != nil, "clearing a superseded request is a no-op")
        if let live = navigation.scrollRequest { navigation.clear(live) }
        expect(navigation.scrollRequest == nil, "clearing the live one releases it")
    }

    /// The pulse outlives the pane that started it, and only its own owner may put it out.
    static func flashOutlivesThePaneThatLitIt() {
        let navigation = SettingsNavigationState(tab: .general)
        navigation.select(.clipboard, revealing: .row(.clipboardHistory, "Keep history for"))
        navigation.beginFlash(.row(.clipboardHistory, "Keep history for"))
        expect(navigation.flashing == .row(.clipboardHistory, "Keep history for"), "the revealed row is lit")

        navigation.endFlash(.section(.generalHyperKey))
        expect(navigation.flashing != nil, "another target can't put it out")
        navigation.endFlash(.row(.clipboardHistory, "Keep history for"))
        expect(navigation.flashing == nil, "its own owner can")

        // A jump that lands elsewhere must not leave the old light burning behind it.
        navigation.beginFlash(.row(.clipboardHistory, "Keep history for"))
        navigation.select(.general)
        expect(navigation.flashing == nil, "navigating away clears a stale pulse")
    }

    static func adjacentTabClampsAndSteps() {
        let tabs: [SettingsTab] = [.dictationAndAI, .general, .appearance, .about]
        expect(
            SettingsNavigationState.adjacentTab(from: .appearance, delta: -1, in: tabs) == .general,
            "Cmd+1 moves upward from the third tab to the second")
        expect(
            SettingsNavigationState.adjacentTab(from: .appearance, delta: 1, in: tabs) == .about,
            "Cmd+2 moves downward from the third tab to the fourth")
        expect(
            SettingsNavigationState.adjacentTab(from: .dictationAndAI, delta: -1, in: tabs) == nil,
            "Cmd+1 clamps at the top tab")
        expect(
            SettingsNavigationState.adjacentTab(from: .about, delta: 1, in: tabs) == nil,
            "Cmd+2 clamps at the bottom tab")
        expect(
            SettingsNavigationState.adjacentTab(from: .backup, delta: 1, in: tabs) == .dictationAndAI,
            "stepping from an unlisted tab lands on the first visible tab")
        expect(
            SettingsNavigationState.adjacentTab(from: .dictationAndAI, delta: 1, in: []) == nil,
            "empty visible tab list returns nil")
    }

    // MARK: - Sub-tab & anchor routing

    static func dictationSectionRoutingAndUniqueCommandsAnchors() {
        // Distinct identity for sections sharing the visible title "Commands" inside Dictation & AI.
        expect(SettingsAnchor.aiCommands != SettingsAnchor.dictationCommands,
               "Quick AI Commands anchor is distinct from Dictation Commands")
        expect(SettingsAnchor.dictationCommands != SettingsAnchor.notetakerCommands,
               "Dictation Commands anchor is distinct from Notetaker Commands")
        expect(SettingsAnchor.aiCommands != SettingsAnchor.notetakerCommands,
               "Quick AI Commands anchor is distinct from Notetaker Commands")

        // First-open routing for every Dictation & AI sub-tab (no scrollRequest needed for browser/dashboard views).
        for section in DictationSettingsSection.allCases {
            let fresh = SettingsNavigationState(tab: .dictationAndAI, dictationSection: section)
            expect(fresh.tab == .dictationAndAI, "fresh open targets Dictation & AI for \(section.title)")
            expect(fresh.dictationSection == section, "fresh open lands directly on \(section.title)")
            expect(fresh.scrollRequest == nil, "plain sub-tab open does not force a section scroll")
            expect(!fresh.canGoBack, "fresh open does not stack duplicate history entries")
        }

        // Repeat navigation switches between Insights <-> Notetaker without stacking history.
        let nav = SettingsNavigationState(tab: .dictationAndAI, dictationSection: .notetaker)
        expect(nav.dictationSection == .notetaker, "Open Notetaker fresh open lands on Notetaker")
        nav.select(.dictationAndAI, dictationSection: .insights)
        expect(nav.dictationSection == .insights, "repeat navigation switches to Insights")
        expect(!nav.canGoBack, "sub-tab switch inside Dictation & AI does not push duplicate history")
        nav.select(.dictationAndAI, dictationSection: .notetaker)
        expect(nav.dictationSection == .notetaker, "repeat navigation switches back to Notetaker")

        // User clicking a different Dictation sub-tab clears an in-flight Dictation scrollRequest.
        nav.select(.dictationAndAI, revealing: .section(.notetakerCommands))
        expect(nav.dictationSection == .notetaker, "notetakerCommands switches to Notetaker")
        expect(nav.scrollRequest != nil, "notetakerCommands emits scrollRequest")
        nav.selectDictationSection(.quickAI)
        expect(nav.dictationSection == .quickAI, "manual sub-tab selection updates dictationSection")
        expect(nav.scrollRequest == nil, "manual sub-tab selection clears stale dictation scrollRequest")

        // All three "Commands" anchors route to their own sub-tab.
        let commandAnchors: [(SettingsAnchor, DictationSettingsSection)] = [
            (.aiCommands, .quickAI),
            (.dictationCommands, .general),
            (.notetakerCommands, .notetaker)
        ]
        for (anchor, expected) in commandAnchors {
            let fresh = SettingsNavigationState(tab: .dictationAndAI, revealing: .section(anchor))
            expect(fresh.dictationSection == expected, "\(anchor.title) opens \(expected.title)")
            expect(fresh.scrollRequest?.target == .section(anchor), "scrollRequest preserves \(expected.title) anchor")
            expect(!fresh.canGoBack, "fresh open with target does not double-push history")
        }

        // Every Dictation & AI catalog entry with an anchor resolves to a valid sub-tab.
        for entry in SettingsSearchCatalog.entries where entry.tab == .dictationAndAI {
            guard let target = entry.target else { continue }
            expect(SettingsNavigationState.dictationSection(for: target) != nil,
                   "Dictation catalog entry “\(entry.title)” resolves to a sub-tab")
        }

        // Specific row splits on shared `.dictationOutput`.
        expect(SettingsNavigationState.dictationSection(for: .row(.dictationOutput, "Input device")) == .general,
               "Input device routes to General")
        expect(SettingsNavigationState.dictationSection(for: .row(.dictationOutput, "Media during dictation")) == .general,
               "Media during dictation routes to General")
        expect(SettingsNavigationState.dictationSection(for: .row(.dictationOutput, "Cleanup mode")) == .general,
               "Cleanup mode routes to General")
        expect(SettingsNavigationState.dictationSection(for: .row(.dictationOutput, "Audio archive retention")) == .history,
               "Audio archive retention routes to History")
        expect(SettingsNavigationState.dictationSection(for: .row(.dictationOutput, "Self-Learning Dictionary")) == .vocabulary,
               "Self-Learning Dictionary routes to Vocabulary")

        // Breadcrumbs disambiguate duplicate "Commands" titles.
        let notetakerCommands = SettingsSearchCatalog.entries.first { $0.anchor == .notetakerCommands }
        expect(notetakerCommands?.breadcrumb == "Dictation & AI › Notetaker › Commands",
               "Notetaker Commands breadcrumb includes sub-tab")
        let aiCommands = SettingsSearchCatalog.entries.first { $0.anchor == .aiCommands }
        expect(aiCommands?.breadcrumb == "Dictation & AI › Quick AI › Commands",
               "Quick AI Commands breadcrumb includes sub-tab")
    }

    static func notetakerAndWindowCatalogRouting() {
        let enableNotetaker = SettingsSearchCatalog.results(for: "enable notetaker").first
        expect(enableNotetaker?.anchor == .notetakerNotetaker,
               "“enable notetaker” is indexed and lands on Notetaker")
        let autoDetect = SettingsSearchCatalog.results(for: "automatically detect calls").first
        expect(autoDetect?.anchor == .notetakerDetection,
               "“automatically detect calls” lands on Meeting Detection")
        let captureAudio = SettingsSearchCatalog.results(for: "capture system audio").first
        expect(captureAudio?.anchor == .notetakerRecording,
               "“capture system audio” lands on Recording & Audio")
        let synthesis = SettingsSearchCatalog.results(for: "summary synthesis style").first
        expect(synthesis?.anchor == .notetakerAI,
               "“summary synthesis style” lands on Notetaker AI")
        let importEntry = SettingsSearchCatalog.results(for: "import transcripts").first
        expect(importEntry?.anchor == .notetakerImport,
               "“import transcripts” lands on Import & CLI")

        let windowCommands = SettingsSearchCatalog.entries.first { $0.title == "Window commands" }
        expect(windowCommands?.anchor == .windowManagementCommands,
               "Window commands points to Shortcuts & Sizes anchor")

        let autofillEntry = SettingsSearchCatalog.entries.first { $0.title == "Autofill Provider" }
        expect(autofillEntry?.keywords.contains("cmd shift l") == false,
               "Autofill Provider removes stale cmd shift l keyword")

        // All Core Features and Extended Features tabs open cleanly on fresh and repeat navigation.
        for tab in SettingsTab.coreFeatureTabs {
            let fresh = SettingsNavigationState(tab: tab)
            expect(fresh.tab == tab && fresh.tab.sidebarTab == .coreFeatures,
                   "Core tab \(tab.title) opens directly under Core Features")
        }
        for tab in SettingsTab.extendedFeatureTabs {
            let fresh = SettingsNavigationState(tab: tab)
            expect(fresh.tab == tab && fresh.tab.sidebarTab == .extendedFeatures,
                   "Extended tab \(tab.title) opens directly under Extended Features")
        }
    }

    static func slugRoutesPreserveSubTabsAndSections() {
        for tab in SettingsTab.allCases {
            let route = SettingsTab.route(forSlug: tab.slug)
            expect(route?.tab == tab, "canonical slug \(tab.slug) resolves to \(tab.title)")
        }
        expect(SettingsTab.route(forSlug: "fallbacks")?.target == .section(.generalFallbacks),
               "fallbacks slug reveals Fallbacks section")
        expect(SettingsTab.route(forSlug: "navigation")?.target == .section(.generalNavigation),
               "navigation slug reveals Navigation section")
        expect(SettingsTab.route(forSlug: "permissions")?.target == .section(.generalPermissions),
               "permissions slug reveals Permissions section")
        expect(SettingsTab.route(forSlug: "ai")?.dictationSection == .quickAI,
               "ai slug opens Quick AI sub-tab")
        expect(SettingsTab.route(forSlug: "dictation")?.dictationSection == .general,
               "dictation slug opens General sub-tab")
        expect(SettingsTab.route(forSlug: "model-library")?.dictationSection == .modelLibrary,
               "model-library slug opens Model Library sub-tab")
        expect(SettingsTab.route(forSlug: "quick-actions")?.dictationSection == .quickActions,
               "quick-actions slug opens Quick Actions sub-tab")
        expect(SettingsTab.route(forSlug: "notetaker")?.dictationSection == .notetaker,
               "notetaker slug opens Notetaker sub-tab")
        expect(SettingsTab.route(forSlug: "nope") == nil,
               "unknown slug returns nil")
    }
}
