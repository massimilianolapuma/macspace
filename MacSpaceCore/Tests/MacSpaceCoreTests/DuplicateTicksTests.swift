import Testing
@testable import MacSpaceCore

// The duplicates section's rules (#80): what is ticked, what may be ticked, how a copy is labelled,
// and which group is which across a trash.

private func copy(_ path: String, node: NodeID, created: Int64 = 1_577_836_800, foreign: Bool = false,
                  level: SafetyLevel = .normal) -> DuplicateCopy {
    DuplicateCopy(node: node, path: path,
                  record: FileAttributes(inode: UInt64(node), length: 5_000_000, modifiedSeconds: 0,
                                         modifiedNanoseconds: 0, created: created, cloneID: UInt64(node),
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
