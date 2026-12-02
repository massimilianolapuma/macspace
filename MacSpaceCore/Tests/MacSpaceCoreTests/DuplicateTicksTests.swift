import Testing
@testable import MacSpaceCore

// The duplicates section's rules (#80): what is ticked, what may be ticked, how a copy is labelled,
// and which group is which across a trash.

private func copy(_ path: String, node: NodeID, created: Int64 = 1_577_836_800, foreign: Bool = false,
                  level: SafetyLevel = .normal, clone: UInt64? = nil) -> DuplicateCopy {
    DuplicateCopy(node: node, path: path,
                  record: FileAttributes(inode: UInt64(node), length: 5_000_000, modifiedSeconds: 0,
                                         modifiedNanoseconds: 0, created: created, cloneID: clone ?? UInt64(node),
                                         hasMetadata: false, isForeign: foreign),
                  level: level, inProject: false)
}

private func group(_ copies: DuplicateCopy...) -> DuplicateGroup {
    DuplicateGroup(length: 5_000_000, copies: copies, home: "/Users/u")
}

private func search(_ groups: DuplicateGroup...) -> DuplicateSearch {
    DuplicateSearch(groups: groups, unreadable: 0, wasCancelled: false)
}

// MARK: - Item 2: a group's identity

/// A group keeps its identity when a trash re-picks its original, so the section keeps it open.
@Test func groupKeepsItsIDWhenOriginalLeaves() throws {
    let first = group(copy("/Users/u/a", node: 1), copy("/Users/u/b", node: 2), copy("/Users/u/c", node: 3))
    let second = DuplicateGroup(length: 4_000_000, copies: [copy("/Users/u/d", node: 4), copy("/Users/u/e", node: 5),
                                                            copy("/Users/u/f", node: 6)], home: "/Users/u")
    let found = search(first, second)
    #expect(first.original.node == 1)

    let after = found.removing([1])
    let regrouped = try #require(after.groups.first { $0.copies.contains { $0.node == 2 } })
    #expect(regrouped.original.node == 2)
    #expect(regrouped.id == first.id)
    #expect(Set(after.groups.map(\.id)) == Set(found.groups.map(\.id)))
    // Removed again, it still keeps the identity it had at the search.
    #expect(after.removing([4]).groups.map(\.id).sorted() == [first.id, second.id].sorted())
}

// MARK: - Ticks

/// The preselection, the user's ticks over it, and the last unticked copy that cannot be ticked.
@Test func ticksKeepOneCopyUnticked() {
    let a = copy("/Users/u/a", node: 1), b = copy("/Users/u/b", node: 2), c = copy("/Users/u/c", node: 3)
    let g = group(a, b, c)
    var ticks = DuplicateTicks()
    #expect(g.copies.map { ticks.isTicked($0, in: g) } == [false, true, true])
    #expect(!ticks.canToggle(a, in: g))
    ticks.set(a, in: g, ticked: true)
    #expect(!ticks.isTicked(a, in: g))

    ticks.set(b, in: g, ticked: false)
    #expect(ticks.canToggle(a, in: g))
    ticks.set(a, in: g, ticked: true)
    #expect(g.copies.map { ticks.isTicked($0, in: g) } == [true, false, true])
    #expect(!ticks.canToggle(b, in: g))
    #expect(ticks.ticked(in: search(g)).map(\.node) == [1, 3])
}

/// Item 1: an ordinary trash of a group's only unticked copy leaves one of the others unticked, the
/// one the group now keeps, as the Trash guard would.
@Test func trashOfTheUntickedCopyUnticksTheNewOriginal() {
    let a = copy("/Users/u/a", node: 1), b = copy("/Users/u/b", node: 2), c = copy("/Users/u/c", node: 3)
    let g = group(a, b, c)
    var ticks = DuplicateTicks()
    // The user's own ticks on b and c, as after unticking and ticking them again.
    ticks.set(b, in: g, ticked: false)
    ticks.set(b, in: g, ticked: true)
    ticks.set(c, in: g, ticked: false)
    ticks.set(c, in: g, ticked: true)

    let remaining = search(g).removing([1])
    ticks.removing([1], from: search(g))
    let after = remaining.groups[0]
    #expect(after.original.node == 2)
    #expect(after.copies.map { ticks.isTicked($0, in: after) } == [false, true])
    #expect(ticks.ticked(in: remaining).map(\.node) == [3])

    // A group that still has an unticked copy keeps the user's ticks as they were.
    let d = copy("/Users/u/d", node: 4)
    let h = group(a, b, c, d)
    var more = DuplicateTicks()
    more.set(b, in: h, ticked: false)
    more.set(a, in: h, ticked: true)
    let left = search(h).removing([3])
    more.removing([3], from: search(h))
    #expect(left.groups[0].copies.map { more.isTicked($0, in: left.groups[0]) } == [true, false, true])
}

