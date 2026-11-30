import Darwin
import Foundation
import Testing
@testable import MacSpaceCore

/// Removing the local copy of cloud items (#39).
private struct FakeCloudStatus: CloudStatus {
    var uploaded: Set<String> = []
    var unknown: Set<String> = []
    func isUploaded(_ path: String) -> Bool? { unknown.contains(path) ? nil : uploaded.contains(path) }
}

private let nothingOpen: @Sendable () -> OpenFileSet = { OpenFileSet(paths: []) }

/// `fx` as a home whose Documents iCloud Drive syncs: `Documents/big.bin` (100 kB), the folder
/// `Documents/folder` (a.bin 50 kB, b.bin 30 kB, c a hard link to a.bin), a OneDrive file, an
/// iCloud Drive file and a file outside any cloud.
private func cloudFixture() throws -> Fixture {
    let fx = try Fixture()
    try fx.file("Documents/big.bin", bytes: 100_000)
    let a = try fx.file("Documents/folder/a.bin", bytes: 50_000)
    try fx.file("Documents/folder/b.bin", bytes: 30_000)
    try fx.hardLink("Documents/folder/c", to: a)
    try fx.file("Library/CloudStorage/OneDrive-X/doc.bin", bytes: 40_000)
    try fx.file("Library/Mobile Documents/com~apple~CloudDocs/x.bin", bytes: 20_000)
    try fx.file("other/plain.bin", bytes: 10_000)
    return fx
}

private func environment(_ fx: Fixture, notInICloud: Set<String> = []) -> SafetyEnvironment {
    SafetyEnvironment(home: fx.root.path, apps: .empty, runningBundleIDs: [], runningAppPaths: [],
                      syncedHomeFolders: [fx.root.path + "/Documents"], now: UInt32(time(nil)),
                      isWritable: { _ in true }, isUbiquitous: { !notInICloud.contains($0) })
}

private func scanned(_ fx: Fixture, notInICloud: Set<String> = []) async throws -> ScanStore {
    let store = ScanStore(rootName: "home", rootPath: fx.root.path, home: fx.root.path, history: FakeChangeHistory())
    _ = await Scanner(rootPath: fx.root.path, boundary: try .forFolder(fx.root.path), maxConcurrency: 1).scan(into: store)
    await store.setEnvironment(environment(fx, notInICloud: notInICloud))
    return store
}

private func node(_ store: ScanStore, _ fx: Fixture, _ rel: String) async throws -> NodeID {
    try #require(await store.node(atPath: fx.root.path + "/" + rel))
}

/// Every file at or below `rel` counts as uploaded.
private func allUploaded(_ fx: Fixture) -> FakeCloudStatus {
    let paths = (FileManager.default.enumerator(atPath: fx.root.path)?.compactMap { $0 as? String } ?? [])
        .map { fx.root.path + "/" + $0 }
    return FakeCloudStatus(uploaded: Set(paths))
}

@Test func resizeMatchesAFreshTree() {
    func tree(_ size: UInt64) -> FileTree {
        let t = FileTree(rootName: "r", rootPath: "/r", now: 2_000_000_000)
        let d = t.addChild(of: FileTree.root, name: "d", kind: .directory, allocatedSize: 0)
        t.addChild(of: d, name: "f", kind: .file, allocatedSize: size, category: .photo, lastUsed: 1_999_000_000)
        t.addChild(of: d, name: "g", kind: .file, allocatedSize: 7, category: .document, lastUsed: 1_000_000_000)
        return t
    }
    let shrunk = tree(1_000)
    let f = shrunk.children(of: shrunk.children(of: FileTree.root)[0]).first { shrunk.name($0) == "f" }!
    shrunk.resize(f, to: 100)
    let fresh = tree(100)
    for id in [FileTree.root, shrunk.children(of: FileTree.root)[0]] {
        #expect(shrunk.size(id) == fresh.size(id))
        #expect(shrunk.categoryTotals(id) == fresh.categoryTotals(id))
        #expect(shrunk.ageTotals(id) == fresh.ageTotals(id))
    }
    #expect(shrunk.size(f) == 100)
}

@Test func localCopiesPicksCloudItems() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let ids: Set<NodeID> = [try await node(store, fx, "Documents/big.bin"), try await node(store, fx, "Documents/folder"),
                            try await node(store, fx, "Library/CloudStorage/OneDrive-X/doc.bin"),
                            try await node(store, fx, "Library/Mobile Documents/com~apple~CloudDocs/x.bin"),
                            try await node(store, fx, "other/plain.bin")]
    let copies = await store.localCopies(ids)
    let byName = Dictionary(uniqueKeysWithValues: copies.map { ($0.name, $0) })
    #expect(Set(byName.keys) == ["big.bin", "folder", "doc.bin", "x.bin"])
    #expect(byName["big.bin"]?.isICloud == true && byName["x.bin"]?.isICloud == true)
    #expect(byName["doc.bin"]?.isICloud == false && byName["doc.bin"]?.provider == "OneDrive")
    #expect((byName["big.bin"]?.localBytes ?? 0) >= 100_000)
}

