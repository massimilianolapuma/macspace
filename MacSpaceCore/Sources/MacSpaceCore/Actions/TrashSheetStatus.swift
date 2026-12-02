/// What the Trash confirmation sheet's status line says: why its move button waits, or what is
/// happening. One line at a time; `current` picks it.
public enum TrashSheetStatus: Sendable, Equatable {
    /// The move has run for a while: "Verifica dei contenuti e spostamento…".
    case movingSlowly
    /// The move runs: "Spostamento nel Cestino…".
    case moving
    /// The checks have been running again for a while (`SlowWorkNotice`), holding the move button:
    /// "Controllo degli elementi…" (#84).
    case rechecking
    /// A move was stopped because the rows had changed: "La situazione è cambiata…".
    case changed
    /// The Trash is unavailable, with the model's reason.
    case unavailable
    /// What the checks found: nothing, a warning, or that the greyed rows stay.
    case checks

    /// The line to show. A move says itself first. Then a slow re-run of the checks: what they find
    /// settles everything below it (whether the rows changed, what stays), so the line names them
    /// until they end, and the rest returns then. Not while the title itself reads "Controllo
    /// degli elementi…" (`titleSaysChecking`: the first run), which already has its spinner.
    public static func current(moving: Bool, movingSlowly: Bool, recheckShown: Bool, titleSaysChecking: Bool,
                               changedBeforeMove: Bool, unavailableShown: Bool) -> TrashSheetStatus {
        if moving { return movingSlowly ? .movingSlowly : .moving }
        if recheckShown, !titleSaysChecking { return .rechecking }
        if changedBeforeMove { return .changed }
        if unavailableShown { return .unavailable }
        return .checks
    }
}
