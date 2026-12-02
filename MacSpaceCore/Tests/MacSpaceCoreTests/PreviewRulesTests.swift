import Foundation
import Testing
@testable import MacSpaceCore

@Test func previewAvailableForFiles() {
    for kind in [NodeKind.file, .symlink, .other] {
        #expect(PreviewRules.availability(kind: kind, flags: []) == .available)
    }
    #expect(PreviewRules.availability(kind: .file, flags: [.insidePackage]) == .available)
}

@Test func previewCloudOnlyForDataless() {
    #expect(PreviewRules.availability(kind: .file, flags: [.dataless]) == .cloudOnly)
}

@Test func previewHiddenForFolders() {
    #expect(PreviewRules.availability(kind: .directory, flags: []) == .hidden)
}

@Test func previewHidesPackages() {
    #expect(PreviewRules.availability(kind: .directory, flags: [.package]) == .hidden)
    #expect(PreviewRules.availability(kind: .directory, flags: [.package, .dataless]) == .hidden)
}

@Test func previewHiddenForRemoved() {
    #expect(PreviewRules.availability(kind: .file, flags: [.removed]) == .hidden)
}

@Test func panelItemsKeepOrderAndShowClicked() throws {
    let result = try #require(PreviewRules.panelItems(clicked: 3, candidates: [1, 3, 5]) { _ in true })
    #expect(result.shown == 3 && result.items == [1, 3, 5])
}

@Test func panelItemsDropMissing() throws {
    let result = try #require(PreviewRules.panelItems(clicked: 3, candidates: [1, 3, 5]) { $0 != 5 })
    #expect(result.shown == 3 && result.items == [1, 3])
}

@Test func panelItemsNilWhenClickedIsGone() {
    #expect(PreviewRules.panelItems(clicked: 3, candidates: [1, 3]) { $0 != 3 } == nil)
}

@Test func panelItemsFirstWhenNoClicked() throws {
    let result = try #require(PreviewRules.panelItems(clicked: nil, candidates: [1, 3]) { $0 != 1 })
    #expect(result.shown == 3 && result.items == [3])
}

@Test func panelItemsNilWhenNothingLeft() {
    #expect(PreviewRules.panelItems(clicked: nil, candidates: [1]) { _ in false } == nil)
    #expect(PreviewRules.panelItems(clicked: nil, candidates: [Int]()) { _ in true } == nil)
}

@Test func panelItemsDedupe() throws {
    let result = try #require(PreviewRules.panelItems(clicked: 1, candidates: [1, 1, 2]) { _ in true })
    #expect(result.shown == 1 && result.items == [1, 2])
}

// MARK: - On disk when the preview opens (final review I1, I2)

@Test func onDiskPreviewableOnlyForLocalRegularFiles() throws {
    let fx = try Fixture(); defer { fx.cleanup() }
    let file = try fx.file("a.jpg", bytes: 1_000)
    let folder = fx.root.appendingPathComponent("d")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let toFolder = fx.root.appendingPathComponent("link-d").path
    let toFile = fx.root.appendingPathComponent("link-a").path
    try FileManager.default.createSymbolicLink(atPath: toFolder, withDestinationPath: folder.path)
    try FileManager.default.createSymbolicLink(atPath: toFile, withDestinationPath: file.path)
    #expect(PreviewRules.isPreviewableOnDisk(file.path))
    #expect(PreviewRules.isPreviewableOnDisk(toFile))
    #expect(!PreviewRules.isPreviewableOnDisk(folder.path))
    #expect(!PreviewRules.isPreviewableOnDisk(toFolder))
    #expect(!PreviewRules.isPreviewableOnDisk(fx.root.appendingPathComponent("gone").path))
}

@Test func latestRequestDropsOlderOnes() {
    var requests = LatestRequest()
    let first = requests.begin()
    #expect(requests.isCurrent(first))
    let second = requests.begin()
    #expect(!requests.isCurrent(first))
    #expect(requests.isCurrent(second))
}

// MARK: - After a move to the Trash (#84)

@Test func panelAfterAMoveOfOtherItemsKeepsWhatItShows() throws {
    let items = ["/r/a.jpg", "/r/b.jpg", "/r/c.jpg"]
    let untouched = try #require(PreviewRules.panelItems(shown: "/r/b.jpg", items: items, afterMoving: ["/r/z.jpg"]))
    #expect(untouched.shown == "/r/b.jpg" && untouched.items == items)
    let none = try #require(PreviewRules.panelItems(shown: "/r/b.jpg", items: items, afterMoving: []))
    #expect(none.shown == "/r/b.jpg" && none.items == items)
    // Another of its items went: the arrows no longer reach it.
    let shorter = try #require(PreviewRules.panelItems(shown: "/r/b.jpg", items: items, afterMoving: ["/r/c.jpg"]))
    #expect(shorter.shown == "/r/b.jpg" && shorter.items == ["/r/a.jpg", "/r/b.jpg"])
}

