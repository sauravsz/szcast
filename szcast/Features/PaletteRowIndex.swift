import Foundation

/// What a flat selection index resolves to. Section headers aren't selectable and take no index.
enum PaletteRow: Equatable {
    case calculator
    case element(section: Int, offset: Int)
}

/// A screen's visible row order: the calculator card at index 0 when present, then each section.
struct PaletteRowIndex: Equatable {
    let hasCalculator: Bool
    let sectionCounts: [Int]

    init(hasCalculator: Bool = false, sectionCounts: [Int]) {
        self.hasCalculator = hasCalculator
        self.sectionCounts = sectionCounts
    }

    var count: Int { (hasCalculator ? 1 : 0) + sectionCounts.reduce(0, +) }

    func clamped(_ selection: Int) -> Int {
        count == 0 ? 0 : min(max(selection, 0), count - 1)
    }

    func row(at index: Int) -> PaletteRow? {
        guard index >= 0, index < count else { return nil }
        if hasCalculator, index == 0 { return .calculator }
        var offset = hasCalculator ? index - 1 : index
        for (section, sectionCount) in sectionCounts.enumerated() {
            if offset < sectionCount { return .element(section: section, offset: offset) }
            offset -= sectionCount
        }
        return nil
    }

    /// The inverse of `row(at:)` — where a screen puts the highlight after its own list moves.
    func index(section: Int, offset: Int) -> Int? {
        guard sectionCounts.indices.contains(section), offset >= 0,
            offset < sectionCounts[section]
        else { return nil }
        let preceding = sectionCounts[..<section].reduce(0, +)
        return (hasCalculator ? 1 : 0) + preceding + offset
    }
}

/// Binds an action or menu item to the visible snapshot that produced it.
struct ActivationStamp: Equatable, Hashable, Sendable {
    let snapshotGeneration: UInt64
    let query: String
    let filter: String
    let rowID: String
}

/// Immutable visible row snapshot used to validate stamps and reconcile selection.
struct PaletteSnapshot: Equatable, Sendable {
    let generation: UInt64
    let mode: String
    let query: String
    let filter: String
    let rowIDs: [String]

    init(
        generation: UInt64 = 0,
        mode: String = "",
        query: String = "",
        filter: String = "",
        rowIDs: [String] = []
    ) {
        self.generation = generation
        self.mode = mode
        self.query = query
        self.filter = filter
        self.rowIDs = rowIDs
    }

    func rowID(at index: Int) -> String? {
        rowIDs.indices.contains(index) ? rowIDs[index] : nil
    }

    func index(ofRowID rowID: String) -> Int? {
        rowIDs.firstIndex(of: rowID)
    }

    func stamp(at index: Int) -> ActivationStamp? {
        guard let rowID = rowID(at: index) else { return nil }
        return ActivationStamp(
            snapshotGeneration: generation,
            query: query,
            filter: filter,
            rowID: rowID)
    }

    func stamp(forRowID rowID: String) -> ActivationStamp? {
        guard rowIDs.contains(rowID) else { return nil }
        return ActivationStamp(
            snapshotGeneration: generation,
            query: query,
            filter: filter,
            rowID: rowID)
    }

    /// Rejects stale stamps on generation, query, filter, or missing row ID without index fallback.
    func validatedIndex(for stamp: ActivationStamp) -> Int? {
        guard stamp.snapshotGeneration == generation,
            stamp.query == query,
            stamp.filter == filter
        else { return nil }
        return rowIDs.firstIndex(of: stamp.rowID)
    }

    func isValid(_ stamp: ActivationStamp) -> Bool {
        validatedIndex(for: stamp) != nil
    }
}

struct PaletteSnapshotResolution: Equatable, Sendable {
    let snapshot: PaletteSnapshot
    let selectedIndex: Int
    let selectedRowID: String?
    let preservedSelection: Bool
    let generationChanged: Bool
}

