import AppKit
import MacSpaceCore

/// Removing the local copy of cloud items (#39). `ScanStore.evictLocalCopies` re-checks each item
/// and is the only code that evicts; this side opens the sheet and refreshes what is on screen.
extension ScanModel {
    /// Whether the item menu offers "Rimuovi solo la copia locale…" on `node` (#54): with others
    /// selected it acts on the selection, so whether the selection holds such an item; else
    /// whether `node` is one.
    func canRemoveLocalCopy(of node: NodeID) -> Bool {
        menuTargets(for: node).count > 1 ? selectionHasLocalCopies : localCopyIDs.contains(node)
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
    /// selection and the suggestions (the tree was updated in place). Refused while a move runs or
    /// while the Trash is unavailable: nothing happens then.
    func evictLocalCopies(_ copies: [LocalCopy]) async -> EvictOutcome? {
        guard let store, trashUnavailableReason == nil, !isTrashing else { return nil }
        isTrashing = true
        defer { isTrashing = false }
        let outcome = await store.evictLocalCopies(Set(copies.map(\.node)), actions: dependencies.diskActions,
                                                   cloud: SystemCloudStatus(),
                                                   // MacSpace's own descriptors never hold an item back.
                                                   openFiles: { OpenFileSet.current(excludingOwnProcess: true) })
        guard store === self.store, !outcome.evicted.isEmpty else { return outcome }
        await refreshViews()
        changeSelection { $0 }
        await selectionWork?.value
        await refreshSuggestions()
        return outcome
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
