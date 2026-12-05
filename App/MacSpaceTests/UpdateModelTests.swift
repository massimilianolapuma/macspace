import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// `UpdateModel`: the check for a new version (#105). No request is made and no page is opened:
/// the latest release is the answer the test gives, the store a `FakeUpdateStore`, the clock
/// fixed, and the page to open is recorded.
@MainActor
struct UpdateModelTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// What the model asked, opened and did.
    private final class World: @unchecked Sendable {
        var asked = 0
        var opened: [URL] = []
        var prepared: [String] = []
        var installed = 0
        var relaunched = 0
        /// What a download comes to; nil: it succeeds.
        var downloadFailure: UpdateFailure?
        var installFails = false
        /// Held requests: each waits here until the test lets it go.
        var gate: TestGate?
    }

    /// A model of version 0.3.0; `latest` nil: the request fails.
    private func model(latest: String?, store: FakeUpdateStore = FakeUpdateStore(), current: String? = "0.3.0",
                       canInstall: Bool = false, gate: TestGate? = nil) -> (UpdateModel, World) {
        let world = World()
        world.gate = gate
        let model = UpdateModel(current: current.flatMap(AppVersion.init), store: store, latestTag: {
            await MainActor.run { world.asked += 1 }
            _ = world.gate?.pass()
            guard let latest else { throw URLError(.notConnectedToInternet) }
            return latest
        }, canInstall: canInstall, prepare: { version, _ in
            world.prepared.append(version.text)
            if let failure = world.downloadFailure { return .failure(failure) }
            return .success(PreparedUpdate(version: version, install: {
                if world.installFails { throw UpdateFailure.replace }
                world.installed += 1
            }, discard: {}))
        }, relaunch: { world.relaunched += 1 }, now: { Self.now }, open: { world.opened.append($0) })
        return (model, world)
    }

    @Test func aLaunchThatFindsANewerVersionOwesTheNotice() async throws {
        let store = FakeUpdateStore()
        let (model, world) = model(latest: "v0.4.0", store: store)
        #expect(await model.checkAtLaunch())
        #expect(world.asked == 1)
        #expect(model.state == .available(try #require(AppVersion("0.4.0"))))
        #expect(model.notice?.text == "0.4.0")
        #expect(store.lastCheck == Self.now)
        // Kept for the launches that will not ask again today.
        #expect(store.foundVersion == "v0.4.0")
        #expect(store.noticeOwed == "v0.4.0")
    }

    @Test func aLaunchOnTheLatestVersionSaysNothing() async {
        let (model, _) = model(latest: "v0.3.0")
        await model.checkAtLaunch()
        #expect(model.state == .upToDate)
        #expect(model.notice == nil)
    }

    @Test func theLaunchCheckIsMadeOnceInARun() async {
        let (model, world) = model(latest: "v0.4.0")
        #expect(await model.checkAtLaunch())
        // A second window opens.
        #expect(await !model.checkAtLaunch())
        #expect(world.asked == 1)
    }

    @Test func aLaunchWithinADayOfTheLastAnswerDoesNotAsk() async {
        let store = FakeUpdateStore(lastCheck: Self.now.addingTimeInterval(-3600))
        let (model, world) = model(latest: "v0.4.0", store: store)
        await model.checkAtLaunch()
        #expect(world.asked == 0)
        #expect(model.state == .unknown)
        #expect(model.notice == nil)
    }

    @Test func aLaunchDoesNotAskWhenTheCheckIsOff() async {
        let (model, world) = model(latest: "v0.4.0", store: FakeUpdateStore(checksAtLaunch: false))
        await model.checkAtLaunch()
        #expect(world.asked == 0)
        // By hand it still does.
        await model.checkNow()
        #expect(world.asked == 1)
        #expect(model.state == .available(AppVersion("0.4.0")!))
    }

    @Test func aSkippedVersionShowsInSettingsWithoutANotice() async {
        let (model, _) = model(latest: "v0.4.0", store: FakeUpdateStore(skippedVersion: "0.4.0"))
        await model.checkAtLaunch()
        #expect(model.state == .available(AppVersion("0.4.0")!))
        #expect(model.notice == nil)
    }

    @Test func aVersionAfterTheSkippedOneIsToldAgain() async {
        let (model, _) = model(latest: "v0.5.0", store: FakeUpdateStore(skippedVersion: "0.4.0"))
        await model.checkAtLaunch()
        #expect(model.notice?.text == "0.5.0")
    }

    @Test func aLaunchThatGetsNoAnswerIsSilentAndAsksAgainNextTime() async {
        let store = FakeUpdateStore()
        let (model, _) = model(latest: nil, store: store)
        await model.checkAtLaunch()
        #expect(model.state == .unknown)
        #expect(model.notice == nil)
        // No answer, no day to wait.
        #expect(store.lastCheck == nil)
    }

    @Test func aCheckByHandSaysWhenItGetsNoAnswer() async {
        let (model, _) = model(latest: nil)
        await model.checkNow()
        #expect(model.state == .failed)
    }

    @Test func aTagThatIsNoVersionIsNoAnswer() async {
        let store = FakeUpdateStore()
        let (model, _) = model(latest: "nightly", store: store)
        await model.checkNow()
        #expect(model.state == .failed)
        #expect(store.lastCheck == nil)
    }

    @Test func aCheckByHandOwesNoNotice() async {
        let store = FakeUpdateStore()
        let (model, _) = model(latest: "v0.4.0", store: store)
        await model.checkNow()
        #expect(model.state == .available(AppVersion("0.4.0")!))
        #expect(model.notice == nil)
        #expect(store.noticeOwed == nil)
        #expect(store.lastCheck == Self.now)
    }

    /// A build that installs nothing (no update key): "Scarica" opens the releases page.
    @Test func withoutInstallingTheAnswerOpensTheReleasesPage() async {
        let (model, world) = model(latest: "v0.4.0")
        await model.checkAtLaunch()
        model.answer(.update)
        #expect(world.opened == [UpdateModel.downloadPage])
        #expect(model.notice == nil)
        await model.install()
        #expect(world.prepared.isEmpty)
    }

    @Test func anUpdateIsDownloadedThenInstalledAtTheRelaunchAskedFor() async {
        let store = FakeUpdateStore()
        let (model, world) = model(latest: "v0.4.0", store: store, canInstall: true)
        await model.checkAtLaunch()
        model.answer(.update)
        #expect(world.opened.isEmpty)
        #expect(store.noticeOwed == nil)
        await model.install()
        #expect(world.prepared == ["0.4.0"])
        #expect(model.state == .ready(AppVersion("0.4.0")!))
        // Nothing is swapped until the relaunch is asked for.
        #expect(world.installed == 0)
        #expect(world.relaunched == 0)
        model.relaunchToInstall()
        #expect(world.installed == 1)
        #expect(world.relaunched == 1)
    }

    @Test func aDownloadThatFailsSaysWhyAndCanBeTriedAgain() async {
        let (model, world) = model(latest: "v0.4.0", canInstall: true)
        await model.checkNow()
        world.downloadFailure = .signature
        await model.install()
        #expect(model.state == .installFailed(AppVersion("0.4.0")!, .signature))
        model.relaunchToInstall()
        #expect(world.relaunched == 0)
        world.downloadFailure = nil
        await model.install()
        #expect(model.state == .ready(AppVersion("0.4.0")!))
    }

    @Test func aSwapThatFailsDoesNotRelaunch() async {
        let (model, world) = model(latest: "v0.4.0", canInstall: true)
        await model.checkNow()
        await model.install()
        world.installFails = true
        model.relaunchToInstall()
        #expect(model.state == .installFailed(AppVersion("0.4.0")!, .replace))
        #expect(world.relaunched == 0)
    }

    @Test func aCheckDoesNotDisturbAnUpdateThatIsReady() async {
        let (model, world) = model(latest: "v0.4.0", canInstall: true)
        await model.checkNow()
        await model.install()
        await model.checkNow()
        #expect(world.asked == 1)
        #expect(model.state == .ready(AppVersion("0.4.0")!))
    }

    /// "Controlla ora" while the launch's check is still out: one request, told as asked by hand.
    @Test func aCheckByHandDuringTheLaunchCheckSaysWhenThereIsNoAnswer() async throws {
        let gate = TestGate()
        let (model, world) = model(latest: nil, gate: gate)
        let launch = Task { await model.checkAtLaunch() }
        try await waitUntil { world.asked == 1 }
        await model.checkNow()
        #expect(world.asked == 1)
        #expect(model.state == .checking)
        gate.open()
        _ = await launch.value
        #expect(model.state == .failed)
    }

    /// Two windows open at once: the second's check starts while the first's request is out.
    @Test func twoWindowsOpeningTogetherMakeOneLaunchCheck() async throws {
        let gate = TestGate()
        let (model, world) = model(latest: "v0.4.0", gate: gate)
        let first = Task { await model.checkAtLaunch() }
        try await waitUntil { world.asked == 1 }
        #expect(await !model.checkAtLaunch())
        gate.open()
        #expect(await first.value)
        #expect(world.asked == 1)
    }

    @Test func aLaunchADayAfterTheLastAnswerAsksAgain() async {
        let store = FakeUpdateStore(lastCheck: Self.now.addingTimeInterval(-UpdateCheck.interval))
        let (model, world) = model(latest: "v0.4.0", store: store)
        await model.checkAtLaunch()
        #expect(world.asked == 1)
        #expect(store.lastCheck == Self.now)
    }

    /// Found yesterday, "Più tardi": a launch within the day does not ask, and still shows it.
    @Test func whatTheLastCheckFoundShowsWithoutAskingAgain() async {
        let store = FakeUpdateStore(lastCheck: Self.now.addingTimeInterval(-3600), foundVersion: "v0.4.0")
        let (model, world) = model(latest: "v0.4.0", store: store)
        #expect(model.state == .available(AppVersion("0.4.0")!))
        await model.checkAtLaunch()
        #expect(world.asked == 0)
        #expect(model.state == .available(AppVersion("0.4.0")!))
        #expect(model.notice == nil)
    }

    /// The app quit before it could show the notice (behind a sheet): the next launch owes it.
    @Test func aNoticeNeverAnsweredIsOwedAtTheNextLaunch() async {
        let store = FakeUpdateStore(lastCheck: Self.now.addingTimeInterval(-3600), foundVersion: "v0.4.0", noticeOwed: "v0.4.0")
        let (model, world) = model(latest: "v0.4.0", store: store)
        await model.checkAtLaunch()
        #expect(world.asked == 0)
        #expect(model.notice?.text == "0.4.0")
        model.answer(.later)
        #expect(store.noticeOwed == nil)
    }

    /// Updated by hand meanwhile: what was found is no longer newer.
    @Test func aFoundVersionTheAppHasReachedIsForgotten() async {
        let store = FakeUpdateStore(lastCheck: Self.now.addingTimeInterval(-3600), foundVersion: "v0.3.0", noticeOwed: "v0.3.0")
        let (model, _) = model(latest: "v0.3.0", store: store)
        #expect(model.state == .unknown)
        #expect(model.notice == nil)
    }

    @Test func aCheckThatFindsTheAppUpToDateForgetsWhatWasFound() async {
        let store = FakeUpdateStore(foundVersion: "v0.4.0", noticeOwed: "v0.4.0")
        let (model, _) = model(latest: "v0.3.0", store: store, current: "0.3.0")
        await model.checkNow()
        #expect(model.state == .upToDate)
        #expect(store.foundVersion == nil)
        #expect(store.noticeOwed == nil)
        #expect(model.notice == nil)
    }

    @Test func aLaunchCheckWithoutAnAnswerKeepsWhatWasFound() async {
        let store = FakeUpdateStore(foundVersion: "v0.4.0")
        let (model, _) = model(latest: nil, store: store)
        await model.checkAtLaunch()
        #expect(model.state == .available(AppVersion("0.4.0")!))
    }

    @Test func laterLeavesTheVersionForAnotherLaunch() async {
        let store = FakeUpdateStore()
        let (model, world) = model(latest: "v0.4.0", store: store)
        await model.checkAtLaunch()
        model.answer(.later)
        #expect(model.notice == nil)
        #expect(store.skippedVersion == nil)
        #expect(world.opened.isEmpty)
        // Still shown in Settings.
        #expect(model.state == .available(AppVersion("0.4.0")!))
    }

    @Test func skipRemembersTheVersion() async {
        let store = FakeUpdateStore()
        let (model, _) = model(latest: "v0.4.0", store: store)
        await model.checkAtLaunch()
        model.answer(.skip)
        #expect(store.skippedVersion == "0.4.0")
        #expect(model.notice == nil)
    }

    @Test func turningTheLaunchCheckOffIsRemembered() {
        let store = FakeUpdateStore()
        let (model, _) = model(latest: "v0.4.0", store: store)
        model.checksAtLaunch = false
        #expect(!store.checksAtLaunch)
    }

    /// An app that does not know its own version cannot compare: it never asks.
    @Test func withoutItsOwnVersionTheAppNeverAsks() async {
        let (model, world) = model(latest: "v0.4.0", current: nil)
        await model.checkAtLaunch()
        await model.checkNow()
        #expect(world.asked == 0)
        #expect(model.state == .unknown)
    }
}
