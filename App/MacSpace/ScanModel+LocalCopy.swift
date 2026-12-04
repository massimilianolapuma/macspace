import AppKit
import MacSpaceCore

/// Removing the local copy of cloud items (#39). `ScanStore.evictLocalCopies` re-checks each item
/// and is the only code that evicts; this side opens the sheet and refreshes what is on screen.
extension ScanModel {
    /// Whether the item menu offers "Rimuovi solo la copia locale…" on `node` (#54): with others
    /// selected it acts on the selection, so whether the selection holds such an item; else
    /// whether `node` is one.
    ///
    /// `selectionHasLocalCopies` is of the selection as the store last answered it. While a
    /// change is on its way (a ⌘-click a moment ago, #83) the element clicked is not counted in
    /// it yet, so one of the menu's targets known to be such an item is enough; the sheet asks
    /// the store again anyway.
    func canRemoveLocalCopy(of node: NodeID) -> Bool {
        let targets = menuTargets(for: node)
        guard targets.count > 1 else { return localCopyIDs.contains(node) }
        return selectionHasLocalCopies || (selectionOnItsWay != nil && !localCopyIDs.isDisjoint(with: targets))
    }

    /// Opens the local-copy sheet on the cloud items of `ids` (the selection, a suggestion's ticks,
    /// an item menu's targets). A beep instead when none is one any more (the sheet asks iCloud
    /// afresh) or while the Trash is unavailable (the same reasons): a click never does nothing.
    func requestLocalCopy(_ ids: [NodeID]) {
        guard let store, trashUnavailableReason == nil else { return NSSound.beep() }
        Task {
            let copies = await store.localCopies(Set(ids))
            guard store === self.store else { return }
            guard !copies.isEmpty else { return NSSound.beep() }
            pendingLocalCopy = copies
        }
    }

    /// Removes the local copy of the iCloud items among `copies`, then refreshes the views, the
    /// selection and the suggestions (the tree was updated in place). Refused, with why (#84), while
    /// the Trash is unavailable or another action runs: nothing happens then.
    func evictLocalCopies(_ copies: [LocalCopy]) async -> Result<EvictOutcome, LocalCopyRefusal> {
        // Without a scan there is nothing to remove, and nothing to wait for.
        guard let store else { return .success(EvictOutcome()) }
        if trashUnavailableReason != nil {
            return .failure(waitsForScan ? .scanInProgress : .appsAnalysisInProgress)
        }
        guard !isTrashing else { return .failure(.otherActionRunning) }
        isTrashing = true
        defer { isTrashing = false }
        let outcome = await store.evictLocalCopies(Set(copies.map(\.node)), actions: dependencies.diskActions,
                                                   cloud: SystemCloudStatus(),
                                                   // MacSpace's own descriptors never hold an item back.
                                                   openFiles: { OpenFileSet.current(excludingOwnProcess: true) })
        guard store === self.store, !outcome.evicted.isEmpty else { return .success(outcome) }
        await refreshViews()
        changeSelection { $0 }
        await selectionWork?.value
        await refreshSuggestions()
        return .success(outcome)
    }
}

/// Why `ScanModel.evictLocalCopies` removed nothing without asking the store: the model was busy.
enum LocalCopyRefusal: Error, Equatable, Sendable {
    /// A scan or a refresh was running, or its end had not landed.
    case scanInProgress
    /// The apps index was not ready, or a new environment was being applied.
    case appsAnalysisInProgress
    /// A move to the Trash, or another removal of local copies, was running.
    case otherActionRunning

    /// Why, in words: for the two reasons the Trash also refuses for, as the Trash says them.
    var text: String {
        switch self {
        case .scanInProgress: TrashSkip.scanInProgress.text
        case .appsAnalysisInProgress: TrashSkip.appsAnalysisInProgress.text
        case .otherActionRunning: String(localized: "Un'altra operazione è in corso: riprova tra poco")
        }
    }
}

extension EvictSkip {
    /// Why it stayed, in words.
    var text: String {
        switch self {
        case .notICloud: String(localized: "Non è su iCloud Drive")
        case .gone: String(localized: "Non più presente")
        case .changed: String(localized: "Cambiato dopo l'analisi")
        case .open: String(localized: "In uso")
        case .notUploaded: String(localized: "Non ancora caricato su iCloud")
        case .unverified: String(localized: "Stato di caricamento sconosciuto")
        case let .failed(message): String(localized: "Non riuscito: \(message)")
        case .scanInProgress: String(localized: "Analisi in corso…")
        }
    }
}
