import Testing
@testable import MacSpaceCore

/// A chart's context menu while it is open (#83): the element it was opened on stays lit until it
/// closes, whatever the pointer does meanwhile, and a right-click on another element moves both
/// the menu and the light there.

private let a = ChartMenuTarget.node(4, hasChildren: false, preview: .available)
private let b = ChartMenuTarget.node(9, hasChildren: true, preview: .hidden)

private func menu(_ events: ChartMenuTarget.Event...) -> ChartMenu {
    var menu = ChartMenu()
    for event in events { menu.apply(event) }
    return menu
}

// MARK: Closed

@Test func chartMenuFollowsTheTargetRules() {
    // Closed, it is its target and nothing else (`ChartMenuTarget`).
    let hovered = menu(.hovered(a), .hoverEnded)
    #expect(hovered.target == a)
    #expect(!hovered.isOpen)
    #expect(hovered.held == .nothing)
    #expect(hovered.showsHover)
    #expect(menu(.hovered(a), .chartChanged(shown: [7])).target == .nothing)
    #expect(menu(.hovered(a), .menuActed).target == .nothing)
}

@Test func aMenuThatClosesWithoutHavingOpenedHereChangesNothing() {
    // Another menu of the window (the menu bar's, a list row's), or a click somewhere.
    #expect(menu(.hovered(a), .hoverEnded, .menuClosed) == menu(.hovered(a), .hoverEnded))
}

// MARK: Open

@Test func chartMenuHoldsTheElementItWasOpenedOn() {
    var open = menu(.hovered(a), .contextClicked(on: a), .menuOpened(on: a))
    #expect(open.isOpen)
    #expect(open.held == a)
    #expect(open.target == a)
    // The hover ending (the pointer went onto the menu) changes nothing.
    open.apply(.hoverEnded)
    #expect(open.held == a)
    // Closed without a choice: nothing is held, and the target is still what is under the pointer.
    open.apply(.menuClosed)
    #expect(!open.isOpen)
    #expect(open.held == .nothing)
    #expect(open.target == a)
}

@Test func chartMenuHoldsTheCenter() {
    #expect(menu(.hovered(.center), .menuOpened(on: .center)).held == .center)
}

@Test func chartMenuOpenedOnNoElementHoldsNothing() {
    // A merged element or empty space has no menu: nothing to hold, nothing to act on.
    let none = menu(.hovered(a), .menuOpened(on: .nothing))
    #expect(!none.isOpen)
    #expect(none.held == .nothing)
    #expect(none.target == .nothing)
}

@Test func theClickSaysWhatTheMenuIsOn() {
    // The hover last said `a`, and no hover event came since; the click itself is on `b`.
    let open = menu(.hovered(a), .hoverEnded, .contextClicked(on: b), .menuOpened(on: b))
    #expect(open.target == b)
    #expect(open.held == b)
    // Already at the click, before any menu opens.
    #expect(menu(.hovered(a), .hoverEnded, .contextClicked(on: b)).target == b)
}

@Test func hoverWhileTheMenuIsOpenMovesNeitherTheLightNorTheTarget() {
    // The pointer passes over `b` on its way: the menu is still `a`'s.
    var open = menu(.hovered(a), .menuOpened(on: a), .hovered(b))
    #expect(open.isOpen)
    #expect(open.held == a)
    #expect(open.target == a)
    // And nothing of the hover shows meanwhile: no light of its own, no card.
    #expect(!open.showsHover)
    // Once the menu is closed the hover is back, on what the pointer is over now.
    open.apply(.menuClosed)
    #expect(open.showsHover)
    #expect(open.held == .nothing)
    #expect(open.target == b)
}

@Test func chartMenuReopenedOnAnotherElementMovesThere() {
    // Menu open on `a`, right-click on `b`: the first menu closes, the click reaches the chart,
    // the second menu opens. No hover event told the chart the pointer went to `b`.
    var reopened = menu(.hovered(a), .menuOpened(on: a), .hoverEnded)
    reopened.apply(.menuClosed)
    reopened.apply(.contextClicked(on: b))
    #expect(reopened.target == b)
    #expect(reopened.held == .nothing)
    reopened.apply(.menuOpened(on: b))
    #expect(reopened.held == b)
    #expect(reopened.target == b)
}

@Test func chartMenuReopenedBeforeTheFirstOneSaysItClosed() {
    // The same, when the first menu's end is only told after the second one opened, or never:
    // the click alone ends the first menu's hold.
    var reopened = menu(.hovered(a), .menuOpened(on: a))
    reopened.apply(.contextClicked(on: b))
    #expect(reopened.target == b)
    #expect(reopened.held == .nothing)
    reopened.apply(.menuOpened(on: b))
    #expect(reopened.held == b)
    // Or with nothing but the second opening.
    let onlyOpened = menu(.hovered(a), .menuOpened(on: a), .menuOpened(on: b))
    #expect(onlyOpened.held == b)
    #expect(onlyOpened.target == b)
}

