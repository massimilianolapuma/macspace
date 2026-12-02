import Testing
@testable import MacSpaceCore

/// A chart's context menu while it is open (#83): opening it ends the hover, and the hover's
/// highlight with it, so the chart keeps the menu's target lit until the menu closes.

private let file = ChartMenuTarget.node(4, hasChildren: false, preview: .available)

private func menu(_ events: ChartMenuTarget.Event...) -> ChartMenu {
    var menu = ChartMenu()
    for event in events { menu.apply(event) }
    return menu
}

@Test func chartMenuFollowsTheTargetRules() {
    // Closed, it is its target and nothing else (`ChartMenuTarget`).
    let hovered = menu(.hovered(file), .hoverEnded)
    #expect(hovered.target == file)
    #expect(!hovered.isOpen)
    #expect(hovered.held == .nothing)
    #expect(menu(.hovered(file), .chartChanged(shown: [7])).target == .nothing)
    #expect(menu(.hovered(file), .menuActed).target == .nothing)
}

@Test func chartMenuHoldsItsTargetWhileOpen() {
    // The hover ends as the menu opens: the element it acts on stays lit.
    var open = menu(.hovered(file), .hoverEnded, .menuOpened)
    #expect(open.isOpen)
    #expect(open.held == file)
    // Closed without a choice: nothing is lit, and the target is still what is under the pointer.
    open.apply(.menuClosed)
    #expect(!open.isOpen)
    #expect(open.held == .nothing)
    #expect(open.target == file)
    // A second right-click without moving the pointer opens it on the same element.
    open.apply(.menuOpened)
    #expect(open.held == file)
}

@Test func chartMenuHoldsItsTargetWhicheverComesFirst() {
    // The menu says it opened before the hover says it ended.
    let open = menu(.hovered(file), .menuOpened, .hoverEnded)
    #expect(open.isOpen)
    #expect(open.held == file)
}

@Test func chartMenuHoldsTheCenter() {
    #expect(menu(.hovered(.center), .hoverEnded, .menuOpened).held == .center)
}

@Test func chartMenuWithNoTargetNeverOpens() {
    // A merged element or empty space has no menu: whatever opened is not the chart's.
    let none = menu(.hovered(.nothing), .hoverEnded, .menuOpened)
    #expect(!none.isOpen)
    #expect(none.held == .nothing)
}

@Test func chartMenuLetsGoAfterAnAction() {
    let acted = menu(.hovered(file), .hoverEnded, .menuOpened, .menuActed)
    #expect(!acted.isOpen)
    #expect(acted.held == .nothing)
    #expect(acted.target == .nothing)
    // The menu's own end changes nothing more.
    #expect(menu(.hovered(file), .hoverEnded, .menuOpened, .menuActed, .menuClosed) == acted)
}

@Test func chartMenuLetsGoWhenItsElementLeavesTheChart() {
    let gone = menu(.hovered(file), .hoverEnded, .menuOpened, .chartChanged(shown: [7, 9]))
    #expect(!gone.isOpen)
    #expect(gone.held == .nothing)
    // A refresh that keeps the element keeps it lit.
    #expect(menu(.hovered(file), .hoverEnded, .menuOpened, .chartChanged(shown: [4, 7])).held == file)
}

@Test func chartMenuLetsGoWhenThePointerIsBack() {
    // The pointer moves over the chart again: the hover shows what it is over from here on.
    let other = ChartMenuTarget.node(9, hasChildren: true, preview: .hidden)
    let back = menu(.hovered(file), .hoverEnded, .menuOpened, .hovered(other))
    #expect(!back.isOpen)
    #expect(back.held == .nothing)
    #expect(back.target == other)
}

@Test func aMenuThatClosesWithoutHavingOpenedHereChangesNothing() {
    // Another menu of the window (the menu bar's, a list row's).
    let closed = menu(.hovered(file), .hoverEnded, .menuClosed)
    #expect(closed == menu(.hovered(file), .hoverEnded))
}

@Test func aMenuIsTheChartsOwnWhenAContextClickOpensItOverTheChart() {
    let here = (x: 300.0, y: 200.0)
    // The pointer is over the chart.
    #expect(ChartMenu.isOwn(contextClick: true, hovering: true, pointer: here, lastSeen: here))
    // The hover has already ended (the menu ended it, or one closed a moment ago): the pointer
    // is still where the chart last saw it.
    #expect(ChartMenu.isOwn(contextClick: true, hovering: false, pointer: here, lastSeen: here))
    #expect(ChartMenu.isOwn(contextClick: true, hovering: false, pointer: (x: 300.4, y: 199.7), lastSeen: here))
}

@Test func aMenuIsNotTheChartsOwnOtherwise() {
    let here = (x: 300.0, y: 200.0)
    // Opened by something else than a right or control click (the keyboard, a pop-up button).
    #expect(!ChartMenu.isOwn(contextClick: false, hovering: true, pointer: here, lastSeen: here))
    // The pointer left the chart and right-clicked elsewhere (a list row).
    #expect(!ChartMenu.isOwn(contextClick: true, hovering: false, pointer: (x: 900, y: 200), lastSeen: here))
    #expect(!ChartMenu.isOwn(contextClick: true, hovering: false, pointer: (x: 300, y: 203), lastSeen: here))
    // The pointer was never over the chart.
    #expect(!ChartMenu.isOwn(contextClick: true, hovering: false, pointer: here, lastSeen: nil))
}
