import Foundation
import MacSpaceCore

/// "Mostra tutti" (#55): the largest-items list expanded to every child of the folder shown,
/// loaded from the store in pages (`ScanStore.childPage`) as it scrolls. The paging rules are
/// `ExpandedList`; this side sends its requests and publishes the rows.
extension ScanModel {
    /// Rows per page.
    static let listPage = 500
    /// While a scan runs, the expanded list follows the tree at most this often.
    static let listReloadInterval: Duration = .seconds(2)
    /// How long the rows a clicked "altri" stood for stay lit.
    static let mergedFlash: Duration = .seconds(2.5)

    /// The list's rows: every child loaded so far when expanded (the largest few until the first
    /// page lands), else the largest few.
    var shownRows: [NodeRow] { listExpanded && !listRows.isEmpty ? listRows : biggest }

    /// Whether there are more children than the list shows unexpanded.
    var canExpandList: Bool { biggestTotal > Self.biggestLimit }

    /// Expands the list to every child of `center`, loading at least through row `index`. The user's
    /// "Mostra tutti" shows the wait state if the first page is slow.
    func expandList(through index: Int = 0, userInitiated: Bool = true) {
        guard store != nil else { return }
        if !listExpanded {
            listExpanded = true
            if userInitiated, listIntent == nil { listIntent = noteUserIntent() }
        }
        pumpList(through: index)
    }

    /// Back to the largest few.
    func collapseList() {
        resetList()
    }

    /// The next page, when the list's last loaded row comes on screen.
    func loadMoreRows() {
        guard listExpanded, list.rows.count < biggestTotal else { return }
        pumpList(through: list.rows.count)
    }

    /// A refresh of the same folder landed with the tree at `revision`: reload the rows loaded if
    /// it moved (while scanning, at most every `listReloadInterval`).
    func listTreeMoved(to revision: Int) {
        guard listExpanded, let store, let loaded = list.revision, loaded != revision else { return }
        if isScanning, let last = listReloadedAt, ContinuousClock.now - last < Self.listReloadInterval { return }
        listReloadedAt = .now
        send(list.reload(page: Self.listPage), to: store)
    }

    /// Forgets the expanded list: a new folder, a new scan, or "Mostra meno".
    func resetList() {
        if listExpanded { listExpanded = false }
        if !listRows.isEmpty { listRows = [] }
        list = ExpandedList()
        listVerdicts = [:]
        listLocalCopies = []
        listReloadedAt = nil
        pendingMerged = nil
        if let intent = listIntent {
            listIntent = nil
            abandonUserIntent(intent)
        }
        if mergedFrom != nil { mergedFrom = nil }
        if listScrollTarget != nil { listScrollTarget = nil }
    }

    /// A click on "altri" under `parent`, where the chart drew `drawnSiblings` of its children: the
    /// merged ones are the rest of the list from there (the layouts merge the tail of the list's
    /// order). Opens `parent` if it is not the folder shown, expands the list through them,
    /// scrolls to the first and lights them up for a moment; shows the inspector.
    func showMerged(parent: NodeID, drawnSiblings: Int) {
        guard store != nil else { return }
        inspectorRequest += 1
        if parent != center { drill(into: parent) } else { beginNavigation() }
        pendingMerged = drawnSiblings
        expandList(through: drawnSiblings)
        revealPendingMerged()
    }

    private func pumpList(through index: Int) {
        guard let store, let request = list.request(through: index, page: Self.listPage) else { return }
        send(request, to: store)
    }

    private func send(_ request: ExpandedList.Request, to store: ScanStore) {
        let center = self.center
        Task {
            let page = await store.childPage(of: center, offset: request.offset, limit: request.limit)
            // A new folder or scan reset the list meanwhile.
            guard store === self.store, center == self.center, listExpanded else { return }
            switch list.receive(page, for: request) {
            case .dropped:
                return
            case .needsReload:
                send(list.reload(page: Self.listPage), to: store)
            case .applied:
                publish(page, replacing: request.offset == 0)
                if let intent = listIntent {
                    listIntent = nil
                    abandonUserIntent(intent)
                }
                revealPendingMerged()
                // What the screen asked for meanwhile (a reload superseded a page).
                pumpList(through: list.wanted)
            }
        }
    }

    private func publish(_ page: ChildPage, replacing: Bool) {
        if replacing { listVerdicts = page.verdicts } else { listVerdicts.merge(page.verdicts) { _, new in new } }
        if listRows != list.rows { listRows = list.rows }
        let merged = verdicts.merging(page.verdicts) { _, new in new }
        if merged != verdicts { verdicts = merged }
        // The page decides for its rows (#54).
        if replacing { listLocalCopies = [] }
        var copies = localCopyIDs
        for row in page.rows {
            listLocalCopies.remove(row.id)
            copies.remove(row.id)
        }
        listLocalCopies.formUnion(page.localCopies)
        copies.formUnion(page.localCopies)
        if copies != localCopyIDs { localCopyIDs = copies }
    }

    /// Scrolls to and lights the rows a clicked "altri" stood for, once they are loaded.
    private func revealPendingMerged() {
        guard let first = pendingMerged, first < listRows.count else { return }
        pendingMerged = nil
        mergedFrom = first
        listScrollTarget = listRows[first].id
        let center = self.center
        Task {
            try? await Task.sleep(for: Self.mergedFlash)
            if mergedFrom == first, center == self.center { mergedFrom = nil }
        }
    }
}