@Test func aClickOnNoElementEndsTheHold() {
    // A right-click on empty space while the menu is open: the menu is gone, nothing opens.
    let clicked = menu(.hovered(a), .menuOpened(on: a), .contextClicked(on: .nothing))
    #expect(!clicked.isOpen)
    #expect(clicked.held == .nothing)
    #expect(clicked.target == .nothing)
}

@Test func chartMenuLetsGoAfterAnAction() {
    let acted = menu(.hovered(a), .menuOpened(on: a), .menuActed)
    #expect(!acted.isOpen)
    #expect(acted.held == .nothing)
    // The pointer is where the menu item was: no target until it moves.
    #expect(acted.target == .nothing)
    // The menu's own end, before or after the action, changes nothing more.
    #expect(menu(.hovered(a), .menuOpened(on: a), .menuActed, .menuClosed) == acted)
    #expect(menu(.hovered(a), .menuOpened(on: a), .menuClosed, .menuActed) == acted)
}

@Test func chartMenuLetsGoWhenItsElementLeavesTheChart() {
    let gone = menu(.hovered(a), .menuOpened(on: a), .chartChanged(shown: [7, 9]))
    #expect(!gone.isOpen)
    #expect(gone.held == .nothing)
    #expect(gone.target == .nothing)
    // A refresh that keeps the element keeps it held.
    #expect(menu(.hovered(a), .menuOpened(on: a), .chartChanged(shown: [4, 7])).held == a)
    // What the pointer passed over meanwhile may go without the menu's element going.
    let passed = menu(.hovered(a), .menuOpened(on: a), .hovered(b), .chartChanged(shown: [4]))
    #expect(passed.held == a)
    #expect(passed.target == a)
}

// MARK: What the hover shows after an event

/// What the last of `events` asks of the hover.
private func change(after events: ChartMenuTarget.Event...) -> ChartMenu.HoverChange {
    var menu = ChartMenu()
    var change = ChartMenu.HoverChange.none
    for event in events { change = menu.apply(event) }
    return change
}

@Test func openingLightsTheElementAndClosingPutsTheHoverBackWhereThePointerIs() {
    #expect(change(after: .hovered(a), .menuOpened(on: a)) == .lightHeld)
    // Reopened on another element: that one is lit.
    #expect(change(after: .hovered(a), .menuOpened(on: a), .menuOpened(on: b)) == .lightHeld)
    // Closed, acted on, or its element gone: the hover is shown anew where the pointer really
    // is. The hover's own last reading is from before the menu.
    #expect(change(after: .hovered(a), .menuOpened(on: a), .menuClosed) == .followPointer)
    #expect(change(after: .hovered(a), .menuOpened(on: a), .menuActed) == .followPointer)
    #expect(change(after: .hovered(a), .menuOpened(on: a), .chartChanged(shown: [7])) == .followPointer)
}

@Test func aRightClickAlwaysPutsTheHoverWhereTheClickIs() {
    // The menu was open on `a` and the hover still says so; the click is on empty space: the
    // hover follows the click, so no card of `a` is left beside it.
    #expect(change(after: .hovered(a), .menuOpened(on: a), .contextClicked(on: .nothing)) == .followPointer)
    // The same when the first menu's end was told first, and when no menu was open at all: the
    // click's place is the pointer's, whatever the hover last said.
    #expect(change(after: .hovered(a), .menuOpened(on: a), .menuClosed, .contextClicked(on: .nothing)) == .followPointer)
    #expect(change(after: .hovered(a), .hoverEnded, .contextClicked(on: b)) == .followPointer)
}

@Test func whatMovesNothingOfTheHover() {
    // The hover itself, also while the menu is open (`showsHover` says whether it shows).
    #expect(change(after: .hovered(a)) == .none)
    #expect(change(after: .hovered(a), .menuOpened(on: a), .hovered(b)) == .none)
    #expect(change(after: .hovered(a), .menuOpened(on: a), .hoverEnded) == .none)
    // A menu that was not the chart's, or a click elsewhere: the chart's hover is its own.
    #expect(change(after: .hovered(a), .menuClosed) == .none)
    #expect(change(after: .hovered(a), .menuActed) == .none)
    // A menu told open on no element (nothing was held): nothing to do.
    #expect(change(after: .hovered(a), .menuOpened(on: .nothing)) == .none)
    // A refresh that keeps the menu's element.
    #expect(change(after: .hovered(a), .menuOpened(on: a), .chartChanged(shown: [4])) == .none)
}

