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
