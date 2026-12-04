import Foundation
import MacSpaceCore

/// Selection for the Trash, the suggestions, and moving around to show their items (spec §5.5, §5.6).
extension ScanModel {
    // MARK: Selection

    /// Child → parent over `links`; the first link wins for a node listed twice.
    static func parentMap(_ links: some Sequence<(NodeID, NodeID)>) -> [NodeID: NodeID] {
        Dictionary(links, uniquingKeysWith: { first, _ in first })
    }

    /// Selects `node`, or deselects it when selected. The store decides what stays
    /// (`ScanStore.resolveSelection`): the root and protected items are refused, selecting a folder
    /// drops what was selected inside it, and selecting inside a selected folder changes nothing.
    /// The returned task's value says whether the selection changed (false: refused).
    @discardableResult
    func toggleSelection(_ node: NodeID) -> Task<Bool, Never> {
        changeSelection { $0.contains(node) ? $0.subtracting([node]) : $0.union([node]) }
    }

    /// Deselects everything.
    func clearSelection() {
        changeSelection { _ in [] }
    }

    /// Whether `node` is selected, or inside a selected folder. Meant for the children of `center`
    /// (list rows, first-level elements): their folders above are the breadcrumb.
    func isCoveredBySelection(_ node: NodeID) -> Bool {
        selection.contains(node) || breadcrumb.contains { selection.contains($0.id) }
    }

    /// Whether `node` is not selected itself but lies inside a selected folder: the breadcrumb or,
    /// for deeper chart elements, the folders on screen above it (`segmentParents`/`tileParents`,
    /// kept with the chart elements, so this costs a walk up, not a map per call).
    func isInsideSelection(_ node: NodeID) -> Bool {
        !selection.contains(node) && isBelowSelectedFolder(node, in: selection)
    }

    /// Whether a folder of `selection` is above `node`, an element of the chart or a row of the
    /// list: on the breadcrumb or among the folders the chart draws above it. `selection` may be
    /// the one the menus read (`menuSelection`), where `node` itself may be asked for too.
    func isBelowSelectedFolder(_ node: NodeID, in selection: Set<NodeID>) -> Bool {
        guard !selection.isEmpty else { return false }
        if breadcrumb.contains(where: { selection.contains($0.id) }) { return true }
        let parents = switch shownChart {
        case .sunburst: segmentParents
        case .treemap: tileParents
        }
        var up = parents[node]
        while let folder = up {
            if selection.contains(folder) { return true }
            up = parents[folder]
        }
        return false
    }

    /// Whether `node` may be offered for selection: not the root and not protected, as far as its
    /// verdict on screen tells (the store checks again).
    func isSelectable(_ node: NodeID?) -> Bool {
        guard let node, node != FileTree.root else { return false }
        return verdicts[node]?.level != .protected
    }

    /// Applies `change` to the selection once every earlier change has landed, and keeps what the
    /// store allows of the result. Changes made for an earlier scan's store are dropped.
    /// Until it lands, `selectionOnItsWay` holds the selection `change` asks for, so a menu opened
    /// right after a ⌘-click already counts the element clicked (#83).
    @discardableResult
    func changeSelection(_ change: @escaping (Set<NodeID>) -> Set<NodeID>) -> Task<Bool, Never> {
        let previous = selectionWork
        let store = self.store
        let asked = change(menuSelection)
        // Not for a change that asks for what is there (a refresh judging the selection again).
        if asked != menuSelection { selectionOnItsWay = asked }
        selectionChanges += 1
        let number = selectionChanges
        let task = Task { () -> Bool in
            await previous?.value
            // The latest change has landed, or was dropped: the selection itself says it all, in
            // the same turn as it is set.
            defer { if number == selectionChanges, selectionOnItsWay != nil { selectionOnItsWay = nil } }
            guard let store, store === self.store else { return false }
            let before = selection
            let resolved = await store.resolveSelection(change(before))
            guard store === self.store, !Task.isCancelled else { return false }
            let after = Set(resolved.ids)
            if selection != after { selection = after }
            if selectionTotal != resolved.total { selectionTotal = resolved.total }
            if selectionHasLocalCopies != resolved.hasLocalCopies { selectionHasLocalCopies = resolved.hasLocalCopies }
            return after != before
        }
        selectionWork = Task { _ = await task.value }
        return task
    }

