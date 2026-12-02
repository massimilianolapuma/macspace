import AppKit
import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// The seam the tests replace, and the support they stand on: a mistake here would let a test
/// reach the owner's snapshots or Trash, leave its fixtures behind, or hang.
struct SupportTests {
    @Test func liveDependenciesAreTheRealOnes() {
        let live = ScanDependencies.live
        #expect(live.snapshots.url == SnapshotFolder.standard.url)
        #expect(live.diskActions is SystemDiskActions)
        #expect(live.changeHistory(nil) is SystemChangeHistory)
        #expect(live.changeHistory(.seconds(30)) is SystemChangeHistory)
        // The reader the model picks is the one the scan reads with.
        let sentinel = DirectoryListing(entries: [], isComplete: false, isFromSnapshot: true)
        let reader = live.listing { _ throws(DirectoryReadError) in sentinel }
        let listing = try? reader(DirectoryRequest(path: "/nowhere", device: 0, inode: 0))
        #expect(listing?.isComplete == false && listing?.isFromSnapshot == true)
    }

    @Test func throwawayFolderIsRemovedWhenTheTestThrows() {
        struct Failure: Error {}
        var base = ""
        do {
            let folder = try ThrowawayFolder()
            base = folder.scanRoot.deletingLastPathComponent().path(percentEncoded: false)
            let file = try folder.file("sub/a.bin", bytes: 16)
            #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
            #expect(FileManager.default.fileExists(atPath: folder.trash.path(percentEncoded: false)))
            throw Failure()
        } catch {}
        #expect(base.hasPrefix(NSHomeDirectory() + "/Library/Caches/MacSpaceTests-"))
        #expect(!FileManager.default.fileExists(atPath: base))
    }

    @Test func gateOpensByItselfAfterItsTimeout() async {
        let gate = GatedChangeHistory(timeout: .milliseconds(100))
        let clock = ContinuousClock()
        let began = clock.now
        // Off the test's own thread: `changes` blocks.
        let answers = await Task.detached {
            gate.changes(since: ChangeBaseline(eventID: 1, deviceUUIDs: [:]), under: ["/x"], devices: [:], within: nil)
        }.value
        let elapsed = clock.now - began
        // It held for its whole timeout, a fraction of a second too, and no longer.
        #expect(elapsed >= .milliseconds(100))
        #expect(elapsed < .seconds(2))
        #expect(gate.asked)
        #expect(gate.timedOut)
        #expect(answers == ["/x": .folders([])])
    }

    @Test func openReleasesAWaitingCall() async throws {
        let gate = GatedChangeHistory(timeout: .seconds(30))
        // Off the test's own thread: `changes` blocks.
        let waiting = Task.detached {
            gate.changes(since: ChangeBaseline(eventID: 1, deviceUUIDs: [:]), under: ["/x"], devices: [:], within: nil)
        }
        try await waitUntil { gate.asked }
        let clock = ContinuousClock()
        let opened = clock.now
        gate.open()
        let answers = await waiting.value
        // Promptly, long before the timeout.
        #expect(clock.now - opened < .seconds(2))
        #expect(!gate.timedOut)
        #expect(answers == ["/x": .folders([])])
    }

    @Test func fakeTrashMovesIntoItsFolderAndReturnsACleanPath() throws {
        let folder = try ThrowawayFolder()
        let file = try folder.file("sub/a.bin", bytes: 16).path(percentEncoded: false)
        let trash = FakeTrash(trash: folder.trash)
        let trashed = try #require(try trash.moveToTrash(file))
        #expect(trashed == folder.trash.path(percentEncoded: false) + "a.bin")
        #expect(!trashed.contains("//"))
        #expect(FileManager.default.fileExists(atPath: trashed))
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(trash.moved == [file])
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// A scan that never ends fails its test instead of hanging the run: `settle` gives up after
    /// its timeout, and still returns once the work does end.
    @MainActor @Test func settleGivesUpOnWorkThatNeverEnds() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("A/a.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path
        let gate = GatedChangeHistory(answer: .folders([root + "/A"]), timeout: .seconds(10))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (model, _) = try makeModel(history: gate)
        model.start(target)
        try await settle(model)

        // "Analizza": the refresh is held where it asks the history what changed.
        model.open(target, scanIfMissing: true)
        try await waitUntil { gate.asked }
        await #expect(throws: (any Error).self) { try await settle(model, timeout: .milliseconds(300)) }

        gate.open()
        try await settle(model)
        // The work was held by the gate until `open()`, not let through by its timeout.
        #expect(!gate.timedOut)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// The host these tests run in stays inert: `ContentView` in a window would read and write the
    /// owner's defaults and load the saved snapshots.
    @MainActor @Test func testHostOpensNoWindow() {
        #expect(NSApplication.shared.windows.filter(\.isVisible).isEmpty)
    }
}
