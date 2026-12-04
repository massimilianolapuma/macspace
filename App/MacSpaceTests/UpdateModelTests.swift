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

    /// What the model asked and opened.
    private final class World: @unchecked Sendable {
        var asked = 0
        var opened: [URL] = []
    }

    /// A model of version 0.3.0; `latest` nil: the request fails.
    private func model(latest: String?, store: FakeUpdateStore = FakeUpdateStore(),
                       current: String? = "0.3.0") -> (UpdateModel, World) {
        let world = World()
        let model = UpdateModel(current: current.flatMap(AppVersion.init), store: store, latestTag: {
            await MainActor.run { world.asked += 1 }
            guard let latest else { throw URLError(.notConnectedToInternet) }
            return latest
        }, now: { Self.now }, open: { world.opened.append($0) })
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
        let (model, _) = model(latest: "v0.4.0")
        await model.checkNow()
        #expect(model.state == .available(AppVersion("0.4.0")!))
        #expect(model.notice == nil)
    }

    @Test func downloadOpensTheReleasesPage() async {
        let (model, world) = model(latest: "v0.4.0")
        await model.checkAtLaunch()
        model.answer(.download)
        #expect(world.opened == [UpdateModel.downloadPage])
        #expect(model.notice == nil)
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
