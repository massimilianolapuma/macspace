/// The rows a clicked "altri" stood for, lit for a moment in the largest-items list (#55): which
/// rows, and until when. Each flash has a number its timer hands back, so a timer only ever ends
/// its own flash: one started later, even on the same "altri", runs its full time (#83).
public struct MergedFlash: Sendable, Equatable {
    /// The index in the list of the first item the clicked "altri" stood for, while its rows are lit.
    public private(set) var first: Int?
    /// The number of the latest flash started or stopped.
    private var number = 0

    public init() {}

    /// Lights the rows from `first` on; returns the flash's number, for its timer (`end`).
    public mutating func start(from first: Int) -> Int {
        number += 1
        self.first = first
        return number
    }

    /// The timer of flash `number` ran out: puts its rows out. False, with nothing changed, when
    /// another flash has started since, or the rows were put out already (`stop`).
    public mutating func end(_ number: Int) -> Bool {
        guard first != nil, number == self.number else { return false }
        first = nil
        return true
    }

    /// Puts the rows out now (the list was reset); the flash's timer then ends nothing.
    public mutating func stop() {
        number += 1
        first = nil
    }

    /// The lit rows of `rows`, the list as shown: those from `first` on that hold something. The
    /// charts neither draw nor merge an empty item, so "altri" never stands for one; they are the
    /// list's tail (it goes by size, descending), after the items it does stand for.
    public func lit(in rows: [NodeRow]) -> Set<NodeID> {
        guard let first, first < rows.count else { return [] }
        return Set(rows[first...].lazy.filter { $0.size > 0 }.map(\.id))
    }
}
