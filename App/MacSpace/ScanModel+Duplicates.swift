import Foundation
import MacSpaceCore
import Synchronization

/// The duplicates search's state on screen (#42).
enum DuplicatesState: Equatable {
    /// Not run for the shown tree.
    case idle
    /// Reading files.
    case searching(DuplicateProgress)
    /// Its result, cancelled or not.
    case found(DuplicateSearch)
}

/// The on-demand duplicates search (#42): it reads the candidates the store hands over, off the
/// main actor and outside the store's, and its groups go to the Trash through the usual sheet with
/// the store's guard keeping one copy of each.
extension ScanModel {
    /// A search may start: a finished scan is shown and nothing is replacing it.
    var canSearchDuplicates: Bool {
        store != nil && hasScan && !isScanning && scanSettled && update == nil && shownSnapshotDate == nil
    }

    /// Starts a search over the shown tree, replacing any earlier result.
    func startDuplicateSearch() {
        guard let store, canSearchDuplicates else { return }
        duplicateTask?.cancel()
        duplicateSearchNumber += 1
        let number = duplicateSearchNumber
        duplicateTicks = [:]
        duplicates = .searching(DuplicateProgress(done: 0, total: 0))
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let throttle = ProgressThrottle(interval: .milliseconds(100)) { [weak self] progress in
            Task { @MainActor in
                guard let self, number == self.duplicateSearchNumber, case .searching = self.duplicates else { return }
                self.duplicates = .searching(progress)
            }
        }
        duplicateTask = Task { [weak self] in
            let candidates = await store.duplicateCandidates()
            let search = Task.detached(priority: .utility) {
                await DuplicateFinder.find(candidates, home: home, reader: SystemFileContentReader()) {
                    throttle.offer($0)
                }
            }
            // Cancelling this task cancels the detached search, which then returns what it confirmed.
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard let self, store === self.store, number == self.duplicateSearchNumber else { return }
            self.duplicates = .found(found)
            self.duplicateTask = nil
        }
    }

    /// "Interrompi": the search stops and shows what it confirmed so far.
    func cancelDuplicateSearch() {
        duplicateTask?.cancel()
    }

    /// Forgets the search and its result: the shown tree is being replaced, so its copies' nodes
    /// would name nodes of another tree.
    func resetDuplicates() {
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateSearchNumber += 1
        if duplicates != .idle { duplicates = .idle }
        if !duplicateTicks.isEmpty { duplicateTicks = [:] }
        // A pending move of copies goes with them: its sheet closes (and its groups with it).
        if pendingDuplicateGroups != nil { pendingTrash = nil }
        pendingDuplicateGroups = nil
    }

    /// After a move to the Trash: what moved leaves its group (a group left with one copy goes).
    func dropTrashedDuplicates(_ moved: Set<NodeID>) {
        guard case let .found(search) = duplicates else { return }
        for id in moved { duplicateTicks[id] = nil }
        let remaining = search.removing(moved)
        if remaining != search { duplicates = .found(remaining) }
    }

    // MARK: Ticks

    /// The user's tick, else the group's preselection.
    func isTicked(_ copy: DuplicateCopy, in group: DuplicateGroup) -> Bool {
        duplicateTicks[copy.node] ?? group.preselected(copy)
    }

    /// Whether `copy` may be ticked: always untickable, and tickable unless it is the last copy of
    /// its group still unticked (one copy always stays).
    func canToggle(_ copy: DuplicateCopy, in group: DuplicateGroup) -> Bool {
        isTicked(copy, in: group) || group.copies.contains { $0.node != copy.node && !isTicked($0, in: group) }
    }

    func setTicked(_ copy: DuplicateCopy, in group: DuplicateGroup, _ ticked: Bool) {
        guard !ticked || canToggle(copy, in: group) else { return }
        duplicateTicks[copy.node] = ticked
    }

    /// The ticked copies of every group, in the section's order.
    func tickedDuplicates(_ search: DuplicateSearch) -> [DuplicateCopy] {
        search.groups.flatMap { group in group.copies.filter { isTicked($0, in: group) } }
    }

    /// The footer checkbox's state (#45), over every copy of every group, hidden ones included. It is
    /// never `.all`: one copy of each group always stays.
    func bulkTickState(of search: DuplicateSearch) -> BulkTick.State {
        let copies = search.groups.reduce(0) { $0 + $1.copies.count }
        return BulkTick.state(ticked: tickedDuplicates(search).count, of: copies)
    }

    /// What a click on the footer checkbox does.
    func bulkTickAction(of search: DuplicateSearch) -> BulkTick.Action {
        let preselected = search.groups.reduce(0) { sum, group in sum + group.copies.count(where: group.preselected) }
        return BulkTick.action(for: bulkTickState(of: search), preselected: preselected)
    }

    /// A click on the footer checkbox: applies its action to every copy. "Tick all" keeps each
    /// group's original.
    func applyBulkTick(to search: DuplicateSearch) {
        let action = bulkTickAction(of: search)
        for group in search.groups {
            for copy in group.copies {
                switch action {
                case .untickAll: duplicateTicks[copy.node] = false
                case .restorePreselection: duplicateTicks[copy.node] = nil
                case .tickAll: duplicateTicks[copy.node] = copy.node != group.original.node
                }
            }
        }
    }

    /// "Sposta nel Cestino…" of the section: the ticked copies, with their groups for the guard.
    func requestDuplicateTrash() {
        guard case let .found(search) = duplicates else { return }
        let groups = search.groups.filter { group in group.copies.contains { isTicked($0, in: group) } }
        let ticked = tickedDuplicates(search)
        guard !ticked.isEmpty else { return }
        requestTrash(ticked.map(\.node), keeping: groups)
    }
}

/// Passes on at most one progress report per `interval`, plus every final one (done == total),
/// from whichever thread reports.
final class ProgressThrottle: Sendable {
    private let interval: Duration
    private let last = Mutex<ContinuousClock.Instant?>(nil)
    private let sink: @Sendable (DuplicateProgress) -> Void

    init(interval: Duration, sink: @escaping @Sendable (DuplicateProgress) -> Void) {
        self.interval = interval
        self.sink = sink
    }

    func offer(_ progress: DuplicateProgress) {
        let now = ContinuousClock.now
        let send = last.withLock { last -> Bool in
            guard progress.done >= progress.total || last.map({ now - $0 >= interval }) ?? true else { return false }
            last = now
            return true
        }
        if send { sink(progress) }
    }
}
