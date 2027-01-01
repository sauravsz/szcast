import Observation

/// Not on `AppCore`: one window's session, released in `windowWillClose` so history never survives.
@MainActor
@Observable
final class SettingsNavigationState {
    private var history: SettingsHistory
    private var requests = 0
    private(set) var lastCoreFeatureTab: SettingsTab = .applications
    /// Durable sub-tab selection inside `Dictation & AI`, so first-open jumps never race view mounting.
    private(set) var dictationSection: DictationSettingsSection = .insights

    init(
        tab: SettingsTab,
        revealing requested: SettingsTarget? = nil,
        dictationSection: DictationSettingsSection? = nil
    ) {
        let target = requested ?? tab.commandSection.map(SettingsTarget.section)
        let rawDestination = target?.tab ?? tab
        let destination = rawDestination == .coreFeatures ? .applications : rawDestination
        if SettingsTab.coreFeatureTabs.contains(destination) {
            lastCoreFeatureTab = destination
        }
        history = SettingsHistory(current: destination)
        if let dictationSection {
            self.dictationSection = dictationSection
        } else if let target, let section = Self.dictationSection(for: target) {
            self.dictationSection = section
        }
        if let target {
            requests += 1
            scrollRequest = SettingsScrollRequest(target: target, token: requests)
        }
    }

    var tab: SettingsTab { history.current }
    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    /// Set by a search result, consumed by the pane that scrolls to it.
    private(set) var scrollRequest: SettingsScrollRequest?
    /// The section lit right now. One source for the whole window, so a pane swap can't lose it.
    private(set) var flashing: SettingsTarget?
    /// Incremented on non-search navigation so the sidebar clears an active search filter.
    private(set) var externalNavigationToken = 0

    /// A search result navigates and asks the pane to reveal one section; a sidebar row just navigates.
    func select(
        _ tab: SettingsTab,
        revealing requested: SettingsTarget? = nil,
        dictationSection: DictationSettingsSection? = nil,
        fromSearch: Bool = false
    ) {
        let target = requested ?? tab.commandSection.map(SettingsTarget.section)
        let rawDestination = target?.tab ?? tab
        let destination = rawDestination == .coreFeatures ? lastCoreFeatureTab : rawDestination
        if SettingsTab.coreFeatureTabs.contains(destination) {
            lastCoreFeatureTab = destination
        }
        history.select(destination)
        if let dictationSection {
            self.dictationSection = dictationSection
        } else if let target, let section = Self.dictationSection(for: target) {
            self.dictationSection = section
        }
        if !fromSearch {
            externalNavigationToken += 1
        }
        // Any navigation puts the previous pulse out, so a stale light can't outlive its pane.
        flashing = nil
        guard let target else {
            scrollRequest = nil
            return
        }
        requests += 1
        scrollRequest = SettingsScrollRequest(target: target, token: requests)
    }

    func selectDictationSection(_ section: DictationSettingsSection) {
        guard dictationSection != section else { return }
        dictationSection = section
        if scrollRequest?.target.tab == .dictationAndAI {
            scrollRequest = nil
            flashing = nil
        }
    }

    static func dictationSection(for target: SettingsTarget) -> DictationSettingsSection? {
        let anchor = target.anchor
        guard anchor.tab == .dictationAndAI else { return nil }
        if let section = anchor.dictationSection { return section }
        if anchor == .dictationOutput {
            if case .row(_, let title) = target {
                switch title {
                case "Input device", "Media during dictation", "Cleanup mode":
                    return .general
                case "Audio archive retention":
                    return .history
                default:
                    return .vocabulary
                }
            }
            return .general
        }
        return nil
    }

    func beginFlash(_ target: SettingsTarget) {
        flashing = target
    }

    /// Ends the pulse, unless a later jump has already lit something else.
    func endFlash(_ target: SettingsTarget) {
        guard flashing == target else { return }
        flashing = nil
    }

    /// Released only once the pulse is over: it keys the pane's task, so clearing it early would
    /// cancel the very task doing the revealing.
    func clear(_ request: SettingsScrollRequest) {
        guard scrollRequest == request else { return }
        scrollRequest = nil
    }

    func goBack() {
        history.goBack()
        rememberCoreTabIfNeeded()
    }

    func goForward() {
        history.goForward()
        rememberCoreTabIfNeeded()
    }

    private func rememberCoreTabIfNeeded() {
        if SettingsTab.coreFeatureTabs.contains(history.current) {
            lastCoreFeatureTab = history.current
        }
    }

    static func adjacentTab(from current: SettingsTab, delta: Int, in tabs: [SettingsTab]) -> SettingsTab? {
        guard !tabs.isEmpty else { return nil }
        guard let index = tabs.firstIndex(of: current) else { return tabs.first }
        let target = min(max(index + delta, 0), tabs.count - 1)
        return target == index ? nil : tabs[target]
    }
}