/// Item 1 with a foreign copy left: the user's own copy the group keeps is the one left unticked.
@Test func trashLeavesAnOwnCopyUntickedBesideForeignOnes() {
    let a = copy("/Users/u/a", node: 1), b = copy("/Users/u/b", node: 2)
    let f = copy("/Users/u/f", node: 3, foreign: true)
    let g = group(a, b, f)
    var ticks = DuplicateTicks()
    ticks.set(b, in: g, ticked: false)
    ticks.set(b, in: g, ticked: true)
    ticks.set(f, in: g, ticked: false)
    #expect(g.copies.map { ticks.isTicked($0, in: g) } == [false, true, false])

    let remaining = search(g).removing([1])
    ticks.removing([1], from: search(g))
    let after = remaining.groups[0]
    #expect(after.original.node == 2)
    #expect(after.copies.map { ticks.isTicked($0, in: after) } == [false, false])
}

/// Item 3: a foreign copy left unticked does not let the user tick their last own copy, which the
/// Trash guard would refuse.
@Test func foreignCopyDoesNotCountAsTheOneThatStays() {
    let a = copy("/Users/u/a", node: 1), b = copy("/Users/u/b", node: 2)
    let f = copy("/Users/u/f", node: 3, foreign: true)
    let g = group(a, b, f)
    var ticks = DuplicateTicks()
    ticks.set(f, in: g, ticked: false)
    // a is unticked, b ticked, f unticked: a is the last own copy unticked.
    #expect(!ticks.canToggle(a, in: g))
    ticks.set(a, in: g, ticked: true)
    #expect(!ticks.isTicked(a, in: g))
    // b may be unticked, and then either own copy may be ticked, not both.
    ticks.set(b, in: g, ticked: false)
    #expect(ticks.canToggle(a, in: g))
    ticks.set(a, in: g, ticked: true)
    #expect(ticks.isTicked(a, in: g))
    #expect(!ticks.canToggle(b, in: g))
    // The foreign copy may be ticked while an own copy stays.
    #expect(ticks.canToggle(f, in: g))
}

/// Item 3: in a group of foreign copies only, the guard keeps every copy, so none may be ticked,
/// by hand or by the footer's "tick all".
@Test func allForeignGroupCannotBeTicked() {
    let f1 = copy("/Users/u/f1", node: 1, foreign: true), f2 = copy("/Users/u/f2", node: 2, foreign: true)
    let g = group(f1, f2)
    var ticks = DuplicateTicks()
    #expect(g.copies.allSatisfy { !ticks.isTicked($0, in: g) })
    #expect(g.copies.allSatisfy { !ticks.canToggle($0, in: g) })
    ticks.set(f1, in: g, ticked: true)
    ticks.set(f2, in: g, ticked: true)
    #expect(ticks.ticked(in: search(g)).isEmpty)

    // Nothing preselected anywhere: the footer ticks all, but no copy of the foreign group.
    let own = group(copy("/Users/u/a", node: 3), copy("/Users/u/b", node: 4, level: .caution))
    let found = search(g, own)
    #expect(ticks.bulkAction(of: found) == .tickAll)
    ticks.applyBulk(to: found)
    #expect(ticks.ticked(in: found).map(\.node) == [4])
}

// MARK: - Labels

/// Items 3 and 4: a foreign copy is labelled as such, and is never "(originale)", even when every
/// copy of its group is foreign.
@Test func copyRoles() {
    let mixed = group(copy("/Users/u/a", node: 1), copy("/Users/u/b", node: 2),
                      copy("/Users/u/f", node: 3, foreign: true))
    #expect(mixed.copies.map(mixed.role) == [.original, .copy, .foreign])

    let foreign = group(copy("/Users/u/f1", node: 4, foreign: true), copy("/Users/u/f2", node: 5, foreign: true))
    #expect(foreign.copies.map(foreign.role) == [.foreign, .foreign])
}

// MARK: - Review fixes