@Test func evictRemovesTheLocalCopy() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let big = try await node(store, fx, "Documents/big.bin")
    let before = try #require(await store.row(big)).size
    let rootBefore = await store.rootSize()
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await store.evictLocalCopies([big], actions: actions, cloud: allUploaded(fx), openFiles: nothingOpen)
    #expect(actions.evicted == [fx.root.path + "/Documents/big.bin"])
    #expect(actions.moved.isEmpty)
    #expect(outcome.evicted.map(\.freed) == [before])
    #expect(outcome.skipped.isEmpty)
    #expect(try #require(await store.row(big)).size == 0)
    #expect(await store.rootSize() == rootBefore - before)
}

@Test func evictSkipsThirdParty() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let big = try await node(store, fx, "Documents/big.bin")
    let doc = try await node(store, fx, "Library/CloudStorage/OneDrive-X/doc.bin")
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await store.evictLocalCopies([big, doc], actions: actions, cloud: allUploaded(fx), openFiles: nothingOpen)
    #expect(actions.evicted == [fx.root.path + "/Documents/big.bin"])
    #expect(outcome.skipped.map(\.reason) == [.notICloud("OneDrive")])
}

@Test func evictSkipsChangedGoneOpen() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let big = try await node(store, fx, "Documents/big.bin")
    let a = try await node(store, fx, "Documents/folder/a.bin")
    let x = try await node(store, fx, "Library/Mobile Documents/com~apple~CloudDocs/x.bin")
    // big.bin replaced by another file; x.bin gone; a.bin open.
    try FileManager.default.removeItem(atPath: fx.root.path + "/Documents/big.bin")
    try fx.file("Documents/big.bin", bytes: 100_000)
    try FileManager.default.removeItem(atPath: fx.root.path + "/Library/Mobile Documents/com~apple~CloudDocs/x.bin")
    let openPath = fx.root.path + "/Documents/folder/a.bin"
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await store.evictLocalCopies([big, a, x], actions: actions, cloud: allUploaded(fx),
                                               openFiles: { OpenFileSet(paths: [openPath]) })
    #expect(actions.evicted.isEmpty)
    let reasons = Dictionary(uniqueKeysWithValues: outcome.skipped.map { ($0.name, $0.reason) })
    #expect(reasons == ["big.bin": .changed, "x.bin": .gone, "a.bin": .open])
}

@Test func evictSkipsNotUploaded() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let big = try await node(store, fx, "Documents/big.bin")
    let folder = try await node(store, fx, "Documents/folder")
    var status = allUploaded(fx)
    status.uploaded.remove(fx.root.path + "/Documents/big.bin")
    status.unknown.insert(fx.root.path + "/Documents/folder/b.bin")
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await store.evictLocalCopies([big, folder], actions: actions, cloud: status, openFiles: nothingOpen)
    #expect(actions.evicted.isEmpty)
    let reasons = Dictionary(uniqueKeysWithValues: outcome.skipped.map { ($0.name, $0.reason) })
    #expect(reasons == ["big.bin": .notUploaded, "folder": .unverified])
}

@Test func evictRefusedBeforeScanFinished() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let saved = await store.savedScan(target: .folder(path: fx.root.path), startedAt: 0, hadFullDiskAccess: true)
    let restored = ScanStore(saved: saved, home: fx.root.path, history: FakeChangeHistory())
    await restored.setEnvironment(environment(fx))
    let big = try await node(restored, fx, "Documents/big.bin")
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await restored.evictLocalCopies([big], actions: actions, cloud: allUploaded(fx), openFiles: nothingOpen)
    #expect(actions.evicted.isEmpty)
    #expect(outcome.skipped.map(\.reason) == [.scanInProgress])
}