    // MARK: Trash

    /// Why "Sposta nel Cestino…" is unavailable right now (nil: it is available): the scan is still
    /// running or its end has not fully landed (the store refuses a running scan too), or the apps
    /// index is not ready or a new environment is being applied, so verdicts are not final.
    var trashUnavailableReason: LocalizedStringResource? {
        guard store != nil else { return nil }
        // A snapshot from an earlier launch: nothing is moved on it, only on the scan replacing it.
        if shownSnapshotDate != nil || update != nil { return "Aggiornamento in corso…" }
        if isScanning || !scanSettled { return "Analisi in corso…" }
        if !appsReady || environmentUpdates > 0 { return "Analisi delle app in corso…" }
        return nil
    }

    /// Which of the two kinds of `trashUnavailableReason` holds, for an action that was refused to
    /// say why: the scan's (running, a snapshot or a refresh on screen, its end not landed), true,
    /// or the apps analysis's, false.
    var waitsForScan: Bool {
        isScanning || !scanSettled || shownSnapshotDate != nil || update != nil
    }

    /// Asks to move `ids` (a suggestion's ticked items) to the Trash: the confirmation sheet opens
    /// on what the store allows of them right now. Nothing moves here.
    func requestTrash(_ ids: [NodeID]) {
        requestTrash { _ in Set(ids) }
    }

    /// `requestTrash` for copies of the duplicates section: the sheet opens with `groups`, so the
    /// store keeps one copy of each (#42).
    func requestTrash(_ ids: [NodeID], keeping groups: [DuplicateGroup]) {
        requestTrash({ _ in Set(ids) }, keeping: groups)
    }

    /// "Sposta nel Cestino…" in the selection bar: the selection, once every pending change to it
    /// has landed.
    func requestTrashOfSelection() {
        requestTrash { $0 }
    }

    /// "Sposta nel Cestino…" in a menu opened on `node`: the selection when `node` is in it with
    /// others, else `node` alone (`ItemMenuRules.targets`), decided on the selection as the store
    /// answered it, once every pending change has landed. Never on the one the menus read: a
    /// ⌘-click the store refuses or folds into a folder must not widen what the sheet opens on (#83).
    func requestTrash(menuOn node: NodeID) {
        requestTrash { Set(ItemMenuRules.targets(clicked: node, selection: $0)) }
    }

    /// Waits for pending selection changes, then sets `pendingTrash` to what the store allows of
    /// `ids(selection)` now (`resolveSelection`: never protected, top-most, largest first), unless
    /// the scan or environment changed meanwhile or nothing is left.
    private func requestTrash(_ ids: @escaping (Set<NodeID>) -> Set<NodeID>, keeping groups: [DuplicateGroup]? = nil) {
        guard let store, trashUnavailableReason == nil else { return }
        let previous = selectionWork
        Task {
            await previous?.value
            let resolved = await store.resolveSelection(ids(selection))
            guard store === self.store, trashUnavailableReason == nil, !resolved.ids.isEmpty else { return }
            pendingDuplicateGroups = groups
            pendingTrash = resolved.ids
        }
    }

    // MARK: Suggestions

    /// Asks the store for its suggestions again (not while scanning: they would be partial).
    func refreshSuggestions() async {
        guard let store, !isScanning else { return }
        let found = await store.suggestions()
        guard store === self.store, !isScanning else { return }
        suggestions = found
        // The highlight follows the items still suggested.
        if !highlighted.isEmpty {
            let still = Set(found.flatMap(\.items).map(\.id))
            let kept = highlighted.intersection(still)
            if kept != highlighted { highlighted = kept }
        }
    }

