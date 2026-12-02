import Testing
@testable import MacSpaceCore

/// The notice's delays, each ended by hand and on its own: no real time involved.
@MainActor
final class SteppedDelays {
    private var pending: [CheckedContinuation<Void, Never>?] = []
    /// What each delay was asked to last, in the order they were armed.
    private(set) var asked: [Duration] = []

    func wait(_ duration: Duration) async {
        asked.append(duration)
        await withCheckedContinuation { pending.append($0) }
    }

    /// Ends the delay armed `index`-th (also one whose task was cancelled meanwhile: the notice must
    /// ignore it).
    func end(_ index: Int) async {
        await settle()  // armed delays reach their sleep first
        guard pending.indices.contains(index) else {
            Issue.record("no delay \(index): \(pending.count) armed")
            return
        }
        pending[index]?.resume()
        pending[index] = nil
        await settle()
    }
}

@MainActor
@Suite struct SlowWorkNoticeTests {
    let delays = SteppedDelays()
    let notice: SlowWorkNotice

    init() {
        let delays = delays
        notice = SlowWorkNotice(delay: .milliseconds(500), wait: { await delays.wait($0) })
    }

    @Test func nothingRunsOrShowsAtFirst() {
        #expect(!notice.isRunning)
        #expect(!notice.isShown)
    }

    @Test func workThatEndsBeforeTheDelayNeverShows() async {
        notice.begin()
        #expect(notice.isRunning)
        #expect(!notice.isShown)
        notice.end()
        #expect(!notice.isRunning)
        // Its delay ends afterwards: nothing is running, nothing to say.
        await delays.end(0)
        #expect(!notice.isShown)
    }

    @Test func workStillRunningAfterTheDelayShowsUntilItEnds() async {
        notice.begin()
        await settle()
        #expect(delays.asked == [.milliseconds(500)])
        #expect(!notice.isShown)
        await delays.end(0)
        #expect(notice.isShown)
        #expect(notice.isRunning)
        notice.end()
        #expect(!notice.isShown)
        #expect(!notice.isRunning)
    }

    @Test func overlappingWorkKeepsTheFirstDelayAndShowsUntilTheLastEnds() async {
        notice.begin()
        notice.begin()
        await settle()
        // One delay, the first work's: work that joins does not push the notice later.
        #expect(delays.asked.count == 1)
        notice.end()
        #expect(notice.isRunning)
        await delays.end(0)
        #expect(notice.isShown)
        notice.begin()
        notice.end()
        #expect(notice.isShown)
        notice.end()
        #expect(!notice.isShown)
        #expect(!notice.isRunning)
    }

    @Test func theDelayOfWorkThatEndedSaysNothingOfLaterWork() async {
        notice.begin()
        notice.end()
        notice.begin()
        await settle()
        #expect(delays.asked.count == 2)
        // The first work's delay ends late, while the second runs: not the second's yet.
        await delays.end(0)
        #expect(!notice.isShown)
        await delays.end(1)
        #expect(notice.isShown)
        notice.end()
        #expect(!notice.isShown)
    }

    @Test func workAfterAShownNoticeWaitsForItsOwnDelay() async {
        notice.begin()
        await delays.end(0)
        #expect(notice.isShown)
        notice.end()
        notice.begin()
        #expect(!notice.isShown)
        await delays.end(1)
        #expect(notice.isShown)
        notice.end()
    }

    @Test func cancelHidesAtOnceAndTheWorkStillCounts() async {
        notice.begin()
        notice.begin()
        await delays.end(0)
        #expect(notice.isShown)
        notice.cancel()
        #expect(!notice.isShown)
        // Only the notice goes: the work is still running, and still holds what waits for it.
        #expect(notice.isRunning)
        // More of it joins, and it all ends afterwards, as it does when its sheet has closed.
        notice.begin()
        notice.end()
        #expect(!notice.isShown)
        notice.end()
        #expect(notice.isRunning)
        notice.end()
        #expect(!notice.isShown)
        #expect(!notice.isRunning)
    }

    @Test func cancelBeforeTheDelayNeverShows() async {
        notice.begin()
        notice.cancel()
        await delays.end(0)
        #expect(!notice.isShown)
        #expect(notice.isRunning)
        notice.end()
        #expect(!notice.isShown)
        #expect(!notice.isRunning)
    }

