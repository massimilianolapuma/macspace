import Darwin
import Foundation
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
