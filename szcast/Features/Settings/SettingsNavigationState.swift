import Observation

/// Not on `AppCore`: one window's session, released in `windowWillClose` so history never survives.
@MainActor
@Observable
final class SettingsNavigationState {
    private var history: SettingsHistory
    private var requests = 0

    init(tab: SettingsTab) {
        history = SettingsHistory(current: tab)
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
    func select(_ tab: SettingsTab, revealing target: SettingsTarget? = nil, fromSearch: Bool = false) {
        history.select(tab)
        if !fromSearch {
            externalNavigationToken += 1
        }
        // Any navigation puts the previous pulse out, so a stale light can't outlive its pane.
        flashing = nil
        guard let target else { return }
        requests += 1
        scrollRequest = SettingsScrollRequest(target: target, token: requests)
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

    func goBack() { history.goBack() }
    func goForward() { history.goForward() }

    static func adjacentTab(from current: SettingsTab, delta: Int, in tabs: [SettingsTab]) -> SettingsTab? {
        guard !tabs.isEmpty else { return nil }
        guard let index = tabs.firstIndex(of: current) else { return tabs.first }
        let target = min(max(index + delta, 0), tabs.count - 1)
        return target == index ? nil : tabs[target]
    }
}
