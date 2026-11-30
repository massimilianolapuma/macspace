import Testing
@testable import MacSpaceCore

/// The expanded list's paging (#55, final review I4): one request at a time, a reload supersedes
/// what is in flight, pages from another tree state never mix.

private func rows(_ range: Range<Int>) -> [NodeRow] {
    range.map { NodeRow(id: NodeID($0), name: "f\($0)", size: 1, kind: .file, flags: [], hasChildren: false) }
}

private func page(_ range: Range<Int>, total: Int = 2000, revision: Int = 1) -> ChildPage {
    ChildPage(rows: rows(range), verdicts: [:], total: total, revision: revision)
}

@Test func expandedListAppendsPagesInOrder() throws {
    var list = ExpandedList()
    let first = try issued(list.request(through: 0, page: 500))
    #expect(first.offset == 0 && first.limit == 500)
    #expect(list.request(through: 0, page: 500) == nil)   // one at a time
    #expect(list.receive(page(0..<500), for: first) == .applied)
    let second = try issued(list.request(through: 500, page: 500))
    #expect(second.offset == 500 && second.limit == 500)
    #expect(list.receive(page(500..<1000), for: second) == .applied)
    #expect(list.rows.map(\.id) == rows(0..<1000).map(\.id))
    #expect(list.request(through: 999, page: 500) == nil)   // already loaded
}

@Test func expandedListLoadsThroughAnIndex() throws {
    var list = ExpandedList()
    let request = try issued(list.request(through: 1300, page: 500))
    #expect(request.offset == 0 && request.limit == 1301)
}

@Test func expandedListReloadSupersedesAnAppendInFlight() throws {
    var list = ExpandedList()
    let first = try issued(list.request(through: 0, page: 500))
    _ = list.receive(page(0..<500), for: first)
    let more = try issued(list.request(through: 500, page: 500))   // the end came on screen
    let reload = list.reload(page: 500)                                 // a refresh landed meanwhile
    #expect(reload.offset == 0 && reload.limit == 500)
    #expect(list.receive(page(500..<1000), for: more) == .dropped)
    #expect(list.receive(page(0..<500, revision: 2), for: reload) == .applied)
    // What the screen asked for before the reload is asked for again.
    let again = try issued(list.request(through: list.wanted, page: 500))
    #expect(again.offset == 500)
}

@Test func expandedListPageFromAnotherTreeStateAsksForAReload() throws {
    var list = ExpandedList()
    let first = try issued(list.request(through: 0, page: 500))
    _ = list.receive(page(0..<500, revision: 1), for: first)
    let more = try issued(list.request(through: 500, page: 500))
    // The tree changed between the two pages: their rows may overlap or leave a gap.
    #expect(list.receive(page(499..<999, revision: 2), for: more) == .needsReload)
    #expect(list.rows.count == 500)
    #expect(Set(list.rows.map(\.id)).count == list.rows.count)
}

@Test func expandedListReloadKeepsWhatWasLoaded() throws {
    var list = ExpandedList()
    let first = try issued(list.request(through: 1200, page: 500))
    _ = list.receive(page(0..<1201), for: first)
    let reload = list.reload(page: 500)
    #expect(reload.offset == 0 && reload.limit == 1201)
}

private func issued(_ request: ExpandedList.Request?) throws -> ExpandedList.Request { try #require(request) }
