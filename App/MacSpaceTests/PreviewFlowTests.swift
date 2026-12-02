import Foundation
import MacSpaceCore
import Testing
@testable import MacSpace

/// "Anteprima" (Quick Look) on `ScanModel` (#84): which files a row hands the panel, from its menu
/// and from VoiceOver alike. Only the model's panel state is read (`previewItems`, `previewShown`):
/// the test host has no window, so no panel ever opens. The files are real, in a throwaway folder;
/// the Trash is a folder of the test's. Serialized: each test runs a whole scan on the main actor,
/// and waits on the model's own work.
@Suite(.serialized) @MainActor
struct PreviewFlowTests {
    // MARK: The items a row previews

    /// A largest-items row or a chart element: the selection it is part of, starting with it, as
    /// its menu does; alone when it is not selected, or selected alone.
    @Test func aRowPreviewsTheSelectionItIsPartOfElseItself() async throws {
        let fixture = try await scan(["a.bin", "b.bin", "c.bin"])
        let model = fixture.model
        let (a, b, c) = (try await fixture.node("a.bin"), try await fixture.node("b.bin"), try await fixture.node("c.bin"))
        _ = await model.toggleSelection(a).value
        _ = await model.toggleSelection(b).value
        try #require(model.selection == [a, b])

        model.preview(node: b)
        try await waitUntil { model.previewShown == fixture.url("b.bin") }
        #expect(Set(model.previewItems) == [fixture.url("a.bin"), fixture.url("b.bin")])
        #expect(model.previewItems.count == 2)

        // Not in the selection: alone, whatever is selected.
        model.preview(node: c)
        try await waitUntil { model.previewShown == fixture.url("c.bin") }
        #expect(model.previewItems == [fixture.url("c.bin")])

        // Selected alone: itself.
        _ = await model.toggleSelection(a).value
        try #require(model.selection == [b])
        model.preview(node: b)
        try await waitUntil { model.previewShown == fixture.url("b.bin") && model.previewItems.count == 1 }
        #expect(model.previewItems == [fixture.url("b.bin")])
        withExtendedLifetime(fixture.folder) {}
    }

    /// A suggestion row: the files of its section that can be previewed, in the section's order,
    /// showing the row's own; never a folder or a file that is only in the cloud.
    @Test func aSuggestionRowPreviewsItsSectionsFiles() async throws {
        let fixture = try await scan(["a.bin", "b.bin", "c.bin", "d.bin", "folder/x.bin"])
        let model = fixture.model
        let verdict = SafetyVerdict(level: .safe, reason: .installer)
        func item(_ id: NodeID, _ name: String, _ preview: PreviewAvailability) -> SuggestionItem {
            SuggestionItem(id: id, name: name, path: fixture.path(name), size: 4096, verdict: verdict, preview: preview)
        }
        let section = [item(1, "a.bin", .available), item(2, "folder", .hidden), item(3, "b.bin", .cloudOnly),
                       item(4, "c.bin", .available), item(5, "d.bin", .available)]

        model.preview(section[3], in: section)
        try await waitUntil { model.previewShown == fixture.url("c.bin") }
        #expect(model.previewItems == [fixture.url("a.bin"), fixture.url("c.bin"), fixture.url("d.bin")])
        withExtendedLifetime(fixture.folder) {}
    }

    /// A duplicate copy row: the copies of its group, in the group's order, showing the row's own.
    @Test func aDuplicateRowPreviewsItsGroupsCopies() async throws {
        let fixture = try await scan(["one/film.bin", "two/film.bin", "three/film.bin", "other.bin"])
        let model = fixture.model
        func copy(_ node: NodeID, _ name: String, created: Int64) -> DuplicateCopy {
            DuplicateCopy(node: node, path: fixture.path(name),
                          record: FileAttributes(inode: UInt64(node), length: 4096, modifiedSeconds: 0, modifiedNanoseconds: 0,
                                                 created: created, cloneID: 0, hasMetadata: false, isForeign: false),
                          level: .normal, inProject: false)
        }
        // The oldest is the group's original, first; the others follow in path order.
        let group = DuplicateGroup(length: 4096,
                                   copies: [copy(1, "two/film.bin", created: 2), copy(2, "one/film.bin", created: 1),
                                            copy(3, "three/film.bin", created: 3)],
                                   home: NSHomeDirectory())
        let order = ["one/film.bin", "three/film.bin", "two/film.bin"]
        try #require(group.copies.map(\.path) == order.map(fixture.path))

        model.preview(group.copies[2], in: group)
        try await waitUntil { model.previewShown == fixture.url("two/film.bin") }
        #expect(model.previewItems == order.map(fixture.url))
        withExtendedLifetime(fixture.folder) {}
    }

    // MARK: Fixtures

    /// A scanned throwaway folder and the model showing it.
    @MainActor
    private struct Fixture {
        let folder: ThrowawayFolder
        let model: ScanModel
        let store: ScanStore
        let trash: FakeTrash
        /// The path the model scans the folder at.
        let root: String

        func path(_ name: String) -> String { root + "/" + name }
        func url(_ name: String) -> URL { URL(filePath: path(name)) }

        func node(_ name: String) async throws -> NodeID {
            try #require(await store.node(atPath: path(name)), "no node for \(name)")
        }
    }

    /// Writes `files` (4 KB each) in a new throwaway folder, scans it to the end on a model whose
    /// Trash is the folder's own, and waits until the Trash is available.
    private func scan(_ files: [String]) async throws -> Fixture {
        let folder = try ThrowawayFolder()
        for file in files { try folder.file(file, bytes: 4096) }
        let target = ScanTarget.folder(folder.scanRoot)
        let trash = FakeTrash(trash: folder.trash)
        let (model, _) = try makeModel(trash: trash)
        model.start(target)
        try await settle(model)
        try await waitUntil { model.trashUnavailableReason == nil }
        return Fixture(folder: folder, model: model, store: try #require(model.store), trash: trash,
                       root: ScanModel.root(of: target).path)
    }
}