    @Test func workAfterACancelledOneEndedIsNoticedAgain() async {
        notice.begin()
        notice.cancel()
        notice.end()
        notice.begin()
        await settle()
        #expect(delays.asked.count == 2)
        // The cancelled work's delay ends late, while the new work runs: not the new one's yet.
        await delays.end(0)
        #expect(!notice.isShown)
        await delays.end(1)
        #expect(notice.isShown)
        notice.end()
        #expect(!notice.isShown)
    }

    @Test func duringCountsTheWorkFromItsStartToItsReturn() async {
        let delays = delays
        let notice = notice
        let found = await notice.during {
            #expect(notice.isRunning)
            #expect(!notice.isShown)
            await delays.end(0)
            #expect(notice.isShown)
            return 7
        }
        #expect(found == 7)
        #expect(!notice.isRunning)
        #expect(!notice.isShown)
    }

    @Test func duringInsideDuringEndsWithTheOuterOne() async {
        let notice = notice
        await notice.during {
            await notice.during { #expect(notice.isRunning) }
            // The inner work returned, the outer still runs.
            #expect(notice.isRunning)
        }
        #expect(!notice.isRunning)
    }
}

// MARK: - The Trash sheet's status line

@Test func trashSheetStatusSaysTheMoveFirst() {
    for recheck in [false, true] {
        #expect(TrashSheetStatus.current(moving: true, movingSlowly: false, recheckShown: recheck, titleSaysChecking: false,
                                         changedBeforeMove: true, unavailableShown: true) == .moving)
        #expect(TrashSheetStatus.current(moving: true, movingSlowly: true, recheckShown: recheck, titleSaysChecking: false,
                                         changedBeforeMove: true, unavailableShown: true) == .movingSlowly)
    }
    // "Slowly" is the move's: without a move it says nothing.
    #expect(TrashSheetStatus.current(moving: false, movingSlowly: true, recheckShown: false, titleSaysChecking: false,
                                     changedBeforeMove: false, unavailableShown: false) == .checks)
}

@Test func trashSheetStatusSaysASlowRecheckOverWhatItWillSettle() {
    // The checks run again: what they find decides whether the Trash's reason or their own result
    // shows, so the line says them first.
    for unavailable in [false, true] {
        #expect(TrashSheetStatus.current(moving: false, movingSlowly: false, recheckShown: true,
                                         titleSaysChecking: false, changedBeforeMove: false,
                                         unavailableShown: unavailable) == .rechecking)
    }
}

@Test func trashSheetStatusKeepsTheChangedWarningThroughARecheck() {
    // The warning is why the checks run again, and it must be read: it stays up while they run and
    // after, never replaced by their line and then shown again.
    for recheck in [false, true] {
        for unavailable in [false, true] {
            #expect(TrashSheetStatus.current(moving: false, movingSlowly: false, recheckShown: recheck,
                                             titleSaysChecking: false, changedBeforeMove: true,
                                             unavailableShown: unavailable) == .changed)
        }
    }
}

@Test func trashSheetStatusLeavesTheFirstCheckToTheTitle() {
    // The title already reads "Controllo degli elementi…", with its spinner: not twice.
    #expect(TrashSheetStatus.current(moving: false, movingSlowly: false, recheckShown: true, titleSaysChecking: true,
                                     changedBeforeMove: false, unavailableShown: false) == .checks)
    #expect(TrashSheetStatus.current(moving: false, movingSlowly: false, recheckShown: true, titleSaysChecking: true,
                                     changedBeforeMove: false, unavailableShown: true) == .unavailable)
}

@Test func trashSheetStatusWithoutARecheckIsAsBefore() {
    #expect(TrashSheetStatus.current(moving: false, movingSlowly: false, recheckShown: false, titleSaysChecking: false,
                                     changedBeforeMove: true, unavailableShown: true) == .changed)
    #expect(TrashSheetStatus.current(moving: false, movingSlowly: false, recheckShown: false, titleSaysChecking: false,
                                     changedBeforeMove: false, unavailableShown: true) == .unavailable)
    #expect(TrashSheetStatus.current(moving: false, movingSlowly: false, recheckShown: false, titleSaysChecking: false,
                                     changedBeforeMove: false, unavailableShown: false) == .checks)
}
