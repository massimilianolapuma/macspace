import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// A refresh ("Analizza" on a tree this launch scanned) that is stopped (#81): by "Interrompi"
/// (`cancel`) or by the request that replaces it, at each place a test can hold it. The shown tree
/// stays, nothing says an update still runs, and the next request neither waits for the stopped
/// one's history query nor finds anything of it left. Serialized: each test runs whole scans on
/// the main actor, and waits on the model's own work.
@Suite(.serialized) @MainActor
struct RefreshCancelTests {
    /// A throwaway folder with `A/old.bin`, `A/gone.bin` and `B/old.bin`, its target and the path
    /// the model scans it at.
    private func fixture() throws -> (folder: ThrowawayFolder, target: ScanTarget, root: String) {
        let folder = try ThrowawayFolder()
        try folder.file("A/old.bin", bytes: 4096)
        try folder.file("A/gone.bin", bytes: 4096)
        try folder.file("B/old.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        return (folder, target, ScanModel.root(of: target).path)
    }

    /// Scans `target` to its end, then changes the disk behind the model's back: `A/new.bin` and
    /// `B/new.bin` appear, `A/gone.bin` goes. The tree on screen is the one from before; returned.
    private func scanThenChangeTheDisk(_ model: ScanModel, _ target: ScanTarget, in folder: ThrowawayFolder,
                                       root: String) async throws -> ScanStore {
        model.start(target)
        try await settle(model)
        guard let summary = finished(model), !summary.wasCancelled else {
            Issue.record("the first scan did not end: \(model.phase)")
            throw FirstScanFailed()
        }
        try folder.file("A/new.bin", bytes: 4096)
        try folder.file("B/new.bin", bytes: 4096)
        try folder.remove("A/gone.bin")
        let store = try #require(model.store)
        try await expectTheTreeFromBefore(store, root: root)
        return store
    }

    private struct FirstScanFailed: Error {}

    /// The summary of the scan the model shows as ended, if any.
    private func finished(_ model: ScanModel) -> ScanSummary? {
        if case let .done(summary) = model.phase { summary } else { nil }
    }

    /// `store` is the tree as first scanned: nothing of the disk's later changes is in it.
    private func expectTheTreeFromBefore(_ store: ScanStore, root: String) async throws {
        #expect(await store.node(atPath: root + "/A/gone.bin") != nil)
        #expect(await store.node(atPath: root + "/A/new.bin") == nil)
    }

    /// "Analizza" runs to its end and the tree on screen is brought up to date: folder A, the one
    /// the history names, is as the disk has it now.
    private func expectAnalizzaWorks(_ model: ScanModel, _ target: ScanTarget, root: String,
                                     replacing old: ScanStore) async throws {
        model.open(target, scanIfMissing: true)
        try await settle(model)
        let store = try #require(model.store)
        #expect(store !== old)
        #expect(await store.node(atPath: root + "/A/new.bin") != nil)
        #expect(await store.node(atPath: root + "/A/gone.bin") == nil)
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        try await waitUntil { model.trashUnavailableReason == nil }
    }

    // MARK: Held where the history is asked what changed

    @Test func cancelWhileTheHistoryIsAskedKeepsTheTreeAndTheNextAnalizzaWorks() async throws {
        let (folder, target, root) = try fixture()
        let gate = GatedChangeHistory(answer: .folders([root + "/A"]))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (model, _) = try makeModel(history: gate)
        let old = try await scanThenChangeTheDisk(model, target, in: folder, root: root)

        model.open(target, scanIfMissing: true)
        // The refresh is held where it asks the history what changed.
        try await waitUntil { model.update == .refresh && gate.asked }
        model.cancel()
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        gate.open()
        try await settle(model)

        // The cancelled refresh, ending, put nothing back and installed nothing.
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        #expect(model.store === old)
        try await expectTheTreeFromBefore(old, root: root)
        // The refresh was held by the gate until `open()`, not let through by its timeout.
        #expect(!gate.timedOut)

        try await expectAnalizzaWorks(model, target, root: root, replacing: old)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// "Interrompi" in the same turn as "Analizza": the refresh's task has not run yet.
    @Test func cancelBeforeTheRefreshRunsAsksNothingAndTheNextAnalizzaWorks() async throws {
        let (folder, target, root) = try fixture()
        let gate = GatedChangeHistory(answer: .folders([root + "/A"]))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (model, _) = try makeModel(history: gate)
        let old = try await scanThenChangeTheDisk(model, target, in: folder, root: root)

        model.open(target, scanIfMissing: true)
        model.cancel()
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        try await settle(model)

        // The refresh never started: it showed no update and never asked the history.
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        #expect(!gate.asked)
        #expect(model.store === old)
        try await expectTheTreeFromBefore(old, root: root)

        gate.open()
        try await expectAnalizzaWorks(model, target, root: root, replacing: old)
        #expect(gate.asked)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// Another folder picked while a refresh runs (`ContentView` then asks for its scan): the
    /// refresh is replaced, not cancelled by "Interrompi", so only the refresh itself can take its
    /// "update running" state down. Left up, the toolbar would keep "Interrompi" and its spinner
    /// and the Trash would stay unavailable after the other folder's scan.
    @Test func pickingAnotherFolderDuringARefreshLeavesNoUpdateBehind() async throws {
        let (folder, target, root) = try fixture()
        let other = try ThrowawayFolder()
        try other.file("elsewhere.bin", bytes: 4096)
        let otherTarget = ScanTarget.folder(other.scanRoot)
        let otherRoot = ScanModel.root(of: otherTarget).path
        let gate = GatedChangeHistory(answer: .folders([root + "/A"]))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (model, _) = try makeModel(history: gate)
        let old = try await scanThenChangeTheDisk(model, target, in: folder, root: root)

        model.open(target, scanIfMissing: true)
        try await waitUntil { model.update == .refresh && gate.asked }
        model.open(otherTarget, scanIfMissing: true)
        // Replaced, the refresh still says it runs until it has ended: this gate does not end on
        // cancellation, the test lets it through.
        #expect(model.update == .refresh)
        gate.open()
        try await settle(model)

        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        // The other folder's scan ran as any scan, and the Trash is available on it.
        let store = try #require(model.store)
        #expect(store !== old)
        #expect(await store.node(atPath: otherRoot + "/elsewhere.bin") != nil)
        #expect(finished(model)?.wasCancelled == false)
        try await waitUntil { model.trashUnavailableReason == nil }
        #expect(!gate.timedOut)
        // The fixtures go with the folders: they live until here.
        withExtendedLifetime((folder, other)) {}
    }

    /// Another target picked quietly while a refresh waits on the history (`TargetModel` after a
    /// rename, or a pick while nothing runs): a folder without a snapshot, opened without a scan,
    /// so the work that replaces the refresh starts nothing and never reaches an update's end.
    /// The refresh's "update running" state still goes (#93): no "Interrompi", no "Aggiornamento
    /// in corso…", the Trash available again on the tree that stays.
    @Test func aQuietPickDuringARefreshLeavesNoUpdateBehind() async throws {
        let (folder, target, root) = try fixture()
        let elsewhere = try ThrowawayFolder()
        let gate = GatedChangeHistory(answer: .folders([root + "/A"]))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (model, _) = try makeModel(history: gate)
        let old = try await scanThenChangeTheDisk(model, target, in: folder, root: root)

        model.open(target, scanIfMissing: true)
        try await waitUntil { model.update == .refresh && gate.asked }
        model.open(.folder(elsewhere.scanRoot), scanIfMissing: false)
        gate.open()
        try await settle(model)

        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        #expect(!model.isScanning)
        // Nothing replaced the tree on screen: it is the first scan's, as it was.
        #expect(model.store === old)
        try await expectTheTreeFromBefore(old, root: root)
        try await waitUntil { model.trashUnavailableReason == nil }
        #expect(!gate.timedOut)
        // The fixtures go with the folders: they live until here.
        withExtendedLifetime((folder, elsewhere)) {}
    }

    // MARK: Held in the swap

    /// How a refresh is stopped.
    enum Stop: CaseIterable {
        /// "Interrompi".
        case interrompi
        /// A request that replaces it and starts nothing itself: a folder without a snapshot,
        /// opened as at launch.
        case anotherRequest
    }

    /// The refresh has scanned to its end and is replacing the shown tree by its own (`swap`),
    /// which waits on the shown store. Stopped there, it installs nothing: the shown tree, its
    /// scan's summary and its saved snapshot stay as they were (before #81 the finished tree was
    /// installed, judged and saved after "Interrompi").
    ///
    /// The shown store is kept busy by an environment update that waits at a gate
    /// (`HeldStoreEnvironment`), so the swap cannot get past its first question to it. The stop
    /// lands once the refresh has left its scan behind, uncancelled (it then hands its new store
    /// the model's environment, a fresh one in place of the held one): before the swap's first
    /// look at its task, or while it waits on the shown store. Both must refuse.
    @Test(arguments: Stop.allCases)
    func aRefreshStoppedInItsSwapInstallsNothing(_ stop: Stop) async throws {
        let (folder, target, root) = try fixture()
        let elsewhere = try ThrowawayFolder()
        let gate = GatedChangeHistory(answer: .folders([root + "/A"]))
        let hold = TestGate()
        // Also when the test throws: nothing stays waiting at either gate.
        defer {
            gate.open()
            hold.open()
        }
        let (model, snapshots) = try makeModel(history: gate)
        let old = try await scanThenChangeTheDisk(model, target, in: folder, root: root)
        let firstScan = try #require(finished(model))
        let savedBefore = SnapshotFiles.inodes(in: snapshots)
        try #require(savedBefore.count == 1)

        model.open(target, scanIfMissing: true)
        try await waitUntil { model.update == .refresh && gate.asked }
        // The shown store is now busy judging, held at `hold`.
        model.updateEnvironment(HeldStoreEnvironment.environment(gate: hold))
        try await waitUntil { hold.asked }
        #expect(HeldStoreEnvironment.isHeld(model.environment))
        // The refresh goes on: it scans what changed, then reaches the swap.
        gate.open()
        try await waitUntil { !HeldStoreEnvironment.isHeld(model.environment) }
        #expect(model.update == .refresh)

        switch stop {
        case .interrompi: model.cancel()
        case .anotherRequest: model.open(.folder(elsewhere.scanRoot), scanIfMissing: false)
        }
        hold.open()
        try await settle(model)
        try await waitUntil { model.environmentUpdates == 0 }

        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        #expect(model.store === old)
        try await expectTheTreeFromBefore(old, root: root)
        // Neither judged again as a scan's end nor saved: the first scan's summary and file stay.
        #expect(finished(model)?.duration == firstScan.duration)
        #expect(SnapshotFiles.inodes(in: snapshots) == savedBefore)
        // Both were held until opened here, not let through by their timeouts.
        #expect(!gate.timedOut)
        #expect(!hold.timedOut)

        try await expectAnalizzaWorks(model, target, root: root, replacing: old)
        // The fixtures go with the folders: they live until here.
        withExtendedLifetime((folder, elsewhere)) {}
    }

    // MARK: A history query that ends when its task is cancelled

    /// The real history's query ends within 50 ms of its task's cancellation
    /// (`SystemChangeHistory.wait`, core's `aWaitEndsWhenItsTaskIsCancelled`); the model's part is
    /// to cancel that task, which is not its own (the query runs detached), with the refresh.
    /// `CancellableChangeHistory` waits as the real one does, for 30 s if never cancelled.
    @Test func cancelEndsTheHistoryQueryAtOnce() async throws {
        let (folder, target, root) = try fixture()
        let history = CancellableChangeHistory(answer: .folders([root + "/A"]))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { history.gate.open() }
        let (model, _) = try makeModel(history: history)
        let old = try await scanThenChangeTheDisk(model, target, in: folder, root: root)

        model.open(target, scanIfMissing: true)
        try await waitUntil { model.update == .refresh && history.gate.asked }
        model.cancel()
        // Never opened: the query ends because the refresh's cancellation reached its task.
        try await settle(model, timeout: .seconds(10))

        #expect(history.gate.cancelled)
        #expect(!history.gate.timedOut)
        #expect(model.update == nil)
        #expect(model.store === old)
        try await expectTheTreeFromBefore(old, root: root)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// "Analisi completa" asked while a refresh waits on the history: it starts once the refresh
    /// it replaces has ended, so it must not wait out that refresh's query (up to 30 s).
    @Test func aRequestThatReplacesARefreshDoesNotWaitForItsHistoryQuery() async throws {
        let (folder, target, root) = try fixture()
        let history = CancellableChangeHistory(answer: .folders([root + "/A"]))
        // Also when the test throws: nothing stays waiting at the gate.
        defer { history.gate.open() }
        let (model, _) = try makeModel(history: history)
        let old = try await scanThenChangeTheDisk(model, target, in: folder, root: root)

        model.open(target, scanIfMissing: true)
        try await waitUntil { model.update == .refresh && history.gate.asked }
        model.fullScan(target)
        // Never opened: the full scan runs to its end long before the query's 30 s.
        try await settle(model, timeout: .seconds(10))

        #expect(history.gate.cancelled)
        #expect(!history.gate.timedOut)
        #expect(model.update == nil)
        #expect(model.updateProgress == nil)
        // The whole folder was read again: B too, which the history did not name.
        let store = try #require(model.store)
        #expect(store !== old)
        #expect(await store.node(atPath: root + "/A/new.bin") != nil)
        #expect(await store.node(atPath: root + "/B/new.bin") != nil)
        #expect(await store.node(atPath: root + "/A/gone.bin") == nil)
        #expect(finished(model)?.wasCancelled == false)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }
}

/// Whose snapshot the folder slot holds (#81): there is one file for the last folder scanned, and
/// a model shows it only for that folder. Another folder's is left for its folder until a scan of
/// the folder picked ends and is saved; what is not a folder's snapshot at all is removed.
/// Serialized: each test runs whole scans on the main actor, and waits on the models' own work.
@Suite(.serialized) @MainActor
struct FolderSnapshotSlotTests {
    /// A throwaway folder holding `name`, its target and the path the model scans it at.
    private func folder(holding name: String) throws -> (folder: ThrowawayFolder, target: ScanTarget, root: String) {
        let folder = try ThrowawayFolder()
        try folder.file(name, bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        return (folder, target, ScanModel.root(of: target).path)
    }

    /// An earlier launch: a model scans `target` to its end and saves its snapshot. The snapshot
    /// folder, for the models of later launches, and the one file now in it.
    private func earlierLaunchScans(_ target: ScanTarget) async throws -> (snapshots: SnapshotFolder, slot: URL) {
        let (model, snapshots) = try makeModel()
        model.start(target)
        try await settle(model)
        try #require(snapshots.load(ScanModel.savedTarget(target)) != nil)
        let files = SnapshotFiles.inodes(in: snapshots)
        try #require(files.count == 1)
        let name = try #require(files.keys.first)
        return (snapshots, snapshots.url.appending(path: name, directoryHint: .notDirectory))
    }

    /// Nothing of a snapshot or a scan shows in `model`.
    private func expectNothingShown(_ model: ScanModel) {
        #expect(model.store == nil)
        #expect(model.shownSnapshotDate == nil)
        #expect(model.update == nil)
        #expect(!model.hasScan)
    }

    /// A launch on `target` shows its saved snapshot (held there: the refresh behind it waits at a
    /// gate), with `path` in it.
    private func expectALaunchShowsTheSnapshot(of target: ScanTarget, in snapshots: SnapshotFolder,
                                               holding path: String) async throws {
        let gate = GatedChangeHistory()
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (model, _) = try makeModel(history: gate, snapshots: snapshots)
        model.open(target, scanIfMissing: false)
        try await waitUntil { model.shownSnapshotDate != nil && gate.asked }
        let shown = try #require(model.store)
        #expect(await shown.node(atPath: path) != nil)
        gate.open()
        try await settle(model)
        #expect(!gate.timedOut)
    }

    /// Folder B picked while nothing runs, the slot holding folder A's snapshot: nothing of A
    /// shows for B, and A's snapshot is still A's at the next launch (before #81, loading B
    /// deleted it).
    @Test func anotherFoldersSnapshotIsNotShownAndStaysForItsFolder() async throws {
        let (a, targetA, rootA) = try folder(holding: "a.bin")
        let (b, targetB, _) = try folder(holding: "b.bin")
        let (snapshots, _) = try await earlierLaunchScans(targetA)
        let savedBefore = SnapshotFiles.inodes(in: snapshots)

        let (model, _) = try makeModel(snapshots: snapshots)
        model.open(targetB, scanIfMissing: false)
        try await settle(model)

        expectNothingShown(model)
        #expect(SnapshotFiles.inodes(in: snapshots) == savedBefore)
        try await expectALaunchShowsTheSnapshot(of: targetA, in: snapshots, holding: rootA + "/a.bin")
        // The fixtures go with the folders: they live until here.
        withExtendedLifetime((a, b)) {}
    }

    /// Folder B asked for with "Analizza", the slot holding folder A's snapshot: B is scanned as
    /// a folder without one, and its finished scan takes the slot.
    @Test func aFolderScannedOverAnotherFoldersSnapshotTakesTheSlotAtItsEnd() async throws {
        let (a, targetA, rootA) = try folder(holding: "a.bin")
        let (b, targetB, rootB) = try folder(holding: "b.bin")
        let (snapshots, _) = try await earlierLaunchScans(targetA)
        let savedBefore = SnapshotFiles.inodes(in: snapshots)

        let (model, _) = try makeModel(snapshots: snapshots)
        model.open(targetB, scanIfMissing: true)
        try await settle(model)

        // B's own tree, scanned: nothing of A's snapshot in it.
        let store = try #require(model.store)
        #expect(await store.node(atPath: rootB + "/b.bin") != nil)
        #expect(await store.node(atPath: rootA + "/a.bin") == nil)
        #expect(model.shownSnapshotDate == nil)
        guard case let .done(summary) = model.phase else {
            Issue.record("the scan did not end: \(model.phase)")
            return
        }
        #expect(!summary.wasCancelled)
        // One slot: B's snapshot replaced A's file.
        let savedAfter = SnapshotFiles.inodes(in: snapshots)
        #expect(savedAfter.count == 1)
        #expect(savedAfter != savedBefore)
        #expect(snapshots.load(ScanModel.savedTarget(targetB)) != nil)
        // A launch on A finds nothing of its own, and leaves B's.
        let (later, _) = try makeModel(snapshots: snapshots)
        later.open(targetA, scanIfMissing: false)
        try await settle(later)
        expectNothingShown(later)
        #expect(SnapshotFiles.inodes(in: snapshots) == savedAfter)
        // The fixtures go with the folders: they live until here.
        withExtendedLifetime((a, b)) {}
    }

    /// What can sit in the folder slot without being a folder's snapshot.
    enum Intruder: CaseIterable {
        /// Bytes that do not begin as a snapshot.
        case notASnapshot
        /// A valid snapshot of the startup disk, under the folder slot's name.
        case theStartupDisksSnapshot
    }

    /// The slot's file is read as far as its header to tell whose it is: one that names no folder
    /// is refused and removed, and the folder is then scanned as one without a snapshot.
    @Test(arguments: Intruder.allCases)
    func aSlotThatHoldsNoFoldersSnapshotIsRefusedAndRemoved(_ intruder: Intruder) async throws {
        let (a, targetA, rootA) = try folder(holding: "a.bin")
        let (snapshots, slot) = try await earlierLaunchScans(targetA)
        switch intruder {
        case .notASnapshot:
            try Data(repeating: 0x5A, count: 4096).write(to: slot)
        case .theStartupDisksSnapshot:
            // A tree saved as the startup disk's, in this test's folder; its bytes then go under
            // the folder slot's name.
            let (scanned, own) = try makeModel()
            scanned.start(targetA)
            try await settle(scanned)
            let store = try #require(scanned.store)
            let asStartupDisk = await store.savedScan(target: .startupDisk, startedAt: 1, hadFullDiskAccess: false)
            try own.save(asStartupDisk)
            let startupSlot = try #require(SnapshotFiles.inodes(in: own).keys.first { $0 != slot.lastPathComponent })
            try #require(own.load(.startupDisk) != nil)
            try Data(contentsOf: own.url.appending(path: startupSlot, directoryHint: .notDirectory)).write(to: slot)
        }
        try #require(SnapshotFiles.inodes(in: snapshots).count == 1)

        let (model, _) = try makeModel(snapshots: snapshots)
        model.open(targetA, scanIfMissing: false)
        try await settle(model)
        expectNothingShown(model)
        #expect(SnapshotFiles.inodes(in: snapshots).isEmpty)

        // "Analizza": scanned from disk, and saved as its own snapshot again.
        model.open(targetA, scanIfMissing: true)
        try await settle(model)
        let store = try #require(model.store)
        #expect(await store.node(atPath: rootA + "/a.bin") != nil)
        #expect(model.shownSnapshotDate == nil)
        #expect(snapshots.load(ScanModel.savedTarget(targetA)) != nil)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(a) {}
    }

    /// A folder deleted since its scan: its snapshot, with every file name of the deleted folder,
    /// is still in the caches. The launch check removes it (`forgetGoneFolder`, which
    /// `TargetModel.openLastTarget` calls on the model's snapshot folder; here directly on the
    /// test's), and with the slot empty nothing shows for the folder.
    @Test func aGoneFoldersSnapshotIsRemovedByTheLaunchCheck() async throws {
        let (a, targetA, _) = try folder(holding: "a.bin")
        let (snapshots, _) = try await earlierLaunchScans(targetA)
        try FileManager.default.removeItem(at: a.scanRoot)
        // Deleting the folder removes nothing from the caches.
        try #require(SnapshotFiles.inodes(in: snapshots).count == 1)

        snapshots.forgetGoneFolder()
        #expect(SnapshotFiles.inodes(in: snapshots).isEmpty)
        let (model, _) = try makeModel(snapshots: snapshots)
        model.open(targetA, scanIfMissing: false)
        try await settle(model)
        expectNothingShown(model)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(a) {}
    }

    /// The same step at launch with the folder still there: its snapshot stays and shows.
    @Test func theSnapshotOfAFolderStillThereOutlivesTheLaunchCheck() async throws {
        let (a, targetA, rootA) = try folder(holding: "a.bin")
        let (snapshots, _) = try await earlierLaunchScans(targetA)
        let savedBefore = SnapshotFiles.inodes(in: snapshots)

        snapshots.forgetGoneFolder()
        #expect(SnapshotFiles.inodes(in: snapshots) == savedBefore)
        try await expectALaunchShowsTheSnapshot(of: targetA, in: snapshots, holding: rootA + "/a.bin")
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(a) {}
    }
}
