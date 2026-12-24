import Foundation
import Observation

/// What the app remembers of Full Disk Access across launches: its defaults, or a store of a
/// test's own.
protocol AccessStore {
    /// A launch had the access, and its loss has not been told since.
    var hadAccess: Bool { get nonmutating set }
    /// The user chose to go on without it.
    var declined: Bool { get nonmutating set }
}

struct DefaultsAccessStore: AccessStore {
    let defaults: UserDefaults

    var hadAccess: Bool {
        get { defaults.bool(forKey: "fullDiskAccessHad") }
        nonmutating set { defaults.set(newValue, forKey: "fullDiskAccessHad") }
    }

    var declined: Bool {
        get { defaults.bool(forKey: "fullDiskAccessDeclined") }
        nonmutating set { defaults.set(newValue, forKey: "fullDiskAccessDeclined") }
    }
}

/// Full Disk Access as the app shows it (#109): whether it has it, and the sheet a launch owes
/// without it. One for the app, so one answer closes the sheet in every window. The sheet asks
/// until the user goes on without the access; someone who had it and lost it (macOS drops it at
/// every update, the release being signed ad hoc) is told once. Settings always offers it.
@MainActor @Observable
final class AccessModel {
    enum Notice: Equatable {
        /// The access was never given.
        case request
        /// It was given, and is gone.
        case lost
    }

    private(set) var isGranted: Bool
    /// The sheet to show; decided at launch, never raised while the app is in use.
    private(set) var notice: Notice?

    private let store: any AccessStore
    private let check: () -> Bool
    private let open: () -> Void

    init(store: any AccessStore, check: @escaping () -> Bool = { FullDiskAccess.isGranted },
         open: @escaping () -> Void = { FullDiskAccess.openSettings() }) {
        self.store = store
        self.check = check
        self.open = open
        isGranted = check()
        if isGranted {
            remember()
        } else if store.hadAccess {
            notice = .lost
        } else if !store.declined {
            notice = .request
        }
    }

    /// The app came to the front: the access may have been given meanwhile.
    func refresh() {
        let granted = check()
        if granted != isGranted { isGranted = granted }
        guard granted else { return }
        remember()
        if notice != nil { notice = nil }
    }

    /// "Continua senza": no launch asks again, unless the access is given and lost once more.
    func goOnWithout() {
        guard notice != nil else { return }
        notice = nil
        store.hadAccess = false
        store.declined = true
    }

    /// Opens the System Settings pane. The sheet stays up until the access is there or the user goes
    /// on without; the loss counts as told, whatever comes of it.
    func openSettings() {
        if notice == .lost {
            store.hadAccess = false
            store.declined = true
        }
        open()
    }

    private func remember() {
        store.hadAccess = true
        store.declined = false
    }
}
