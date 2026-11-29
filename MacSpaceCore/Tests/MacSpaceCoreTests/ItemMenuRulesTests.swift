import Testing
@testable import MacSpaceCore

/// The item context menu (#47): what it acts on, and the paths it reveals or copies.
@Test func menuTargetsUseSelectionWhenClickedIsInIt() {
    #expect(ItemMenuRules.targets(clicked: 7, selection: [9, 7, 3]) == [3, 7, 9])
}

@Test func menuTargetsActAloneOtherwise() {
    #expect(ItemMenuRules.targets(clicked: 7, selection: []) == [7])
    #expect(ItemMenuRules.targets(clicked: 7, selection: [7]) == [7])
    // Not selected itself (maybe inside a selected folder): alone, as in the Finder.
    #expect(ItemMenuRules.targets(clicked: 7, selection: [3, 9]) == [7])
}

@Test func revealPathsKeepExisting() {
    let paths = ["/Users/a/x.mov", "/Users/a/y"]
    #expect(ItemMenuRules.revealPaths(paths, exists: { _ in true }) == paths)
}

@Test func revealPathsFallBackToNearestExistingAncestor() {
    let existing: Set = ["/Users/a", "/Users"]
    let exists = { existing.contains($0) }
    #expect(ItemMenuRules.revealPaths(["/Users/a/gone/deep.txt"], exists: exists) == ["/Users/a"])
    // Two vanished siblings: their folder once.
    #expect(ItemMenuRules.revealPaths(["/Users/a/b/1", "/Users/a/b/2"], exists: exists) == ["/Users/a"])
    #expect(ItemMenuRules.revealPaths(["/Volumes/Gone/f"], exists: { _ in false }) == ["/"])
}

@Test func pasteboardTextSortedOnePerLine() {
    #expect(ItemMenuRules.pasteboardText(["/b", "/a", "/b"]) == "/a\n/b")
    #expect(ItemMenuRules.pasteboardText(["/only"]) == "/only")
}