/// Ticks the user never touched stay as they were when a trash re-picks the original, even though
/// the preselection against the new original would differ.
@Test func untouchedTicksStayWhenTheOriginalIsPickedAgain() {
    let a = copy("/Users/u/Documents/x", node: 1, created: 1_577_836_800, clone: 100)
    let b = copy("/Users/u/Downloads/x", node: 2, created: 1_609_459_200, clone: 100)
    let c = copy("/Users/u/Work/x", node: 3, created: 1_609_459_200)
    let g = group(a, b, c)
    var ticks = DuplicateTicks()
    // b is a clone of the original a: unticked; c is ticked.
    #expect(g.copies.map(\.node) == [1, 2, 3])
    #expect(g.copies.map { ticks.isTicked($0, in: g) } == [false, false, true])

    ticks.removing([1], from: search(g))
    let after = search(g).removing([1]).groups[0]
    // c is the original now, and b no longer its clone: its preselection would flip both.
    #expect(after.copies.map(\.node) == [3, 2])
    #expect(after.preselected(b) && !after.preselected(c))
    #expect(after.copies.map { ticks.isTicked($0, in: after) } == [true, false])
}

/// A mixed group left with foreign copies only, through a trash, has nothing ticked or tickable.
@Test func groupBecomingAllForeignIsUnticked() {
    let a = copy("/Users/u/a", node: 1)
    let f1 = copy("/Users/u/f1", node: 2, foreign: true), f2 = copy("/Users/u/f2", node: 3, foreign: true)
    let g = group(a, f1, f2)
    var ticks = DuplicateTicks()
    #expect(g.copies.map { ticks.isTicked($0, in: g) } == [false, true, true])

    ticks.removing([1], from: search(g))
    let left = search(g).removing([1])
    let after = left.groups[0]
    #expect(after.isAllForeign)
    #expect(ticks.ticked(in: left).isEmpty)
    #expect(after.copies.allSatisfy { ticks.tickBlock($0, in: after) == .allForeign })
    #expect(after.copies.allSatisfy { after.role(of: $0) == .foreign })
    #expect(!ticks.canApplyBulk(to: left))
}

/// Why a tick is refused, for the checkbox's tooltip and VoiceOver's hint.
@Test func tickBlockReasons() {
    let a = copy("/Users/u/a", node: 1), b = copy("/Users/u/b", node: 2)
    let f = copy("/Users/u/f", node: 3, foreign: true)
    let mixed = group(a, b, f)
    var ticks = DuplicateTicks()
    ticks.set(f, in: mixed, ticked: false)
    #expect(ticks.tickBlock(a, in: mixed) == .lastOwnCopy)
    #expect(ticks.tickBlock(b, in: mixed) == nil)
    #expect(ticks.tickBlock(f, in: mixed) == nil)

    let foreign = group(copy("/Users/u/f1", node: 4, foreign: true), copy("/Users/u/f2", node: 5, foreign: true))
    #expect(foreign.copies.allSatisfy { ticks.tickBlock($0, in: foreign) == .allForeign })
}

/// A copy's own "Sposta nel Cestino…" is offered only when the guard can let it go: another of the
/// user's own copies stays.
@Test func copyMayTrashAloneWhileAnOwnCopyStays() {
    let a = copy("/Users/u/a", node: 1), b = copy("/Users/u/b", node: 2)
    let f1 = copy("/Users/u/f1", node: 3, foreign: true), f2 = copy("/Users/u/f2", node: 4, foreign: true)
    let two = group(a, b, f1)
    #expect(two.copies.allSatisfy(two.mayTrashAlone))
    let one = group(a, f1, f2)
    #expect(one.copies.map(one.mayTrashAlone) == [false, true, true])
    let none = group(f1, f2)
    #expect(none.copies.allSatisfy { !none.mayTrashAlone($0) })
}

/// The footer checkbox is enabled only when a click changes a tick.
@Test func bulkCheckboxNeedsSomethingToChange() {
    let foreign = group(copy("/Users/u/f1", node: 1, foreign: true), copy("/Users/u/f2", node: 2, foreign: true))
    let ticks = DuplicateTicks()
    #expect(!ticks.canApplyBulk(to: search(foreign)))

    let own = group(copy("/Users/u/a", node: 3), copy("/Users/u/b", node: 4))
    #expect(ticks.canApplyBulk(to: search(foreign, own)))
    var none = DuplicateTicks()
    none.set(own.copies[1], in: own, ticked: false)
    #expect(none.canApplyBulk(to: search(foreign, own)))
    #expect(!DuplicateTicks().canApplyBulk(to: search()))
}