/// Tracks snapshot generations and reconciles selection when rows reorder or disappear.
struct PaletteSnapshotTracker: Equatable, Sendable {
    private(set) var current: PaletteSnapshot
    private(set) var selectedRowID: String?

    init(current: PaletteSnapshot = PaletteSnapshot(), selectedRowID: String? = nil) {
        self.current = current
        self.selectedRowID = selectedRowID
    }

    func preview(
        mode: String = "",
        query: String,
        filter: String = "",
        rowIDs: [String],
        currentSelection: Int,
        landingSelection: Int = 0,
        forceLanding: Bool = false
    ) -> PaletteSnapshotResolution {
        let sameContext = mode == current.mode && query == current.query && filter == current.filter
        let snapshotChanged = !sameContext || rowIDs != current.rowIDs
        let nextGeneration = snapshotChanged ? (current.generation &+ 1) : current.generation
        let nextSnapshot = PaletteSnapshot(
            generation: nextGeneration,
            mode: mode,
            query: query,
            filter: filter,
            rowIDs: rowIDs)

        guard !rowIDs.isEmpty else {
            return PaletteSnapshotResolution(
                snapshot: nextSnapshot,
                selectedIndex: 0,
                selectedRowID: nil,
                preservedSelection: false,
                generationChanged: snapshotChanged)
        }

        let clampedLanding = min(max(landingSelection, 0), rowIDs.count - 1)
        let clampedCurrent = min(max(currentSelection, 0), rowIDs.count - 1)

        if forceLanding || !sameContext {
            return PaletteSnapshotResolution(
                snapshot: nextSnapshot,
                selectedIndex: clampedLanding,
                selectedRowID: rowIDs[clampedLanding],
                preservedSelection: false,
                generationChanged: snapshotChanged)
        }

        if !snapshotChanged {
            let id = rowIDs[clampedCurrent]
            return PaletteSnapshotResolution(
                snapshot: nextSnapshot,
                selectedIndex: clampedCurrent,
                selectedRowID: id,
                preservedSelection: selectedRowID == id,
                generationChanged: false)
        }

        if let previousID = selectedRowID, let survivedIndex = rowIDs.firstIndex(of: previousID) {
            return PaletteSnapshotResolution(
                snapshot: nextSnapshot,
                selectedIndex: survivedIndex,
                selectedRowID: previousID,
                preservedSelection: true,
                generationChanged: true)
        }

        return PaletteSnapshotResolution(
            snapshot: nextSnapshot,
            selectedIndex: clampedLanding,
            selectedRowID: rowIDs[clampedLanding],
            preservedSelection: false,
            generationChanged: true)
    }

    @discardableResult
    mutating func reconcile(
        mode: String = "",
        query: String,
        filter: String = "",
        rowIDs: [String],
        currentSelection: Int,
        landingSelection: Int = 0,
        forceLanding: Bool = false
    ) -> PaletteSnapshotResolution {
        let resolution = preview(
            mode: mode,
            query: query,
            filter: filter,
            rowIDs: rowIDs,
            currentSelection: currentSelection,
            landingSelection: landingSelection,
            forceLanding: forceLanding)
        current = resolution.snapshot
        selectedRowID = resolution.selectedRowID
        return resolution
    }

    mutating func noteSelection(index: Int) {
        selectedRowID = current.rowID(at: index)
    }

    mutating func commitSelection(
        index: Int,
        mode: String = "",
        query: String,
        filter: String = "",
        rowIDs: [String]
    ) {
        let changed = mode != current.mode || query != current.query
            || filter != current.filter || rowIDs != current.rowIDs
        let nextGeneration = changed ? (current.generation &+ 1) : current.generation
        current = PaletteSnapshot(
            generation: nextGeneration,
            mode: mode,
            query: query,
            filter: filter,
            rowIDs: rowIDs)
        selectedRowID = current.rowID(at: index)
    }
}
