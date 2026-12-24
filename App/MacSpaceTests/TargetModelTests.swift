import AppKit
import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// `TargetModel`: the window's target, its chosen folder and the volumes of its menu, through a
/// volume's mount, eject and rename, and the last target remembered across launches (#82).
///
/// No real volume is read, mounted, ejected or renamed: a throwaway folder plays the volume, the
/// list of mounted volumes is a `FakeVolumes`, and a notification is the `userInfo` the test
/// builds with AppKit's own keys. The last target is remembered in a `FakeTargetMemory`, never in
/// the app's defaults. Serialized: the tests run whole scans on the main actor, and wait on the
/// models' own work.
@Suite(.serialized) @MainActor
struct TargetModelTests {
    /// The key the last target is remembered under, as every release so far wrote it.
    private static let key = "lastScanTarget"

    /// The URL the model makes of a folder's path.
    private static func directory(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory)
    }

    /// A throwaway folder playing the mounted volume "Esterno", beside a volume "Altro": picked
    /// under "Volumi" and scanned to its end, so its tree is on screen and its snapshot saved.
    private struct ScannedVolume {
        let folder: ThrowawayFolder
        /// The volume's mount point, as the model has it, and the path it is scanned at.
        let url: URL
        let root: String
        let volume: MountedVolume
        let other: MountedVolume
        let volumes: FakeVolumes
        let memory: FakeTargetMemory
        let targets: TargetModel
        let scan: ScanModel
        let snapshots: SnapshotFolder
    }

    private func scannedVolume(history: any ChangeHistory = FakeChangeHistory()) async throws -> ScannedVolume {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        try folder.file("sub/b.bin", bytes: 8192)
        let root = ScanModel.root(of: .folder(folder.scanRoot)).path
        let volume = MountedVolume(path: root, name: "Esterno")
        // Never on disk: only an entry of the menu.
        let other = MountedVolume(path: root + "-altro", name: "Altro")
        let volumes = FakeVolumes([volume, other])
        let memory = FakeTargetMemory()
        let (targets, scan, snapshots) = try makeTargets(volumes: volumes, memory: memory, history: history)
        targets.readVolumes()
        try await waitUntil { targets.volumes == [volume, other] }
        targets.choose(volume, replacingScan: {})
        // "Analizza".
        scan.open(targets.target, scanIfMissing: true)
        try await settle(scan)
        try #require(scan.hasScan)
        try #require(snapshots.load(.folder(path: root)) != nil)
        return ScannedVolume(folder: folder, url: Self.directory(root), root: root, volume: volume, other: other,
                             volumes: volumes, memory: memory, targets: targets, scan: scan, snapshots: snapshots)
    }

    // MARK: Eject

    @Test func ejectingTheTargetsVolumeFallsBackToTheStartupDiskAndClearsItsTree() async throws {
        let f = try await scannedVolume()
        #expect(f.targets.target == .folder(f.url))
        #expect(f.memory.string(forKey: Self.key) == f.root)

        // The system ejects the volume, then says so. Its list by then also has a volume the
        // notification says nothing of.
        let arrived = MountedVolume(path: f.root + "-arrivato", name: "Arrivato")
        f.volumes.set([f.other, arrived])
        f.targets.volumeUnmounted([NSWorkspace.volumeURLUserInfoKey: f.url])

        // At once: the volume left the menu, the chosen folder went, the target is the startup
        // disk (remembered), and the window is back to its empty state.
        #expect(f.targets.volumes == [f.other])
        #expect(f.targets.chosenFolder == nil)
        #expect(f.targets.target == .startupDisk)
        #expect(f.targets.icon == .startupDisk)
        #expect(f.memory.string(forKey: Self.key) == "startupDisk")
        #expect(!f.scan.hasScan)
        #expect(f.scan.store == nil)
        // Quietly: no scan of the startup disk follows.
        try await settle(f.scan)
        #expect(!f.scan.hasScan)
        #expect(f.scan.store == nil)
        #expect(!f.scan.isScanning)
        #expect(f.scan.update == nil)
        // The volume's snapshot stays, for when it comes back.
        #expect(f.snapshots.load(.folder(path: f.root)) != nil)
        // The list is read again after the eject: it is the system's, not only the one updated at once.
        try await waitUntil { f.targets.volumes == [f.other, arrived] }
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(f.folder) {}
    }

    @Test func ejectingAnotherVolumeOnlyTakesItOffTheMenu() async throws {
        let f = try await scannedVolume()
        let store = try #require(f.scan.store)

        f.volumes.set([f.volume])
        f.targets.volumeUnmounted([NSWorkspace.volumeURLUserInfoKey: Self.directory(f.other.path)])

        // At once, before the list is read again.
        #expect(f.targets.volumes == [f.volume])
        #expect(f.targets.target == .folder(f.url))
        #expect(f.targets.chosenFolder?.url == f.url)
        #expect(f.targets.targetName == "Esterno")
        #expect(f.memory.string(forKey: Self.key) == f.root)
        try await settle(f.scan)
        // The tree on screen is the one scanned: nothing was cleared, nothing started.
        #expect(f.scan.store === store)
        #expect(f.scan.hasScan)
        #expect(f.scan.update == nil)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(f.folder) {}
    }

    /// The eject stops a refresh of the volume's own tree: nothing of it lands afterwards.
    @Test func ejectingTheVolumeMidRefreshLeavesTheWindowEmpty() async throws {
        let gate = GatedChangeHistory()
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let f = try await scannedVolume(history: gate)
        // Whatever happens below, no work outlives the test.
        defer { f.scan.cancel() }
        // "Analizza" again: the refresh of the volume's tree is held at the gate.
        f.scan.open(f.targets.target, scanIfMissing: true)
        try await waitUntil { f.scan.update == .refresh && gate.asked }

        f.volumes.set([f.other])
        f.targets.volumeUnmounted([NSWorkspace.volumeURLUserInfoKey: f.url])

        // At once: the refresh is stopped and the window is empty.
        let stopped = f.scan.update == nil && !f.scan.isScanning
        #expect(stopped)
        #expect(!f.scan.hasScan)
        #expect(f.scan.store == nil)
        #expect(f.targets.target == .startupDisk)
        // A net for the owner's disk, not an expectation: were work still under way here, a switch
        // that was not quiet could have queued a scan of the real startup disk behind the gate.
        // Stopping the model drops it before the gate lets it start.
        if !stopped { f.scan.cancel() }

        gate.open()
        try await settle(f.scan, timeout: .seconds(10))

        // Nothing of the stopped refresh landed, and no scan of the startup disk followed.
        #expect(!f.scan.hasScan)
        #expect(f.scan.store == nil)
        #expect(f.scan.update == nil)
        #expect(!f.scan.isScanning)
        // The refresh was held by the gate until `open()`, not let through by its timeout.
        #expect(!gate.timedOut)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(f.folder) {}
    }

    // MARK: Rename

    @Test func renamingTheTargetsVolumeMovesTheTargetAndItsSnapshot() async throws {
        let gate = GatedChangeHistory()
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let f = try await scannedVolume(history: gate)
        // Only a refresh asks the gate: the scan went past it.
        #expect(!gate.asked)

        // The system renames the volume (its mount point moves with its name), then says so.
        let moved = f.url.deletingLastPathComponent().appending(path: "rinominato", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: f.url, to: moved)
        let newRoot = ScanModel.root(of: .folder(moved)).path
        let renamed = MountedVolume(path: newRoot, name: "Rinominato")
        // The system's list by then also has a volume the notification says nothing of.
        let arrived = MountedVolume(path: f.root + "-arrivato", name: "Arrivato")
        f.volumes.set([renamed, f.other, arrived])
        f.targets.volumeRenamed([NSWorkspace.volumeURLUserInfoKey: moved,
                                 NSWorkspace.oldVolumeURLUserInfoKey: f.url,
                                 NSWorkspace.localizedVolumeNameUserInfoKey: "Rinominato"])

        // At once: the menu's entry has the new path and name.
        #expect(f.targets.volumes == [renamed, f.other])
        // Then the list is read again after the rename: it is the system's.
        try await waitUntil { f.targets.volumes == [renamed, f.other, arrived] }
        // The chosen folder and the target follow, once the snapshot is re-keyed: still that
        // volume, under its new path and name.
        try await waitUntil { f.targets.target == .folder(Self.directory(newRoot)) }
        #expect(f.targets.chosenFolder?.url == Self.directory(newRoot))
        #expect(f.targets.targetName == "rinominato")
        #expect(f.targets.icon == .volume)
        #expect(f.targets.listedVolumes == [f.other, arrived])
        #expect(f.memory.string(forKey: Self.key) == newRoot)
        // The snapshot moved with it: it shows, as a snapshot, under the new paths, and its
        // refresh is held where it asks the history what changed.
        try await waitUntil { gate.asked }
        #expect(f.scan.shownSnapshotDate != nil)
        #expect(f.scan.update == .refresh)
        let shown = try #require(f.scan.store)
        #expect(await shown.node(atPath: newRoot + "/sub/b.bin") != nil)
        #expect(await shown.node(atPath: f.root + "/sub/b.bin") == nil)

        gate.open()
        try await settle(f.scan)

        #expect(f.scan.update == nil)
        let refreshed = try #require(f.scan.store)
        #expect(await refreshed.node(atPath: newRoot + "/sub/b.bin") != nil)
        #expect(f.snapshots.load(.folder(path: newRoot)) != nil)
        // The refresh was held by the gate until `open()`, not let through by its timeout.
        #expect(!gate.timedOut)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(f.folder) {}
    }

    /// The tree on screen is the renamed volume's, and there is no snapshot of it to re-key: its
    /// paths are dead, so it goes, and the target still moves to the new path.
    @Test func renamingAVolumeWithoutASnapshotClearsItsTreeAndMovesTheTarget() async throws {
        let f = try await scannedVolume()
        // Its snapshot is gone (as after another folder's took the one slot).
        for name in SnapshotFiles.inodes(in: f.snapshots).keys {
            try FileManager.default.removeItem(at: f.snapshots.url.appending(path: name, directoryHint: .notDirectory))
        }
        try #require(f.snapshots.load(.folder(path: f.root)) == nil)

        let moved = f.url.deletingLastPathComponent().appending(path: "rinominato", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: f.url, to: moved)
        let newRoot = ScanModel.root(of: .folder(moved)).path
        let renamed = MountedVolume(path: newRoot, name: "Rinominato")
        f.volumes.set([renamed, f.other])
        f.targets.volumeRenamed([NSWorkspace.volumeURLUserInfoKey: moved,
                                 NSWorkspace.oldVolumeURLUserInfoKey: f.url,
                                 NSWorkspace.localizedVolumeNameUserInfoKey: "Rinominato"])

        // The chosen folder and the target follow the volume to its new path.
        try await waitUntil { f.targets.target == .folder(Self.directory(newRoot)) }
        #expect(f.targets.chosenFolder?.url == Self.directory(newRoot))
        #expect(f.targets.targetName == "rinominato")
        #expect(f.memory.string(forKey: Self.key) == newRoot)
        // The tree went: the window is empty, and stays so (the switch starts no scan).
        #expect(!f.scan.hasScan)
        #expect(f.scan.store == nil)
        try await settle(f.scan)
        #expect(!f.scan.hasScan)
        #expect(f.scan.store == nil)
        #expect(!f.scan.isScanning)
        #expect(f.snapshots.load(.folder(path: newRoot)) == nil)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(f.folder) {}
    }

    /// The switch a rename makes is the app's own: it starts no scan, even with work under way.
    /// For work to be under way then, the tree on screen must be another folder's than the
    /// target's (the model stops the work of a tree on the renamed volume itself), which the
    /// window reaches only through a race; the test puts the scan model there directly.
    @Test func theSwitchARenameMakesStartsNoScan() async throws {
        let elsewhere = try ThrowawayFolder()
        try elsewhere.file("a.bin", bytes: 4096)
        let onVolume = try ThrowawayFolder()
        try onVolume.file("v.bin", bytes: 4096)
        let elsewhereRoot = ScanModel.root(of: .folder(elsewhere.scanRoot)).path
        let oldRoot = ScanModel.root(of: .folder(onVolume.scanRoot)).path
        let volume = MountedVolume(path: oldRoot, name: "Esterno")
        let volumes = FakeVolumes([volume])
        let gate = GatedChangeHistory()
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (targets, scan, _) = try makeTargets(volumes: volumes, history: gate)

        // A folder elsewhere is picked and scanned ("Analizza"): its tree is on screen.
        targets.choose(elsewhere.scanRoot, replacingScan: {})
        let elsewhereTarget = targets.target
        scan.open(elsewhereTarget, scanIfMissing: true)
        try await settle(scan)
        // The volume is picked while nothing runs: it is the target, the tree stays.
        targets.readVolumes()
        try await waitUntil { targets.volumes == [volume] }
        targets.choose(volume, replacingScan: {})
        try await settle(scan)
        try #require(scan.shownRootPath == elsewhereRoot)
        // Work under way on the tree on screen: its refresh, held at the gate.
        scan.open(elsewhereTarget, scanIfMissing: true)
        try await waitUntil { scan.update == .refresh && gate.asked }
        let store = try #require(scan.store)

        let moved = Self.directory(oldRoot).deletingLastPathComponent()
            .appending(path: "rinominato", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: Self.directory(oldRoot), to: moved)
        let newRoot = ScanModel.root(of: .folder(moved)).path
        volumes.set([MountedVolume(path: newRoot, name: "Rinominato")])
        targets.volumeRenamed([NSWorkspace.volumeURLUserInfoKey: moved,
                               NSWorkspace.oldVolumeURLUserInfoKey: Self.directory(oldRoot),
                               NSWorkspace.localizedVolumeNameUserInfoKey: "Rinominato"])
        try await waitUntil { targets.target == .folder(Self.directory(newRoot)) }
        gate.open()
        try await settle(scan)

        // No scan of the renamed volume started: the tree on screen is still the other folder's.
        #expect(scan.store === store)
        #expect(scan.shownRootPath == elsewhereRoot)
        #expect(!scan.isScanning)
        #expect(!gate.timedOut)
        // The fixtures go with the folders: they live until here.
        withExtendedLifetime((elsewhere, onVolume)) {}
    }

    // MARK: Picking

    @Test func pickingAnotherTargetMidScanReplacesTheRunningScan() async throws {
        let first = try ThrowawayFolder()
        try first.file("a.bin", bytes: 4096)
        let second = try ThrowawayFolder()
        try second.file("b.bin", bytes: 4096)
        let secondRoot = ScanModel.root(of: .folder(second.scanRoot)).path
        let gate = GatedChangeHistory()
        // Also when the test throws: nothing stays waiting at the gate.
        defer { gate.open() }
        let (targets, scan, _) = try makeTargets(history: gate)
        var rebuilt = 0

        // Picked while nothing runs: nothing starts, the window waits for "Analizza".
        targets.choose(first.scanRoot, replacingScan: { rebuilt += 1 })
        try await settle(scan)
        #expect(!scan.hasScan)
        #expect(rebuilt == 0)
        // "Analizza" to its end, then again: the refresh is held at the gate.
        scan.open(targets.target, scanIfMissing: true)
        try await settle(scan)
        scan.open(targets.target, scanIfMissing: true)
        try await waitUntil { scan.update == .refresh && gate.asked }

        // Picked mid-scan: the installed apps are indexed again, and the new target is scanned.
        targets.choose(second.scanRoot, replacingScan: { rebuilt += 1 })
        #expect(rebuilt == 1)
        gate.open()
        try await settle(scan)

        #expect(scan.shownRootPath == secondRoot)
        let store = try #require(scan.store)
        #expect(await store.node(atPath: secondRoot + "/b.bin") != nil)
        #expect(!scan.isScanning)
        #expect(!gate.timedOut)
        // The fixtures go with the folders: they live until here.
        withExtendedLifetime((first, second)) {}
    }

    @Test func choosingTheRootIsTheStartupDisk() async throws {
        let folder = try ThrowawayFolder()
        let memory = FakeTargetMemory()
        let (targets, scan, _) = try makeTargets(memory: memory)
        targets.choose(folder.scanRoot, replacingScan: {})
        let chosen = try #require(targets.chosenFolder?.url)

        // "/" through "Scegli cartella…": the startup disk's own entry, not a folder named like it.
        targets.choose(URL(filePath: "/", directoryHint: .isDirectory), replacingScan: {})

        #expect(targets.target == .startupDisk)
        #expect(targets.chosenFolder?.url == chosen)
        #expect(targets.icon == .startupDisk)
        #expect(memory.string(forKey: Self.key) == "startupDisk")
        // Nothing ran: nothing starts.
        try await settle(scan)
        #expect(!scan.hasScan)
        // A "/" remembered as a folder is the startup disk too.
        let (next, _, _) = try makeTargets(memory: FakeTargetMemory([Self.key: "/"]))
        #expect(next.target == .startupDisk)
        #expect(next.chosenFolder == nil)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    // MARK: The last target

    @Test func theLastTargetIsRememberedAsStartupDiskOrTheFoldersPath() async throws {
        let folder = try ThrowawayFolder()
        let root = ScanModel.root(of: .folder(folder.scanRoot)).path
        let memory = FakeTargetMemory()
        let (targets, _, _) = try makeTargets(memory: memory)
        // Nothing remembered: the startup disk, and nothing is written before a pick.
        #expect(targets.target == .startupDisk)
        #expect(targets.chosenFolder == nil)
        #expect(memory.keys.isEmpty)

        targets.choose(folder.scanRoot, replacingScan: {})
        #expect(memory.string(forKey: Self.key) == root)
        targets.select(.startupDisk, replacingScan: {})
        #expect(memory.string(forKey: Self.key) == "startupDisk")
        // The next launch starts from the startup disk.
        #expect(try makeTargets(memory: memory).targets.target == .startupDisk)

        // The menu's entry of the chosen folder.
        targets.select(.folder(try #require(targets.chosenFolder?.url)), replacingScan: {})
        #expect(memory.string(forKey: Self.key) == root)
        #expect(memory.keys == [Self.key])
        // The next launch starts from the folder, chosen and named.
        let (next, scan, _) = try makeTargets(memory: memory)
        #expect(next.target == .folder(Self.directory(root)))
        #expect(next.chosenFolder?.url == Self.directory(root))
        #expect(next.targetName == "scan")
        #expect(next.icon == .folder)
        // It has no snapshot: the window waits for "Analizza".
        next.openLastTarget()
        try await settle(scan)
        #expect(!scan.hasScan)
        #expect(memory.string(forKey: Self.key) == root)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    @Test func aRememberedFolderThatIsGoneFallsBackToTheStartupDisk() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path
        // An earlier launch scanned the folder: its snapshot is saved, and it is the last target.
        let (earlier, snapshots) = try makeModel()
        earlier.start(target)
        try await settle(earlier)
        try #require(snapshots.load(.folder(path: root)) != nil)
        let memory = FakeTargetMemory([Self.key: root])
        // The folder is gone by this launch.
        try FileManager.default.removeItem(at: folder.scanRoot)

        let (targets, scan, _) = try makeTargets(memory: memory, snapshots: snapshots)

        #expect(targets.target == .startupDisk)
        #expect(targets.chosenFolder == nil)
        // At launch the startup disk is remembered in its place, and the folder's snapshot goes.
        targets.openLastTarget()
        #expect(memory.string(forKey: Self.key) == "startupDisk")
        try await settle(scan)
        #expect(!scan.hasScan)
        #expect(snapshots.load(.folder(path: root)) == nil)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// The launch check judges the snapshot by the folder it was taken of, not by the last target
    /// (#81): a gone folder's snapshot goes even when the startup disk was the last target.
    @Test func aGoneFoldersSnapshotGoesAtLaunchWhateverTheLastTarget() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path
        // An earlier launch scanned the folder, then the startup disk was picked.
        let (earlier, snapshots) = try makeModel()
        earlier.start(target)
        try await settle(earlier)
        try #require(snapshots.load(.folder(path: root)) != nil)
        let memory = FakeTargetMemory([Self.key: "startupDisk"])
        // The folder is gone by this launch.
        try FileManager.default.removeItem(at: folder.scanRoot)

        let (targets, scan, _) = try makeTargets(memory: memory, snapshots: snapshots)
        targets.openLastTarget()
        try await settle(scan)

        #expect(SnapshotFiles.inodes(in: snapshots).isEmpty)
        #expect(memory.string(forKey: Self.key) == "startupDisk")
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// The remembered folder is on a volume not connected at this launch: the startup disk is the
    /// target, as for a deleted folder, but the snapshot stays for when the volume is back (#108).
    @Test func anAbsentVolumesSnapshotOutlivesTheLaunch() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let (earlier, snapshots) = try makeModel()
        earlier.start(target)
        try await settle(earlier)
        // The snapshot as a folder of an external disk would have left it. Never on disk.
        let absent = "/Volumes/MacSpaceTests-\(UUID().uuidString)/scan"
        try #require(snapshots.moveFolder(from: ScanModel.root(of: target).path, to: absent, rootName: "scan"))
        let memory = FakeTargetMemory([Self.key: absent])

        let (targets, scan, _) = try makeTargets(memory: memory, snapshots: snapshots)
        targets.openLastTarget()
        try await settle(scan)

        #expect(targets.target == .startupDisk)
        #expect(!scan.hasScan)
        #expect(snapshots.load(.folder(path: absent)) != nil)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// An ordinary folder is left where the absent volume was: it is not the folder remembered, so
    /// it is neither the target nor scanned over the snapshot (#108).
    @Test func aFolderLeftInAnAbsentVolumesPlaceIsNotTheTarget() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path
        let (earlier, snapshots) = try makeModel()
        earlier.start(target)
        try await settle(earlier)
        let before = SnapshotFiles.inodes(in: snapshots)
        try #require(before.count == 1)
        let memory = FakeTargetMemory([Self.key: root])
        let (scan, _) = try makeModel(snapshots: snapshots)

        let targets = TargetModel(scan: scan, readVolumes: { [] }, memory: memory, isAbsent: { $0 == root })
        targets.openLastTarget()
        try await settle(scan)

        #expect(targets.target == .startupDisk)
        #expect(targets.chosenFolder == nil)
        #expect(memory.string(forKey: Self.key) == "startupDisk")
        #expect(!scan.hasScan)
        #expect(SnapshotFiles.inodes(in: snapshots) == before)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// The folder goes while it is being scanned (its disk pulled out, say), after its root was
    /// read: the partial tree does not replace the good snapshot (#108).
    @Test func aScanWhoseRootVanishesMidwayReplacesNoSnapshot() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        try folder.file("sub/b.bin", bytes: 8192)
        let target = ScanTarget.folder(folder.scanRoot)
        let (earlier, snapshots) = try makeModel()
        earlier.start(target)
        try await settle(earlier)
        let before = SnapshotFiles.inodes(in: snapshots)
        try #require(before.count == 1)
        let scanRoot = folder.scanRoot
        let (scan, _) = try makeModel(snapshots: snapshots, listing: { reader in
            { request throws(DirectoryReadError) in
                if request.path.hasSuffix("/sub") { try? FileManager.default.removeItem(at: scanRoot) }
                return try reader(request)
            }
        })

        scan.start(target)
        try await settle(scan)

        #expect(scan.unreadableFolders == 1)
        #expect(!FileManager.default.fileExists(atPath: scanRoot.path))
        #expect(SnapshotFiles.inodes(in: snapshots) == before)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// The folder vanishes while the app is open, then "Analizza" or "Analisi completa": the scan
    /// cannot read its root, and its empty tree does not replace the good snapshot (#108).
    @Test(arguments: [false, true])
    func aScanThatCannotReadItsRootReplacesNoSnapshot(full: Bool) async throws {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let (scan, snapshots) = try makeModel()
        scan.start(target)
        try await settle(scan)
        let before = SnapshotFiles.inodes(in: snapshots)
        try #require(before.count == 1)
        try FileManager.default.removeItem(at: folder.scanRoot)

        if full { scan.fullScan(target) } else { scan.open(target, scanIfMissing: true) }
        try await settle(scan)

        #expect(scan.unreadableFolders == 1)
        #expect(SnapshotFiles.inodes(in: snapshots) == before)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    /// The folder could not be read when it was scanned, though it is there, and readable, by the
    /// time of the save: only the root's own flag says the tree is empty (#108).
    @Test func aScanWhoseRootWasUnreadableForAMomentReplacesNoSnapshot() async throws {
        let folder = try ThrowawayFolder()
        try folder.file("a.bin", bytes: 4096)
        let target = ScanTarget.folder(folder.scanRoot)
        let root = ScanModel.root(of: target).path
        let (earlier, snapshots) = try makeModel()
        earlier.start(target)
        try await settle(earlier)
        let before = SnapshotFiles.inodes(in: snapshots)
        try #require(before.count == 1)
        let (scan, _) = try makeModel(snapshots: snapshots, listing: { reader in
            { request throws(DirectoryReadError) in
                if request.path == root { throw .replaced }
                return try reader(request)
            }
        })

        scan.start(target)
        try await settle(scan)

        #expect(scan.unreadableFolders == 1)
        #expect(SnapshotFiles.inodes(in: snapshots) == before)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }

    // MARK: The volumes menu

    @Test func theMenuListsTheVolumesReadAndTheChosenOneOnce() async throws {
        let folder = try ThrowawayFolder()
        // Never on disk: only entries of the menu.
        let base = ScanModel.root(of: .folder(folder.scanRoot)).path
        let alfa = MountedVolume(path: base + "/Alfa", name: "Alfa")
        let beta = MountedVolume(path: base + "/Beta", name: "Beta")
        let gamma = MountedVolume(path: base + "/Gamma", name: "Gamma")
        let volumes = FakeVolumes([alfa, beta])
        let (targets, _, _) = try makeTargets(volumes: volumes)
        // Nothing is read before the window asks.
        #expect(targets.volumes.isEmpty)
        #expect(volumes.reads == 0)

        targets.readVolumes()
        try await waitUntil { targets.volumes == [alfa, beta] }
        #expect(targets.listedVolumes == [alfa, beta])
        #expect(targets.icon == .startupDisk)

        // The picked volume shows once, as the chosen folder, with a volume's icon.
        targets.choose(alfa, replacingScan: {})
        #expect(targets.target == .folder(Self.directory(alfa.path)))
        #expect(targets.targetName == "Alfa")
        #expect(targets.icon == .volume)
        #expect(targets.listedVolumes == [beta])

        // A volume is mounted: the list is read again.
        volumes.set([alfa, beta, gamma])
        targets.volumeMounted()
        try await waitUntil { targets.volumes == [alfa, beta, gamma] }
        #expect(targets.listedVolumes == [beta, gamma])
        #expect(volumes.reads == 2)
        // The fixtures go with the folder: it lives until here.
        withExtendedLifetime(folder) {}
    }
}
