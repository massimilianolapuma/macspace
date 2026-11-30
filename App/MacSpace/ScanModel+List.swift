import Foundation
import MacSpaceCore

/// "Mostra tutti" (#55): the largest-items list expanded to every child of the folder shown,
/// loaded from the store in pages (`ScanStore.childPage`) as it scrolls.
extension ScanModel {
    /// Rows per page.
    static let listPage = 500

    /// The list's rows: every child loaded so far when expanded, else the largest few.
    var shownRows: [NodeRow] { listExpanded ? listRows : biggest }

    /// Whether there are more children than the list shows unexpanded.
    var canExpandList: Bool { biggestTotal > Self.biggestLimit }

    /// Expands the list to every child of `center`, loading at least `through + 1` rows.
    func expandList(through index: Int = 0) {
        guard let store else { return }
        listExpanded = true
        let wanted = max(Self.listPage, index + 1)
        guard listRows.count < wanted, !listLoading else { return }
        let center = self.center
        let offset = listRows.count
        listLoading = true
        Task {
            let page = await store.childPage(of: center, offset: offset, limit: wanted - offset)
            listLoading = false
            guard store === self.store, center == self.center, listExpanded, listRows.count == offset else { return }
            append(page)
        }
    }

    /// Back to the largest few.
    func collapseList() {
        resetList()
    }

    /// The next page, when the list's end comes on screen.
    func loadMoreRows() {
        guard listExpanded, listRows.count < biggestTotal else { return }
        expandList(through: listRows.count + Self.listPage - 1)
    }

    /// The rows already loaded, again, after a refresh of the same folder (sizes and order may have
    /// moved; a scan may have added children).
    func reloadList() async {
        guard let store, listExpanded else { return }
        let center = self.center
        let count = max(Self.listPage, listRows.count)
        let page = await store.childPage(of: center, offset: 0, limit: count)
        guard store === self.store, center == self.center, listExpanded else { return }
        listVerdicts = page.verdicts
        listRows = page.rows
        mergeListVerdicts(page.verdicts)
    }

    /// Forgets the expanded list: a new folder, a new scan, or "Mostra meno".
    func resetList() {
        if listExpanded { listExpanded = false }
        if !listRows.isEmpty { listRows = [] }
        listVerdicts = [:]
        listLoading = false
        if mergedFrom != nil { mergedFrom = nil }
        if listScrollTarget != nil { listScrollTarget = nil }
    }

    /// A click on "altri" under `parent`, where the chart drew `drawnSiblings` of its children: the
    /// merged ones are the rest of the list from there (the layouts merge the smallest). Opens
    /// `parent` if it is not the folder shown, expands the list through them, scrolls to the first
    /// and lights them up for a moment; shows the inspector.
    func showMerged(parent: NodeID, drawnSiblings: Int) {
        guard let store else { return }
        inspectorRequest += 1
        let navigation = beginNavigation()
        let intent = noteUserIntent()
        Task {
            if parent != center {
                center = parent
                hovered = nil
                hoveredTile = nil
                await refreshViews(userInitiated: true)
            } else {
                abandonUserIntent(intent)
            }
            guard store === self.store, center == parent, navigation == navigationNumber else { return }
            listExpanded = true
            if listRows.count <= drawnSiblings {
                let offset = listRows.count
                let page = await store.childPage(of: parent, offset: offset,
                                                 limit: max(Self.listPage, drawnSiblings + 1) - offset)
                guard store === self.store, center == parent, listExpanded, listRows.count == offset else { return }
                append(page)
            }
            guard drawnSiblings < listRows.count else { return }
            mergedFrom = drawnSiblings
            listScrollTarget = listRows[drawnSiblings].id
            try? await Task.sleep(for: Self.mergedFlash)
            if mergedFrom == drawnSiblings, center == parent { mergedFrom = nil }
        }
    }

    /// How long the rows a clicked "altri" stood for stay lit.
    static let mergedFlash: Duration = .seconds(2.5)

    private func append(_ page: ChildPage) {
        listRows += page.rows
        listVerdicts.merge(page.verdicts) { _, new in new }
        mergeListVerdicts(page.verdicts)
    }

    private func mergeListVerdicts(_ new: [NodeID: SafetyVerdict]) {
        let merged = verdicts.merging(new) { _, new in new }
        if merged != verdicts { verdicts = merged }
    }
}
