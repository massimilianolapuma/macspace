import Testing
@testable import MacSpaceCore

/// The footer checkbox of a suggestion section (#45): its state, and what a click on it does.
@Test func bulkTickState() {
    #expect(BulkTick.state(ticked: 0, of: 0) == .none)
    #expect(BulkTick.state(ticked: 0, of: 5) == .none)
    #expect(BulkTick.state(ticked: 3, of: 5) == .some)
    #expect(BulkTick.state(ticked: 5, of: 5) == .all)
}

@Test func bulkTickAction() {
    #expect(BulkTick.action(for: .all, preselected: 2) == .untickAll)
    #expect(BulkTick.action(for: .some, preselected: 0) == .untickAll)
    #expect(BulkTick.action(for: .none, preselected: 2) == .restorePreselection)
    // Nothing preselected (every item "Da controllare"): going back would do nothing.
    #expect(BulkTick.action(for: .none, preselected: 0) == .tickAll)
}