    /// Whether `item` is ticked in its suggestion: the user's choice, else `preselected`.
    func isTicked(_ item: SuggestionItem) -> Bool {
        suggestionTicks[item.id] ?? item.preselected
    }

    func setTicked(_ item: SuggestionItem, _ ticked: Bool) {
        suggestionTicks[item.id] = ticked
    }

    /// The ticked items of `suggestion`, in its order.
    func tickedItems(of suggestion: Suggestion) -> [SuggestionItem] {
        suggestion.items.filter(isTicked)
    }

    /// The footer checkbox's state (#45), over every item, hidden ones included.
    func bulkTickState(of suggestion: Suggestion) -> BulkTick.State {
        BulkTick.state(ticked: suggestion.items.count(where: isTicked), of: suggestion.items.count)
    }

    /// What a click on the footer checkbox does.
    func bulkTickAction(of suggestion: Suggestion) -> BulkTick.Action {
        BulkTick.action(for: bulkTickState(of: suggestion), preselected: suggestion.items.count(where: \.preselected))
    }

    /// A click on the footer checkbox: applies its action to every item of `suggestion`.
    func applyBulkTick(to suggestion: Suggestion) {
        let action = bulkTickAction(of: suggestion)
        for item in suggestion.items {
            switch action {
            case .untickAll: suggestionTicks[item.id] = false
            case .restorePreselection: suggestionTicks[item.id] = nil
            case .tickAll: suggestionTicks[item.id] = true
            }
        }
    }

    /// Whether `suggestion`'s items are the highlighted ones.
    func isHighlighted(_ suggestion: Suggestion) -> Bool {
        isHighlighted(Set(suggestion.items.map(\.id)))
    }

    /// Whether exactly `ids` are the highlighted items.
    func isHighlighted(_ ids: Set<NodeID>) -> Bool {
        !highlighted.isEmpty && highlighted == ids
    }

    /// Outlines `suggestion`'s items wherever they are on screen, or stops when they already are
    /// highlighted. When none of them is on screen, shows the folder that holds them all.
    func toggleHighlight(_ suggestion: Suggestion) {
        toggleHighlight(Set(suggestion.items.map(\.id)))
    }

    /// `toggleHighlight` for any items: a suggestion's, or the duplicates section's copies.
    func toggleHighlight(_ ids: Set<NodeID>) {
        guard !isHighlighted(ids) else {
            highlighted = []
            return
        }
        highlighted = ids
        let onScreen = switch shownChart {
        case .sunburst: segments.contains { $0.node.map(ids.contains) ?? false }
        case .treemap: tiles.contains { $0.node.map(ids.contains) ?? false }
        }
        guard !onScreen, let store else { return }
        let navigation = beginNavigation()
        let intent = noteUserIntent()
        Task {
            guard let folder = await store.commonFolder(of: ids), store === self.store, highlighted == ids,
                  navigation == navigationNumber else {
                abandonUserIntent(intent)
                return
            }
            // `drill` refreshes (and so covers the intent) unless the folder is already the center.
            if folder == center { abandonUserIntent(intent) }
            drill(into: folder)
        }
    }

    /// Shows `node`: drills to its folder so it is a first-level element, then hovers it.
    func reveal(_ node: NodeID) {
        guard let store else { return }
        let navigation = beginNavigation()
        let intent = noteUserIntent()
        Task {
            guard let folder = await store.commonFolder(of: [node]), store === self.store,
                  navigation == navigationNumber else {
                abandonUserIntent(intent)
                return
            }
            if folder != center {
                center = folder
                hovered = nil
                hoveredTile = nil
                await refreshViews(userInitiated: true)
                guard store === self.store, center == folder else { return }
            } else {
                abandonUserIntent(intent)
            }
            hoverFirstLevel(node)
        }
    }
}