@Test func aRightClickOnNoElementIsNotHandedOn() {
    // On empty space, a merged element, a gap: no menu. SwiftUI would open an empty one when
    // the menu it last had there had items, so the click stops at the chart.
    #expect(ChartMenu.passage(contextClickOn: .nothing, menuBuiltOn: a) == .drop)
    #expect(ChartMenu.passage(contextClickOn: .nothing, menuBuiltOn: .nothing) == .drop)
}

@Test func aRightClickOpensTheMenuBuiltOnItsElementOnly() {
    // The hover drew the menu on the element before the click: nothing to wait for.
    #expect(ChartMenu.passage(contextClickOn: a, menuBuiltOn: a) == .handOn)
    #expect(ChartMenu.passage(contextClickOn: .center, menuBuiltOn: .center) == .handOn)
    // A menu was open on `a` and the click is on `b`, or an item ran and the pointer stayed
    // (the menu is built on nothing): the click waits for the menu to be built on its element.
    #expect(ChartMenu.passage(contextClickOn: b, menuBuiltOn: a) == .hold)
    #expect(ChartMenu.passage(contextClickOn: a, menuBuiltOn: .nothing) == .hold)
    #expect(ChartMenu.passage(contextClickOn: .center, menuBuiltOn: b) == .hold)
    // The same element, drawn otherwise since (its preview came or went): its menu differs too.
    #expect(ChartMenu.passage(contextClickOn: .node(4, hasChildren: false, preview: .hidden), menuBuiltOn: a) == .hold)
}

// MARK: Whose menu

private let chart = (width: 600.0, height: 400.0)

@Test func aMenuIsTheChartsOwnWhenAContextClickOnTheChartOpensIt() {
    #expect(ChartMenu.isOwn(contextClick: true, sameWindow: true, verified: true, point: (x: 300, y: 200), size: chart))
    // Its edges are part of it.
    #expect(ChartMenu.isOwn(contextClick: true, sameWindow: true, verified: true, point: (x: 0, y: 0), size: chart))
    #expect(ChartMenu.isOwn(contextClick: true, sameWindow: true, verified: true, point: (x: 600, y: 400), size: chart))
}

@Test func aMenuIsNotTheChartsOwnOtherwise() {
    let inside = (x: 300.0, y: 200.0)
    // Opened by something else than a right or control click (the keyboard, a pop-up button).
    #expect(!ChartMenu.isOwn(contextClick: false, sameWindow: true, verified: true, point: inside, size: chart))
    // A click in another window, at a place that would be on this chart.
    #expect(!ChartMenu.isOwn(contextClick: true, sameWindow: false, verified: true, point: inside, size: chart))
    // A click beside the chart: a list row, the toolbar.
    #expect(!ChartMenu.isOwn(contextClick: true, sameWindow: true, verified: true, point: (x: 700, y: 200), size: chart))
    #expect(!ChartMenu.isOwn(contextClick: true, sameWindow: true, verified: true, point: (x: 300, y: -1), size: chart))
    #expect(!ChartMenu.isOwn(contextClick: true, sameWindow: true, verified: true, point: (x: 300, y: 400.5), size: chart))
    // The chart cannot tell yet where a click falls on it: it claims nothing.
    #expect(!ChartMenu.isOwn(contextClick: true, sameWindow: true, verified: false, point: inside, size: chart))
}

@Test func thePointerIsOnTheChartOnlyWhereTheChartIsInFront() {
    // Asked when a menu closes, to put the hover back where the pointer really is.
    let inside = (x: 300.0, y: 200.0)
    #expect(ChartMenu.isOnChart(inItsWindow: true, verified: true, point: inside, size: chart))
    // Another window is in front there (a sheet, another app), or the pointer is beside the chart.
    #expect(!ChartMenu.isOnChart(inItsWindow: false, verified: true, point: inside, size: chart))
    #expect(!ChartMenu.isOnChart(inItsWindow: true, verified: true, point: (x: -4, y: 200), size: chart))
    #expect(!ChartMenu.isOnChart(inItsWindow: true, verified: false, point: inside, size: chart))
}

@Test func aClicksPlaceIsTrustedOnceItAgreesWithThePointers() {
    // The same pointer, as the hover gives it and as worked out for a click: the same place.
    #expect(ChartMenu.geometryAgrees((x: 120, y: 80), (x: 120, y: 80)))
    #expect(ChartMenu.geometryAgrees((x: 120, y: 80), (x: 120.6, y: 79.2)))
    // Off by more than the pointer moves between the two readings at rest: not the same place.
    #expect(!ChartMenu.geometryAgrees((x: 120, y: 80), (x: 123, y: 80)))
    #expect(!ChartMenu.geometryAgrees((x: 120, y: 80), (x: 120, y: 320)))
}
