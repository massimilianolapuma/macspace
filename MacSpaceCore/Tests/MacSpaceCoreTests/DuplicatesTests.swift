import Darwin
import Foundation
import Synchronization
import Testing
@testable import MacSpaceCore

/// Duplicate candidates (#42) and the Trash guard for duplicates.

private func duplicatesEnvironment(_ fx: Fixture) -> SafetyEnvironment {
    SafetyEnvironment(home: fx.root.path, apps: .empty, runningBundleIDs: [], runningAppPaths: [],
                      syncedHomeFolders: [], now: UInt32(time(nil)),
                      isWritable: { _ in true }, isUbiquitous: { _ in false })
}

private func scannedStore(_ fx: Fixture) async throws -> ScanStore {
    let store = ScanStore(rootName: "home", rootPath: fx.root.path, home: fx.root.path, history: FakeChangeHistory())
    _ = await Scanner(rootPath: fx.root.path, boundary: try .forFolder(fx.root.path), maxConcurrency: 1).scan(into: store)
    await store.setEnvironment(duplicatesEnvironment(fx))
    return store
}

private func nodeID(_ store: ScanStore, _ fx: Fixture, _ rel: String) async throws -> NodeID {
    try #require(await store.node(atPath: fx.root.path + "/" + rel))
}

private func relative(_ fx: Fixture, _ candidates: [DuplicateCandidate]) -> [String] {
    candidates.map { String($0.path.dropFirst(fx.root.path.count + 1)) }.sorted()
}

// MARK: - Candidates

@Test func candidatesKeepLargeFiles() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let a = try fx.file("a/x.bin", bytes: 2_000_000)
    try fx.file("b/x.bin", bytes: 2_000_000)
    try fx.file("small.bin", bytes: 900_000)  // allocated in 4 KiB blocks: stays under 1 MB
    try fx.file("node_modules/m.bin", bytes: 2_000_000)
    try fx.file("p/.git/objects/o.bin", bytes: 2_000_000)
    try fx.file("build/b.bin", bytes: 2_000_000)
    try fx.hardLink("c/x.bin", to: a)
    let store = try await scannedStore(fx)

    let candidates = await store.duplicateCandidates()
    // The hard link is the same file as a/x.bin: listed once, whichever name the scan counted.
    let paths = relative(fx, candidates)
    #expect(paths == ["a/x.bin", "b/x.bin"] || paths == ["b/x.bin", "c/x.bin"])
    #expect(Set(candidates.map(\.inode)).count == 2)
}

@Test func candidatesMarkProjects() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("proj/.git/HEAD", bytes: 10)
    try fx.file("proj/src/data.bin", bytes: 2_000_000)
    try fx.file("a/x.bin", bytes: 2_000_000)
    let store = try await scannedStore(fx)

    let candidates = await store.duplicateCandidates()
    let byPath = Dictionary(uniqueKeysWithValues: candidates.map { (String($0.path.dropFirst(fx.root.path.count + 1)), $0) })
    #expect(byPath["proj/src/data.bin"]?.inProject == true)
    #expect(byPath["a/x.bin"]?.inProject == false)
}

@Test func candidatesMarkWorktreeProjects() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    // A git worktree or submodule: `.git` is a file pointing at the repository.
    try fx.write("wt/.git", data: Data("gitdir: /elsewhere/.git/worktrees/wt\n".utf8))
    try fx.file("wt/src/data.bin", bytes: 2_000_000)
    let store = try await scannedStore(fx)

    let candidates = await store.duplicateCandidates()
    #expect(candidates.first { $0.path.hasSuffix("/wt/src/data.bin") }?.inProject == true)
}

@Test func candidatesSkipProtectedAndDataless() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("a/x.bin", bytes: 2_000_000)
    try fx.file("cloud/placeholder.bin", bytes: 2_000_000)
    try fx.file("X.app/Contents/big.bin", bytes: 2_000_000)
    let store = try await scannedStore(fx)
    await store.markDataless(try await nodeID(store, fx, "cloud/placeholder.bin"))

    let candidates = await store.duplicateCandidates()
    #expect(relative(fx, candidates) == ["a/x.bin"])
    #expect(candidates.allSatisfy { $0.level != .protected })
}

@Test func candidatesEmptyBeforeScanFinished() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    try fx.file("a/x.bin", bytes: 2_000_000)
    let store = ScanStore(rootName: "home", rootPath: fx.root.path, home: fx.root.path, history: FakeChangeHistory())
    #expect(await store.duplicateCandidates().isEmpty)
}

// MARK: - Trash guard

private let noPackageProbe = FakePackageProbe(packages: [])
private let noneOpen: @Sendable () -> OpenFileSet = { OpenFileSet(paths: []) }

private func randomBytes(_ count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
}