@Test func evictUpdatesTheTree() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let folder = try await node(store, fx, "Documents/folder")
    let folderBefore = try #require(await store.row(folder)).size
    let rootBefore = await store.rootSize()
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await store.evictLocalCopies([folder], actions: actions, cloud: allUploaded(fx), openFiles: nothingOpen)
    // File by file, never the folder as a whole (review C1).
    #expect(Set(actions.evicted) == Set(["a.bin", "b.bin", "c"].map { fx.root.path + "/Documents/folder/" + $0 }))
    #expect(outcome.evicted.map(\.freed) == [folderBefore])
    #expect(try #require(await store.row(folder)).size == 0)
    for name in ["a.bin", "b.bin", "c"] {
        #expect(try #require(await store.row(try await node(store, fx, "Documents/folder/" + name))).size == 0, "\(name)")
    }
    #expect(await store.rootSize() == rootBefore - folderBefore)
    let totals = await store.categoryTotals(of: FileTree.root)
    #expect(totals.values.reduce(0, +) == rootBefore - folderBefore)
}

// MARK: - Suggestion "Copie locali di file nel cloud"

extension ScanStore {
    /// Marks `id` as a cloud-only placeholder (the kernel's `SF_DATALESS` cannot be set on a fixture).
    func markDataless(_ id: NodeID) { tree.insertFlags(.dataless, for: id) }
}

@Test func cloudCopiesSuggestion() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("Documents/sixty.bin", bytes: 60_000_000)
    try fx.file("Library/CloudStorage/OneDrive-X/seventy.bin", bytes: 70_000_000)
    try fx.file("Documents/small.bin", bytes: 10_000_000)
    try fx.file("Documents/placeholder.bin", bytes: 55_000_000)
    try fx.file("other/outside.bin", bytes: 60_000_000)
    let store = try await scanned(fx)
    await store.markDataless(try await node(store, fx, "Documents/placeholder.bin"))
    let suggestion = try #require(await store.suggestions().first { $0.kind == .cloudCopies })
    #expect(suggestion.items.map(\.name) == ["seventy.bin", "sixty.bin"])
    #expect(suggestion.items.allSatisfy { !$0.preselected })
    #expect(suggestion.items.allSatisfy { $0.verdict.reason == .cloudSynced })
}


// MARK: - Review fixes

/// A file saved into the folder after the scan, still uploading: the folder is not evicted (review
/// C1), however the tree saw it.
@Test func evictChecksTheFilesOnDiskNotTheTree() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let folder = try await node(store, fx, "Documents/folder")
    try fx.file("Documents/folder/new.bin", bytes: 20_000)
    var status = allUploaded(fx)
    status.uploaded.remove(fx.root.path + "/Documents/folder/new.bin")
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await store.evictLocalCopies([folder], actions: actions, cloud: status, openFiles: nothingOpen)
    #expect(actions.evicted.isEmpty)
    #expect(outcome.skipped.map(\.reason) == [.notUploaded])
}

/// A file only in the cloud at scan time, downloaded and edited since: the tree's "dataless" does
/// not excuse it from the upload check (review C1).
@Test func evictChecksFilesTheTreeThinksAreCloudOnly() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let folder = try await node(store, fx, "Documents/folder")
    await store.markDataless(try await node(store, fx, "Documents/folder/b.bin"))
    var status = allUploaded(fx)
    status.uploaded.remove(fx.root.path + "/Documents/folder/b.bin")
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await store.evictLocalCopies([folder], actions: actions, cloud: status, openFiles: nothingOpen)
    #expect(actions.evicted.isEmpty)
    #expect(outcome.skipped.map(\.reason) == [.notUploaded])
}

/// A folder iCloud does not actually hold (Desktop and Documents sync detected wrongly): not
/// offered, not evicted (review I2).
@Test func itemsICloudDoesNotHoldAreNotOffered() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let big = fx.root.path + "/Documents/big.bin"
    let store = try await scanned(fx, notInICloud: [big])
    let id = try await node(store, fx, "Documents/big.bin")
    #expect(await store.localCopies([id]).isEmpty)
    let actions = RecordingDiskActions(trash: "/nonexistent")
    let outcome = await store.evictLocalCopies([id], actions: actions, cloud: allUploaded(fx), openFiles: nothingOpen)
    #expect(actions.evicted.isEmpty && outcome.evicted.isEmpty)
}

/// A hard-link duplicate keeps its 0 when its data stays (the counted link carries the bytes)
/// (review I3): an eviction that frees nothing must not credit it.
@Test func evictLeavesHardLinkDuplicatesAtZero() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let folder = try await node(store, fx, "Documents/folder")
    let a = try await node(store, fx, "Documents/folder/a.bin")
    let c = try await node(store, fx, "Documents/folder/c")
    let duplicate = try #require(await store.row(a)).size == 0 ? a : c
    let actions = RecordingDiskActions(trash: "/nonexistent", truncates: false)
    _ = await store.evictLocalCopies([folder], actions: actions, cloud: allUploaded(fx), openFiles: nothingOpen)
    #expect(try #require(await store.row(duplicate)).size == 0)
}

// MARK: - #54: items marked for the item menu

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func bump() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

