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
        #expect(clock.now - began < .seconds(2))
        #expect(gate.asked)
        #expect(answers == ["/x": .folders([])])
    }

    /// The host these tests run in stays inert: `ContentView` in a window would read and write the
    /// owner's defaults and load the saved snapshots.
    @MainActor @Test func testHostOpensNoWindow() {
        #expect(NSApplication.shared.windows.filter(\.isVisible).isEmpty)
    }
}