/// Three identical 2 MB copies — `Documents/a.bin` (the original), `Downloads/a.bin` and
/// `Desktop/a.bin` — scanned and searched.
private func searchedCopies() async throws -> (Fixture, ScanStore, DuplicateGroup) {
    let fx = try Fixture()
    let data = randomBytes(2_000_000)
    try fx.write("Documents/a.bin", data: data)
    try fx.write("Downloads/a.bin", data: data)
    try fx.write("Desktop/a.bin", data: data)
    try fx.file("misc/extra.bin", bytes: 100_000)
    let store = try await scannedStore(fx)
    let search = await DuplicateFinder.find(await store.duplicateCandidates(), home: fx.root.path,
                                            reader: SystemFileContentReader(), progress: { _ in })
    let group = try #require(search.groups.first)
    #expect(group.copies.count == 3)
    #expect(group.original.path.hasSuffix("/Documents/a.bin"))
    return (fx, store, group)
}

private func rewrite(_ path: String) throws {
    var data = try Data(contentsOf: URL(filePath: path))
    data[0] ^= 0xFF
    try data.write(to: URL(filePath: path))
}

@Test func guardKeepsOneCopy() async throws {
    let (fx, store, group) = try await searchedCopies(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let ids = Set(group.copies.map(\.node))

    let preview = await store.trashPreview(ids, packages: noPackageProbe, openFiles: noneOpen, expectedVerdicts: nil,
                                           keeping: [group])
    let outcome = await store.trash(ids, actions: RecordingDiskActions(trash: bin.root.path), packages: noPackageProbe,
                                    openFiles: noneOpen, expectedVerdicts: nil, keeping: [group])
    #expect(outcome.moved.count == 2)
    #expect(outcome.skipped.map(\.reason) == [.lastCopy])
    let kept = try #require(outcome.skipped.first?.node)
    #expect(FileManager.default.fileExists(atPath: try #require(group.copies.first { $0.node == kept }).path))
    // The preview tells the same story before anything moves.
    #expect(preview == [kept: .lastCopy])
}

@Test func guardKeptCopyEdited() async throws {
    let (fx, store, group) = try await searchedCopies(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try rewrite(group.original.path)
    let others = Set(group.copies.dropFirst().map(\.node))

    let outcome = await store.trash(others, actions: RecordingDiskActions(trash: bin.root.path), packages: noPackageProbe,
                                    openFiles: noneOpen, expectedVerdicts: nil, keeping: [group])
    // The edited original no longer holds this data: one of the two others must stay.
    #expect(outcome.moved.count == 1)
    #expect(outcome.skipped.map(\.reason) == [.lastCopy])
}

@Test func guardKeptCopyDeleted() async throws {
    let (fx, store, group) = try await searchedCopies(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    try FileManager.default.removeItem(atPath: group.original.path)
    let others = Set(group.copies.dropFirst().map(\.node))

    let outcome = await store.trash(others, actions: RecordingDiskActions(trash: bin.root.path), packages: noPackageProbe,
                                    openFiles: noneOpen, expectedVerdicts: nil, keeping: [group])
    #expect(outcome.moved.count == 1)
    #expect(outcome.skipped.map(\.reason) == [.lastCopy])
}

@Test func guardChangedSinceSearch() async throws {
    let (fx, store, group) = try await searchedCopies(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let changed = group.copies[1]
    let other = group.copies[2]
    try rewrite(changed.path)

    let outcome = await store.trash([changed.node, other.node], actions: RecordingDiskActions(trash: bin.root.path),
                                    packages: noPackageProbe, openFiles: noneOpen, expectedVerdicts: nil,
                                    keeping: [group])
    #expect(outcome.moved.map(\.node) == [other.node])
    #expect(outcome.skipped.map(\.node) == [changed.node])
    #expect(outcome.skipped.map(\.reason) == [.changedSinceSearch])
}

@Test func guardRefusesItemsOutsideTheGroups() async throws {
    let (fx, store, group) = try await searchedCopies(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let extra = try await nodeID(store, fx, "misc/extra.bin")

    let outcome = await store.trash([extra], actions: RecordingDiskActions(trash: bin.root.path),
                                    packages: noPackageProbe, openFiles: noneOpen, expectedVerdicts: nil,
                                    keeping: [group])
    #expect(outcome.moved.isEmpty)
    #expect(outcome.skipped.map(\.reason) == [.changedSinceSearch])
}

/// #58: the guard reads the copies (slow, and the item's folder can change meanwhile); the item's
/// identity is checked after it, right before the move, so a folder swapped for a link during the
/// guard does not send another file to the Trash.
@Test func guardRunsBeforeTheLastIdentityCheck() async throws {
    let (fx, store, group) = try await searchedCopies(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let decoy = try fx.file("Decoy/a.bin", bytes: 10_000)
    let target = try #require(group.copies.first { $0.path.hasSuffix("/Downloads/a.bin") })
    let swapped = Mutex(false)

    let actions = RecordingDiskActions(trash: bin.root.path)
    let outcome = await store.trash([target.node], actions: actions, packages: noPackageProbe, openFiles: noneOpen,
                                    expectedVerdicts: nil, mountPoints: MountTable.current, keeping: [group],
                                    attributes: { path in
                                        let now = SystemFileContentReader().attributes(path)
                                        let first = swapped.withLock { done in
                                            defer { done = true }
                                            return !done
                                        }
                                        if first {
                                            // `Downloads` now leads to `Decoy`, holding another `a.bin`.
                                            rename(fx.root.path + "/Downloads", fx.root.path + "/Downloads-old")
                                            try? fx.symlink("Downloads", to: fx.root.appendingPathComponent("Decoy"))
                                        }
                                        return now
                                    })
    #expect(swapped.withLock { $0 })
    #expect(outcome.skipped.map(\.reason) == [.changed])
    #expect(outcome.moved.isEmpty && actions.moved.isEmpty)
    #expect(FileManager.default.fileExists(atPath: decoy.path))
}

// MARK: - Foreign copies (#62)

/// `searchedCopies`' three files, searched with `foreign` (paths below the fixture) read as
/// another user's files.
private func searchedCopies(foreign: Set<String>, shared: [String] = []) async throws
    -> (Fixture, ScanStore, DuplicateGroup) {
    let fx = try Fixture()
    let data = randomBytes(2_000_000)
    for rel in ["Documents/a.bin", "Downloads/a.bin", "Desktop/a.bin"] { try fx.write(rel, data: data) }
    for folder in shared { chmod(fx.root.path + "/" + folder, 0o777) }
    let store = try await scannedStore(fx)
    let reader = ForeignReader(foreign: Set(foreign.map { fx.root.path + "/" + $0 }))
    let search = await DuplicateFinder.find(await store.duplicateCandidates(), home: fx.root.path, reader: reader,
                                            progress: { _ in })
    let group = try #require(search.groups.first)
    #expect(group.copies.count == 3)
    return (fx, store, group)
}

@Test func guardDoesNotCountAnotherUsersCopy() async throws {
    let (fx, store, group) = try await searchedCopies(foreign: ["Documents/a.bin"]); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let theirs = try #require(group.copies.first { $0.path.hasSuffix("/Documents/a.bin") })
    let mine = Set(group.copies.map(\.node)).subtracting([theirs.node])

    let preview = await store.trashPreview(mine, packages: noPackageProbe, openFiles: noneOpen, expectedVerdicts: nil,
                                           keeping: [group])
    let outcome = await store.trash(mine, actions: RecordingDiskActions(trash: bin.root.path), packages: noPackageProbe,
                                    openFiles: noneOpen, expectedVerdicts: nil, keeping: [group])
    // The other user's copy may go away or change at any time: one of the user's own stays.
    #expect(outcome.moved.count == 1)
    #expect(outcome.skipped.map(\.reason) == [.lastCopy])
    let kept = try #require(outcome.skipped.first?.node)
    #expect(preview == [kept: .lastCopy])
}

@Test func guardDoesNotCountCopyInSharedFolder() async throws {
    let (fx, store, group) = try await searchedCopies(foreign: [], shared: ["Documents"]); defer { fx.cleanup() }
    defer { chmod(fx.root.path + "/Documents", 0o755) }
    let bin = try Fixture(); defer { bin.cleanup() }
    #expect(!group.original.path.hasSuffix("/Documents/a.bin"))
    let exposed = try #require(group.copies.first { $0.path.hasSuffix("/Documents/a.bin") })
    let mine = Set(group.copies.map(\.node)).subtracting([exposed.node])

    let outcome = await store.trash(mine, actions: RecordingDiskActions(trash: bin.root.path), packages: noPackageProbe,
                                    openFiles: noneOpen, expectedVerdicts: nil, keeping: [group])
    #expect(outcome.moved.count == 1)
    #expect(outcome.skipped.map(\.reason) == [.lastCopy])
}

@Test func guardRechecksFolderOpenedAfterSearch() async throws {
    let (fx, store, group) = try await searchedCopies(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    // Opened to others after the search: the original's record still reads it as the user's.
    let folder = (group.original.path as NSString).deletingLastPathComponent
    chmod(folder, 0o777)
    defer { chmod(folder, 0o755) }
    let others = Set(group.copies.dropFirst().map(\.node))

    let outcome = await store.trash(others, actions: RecordingDiskActions(trash: bin.root.path), packages: noPackageProbe,
                                    openFiles: noneOpen, expectedVerdicts: nil, keeping: [group])
    #expect(outcome.moved.count == 1)
    #expect(outcome.skipped.map(\.reason) == [.lastCopy])
}

@Test func previewRechecksFolderOpenedAfterSearch() async throws {
    let (fx, store, group) = try await searchedCopies(); defer { fx.cleanup() }
    let folder = (group.original.path as NSString).deletingLastPathComponent
    chmod(folder, 0o777)
    defer { chmod(folder, 0o755) }
    let others = Set(group.copies.dropFirst().map(\.node))

    // The preview tells what the move would: one of the two must stay.
    let preview = await store.trashPreview(others, packages: noPackageProbe, openFiles: noneOpen,
                                           expectedVerdicts: nil, keeping: [group])
    #expect(preview.count == 1)
    #expect(Array(preview.values) == [.lastCopy])
}

@Test func guardLetsAnotherUsersCopyGo() async throws {
    let (fx, store, group) = try await searchedCopies(foreign: ["Documents/a.bin"]); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let theirs = try #require(group.copies.first { $0.path.hasSuffix("/Documents/a.bin") })

    // The user's own copies stay: the foreign one may go to the Trash.
    let outcome = await store.trash([theirs.node], actions: RecordingDiskActions(trash: bin.root.path),
                                    packages: noPackageProbe, openFiles: noneOpen, expectedVerdicts: nil,
                                    keeping: [group])
    #expect(outcome.moved.map(\.node) == [theirs.node])
}

// MARK: - The section against the guard (#80)

/// A copy inside a folder moved to the Trash elsewhere (the chart, a suggestion) leaves its group:
/// the move names the folder, not the copy.
@Test func copyInsideTrashedFolderIsGone() async throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let bin = try Fixture(); defer { bin.cleanup() }
    let data = randomBytes(2_000_000)
    for rel in ["Projects/old/a.bin", "Downloads/a.bin", "Desktop/a.bin"] { try fx.write(rel, data: data) }
    let store = try await scannedStore(fx)
    let search = await DuplicateFinder.find(await store.duplicateCandidates(), home: fx.root.path,
                                            reader: SystemFileContentReader(), progress: { _ in })
    let group = try #require(search.groups.first)
    #expect(group.original.path.hasSuffix("/Projects/old/a.bin"))
    #expect(await store.goneCopies(of: search).isEmpty)
    let folder = try await nodeID(store, fx, "Projects/old")

    let outcome = await store.trash([folder], actions: RecordingDiskActions(trash: bin.root.path),
                                    packages: noPackageProbe, openFiles: noneOpen, expectedVerdicts: nil)
    #expect(outcome.moved.map(\.node) == [folder] && outcome.skipped.isEmpty)
    let gone = await store.goneCopies(of: search)
    #expect(gone == [group.original.node])
    let left = search.removing(gone)
    #expect(left.groups.first?.copies.count == 2)
    #expect(left.groups.first?.copies.contains { $0.node == group.original.node } == false)
}

/// Every tick state the section can reach (by hand or with the footer), and every copy's own
/// "Sposta nel Cestino…" it offers, moves without a `.lastCopy` refusal; one it does not offer
/// would be refused.
@Test func reachableTicksNeverMeetTheLastCopyGuard() async throws {
    for foreign: Set<String> in [[], ["Documents/a.bin"], ["Documents/a.bin", "Downloads/a.bin"],
                                 ["Documents/a.bin", "Downloads/a.bin", "Desktop/a.bin"]] {
        let (fx, store, group) = try await searchedCopies(foreign: foreign); defer { fx.cleanup() }
        let search = DuplicateSearch(groups: [group], unreadable: 0, wasCancelled: false)
        var seen: Set<Set<NodeID>> = []
        var pending = [DuplicateTicks()]
        while let ticks = pending.popLast() {
            let ticked = Set(ticks.ticked(in: search).map(\.node))
            guard seen.insert(ticked).inserted else { continue }
            if !ticked.isEmpty {
                let preview = await store.trashPreview(ticked, packages: noPackageProbe, openFiles: noneOpen,
                                                       expectedVerdicts: nil, keeping: [group])
                #expect(!preview.values.contains(.lastCopy), "foreign \(foreign), ticked \(ticked)")
            }
            for copy in group.copies where ticks.canToggle(copy, in: group) {
                var next = ticks
                next.set(copy, in: group, ticked: !ticks.isTicked(copy, in: group))
                pending.append(next)
            }
            if ticks.canApplyBulk(to: search) {
                var next = ticks
                next.applyBulk(to: search)
                pending.append(next)
            }
        }
        #expect(!seen.isEmpty)
        for copy in group.copies {
            let preview = await store.trashPreview([copy.node], packages: noPackageProbe, openFiles: noneOpen,
                                                   expectedVerdicts: nil, keeping: [group])
            #expect(preview.values.contains(.lastCopy) == !group.mayTrashAlone(copy), "foreign \(foreign), \(copy.path)")
        }
    }
}
