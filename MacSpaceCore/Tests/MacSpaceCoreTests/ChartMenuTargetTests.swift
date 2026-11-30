import Testing
@testable import MacSpaceCore

/// What a chart's context menu acts on (#47): the last hover target, kept while the menu opens,
/// dropped once it may no longer be what is under the pointer.
@Test func chartMenuTargetFollowsHoverAndSurvivesItsEnd() {
    let target = ChartMenuTarget.nothing.applying(.hovered(.node(4, hasChildren: true, preview: .hidden)))
    #expect(target == .node(4, hasChildren: true, preview: .hidden))
    // Opening the menu ends the hover: the target stays.
    #expect(target.applying(.hoverEnded) == .node(4, hasChildren: true, preview: .hidden))
}

@Test func chartMenuTargetDroppedWhenItsElementLeavesTheChart() {
    let target = ChartMenuTarget.node(4, hasChildren: true, preview: .hidden)
    // "Apri" on it: it became the center, no longer an element.
    #expect(target.applying(.chartChanged(shown: [7, 9])) == .nothing)
    // A refresh that keeps it.
    #expect(target.applying(.chartChanged(shown: [4, 7])) == target)
    // The center stays the center, whatever folder it shows.
    #expect(ChartMenuTarget.center.applying(.chartChanged(shown: [])) == .center)
}

@Test func chartMenuTargetDroppedAfterAMenuAction() {
    // The pointer is now where the menu item was, maybe over another element.
    #expect(ChartMenuTarget.node(4, hasChildren: false, preview: .available).applying(.menuActed) == .nothing)
    #expect(ChartMenuTarget.center.applying(.menuActed) == .nothing)
}

@Test func chartMenuTargetCarriesPreview() {
    let target = ChartMenuTarget.nothing.applying(.hovered(.node(4, hasChildren: false, preview: .cloudOnly)))
    #expect(target.applying(.hoverEnded) == .node(4, hasChildren: false, preview: .cloudOnly))
}