@Test func panelAfterAMoveOfTheShownItemShowsTheNextOne() throws {
    let items = ["/r/a.jpg", "/r/b.jpg", "/r/c.jpg", "/r/d.jpg"]
    let next = try #require(PreviewRules.panelItems(shown: "/r/b.jpg", items: items, afterMoving: ["/r/b.jpg"]))
    #expect(next.shown == "/r/c.jpg" && next.items == ["/r/a.jpg", "/r/c.jpg", "/r/d.jpg"])
    // The one after it went too: the next that stays.
    let further = try #require(PreviewRules.panelItems(shown: "/r/b.jpg", items: items,
                                                       afterMoving: ["/r/c.jpg", "/r/b.jpg"]))
    #expect(further.shown == "/r/d.jpg" && further.items == ["/r/a.jpg", "/r/d.jpg"])
}

@Test func panelAfterAMoveOfTheLastShownItemShowsTheOneBefore() throws {
    let items = ["/r/a.jpg", "/r/b.jpg", "/r/c.jpg"]
    let before = try #require(PreviewRules.panelItems(shown: "/r/c.jpg", items: items, afterMoving: ["/r/c.jpg"]))
    #expect(before.shown == "/r/b.jpg" && before.items == ["/r/a.jpg", "/r/b.jpg"])
    let first = try #require(PreviewRules.panelItems(shown: "/r/c.jpg", items: items,
                                                     afterMoving: ["/r/b.jpg", "/r/c.jpg"]))
    #expect(first.shown == "/r/a.jpg" && first.items == ["/r/a.jpg"])
}

@Test func panelAfterAMoveOfEverythingCloses() {
    #expect(PreviewRules.panelItems(shown: "/r/a.jpg", items: ["/r/a.jpg"], afterMoving: ["/r/a.jpg"]) == nil)
    #expect(PreviewRules.panelItems(shown: "/r/a.jpg", items: ["/r/a.jpg", "/r/b.jpg"],
                                    afterMoving: ["/r/b.jpg", "/r/a.jpg"]) == nil)
    #expect(PreviewRules.panelItems(shown: "/r/a.jpg", items: [], afterMoving: ["/r/a.jpg"]) == nil)
}

@Test func panelAfterAMoveOfAFolderLosesTheFilesBelowIt() throws {
    let items = ["/r/junk/a.jpg", "/r/junk/deep/b.jpg", "/r/junk2/c.jpg", "/r/junk.jpg"]
    // Below the moved folder, at any depth; not a neighbour whose name only starts like it.
    let left = try #require(PreviewRules.panelItems(shown: "/r/junk/deep/b.jpg", items: items, afterMoving: ["/r/junk"]))
    #expect(left.shown == "/r/junk2/c.jpg" && left.items == ["/r/junk2/c.jpg", "/r/junk.jpg"])
    // A trailing slash on the moved folder names the same folder.
    let slash = try #require(PreviewRules.panelItems(shown: "/r/junk2/c.jpg", items: items, afterMoving: ["/r/junk/"]))
    #expect(slash.shown == "/r/junk2/c.jpg" && slash.items == ["/r/junk2/c.jpg", "/r/junk.jpg"])
    #expect(PreviewRules.panelItems(shown: "/r/junk/a.jpg", items: ["/r/junk/a.jpg"], afterMoving: ["/r"]) == nil)
}

@Test func panelAfterAMoveKeepsAShownFileThatDidNotGoEvenWhenNotAmongItsItems() throws {
    // Decided by whether it went, not by whether the list names it: nothing moved, nothing changes.
    let items = ["/r/a.jpg", "/r/b.jpg"]
    let none = try #require(PreviewRules.panelItems(shown: "/r/x.jpg", items: items, afterMoving: []))
    #expect(none.shown == "/r/x.jpg" && none.items == items)
    let other = try #require(PreviewRules.panelItems(shown: "/r/x.jpg", items: items, afterMoving: ["/r/a.jpg"]))
    #expect(other.shown == "/r/x.jpg" && other.items == ["/r/b.jpg"])
}

@Test func panelAfterAMoveShowsTheFirstLeftWhenTheShownFileWentAndWasNotAmongItsItems() throws {
    let odd = try #require(PreviewRules.panelItems(shown: "/r/gone/x.jpg", items: ["/r/a.jpg", "/r/b.jpg"],
                                                   afterMoving: ["/r/a.jpg", "/r/gone"]))
    #expect(odd.shown == "/r/b.jpg" && odd.items == ["/r/b.jpg"])
}
