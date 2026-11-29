/// The checkbox at the foot of a suggestion section (#45): one click unticks the whole section, or
/// brings it back to where it started. It never ticks everything while a safer choice exists: the
/// items left unticked at first are the ones to check.
public enum BulkTick {
    /// The section's ticks, over all its items (hidden ones included).
    public enum State: Sendable, Equatable { case all, some, none }

    /// What a click on the checkbox does.
    public enum Action: Sendable, Equatable {
        /// Every item unticked.
        case untickAll
        /// Every item back to its preselection (the user's own ticks forgotten).
        case restorePreselection
        /// Every item ticked: only when nothing is preselected, so going back would do nothing.
        case tickAll
    }

    /// `ticked` of `total` items ticked; an empty section is `.none`.
    public static func state(ticked: Int, of total: Int) -> State {
        if ticked == 0 { return .none }
        return ticked >= total ? .all : .some
    }

    /// What a click does in `state`, when `preselected` items start ticked.
    public static func action(for state: State, preselected: Int) -> Action {
        switch state {
        case .all, .some: .untickAll
        case .none: preselected > 0 ? .restorePreselection : .tickAll
        }
    }
}
