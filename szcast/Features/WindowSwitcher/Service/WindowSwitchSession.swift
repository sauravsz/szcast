import AppKit

@MainActor
@Observable
final class WindowSwitchSession {
    private(set) var snapshot: [WindowSwitchEntry] = []
    /// The rows the list reads: ranked once per query change, so one keystroke ranks once.
    private(set) var filtered: [WindowSwitchEntry] = []

    private var query = ""
    var activeQuery: String { query }
    weak var learning: BehaviorLearningStore?
    var contextProvider: (@MainActor () -> LearningContext?)?
    /// Live AX handles, so they are never observed and never outlive the show.
    @ObservationIgnored private var elements: [Int: WindowSwitchSweep.Element] = [:]
    /// Held only while rows are shown, so an app that quits takes its rows with it.
    @ObservationIgnored private var terminationToken: NotificationCenter.ObservationToken?

    func present(_ snapshot: WindowSwitchSweep.Snapshot) {
        self.snapshot = WindowSwitchOrder.sorted(snapshot.entries)
        elements = snapshot.elements
        observeTerminations()
        applyQuery()
    }

    func element(for handle: Int) -> WindowSwitchSweep.Element? { elements[handle] }

    func reset() {
        if let terminationToken {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationToken)
        }
        terminationToken = nil
        snapshot = []
        filtered = []
        elements = [:]
        query = ""
    }

    func filter(_ query: String) {
        self.query = query
        applyQuery()
    }

    func markMinimized(_ handle: Int) {
        guard let index = snapshot.firstIndex(where: { $0.handle == handle }) else { return }
        var entries = snapshot
        entries[index].isMinimized = true
        snapshot = WindowSwitchOrder.sorted(entries)
        applyQuery()
    }

    private func observeTerminations() {
        guard terminationToken == nil else { return }
        terminationToken = NSWorkspace.shared.notificationCenter.addObserver(
            of: NSWorkspace.shared, for: NSWorkspace.DidTerminateApplicationMessage.self
        ) { [weak self] in self?.removeWindows(of: $0.application.processIdentifier) }
    }

    private func removeWindows(of pid: pid_t) {
        let gone = Set(elements.compactMap { $0.value.app.processIdentifier == pid ? $0.key : nil })
        guard !gone.isEmpty else { return }
        for handle in gone { elements[handle] = nil }
        snapshot.removeAll { gone.contains($0.handle) }
        applyQuery()
    }

    private func applyQuery() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = WindowSwitchQuery.rank(snapshot, for: trimmed)
        guard !trimmed.isEmpty, let learning else {
            filtered = base
            return
        }
        let snap = learning.snapshot(for: .window)
        guard !snap.items.isEmpty else {
            filtered = base
            return
        }
        let ctx = contextProvider?()
        filtered = base.enumerated().sorted { lhs, rhs in
            let lBoost = AdaptiveRanker.boost(
                for: lhs.element.bundleID, query: trimmed, snapshot: snap, context: ctx).total
            let rBoost = AdaptiveRanker.boost(
                for: rhs.element.bundleID, query: trimmed, snapshot: snap, context: ctx).total
            let lScore = lBoost - Double(lhs.offset) * 160
            let rScore = rBoost - Double(rhs.offset) * 160
            return lScore != rScore ? lScore > rScore : lhs.offset < rhs.offset
        }.map(\.element)
    }
}
