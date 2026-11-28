import Foundation
import MacSpaceCore

/// Removing the local copy of cloud items (#39). `ScanStore.evictLocalCopies` re-checks each item
/// and is the only code that evicts; this side opens the sheet and refreshes what is on screen.
extension ScanModel {
    /// Whether any of `ids` is a cloud item holding local data (the selection bar's button).
    func hasLocalCopies(_ ids: Set<NodeID>) async -> Bool {
        guard let store, !ids.isEmpty else { return false }
        return !(await store.localCopies(ids)).isEmpty
    }

    /// Opens the local-copy sheet on the cloud items of `ids` (the selection, or a suggestion's
    /// ticks); nothing when none is one, or while the Trash is unavailable (the same reasons).
    func requestLocalCopy(_ ids: [NodeID]) {
        guard let store, trashUnavailableReason == nil else { return }
        Task {
            let copies = await store.localCopies(Set(ids))
            guard store === self.store, !copies.isEmpty else { return }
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
        let outcome = await store.evictLocalCopies(Set(copies.map(\.node)), actions: SystemDiskActions(),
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
