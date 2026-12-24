import Testing
@testable import MacSpace

/// `AccessModel`: when a launch asks for Full Disk Access (#109). The access is a test's own flag
/// and the store a `FakeAccessStore`: neither the Mac's settings nor the app's defaults are touched.
@MainActor
struct AccessModelTests {
    /// The Mac's side: whether the access is given, and how often its pane was opened.
    private final class Mac {
        var granted: Bool
        var opened = 0
        init(granted: Bool) { self.granted = granted }
    }

    private func launch(_ mac: Mac, _ store: FakeAccessStore) -> AccessModel {
        AccessModel(store: store, check: { mac.granted }, open: { mac.opened += 1 })
    }

    @Test func asksUntilTheUserGoesOnWithout() {
        let mac = Mac(granted: false), store = FakeAccessStore()
        #expect(launch(mac, store).notice == .request)
        // Quit without an answer, or after only opening System Settings: asked again.
        let second = launch(mac, store)
        second.openSettings()
        #expect(mac.opened == 1)
        #expect(second.notice == .request)
        let third = launch(mac, store)
        #expect(third.notice == .request)
        third.goOnWithout()
        #expect(third.notice == nil)
        #expect(!third.isGranted)
        #expect(launch(mac, store).notice == nil)
        #expect(launch(mac, store).notice == nil)
    }

    @Test func withTheAccessNothingIsAsked() {
        let access = launch(Mac(granted: true), FakeAccessStore())
        #expect(access.isGranted)
        #expect(access.notice == nil)
    }

    /// An update drops the access: told once, whichever button answers.
    @Test(arguments: [false, true])
    func aLostAccessIsToldOnce(opensSettings: Bool) {
        let mac = Mac(granted: true), store = FakeAccessStore()
        _ = launch(mac, store)
        mac.granted = false
        // Quit before any answer: still owed.
        #expect(launch(mac, store).notice == .lost)
        let access = launch(mac, store)
        #expect(access.notice == .lost)
        if opensSettings {
            access.openSettings()
            // The sheet stays while the user is in System Settings.
            #expect(access.notice == .lost)
        } else {
            access.goOnWithout()
            #expect(access.notice == nil)
        }
        #expect(launch(mac, store).notice == nil)
    }

    /// The next update is another loss, also for someone who had gone on without before.
    @Test func givenAndLostAgainIsToldAgain() {
        let mac = Mac(granted: false), store = FakeAccessStore(declined: true)
        #expect(launch(mac, store).notice == nil)
        mac.granted = true
        _ = launch(mac, store)
        mac.granted = false
        #expect(launch(mac, store).notice == .lost)
    }

    @Test func givenWhileTheSheetIsUpClosesIt() {
        let mac = Mac(granted: false), store = FakeAccessStore(hadAccess: true)
        let access = launch(mac, store)
        access.openSettings()
        access.refresh()
        #expect(access.notice == .lost)
        mac.granted = true
        access.refresh()
        #expect(access.isGranted)
        #expect(access.notice == nil)
        // SwiftUI may still write the closed sheet's binding: that is no refusal.
        access.goOnWithout()
        // Remembered, so the next loss is told.
        mac.granted = false
        #expect(launch(mac, store).notice == .lost)
    }

    /// Taken away while the app is in use: Settings says so, no sheet interrupts.
    @Test func aLossWhileRunningRaisesNoSheet() {
        let mac = Mac(granted: true), store = FakeAccessStore()
        let access = launch(mac, store)
        mac.granted = false
        access.refresh()
        #expect(!access.isGranted)
        #expect(access.notice == nil)
        #expect(launch(mac, store).notice == .lost)
    }
}
