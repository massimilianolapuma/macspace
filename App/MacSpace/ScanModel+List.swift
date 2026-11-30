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
    }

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
