/// How the duplicates section labels a copy (#80).
public enum DuplicateCopyRole: Sendable, Equatable {
    /// The copy the group keeps: "(originale)".
    case original
    /// Any other copy of the user's own.
    case copy
    /// A copy another user could remove or change (`FileAttributes.isForeign`, #62).
    case foreign
}

extension DuplicateGroup {
    /// How `copy` is labelled: a foreign copy as such, even when it is the original of a group of
    /// foreign copies only, which the Trash guard keeps whole, so it is no "(originale)".
    public func role(of copy: DuplicateCopy) -> DuplicateCopyRole {
        if copy.record.isForeign { return .foreign }
        return copy.node == original.node ? .original : .copy
    }
}

/// The ticks of a duplicates search's copies (#42, #80): the user's own choices over each group's
/// preselection, kept to what the Trash guard would move. In every group one of the user's own
/// copies stays unticked, as the guard never counts a foreign copy as the one that stays (#62); a
/// group of foreign copies only, which the guard keeps whole, has nothing ticked.
public struct DuplicateTicks: Sendable, Equatable {
    /// The copies whose tick the user changed; every other one follows `DuplicateGroup.preselected`.
    private var choices: [NodeID: Bool] = [:]

    public init() {}

    /// Whether the user changed any tick.
    public var isEmpty: Bool { choices.isEmpty }

    /// The user's tick, else the group's preselection.
    public func isTicked(_ copy: DuplicateCopy, in group: DuplicateGroup) -> Bool {
        choices[copy.node] ?? group.preselected(copy)
    }

    /// Whether `copy` may be ticked or unticked: always unticked, and ticked only while another of
    /// the user's own copies of its group stays unticked (a foreign one does not count).
    public func canToggle(_ copy: DuplicateCopy, in group: DuplicateGroup) -> Bool {
        isTicked(copy, in: group) || keepsOwnCopy(group, besides: copy.node)
    }

    /// Whether one of `group`'s own copies, other than `excluded`, is unticked.
    private func keepsOwnCopy(_ group: DuplicateGroup, besides excluded: NodeID? = nil) -> Bool {
        group.copies.contains { $0.node != excluded && !$0.record.isForeign && !isTicked($0, in: group) }
    }

    /// Brings every group of `search` back to what the guard would move: where none of the user's
    /// own copies is unticked, the original is (in a group of foreign copies only, every copy).
    private mutating func keepOneCopy(in search: DuplicateSearch) {
        for group in search.groups where !keepsOwnCopy(group) {
            if group.isAllForeign {
                for copy in group.copies where isTicked(copy, in: group) { choices[copy.node] = false }
            } else {
                choices[group.original.node] = false
            }
        }
    }

    /// Ticks or unticks `copy`; a tick `canToggle` refuses is ignored.
    public mutating func set(_ copy: DuplicateCopy, in group: DuplicateGroup, ticked: Bool) {
        guard !ticked || canToggle(copy, in: group) else { return }
        choices[copy.node] = ticked
    }

    /// The ticked copies of every group, in the search's order.
    public func ticked(in search: DuplicateSearch) -> [DuplicateCopy] {
        search.groups.flatMap { group in group.copies.filter { isTicked($0, in: group) } }
    }

    /// The footer checkbox's state (#45), over every copy of every group. It is never `.all`: one
    /// copy of each group always stays.
    public func bulkState(of search: DuplicateSearch) -> BulkTick.State {
        let copies = search.groups.reduce(0) { $0 + $1.copies.count }
        return BulkTick.state(ticked: ticked(in: search).count, of: copies)
    }

    /// What a click on the footer checkbox does.
    public func bulkAction(of search: DuplicateSearch) -> BulkTick.Action {
        let preselected = search.groups.reduce(0) { sum, group in sum + group.copies.count(where: group.preselected) }
        return BulkTick.action(for: bulkState(of: search), preselected: preselected)
    }

    /// A click on the footer checkbox: its action on every copy. "Tick all" keeps each group's
    /// original, and nothing of a group of foreign copies only.
    public mutating func applyBulk(to search: DuplicateSearch) {
        let action = bulkAction(of: search)
        for group in search.groups {
            for copy in group.copies {
                switch action {
                case .untickAll: choices[copy.node] = false
                case .restorePreselection: choices[copy.node] = nil
                case .tickAll: choices[copy.node] = copy.node != group.original.node
                }
            }
        }
        keepOneCopy(in: search)
    }

    /// After `moved` went to the Trash, leaving `remaining` (the search without them): their ticks
    /// go, and a group whose unticked copies all went, as with an ordinary move of its original,
    /// has the original it picks again unticked.
    public mutating func removing(_ moved: Set<NodeID>, remaining: DuplicateSearch) {
        for id in moved { choices[id] = nil }
        keepOneCopy(in: remaining)
    }
}