private func names(_ ids: Set<NodeID>, _ store: ScanStore) async -> Set<String> {
    var result: Set<String> = []
    for id in ids { if let row = await store.row(id) { result.insert(row.name) } }
    return result
}

private func documentsSnapshot(_ store: ScanStore, _ fx: Fixture) async throws -> ScanStore.Snapshot {
    await store.snapshot(center: try await node(store, fx, "Documents"), chart: .sunburst(depth: 1), biggestLimit: 20)
}

@Test func snapshotMarksLocalCopies() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    #expect(await names(try await documentsSnapshot(store, fx).localCopies, store) == ["big.bin", "folder"])
    let other = await store.snapshot(center: try await node(store, fx, "other"), chart: .sunburst(depth: 1), biggestLimit: 20)
    #expect(other.localCopies.isEmpty)
}

@Test func pagesMarkLocalCopies() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let page = await store.childPage(of: try await node(store, fx, "Documents"), offset: 0, limit: 10)
    #expect(await names(page.localCopies, store) == ["big.bin", "folder"])
}

@Test func notHeldByICloudIsNotMarked() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx, notInICloud: [fx.root.path + "/Documents/big.bin"])
    #expect(await names(try await documentsSnapshot(store, fx).localCopies, store) == ["folder"])
}

@Test func evictedItemLosesItsMark() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    _ = try await documentsSnapshot(store, fx)
    let big = try await node(store, fx, "Documents/big.bin")
    _ = await store.evictLocalCopies([big], actions: RecordingDiskActions(trash: "/nonexistent"),
                                     cloud: allUploaded(fx), openFiles: nothingOpen)
    #expect(await names(try await documentsSnapshot(store, fx).localCopies, store) == ["folder"])
}

@Test func ubiquityIsAskedOncePerNode() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let calls = CallCounter()
    await store.setEnvironment(SafetyEnvironment(
        home: fx.root.path, apps: .empty, runningBundleIDs: [], runningAppPaths: [],
        syncedHomeFolders: [fx.root.path + "/Documents"], now: UInt32(time(nil)),
        isWritable: { _ in true }, isUbiquitous: { _ in calls.bump(); return true }))
    _ = try await documentsSnapshot(store, fx)
    let first = calls.count
    #expect(first == 2)   // big.bin and folder
    _ = try await documentsSnapshot(store, fx)
    #expect(calls.count == first)
    await store.invalidateVerdicts()
    _ = try await documentsSnapshot(store, fx)
    #expect(calls.count == 2 * first)
}

/// A scan inserts entries before every refresh: those tree changes must not make the next
/// snapshot ask iCloud again about items it already asked about (review I1).
@Test func ubiquityIsNotAskedAgainWhenTheTreeGrows() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let calls = CallCounter()
    await store.setEnvironment(SafetyEnvironment(
        home: fx.root.path, apps: .empty, runningBundleIDs: [], runningAppPaths: [],
        syncedHomeFolders: [fx.root.path + "/Documents"], now: UInt32(time(nil)),
        isWritable: { _ in true }, isUbiquitous: { _ in calls.bump(); return true }))
    _ = try await documentsSnapshot(store, fx)
    #expect(calls.count == 2)
    var info = stat()
    #expect(stat(fx.root.path, &info) == 0)
    let other = try await node(store, fx, "other")
    _ = await store.insert([DirectoryEntry(name: "new.bin", kind: .file, allocatedSize: 4096, device: info.st_dev,
                                           inode: 0, linkCount: 1, isMountPoint: false, isDataless: false)],
                           under: other, parentPath: fx.root.path + "/other", boundary: try .forFolder(fx.root.path))
    _ = try await documentsSnapshot(store, fx)
    #expect(calls.count == 2)
}

/// The selection says whether it holds a removable local copy in the same call that resolves it,
/// so every re-resolve (refresh, scan end, environment change, Trash) updates it (review I2).
@Test func resolvedSelectionSaysWhetherItHoldsALocalCopy() async throws {
    let fx = try cloudFixture(); defer { fx.cleanup() }
    let store = try await scanned(fx)
    let plain = try await node(store, fx, "other/plain.bin")
    let big = try await node(store, fx, "Documents/big.bin")
    #expect(await store.resolveSelection([plain]).hasLocalCopies == false)
    #expect(await store.resolveSelection([plain, big]).hasLocalCopies == true)
    _ = await store.evictLocalCopies([big], actions: RecordingDiskActions(trash: "/nonexistent"),
                                     cloud: allUploaded(fx), openFiles: nothingOpen)
    #expect(await store.resolveSelection([plain, big]).hasLocalCopies == false)
}
